// Edge Function "verificar-assinatura" (verify_jwt = true; exige sessão de servidor).
// O fiscal envia ao armazenamento o PDF assinado (gov.br / ICP-Brasil) e chama esta função. O SERVIDOR:
//   - baixa o arquivo e o PDF oficial emitido, calcula o SHA-256 (o hash do aparelho não é mais aceito);
//   - confere a assinatura (integridade, cobertura do arquivo, cadeia até raiz confiável, validade do certificado,
//     se contém exatamente o documento emitido e se o assinante é o fiscal responsável);
//   - só então registra a versão assinada (gravação única). Se recusar — ou se falhar no meio —, apaga o arquivo enviado e explica o motivo.
// v2.11.1: o caminho tem de ser o de um PDF assinado DESTE documento (<município>/<ano>/<número>_<id>_assinado_govbr[_<sufixo>].pdf);
//          nunca se confere nem se apaga o PDF original emitido.
// v2.11: a cadeia é conferida para o certificado do ASSINANTE (o caminho validado começa nele; certificados anexados ao CMS
//        não o substituem) e classifica o nível (A2 gov.br / Q3 ICP-Brasil), que passa ao banco, que exige a cadeia em produção e o decreto do nível
//        mínimo para a assinatura gov.br do agente (motivos 'cadeia_nao_conferida' e 'govbr_sem_decreto_nivel_minimo').
// Variáveis: DFP_RAIZES_ICP_PEM / DFP_RAIZES_GOVBR_PEM / DFP_RAIZES_CONFIANCA_PEM (opcionais), DFP_ASSINATURA_EXIGIR_CADEIA (sim|nao; padrão: sim em produção),
//            DFP_ASSINATURA_EXIGIR_ORIGINAL (sim|nao; padrão sim: o PDF assinado tem de conter, byte a byte, o PDF emitido).
import {
  AMBIENTE, cabecalhosCors, clienteServico, ErroHttp, exigirModulo, exigirServidor, json, origemPermitida, sha256Hex,
} from "../_shared/comum.ts";
import { classificarNivel, semCpf, verificarPdfAssinado } from "../_shared/assinatura_pdf.ts";
import { raizesConfiguradas } from "../_shared/raizes.ts";

const MAX_BYTES = 15 * 1024 * 1024;

// v2.11: motivos devolvidos pelo banco (dfp_srv_registrar_assinatura) em linguagem do fiscal
const MOTIVOS_BANCO: Record<string, string> = {
  cadeia_nao_conferida: "A cadeia do certificado não foi conferida até uma raiz confiável (ICP-Brasil ou gov.br). Em produção isso é "
    + "obrigatório: peça à administração para instalar as raízes oficiais (scripts/instalar-raizes.sh) e assine de novo.",
  govbr_sem_decreto_nivel_minimo: "A assinatura gov.br do agente só vale depois que o município publicar o decreto do nível mínimo de "
    + "assinatura (Lei 14.063/2020, art. 5º). Assine com certificado ICP-Brasil ou peça à administração o cadastro do decreto.",
  ja_existe_versao_assinada: "Este documento já tem versão assinada registrada (gravação única).",
};

function exigirCadeia(): boolean {
  const v = (Deno.env.get("DFP_ASSINATURA_EXIGIR_CADEIA") ?? "").toLowerCase();
  if (v === "sim" || v === "true") return true;
  if (v === "nao" || v === "false") return false;
  return AMBIENTE === "producao";
}

async function baixar(admin: Admin, caminho: string): Promise<Uint8Array> {
  const { data, error } = await admin.storage.from("dfp-documentos").download(caminho);
  if (error || !data) throw new ErroHttp(404, "Arquivo não encontrado no armazenamento.");
  if (data.size > MAX_BYTES) throw new ErroHttp(413, "PDF maior que 15 MB.");
  return new Uint8Array(await data.arrayBuffer());
}

type Admin = ReturnType<typeof clienteServico>;

const escRe = (v: string) => v.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
/** v2.11.1: só se confere (e, na recusa, só se apaga) um arquivo com o nome EXATO do PDF assinado DESTE documento —
 *  `<município>/<pasta>/<número do documento>_<id do documento>_assinado_govbr[_<sufixo>].pdf` — sem trecho livre: o número
 *  (sem "_") e o id vêm do registro carregado, então o nome não pode ser o de outro documento. Antes qualquer caminho do município
 *  servia, inclusive o PDF original emitido, que a recusa apagava do Storage (gravação única violada). */
export function caminhoAssinadoValido(caminho: string, tenant: string, docId: string, numeroDoc: string): boolean {
  if (!caminho || !tenant || !docId || !numeroDoc || numeroDoc.includes("_") || caminho.includes("..") || caminho.length > 300) return false;
  return new RegExp(`^${escRe(tenant)}/[0-9A-Za-z-]{1,20}/${escRe(numeroDoc)}_${escRe(docId)}_assinado_govbr(_[0-9a-z]{1,16})?\\.pdf$`).test(caminho);
}

/** Apaga o arquivo de uma tentativa NÃO aceita — só depois de reler o banco agora: se algum documento usa esse caminho (original
 *  ou versão assinada registrada, inclusive por um pedido simultâneo ou por um registro cuja resposta se perdeu), nada é apagado.
 *  Na dúvida (erro de leitura), também não apaga. */
