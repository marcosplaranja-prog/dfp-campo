// Edge Function "despachar-webhooks" (verify_jwt = false; protegida por DFP_CRON_SECRET no cabeçalho x-dfp-cron-secret).
// Processa a fila dfp_eventos_saida dos conectores no modo PUSH, no SERVIDOR: assina com HMAC-SHA256 (o segredo nunca vai ao
// app), envia com tempo limite e classifica a resposta (2.14 — corrige o B11; CRITICA E6):
//   2xx ............................ entregue: SUCESSO (webhook genérico) ou ENTREGUE (e-Cidade/SEI v2: a conclusão vem pelo
//                                    integracao-retorno; o próximo evento do mesmo documento espera)
//   409 ............................ já recebido antes (duplicado) = entregue
//   400, 422 e demais 4xx, 3xx ..... DEAD_LETTER imediato, com o trecho da resposta (repetir não resolve; redirecionamento
//                                    não é seguido)
//   401, 403 ....................... o endpoint recusou a credencial: o conector é PAUSADO (pendência no painel) e o evento
//                                    volta a PENDENTE sem gastar tentativa
//   404, 408, 425, 429, 5xx, rede .. nova tentativa com espera exponencial + variação aleatória, respeitando Retry-After;
//                                    DEAD_LETTER depois de 8 tentativas
// A reserva é atômica no banco (dfp_fila_reservar_eventos: FOR UPDATE SKIP LOCKED, só PUSH não pausado, em ordem por
// documento). Por defesa (E6), um evento de conector que não seja PUSH — ou pausado — volta à fila SEM gastar tentativa:
// nunca vira DEAD_LETTER aqui. O módulo do plano é conferido pelo sistema do conector (genérico: API e Webhooks; e-Cidade:
// Integração e-Cidade; SEI: Integração SEI). Corpo: v1 {id, evento, tenant_id, entidade_id, dados} (formato da 2.13) ou
// envelope v2 (dfp_srv_integracao_envelope), conferido contra o contrato antes de sair.
// Cabeçalhos: X-DFP-Assinatura: t=<unix>,v1=<hex(HMAC(segredo, "<t>.<corpo>"))>, X-DFP-Evento, X-DFP-Id, X-DFP-Evento-Id,
// X-DFP-Versao, Idempotency-Key (chave de idempotência estável). O receptor recusa |agora − t| > 300 s e X-DFP-Evento-Id repetido.
import { clienteServico, iguaisTempoConstante } from "../_shared/comum.ts";
import { assinarPush } from "../_shared/integracao/assinatura.ts";
import { LIMITES, MODULO_DO_SISTEMA, resumoErros, type Sistema, validarEnvelopeSaida } from "../_shared/integracao/contrato.ts";
import { enderecoPermitido, enderecoPermitidoResolvido } from "../_shared/integracao/rede.ts";

export const MAX_TENTATIVAS = 8;
const LOTE = 20;               // 20 × 8 s cabe com folga no tempo máximo de uma execução
const TEMPO_POR_ENVIO_MS = 8000;
const ORCAMENTO_MS = 100_000;  // para de enviar antes do limite da plataforma; o resto volta para a fila
const AGENTE_HTTP = "DFP-Campo-Webhooks/2.14";

export type Classe = "SUCESSO" | "DUPLICADO" | "DEFINITIVO" | "ACESSO" | "TRANSITORIO";

/** Classificação da resposta HTTP (0 = falha de rede ou tempo esgotado). */
export function classificar(status: number): Classe {
  if (status >= 200 && status < 300) return "SUCESSO";
  if (status === 409) return "DUPLICADO";
  if (status === 401 || status === 403) return "ACESSO";
  if (status === 0 || status === 404 || status === 408 || status === 425 || status === 429 || status >= 500) return "TRANSITORIO";
  return "DEFINITIVO"; // 400, 422, outros 4xx e 3xx (não seguimos redirecionamento)
}

/** Espera até a próxima tentativa (ms): exponencial (2^n min, teto de 6 h) com ±20% de variação; Retry-After (segundos ou
 *  data HTTP) prevalece quando maior, limitado a 24 h. Mínimo de 30 s. */
