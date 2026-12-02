// Edge Function "sei-direto" (verify_jwt = false; protegida por DFP_CRON_SECRET, chamada pelo agendamento a cada 5 min).
// Modo DIRETO do conector SEI (síntese §5.5, §7.2): a própria função fala com o SeiWS da instância — só quando a instância
// aceita chamadas da Internet com chave (SEI 6.0) e há autorização expressa; senão o modo é PULL (agente na rede do
// município, lote F) com o MESMO executor (_shared/sei).
// Ciclo por conector SEI DIRETO ativo (e não pausado):
//   1. chave de acesso pelo dfp_srv_sei_chave (Vault; nunca em config, payload ou log);
//   2. fila pelo dfp_srv_fila_pull (envelopes v2; um por documento, em ordem; escrita só com o conector liberado — E3/S1);
//   3. WSDL da instância conferido com a impressão digital verificada no "Testar e descobrir" (S1): diferente → escritas
//      ADIADAS e uma descoberta não solicitada avisa o DFP (que revoga a homologação e abre a pendência);
//   4. escrita: ack ENTREGUE ANTES de chamar o SEI (sem diário local, um reinício no meio deixa o evento ENTREGUE e a rotina
//      o torna INCERTO em 26 h — nunca uma segunda execução automática de operação não idempotente); leitura: executa direto
//      (se cair, a reserva expira em 10 min e a leitura é repetida sem risco);
//   5. retornos pelo dfp_srv_integracao_retorno (UUIDs determinísticos: reenviar o mesmo retorno é inofensivo);
//   6. acesso negado pelo SEI → o banco pausa o conector; o resto do lote volta à fila (ADIAR, sem gastar entrega).
// Destino conferido ANTES de puxar a fila (SSRF): url_ws/url_wsdl são configuradas pelo município e esta função roda na nuvem
// com a chave de serviço — endereço local/privado (169.254.169.254, 10.x, 127.x…) ou nome que resolve para dentro é recusado
// e o conector fica PAUSADO com o motivo (pendência no painel). Servidor próprio na rede da prefeitura: DFP_WEBHOOK_REDE_INTERNA=sim.
// Orçamento de 100 s por execução (como o despachar-webhooks): o que não couber volta à fila. Envelopes e retornos são
// conferidos pelo MESMO JSON Schema v2 do agente (_shared/integracao/contrato.ts, lote D).
import { clienteServico, iguaisTempoConstante } from "../_shared/comum.ts";
import { resumoErros, validarEnvelopeSaida, validarRetorno } from "../_shared/integracao/contrato.ts";
import { enderecoPermitido, enderecoPermitidoResolvido } from "../_shared/integracao/rede.ts";
import {
  baixarWsdl, ClienteSei, type EnvelopeComando, type EnvelopeRetorno, ehEscrita, ExecutorSei, OperacoesSei, prepararInstancia, type RegistroChamada, urlDoWsdl,
} from "../_shared/sei/mod.ts";

// deno-lint-ignore no-explicit-any
type Resultado = { data: any; error: { message: string } | null };
/** o mínimo do cliente do Supabase que a função usa (o real ou um dublê nos testes) */
export interface AdminSei {
  rpc(nome: string, args: Record<string, unknown>): PromiseLike<Resultado>;
  from(tabela: string): {
    select(colunas: string): { eq(c: string, v: unknown): unknown };
  };
  storage: { from(bucket: string): { download(path: string): PromiseLike<{ data: Blob | null; error: { message: string } | null }> } };
}

export interface OpcoesSeiDireto {
  /** fetch para o SEI (testes: simulador) */
  fetch?: typeof fetch;
  /** só testes: aceita http:// (simulador local). Em produção o SEI é sempre https */
  permitirHttp?: boolean;
  orcamentoMs?: number;
  limitePorConector?: number;
  tempoLimiteSeiMs?: number;
  esperaReconciliacaoMs?: number;
  agora?: () => Date;
  /** só estes conectores (o corpo do pedido também pode trazer {"conector": "con_…"}) */
  conectores?: string[];
  log?: (linha: Record<string, unknown>) => void;
}

export interface ResumoConector {
  conector: string;
  puxados: number;
  executados: number;
  retornos: number;
  adiados: number;
  recusados: number;
  erros: string[];
}

