// Edge Function "ler-documento" — gateway único de IA e de envio de e-mail oficial do DFP Campo v2.
// Segurança: exige sessão de USUÁRIO (JWT), servidor ativo, lista fechada de ações,
// limite de uso por hora, tamanho máximo de entrada e registro de cada uso.
// Variáveis: SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY, DFP_AMBIENTE, DFP_ALLOWED_ORIGINS,
//            DFP_IA_PROVEDOR (anthropic|gemini|simulado), ANTHROPIC_API_KEY ou GEMINI_API_KEY,
//            DFP_EMAIL_PROVEDOR (resend|simulado), RESEND_API_KEY, DFP_EMAIL_FROM, DFP_EMAIL_SANDBOX_PARA (opcional),
//            RESEND_WEBHOOK_SECRET (aviso de entrega; ver função email-eventos)
import {
  AMBIENTE, base64DeBytes, cabecalhosCors, clienteServico, ErroHttp, exigirModulo, exigirServidor, json, origemPermitida, sha256Hex,
  type Servidor,
} from "../_shared/comum.ts";
import { gerarJson as gerarJsonIa, S, type Esquema } from "../_shared/gemini.ts";
import { emailValido, novoTokenConfirmacao, semControle } from "../_shared/email_seguro.ts";

const MAX_BYTES = 14 * 1024 * 1024;
const ACOES_CHEFIA = new Set(["revisar_chefia", "analise_gerencial"]);
// Fase 1 (SaaS): módulo exigido por ação (o banco decide pelo plano/personalização do município)
const MODULO_DA_ACAO: Record<string, string> = {
  consulta_legislacao: "ia_enquadramento", consultar_multa: "ia_enquadramento",
  revisar_chefia: "painel_gestor", analise_gerencial: "painel_gestor",
};
const ACOES = new Set([
  "ler_doc", "audio_ficha", "legenda_foto", "despacho", "revisar_chefia", "analise_gerencial",
  "consulta_legislacao", "consultar_multa", "enviar_email_doc",
]);

// ------------------------------------------------------------------ esquemas de saída
const ESQ_LER_DOC = S.obj({
  numero: S.str("Número do documento fiscal lido, exatamente como impresso; vazio se ilegível"),
  data: S.str("Data do documento no formato AAAA-MM-DD, se houver"),
  relato: S.str("Resumo fiel do relato/exigência escrito no documento"),
  prazo_dias: S.int("Prazo em dias corridos, se houver"),
  valor: S.str("Valor monetário da multa, se houver (ex.: 457,25)"),
  confianca: S.enumStr(["alta", "media", "baixa"]),
}, ["numero", "confianca"]);

const SIMNAO = S.enumStr(["Sim", "Não", ""]);
const ESQ_AUDIO = S.obj({
  transcricao: S.str("Transcrição fiel do áudio"),
  razaoSocial: S.str(), endereco: S.str(), bairro: S.str(),
  alvara: SIMNAO, letreiro: SIMNAO, modulos: SIMNAO, faixa: SIMNAO, pta: SIMNAO,
  irregularidades: S.str("Irregularidades constatadas, em texto corrido"),
  notificado: S.bool(), notificadoNum: S.str(),
  intimado: S.bool(), intimadoNum: S.str(), prazo_dias: S.int(),
  autuado: S.bool(), autuadoNum: S.str(), autuadoValor: S.str(),
}, ["transcricao"]);

const ESQ_LEGENDA = S.obj({ legenda: S.str("Legenda objetiva e factual da foto, até 160 caracteres") }, ["legenda"]);
const ESQ_DESPACHO = S.obj({ despacho: S.str("Texto do despacho circunstanciado no padrão SEI") }, ["despacho"]);
const ESQ_REVISAO = S.obj({
  status_sugerido: S.enumStr(["Validar", "Solicitar ajuste", "Revisar"]),
  pontos_atencao: S.arr(S.str()),
  parecer_sugerido: S.str(),
}, ["status_sugerido", "pontos_atencao"]);
const ESQ_GERENCIAL = S.obj({
  resumo_executivo: S.str(), alertas: S.arr(S.str()), sugestoes_oficio: S.arr(S.str()),
}, ["resumo_executivo"]);
// v2.1: o valor vem da tabela vigente na DATA DO FATO (nada de colunas fixas por ano)
const ESQ_SANCAO = S.obj({ infracao: S.str(), lei: S.str(), artigo: S.str(), referencia: S.str(),
  valor_vigente: S.str("Valor da tabela vigente na data do fato (ex.: 457,25); vazio se a tabela não cobrir a data"),
  vigencia_aplicada: S.str("Norma/vigência usada (ex.: Res. SMF 16/25 — 2026)") });
