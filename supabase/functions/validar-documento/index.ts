// Edge Function pública "validar-documento" (verify_jwt = false).
// Confere nº + código verificador (+ município, que vem no QR Code), com limite de tentativas por IP,
// e, se autêntico, devolve um link temporário (10 min) para baixar o PDF oficial do bucket privado.
// v2.11 — ação "comprovante" (POST {acao:"comprovante", numero, codigo, municipio} ou GET ...&acao=comprovante):
// com o MESMO limite de tentativas da validação, devolve o Comprovante de ciência e entrega (nº <ato>/CC) em base64 e o
// SHA-256; gera e registra na primeira vez (gravação única). Sem ciência VIGENTE (renovação aberta, ato cancelado/retificado,
// ciência substituída) → {status:"sem_ciencia"}, mesmo que o PDF já tenha sido gravado antes. As datas e horas do PDF
// saem no fuso do município (dfp_srv_comprovante_dados.fuso), devolvido também em "fuso" para a página formatar gerado_em.
// A validação devolve 'email_entregue_em' e 'link_acessado_em' (o acesso ao link NÃO é ciência; a ciência vem de ciencia_*).
// A função do banco só pode ser chamada daqui (service_role): o IP usado no limite não pode ser forjado.
import { cabecalhosCors, clienteServico, ipCliente, json } from "../_shared/comum.ts";
import { obterComprovante } from "../_shared/comprovante_obter.ts";

type Admin = ReturnType<typeof clienteServico>;

/** Tratamento do pedido (exportado para os testes de integração, que injetam o cliente de serviço). */
export async function tratar(req: Request, admin: Admin): Promise<Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cabecalhosCors(req) });
  if (!["GET", "POST"].includes(req.method)) return json(req, 405, { status: "metodo_invalido" });

  let numero = "";
  let codigo = "";
  let municipio = "";
  let acao = "validar";
  if (req.method === "GET") {
    const u = new URL(req.url);
    numero = u.searchParams.get("validar") ?? u.searchParams.get("numero") ?? "";
    codigo = u.searchParams.get("cod") ?? u.searchParams.get("codigo") ?? "";
    municipio = u.searchParams.get("m") ?? u.searchParams.get("municipio") ?? "";
    acao = u.searchParams.get("acao") ?? acao;
  } else {
    if (Number(req.headers.get("content-length") ?? "0") > 8192) return json(req, 413, { status: "pedido_grande" });
    const p = await req.json().catch(() => ({})) as Record<string, string>;
    numero = String(p.numero ?? "");
    codigo = String(p.codigo ?? "");
    municipio = String(p.municipio ?? "");
    acao = String(p.acao ?? acao);
  }
  acao = acao.toLowerCase();
  if (!["validar", "comprovante"].includes(acao)) return json(req, 400, { status: "acao_invalida" });

  // a validação registra a tentativa e aplica o limite por IP (vale também para o comprovante)
  const { data, error } = await admin.rpc("dfp_validar_documento", {
    p_numero: numero.slice(0, 40), p_codigo: codigo.slice(0, 40), p_ip: ipCliente(req), p_municipio: municipio.slice(0, 41) || null,
  });
  if (error) {
    console.error("validar-documento:", error.message);
    return json(req, 500, { status: "erro_interno" });
  }

  const r = data as Record<string, unknown>;
  if (acao === "comprovante") {
    if (r?.status !== "autentico") return json(req, 200, { status: r?.status ?? "nao_confere" });
    const c = await obterComprovante(admin, numero, codigo, String(r.municipio ?? "") || municipio || null);
    if (c.status === "erro") return json(req, 500, c);
    return json(req, 200, { ...c, ciencia_vigente: r.ciencia_vigente ?? null, entrega_situacao: r.entrega_situacao ?? null });
  }

  if (r?.status === "autentico" && r.pdf_disponivel) {
    const { data: doc } = await admin.from("dfp_documentos")
      .select("pdf_path, pdf_assinado_path, numero_doc")
      .eq("tenant_id", String(r.municipio)).eq("numero_doc", String(r.numero))
      .eq("codigo_verificacao", codigo.toUpperCase().replace(/[^A-Z0-9]/g, ""))
      .maybeSingle();
    const caminho = doc?.pdf_assinado_path || doc?.pdf_path;
    if (caminho) {
      const { data: link } = await admin.storage.from("dfp-documentos").createSignedUrl(caminho, 600, { download: `${doc!.numero_doc}.pdf` });
      if (link?.signedUrl) r.pdf_url_temporaria = link.signedUrl;
    }
  }
  return json(req, 200, r);
}

if (import.meta.main) Deno.serve((req: Request) => tratar(req, clienteServico()));
