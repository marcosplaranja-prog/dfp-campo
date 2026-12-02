// Autenticação dos conectores nas Edge Functions de integração (integracao-fila, integracao-retorno, integracao-pdf,
// sei-retorno v2) — contrato v2, síntese §2.3 + CRITICA E18. Sem dependência do supabase-js: recebe qualquer cliente com
// .rpc() (o de serviço em produção; um dublê nos testes).
//
// Ordem das verificações (cada uma só depois da anterior):
//   1. método POST; cabeçalhos X-DFP-Conector, X-DFP-Nonce e X-DFP-Assinatura bem formados ............ 405 / 401 NAO_AUTENTICADO
//   2. corpo dentro do limite da rota (lido em fluxo, sem confiar no Content-Length) ................. 413 CORPO_GRANDE_DEMAIS
//   3. HMAC conferido com o segredo atual OU o anterior (rotação: o anterior vale 24 h) — conector inexistente
//      é tratado como assinatura inválida, com o mesmo custo de tempo ............................... 401 ASSINATURA_INVALIDA
//   4. carimbo dentro da janela (±300 s ou config.janela_assinatura_s); fora dela e com HMAC válido, o desvio
//      é gravado (dfp_srv_integracao_relogio) e a resposta traz agora_servidor ......................... 401 FORA_DA_JANELA
//   5. conector ativo, módulo do sistema no plano do município, modo/sistema aceitos pela rota ........ 403
//   6. nonce inédito — gravado SÓ AQUI, depois do HMAC (E18: pedido forjado não enche a tabela);
//      a gravação marca o contato do agente ........................................................ 401 NONCE_REPETIDO
// Respostas a pedidos autenticados saem assinadas com o segredo que conferiu (o agente confere: proxy TLS na prefeitura).
import {
  CABECALHO_AGORA,
  CABECALHO_ASSINATURA,
  CABECALHO_CONECTOR,
  CABECALHO_NONCE,
  agoraUnix,
  assinarResposta,
  caminhoCanonico,
  conferirHmac,
  JANELA_PADRAO_S,
  lerCabecalhoAssinatura,
  mensagemPedido,
  RE_CONECTOR,
  RE_NONCE,
} from "./assinatura.ts";
import type { CodigoTransporte, Modo, Sistema } from "./contrato.ts";

/** Erro devolvido pelo cliente (supabase-js: {message, code = SQLSTATE, details, hint}). */
export interface ErroRpc {
  message: string;
  code?: string;
  details?: string | null;
  hint?: string | null;
}
/** Mínimo do cliente de serviço usado aqui (supabase-js ou dublê de teste). */
export interface ClienteRpc {
  rpc(nome: string, args?: Record<string, unknown>): PromiseLike<{ data: unknown; error: ErroRpc | null }>;
}

export interface OpcoesAuth {
  /** Tamanho máximo do corpo (bytes). */
  corpoMax: number;
  /** Modos de conexão aceitos pela rota (ex.: integracao-fila só PULL). */
  modos: Modo[];
  /** Sistemas aceitos (padrão: ECIDADE e SEI). */
  sistemas?: Sistema[];
  /** Relógio (testes). */
  agora?: () => number;
}

export interface ContextoConector {
  conector_id: string;
  tenant_id: string;
  sistema: Sistema;
  modo: Modo;
  pausado_motivo: string | null;
  versao_contrato: number;
  /** segredo que conferiu (assina a resposta) — nunca sai da função */
  segredo: string;
  /** true quando conferiu com o segredo anterior (rotação em andamento) */
  segredo_anterior: boolean;
  nonce: string;
  metodo: string;
  caminho: string;
  corpo: string;
  desvio_s: number;
}

export type ResultadoAuth = { ok: true; ctx: ContextoConector } | { ok: false; resposta: Response };