const ESQ_LEGAL = S.obj({
  resumo: S.str("Resposta objetiva à pergunta ou ao caso"),
  tipo_documento: S.enumStr(["TERMO DE ORIENTAÇÃO", "NOTIFICAÇÃO", "INTIMAÇÃO", "AUTO DE INFRAÇÃO", "NENHUM"]),
  motivo_enquadramento: S.str("Por que este documento, considerando a situação informada e a natureza jurídica de cada um"),
  hipotese_auto: S.enumStr(["A", "B", ""]),
  admite_intimacao_previa: S.enumStr(["sim", "nao", "indefinido"]),
  dispositivo_autuacao_direta: S.str("Na hipótese B: o dispositivo dos trechos que autoriza autuar sem intimação prévia; vazio se não houver"),
  base_legal: S.str(),
  dispositivos: S.arr(S.obj({ lei: S.str(), artigo: S.str(), resumo: S.str() })),
  comparativo: S.str(),
  intimacao: S.obj({
    exigencia: S.str(), base_legal: S.str(), prazo_dias: S.int(), local_apresentacao: S.str(),
    sancao_prevista: S.str("Artigo e lei da penalidade aplicável se a intimação for descumprida (dos trechos fornecidos); vazio se não houver"),
    marcar: S.obj({ alvara: S.bool(), publicidade: S.bool(), ocupacao_solo: S.bool(), pta: S.bool(), outras: S.bool() }),
  }),
  auto_infracao: S.obj({ relato: S.str(), infringencia: S.str(), sancao: S.str(), multa_imposta: S.str() }),
  sancoes: S.arr(ESQ_SANCAO),
  referencia_multa: S.str(),
  valor_vigente: S.str("Valor da tabela vigente na data do fato; vazio se a tabela não cobrir a data"),
  vigencia_aplicada: S.str("Norma/vigência usada para o valor"),
  orientacao_campo: S.str(),
  fundamentacao_suficiente: S.bool("false se os trechos fornecidos não sustentam o enquadramento"),
}, ["resumo", "tipo_documento", "fundamentacao_suficiente"]);

// Fase 3: natureza jurídica de cada documento (vale para consulta e enquadramento)
const NATUREZA_DOCUMENTOS = `Natureza jurídica dos documentos fiscais (aplique rigorosamente):
- TERMO DE ORIENTAÇÃO: preventivo/educativo; orienta sem impor obrigação nem prazo sancionatório.
- NOTIFICAÇÃO: estritamente informativa; cientifica ato, fato, pendência cadastral ou decisão. NÃO cria obrigação de fazer ou deixar de fazer e NÃO fixa prazo sancionatório.
- INTIMAÇÃO: ordem formal de fazer ou deixar de fazer, com prazo legal e advertência de sanção posterior (multa, embargo, interdição ou apreensão) se descumprida. É a regra na 1ª vistoria.
- AUTO DE INFRAÇÃO: punitivo, SOMENTE em duas hipóteses: (A) irregularidade já intimada e não sanada no prazo; (B) irregularidade que, pelos trechos legais fornecidos, NÃO admite intimação prévia — nesse caso cite em dispositivo_autuacao_direta o artigo que autoriza a autuação direta.
Se não houver intimação descumprida nem dispositivo que dispense a intimação, NÃO sugira Auto de Infração: sugira Intimação.
Preencha hipotese_auto ("A", "B" ou vazio) e admite_intimacao_previa conforme os trechos.
Requisitos de validade da INTIMAÇÃO: sujeito passivo identificado; fato com data e local; exigência determinada; dispositivo infringido (artigo e lei);
prazo contado da CIÊNCIA (nunca da emissão); e a penalidade do descumprimento com o seu dispositivo (preencha intimacao.sancao_prevista).
A ciência só existe com entrega pessoal ao recebedor identificado, AR, edital ou meio eletrônico informado pelo contribuinte; a recusa não é ciência.`;

// ------------------------------------------------------------------ helpers
function texto(v: unknown, max = 4000): string {
  return String(v ?? "").slice(0, max);
}

function exigirBase64(v: unknown, nome: string): string {
  const s = String(v ?? "");
  if (!s || !/^[A-Za-z0-9+/=\s]+$/.test(s.slice(0, 2000))) throw new ErroHttp(400, `${nome} ausente ou inválido.`);
  return s.replace(/\s+/g, "");
}

