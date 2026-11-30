// Edge Function "verificar-assinatura" (verify_jwt = true; exige sessão de servidor).
// O fiscal envia ao armazenamento o PDF assinado (gov.br / ICP-Brasil) e chama esta função. O SERVIDOR:
//   - baixa o arquivo e o PDF oficial emitido, calcula o SHA-256 (o hash do aparelho não é mais aceito);
//   - confere a assinatura (integridade, cobertura do arquivo, cadeia até raiz confiável, validade do certificado,
//     se contém exatamente o documento emitido e se o assinante é o fiscal responsável);
//   - só então registra a versão assinada (gravação única). Se recusar, apaga o arquivo enviado e explica o motivo.
// Variáveis: DFP_RAIZES_CONFIANCA_PEM (opcional), DFP_ASSINATURA_EXIGIR_CADEIA (sim|nao; padrão: sim em produção),
//            DFP_ASSINATURA_EXIGIR_ORIGINAL (sim|nao; padrão sim: o PDF assinado tem de conter, byte a byte, o PDF emitido).
import {
  AMBIENTE, cabecalhosCors, clienteServico, ErroHttp, exigirModulo, exigirServidor, json, origemPermitida, sha256Hex,
} from "../_shared/comum.ts";
import { semCpf, verificarPdfAssinado } from "../_shared/assinatura_pdf.ts";
import { RAIZES_CONFIANCA } from "../_shared/raizes_confianca.ts";

const MAX_BYTES = 15 * 1024 * 1024;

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

async function baixar(admin: ReturnType<typeof clienteServico>, caminho: string): Promise<Uint8Array> {
  const { data, error } = await admin.storage.from("dfp-documentos").download(caminho);
  if (error || !data) throw new ErroHttp(404, "Arquivo não encontrado no armazenamento.");
  if (data.size > MAX_BYTES) throw new ErroHttp(413, "PDF maior que 15 MB.");
  return new Uint8Array(await data.arrayBuffer());
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cabecalhosCors(req) });
  if (req.method !== "POST") return json(req, 405, { ok: false, error: "Método não permitido." });
  if (!origemPermitida(req)) return json(req, 403, { ok: false, error: "Origem não autorizada." });
  const admin = clienteServico();
  let caminho = "";
  try {
    const p = await req.json().catch(() => ({})) as Record<string, unknown>;
    const docId = String(p.documento_id ?? "").slice(0, 80);
    caminho = String(p.path ?? "").slice(0, 300);
    const { servidor, authId } = await exigirServidor(req, admin);
    await exigirModulo(admin, servidor.tenant_id, "campo_core");
    if (!docId || !caminho.startsWith(`${servidor.tenant_id}/`) || caminho.includes("..")) throw new ErroHttp(400, "Documento ou caminho inválido.");

    const { data: doc } = await admin.from("dfp_documentos")
      .select("id, tenant_id, numero_doc, fiscal_id, fiscal_nome, pdf_path, pdf_assinado_path, status_doc")
      .eq("id", docId).eq("tenant_id", servidor.tenant_id).maybeSingle();
    if (!doc) throw new ErroHttp(404, "Documento não encontrado.");
    if (doc.fiscal_id !== servidor.id && servidor.role === "fiscal") throw new ErroHttp(403, "Sem permissão para este documento.");
    if (doc.pdf_assinado_path) throw new ErroHttp(409, "Este documento já tem versão assinada registrada (gravação única).");

    const assinado = await baixar(admin, caminho);
    const original = doc.pdf_path ? await baixar(admin, doc.pdf_path) : null;
    const hash = await sha256Hex(assinado);
    const r = await verificarPdfAssinado(assinado, { original, nomeFiscal: doc.fiscal_nome, raizes: raizes(), exigirCadeia: exigirCadeia(),
      exigirOriginal: (Deno.env.get("DFP_ASSINATURA_EXIGIR_ORIGINAL") ?? "sim").toLowerCase() !== "nao" });
    const ultima = r.assinaturas.find((a) => a.cobre_arquivo_inteiro) ?? r.assinaturas[r.assinaturas.length - 1];

    const { data: reg, error } = await admin.rpc("dfp_srv_registrar_assinatura", {
      p_auth_uid: authId, p_documento_id: doc.id, p_pdf_path: caminho, p_hash_sha256: hash, p_status: r.status,
      p_resultado: semCpf(r), p_assinante: ultima?.assinante?.nome ?? "", p_data_assinatura: ultima?.data_assinatura ?? null,
    });
    if (error) throw new ErroHttp(400, error.message.replace(/^DFP:\s*/, ""));
    const aceito = (reg as Record<string, unknown>)?.aceito === true;
    if (!aceito) await admin.storage.from("dfp-documentos").remove([caminho]).then(() => {}, () => {});
    return json(req, 200, {
      ok: true, aceito, status: r.status, motivos: r.motivos, hash_sha256: hash,
      assinante: ultima?.assinante?.nome ?? null, emissor: ultima?.assinante?.emissor ?? null,
      data_assinatura: ultima?.data_assinatura ?? null, cadeia_conferida: r.status === "VALIDA",
      revogacao_consultada: false,
    });
  } catch (e) {
    const status = e instanceof ErroHttp ? e.status : 500;
    if (!(e instanceof ErroHttp)) console.error("verificar-assinatura:", e);
    return json(req, status, { ok: false, error: e instanceof ErroHttp ? e.message : "Erro interno." });
  }
});
