// Edge Function pública "validar-documento" (verify_jwt = false).
// Confere nº + código verificador (com limite de tentativas por IP e por número) e,
// se autêntico, devolve um link temporário (10 min) para baixar o PDF oficial do bucket privado.
import { cabecalhosCors, clienteServico, json } from "../_shared/comum.ts";

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cabecalhosCors(req) });
  if (!["GET", "POST"].includes(req.method)) return json(req, 405, { status: "metodo_invalido" });

  let numero = "";
  let codigo = "";
  if (req.method === "GET") {
    const u = new URL(req.url);
    numero = u.searchParams.get("validar") ?? u.searchParams.get("numero") ?? "";
    codigo = u.searchParams.get("cod") ?? u.searchParams.get("codigo") ?? "";
  } else {
    const p = await req.json().catch(() => ({})) as Record<string, string>;
    numero = String(p.numero ?? "");
    codigo = String(p.codigo ?? "");
  }
  const ip = (req.headers.get("cf-connecting-ip") ?? req.headers.get("x-forwarded-for") ?? "").split(",")[0].trim();

  const admin = clienteServico();
  const { data, error } = await admin.rpc("dfp_validar_documento", { p_numero: numero.slice(0, 40), p_codigo: codigo.slice(0, 40), p_ip: ip.slice(0, 64) });
  if (error) return json(req, 500, { status: "erro_interno" });

  const r = data as Record<string, unknown>;
  if (r?.status === "autentico" && r.pdf_disponivel) {
    const { data: doc } = await admin.from("dfp_documentos")
      .select("pdf_path, pdf_assinado_path, numero_doc")
      .eq("numero_doc", String(r.numero)).eq("codigo_verificacao", codigo.toUpperCase().replace(/[^A-Z0-9]/g, ""))
      .maybeSingle();
    const caminho = doc?.pdf_assinado_path || doc?.pdf_path;
    if (caminho) {
      const { data: link } = await admin.storage.from("dfp-documentos").createSignedUrl(caminho, 600, { download: `${doc!.numero_doc}.pdf` });
      if (link?.signedUrl) (r as Record<string, unknown>).pdf_url_temporaria = link.signedUrl;
    }
  }
  return json(req, 200, r);
});