function mimePermitido(m: unknown, permitidos: string[]): string {
  const s = String(m ?? "").toLowerCase();
  if (!permitidos.some((p) => s.startsWith(p))) throw new ErroHttp(415, "Tipo de arquivo não permitido.");
  return s;
}

function contextoLegal(p: Record<string, unknown>): string {
  return JSON.stringify({
    situacao_vistoria: texto(p.situacaoVistoria, 60) || "1ª Vistoria",
    flagrante_risco: p.flagranteRisco === true,
    leis_selecionadas: Array.isArray(p.leis) ? p.leis.slice(0, 12).map((x) => texto(x, 160)) : [],
    catalogo_infracoes: Array.isArray(p.catalogo) ? p.catalogo.slice(0, 8) : [],
    trechos_legais: Array.isArray(p.trechos) ? p.trechos.slice(0, 10).map((t: Record<string, unknown>) => ({
      lei: texto(t.lei, 160), art: texto(t.art, 40), secao: texto(t.secao, 160), texto: texto(t.texto, 1200),
    })) : [],
    data_do_fato: texto(p.dataFato, 10) || new Date().toISOString().slice(0, 10),
    vigencias_da_tabela: Array.isArray(p.vigencias) ? p.vigencias.slice(0, 20) : [],
    tabela_valores_referencia: p.valoresRef ?? {},
  });
}

async function limiteDeUso(admin: ReturnType<typeof clienteServico>, s: Servidor, acao: string) {
  const { data: t } = await admin.from("dfp_tenants").select("limites").eq("id", s.tenant_id).maybeSingle();
  const lim = (t?.limites ?? {}) as Record<string, number>;
  const max = acao === "enviar_email_doc" ? (lim.emails_por_hora ?? 30) : (lim.ia_por_hora ?? 60);
  const desde = new Date(Date.now() - 3600_000).toISOString();
  let q = admin.from("dfp_ia_uso").select("id", { count: "exact", head: true }).eq("servidor_id", s.id).gte("ocorrido_em", desde);
  q = acao === "enviar_email_doc" ? q.eq("acao", acao) : q.neq("acao", "enviar_email_doc");
  const { count } = await q;
  if ((count ?? 0) >= max) throw new ErroHttp(429, "Limite de uso por hora atingido. Tente mais tarde.");
}

