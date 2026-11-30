// Obtém o Comprovante de ciência e entrega de um ato (nº + código [+ município]): devolve o arquivo já gravado ou gera,
// grava em {tenant}/ciencia/{doc}_comprovante_{sha16}.pdf e registra UMA vez (dfp_srv_comprovante_registrar, idempotente).
// Usado pelo validador público (validar-documento, ação "comprovante") e pela página de confirmação (confirmar-recebimento).
// Quem chama é responsável pelo limite de tentativas (o validador usa dfp_validar_documento antes).
import type { SupabaseClient } from "npm:@supabase/supabase-js@2";
import { base64DeBytes, sha256Hex } from "./comum.ts";
import { MODELO_COMPROVANTE, montarComprovante } from "./comprovante_ciencia.ts";
import { fusoValido } from "./pdf_escritor.ts";

export type RespostaComprovante =
  | { status: "ok"; pdf_base64: string; sha256: string; numero: string; gerado_em?: string; demonstracao?: boolean; fuso?: string }
  | { status: "sem_ciencia"; entrega_situacao?: string | null }
  | { status: "nao_confere" }
  | { status: "erro"; motivo: string };

const BUCKET = "dfp-documentos";

async function baixar(admin: SupabaseClient, caminho: string): Promise<Uint8Array | null> {
  const { data, error } = await admin.storage.from(BUCKET).download(caminho);
  if (error || !data) return null;
  return new Uint8Array(await data.arrayBuffer());
}

export async function obterComprovante(admin: SupabaseClient, numero: string, codigo: string, municipio: string | null): Promise<RespostaComprovante> {
  const { data, error } = await admin.rpc("dfp_srv_comprovante_dados", {
    p_numero: numero.slice(0, 40), p_codigo: codigo.slice(0, 40), p_municipio: municipio ? municipio.slice(0, 41) : null,
  });
  if (error) {
    console.error("comprovante (dados):", error.message);
    return { status: "erro", motivo: "não foi possível ler os registros da ciência" };
  }
  // deno-lint-ignore no-explicit-any
  const d = (data ?? {}) as Record<string, any>;
  if (d.status === "nao_confere") return { status: "nao_confere" };
  if (d.status !== "ok") return { status: "sem_ciencia", entrega_situacao: d.entrega_situacao ?? null };
  // fuso do município: o PDF já sai com as datas nele; a página usa o mesmo para mostrar gerado_em
  const fuso = fusoValido(d.fuso);

  // já existe: devolve o mesmo arquivo (gravação única), conferindo a integridade
  if (d.existente?.path) {
    const bytes = await baixar(admin, String(d.existente.path));
    if (!bytes) return { status: "erro", motivo: "arquivo do comprovante não encontrado no armazenamento" };
    const sha = await sha256Hex(bytes);
    if (sha !== String(d.existente.sha256 ?? "").toLowerCase()) {
      console.error("comprovante: SHA-256 do arquivo não confere com o registro", d.numero_comprovante);
      return { status: "erro", motivo: "o arquivo do comprovante não confere com o registro — avise a administração" };
    }
    return { status: "ok", pdf_base64: base64DeBytes(bytes), sha256: sha, numero: d.numero_comprovante, gerado_em: d.existente.gerado_em, demonstracao: d.demonstracao === true, fuso };
  }

  // primeira vez: gera, grava e registra
  const pdf = await montarComprovante(d);
  const sha = await sha256Hex(pdf);
  const caminho = `${d.tenant_id}/ciencia/${d.documento_id}_comprovante_${sha.slice(0, 16)}.pdf`;
  const up = await admin.storage.from(BUCKET).upload(caminho, pdf, { contentType: "application/pdf", upsert: false });
  if (up.error && !/exist|duplicate/i.test(up.error.message || "")) {
    console.error("comprovante (upload):", up.error.message);
    return { status: "erro", motivo: "não foi possível gravar o comprovante" };
  }
  const { data: reg, error: e2 } = await admin.rpc("dfp_srv_comprovante_registrar", {
    p_ciencia_id: d.ciencia_id, p_path: caminho, p_sha256: sha, p_modelo: MODELO_COMPROVANTE,
  });
  if (e2 || !reg) {
    console.error("comprovante (registro):", e2?.message);
    return { status: "erro", motivo: "não foi possível registrar o comprovante" };
  }
  // deno-lint-ignore no-explicit-any
  const r = reg as Record<string, any>;
  if (String(r.sha256) !== sha) {
    // outra requisição registrou antes (corrida): vale o registrado; o arquivo desta requisição é descartado
    await admin.storage.from(BUCKET).remove([caminho]).then(() => {}, () => {});
    const outro = await baixar(admin, String(r.path));
    if (!outro || (await sha256Hex(outro)) !== String(r.sha256)) return { status: "erro", motivo: "comprovante registrado não encontrado" };
    return { status: "ok", pdf_base64: base64DeBytes(outro), sha256: String(r.sha256), numero: r.numero, gerado_em: r.gerado_em, demonstracao: d.demonstracao === true, fuso };
  }
  return { status: "ok", pdf_base64: base64DeBytes(pdf), sha256: sha, numero: r.numero ?? d.numero_comprovante, gerado_em: r.gerado_em, demonstracao: d.demonstracao === true, fuso };
}
