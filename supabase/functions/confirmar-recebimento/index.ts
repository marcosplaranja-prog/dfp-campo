// Edge Function "confirmar-recebimento" (verify_jwt = false; o token de 256 bits é a credencial, uso único).
// A página pública do app (?confirmar=<token>) chama:
//   POST {acao: "consultar", token}                 → mostra qual documento é (não grava nada; robôs que abrem links não confirmam)
//   POST {acao: "confirmar", token, cpf?, nome?}     → registra a CIÊNCIA:
//        - e-mail oficial: evento RECEBIMENTO_CONFIRMADO + ciência EMAIL_CONFIRMADO;
//        - QR mostrado pelo fiscal (entrega pessoal): só com o CPF do recebedor identificado (assinatura eletrônica simples,
//          com data, hora, IP e navegador); WhatsApp: ciência WHATSAPP_CONFIRMADO;
//   POST {acao: "baixar", token}                    → (gov.br/ICP do recebedor) devolve o PDF oficial para ser assinado;
//   POST {acao: "enviar_assinado", token, pdf_base64} → confere a assinatura gov.br/ICP-Brasil, se o arquivo contém o documento
//        oficial e se o CPF do certificado é o do recebedor identificado; só então registra a ciência.
import { AMBIENTE, base64DeBytes, cabecalhosCors, clienteServico, ipCliente, json, origemPermitida, sha256Hex } from "../_shared/comum.ts";
import { semControle, tokenFormatoValido } from "../_shared/email_seguro.ts";
import { verificarPdfAssinado } from "../_shared/assinatura_pdf.ts";
import { RAIZES_CONFIANCA } from "../_shared/raizes_confianca.ts";

const MAX_PDF = 12 * 1024 * 1024;

