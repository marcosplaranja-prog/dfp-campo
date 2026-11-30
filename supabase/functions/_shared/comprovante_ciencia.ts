// Comprovante de ciência e entrega (v2.11), nº <ato>/CC. PDF gerado no servidor SÓ com os dados do banco
// (dfp_srv_comprovante_dados) e gravado uma única vez (dfp_srv_comprovante_registrar). Chama-se "comprovante", não
// "certidão": não há fé pública de servidor nem assinatura do órgão nesta versão.
// Nunca mostra CPF completo, HMAC, IP completo, telefone, e-mail ou geolocalização exata.
import qrcode from "npm:qrcode-generator@1.4.4";
import { dataBr, dataHoraBr, EscritorPdf, fusoValido, rotuloFuso } from "./pdf_escritor.ts";
import { fundamentoTexto, NIVEIS, QUALIDADES } from "./termo_ciencia.ts";

// deno-lint-ignore no-explicit-any
type J = Record<string, any>;

export const MODELO_COMPROVANTE = "CC_V1";

export const MEIOS: Record<string, string> = {
  PRESENCIAL: "Entrega pessoal",
  AR: "Correios — aviso de recebimento (AR)",
  EDITAL: "Edital publicado no Diário Oficial",
  DIARIO_OFICIAL: "Edital publicado no Diário Oficial",
  EMAIL_CONFIRMADO: "E-mail com confirmação identificada",
  WHATSAPP_CONFIRMADO: "WhatsApp com confirmação identificada",
  DOMICILIO_ELETRONICO: "Domicílio tributário eletrônico",
  COMPARECIMENTO: "Comparecimento espontâneo",
};

const ASSINATURAS: Record<string, string> = {
  ELETRONICA_SIMPLES_IDENTIFICADA: "assinatura eletrônica simples identificada (confirmação com CPF no celular do recebedor)",
  GOVBR_AVANCADA: "assinatura eletrônica avançada gov.br no Termo de Ciência",
  ICP_BRASIL_QUALIFICADA: "assinatura eletrônica qualificada ICP-Brasil no Termo de Ciência",
  MANUSCRITA_EM_VIA_IMPRESSA: "assinatura à mão na via impressa (foto arquivada)",
};

const AGENTE: Record<string, string> = {
  GOVBR: "gov.br (assinatura avançada, A2)",
  ICP: "certificado ICP-Brasil (assinatura qualificada, Q3)",
  SEI: "SEI (assinatura eletrônica do sistema do município)",
  DEMO: "assinatura simulada (município de demonstração)",
  SIMULADA_DEMO: "assinatura simulada (município de demonstração)",
};

/** Chaves que nunca saem no comprovante (dados pessoais completos, HMAC, caminhos internos). */
const PROIBIDAS = /^(cpf|cpf_[a-z_]+|doc_hmac|[a-z_]*hmac[a-z_]*|telefone|email|ip|user_agent|geo|doc_numero|nonce[a-z_]*|install[a-z_]*|[a-z_]*path)$/i;
/** Chaves já mostradas em outras seções. */
const JA_MOSTRADAS = new Set(["recebedor", "doc_mascarado", "qualidade", "cargo", "declaracao_versao", "regra_data", "entrega_id", "nome"]);