// ------------------------------------------------------------------ ações de IA
async function executarIa(acao: string, p: Record<string, unknown>, s: Servidor): Promise<unknown> {
  const gerarJson = (o: Parameters<typeof gerarJsonIa>[0]) => gerarJsonIa({ ...o, acao });
  switch (acao) {
    case "ler_doc": {
      const mime = mimePermitido(p.mimeType, ["image/", "application/pdf"]);
      return gerarJson({
        sistema: "Extraia dados de um documento fiscal municipal (notificação, intimação ou auto de infração), inclusive manuscrito. Transcreva números exatamente; se não tiver certeza, deixe vazio e use confianca baixa.",
        texto: `Tipo esperado: ${texto(p.docType, 30) || "intimacao"}. Extraia os campos.`,
        esquema: ESQ_LER_DOC,
        binarios: [{ mimeType: mime, base64: exigirBase64(p.imageBase64, "Arquivo") }],
      });
    }
    case "audio_ficha": {
      const mime = mimePermitido(p.mimeType, ["audio/"]);
      return gerarJson({
        sistema: "Transcreva o relato falado por um fiscal em campo e preencha somente os campos claramente ditos. Campos não mencionados ficam vazios (não deduza).",
        texto: "Preencha a ficha de vistoria a partir do áudio.",
        esquema: ESQ_AUDIO,
        binarios: [{ mimeType: mime, base64: exigirBase64(p.audioBase64, "Áudio") }],
      });
    }
    case "legenda_foto": {
      const mime = mimePermitido(p.mimeType, ["image/"]);
      return gerarJson({
        sistema: "Descreva de forma objetiva e factual o que a foto mostra, para instruir processo administrativo. Não identifique pessoas; não faça juízo de culpa.",
        texto: `Contexto da diligência: ${texto(p.contexto, 300)}`,
        esquema: ESQ_LEGENDA,
        binarios: [{ mimeType: mime, base64: exigirBase64(p.imageBase64, "Imagem") }],
        temperatura: 0.3,
      });
    }
    case "despacho":
      return gerarJson({
        sistema: "Redija despacho circunstanciado no padrão SEI, impessoal, na primeira pessoa do fiscal, sem acrescentar fatos que não estejam nos dados. Mantenha números de documentos exatamente como informados.",
        texto: `Rascunho: ${texto(p.rascunho, 6000)}\n\nDados da ficha (JSON): ${JSON.stringify(p.ficha ?? {}).slice(0, 6000)}\nFiscal: ${s.nome}`,
        esquema: ESQ_DESPACHO,
        temperatura: 0.3,
      });
    case "revisar_chefia":
      return gerarJson({
        sistema: "Faça pré-revisão de coerência de uma ficha de vistoria para a chefia: lacunas, contradições (ex.: irregularidade sem medida), prazos, ausência de fotos. Não decida pela chefia.",
        texto: `Ficha (JSON): ${JSON.stringify(p.ficha ?? {}).slice(0, 8000)}`,
        esquema: ESQ_REVISAO,
      });
    case "analise_gerencial":
      return gerarJson({
        sistema: "Produza análise gerencial curta a partir de estatísticas agregadas. Sugira ações de ofício por território e gargalos. Não recomende metas por número de autos lavrados; foque em regularização e prazos.",
        texto: `Estatísticas agregadas (JSON): ${JSON.stringify(p.stats ?? {}).slice(0, 8000)}`,
        esquema: ESQ_GERENCIAL,
        temperatura: 0.4,
      });
    case "consulta_legislacao":
      return gerarJson({
        sistema: `Responda à consulta jurídica do fiscal com base exclusiva nos trechos fornecidos. Em 1ª vistoria sem flagrante de risco, a regra é intimar antes de autuar, salvo se os trechos disserem o contrário.\n\n${NATUREZA_DOCUMENTOS}`,
        texto: `Pergunta: ${texto(p.pergunta, 1500)}\nContexto: ${contextoLegal(p)}`,
        esquema: ESQ_LEGAL,
      });
    case "consultar_multa":
      return gerarJson({
        sistema: `Enquadre a infração descrita: dispositivo violado, dispositivo da sanção, referência e o valor da tabela cuja vigência cobre a data do fato informada. Considere a situação (1ª vistoria x retorno/reincidência) e o flagrante exatamente como informados; não presuma reincidência. Informe se cabe auto (hipótese A ou B) ou se o caso é de intimação.\n\n${NATUREZA_DOCUMENTOS}`,
        texto: `Infração/relato: ${texto(p.infracao, 2500)}\nContexto: ${contextoLegal(p)}`,
        esquema: ESQ_LEGAL,
      });
  }
  throw new ErroHttp(400, "Ação não suportada.");
}

// ------------------------------------------------------------------ e-mail oficial
// Segurança: 1 destinatário validado; texto sem caracteres de controle; anexo = PDF oficial do servidor (assinado, se houver)
// com SHA-256 no corpo; limites por documento e por destinatário; chave de idempotência (sem envio duplicado);
// aviso de entrega pelo provedor (eventos assinados, função email-eventos) e link de confirmação IDENTIFICADA.
// v2.11: o ENVIO NUNCA É CIÊNCIA (Código de Posturas: ciência pessoal, edital, AR ou meio eletrônico COM confirmação).
//   - p.origem_canal {origem, referencia} é obrigatório (de onde veio o e-mail: informado pelo sujeito, cadastro mobiliário,
//     CNPJ/Receita, termo de adesão ou petição);
//   - o banco confere ANTES do envio (dfp_srv_email_destino_checar com p_por = servidor: as condições da entrega —
//     assinatura, ciência, bloqueio, fundamento — e o destino: recusa e-mail do município e de servidor);
//   - depois do envio, dfp_srv_entrega_email cria o token de confirmação (dfp_ciencia_tokens; não usa mais dfp_comunicacoes_tokens).
const MAX_ENVIOS_DOC_DIA = 3;
const MAX_ENVIOS_DESTINO_DIA = 10;
const ORIGENS_CANAL = new Set(["INFORMADO_PELO_SUJEITO", "CADASTRO_MOBILIARIO", "CNPJ_RECEITA", "TERMO_ADESAO", "PETICAO"]);

function erroBanco(e: { message?: string } | null, padrao = "Não foi possível registrar a entrega."): ErroHttp {
  return new ErroHttp(400, String(e?.message ?? padrao).replace(/^DFP:\s*/, ""));
}