function raizes(): string[] {
  const extra = Deno.env.get("DFP_RAIZES_CONFIANCA_PEM") ?? "";
  return [...RAIZES_CONFIANCA.map((r) => r.pem), ...(extra ? [extra] : [])];
}
function exigirCadeia(): boolean {
  const v = (Deno.env.get("DFP_ASSINATURA_EXIGIR_CADEIA") ?? "").toLowerCase();
  if (v === "sim" || v === "true") return true;
  if (v === "nao" || v === "false") return false;
  return AMBIENTE === "producao";
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cabecalhosCors(req) });
  if (req.method !== "POST") return json(req, 405, { status: "metodo_invalido" });
  if (!origemPermitida(req)) return json(req, 403, { status: "origem_nao_autorizada" });
  if (Number(req.headers.get("content-length") ?? "0") > MAX_PDF * 1.4 + 4096) return json(req, 413, { status: "arquivo_grande" });
  const p = await req.json().catch(() => ({})) as Record<string, unknown>;
  const token = String(p.token ?? "");
  if (!tokenFormatoValido(token)) return json(req, 200, { status: "invalido" });
  const admin = clienteServico();
  const hash = await sha256Hex(token);
  const evidencias = { ip: ipCliente(req), navegador: semControle(req.headers.get("user-agent") ?? "", 200), nome_declarado: semControle(p.nome ?? "", 120) };

  // 1) e-mail oficial (token criado no envio pelo servidor)
  const { data: t } = await admin.from("dfp_comunicacoes_tokens").select("*").eq("token_sha256", hash).maybeSingle();
  if (t) {
    if (new Date(t.expira_em) < new Date()) return json(req, 200, { status: "invalido" });
    const { data: doc } = await admin.from("dfp_documentos").select("tipo, numero_doc, codigo_verificacao, razao_social, tenant_id, status_doc")
      .eq("id", t.documento_id).eq("tenant_id", t.tenant_id).maybeSingle();
    const { data: ten } = await admin.from("dfp_tenants").select("nome_municipio, sigla_orgao").eq("id", t.tenant_id).maybeSingle();
    const info = {
      tipo: doc?.tipo, numero: doc?.numero_doc, contribuinte: doc?.razao_social, situacao: doc?.status_doc, canal: "EMAIL",
      orgao: `${ten?.sigla_orgao ?? ""} • ${ten?.nome_municipio ?? ""}`, municipio: t.tenant_id, codigo: doc?.codigo_verificacao,
    };
    if (t.usado_em) return json(req, 200, { status: "ja_confirmado", confirmado_em: t.usado_em, ...info });
    if (p.acao !== "confirmar") return json(req, 200, { status: "pendente", ...info });
    const agora = new Date().toISOString();
    const { data: marcado } = await admin.from("dfp_comunicacoes_tokens").update({ usado_em: agora })
      .eq("token_sha256", hash).is("usado_em", null).select("token_sha256").maybeSingle();
    if (!marcado) return json(req, 200, { status: "ja_confirmado", ...info });
    const { data: ev } = await admin.from("dfp_comunicacoes_eventos").insert({
      tenant_id: t.tenant_id, comunicacao_id: t.comunicacao_id, documento_id: t.documento_id, tipo: "RECEBIMENTO_CONFIRMADO",
      origem: "CONTRIBUINTE", id_externo: `token:${hash.slice(0, 32)}`, ocorrido_em: agora, detalhes: evidencias,
    }).select("id, hash_registro_sha256").single();
    if (ev?.id) await admin.rpc("dfp_srv_ciencia_email", { p_documento_id: t.documento_id, p_evento_id: ev.id });
    return json(req, 200, { status: "confirmado", confirmado_em: agora, protocolo: ev?.hash_registro_sha256 ?? null, ...info });
  }

  // 2) entrega pessoal (QR do fiscal) e WhatsApp — regras no banco
  const acao = String(p.acao ?? "consultar");
  if (acao === "consultar" || acao === "confirmar") {
    const { data, error } = await admin.rpc("dfp_srv_ciencia_token", {
      p_token_sha256: hash, p_confirmar: acao === "confirmar", p_cpf: String(p.cpf ?? "").replace(/\D/g, "").slice(0, 11), p_evidencias: evidencias,
    });
    if (error) return json(req, 200, { status: "erro" });
    return json(req, 200, data);
  }

  // 3) recebedor assina com gov.br / ICP-Brasil
  const { data: dados } = await admin.rpc("dfp_srv_token_ciencia_dados", { p_token_sha256: hash });
  if (!dados || !dados.valido || dados.canal !== "PRESENCIAL_GOVBR" || !dados.pdf_path) return json(req, 200, { status: "invalido" });
  const { data: arq } = await admin.storage.from("dfp-documentos").download(dados.pdf_path);
  if (!arq) return json(req, 200, { status: "erro" });
  const original = new Uint8Array(await arq.arrayBuffer());
  if (acao === "baixar") return json(req, 200, { status: "ok", pdf_base64: base64DeBytes(original) });
  if (acao !== "enviar_assinado") return json(req, 400, { status: "acao_invalida" });

  let bytes: Uint8Array;
  try {
    const b64 = String(p.pdf_base64 ?? "");
    bytes = Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
  } catch { return json(req, 200, { status: "arquivo_invalido" }); }
  if (!bytes.length || bytes.length > MAX_PDF) return json(req, 200, { status: "arquivo_invalido" });
  const r = await verificarPdfAssinado(bytes, { original, raizes: raizes(), exigirCadeia: exigirCadeia(), exigirOriginal: true });
  const ultima = r.assinaturas.find((a) => a.cobre_arquivo_inteiro) ?? r.assinaturas[r.assinaturas.length - 1];
  const motivos = [...r.motivos];
  const cpf = ultima?.assinante?.cpf ?? "";
  if (!cpf) motivos.push("O certificado não traz o CPF do titular: use a assinatura gov.br ou um certificado ICP-Brasil e-CPF.");
  else if ((await sha256Hex(cpf)) !== dados.cpf_sha256) motivos.push("O CPF de quem assinou não é o do recebedor identificado pelo fiscal.");
  if (r.status === "INVALIDA" || r.status === "SEM_ASSINATURA" || motivos.length > r.motivos.length) {
    return json(req, 200, { status: "assinatura_recusada", motivos });
  }
  const sha = await sha256Hex(bytes);
  const caminho = `${dados.tenant_id}/ciencia/${dados.documento_id}_termo_${sha.slice(0, 16)}.pdf`;
  const up = await admin.storage.from("dfp-documentos").upload(caminho, bytes, { contentType: "application/pdf", upsert: false });
  if (up.error && !/exist|duplicate/i.test(up.error.message || "")) return json(req, 200, { status: "erro" });
  const { data: reg, error } = await admin.rpc("dfp_srv_ciencia_assinada", {
    p_token_sha256: hash, p_path: caminho, p_sha256: sha, p_assinante: ultima?.assinante?.nome ?? "",
    p_emissor: ultima?.assinante?.emissor ?? "", p_status: r.status,
  });
  if (error) return json(req, 200, { status: "erro", motivo: error.message.replace(/^DFP:\s*/, "") });
  return json(req, 200, { ...reg, motivos: r.status === "VALIDA_SEM_CADEIA" ? r.motivos : [] });
});