export function esperaRetentativa(tentativas: number, retryAfter: string | null, agora = Date.now(), aleatorio = Math.random): number {
  const baseMin = Math.min(360, 2 ** Math.max(1, tentativas));
  let ms = baseMin * 60_000 * (0.8 + 0.4 * aleatorio());
  if (retryAfter) {
    let ra = NaN;
    if (/^[0-9]{1,9}$/.test(retryAfter.trim())) ra = Number(retryAfter.trim()) * 1000;
    else {
      const d = Date.parse(retryAfter);
      if (!Number.isNaN(d)) ra = d - agora;
    }
    if (Number.isFinite(ra) && ra > ms) ms = ra;
  }
  return Math.round(Math.min(Math.max(ms, 30_000), 24 * 3600_000));
}

// Endereço do endpoint aceitável? (https, sem credenciais e — salvo DFP_WEBHOOK_REDE_INTERNA=sim — sem destino local/privado,
// nem pelo texto nem pela resolução do nome: evita usar o DFP para alcançar a rede interna, SSRF.) Regras em _shared/integracao/rede.ts.
export { enderecoPermitido };

/** Lê no máximo `max` bytes da resposta (o resto é descartado). */
async function trechoResposta(res: Response, max = 3500): Promise<string> {
  if (!res.body) return "";
  const leitor = res.body.getReader();
  const partes: Uint8Array[] = [];
  let total = 0;
  try {
    while (total < max) {
      const { done, value } = await leitor.read();
      if (done) break;
      partes.push(value);
      total += value.byteLength;
    }
  } catch { /* corpo interrompido: fica o que veio */ } finally {
    try {
      await leitor.cancel();
    } catch { /* já fechado */ }
  }
  const tudo = new Uint8Array(Math.min(total, max));
  let p = 0;
  for (const x of partes) {
    const n = Math.min(x.byteLength, tudo.length - p);
    if (n <= 0) break;
    tudo.set(x.subarray(0, n), p);
    p += n;
  }
  return new TextDecoder("utf-8", { fatal: false }).decode(tudo).replace(/�+$/, "");
}

/** Resposta guardada no evento (≤ 4 KB em JSON). */
function respostaGuardada(status: number, corpo: string, extra: Record<string, unknown> = {}): Record<string, unknown> {
  let c = corpo;
  let r = { origem: "push", http_status: status || null, corpo: c, ...extra };
  while (new TextEncoder().encode(JSON.stringify(r)).length > LIMITES.resposta_push && c.length > 0) {
    c = c.slice(0, Math.floor(c.length * 0.8));
    r = { ...r, corpo: c };
  }
  return r;
}

type Admin = ReturnType<typeof clienteServico>;
interface Conector {
  id: string;
  endpoint_url: string | null;
  metodo: string | null;
  ativo: boolean;
  sistema: Sistema;
  modo: string;
  pausado_motivo: string | null;
  versao_contrato: number | null;
}

