// Edge Function "confirmar-recebimento" (verify_jwt = false; o token de 256 bits é a credencial, uso único).
// v2.11 — ciência eletrônica SÓ com confirmação identificada (Código de Posturas: pessoal, edital no DO, AR ou meio eletrônico
// COM confirmação). O envio (e-mail/WhatsApp) nunca é ciência; não há ciência tácita. Todas as regras ficam no BANCO
// (dfp_srv_ciencia_eletronica / dfp_srv_ciencia_assinada); esta função só transporta, confere arquivos e assinaturas.
// A página pública do app (?confirmar=<token>) chama:
//   {acao:"consultar", token}                                  → ato, canal, natureza, nível exigido, qualidades, declarações
//   {acao:"acessar_pdf", token, nonce}                         → inteiro teor (PDF oficial em base64); grava o acesso e o
//                                                                SHA-256 do nonce do navegador (vínculo do aparelho)
//   {acao:"confirmar", token, nonce, install_id?, sessao_servidor, identificacao{nome, cpf, qualidade, cargo, maior_idade,
//        declaracao_versao:"S1_V1", declaracao_aceita}}      → ciência S1 (assinatura eletrônica simples identificada)
//   {acao:"termo", token, nonce, install_id?, sessao_servidor, identificacao{..., declaracao_versao:"TERMO_V1"}}
//                                                              → Termo de Ciência em PDF (base64) para assinar no gov.br/ICP
//   {acao:"enviar_assinado", token, pdf_base64}                → confere a assinatura e o termo; grava o assinado em
//                                                                {tenant}/ciencia/{doc}_termo_{sha16}.pdf ANTES do registro;
//                                                                o BANCO confere quem assinou (termo_original_sha256 = termo base)
// PJ a distância (REPRESENTANTE_LEGAL): a Edge consulta o QSA (dados abertos; demonstração: QSA fictício do banco), grava a
// prova com dfp_srv_recebedor_prova_token e manda só o qsa_prova_id — na confirmação S1 para o CPF informado; no Termo
// assinado para o CPF DO CERTIFICADO (dispensado com e-CNPJ da própria empresa). O banco não aceita mais o objeto 'qsa'.
// O Termo e o comprovante saem com datas no fuso do município (devolvido pelo banco). consultar/confirmar/termo/enviar_assinado
// devolvem também "fuso" (app.token_info): a página mostra a hora da ciência no fuso do município, não no do aparelho.
// Termo assinado: a validade do certificado e da cadeia é conferida na hora do servidor (não na data declarada pelo
// assinante); a data da assinatura não pode ser anterior a termo_gerado_em − 5 min nem posterior a agora + 5 min.
// A revogação (LCR/OCSP) não é consultada: revogacao_consultada=false é sempre informado.
//   {acao:"comprovante", token}                                → comprovante de ciência e entrega (quando já houver ciência)
// Links de e-mail da v2.10 (dfp_comunicacoes_tokens) só respondem {status:"substituido"}: nunca registram ciência.
// Limite: 30 requisições/hora por token e 60/hora por IP (dfp_srv_ciencia_acesso). Respostas sempre JSON com "status".
import { base64DeBytes, cabecalhosCors, clienteServico, ipCliente, json, origemPermitida, sha256Hex } from "../_shared/comum.ts";
import { semControle, tokenFormatoValido } from "../_shared/email_seguro.ts";
import { verificarPdfAssinado } from "../_shared/assinatura_pdf.ts";
import { raizesConfiguradas } from "../_shared/raizes.ts";
import { montarTermoCiencia } from "../_shared/termo_ciencia.ts";
import { obterComprovante } from "../_shared/comprovante_obter.ts";
import { fusoValido } from "../_shared/pdf_escritor.ts";
import { cnpjNormalizado, cpfValido, provaQsaToken } from "../_shared/qsa.ts";

