// Edge Function "conferir-qsa" (verify_jwt = true; exige sessão de servidor e o módulo campo_core).
// Na entrega pessoal a PJ, o fiscal confere se o recebedor que se diz REPRESENTANTE LEGAL consta do QSA (quadro de sócios e
// administradores) nos dados abertos do CNPJ — diligência, não certidão. Grava a prova (dfp_srv_recebedor_prova; o banco
// calcula o HMAC do CPF) e devolve o resultado com o prova_id, que o app envia em dfp_entrega_presencial (qsa_prova_id).
//   POST {documento_id, nome, cpf} → {ok, resultado CONFERE|NAO_CONFERE|NAO_CONFERIDO, prova_id, fonte, socios[{nome, qualificacao}]}
// No município de demonstração nunca consulta a rede (QSA fictício). Falha de rede → NAO_CONFERIDO.
import { cabecalhosCors, clienteServico, ErroHttp, exigirModulo, exigirServidor, json, origemPermitida } from "../_shared/comum.ts";
import { cnpjNormalizado, cpfValido, FONTE_QSA, provaParaBanco, qsaDoRecebedor } from "../_shared/qsa.ts";

const MENSAGENS: Record<string, string> = {
  CONFERE: "Confere: o recebedor consta do QSA com poder de administração (dados abertos do CNPJ).",
  NAO_CONFERE: "Não confere: o nome e o CPF informados não constam do QSA. Receba de outra pessoa com poderes, peça o ato constitutivo ou use AR.",
  NAO_CONFERIDO: "Não foi possível conferir (serviço fora do ar, QSA sem CPF ou sócio sem poder de administração). Anexe a foto do ato constitutivo (o cartão CNPJ não prova poderes) ou peça a assinatura com e-CNPJ.",
};

type Admin = ReturnType<typeof clienteServico>;

/** Tratamento do pedido (exportado para os testes de integração, que injetam o cliente de serviço). */
export async function tratar(req: Request, admin: Admin): Promise<Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cabecalhosCors(req) });
  if (req.method !== "POST") return json(req, 405, { ok: false, error: "Método não permitido." });
  if (!origemPermitida(req)) return json(req, 403, { ok: false, error: "Origem não autorizada." });
  try {
    if (Number(req.headers.get("content-length") ?? "0") > 8192) throw new ErroHttp(413, "Pedido muito grande.");
    const p = await req.json().catch(() => ({})) as Record<string, unknown>;
    const { servidor, authId } = await exigirServidor(req, admin);
    await exigirModulo(admin, servidor.tenant_id, "campo_core");
    const docId = String(p.documento_id ?? "").slice(0, 80);
    const nome = String(p.nome ?? "").replace(/\s+/g, " ").trim().slice(0, 160);
    const cpf = String(p.cpf ?? "").replace(/\D/g, "").slice(0, 11);
    if (!docId) throw new ErroHttp(400, "Documento não informado.");
    if (nome.length < 5 || !/\S+\s+\S+/.test(nome)) throw new ErroHttp(400, "Informe o nome completo do recebedor.");
    if (!cpfValido(cpf)) throw new ErroHttp(400, "CPF do recebedor inválido.");

    const { data: doc } = await admin.from("dfp_documentos").select("id, tenant_id, fiscal_id, cnpj, status_doc")
      .eq("id", docId).eq("tenant_id", servidor.tenant_id).maybeSingle();
    if (!doc) throw new ErroHttp(404, "Documento não encontrado.");
    if (doc.fiscal_id !== servidor.id && servidor.role === "fiscal") throw new ErroHttp(403, "Sem permissão para este documento.");
    const cnpj = cnpjNormalizado(doc.cnpj ?? "");
    if (!/^[0-9A-Z]{12}\d{2}$/.test(cnpj)) throw new ErroHttp(409, "A conferência de QSA vale só para ato de pessoa jurídica (com CNPJ).");

    const prova = await qsaDoRecebedor(admin, servidor.tenant_id, cnpj, nome, cpf);
    const { data: provaId, error } = await admin.rpc("dfp_srv_recebedor_prova", {
      p_auth_uid: authId, p_documento_id: doc.id, p_tipo: "QSA_DADOS_ABERTOS", p_cpf: cpf, p_resultado: provaParaBanco(prova),
    });
    if (error) throw new ErroHttp(400, error.message.replace(/^DFP:\s*/, ""));
    return json(req, 200, {
      ok: true, resultado: prova.resultado, prova_id: provaId, fonte: FONTE_QSA, mensagem: MENSAGENS[prova.resultado],
      demonstracao: prova.demonstracao, consultado_em: prova.consultado_em, qualificacao: prova.qualificacao || null,
      // só nomes e qualificação (o CPF mascarado dos sócios não volta ao aparelho)
      socios: prova.socios.map((s) => ({ nome: s.nome, qualificacao: s.qualificacao })),
      ...(prova.erro ? { aviso: "O serviço de dados abertos não respondeu; resultado: não conferido." } : {}),
    });
  } catch (e) {
    const status = e instanceof ErroHttp ? e.status : 500;
    if (!(e instanceof ErroHttp)) console.error("conferir-qsa:", e);
    return json(req, status, { ok: false, error: e instanceof ErroHttp ? e.message : "Erro interno." });
  }
}

if (import.meta.main) Deno.serve((req: Request) => tratar(req, clienteServico()));
