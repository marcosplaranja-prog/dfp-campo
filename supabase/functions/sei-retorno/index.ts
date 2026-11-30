// Edge Function "sei-retorno" (verify_jwt = false; autenticação por HMAC-SHA256 do corpo com DFP_SEI_SEGREDO).
// O middleware do município (conector do tipo SEI) recebe o evento "documento.assinatura_sei_solicitada", inclui o PDF no
// processo do SEI e o põe em bloco de assinatura. Quando o agente assina no SEI, o middleware chama esta função:
//   POST {tenant_id, documento_id, protocolo, assinante, assinado_em}   cabeçalho x-dfp-assinatura: <hex do HMAC do corpo>
// e o documento passa a "assinado pelo SEI" (pronto para entrega). Sem DFP_SEI_SEGREDO a função recusa tudo.
import { cabecalhosCors, clienteServico, ErroHttp, hmacSha256Hex, iguaisTempoConstante, json } from "../_shared/comum.ts";

if (import.meta.main) {
  Deno.serve(async (req: Request) => {
    if (req.method === "OPTIONS") return new Response("ok", { headers: cabecalhosCors(req) });
    if (req.method !== "POST") return json(req, 405, { ok: false, error: "Método não permitido." });
    try {
      const segredo = Deno.env.get("DFP_SEI_SEGREDO") ?? "";
      const corpo = await req.text();
      if (corpo.length > 8192) throw new ErroHttp(413, "Pedido muito grande.");
      const assinatura = (req.headers.get("x-dfp-assinatura") ?? "").toLowerCase();
      if (!segredo || !iguaisTempoConstante(assinatura, await hmacSha256Hex(segredo, corpo))) throw new ErroHttp(401, "Não autorizado.");
      const p = JSON.parse(corpo || "{}") as Record<string, unknown>;
      const { data, error } = await clienteServico().rpc("dfp_srv_sei_assinatura", {
        p_tenant: String(p.tenant_id ?? ""), p_documento_id: String(p.documento_id ?? ""), p_protocolo: String(p.protocolo ?? ""),
        p_assinante: String(p.assinante ?? ""), p_assinado_em: p.assinado_em ? String(p.assinado_em) : null,
      });
      if (error) throw new ErroHttp(400, error.message.replace(/^DFP:\s*/, ""));
      return json(req, 200, { ok: true, data });
    } catch (e) {
      const status = e instanceof ErroHttp ? e.status : 500;
      return json(req, status, { ok: false, error: e instanceof ErroHttp ? e.message : "Erro interno." });
    }
  });
}