const MAX_PDF = 12 * 1024 * 1024;
const BUCKET = "dfp-documentos";
const ACOES = new Set(["consultar", "acessar_pdf", "confirmar", "termo", "enviar_assinado", "comprovante"]);
const CANAIS_REMOTOS = new Set(["EMAIL", "WHATSAPP"]);
/** Tolerância de relógio na data declarada da assinatura do Termo (antes de gerado o termo / depois de agora). */
const TOLERANCIA_RELOGIO_MS = 5 * 60 * 1000;

type Admin = ReturnType<typeof clienteServico>;
// deno-lint-ignore no-explicit-any
type J = Record<string, any>;

/** Em produção a cadeia até a raiz é obrigatória; fora da demonstração também (o banco recusa VALIDA_SEM_CADEIA).
 *  DFP_ASSINATURA_EXIGIR_CADEIA=sim liga a exigência até na demonstração. */
function exigirCadeia(demonstracao: boolean): boolean {
  const v = (Deno.env.get("DFP_ASSINATURA_EXIGIR_CADEIA") ?? "").toLowerCase();
  if (v === "sim" || v === "true") return true;
  return !demonstracao; // "nao" não relaxa fora da demonstração
}

/** Mensagens dos estados que a página precisa explicar (o banco decide; aqui só o texto para o recebedor). */
const MENSAGENS: Record<string, string> = {
  qualidade_nao_aceita: "Essa qualidade não pode confirmar por este canal. Procure o órgão ou receba pessoalmente.",
  exige_assinatura_digital: "Para este documento, a confirmação simples não basta: gere o Termo de Ciência e assine com a sua conta gov.br "
    + "(prata ou ouro) ou com certificado ICP-Brasil.",
  exige_assinatura_digital_sem_cpf: "O documento não traz o CPF do titular: a confirmação só pode ser feita com o Termo de Ciência assinado "
    + "no gov.br ou com certificado ICP-Brasil em nome do titular (nome completo igual ao do documento).",
  representacao_nao_conferida: "Não foi possível conferir você como representante da empresa no QSA (dados abertos do CNPJ). Assine com o "
    + "e-CNPJ da empresa ou receba pessoalmente.",
  cancelado: "Este documento foi cancelado ou retificado pelo órgão. Não há ciência a registrar por este link.",
};

/** Tira do retorno do banco o que não interessa ao navegador (caminhos internos do armazenamento) e acrescenta a mensagem
 *  dos estados novos da v2.11 ('qualidade_nao_aceita' com 'motivo', 'exige_assinatura_digital', 'cancelado'...). */
function limpo(r: J | null): J {
  const { pdf_path: _p, ...resto } = (r ?? {}) as J;
  const st = String(resto.status ?? "");
  // fuso do município (app.token_info): a página mostra a hora da ciência nele, não no fuso do aparelho
  if (resto.fuso !== undefined && resto.fuso !== null) resto.fuso = fusoValido(resto.fuso);
  if (st === "exige_assinatura_digital") {
    // remoto de PF sem CPF no ato: o link nasceu S1, mas só o Termo assinado identifica o titular → a página passa ao Termo
    const semCpf = resto.exige_assinatura_digital === false;
    resto.exige_assinatura_digital = true;
    resto.mensagem ??= MENSAGENS[semCpf ? "exige_assinatura_digital_sem_cpf" : st];
  } else if (st === "qualidade_nao_aceita") {
    resto.mensagem ??= resto.motivo ? `Essa qualidade não pode confirmar por este canal: ${resto.motivo}.` : MENSAGENS[st];
  } else if (MENSAGENS[st]) {
    resto.mensagem ??= MENSAGENS[st];
  }
  return resto;
}

async function rpcEletronica(admin: Admin, hash: string, acao: string, dados: J): Promise<J> {
  const { data, error } = await admin.rpc("dfp_srv_ciencia_eletronica", { p_token_sha256: hash, p_acao: acao, p_dados: dados });
  if (error) {
    console.error("confirmar-recebimento:", acao, error.message);
    return { status: "erro", mensagem: error.message.replace(/^DFP:\s*/, "") };
  }
  return (data ?? { status: "invalido" }) as J;
}

