// Edge Function "sei-retorno" (verify_jwt = false) — retorno do middleware SEI do município (conector SEI no modo PUSH).
// 2.14: migrada para o contrato v2 SEM quebrar o middleware atual (síntese §5.5; corrige o B8 e a CRITICA E18):
//
// MODO v2 (padrão): autenticação do conector — cabeçalhos X-DFP-Conector, X-DFP-Nonce e X-DFP-Assinatura
//   (t=<unix>,v1=<hex de HMAC(segredo do conector, "<t>.<nonce>.POST /sei-retorno.<corpo>")>), janela de ±300 s, nonce único.
//   O município vem do conector (nunca do corpo). Corpo aceito:
//   (a) envelope v2 de retorno do SEI (igual ao do integracao-retorno: sei.documento_assinado, sei.documento_registrado, …);
//   (b) o corpo ANTIGO {documento_id, protocolo, assinante, assinante_sigla?, assinante_id_usuario?, assinado_em} — convertido
//       em envelope v2 "sei.documento_assinado" (acao ASSINATURA, legado:true) com evento_uuid determinístico e conteúdo estável
//       (repetir o mesmo aviso = IGNORADO_DUPLICADO). Sem a sigla do fiscal emitente no SEI a autoria não é reconhecida (L-05): vai à chefia.
//   Tudo segue para dfp_srv_integracao_retorno (caixa de entrada idempotente) e a resposta sai assinada.
//
// MODO LEGADO (transição, DESLIGADO por padrão — CRITICA E18): HMAC só do corpo com o segredo GLOBAL DFP_SEI_SEGREDO
//   (cabeçalho x-dfp-assinatura: <hex>), aceito só enquanto DFP_SEI_LEGADO_ATE=AAAA-MM-DD não passou e essa data estiver a no
//   máximo 30 dias de hoje (data mais longe = recusado). O banco recusa o legado no município que já tem conector SEI v2 ativo.
import { cabecalhosCors, clienteServico, ErroHttp, hmacSha256Hex, iguaisTempoConstante, json } from "../_shared/comum.ts";
import { autenticarConector, type ClienteRpc, erroDoBanco, lerCorpoLimitado, lerJsonObjeto, responder, responderErro } from "../_shared/integracao/auth.ts";
import { CABECALHO_CONECTOR, caminhoCanonico, uuidDeterministico } from "../_shared/integracao/assinatura.ts";
import { ErroContrato, LIMITES, validarRetorno } from "../_shared/integracao/contrato.ts";

const LEGADO_MAX_DIAS = 30;

/** O modo legado está liberado hoje? (data configurada, não vencida e no máximo 30 dias à frente) */
export function legadoLiberado(ate = Deno.env.get("DFP_SEI_LEGADO_ATE") ?? "", hoje = new Date()): { ok: boolean; motivo: string } {
  const v = ate.trim();
  if (!v) return { ok: false, motivo: "modo legado desligado (DFP_SEI_LEGADO_ATE não configurado)" };
  if (!/^\d{4}-\d{2}-\d{2}$/.test(v) || Number.isNaN(Date.parse(v + "T00:00:00Z"))) return { ok: false, motivo: "DFP_SEI_LEGADO_ATE inválido (use AAAA-MM-DD)" };
  const fim = Date.parse(v + "T23:59:59-03:00");
  if (fim < hoje.getTime()) return { ok: false, motivo: `modo legado encerrado em ${v}` };
  if (fim - hoje.getTime() > (LEGADO_MAX_DIAS + 1) * 86400_000) {
    return { ok: false, motivo: `DFP_SEI_LEGADO_ATE além de ${LEGADO_MAX_DIAS} dias: o modo legado só vale como transição curta` };
  }
  return { ok: true, motivo: "" };
}

/** Converte o corpo antigo do middleware no envelope v2 sei.documento_assinado (contrato com o lote C). */
export async function envelopeDoLegado(conector: string, p: Record<string, unknown>): Promise<Record<string, unknown>> {
  const doc = String(p.documento_id ?? "").trim();
  const protocolo = String(p.protocolo ?? "").trim();
  const assinadoEm = p.assinado_em ? String(p.assinado_em) : null;
  const assinatura: Record<string, unknown> = { nome: String(p.assinante ?? "").slice(0, 200), data_hora: assinadoEm };
  if (p.assinante_sigla) assinatura.sigla = String(p.assinante_sigla).slice(0, 100);
  if (p.assinante_id_usuario !== undefined && p.assinante_id_usuario !== null) assinatura.id_usuario = String(p.assinante_id_usuario).slice(0, 40);
  return {
    versao: 2,
    evento_uuid: await uuidDeterministico(`sei-retorno-legado|${conector}|${doc}|${protocolo}|${assinadoEm ?? ""}`),
    evento: "sei.documento_assinado",
    entidade: doc ? { tipo: "documento", id: doc } : null,
    dados: { documento_formatado: protocolo || null, acao: "ASSINATURA", legado: true, assinaturas: [assinatura] },
  };
}