interface Conector {
  id: string;
  tenant_id: string;
  sistema: string;
  modo: string;
  ativo: boolean;
  pausado_motivo: string | null;
  config: Record<string, unknown> | null;
}

function idCfg(x: unknown): string | null {
  if (typeof x === "string" || typeof x === "number") return String(x).trim() || null;
  if (x && typeof x === "object" && "id" in (x as Record<string, unknown>)) return String((x as Record<string, unknown>).id ?? "").trim() || null;
  return null;
}

function logPadrao(l: Record<string, unknown>) {
  console.log(JSON.stringify({ ts: new Date().toISOString(), funcao: "sei-direto", ...l }));
}

async function rpc(admin: AdminSei, nome: string, args: Record<string, unknown>): Promise<unknown> {
  const { data, error } = await admin.rpc(nome, args);
  if (error) throw new Error(`${nome}: ${error.message}`);
  return data;
}

async function ack(admin: AdminSei, conector: string, itens: Record<string, unknown>[]): Promise<void> {
  if (!itens.length) return;
  await rpc(admin, "dfp_srv_fila_ack", { p_conector: conector, p_itens: itens });
}

/** envia um retorno ao DFP; repete uma vez (o UUID é o mesmo: o DFP descarta duplicados) */
async function enviarRetorno(admin: AdminSei, conector: string, r: EnvelopeRetorno): Promise<Record<string, unknown>> {
  try {
    return await rpc(admin, "dfp_srv_integracao_retorno", { p_conector: conector, p_envelope: r }) as Record<string, unknown>;
  } catch (_e) {
    return await rpc(admin, "dfp_srv_integracao_retorno", { p_conector: conector, p_envelope: r }) as Record<string, unknown>;
  }
}