function textoNivel(nivel: string): string {
  if (nivel === "S1") return "abra o link, veja o documento e confirme com o seu CPF (confirmação identificada)";
  if (nivel === "Q3") return "abra o link, veja o documento e assine o Termo de Ciência com certificado digital ICP-Brasil (e-CPF ou e-CNPJ)";
  return "abra o link, veja o documento e assine o Termo de Ciência com a sua conta gov.br (nível prata ou ouro) ou com certificado digital ICP-Brasil";
}

async function enviarEmailDocumento(admin: ReturnType<typeof clienteServico>, s: Servidor, p: Record<string, unknown>) {
  const docId = texto(p.documento_id, 80);
  const para = texto(p.para, 254).trim().toLowerCase();
  if (!emailValido(para)) throw new ErroHttp(400, "E-mail do destinatário inválido (informe um único endereço).");
  // p.autorizado (ciência tácita da v2.10) foi extinto e é ignorado
  const oc = (p.origem_canal && typeof p.origem_canal === "object" ? p.origem_canal : {}) as Record<string, unknown>;
  const origem = { origem: texto(oc.origem, 40).trim().toUpperCase(), referencia: semControle(oc.referencia ?? "", 200) };
  if (!ORIGENS_CANAL.has(origem.origem) || origem.referencia.length < 3) {
    throw new ErroHttp(400, "Informe de onde veio o e-mail (informado pelo sujeito, cadastro mobiliário, CNPJ/Receita, termo de adesão ou petição) e a referência.");
  }

  const { data: doc } = await admin.from("dfp_documentos")
    .select("id, tenant_id, tipo, numero_doc, codigo_verificacao, razao_social, fiscal_id, status_doc, pdf_path, pdf_assinado_path, hash_pdf_sha256, hash_pdf_assinado_sha256, assinatura_meio, ciencia_em, entrega_situacao")
    .eq("id", docId).eq("tenant_id", s.tenant_id).maybeSingle();
  if (!doc) throw new ErroHttp(404, "Documento não encontrado.");
  if (doc.fiscal_id !== s.id && s.role === "fiscal") throw new ErroHttp(403, "Sem permissão para enviar este documento.");
  if (["CANCELADO", "RETIFICADO", "RASCUNHO"].includes(doc.status_doc)) throw new ErroHttp(409, "Documento cancelado, retificado ou em rascunho não pode ser enviado.");
  // v2.10: só se entrega documento assinado por meio juridicamente válido (gov.br, ICP-Brasil ou SEI)
  if (!doc.assinatura_meio) throw new ErroHttp(409, "Assine o documento (gov.br, ICP-Brasil ou SEI) antes de enviá-lo ao contribuinte.");
  // v2.11: ciência "a renovar" (meio não vigente ou vício formal) admite nova entrega; ciência vigente, não
  if (doc.ciencia_em && doc.entrega_situacao === "CIENTE") throw new ErroHttp(409, "A ciência deste documento já foi registrada.");
  if (doc.entrega_situacao === "BLOQUEADO_CHEFIA" && s.role === "fiscal") throw new ErroHttp(409, "Entrega bloqueada — aguarde a decisão da chefia.");
  const caminho = doc.pdf_assinado_path || doc.pdf_path;
  if (!caminho) throw new ErroHttp(409, "PDF oficial ainda não sincronizado.");

  const desde = new Date(Date.now() - 86400_000).toISOString();
  const { count: nDoc } = await admin.from("dfp_comunicacoes").select("id", { count: "exact", head: true })
    .eq("tenant_id", s.tenant_id).eq("documento_id", doc.id).eq("canal", "EMAIL").gte("ocorrido_em", desde);
  if ((nDoc ?? 0) >= MAX_ENVIOS_DOC_DIA) throw new ErroHttp(429, `Este documento já foi enviado ${nDoc} vez(es) nas últimas 24 h. Aguarde ou use outro canal.`);
  const { count: nDest } = await admin.from("dfp_comunicacoes").select("id", { count: "exact", head: true })
    .eq("tenant_id", s.tenant_id).eq("destinatario", para).eq("canal", "EMAIL").gte("ocorrido_em", desde);
  if ((nDest ?? 0) >= MAX_ENVIOS_DESTINO_DIA) throw new ErroHttp(429, "Limite diário de e-mails para este destinatário atingido.");

  // o banco confere ANTES de enviar as mesmas condições da entrega (assinatura, ciência vigente, bloqueio da chefia,
  // fundamento legal, permissão de quem envia — p_por) e o destino (e-mail do município/servidor, origem do canal, meio
  // previsto no Código). Erro do banco → 400 com a mensagem, e nada é enviado.
  const { data: chk, error: eChk } = await admin.rpc("dfp_srv_email_destino_checar", {
    p_documento_id: doc.id, p_destino: para, p_origem: origem, p_por: s.id,
  });
  if (eChk) throw erroBanco(eChk, "E-mail do destinatário recusado.");
  const nivelExigido = String((chk as Record<string, unknown>)?.nivel_exigido ?? "N2");

  const { data: tenant } = await admin.from("dfp_tenants").select("nome_municipio, sigla_orgao, validation_base_url, canais").eq("id", s.tenant_id).maybeSingle();
  if (!tenant?.validation_base_url) {
    throw new ErroHttp(409, "Configure o endereço público do validador do município (Administração → Município) antes de enviar por e-mail: sem ele, o contribuinte não consegue confirmar.");
  }
  const { data: cfgT } = await admin.from("tenants").select("settings").eq("slug", s.tenant_id).maybeSingle();
  const diasConf = Math.min(10, Math.max(3, Number(((cfgT?.settings ?? {}) as Record<string, Record<string, unknown>>).ciencia?.eletronico_prazo_confirmacao_dias_uteis ?? 5) || 5));
  const { data: arquivo, error: eArq } = await admin.storage.from("dfp-documentos").download(caminho);
  if (eArq || !arquivo) throw new ErroHttp(500, "Não foi possível ler o PDF oficial.");
  const bytes = new Uint8Array(await arquivo.arrayBuffer());
  const hashAnexo = await sha256Hex(bytes);
  const esperado = doc.pdf_assinado_path ? doc.hash_pdf_assinado_sha256 : doc.hash_pdf_sha256;
  if (esperado && esperado !== hashAnexo) throw new ErroHttp(409, "O PDF no armazenamento não confere com o hash registrado. Envio bloqueado; avise a administração.");

  const canais = (tenant?.canais ?? {}) as Record<string, string>;
  const responderPara = emailValido(canais.email_atendimento ?? "") ? canais.email_atendimento.toLowerCase() : "";
  const base = tenant?.validation_base_url || "";
  const sep = base.includes("?") ? "&" : "?";
  const linkValidacao = base ? `${base}${sep}validar=${encodeURIComponent(doc.numero_doc)}&cod=${encodeURIComponent(doc.codigo_verificacao)}&m=${encodeURIComponent(doc.tenant_id)}` : "";
  const conf = await novoTokenConfirmacao();
  const linkConfirmacao = `${base}${sep}confirmar=${conf.token}`;
  const orgao = semControle(`${tenant?.sigla_orgao ?? ""} — ${tenant?.nome_municipio ?? ""}`, 120);
  const assunto = semControle(`${doc.tipo} Nº ${doc.numero_doc} — ${orgao}`, 160);
  const linhas = (link: string) => [
    `Prezado(a) responsável por ${semControle(doc.razao_social || "estabelecimento", 160)},`,
    "",
    `Segue, em anexo, o documento oficial ${doc.tipo} Nº ${doc.numero_doc}, emitido pela fiscalização municipal (${orgao}).`,
    "",
    "IMPORTANTE: o envio deste e-mail NÃO é ciência do documento. A ciência só é registrada com a sua confirmação IDENTIFICADA.",
    link ? `Para confirmar, ${textoNivel(nivelExigido)}: ${link}` : "",
    `Se a confirmação não for feita em até ${diasConf} dias úteis, a fiscalização fará a entrega pessoalmente ou por carta com aviso de recebimento (AR).`,
    "Os prazos do documento só começam a contar a partir da ciência.",
    "",
    linkValidacao ? `Confira a autenticidade: ${linkValidacao}` : `Código verificador: ${doc.codigo_verificacao}`,
    `Resumo SHA-256 do PDF anexo (${doc.pdf_assinado_path ? "versão assinada digitalmente" : "documento oficial"}): ${hashAnexo}`,
    "",
    canais.endereco_apresentacao ? `Atendimento e apresentação de documentos: ${semControle(canais.endereco_apresentacao, 300)}` : "",
    responderPara ? `Dúvidas: responda a este e-mail ou escreva para ${responderPara}.` : "",
    "",
    "SEGURANÇA: a prefeitura não pede pagamento, senha ou dados bancários por link neste e-mail. Guias e boletos só pelos canais oficiais. Na dúvida, valide o documento pelo endereço acima. A confirmação pede só o seu nome e CPF (ou a assinatura gov.br/ICP-Brasil), nunca senhas.",
  ].filter((l, i, a) => l !== "" || (i > 0 && a[i - 1] !== "")).join("\n");
  const corpo = linhas(linkConfirmacao);

  const destinoReal = AMBIENTE === "producao" ? para : (Deno.env.get("DFP_EMAIL_SANDBOX_PARA") ?? "");
  const provedor = (Deno.env.get("DFP_EMAIL_PROVEDOR") ?? (Deno.env.get("RESEND_API_KEY") ? "resend" : "simulado")).toLowerCase();
  if (provedor === "simulado" && AMBIENTE === "producao") throw new ErroHttp(503, "Envio de e-mail não configurado em produção (RESEND_API_KEY).");
  const avisoEntrega = provedor === "resend" && !!Deno.env.get("RESEND_WEBHOOK_SECRET");
  let status = "ENVIADO";
  let protocolo = "";
  if (provedor === "simulado") {
    status = "SANDBOX";
    protocolo = "simulado-nao-enviado";
  } else if (!destinoReal || !emailValido(destinoReal)) {
    status = "SANDBOX";
    protocolo = "bloqueado-fora-de-producao";
  } else {
    const chave = Deno.env.get("RESEND_API_KEY") ?? "";
    const remetente = semControle(Deno.env.get("DFP_EMAIL_FROM") ?? "", 200);
    if (!chave || !remetente) throw new ErroHttp(503, "Envio de e-mail não configurado (RESEND_API_KEY / DFP_EMAIL_FROM).");
    const cabecalhos: Record<string, string> = { "X-DFP-Documento": doc.numero_doc };
    if (responderPara) { cabecalhos["Disposition-Notification-To"] = responderPara; cabecalhos["Return-Receipt-To"] = responderPara; }
    const idem = `dfp-${doc.id}-${(await sha256Hex(para)).slice(0, 16)}-${Math.floor(Date.now() / 600_000)}`;
    const r = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { "Authorization": `Bearer ${chave}`, "Content-Type": "application/json", "Idempotency-Key": idem },
      body: JSON.stringify({
        from: remetente, to: [destinoReal], subject: assunto, text: corpo,
        ...(responderPara ? { reply_to: responderPara } : {}),
        headers: cabecalhos,
        tags: [{ name: "dfp_municipio", value: doc.tenant_id.replace(/[^A-Za-z0-9_-]/g, "_") }, { name: "dfp_documento", value: doc.id.replace(/[^A-Za-z0-9_-]/g, "_") }],
        attachments: [{ filename: `${doc.numero_doc}.pdf`, content: base64DeBytes(bytes) }],
      }),
    });
    const resp = await r.json().catch(() => ({}));
    if (!r.ok) {
      status = "FALHA";
      protocolo = `HTTP ${r.status}`;
    } else {
      protocolo = semControle((resp as Record<string, unknown>).id ?? "ok", 100);
    }
  }

  const { data: com } = await admin.from("dfp_comunicacoes").insert({
    tenant_id: s.tenant_id, documento_id: doc.id, numero_doc: doc.numero_doc, canal: "EMAIL",
    destinatario: para, status, protocolo_provedor: protocolo, servidor_id: s.id,
    detalhes: {
      ambiente: AMBIENTE, provedor, assunto, arquivo: caminho, hash_anexo_sha256: hashAnexo,
      versao_assinada: !!doc.pdf_assinado_path, aviso_entrega: avisoEntrega, confirmacao_recebimento: true,
      nivel_exigido: nivelExigido, origem_canal: origem.origem, envio_nao_e_ciencia: true,
      ...(provedor === "simulado" ? { corpo: linhas("[link de confirmação identificada]") } : {}),
    },
  }).select("id, hash_comprovante_sha256").single();
  if (com && status === "ENVIADO") {
    await admin.from("dfp_comunicacoes_eventos").insert({ tenant_id: s.tenant_id, comunicacao_id: com.id, documento_id: doc.id,
      tipo: "ENVIO_ACEITO", origem: "PROVEDOR", id_externo: `aceito:${protocolo}`, detalhes: { provedor } }).then(() => {}, () => {});
  }
  if (status === "FALHA") throw new ErroHttp(502, "O provedor de e-mail recusou o envio. Use o compartilhamento manual.");
  // trilha da entrega + token de confirmação identificada (o envio não é ciência; sem confirmação em N dias úteis,
  // o documento vai para "eletrônico sem confirmação" e deve ser entregue pessoalmente ou por AR)
  const { data: ent, error: eEnt } = await admin.rpc("dfp_srv_entrega_email", {
    p_documento_id: doc.id, p_comunicacao_id: com?.id ?? null, p_token_sha256: conf.hash, p_destino: para, p_origem: origem, p_por: s.id,
  });
  if (eEnt) {
    console.error("ler-documento (entrega_email):", eEnt.message);
    throw new ErroHttp(409, `O e-mail foi ${status === "ENVIADO" ? "enviado" : "processado"}, mas a entrega não foi registrada e o link de confirmação NÃO vale: `
      + `${String(eEnt.message ?? "").replace(/^DFP:\s*/, "")}. Entregue pessoalmente ou por AR.`);
  }
  if (status === "ENVIADO" && ["EMITIDO", "ASSINADO"].includes(doc.status_doc)) {
    await admin.from("dfp_documentos").update({ status_doc: "ENVIADO" }).eq("id", doc.id);
  }
  const e = (ent ?? {}) as Record<string, unknown>;
  return {
    sent: status === "ENVIADO", sandbox: status === "SANDBOX", id: protocolo, comunicacao: com,
    aviso_entrega: avisoEntrega, confirmacao_recebimento: true, hash_anexo_sha256: hashAnexo,
    situacao: e.situacao ?? "ENVIADO_ELETRONICO", nivel_exigido: e.nivel_exigido ?? nivelExigido, confirmar_ate: e.confirmar_ate ?? null,
    compartilhado: e.compartilhado === true, envio_nao_e_ciencia: true,
    // só fora de produção e com envio simulado: o link aparece para quem está testando
    ...(status === "SANDBOX" && AMBIENTE !== "producao" ? { link_confirmacao_teste: linkConfirmacao } : {}),
  };
}

