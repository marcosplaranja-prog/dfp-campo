// Edge Function "ferias" (verify_jwt = false; autentica dentro).
//   POST {action: "emitir_ci", pedido_id}  — sessão do servidor (JWT): gera o PDF oficial da CI com as duas assinaturas,
//        guarda no armazenamento, registra o SHA-256 e envia por e-mail ao servidor (uma vez). Repetir devolve o mesmo PDF.
//   POST {action: "alertas"}               — agendador (cabeçalho x-dfp-cron-secret = DFP_CRON_SECRET): gera os avisos
//        D-1 de início e término (deduplicados no banco) e envia os e-mails pendentes.
// E-mail: Resend (RESEND_API_KEY + DFP_EMAIL_FROM); fora de produção vai só para DFP_EMAIL_SANDBOX_PARA; sem chave = SIMULADO.
import {
  AMBIENTE, base64DeBytes, cabecalhosCors, clienteServico, ErroHttp, exigirModulo, exigirServidor, iguaisTempoConstante, json, origemPermitida, sha256Hex,
} from "../_shared/comum.ts";
import { emailValido, semControle } from "../_shared/email_seguro.ts";
import { type DadosCi, montarPdfCi } from "../_shared/ci_pdf.ts";

type StatusEmail = "ENVIADO" | "SIMULADO" | "FALHA" | "NAO_APLICA";

export async function enviarEmail(para: string, assunto: string, texto: string, anexo?: { nome: string; bytes: Uint8Array }): Promise<StatusEmail> {
  if (!emailValido(para)) return "NAO_APLICA";
  const chave = Deno.env.get("RESEND_API_KEY") ?? "";
  const remetente = semControle(Deno.env.get("DFP_EMAIL_FROM") ?? "", 200);
  const provedor = (Deno.env.get("DFP_EMAIL_PROVEDOR") ?? (chave ? "resend" : "simulado")).toLowerCase();
  if (provedor === "simulado" || !chave || !remetente) return "SIMULADO";
  const destino = AMBIENTE === "producao" ? para : (Deno.env.get("DFP_EMAIL_SANDBOX_PARA") ?? "");
  if (!emailValido(destino)) return "SIMULADO";
  const r = await fetch("https://api.resend.com/emails", {
    method: "POST",
    headers: { "Authorization": `Bearer ${chave}`, "Content-Type": "application/json" },
    body: JSON.stringify({
      from: remetente, to: [destino], subject: semControle(assunto, 160), text: texto,
      ...(anexo ? { attachments: [{ filename: anexo.nome, content: base64DeBytes(anexo.bytes) }] } : {}),
    }),
  }).catch(() => null);
  return r && r.ok ? "ENVIADO" : "FALHA";
}