/** processa a fila de um conector SEI DIRETO */
export async function processarConector(admin: AdminSei, c: Conector, o: OpcoesSeiDireto, prazo: number): Promise<ResumoConector> {
  const log = o.log ?? logPadrao;
  const r: ResumoConector = { conector: c.id, puxados: 0, executados: 0, retornos: 0, adiados: 0, recusados: 0, erros: [] };
  if (!c.ativo || c.sistema !== "SEI" || c.modo !== "DIRETO" || c.pausado_motivo) return r;
  const cfg = (c.config ?? {}) as Record<string, unknown>;
  const urlWs = String(cfg.url_ws ?? "");
  if (!urlWs) {
    r.erros.push("conector sem url_ws");
    return r;
  }
  // destino da instância (e do WSDL) conferido antes de buscar a chave e de reservar qualquer evento
  if (!o.permitirHttp) {
    for (const [nome, url] of [["url_ws", urlWs], ["url_wsdl", String(cfg.url_wsdl ?? "")]] as const) {
      if (!url) continue;
      const end = o.fetch ? enderecoPermitido(url) : await enderecoPermitidoResolvido(url);
      if (end.ok) continue;
      const motivo = `${nome} do SEI recusada no modo direto: ${end.motivo} (o modo direto só fala com endereço público por https; SEI na rede interna usa o agente — modo PULL)`;
      r.erros.push(motivo.slice(0, 200));
      await rpc(admin, "dfp_srv_conector_pausar", { p_conector: c.id, p_motivo: motivo.slice(0, 400) }).catch((e) => r.erros.push(`pausar: ${(e as Error).message}`.slice(0, 200)));
      return r;
    }
  }
  let chave: string;
  try {
    chave = String(await rpc(admin, "dfp_srv_sei_chave", { p_conector: c.id }) ?? "");
    if (!chave) throw new Error("chave de acesso do SEI não cadastrada");
  } catch (e) {
    r.erros.push(`chave: ${(e as Error).message}`.slice(0, 200));
    return r;
  }
  let envelopes: EnvelopeComando[];
  try {
    const d = await rpc(admin, "dfp_srv_fila_pull", { p_conector: c.id, p_limite: o.limitePorConector ?? 10 });
    envelopes = (Array.isArray(d) ? d : d ? [d] : []) as EnvelopeComando[];
  } catch (e) {
    r.erros.push(`fila: ${(e as Error).message}`.slice(0, 200));
    return r;
  }
  r.puxados = envelopes.length;
  if (!envelopes.length) return r;
  const baixar = () => baixarWsdl(urlDoWsdl(cfg.url_wsdl as string, urlWs), { fetch: o.fetch, permitirHttp: o.permitirHttp });
  // o WSDL só é conferido se há algo além da descoberta (que baixa e compara por conta própria). A impressão homologada é a
  // vigente no conector (a do envelope, decidida no pull, ou a da configuração); sem ela nenhuma ESCRITA sai (S1)
  const doEnvelope = envelopes.map((e) => (e as unknown as Record<string, unknown>).contrato_wsdl_sha256).find((x) => typeof x === "string" && /^[0-9a-f]{64}$/.test(x)) as string | undefined;
  const prep = envelopes.some((e) => e.evento !== "sei.descoberta_solicitada")
    ? await prepararInstancia({ baixar, esperadoSha256: doEnvelope ?? (cfg.contrato_wsdl_sha256 as string) ?? null, exigirEsperado: envelopes.some((e) => ehEscrita(e.evento)) })
    : undefined;
  const cliente = new ClienteSei({
    urlWs, siglaSistema: String(cfg.sigla_sistema ?? "DFP"), chaveAcesso: chave, contrato: prep?.contrato, fetch: o.fetch, permitirHttp: o.permitirHttp,
    tempoLimiteMs: o.tempoLimiteSeiMs ?? 45_000,
    registrar: (x: RegistroChamada) => log({ conector: c.id, ...x }),
  });
  const orgao = (cfg.orgao ?? {}) as Record<string, unknown>;
  const executor = new ExecutorSei({
    ops: new OperacoesSei(cliente), agora: o.agora, esperaReconciliacaoMs: o.esperaReconciliacaoMs, siglaSistema: String(cfg.sigla_sistema ?? "DFP"),
    instancia: prep,
    descoberta: { baixarWsdl: baixar, orgaoSigla: (orgao.sigla as string) ?? null, idUnidade: idCfg(cfg.unidade_geradora), idOrgao: (orgao.id_orgao as string) ?? null },
    obterPdf: async (documentoId, papel) => {
      const info = await rpc(admin, "dfp_srv_integracao_pdf", { p_conector: c.id, p_documento_id: documentoId, p_papel: papel }) as Record<string, string>;
      const { data, error } = await admin.storage.from(info.bucket).download(info.path);
      if (error || !data) throw new Error(`arquivo do documento indisponível no armazenamento: ${error?.message ?? "vazio"}`);
      return { bytes: new Uint8Array(await data.arrayBuffer()), sha256: info.sha256, nome: info.nome };
    },
    registrar: (x) => log({ conector: c.id, ...x }),
  });
  let parar = false;
  for (const env of envelopes) {
    if (parar || Date.now() > prazo) {
      // fora do orçamento (ou conector pausado por acesso negado): volta à fila sem gastar entrega
      try {
        await ack(admin, c.id, [{ evento_uuid: env.evento_uuid, status: "ADIAR", adiar_segundos: 30, codigo: parar ? "SEI_ACESSO_NEGADO" : "ORCAMENTO", motivo: parar ? "conector pausado" : "orçamento da execução esgotado" }]);
        r.adiados++;
      } catch (e) {
        r.erros.push(`ack ADIAR: ${(e as Error).message}`.slice(0, 200));
      }
      continue;
    }
    // mesmo contrato do agente (JSON Schema v2, lote D) + as regras do executor
    let inv = executor.validar(env);
    if (!inv) {
      const esq = validarEnvelopeSaida(env);
      if (!esq.ok) inv = { codigo: "ESQUEMA_INVALIDO", motivo: `envelope fora do contrato v2: ${resumoErros(esq.erros)}`.slice(0, 480) };
    }
    if (inv) {
      await ack(admin, c.id, [{ evento_uuid: env.evento_uuid, status: "REJEITADO", codigo: inv.codigo, motivo: inv.motivo }]).catch((e) => r.erros.push(String(e).slice(0, 200)));
      r.recusados++;
      continue;
    }
    if (ehEscrita(env.evento) && !prep?.bloqueio) {
      // entrega confirmada ANTES de gravar no SEI: sem confirmação, nada é executado (a reserva expira e o evento volta)
      try {
        await ack(admin, c.id, [{ evento_uuid: env.evento_uuid, status: "ENTREGUE" }]);
      } catch (e) {
        r.erros.push(`ack ENTREGUE: ${(e as Error).message}`.slice(0, 200));
        continue;
      }
    }
    const t0 = Date.now();
    const res = await executor.executar(env);
    r.executados++;
    log({ conector: c.id, evento: env.evento, evento_uuid: env.evento_uuid, duracao_ms: Date.now() - t0, resultado: res.resumo });
    if (res.ack) {
      await ack(admin, c.id, [{ evento_uuid: env.evento_uuid, status: "REJEITADO", codigo: res.ack.codigo, motivo: res.ack.motivo }]).catch((e) => r.erros.push(String(e).slice(0, 200)));
      r.recusados++;
    }
    for (const ret of res.retornos) {
      try {
        validarRetorno("SEI", ret);
      } catch (e) {
        // defeito do executor: o banco ainda confere e guarda o retorno (reaplicável); fica registrado para correção
        log({ conector: c.id, evento: ret.evento, aviso: "retorno fora do esquema v2", erro: String((e as Error).message).slice(0, 300) });
      }
      try {
        const x = await enviarRetorno(admin, c.id, ret);
        r.retornos++;
        if (x && x.resultado === "REJEITADO") log({ conector: c.id, evento: ret.evento, aviso: "retorno não aplicado pelo DFP", erro: String(x.erro ?? "").slice(0, 200) });
      } catch (e) {
        r.erros.push(`retorno ${ret.evento}: ${(e as Error).message}`.slice(0, 200));
      }
      if (ret.evento === "sei.operacao_rejeitada" && ret.dados.classe === "ACESSO") parar = true;
    }
    if (res.adiar) {
      await ack(admin, c.id, [{ evento_uuid: env.evento_uuid, status: "ADIAR", adiar_segundos: res.adiar.segundos, codigo: res.adiar.codigo, motivo: res.adiar.motivo }])
        .catch((e) => r.erros.push(String(e).slice(0, 200)));
      r.adiados++;
    }
  }
  return r;
}