// ------------------------------------------------------------------ servidor HTTP
type Admin = ReturnType<typeof clienteServico>;

/** Tratamento do pedido (exportado para os testes de integração, que injetam o cliente de serviço). */
export async function tratar(req: Request, admin: Admin): Promise<Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cabecalhosCors(req) });
  if (req.method !== "POST") return json(req, 405, { ok: false, error: "Método não permitido." });
  if (!origemPermitida(req)) return json(req, 403, { ok: false, error: "Origem não autorizada." });

  const tamanho = Number(req.headers.get("content-length") ?? "0");
  if (tamanho > MAX_BYTES) return json(req, 413, { ok: false, error: "Arquivo muito grande (máx. 14 MB)." });

  let acao = "";
  let servidor: Servidor | null = null;
  try {
    const bruto = await req.text();
    if (bruto.length > MAX_BYTES * 1.4) throw new ErroHttp(413, "Arquivo muito grande.");
    const p = JSON.parse(bruto || "{}") as Record<string, unknown>;
    acao = texto(p.action, 40);
    if (!ACOES.has(acao)) throw new ErroHttp(400, "Ação não permitida.");

    const ctx = await exigirServidor(req, admin);
    servidor = ctx.servidor;
    if (ACOES_CHEFIA.has(acao) && servidor.role === "fiscal") throw new ErroHttp(403, "Ação restrita à chefia.");
    await exigirModulo(admin, servidor.tenant_id, "campo_core");
    if (MODULO_DA_ACAO[acao]) await exigirModulo(admin, servidor.tenant_id, MODULO_DA_ACAO[acao]);
    await limiteDeUso(admin, servidor, acao);

    const data = acao === "enviar_email_doc"
      ? await enviarEmailDocumento(admin, servidor, p)
      : await executarIa(acao, p, servidor);

    await admin.from("dfp_ia_uso").insert({ tenant_id: servidor.tenant_id, servidor_id: servidor.id, acao, bytes_entrada: bruto.length, sucesso: true });
    return json(req, 200, { ok: true, data, aviso: acao === "enviar_email_doc" ? undefined : "Sugestão gerada por IA — revise antes de usar." });
  } catch (e) {
    const status = e instanceof ErroHttp ? e.status : 500;
    const mensagem = e instanceof ErroHttp ? e.message : "Erro interno.";
    if (servidor) {
      await admin.from("dfp_ia_uso").insert({ tenant_id: servidor.tenant_id, servidor_id: servidor.id, acao: acao || "desconhecida", sucesso: false }).then(() => {}, () => {});
    }
    if (!(e instanceof ErroHttp)) console.error("ler-documento:", e);
    return json(req, status, { ok: false, error: mensagem });
  }
}

if (import.meta.main) Deno.serve((req: Request) => tratar(req, clienteServico()));