async function tratarV2(req: Request, admin: ClienteRpc): Promise<Response> {
  const auth = await autenticarConector(req, admin, { corpoMax: LIMITES.retorno, modos: ["PUSH"], sistemas: ["SEI"] });
  if (!auth.ok) return auth.resposta;
  const ctx = auth.ctx;
  try {
    const corpo = lerJsonObjeto(ctx.corpo);
    if (corpo === null || !ctx.corpo.trim()) return await responderErro(ctx, 400, "JSON_INVALIDO", "O corpo deve ser um objeto JSON.");
    const env = "versao" in corpo || "evento" in corpo ? corpo : await envelopeDoLegado(ctx.conector_id, corpo);
    try {
      validarRetorno("SEI", env);
    } catch (e) {
      if (e instanceof ErroContrato) return await responderErro(ctx, 400, e.codigo, e.message, { detalhes: e.erros.slice(0, 25) });
      throw e;
    }
    const { data, error } = await admin.rpc("dfp_srv_integracao_retorno", { p_conector: ctx.conector_id, p_envelope: env });
    if (error) {
      const e = erroDoBanco(error);
      return await responderErro(ctx, e.status, e.codigo, e.mensagem);
    }
    return await responder(ctx, 200, { ok: true, ...(data as Record<string, unknown>) });
  } catch (e) {
    console.error(JSON.stringify({ nivel: "erro", msg: "sei-retorno v2", conector: ctx.conector_id, erro: String((e as Error)?.message ?? e).slice(0, 300) }));
    return await responderErro(ctx, 500, "ERRO_INTERNO", "Erro interno.");
  }
}

async function tratarLegado(req: Request, admin: ClienteRpc): Promise<Response> {
  try {
    const lib = legadoLiberado();
    const segredo = Deno.env.get("DFP_SEI_SEGREDO") ?? "";
    const corpo = await lerCorpoLimitado(req, 8192);
    if (corpo === null) throw new ErroHttp(413, "Pedido muito grande.");
    const assinatura = (req.headers.get("x-dfp-assinatura") ?? "").toLowerCase();
    // sem o legado liberado, recusa SEM conferir (mesma resposta de assinatura inválida: não revela a configuração)
    if (!lib.ok || !segredo || !iguaisTempoConstante(assinatura, await hmacSha256Hex(segredo, corpo))) {
      if (!lib.ok && segredo) console.warn(JSON.stringify({ nivel: "aviso", msg: "sei-retorno legado recusado", motivo: lib.motivo }));
      throw new ErroHttp(401, "Não autorizado.");
    }
    const p = JSON.parse(corpo || "{}") as Record<string, unknown>;
    const { data, error } = await admin.rpc("dfp_srv_sei_assinatura", {
      p_tenant: String(p.tenant_id ?? ""), p_documento_id: String(p.documento_id ?? ""), p_protocolo: String(p.protocolo ?? ""),
      p_assinante: String(p.assinante ?? ""), p_assinado_em: p.assinado_em ? String(p.assinado_em) : null,
    });
    if (error) throw new ErroHttp(error.code === "42501" ? 403 : 400, error.message.replace(/^DFP:\s*/, ""));
    return json(req, 200, { ok: true, data, aviso: `modo legado: migre o middleware para o contrato v2 (cabeçalho ${CABECALHO_CONECTOR}) até ${Deno.env.get("DFP_SEI_LEGADO_ATE")}` });
  } catch (e) {
    const status = e instanceof ErroHttp ? e.status : 500;
    return json(req, status, { ok: false, error: e instanceof ErroHttp ? e.message : "Erro interno." });
  }
}

/** Tratamento do pedido (exportado para os testes de integração, que injetam o cliente de serviço). */
export async function tratar(req: Request, admin: ClienteRpc): Promise<Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cabecalhosCors(req) });
  if (req.method !== "POST") return json(req, 405, { ok: false, error: "Método não permitido." });
  if (caminhoCanonico(new URL(req.url)) !== "/sei-retorno") return json(req, 404, { ok: false, codigo: "ROTA_DESCONHECIDA", error: "Rota: POST /sei-retorno." });
  // com o cabeçalho do conector → contrato v2; sem ele → legado (se liberado)
  if (req.headers.get(CABECALHO_CONECTOR)) return await tratarV2(req, admin);
  return await tratarLegado(req, admin);
}

if (import.meta.main) Deno.serve((req: Request) => tratar(req, clienteServico() as unknown as ClienteRpc));