const ROTULOS: Record<string, string> = {
  assinatura: "Forma de assinatura", assinatura_status: "Situação da verificação da assinatura", assinante: "Assinante (certificado)",
  emissor: "Emissor do certificado", serie: "Nº de série do certificado", validade: "Validade do certificado",
  revogacao_consultada: "Revogação (LCR/OCSP) consultada", termo_sha256: "SHA-256 do Termo de Ciência assinado",
  ip_truncado: "IP (truncado)", navegador: "Navegador (família)", pdf_acessado_em: "Inteiro teor acessado em",
  pdf_sha256: "SHA-256 do inteiro teor servido", aparelho: "Sinais de confirmação no aparelho do fiscal",
  sinais_risco: "Sinais de risco", via_sha256: "SHA-256 da foto da via assinada", teor: "Forma de entrega do inteiro teor",
  recibo_em: "Data e hora do recibo", arquivo_lote: "Lote do arquivo da via física", data_ar: "Data no AR",
  data_rastreamento: "Data no rastreamento", codigo_ar: "Código do AR", servico: "Serviço postal", eh_titular: "Recebido pelo titular",
  geo_aprox: "Geolocalização aproximada (3 casas)", distancia_m: "Distância até o endereço (m)", geo_justificativa: "Justificativa da posição",
  edicao: "Edição do Diário Oficial", pagina: "Página", data_publicacao: "Data da publicação", url: "Endereço da publicação",
  arquivo_sha256: "SHA-256 do arquivo", protocolo: "Protocolo", manifestacao_sha256: "SHA-256 da manifestação", canal: "Canal",
  edital_dias: "Dias do edital", forma: "Forma", checklist: "Conferência da via", comprovante_sha256: "SHA-256 da imagem do AR (frente)",
  verso_sha256: "SHA-256 da imagem do AR (verso)", rastreamento_sha256: "SHA-256 do rastreamento", fundamento: "Fundamento",
  dias_presuncao: "Dias até a ciência presumida (edital)", endereco_origem: "Origem do endereço", mao_propria: "Mão Própria",
  despacho_sha256: "SHA-256 do despacho de autorização", autorizado_por: "Autorizado por", recebedor_documento: "Documento do recebedor (AR)",
};

const NIVEIS_MEIO: Record<string, string> = {
  AR: "AR — aviso de recebimento dos Correios", EDITAL: "Edital — publicação no Diário Oficial",
  COMPARECIMENTO: "Comparecimento espontâneo", DOMICILIO_ELETRONICO: "Domicílio tributário eletrônico",
};

const VALORES: Record<string, string> = {
  VIA_IMPRESSA: "via impressa entregue", QR_DOWNLOAD: "download pelo QR Code no celular do recebedor",
  VALIDA: "válida (cadeia conferida)", VALIDA_SEM_CADEIA: "válida sem cadeia conferida (demonstração)",
};

/** Valor legível; datas com hora no fuso do município (as datas puras AAAA-MM-DD não mudam de fuso). */
function legivel(k: string, v: unknown, fuso: string): string {
  if (v === true) return "sim";
  if (v === false) return "não";
  if (typeof v === "string") {
    if (VALORES[v]) return VALORES[v];
    if (k === "assinatura" && ASSINATURAS[v]) return ASSINATURAS[v];
    if (/^\d{4}-\d{2}-\d{2}T/.test(v)) return dataHoraBr(v, fuso);
    if (/^\d{4}-\d{2}-\d{2}$/.test(v)) return dataBr(v, fuso);
    return v;
  }
  if (Array.isArray(v)) return v.map((x) => legivel(k, x, fuso)).join(", ");
  if (v && typeof v === "object") {
    return Object.entries(semPii(v as J)).map(([kk, vv]) => `${kk.replace(/_/g, " ")}: ${legivel(kk, vv, fuso)}`).join("; ");
  }
  return String(v ?? "");
}

/** Remove, em qualquer nível, as chaves de dados pessoais completos e caminhos internos. */
export function semPii(o: J): J {
  const out: J = {};
  for (const [k, v] of Object.entries(o ?? {})) {
    if (PROIBIDAS.test(k)) continue;
    out[k] = v && typeof v === "object" && !Array.isArray(v) ? semPii(v) : v;
  }
  return out;
}

export function linkValidacao(d: J): string {
  const base = String(d.validacao_url ?? "");
  if (!base) return "";
  const sep = base.includes("?") ? "&" : "?";
  return `${base}${sep}validar=${encodeURIComponent(d.ato?.numero ?? "")}&cod=${encodeURIComponent(d.ato?.codigo ?? "")}&m=${encodeURIComponent(d.tenant_id ?? "")}`;
}

