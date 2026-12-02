// Edge Function "integracao-pdf" (verify_jwt = false; autenticação própria do conector — contrato v2, síntese §5.5, corrige o B10).
// O executor do SEI (agente PULL ou middleware PUSH v2) busca o PDF do ato para incluir no processo:
//   POST /integracao-pdf {documento_id, papel?: "ATO" | "COMPROVANTE_CIENCIA"}
//   → 200 {ok, url (assinada, 5 min), expira_em, sha256, nome, assinado, papel}
//   → 403 MODO_NAO_PERMITIDO: conector que não é do SEI — o agente do e-Cidade NUNCA recebe o ato nem o comprovante de
//         ciência (lista fechada do tributário, L-01/L-08), mesmo com evento do documento em andamento
//   → 403 PDF_INDISPONIVEL: documento de outro município, ou SEM um sei.documento_registrar deste conector em andamento
//         (RESERVADO/ENTREGUE; ENVIANDO no PUSH) que mande incluir ESTE arquivo (mesmo documento e mesmo papel) — andamento,
//         verificação, evento incerto ou já concluído não liberam o PDF (o banco confere: dfp_srv_integracao_pdf)
//   → 404 PDF_INDISPONIVEL: documento sem PDF/comprovante
// O executor baixa pela URL e CONFERE o sha256 antes de enviar ao SEI. O caminho do arquivo nunca sai do bucket do município.
import { clienteServico } from "../_shared/comum.ts";
import { autenticarConector, type ClienteRpc, erroDoBanco, lerJsonObjeto, respostaErro, responder, responderErro } from "../_shared/integracao/auth.ts";
import { LIMITES, resumoErros, validarEsquema } from "../_shared/integracao/contrato.ts";
import { caminhoCanonico } from "../_shared/integracao/assinatura.ts";

/** Cliente com Storage (supabase-js ou dublê). */
export interface ClientePdf extends ClienteRpc {
  storage: {
    from(bucket: string): {
      createSignedUrl(path: string, segundos: number): PromiseLike<{ data: { signedUrl: string } | null; error: { message: string } | null }>;
    };
  };
}

export async function tratar(req: Request, admin: ClientePdf): Promise<Response> {
  const caminho = caminhoCanonico(new URL(req.url));
  if (caminho !== "/integracao-pdf") return respostaErro(404, "ROTA_DESCONHECIDA", "Rota: POST /integracao-pdf.");
  const auth = await autenticarConector(req, admin, { corpoMax: LIMITES.pedido_pdf, modos: ["PULL", "PUSH"], sistemas: ["SEI"] });
  if (!auth.ok) return auth.resposta;
  const ctx = auth.ctx;
  try {
    const corpo = lerJsonObjeto(ctx.corpo);
    if (corpo === null) return await responderErro(ctx, 400, "JSON_INVALIDO", "O corpo deve ser um objeto JSON.");
    const v = validarEsquema("transporte.schema.json#/$defs/pedido_pdf", corpo);
    if (!v.ok) return await responderErro(ctx, 400, "ESQUEMA_INVALIDO", `Pedido fora do contrato: ${resumoErros(v.erros)}`, { detalhes: v.erros });
    const papel = String(corpo.papel ?? "ATO");
    const { data, error } = await admin.rpc("dfp_srv_integracao_pdf", { p_conector: ctx.conector_id, p_documento_id: corpo.documento_id, p_papel: papel });
    if (error) {
      const e = erroDoBanco(error, "PDF_INDISPONIVEL");
      if (e.status === 400) return await responderErro(ctx, 404, "PDF_INDISPONIVEL", e.mensagem);
      return await responderErro(ctx, e.status, e.codigo, e.mensagem);
    }
    const a = (data ?? {}) as { bucket?: string; path?: string; sha256?: string | null; nome?: string; assinado?: boolean; papel?: string };
    // defesa em profundidade: só o bucket dos documentos e só a pasta do município do conector
    if (a.bucket !== "dfp-documentos" || !a.path || !a.path.startsWith(ctx.tenant_id + "/") || a.path.includes("..")) {
      console.error(JSON.stringify({ nivel: "erro", msg: "caminho de PDF fora da pasta do município", conector: ctx.conector_id, documento: corpo.documento_id }));
      return await responderErro(ctx, 403, "PDF_INDISPONIVEL", "Arquivo fora da área do município.");
    }
    const { data: u, error: eu } = await admin.storage.from(a.bucket).createSignedUrl(a.path, LIMITES.url_pdf_segundos);
    if (eu || !u?.signedUrl) return await responderErro(ctx, 503, "INDISPONIVEL", "Armazenamento indisponível no momento. Tente novamente.");
    return await responder(ctx, 200, {
      ok: true,
      url: u.signedUrl,
      expira_em: new Date(Date.now() + LIMITES.url_pdf_segundos * 1000).toISOString(),
      sha256: a.sha256 ?? null,
      nome: a.nome,
      assinado: !!a.assinado,
      papel: a.papel ?? papel,
    });
  } catch (e) {
    console.error(JSON.stringify({ nivel: "erro", msg: "integracao-pdf", conector: ctx.conector_id, erro: String((e as Error)?.message ?? e).slice(0, 300) }));
    return await responderErro(ctx, 500, "ERRO_INTERNO", "Erro interno.");
  }
}

if (import.meta.main) Deno.serve((req: Request) => tratar(req, clienteServico() as unknown as ClientePdf));