const CABECALHOS_JSON = { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" };

/** Resposta de erro SEM assinatura (pedido não autenticado). */
export function respostaErro(status: number, codigo: CodigoTransporte, mensagem: string, extra: Record<string, unknown> = {}): Response {
  return new Response(JSON.stringify({ ok: false, codigo, erro: mensagem, ...extra }), {
    status,
    headers: { ...CABECALHOS_JSON, [CABECALHO_AGORA]: String(agoraUnix()) },
  });
}

/** Resposta assinada (pedido autenticado): X-DFP-Assinatura sobre "<t>.<nonce>.RESPOSTA <status> <caminho>.<corpo>". */
export async function responder(ctx: ContextoConector, status: number, corpo: unknown, extraCab: Record<string, string> = {}): Promise<Response> {
  const texto = JSON.stringify(corpo);
  const assinatura = await assinarResposta({ segredo: ctx.segredo, nonce: ctx.nonce, status, caminho: ctx.caminho, corpo: texto });
  return new Response(texto, {
    status,
    headers: { ...CABECALHOS_JSON, ...extraCab, [CABECALHO_ASSINATURA]: assinatura, [CABECALHO_AGORA]: String(agoraUnix()) },
  });
}

export function responderErro(ctx: ContextoConector, status: number, codigo: CodigoTransporte, mensagem: string, extra: Record<string, unknown> = {}) {
  return responder(ctx, status, { ok: false, codigo, erro: mensagem, ...extra });
}

/** Lê o corpo em fluxo até o limite (não confia no Content-Length). null = passou do limite. */
export async function lerCorpoLimitado(req: Request, max: number): Promise<string | null> {
  const cl = Number(req.headers.get("content-length") ?? "0");
  if (Number.isFinite(cl) && cl > max) return null;
  if (!req.body) return "";
  const leitor = req.body.getReader();
  const partes: Uint8Array[] = [];
  let total = 0;
  while (true) {
    const { done, value } = await leitor.read();
    if (done) break;
    total += value.byteLength;
    if (total > max) {
      try {
        await leitor.cancel();
      } catch { /* conexão já fechada */ }
      return null;
    }
    partes.push(value);
  }
  const tudo = new Uint8Array(total);
  let p = 0;
  for (const x of partes) {
    tudo.set(x, p);
    p += x.byteLength;
  }
  return new TextDecoder("utf-8", { fatal: false }).decode(tudo);
}

/** Erro do banco → HTTP. Mensagens "DFP: ESQUEMA_INVALIDO: …" e "DFP: CONTRATO_VERSAO_NAO_SUPORTADA: …" → 400 com o código;
 *  42501 → 403; 22023 → 400; o resto → 503 (o agente repete: as RPCs são idempotentes). */
export function erroDoBanco(e: ErroRpc, codigo403: CodigoTransporte = "PROIBIDO"): { status: number; codigo: CodigoTransporte; mensagem: string } {
  const msg = String(e.message ?? "").replace(/^DFP:\s*/, "").slice(0, 500);
  const m = /^(ESQUEMA_INVALIDO|CONTRATO_VERSAO_NAO_SUPORTADA):\s*(.*)$/s.exec(msg);
  if (m) return { status: 400, codigo: m[1] as CodigoTransporte, mensagem: m[2] || m[1] };
  if (e.code === "42501") return { status: 403, codigo: codigo403, mensagem: msg };
  if (e.code === "22023" || e.code === "22P02" || e.code === "23514") return { status: 400, codigo: "ESQUEMA_INVALIDO", mensagem: msg };
  return { status: 503, codigo: "INDISPONIVEL", mensagem: "Banco indisponível no momento. Tente novamente." };
}

// desvio de relógio informado por conector neste isolado (evita uma RPC por pedido; o banco guarda o último valor):
// grava na hora quando o desvio passa de 60 s ou quando volta ao normal depois de um desvio grande (fecha a pendência
// RELOGIO_DESSINCRONIZADO); no resto, no máximo a cada 10 min por conector.
const ultimoRelogio = new Map<string, { ms: number; desvio: number }>();
const RELOGIO_INTERVALO_MS = 10 * 60_000;
const RELOGIO_LIMITE_S = 60;

async function registrarRelogio(admin: ClienteRpc, conector: string, desvio: number): Promise<void> {
  const ult = ultimoRelogio.get(conector);
  const grande = Math.abs(desvio) > RELOGIO_LIMITE_S;
  const normalizou = !!ult && Math.abs(ult.desvio) > RELOGIO_LIMITE_S && !grande;
  if (!grande && !normalizou && ult && Date.now() - ult.ms < RELOGIO_INTERVALO_MS) return;
  ultimoRelogio.set(conector, { ms: Date.now(), desvio });
  try {
    await admin.rpc("dfp_srv_integracao_relogio", { p_conector: conector, p_desvio_s: Math.round(desvio) });
  } catch { /* melhor esforço: a medição não pode derrubar o pedido */ }
}

interface DadosAutenticacao {
  existe: boolean;
  conector_id?: string;
  tenant_id?: string;
  sistema?: Sistema;
  modo?: Modo;
  ativo?: boolean;
  pausado_motivo?: string | null;
  versao_contrato?: number;
  segredo?: string | null;
  segredo_anterior?: string | null;
  modulo_ativo?: boolean;
  janela_s?: number;
}

/** Autentica o pedido de um conector. Em caso de falha devolve a Response pronta (sem assinatura). */
export async function autenticarConector(req: Request, admin: ClienteRpc, o: OpcoesAuth): Promise<ResultadoAuth> {
  const agora = o.agora ?? agoraUnix;
  if (req.method !== "POST") return { ok: false, resposta: respostaErro(405, "METODO_NAO_PERMITIDO", "Use POST.") };
  const conector = (req.headers.get(CABECALHO_CONECTOR) ?? "").trim();
  const nonce = (req.headers.get(CABECALHO_NONCE) ?? "").trim();
  const assinatura = lerCabecalhoAssinatura(req.headers.get(CABECALHO_ASSINATURA));
  if (!RE_CONECTOR.test(conector) || !RE_NONCE.test(nonce) || !assinatura) {
    return { ok: false, resposta: respostaErro(401, "NAO_AUTENTICADO", "Pedido sem os cabeçalhos de autenticação do conector (X-DFP-Conector, X-DFP-Nonce, X-DFP-Assinatura).", { agora_servidor: agora() }) };
  }
  const corpo = await lerCorpoLimitado(req, o.corpoMax);
  if (corpo === null) return { ok: false, resposta: respostaErro(413, "CORPO_GRANDE_DEMAIS", `Corpo acima de ${Math.round(o.corpoMax / 1024)} KB.`) };

  const { data, error } = await admin.rpc("dfp_srv_integracao_autenticar", { p_conector: conector });
  if (error) return { ok: false, resposta: respostaErro(503, "INDISPONIVEL", "Banco indisponível no momento. Tente novamente.") };
  const a = (data ?? { existe: false }) as DadosAutenticacao;
  const caminho = caminhoCanonico(new URL(req.url));
  const metodo = req.method.toUpperCase();
  // 3. HMAC (com o segredo atual e o anterior; conector inexistente/sem segredo → segredos ausentes, mesmo custo)
  const segredos = a.existe ? [a.segredo ?? null, a.segredo_anterior ?? null] : [null, null];
  const i = await conferirHmac(segredos, mensagemPedido(assinatura.t, nonce, metodo, caminho, corpo), assinatura.v1);
  if (i < 0) {
    return { ok: false, resposta: respostaErro(401, "ASSINATURA_INVALIDA", "Assinatura do pedido não confere.", { agora_servidor: agora() }) };
  }
  // 4. janela do carimbo
  const janela = Number(a.janela_s ?? JANELA_PADRAO_S) || JANELA_PADRAO_S;
  const desvio = assinatura.t - agora();
  if (Math.abs(desvio) > janela) {
    await registrarRelogio(admin, conector, desvio);
    return {
      ok: false,
      resposta: respostaErro(401, "FORA_DA_JANELA", `Carimbo de tempo fora da janela de ±${janela} s: acerte o relógio do servidor do agente (NTP).`, {
        agora_servidor: agora(),
        desvio_s: desvio,
      }),
    };
  }
  // 5. estado do conector, módulo do plano, modo e sistema aceitos pela rota
  if (!a.ativo) return { ok: false, resposta: respostaErro(403, "CONECTOR_INATIVO", "Conector desativado no DFP.") };
  if (!a.modulo_ativo) {
    return { ok: false, resposta: respostaErro(403, "MODULO_INATIVO", "Módulo de integração não incluído no plano do município (ou contrato inativo).") };
  }
  const sistemas = o.sistemas ?? ["ECIDADE", "SEI"];
  if (!a.sistema || !sistemas.includes(a.sistema) || !a.modo || !o.modos.includes(a.modo)) {
    return {
      ok: false,
      resposta: respostaErro(403, "MODO_NAO_PERMITIDO", `Esta rota atende conectores ${sistemas.join("/")} no modo ${o.modos.join("/")} (o conector é ${a.sistema ?? "?"} ${a.modo ?? "?"}).`),
    };
  }
  // 6. nonce inédito (gravado só agora, depois do HMAC — E18); marca o contato do agente
  const n = await admin.rpc("dfp_srv_nonce_registrar", { p_conector: conector, p_nonce: nonce });
  if (n.error) return { ok: false, resposta: respostaErro(503, "INDISPONIVEL", "Banco indisponível no momento. Tente novamente.") };
  if (n.data !== true) {
    return { ok: false, resposta: respostaErro(401, "NONCE_REPETIDO", "Nonce já usado (pedido repetido): gere um nonce novo a cada pedido.", { agora_servidor: agora() }) };
  }
  await registrarRelogio(admin, conector, desvio);
  return {
    ok: true,
    ctx: {
      conector_id: conector,
      tenant_id: String(a.tenant_id ?? ""),
      sistema: a.sistema,
      modo: a.modo,
      pausado_motivo: a.pausado_motivo ?? null,
      versao_contrato: Number(a.versao_contrato ?? 2),
      segredo: String(segredos[i]),
      segredo_anterior: i === 1,
      nonce,
      metodo,
      caminho,
      corpo,
      desvio_s: desvio,
    },
  };
}

/** JSON do corpo (corpo vazio = {}). null = JSON inválido ou não objeto. */
export function lerJsonObjeto(corpo: string): Record<string, unknown> | null {
  if (!corpo.trim()) return {};
  try {
    const v = JSON.parse(corpo);
    return v && typeof v === "object" && !Array.isArray(v) ? v as Record<string, unknown> : null;
  } catch {
    return null;
  }
}

/** Para testes: esquece as medições de relógio deste isolado. */
export function _limparCacheRelogio(): void {
  ultimoRelogio.clear();
}