function regraDataPadrao(meio: string): string {
  switch (meio) {
    case "PRESENCIAL": return "data da confirmação do recebedor (hora do servidor) ou data e hora do recibo assinado (via impressa)";
    case "EMAIL_CONFIRMADO":
    case "WHATSAPP_CONFIRMADO": return "data da confirmação identificada do recebedor (o envio não é ciência)";
    case "AR": return "data do recebimento no AR (vale a mais tardia entre o AR e o rastreamento)";
    case "EDITAL": return "data da publicação + dias do edital";
    case "COMPARECIMENTO": return "data do protocolo da manifestação que cita o ato";
    default: return "";
  }
}

/** Monta o PDF do comprovante a partir do retorno de dfp_srv_comprovante_dados (status 'ok').
 *  Datas e horas no fuso do município (d.fuso, de app.fuso); sem ele, America/Sao_Paulo. */
export async function montarComprovante(d: J, opts: { geradoEm?: Date } = {}): Promise<Uint8Array> {
  const demo = d.demonstracao === true;
  const fuso = fusoValido(d.fuso);
  const quando = (iso: unknown) => dataHoraBr(iso, fuso);
  const dia = (iso: unknown) => dataBr(iso, fuso);
  const leg = (k: string, v: unknown) => legivel(k, v, fuso);
  const c: J = d.ciencia ?? {};
  const ato: J = d.ato ?? {};
  const rec: J = d.recebedor ?? {};
  const agora = opts.geradoEm ?? new Date();
  const numero = d.numero_comprovante ?? `${ato.numero}/CC`;
  const e = await EscritorPdf.criar(`Comprovante de ciência e entrega ${numero}`, {
    marcaDagua: demo ? "DEMONSTRAÇÃO — dados fictícios" : "",
    rodape: "Comprovante gerado automaticamente a partir de registros de gravação única; a integridade pode ser conferida pelo SHA-256 "
      + "no validador público." + (demo ? " DEMONSTRAÇÃO — dados fictícios." : ""),
    criadoEm: agora,
  });

  // 1. Órgão e fundamento
  e.texto([d.orgao, d.municipio].filter(Boolean).join(" • "), { fonte: e.negrito, tam: 11 });
  e.titulo(`COMPROVANTE DE CIÊNCIA E ENTREGA Nº ${numero}`, 14);
  e.texto("Comprovante (não é certidão): reúne, sem interpretação, os registros de gravação única do sistema sobre a entrega e a ciência do ato.", { tam: 8.5 });
  if (demo) e.caixa("DEMONSTRAÇÃO — dados fictícios. Este comprovante não tem validade jurídica.", { negrito: true });
  e.secao("1. Órgão e fundamento");
  for (const f of fundamentoTexto(d.fundamento)) e.texto(`• ${f}`, { tam: 9 });
  e.campo("Versão da regra de ciência congelada no ato", d.regra_versao);

  // 2. Ato
  e.secao("2. Ato");
  e.campo("Tipo e número", `${ato.tipo ?? ""} Nº ${ato.numero ?? ""}`);
  e.campo("Código verificador", ato.codigo);
  e.campo("Emitido em", quando(ato.emitido_em));
  e.hash("SHA-256 do PDF emitido", ato.hash_pdf);
  e.hash("SHA-256 do PDF assinado", ato.hash_pdf_assinado);
  e.campo("Assinatura do agente", [AGENTE[ato.assinatura_meio] ?? ato.assinatura_meio, ato.assinatura_assinante,
    ato.assinatura_data ? `em ${quando(ato.assinatura_data)}` : "", ato.assinatura_status ? `verificação: ${leg("assinatura_status", ato.assinatura_status)}` : ""]
    .filter(Boolean).join(" — "));

  // 3. Sujeito passivo
  const suj: J = d.sujeito ?? {};
  e.secao("3. Sujeito passivo");
  e.campo("Nome ou razão social", suj.nome);
  e.campo(suj.natureza === "PJ" ? "CNPJ" : "CPF", suj.documento);
  e.campo("Natureza", suj.natureza === "PJ" ? "Pessoa jurídica" : suj.natureza === "PF" ? "Pessoa física" : suj.natureza);

  // 4. Resultado
  e.secao("4. Resultado");
  e.campo("Meio", MEIOS[c.meio] ?? c.meio);
  const atende = c.atende === false ? "NÃO ATENDE" : "ATENDE";
  if (c.nivel_minimo) {
    e.campo("Nível alcançado × mínimo exigido", `${c.nivel ?? "—"} × ${c.nivel_minimo} — ${atende}`);
    if (c.nivel && NIVEIS[c.nivel]) e.texto(NIVEIS[c.nivel], { tam: 8.5, recuo: 10 });
  } else {
    e.campo("Nível", `${NIVEIS_MEIO[c.nivel] ?? NIVEIS[c.nivel] ?? c.nivel ?? "—"} — meio previsto no Código de Posturas, sem nível de assinatura a comparar — ${atende}`);
  }
  const comHora = ["PRESENCIAL", "EMAIL_CONFIRMADO", "WHATSAPP_CONFIRMADO"].includes(c.meio);
  // via assinada (M2): a hora é a do recibo, declarada na via e informada pelo fiscal — não é a hora do servidor
  const doRecibo = !!(c.evidencias && (c.evidencias.recibo_em || c.evidencias.assinatura === "MANUSCRITA_EM_VIA_IMPRESSA"))
    || (c.meio === "PRESENCIAL" && c.nivel === "M2");
  const origemHora = doRecibo ? "data e hora declaradas no recibo assinado, informadas pelo fiscal" : "hora do servidor";
  e.campo("Data da ciência", `${dia(c.data)}${comHora && c.hora ? ` às ${quando(c.hora).split(" ")[1] ?? ""} (${origemHora}, ${rotuloFuso(fuso)})` : ""}`);
  if (!comHora && c.hora) e.campo("Registrada no sistema em", `${quando(c.hora)} (${rotuloFuso(fuso)})`);
  e.campo("Regra da data", c.regra_data || regraDataPadrao(c.meio));
  e.campo("Início do prazo", c.prazo_inicio ? `${dia(c.prazo_inicio)} (primeiro dia útil seguinte à ciência, salvo regra diversa do município)` : "—");
  e.campo("Prazo e vencimento", c.prazo_dias ? `${c.prazo_dias} dia(s) — vence em ${dia(c.prazo_vencimento)} (calendário do município)` : (c.prazo_vencimento ? `vence em ${dia(c.prazo_vencimento)}` : "sem prazo"));
  if (c.renovacao) e.texto("Renovação: esta ciência substitui a anterior, considerada não vigente (meio não vigente ou vício formal).", { tam: 9 });

  // 5. Recebedor
  e.secao("5. Recebedor");
  if (!rec.nome && ["EDITAL", "DIARIO_OFICIAL"].includes(c.meio)) {
    e.texto("Não se aplica: ciência por edital (presumida na data indicada, após a publicação).", { tam: 9.5 });
  } else {
    e.campo("Nome", rec.nome);
    e.campo("Documento", rec.documento);
    e.campo("Qualidade", QUALIDADES[rec.qualidade] ?? rec.qualidade);
  }
  if (rec.cargo) e.campo("Função/cargo", rec.cargo);
  if (["PRESENCIAL", "EMAIL_CONFIRMADO", "WHATSAPP_CONFIRMADO"].includes(c.meio)) e.campo("Maioridade", "declarada pelo recebedor");
  const provas: J[] = Array.isArray(d.provas) ? d.provas : [];
  if (provas.length) {
    e.texto("Prova da qualidade:", { fonte: e.negrito, tam: 9.5 });
    for (const p of provas) {
      const tipo = p.tipo === "QSA_DADOS_ABERTOS" ? "QSA (dados abertos do CNPJ — diligência, não certidão)" : String(p.tipo ?? "").replace(/_/g, " ").toLowerCase();
      e.texto(`• ${tipo}${p.resultado ? ` — ${String(p.resultado).replace(/_/g, " ").toLowerCase()}` : ""}${p.conferido_em ? ` — em ${quando(p.conferido_em)}` : ""}`, { tam: 9, recuo: 6 });
      if (p.sha256) e.hash("SHA-256", p.sha256, 16);
    }
  }
  if (rec.declaracao) {
    e.texto(`Declaração aceita (versão ${rec.declaracao.versao ?? "—"}):`, { fonte: e.negrito, tam: 9.5 });
    if (rec.declaracao.texto) e.caixa(rec.declaracao.texto, { tam: 8.5 });
    e.hash("SHA-256 do texto da declaração", rec.declaracao.sha256);
  }

  // 6. Evidências técnicas
  e.secao("6. Evidências técnicas");
  e.campo("Hora", `registros no horário do servidor, no fuso do município (${rotuloFuso(fuso)}); a data da ciência segue a regra indicada acima`);
  const ev = semPii(c.evidencias ?? {});
  for (const [k, v] of Object.entries(ev)) {
    if (JA_MOSTRADAS.has(k) || v === null || v === undefined || v === "") continue;
    if (/sha256$/.test(k)) e.hash(ROTULOS[k] ?? k.replace(/_/g, " "), v);
    else e.campo(ROTULOS[k] ?? k.replace(/_/g, " "), leg(k, v));
  }

  // 7. Cronologia
  const cron: J[] = Array.isArray(d.cronologia) ? d.cronologia : [];
  e.secao("7. Cronologia da entrega (trilha encadeada)");
  if (!cron.length) e.texto("Sem eventos registrados.", { tam: 9 });
  cron.forEach((ev2, i) => {
    e.texto(`${i + 1}. ${quando(ev2.em)} — ${MEIOS[ev2.meio] ?? ev2.meio ?? ""} — ${String(ev2.evento ?? "").replace(/_/g, " ").toLowerCase()}`,
      { fonte: e.negrito, tam: 9 });
    const det = semPii(ev2.detalhes ?? {});
    const resumo = Object.entries(det).filter(([, v]) => v !== null && v !== "" && v !== undefined)
      .map(([k, v]) => `${(ROTULOS[k] ?? k.replace(/_/g, " ")).toLowerCase()}: ${leg(k, v)}`).join("; ");
    if (resumo) e.texto(resumo, { tam: 8, recuo: 10 });
    e.texto(`hash ${ev2.hash ?? "—"}`, { fonte: e.mono, tam: 7, recuo: 10, depois: 0 });
    e.texto(`anterior ${ev2.hash_anterior ?? "(primeiro registro)"}`, { fonte: e.mono, tam: 7, recuo: 10 });
  });

  // 8. Integridade, âncora e validador
  e.secao("8. Integridade e validação");
  e.hash("Hash do registro de ciência", c.hash);
  e.hash("Hash anterior (último registro da trilha antes da ciência)", c.hash_anterior);
  e.hash("Hash final da trilha (último evento registrado até a emissão deste comprovante)", cron.length ? cron[cron.length - 1].hash : c.hash);
  if (d.ancora?.hash_raiz) e.campo("Âncora diária do município", `${dia(d.ancora.dia)} — hash raiz ${d.ancora.hash_raiz}`, { mono: true });
  else e.campo("Âncora diária do município", "ainda não gerada (a âncora do dia é calculada na madrugada seguinte; confira depois no validador)");
  const link = linkValidacao(d);
  if (link) {
    const q = qrcode(0, "M");
    q.addData(link);
    q.make();
    const n = q.getModuleCount();
    const mod = Array.from({ length: n }, (_, r) => Array.from({ length: n }, (_, cc) => q.isDark(r, cc)));
    e.qr(mod, `Confira este ato e esta ciência no validador público (nº ${ato.numero ?? ""} e código ${ato.codigo ?? ""}): ${link}`);
  } else {
    e.texto(`Confira no validador público do município com o nº ${ato.numero ?? ""} e o código ${ato.codigo ?? ""}.`, { tam: 9 });
  }
  e.campo("Comprovante gerado em", `${quando(agora.toISOString())} (${rotuloFuso(fuso)}) — modelo ${MODELO_COMPROVANTE}`);
  return await e.salvar();
}