export async function tratar(req: Request, admin: Admin): Promise<Response> {
  const segredoCron = Deno.env.get("DFP_CRON_SECRET") ?? "";
  if (!segredoCron || !iguaisTempoConstante(req.headers.get("x-dfp-cron-secret") ?? "", segredoCron)) {
    return new Response(JSON.stringify({ error: "não autorizado" }), { status: 401, headers: { "Content-Type": "application/json" } });
  }
  const inicio = Date.now();
  const { data: eventos, error } = await admin.rpc("dfp_fila_reservar_eventos", { p_lote: LOTE });
  if (error) return new Response(JSON.stringify({ error: error.message }), { status: 500, headers: { "Content-Type": "application/json" } });

  const c = { enviados: 0, entregues: 0, falhas: 0, adiados: 0, ignorados: 0, pausados: 0 };
  const moduloPorChave = new Map<string, boolean>();
  const conectores = new Map<string, Conector | null>();
  const segredos = new Map<string, string | null>();
  const destinos = new Map<string, { ok: boolean; motivo?: string }>();
  const pausadosNesta = new Set<string>();
  const agora = () => new Date().toISOString();
  const atualizar = (id: unknown, campos: Record<string, unknown>) => admin.from("dfp_eventos_saida").update({ ...campos, atualizado_em: agora() }).eq("id", id);
  const devolver = (id: unknown, motivo: string) => atualizar(id, { status: "PENDENTE", reservado_em: null, ultimo_erro: motivo });

  for (const ev of (eventos ?? []) as Record<string, unknown>[]) {
    if (Date.now() - inicio > ORCAMENTO_MS) {
      await atualizar(ev.id, { status: "PENDENTE", reservado_em: null });
      c.adiados++;
      continue;
    }
    const conId = String(ev.conector_id ?? "");
    if (!conectores.has(conId)) {
      const { data: con } = await admin.from("dfp_conectores")
        .select("id, endpoint_url, metodo, ativo, sistema, modo, pausado_motivo, versao_contrato").eq("id", conId).maybeSingle();
      conectores.set(conId, (con as Conector | null) ?? null);
    }
    const con = conectores.get(conId) ?? null;
    if (!con) {
      await atualizar(ev.id, { status: "DEAD_LETTER", reservado_em: null, ultimo_erro: "conector inexistente" });
      c.falhas++;
      continue;
    }
    // E6 (defesa): só PUSH, e não pausado — o resto volta à fila intacto (o agente PULL / sei-direto busca o seu)
    const sistema = (con.sistema ?? "GENERICO") as Sistema;
    if ((con.modo ?? "PUSH") !== "PUSH" || con.pausado_motivo || pausadosNesta.has(conId)) {
      await devolver(ev.id, con.pausado_motivo || pausadosNesta.has(conId) ? "conector pausado — aguardando" : "conector não é PUSH — devolvido à fila");
      c.ignorados++;
      continue;
    }
    // módulo do plano pelo sistema do conector (fail-closed)
    const slug = String(ev.tenant_id ?? "");
    const modulo = MODULO_DO_SISTEMA[sistema] ?? "api_webhooks";
    const chaveMod = `${slug}|${modulo}`;
    if (!moduloPorChave.has(chaveMod)) {
      const { data: tem } = await admin.rpc("dfp_srv_tem_modulo", { p_slug: slug, p_feature: modulo });
      moduloPorChave.set(chaveMod, tem === true);
    }
    if (!moduloPorChave.get(chaveMod)) {
      await atualizar(ev.id, { status: "DEAD_LETTER", reservado_em: null, ultimo_erro: `módulo ${modulo} inativo no município` });
      c.falhas++;
      continue;
    }
    if (!segredos.has(conId)) {
      const { data: seg } = await admin.from("dfp_conectores_segredos").select("hmac_secret").eq("conector_id", conId).maybeSingle();
      segredos.set(conId, (seg as { hmac_secret?: string | null } | null)?.hmac_secret ?? null);
    }
    const segredo = segredos.get(conId);
    if (!con.ativo || !segredo || !con.endpoint_url) {
      await atualizar(ev.id, { status: "DEAD_LETTER", reservado_em: null, ultimo_erro: "conector inativo, sem endpoint ou sem segredo" });
      c.falhas++;
      continue;
    }
    // destino conferido pelo texto e pela resolução do nome (uma vez por endereço nesta execução)
    let end = destinos.get(con.endpoint_url);
    if (!end) {
      end = await enderecoPermitidoResolvido(con.endpoint_url);
      destinos.set(con.endpoint_url, end);
    }
    if (!end.ok) {
      await atualizar(ev.id, { status: "DEAD_LETTER", reservado_em: null, ultimo_erro: `endpoint recusado: ${end.motivo}` });
      c.falhas++;
      continue;
    }
    // corpo: v2 (envelope do contrato) ou v1 (formato da 2.13). Evento v2 nunca vai a um receptor que declarou a versão 1.
    const v2 = Number(ev.versao ?? 1) >= 2;
    if (v2 && Number(con.versao_contrato ?? 1) < 2) {
      await atualizar(ev.id, { status: "DEAD_LETTER", reservado_em: null, ultimo_erro: "CONTRATO_VERSAO_NAO_SUPORTADA: evento v2 para conector na versão 1 do contrato (atualize o middleware)" });
      c.falhas++;
      continue;
    }
    const tentativas = Number(ev.tentativas ?? 0) + 1;
    let corpo: string;
    if (v2) {
      const { data: env, error: eEnv } = await admin.rpc("dfp_srv_integracao_envelope", { p_evento_id: ev.id });
      if (eEnv || !env) {
        await atualizar(ev.id, { status: "PENDENTE", reservado_em: null, ultimo_erro: "envelope indisponível — nova tentativa" });
        c.adiados++;
        continue;
      }
      const envelope = { ...(env as Record<string, unknown>), tentativa: tentativas };
      const val = validarEnvelopeSaida(envelope);
      if (!val.ok) {
        await atualizar(ev.id, { status: "DEAD_LETTER", reservado_em: null, ultimo_erro: `ESQUEMA_INVALIDO: fora do contrato v2 — ${resumoErros(val.erros, 3)}`.slice(0, 500) });
        c.falhas++;
        continue;
      }
      corpo = JSON.stringify(envelope);
    } else {
      corpo = JSON.stringify({ id: ev.id, evento: ev.evento_tipo, tenant_id: ev.tenant_id, entidade_id: ev.entidade_id, dados: ev.payload });
    }
    const cab: Record<string, string> = {
      "Content-Type": "application/json",
      "User-Agent": AGENTE_HTTP,
      "X-DFP-Evento": String(ev.evento_tipo),
      "X-DFP-Id": String(ev.id),
      "X-DFP-Versao": v2 ? "2" : "1",
      "X-DFP-Assinatura": await assinarPush(segredo, corpo),
    };
    if (ev.evento_uuid) cab["X-DFP-Evento-Id"] = String(ev.evento_uuid);
    const chave = String(ev.chave_idempotencia ?? ev.evento_uuid ?? ev.id);
    cab["Idempotency-Key"] = chave.replace(/[^\x20-\x7e]/g, "?").slice(0, 300);

    let httpStatus = 0;
    let trecho = "";
    let retryAfter: string | null = null;
    let erroRede = "";
    try {
      const ctrl = new AbortController();
      const timer = setTimeout(() => ctrl.abort(), TEMPO_POR_ENVIO_MS);
      try {
        const metodo = ["POST", "PUT", "PATCH"].includes(String(con.metodo ?? "").toUpperCase()) ? String(con.metodo).toUpperCase() : "POST";
        const res = await fetch(con.endpoint_url, { method: metodo, headers: cab, body: corpo, signal: ctrl.signal, redirect: "manual" });
        httpStatus = res.status;
        retryAfter = res.headers.get("retry-after");
        trecho = await trechoResposta(res);
      } finally {
        clearTimeout(timer);
      }
    } catch (e) {
      httpStatus = 0;
      erroRede = (e as Error).name === "AbortError" ? "tempo limite" : String((e as Error).message ?? e).slice(0, 200);
    }
    const classe = classificar(httpStatus);
    const resposta = respostaGuardada(httpStatus, trecho, erroRede ? { erro: erroRede } : {});
    const erroTxt = httpStatus ? `HTTP ${httpStatus}${trecho ? ": " + trecho.slice(0, 200) : ""}` : erroRede || "falha de rede";

    if (classe === "SUCESSO" || classe === "DUPLICADO") {
      const entregue = v2 && sistema !== "GENERICO";
      await atualizar(ev.id, {
        status: entregue ? "ENTREGUE" : "SUCESSO", tentativas, http_status: httpStatus, ultimo_erro: null, reservado_em: null, resposta,
        ...(entregue ? { entregue_em: agora() } : {}),
      });
      c.enviados++;
      if (entregue) c.entregues++;
    } else if (classe === "ACESSO") {
      // credencial recusada pelo endpoint: pausa o conector (pendência no painel) e devolve SEM gastar tentativa
      await admin.rpc("dfp_srv_conector_pausar", { p_conector: conId, p_motivo: `o endpoint recusou a credencial do DFP (HTTP ${httpStatus})` });
      pausadosNesta.add(conId);
      await atualizar(ev.id, { status: "PENDENTE", reservado_em: null, http_status: httpStatus, ultimo_erro: erroTxt.slice(0, 500), resposta });
      c.pausados++;
    } else if (classe === "DEFINITIVO") {
      await atualizar(ev.id, { status: "DEAD_LETTER", tentativas, http_status: httpStatus, reservado_em: null, ultimo_erro: erroTxt.slice(0, 500), resposta });
      c.falhas++;
    } else {
      const morto = tentativas >= MAX_TENTATIVAS;
      await atualizar(ev.id, {
        status: morto ? "DEAD_LETTER" : "PENDENTE", tentativas, http_status: httpStatus || null, ultimo_erro: erroTxt.slice(0, 500), reservado_em: null, resposta,
        proxima_tentativa_em: new Date(Date.now() + esperaRetentativa(tentativas, retryAfter)).toISOString(),
      });
      c.falhas++;
    }
  }
  return new Response(JSON.stringify({ processados: (eventos ?? []).length, ...c }), { headers: { "Content-Type": "application/json" } });
}

if (import.meta.main) Deno.serve((req: Request) => tratar(req, clienteServico()));