async function emitirCi(req: Request, p: Record<string, unknown>) {
  const admin = clienteServico();
  const { servidor } = await exigirServidor(req, admin);
  await exigirModulo(admin, servidor.tenant_id, "escalas_ferias");
  const id = String(p.pedido_id ?? "");
  if (!/^[0-9a-f-]{36}$/i.test(id)) throw new ErroHttp(400, "Pedido inválido.");
  const { data: ci, error } = await admin.rpc("dfp_srv_ferias_ci", { p_id: id });
  if (error || !ci || ci.tenant_id !== servidor.tenant_id) throw new ErroHttp(404, "Pedido não encontrado.");
  if (ci.status !== "APROVADA") throw new ErroHttp(409, "A CI só é emitida depois da confirmação da chefia.");
  if (servidor.role === "fiscal" && ci.solicitante.id !== servidor.id && ci.aprovador?.id !== servidor.id) throw new ErroHttp(403, "Sem permissão para esta CI.");

  if (ci.ci_pdf_path) {
    const { data: arq } = await admin.storage.from("dfp-documentos").download(ci.ci_pdf_path);
    if (!arq) throw new ErroHttp(500, "PDF da CI não encontrado.");
    const bytes = new Uint8Array(await arq.arrayBuffer());
    return { pdf_base64: base64DeBytes(bytes), sha256: await sha256Hex(bytes), pdf_path: ci.ci_pdf_path, email: "JA_ENVIADO" };
  }
  const bytes = await montarPdfCi(ci as DadosCi);
  const sha = await sha256Hex(bytes);
  const caminho = `${ci.tenant_id}/ci/${String(ci.ci_numero).split("-")[1]}/${ci.ci_numero}_${ci.id}.pdf`;
  const up = await admin.storage.from("dfp-documentos").upload(caminho, bytes, { contentType: "application/pdf", upsert: false });
  if (up.error && !/exist|duplicate/i.test(up.error.message || "")) throw new ErroHttp(500, "Falha ao guardar o PDF da CI.");
  await admin.rpc("dfp_srv_ferias_ci_pdf", { p_id: ci.id, p_path: caminho, p_sha256: sha });
  const org = semControle(`${ci.municipio?.orgao ?? ""} ${ci.municipio?.nome ?? ""}`, 120);
  const status = await enviarEmail(ci.solicitante.email, `${ci.ci_numero} — férias confirmadas`,
    [`Olá, ${ci.solicitante.nome}.`, "", `Suas férias de ${ci.inicio.split("-").reverse().join("/")} a ${ci.fim.split("-").reverse().join("/")} foram confirmadas por ${ci.aprovador.nome}.`,
      `Segue em anexo a ${ci.ci_numero}, assinada eletronicamente por você e pela chefia (código verificador ${ci.ci_codigo}).`,
      `SHA-256 do PDF: ${sha}`, "", org].join("\n"),
    { nome: `${ci.ci_numero}.pdf`, bytes });
  if (ci.notificacao_id) await admin.rpc("dfp_srv_notificacao_email", { p_id: ci.notificacao_id, p_status: status });
  return { pdf_base64: base64DeBytes(bytes), sha256: sha, pdf_path: caminho, email: status };
}

async function alertas(req: Request) {
  const segredo = Deno.env.get("DFP_CRON_SECRET") ?? "";
  if (!segredo || !iguaisTempoConstante(req.headers.get("x-dfp-cron-secret") ?? "", segredo)) throw new ErroHttp(401, "Não autorizado.");
  const admin = clienteServico();
  const { data, error } = await admin.rpc("dfp_srv_ferias_alertas", { p_data: null });
  if (error) throw new ErroHttp(500, "Falha ao gerar os avisos.");
  const contagem: Record<string, number> = {};
  for (const n of (data?.emails_pendentes ?? []) as { id: string; email: string; titulo: string; mensagem: string }[]) {
    const st = await enviarEmail(n.email, n.titulo, `${n.titulo}\n\n${n.mensagem}\n\n(Aviso automático do DFP Campo)`);
    await admin.rpc("dfp_srv_notificacao_email", { p_id: n.id, p_status: st });
    contagem[st] = (contagem[st] ?? 0) + 1;
  }
  return { geradas: data?.geradas ?? 0, emails: contagem };
}

if (import.meta.main) {
  Deno.serve(async (req: Request) => {
    if (req.method === "OPTIONS") return new Response("ok", { headers: cabecalhosCors(req) });
    if (req.method !== "POST") return json(req, 405, { ok: false, error: "Método não permitido." });
    if (!origemPermitida(req)) return json(req, 403, { ok: false, error: "Origem não autorizada." });
    try {
      const p = await req.json().catch(() => ({})) as Record<string, unknown>;
      const acao = String(p.action ?? "");
      if (acao === "emitir_ci") return json(req, 200, { ok: true, data: await emitirCi(req, p) });
      if (acao === "alertas") return json(req, 200, { ok: true, data: await alertas(req) });
      throw new ErroHttp(400, "Ação não permitida.");
    } catch (e) {
      const status = e instanceof ErroHttp ? e.status : 500;
      if (!(e instanceof ErroHttp)) console.error("ferias:", e);
      return json(req, status, { ok: false, error: e instanceof ErroHttp ? e.message : "Erro interno." });
    }
  });
}