export async function tratar(req: Request, admin: AdminSei, o: OpcoesSeiDireto = {}): Promise<Response> {
  const resp = (s: number, x: unknown) => new Response(JSON.stringify(x), { status: s, headers: { "Content-Type": "application/json; charset=utf-8" } });
  const segredo = Deno.env.get("DFP_CRON_SECRET") ?? "";
  if (!segredo || !iguaisTempoConstante(req.headers.get("x-dfp-cron-secret") ?? "", segredo)) return resp(401, { error: "não autorizado" });
  if (req.method !== "POST") return resp(405, { error: "método não permitido" });
  const inicio = Date.now();
  const prazo = inicio + (o.orcamentoMs ?? 100_000);
  let filtro = o.conectores;
  try {
    const corpo = await req.text();
    if (corpo.length > 4096) return resp(413, { error: "pedido grande demais" });
    if (corpo.trim()) {
      const j = JSON.parse(corpo) as Record<string, unknown>;
      if (typeof j.conector === "string" && /^[A-Za-z0-9_-]{3,80}$/.test(j.conector)) filtro = [j.conector];
    }
  } catch {
    return resp(400, { error: "corpo inválido" });
  }
  // deno-lint-ignore no-explicit-any
  const q = admin.from("dfp_conectores").select("id, tenant_id, sistema, modo, ativo, pausado_motivo, config") as any;
  const { data, error } = await q.eq("sistema", "SEI").eq("modo", "DIRETO").eq("ativo", true);
  if (error) return resp(500, { error: "falha ao listar os conectores" });
  const conectores = ((data ?? []) as Conector[]).filter((c) => !filtro || filtro.includes(c.id));
  const resumos: ResumoConector[] = [];
  for (const c of conectores) {
    if (Date.now() > prazo) break;
    try {
      resumos.push(await processarConector(admin, c, o, prazo));
    } catch (e) {
      resumos.push({ conector: c.id, puxados: 0, executados: 0, retornos: 0, adiados: 0, recusados: 0, erros: [String((e as Error).message ?? e).slice(0, 200)] });
    }
  }
  return resp(200, { conectores: resumos.length, duracao_ms: Date.now() - inicio, resumos });
}

if (import.meta.main) Deno.serve((req: Request) => tratar(req, clienteServico() as unknown as AdminSei));