async function baixar(admin: Admin, caminho: string): Promise<Uint8Array | null> {
  const { data, error } = await admin.storage.from(BUCKET).download(caminho);
  if (error || !data) return null;
  return new Uint8Array(await data.arrayBuffer());
}

/** Links de e-mail da v2.10: mostram o ato, mas não confirmam mais nada (a confirmação agora é identificada). */
async function tokenAntigo(admin: Admin, hash: string): Promise<J | null> {
  const { data: t, error } = await admin.from("dfp_comunicacoes_tokens").select("documento_id, tenant_id").eq("token_sha256", hash).maybeSingle();
  if (error || !t) return null;
  const { data: doc } = await admin.from("dfp_documentos").select("tipo, numero_doc, codigo_verificacao, razao_social")
    .eq("id", t.documento_id).eq("tenant_id", t.tenant_id).maybeSingle();
  const { data: ten } = await admin.from("dfp_tenants").select("nome_municipio, sigla_orgao").eq("id", t.tenant_id).maybeSingle();
  return {
    status: "substituido", canal: "EMAIL",
    mensagem: "Este link é de uma versão anterior do sistema e não registra mais a ciência. A ciência agora exige confirmação "
      + "identificada: aguarde o novo envio da fiscalização ou procure o atendimento do órgão.",
    tipo: doc?.tipo ?? null, numero: doc?.numero_doc ?? null, contribuinte: doc?.razao_social ?? null, codigo: doc?.codigo_verificacao ?? null,
    municipio: t.tenant_id, orgao: `${ten?.sigla_orgao ?? ""} • ${ten?.nome_municipio ?? ""}`,
  };
}

/** Identificação do recebedor (aceita também os campos soltos da v2.10: cpf, nome). */
function identificacao(p: J): J {
  const i = (p.identificacao && typeof p.identificacao === "object" ? p.identificacao : p) as J;
  return {
    nome: semControle(i.nome ?? "", 160),
    cpf: String(i.cpf ?? "").replace(/\D/g, "").slice(0, 11),
    qualidade: semControle(i.qualidade ?? "", 40).toUpperCase(),
    cargo: semControle(i.cargo ?? "", 80),
    maior_idade: i.maior_idade === true,
    declaracao_versao: semControle(i.declaracao_versao ?? "", 20).toUpperCase(),
    declaracao_aceita: i.declaracao_aceita === true,
  };
}