async function removerTentativa(admin: Admin, caminho: string): Promise<void> {
  try {
    for (const col of ["pdf_assinado_path", "pdf_path"]) {
      const { data, error } = await admin.from("dfp_documentos").select("id").eq(col, caminho).limit(1);
      if (error || !Array.isArray(data) || data.length) return;
    }
    await admin.storage.from("dfp-documentos").remove([caminho]);
  } catch { /* na dúvida, mantém o arquivo */ }
}

/** Tratamento do pedido (exportado para os testes de integração, que injetam o cliente de serviço). */
export async function tratar(req: Request, admin: Admin): Promise<Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cabecalhosCors(req) });
  if (req.method !== "POST") return json(req, 405, { ok: false, error: "Método não permitido." });
  if (!origemPermitida(req)) return json(req, 403, { ok: false, error: "Origem não autorizada." });
  let caminho = "";
  let apagarSeFalhar = false;   // o arquivo enviado nesta tentativa é apagado em QUALQUER saída sem aceitação
  try {
    const p = await req.json().catch(() => ({})) as Record<string, unknown>;
    const docId = String(p.documento_id ?? "").slice(0, 80);
    caminho = String(p.path ?? "").slice(0, 300);
    const { servidor, authId } = await exigirServidor(req, admin);
    await exigirModulo(admin, servidor.tenant_id, "campo_core");
    if (!docId || !caminho) throw new ErroHttp(400, "Documento ou caminho inválido.");

    const { data: doc } = await admin.from("dfp_documentos")
      .select("id, tenant_id, numero_doc, fiscal_id, fiscal_nome, pdf_path, pdf_assinado_path, status_doc")
      .eq("id", docId).eq("tenant_id", servidor.tenant_id).maybeSingle();
    if (!doc) throw new ErroHttp(404, "Documento não encontrado.");
    if (!caminhoAssinadoValido(caminho, servidor.tenant_id, doc.id, String(doc.numero_doc ?? ""))) throw new ErroHttp(400, "Documento ou caminho inválido.");
    if (doc.fiscal_id !== servidor.id && servidor.role === "fiscal") throw new ErroHttp(403, "Sem permissão para este documento.");
    // daqui em diante o arquivo é uma tentativa de quem pode assinar este documento: se não for aceito, não fica no Storage
    apagarSeFalhar = caminho !== doc.pdf_assinado_path && caminho !== doc.pdf_path;
    if (doc.pdf_assinado_path) throw new ErroHttp(409, "Este documento já tem versão assinada registrada (gravação única).");

    const assinado = await baixar(admin, caminho);
    const original = doc.pdf_path ? await baixar(admin, doc.pdf_path) : null;
    const hash = await sha256Hex(assinado);
    const { data: ten } = await admin.from("dfp_tenants").select("demonstracao").eq("id", servidor.tenant_id).maybeSingle();
    const demonstracao = ten?.demonstracao === true;
    const raizes = raizesConfiguradas();
    const r = await verificarPdfAssinado(assinado, { original, nomeFiscal: doc.fiscal_nome, raizes, exigirCadeia: exigirCadeia(),
      exigirOriginal: (Deno.env.get("DFP_ASSINATURA_EXIGIR_ORIGINAL") ?? "sim").toLowerCase() !== "nao", demonstracao });
    const ultima = r.assinaturas.find((a) => a.cobre_arquivo_inteiro) ?? r.assinaturas[r.assinaturas.length - 1];
    // v2.11: nível da assinatura do agente (A2 gov.br / Q3 ICP-Brasil); o banco aplica o decreto do nível mínimo e a cadeia
    const nivel = classificarNivel(ultima, raizes, { demonstracao });

    const { data: reg, error } = await admin.rpc("dfp_srv_registrar_assinatura", {
      p_auth_uid: authId, p_documento_id: doc.id, p_pdf_path: caminho, p_hash_sha256: hash, p_status: r.status,
      p_resultado: semCpf(r), p_assinante: ultima?.assinante?.nome ?? "", p_data_assinatura: ultima?.data_assinatura ?? null,
      p_nivel: nivel,
    });
    if (error) throw new ErroHttp(400, error.message.replace(/^DFP:\s*/, ""));
    const regObj = (reg ?? {}) as Record<string, unknown>;
    const aceito = regObj.aceito === true;
    const motivoBanco = typeof regObj.motivo === "string" && regObj.motivo ? regObj.motivo : null;
    const mensagem = motivoBanco ? (MOTIVOS_BANCO[motivoBanco] ?? `Assinatura não aceita (${motivoBanco}).`) : null;
    if (!aceito) await removerTentativa(admin, caminho);
    apagarSeFalhar = false;
    return json(req, 200, {
      ok: true, aceito, status: r.status, motivos: mensagem ? [...r.motivos, mensagem] : r.motivos, hash_sha256: hash,
      motivo: motivoBanco, mensagem, nivel,
      assinante: ultima?.assinante?.nome ?? null, emissor: ultima?.assinante?.emissor ?? null,
      data_assinatura: ultima?.data_assinatura ?? null, cadeia_conferida: r.status === "VALIDA",
      revogacao_consultada: false,
    });
  } catch (e) {
    if (apagarSeFalhar) await removerTentativa(admin, caminho);
    const status = e instanceof ErroHttp ? e.status : 500;
    if (!(e instanceof ErroHttp)) console.error("verificar-assinatura:", e);
    return json(req, status, { ok: false, error: e instanceof ErroHttp ? e.message : "Erro interno." });
  }
}

if (import.meta.main) Deno.serve((req: Request) => tratar(req, clienteServico()));