/** Tratamento do pedido (exportado para os testes de integração, que injetam o cliente de serviço). */
export async function tratar(req: Request, admin: Admin): Promise<Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cabecalhosCors(req) });
  if (req.method !== "POST") return json(req, 405, { status: "metodo_invalido" });
  if (!origemPermitida(req)) return json(req, 403, { status: "origem_nao_autorizada" });
  if (Number(req.headers.get("content-length") ?? "0") > MAX_PDF * 1.4 + 8192) return json(req, 413, { status: "arquivo_grande" });
  const bruto = await req.text().catch(() => "");
  if (bruto.length > MAX_PDF * 1.4 + 8192) return json(req, 413, { status: "arquivo_grande" });
  let p: J = {};
  try { p = JSON.parse(bruto || "{}"); } catch { return json(req, 400, { status: "pedido_invalido" }); }
  const acao = String(p.acao ?? "consultar").toLowerCase();
  if (!ACOES.has(acao)) return json(req, 400, { status: "acao_invalida" });
  const token = String(p.token ?? "");
  if (!tokenFormatoValido(token)) return json(req, 200, { status: "invalido" });

  const hash = await sha256Hex(token);
  const ip = ipCliente(req);
  const ua = semControle(req.headers.get("user-agent") ?? "", 300);

  // limite de requisições por token e por IP (fail-closed)
  const { data: lim, error: eLim } = await admin.rpc("dfp_srv_ciencia_acesso", { p_token_prefixo: hash.slice(0, 16), p_ip: ip, p_acao: acao });
  if (eLim) return json(req, 503, { status: "erro", mensagem: "Serviço temporariamente indisponível. Tente novamente em instantes." });
  if ((lim as J)?.permitido !== true) {
    return json(req, 429, { status: "limite", mensagem: "Muitas tentativas em pouco tempo. Aguarde uma hora e tente de novo." });
  }

  // links da v2.10 (e-mail): nunca registram ciência
  const antigo = await tokenAntigo(admin, hash);
  if (antigo) return json(req, 200, antigo);

  try {
    if (acao === "consultar") return json(req, 200, limpo(await rpcEletronica(admin, hash, "consultar", {})));

    if (acao === "comprovante") {
      const info = await rpcEletronica(admin, hash, "consultar", {});
      if (info.canal === "TEOR" || !["ja_confirmado", "ciencia_por_outro_meio"].includes(String(info.status))) {
        return json(req, 200, { ...limpo(info), status: info.status === "pendente" ? "sem_ciencia" : info.status });
      }
      const r = await obterComprovante(admin, String(info.numero ?? ""), String(info.codigo ?? ""), String(info.municipio ?? "") || null);
      return json(req, r.status === "erro" ? 500 : 200, r);
    }

    // os demais pedem o vínculo do navegador (nonce aleatório guardado na sessão do navegador do recebedor)
    const nonce = String(p.nonce ?? "");
    const precisaNonce = acao !== "enviar_assinado";
    if (precisaNonce && (nonce.length < 16 || nonce.length > 200)) return json(req, 200, { status: "nonce_invalido" });
    const nonceSha = precisaNonce ? await sha256Hex(nonce) : "";

    const { data: tdados } = await admin.rpc("dfp_srv_token_ciencia_dados", { p_token_sha256: hash });
    const dados = (tdados ?? null) as J | null;
    if (!dados || !dados.documento_id) return json(req, 200, { status: "invalido" });
    const demonstracao = dados.demonstracao === true;

    if (acao === "acessar_pdf") {
      if (!dados.valido && dados.canal !== "TEOR") return json(req, 200, limpo(await rpcEletronica(admin, hash, "consultar", {})));
      if (!dados.pdf_path) return json(req, 200, { ...limpo(await rpcEletronica(admin, hash, "consultar", {})), status: "pdf_indisponivel" });
      const pdf = await baixar(admin, String(dados.pdf_path));
      if (!pdf) return json(req, 500, { status: "erro", mensagem: "Não foi possível ler o documento oficial. Tente novamente." });
      const sha = await sha256Hex(pdf);
      if (dados.pdf_sha256 && sha !== String(dados.pdf_sha256).toLowerCase()) {
        console.error("confirmar-recebimento: PDF oficial não confere com o hash registrado", dados.numero);
        return json(req, 500, { status: "erro", mensagem: "O documento no armazenamento não confere com o registrado. Procure a fiscalização." });
      }
      const r = await rpcEletronica(admin, hash, "acessar_pdf", { nonce_sha256: nonceSha, ip, user_agent: ua, pdf_sha256: sha });
      if (r.status !== "ok") return json(req, 200, limpo(r));
      return json(req, 200, { ...limpo(r), pdf_base64: base64DeBytes(pdf), pdf_sha256: sha, nome_arquivo: `${dados.numero ?? "documento"}.pdf` });
    }

    if (acao === "confirmar" || acao === "termo") {
      const id = identificacao(p);
      const installSha = typeof p.install_id === "string" && p.install_id.length >= 8 ? await sha256Hex(p.install_id.slice(0, 200)) : "";
      const d: J = {
        nonce_sha256: nonceSha, cpf: id.cpf, nome: id.nome, qualidade: id.qualidade, cargo: id.cargo, maior_idade: id.maior_idade,
        declaracao_aceita: id.declaracao_aceita, declaracao_versao: id.declaracao_versao || (acao === "confirmar" ? "S1_V1" : "TERMO_V1"),
        install_sha256: installSha, sessao_servidor: p.sessao_servidor === true, ip, user_agent: ua,
      };
      if (acao === "confirmar") {
        // remoto (e-mail/WhatsApp) de PJ por representante legal, confirmação S1: a Edge consulta o QSA para o CPF informado,
        // grava a prova ligada ao link (dfp_srv_recebedor_prova_token) e manda só o id — o banco não aceita mais o objeto 'qsa'.
        // Só consulta quando a confirmação S1 pode prosseguir (link válido S1, inteiro teor aberto neste navegador, CPF e nome).
        let qsaResultado = "";
        if (CANAIS_REMOTOS.has(String(dados.canal)) && dados.natureza === "PJ" && id.qualidade === "REPRESENTANTE_LEGAL"
            && dados.valido === true && (dados.nivel_exigido ?? "S1") === "S1" && dados.pdf_acessado === true
            && String(dados.nonce_sha256 ?? "") === nonceSha && cpfValido(id.cpf) && id.nome.length >= 5 && dados.cnpj) {
          const q = await provaQsaToken(admin, hash, String(dados.tenant_id), cnpjNormalizado(String(dados.cnpj)), id.nome, id.cpf);
          qsaResultado = q.prova.resultado;
          if (q.prova_id) d.qsa_prova_id = q.prova_id;
        }
        const r = limpo(await rpcEletronica(admin, hash, "confirmar", d));
        if (r.status === "representacao_nao_conferida" && qsaResultado) r.qsa_resultado = qsaResultado;
        return json(req, 200, r);
      }
      // Termo de Ciência: o banco valida a identificação e devolve os dados (com o fuso do município); o servidor gera o PDF,
      // GRAVA o termo base no armazenamento (com o id do documento no nome) e só então o registra ('termo_gerado', com o
      // SHA-256 do nonce do navegador que abriu o inteiro teor — o mesmo de acessar_pdf)
      const r = await rpcEletronica(admin, hash, "preparar_termo", d);
      if (r.status !== "ok" || !r.termo) return json(req, 200, limpo(r));
      const pdf = await montarTermoCiencia(r.termo);
      const sha = await sha256Hex(pdf);
      const caminho = `${dados.tenant_id}/ciencia/${dados.documento_id}_termo_base_${sha.slice(0, 16)}.pdf`;
      const up = await admin.storage.from(BUCKET).upload(caminho, pdf, { contentType: "application/pdf", upsert: false });
      const jaExistia = !!up.error && /exist|duplicate/i.test(up.error.message || "");
      if (up.error && !jaExistia) {
        console.error("confirmar-recebimento (termo):", up.error.message);
        return json(req, 500, { status: "erro", mensagem: "Não foi possível gravar o Termo de Ciência. Tente novamente." });
      }
      const g = await rpcEletronica(admin, hash, "termo_gerado", { path: caminho, sha256: sha, nonce_sha256: nonceSha });
      if (g.status !== "ok") {
        if (!jaExistia) await admin.storage.from(BUCKET).remove([caminho]).then(() => {}, () => {});
        return json(req, g.status === "erro" ? 500 : 200, limpo(g));
      }
      const { termo: _t, ...info } = limpo(r);
      return json(req, 200, {
        ...info, status: "ok", termo_gerado: true, pdf_base64: base64DeBytes(pdf), termo_sha256: sha, sha256: sha,
        nome_arquivo: `termo-ciencia-${String(r.termo.numero ?? "ato").replace(/[^A-Za-z0-9-]/g, "_")}.pdf`,
      });
    }

    // enviar_assinado: confere a assinatura (gov.br A2 / ICP-Brasil Q3) e que o arquivo contém exatamente o Termo gerado
    if (!dados.valido || dados.canal === "TEOR") return json(req, 200, limpo(await rpcEletronica(admin, hash, "consultar", {})));
    if (!dados.termo_path || !dados.termo_sha256) return json(req, 200, { status: "termo_nao_gerado" });
    let bytes: Uint8Array;
    try {
      const b64 = String(p.pdf_base64 ?? "").replace(/^data:[^,]*,/, "").replace(/\s+/g, "");
      bytes = Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
    } catch { return json(req, 200, { status: "arquivo_invalido" }); }
    if (!bytes.length || bytes.length > MAX_PDF) return json(req, 200, { status: "arquivo_invalido", mensagem: "Envie o PDF assinado (até 12 MB)." });
    if (new TextDecoder("latin1").decode(bytes.subarray(0, 5)) !== "%PDF-") return json(req, 200, { status: "arquivo_invalido", mensagem: "O arquivo não é um PDF." });
    const termo = await baixar(admin, String(dados.termo_path));
    if (!termo || (await sha256Hex(termo)) !== String(dados.termo_sha256).toLowerCase()) {
      return json(req, 500, { status: "erro", mensagem: "Não foi possível conferir o Termo de Ciência gerado. Gere o termo de novo." });
    }
    // momento do termo gerado (fail-closed): nenhuma assinatura do Termo pode ser anterior a ele
    const { data: tk, error: eTk } = await admin.from("dfp_ciencia_tokens").select("termo_gerado_em").eq("token_sha256", hash).maybeSingle();
    if (eTk) {
      console.error("confirmar-recebimento (termo_gerado_em):", eTk.message);
      return json(req, 500, { status: "erro", mensagem: "Não foi possível conferir o Termo de Ciência gerado. Tente novamente." });
    }
    const termoGeradoEm = tk?.termo_gerado_em ? new Date(String(tk.termo_gerado_em)) : null;
    if (!termoGeradoEm || isNaN(termoGeradoEm.getTime())) return json(req, 200, { status: "termo_nao_gerado" });
    const raizes = raizesConfiguradas();
    // a validade do certificado e da cadeia é conferida na hora do SERVIDOR (agora), não na data declarada pelo assinante
    // (signingTime / /M), que ele mesmo escreve; a revogação (LCR/OCSP) não é consultada (revogacao_consultada=false)
    const agora = new Date();
    const r = await verificarPdfAssinado(bytes, {
      original: termo, raizes, exigirCadeia: exigirCadeia(demonstracao), exigirOriginal: true, demonstracao, dataReferencia: agora,
    });
    const ultima = r.assinaturas.find((a) => a.cobre_arquivo_inteiro) ?? r.assinaturas[r.assinaturas.length - 1];
    const motivos = [...r.motivos];
    if (r.contem_original === false) motivos.push("Envie o Termo de Ciência mais recente, assinado sem alterações (se gerou outro termo depois, assine o novo).");
    const nivel = ultima?.assinante?.nivel ?? null;
    if (r.status === "INVALIDA" || r.status === "SEM_ASSINATURA" || !ultima?.assinante) {
      return json(req, 200, { status: "assinatura_recusada", motivos });
    }
    if (!nivel) {
      motivos.push("A assinatura não é gov.br (avançada) nem ICP-Brasil (qualificada): use o assinador gov.br ou um certificado ICP-Brasil.");
      return json(req, 200, { status: "assinatura_recusada", motivos });
    }
    // data declarada da assinatura: não pode ser anterior ao Termo gerado (−5 min) nem posterior a agora (+5 min de relógio)
    const dataAss = ultima.data_assinatura ? new Date(ultima.data_assinatura) : null;
    if (dataAss && !isNaN(dataAss.getTime())) {
      if (dataAss.getTime() < termoGeradoEm.getTime() - TOLERANCIA_RELOGIO_MS) {
        motivos.push("A data da assinatura é anterior à geração do Termo de Ciência: assine o termo gerado agora, com o relógio correto.");
        return json(req, 200, { status: "assinatura_recusada", motivos });
      }
      if (dataAss.getTime() > agora.getTime() + TOLERANCIA_RELOGIO_MS) {
        motivos.push("A data da assinatura está no futuro: confira o relógio do aparelho e assine de novo.");
        return json(req, 200, { status: "assinatura_recusada", motivos });
      }
    }
    const a = ultima.assinante;
    const sha = await sha256Hex(bytes);
    const caminho = `${dados.tenant_id}/ciencia/${dados.documento_id}_termo_${sha.slice(0, 16)}.pdf`;
    const up = await admin.storage.from(BUCKET).upload(caminho, bytes, { contentType: "application/pdf", upsert: false });
    const jaExistia = !!up.error && /exist|duplicate/i.test(up.error.message || "");
    if (up.error && !jaExistia) {
      console.error("confirmar-recebimento (assinado):", up.error.message);
      return json(req, 500, { status: "erro", mensagem: "Não foi possível gravar o termo assinado. Tente novamente." });
    }
    // a Edge NÃO compara CPF: o banco confere CPF/CNPJ do certificado por HMAC (recebedor do QR, titular do ato ou e-CNPJ)
    const cpfCert = String(a.cpf ?? a.cpf_responsavel ?? "").replace(/\D/g, "");
    const pAssinada: J = {
      path: caminho, sha256: sha, termo_original_sha256: String(dados.termo_sha256).toLowerCase(), nivel, status: r.status,
      cpf_certificado: cpfCert, cnpj_certificado: a.cnpj ?? "", cpf_responsavel: a.cpf_responsavel ?? "",
      assinante: a.nome, emissor: a.emissor, serie: a.serie, validade: a.valido_ate, ip, user_agent: ua,
    };
    // PJ a distância: vale o e-CNPJ da própria empresa; senão, o CPF DO CERTIFICADO (não o declarado) tem de constar do QSA
    // com poder de administração — a Edge consulta, grava a prova ligada ao link e manda só o qsa_prova_id
    let qsaResultado = "";
    if (CANAIS_REMOTOS.has(String(dados.canal)) && dados.natureza === "PJ" && dados.cnpj
        && cnpjNormalizado(String(a.cnpj ?? "")) !== cnpjNormalizado(String(dados.cnpj)) && cpfValido(cpfCert) && a.nome) {
      const q = await provaQsaToken(admin, hash, String(dados.tenant_id), cnpjNormalizado(String(dados.cnpj)), String(a.nome), cpfCert);
      qsaResultado = q.prova.resultado;
      if (q.prova_id) pAssinada.qsa_prova_id = q.prova_id;
    }
    const { data: reg, error } = await admin.rpc("dfp_srv_ciencia_assinada", { p_token_sha256: hash, p_dados: pAssinada });
    const resp = (reg ?? {}) as J;
    if (error || !["confirmado", "ja_confirmado"].includes(String(resp.status))) {
      if (!jaExistia) await admin.storage.from(BUCKET).remove([caminho]).then(() => {}, () => {});
    }
    if (error) {
      console.error("confirmar-recebimento (registro):", error.message);
      return json(req, 500, { status: "erro", mensagem: error.message.replace(/^DFP:\s*/, "") });
    }
    return json(req, 200, {
      ...limpo(resp),
      ...(resp.status === "representacao_nao_conferida" && qsaResultado ? { qsa_resultado: qsaResultado } : {}),
      motivos: resp.status === "confirmado" ? (r.status === "VALIDA_SEM_CADEIA" ? r.motivos : []) : (resp.motivos ?? []),
      assinatura: {
        nivel, emissor: a.emissor, cadeia_conferida: r.status === "VALIDA", revogacao_consultada: false,
        validade_conferida_em: agora.toISOString(), data_assinatura: ultima.data_assinatura,
      },
    });
  } catch (e) {
    console.error("confirmar-recebimento:", e);
    return json(req, 500, { status: "erro", mensagem: "Erro interno. Tente novamente." });
  }
}

if (import.meta.main) Deno.serve((req: Request) => tratar(req, clienteServico()));
