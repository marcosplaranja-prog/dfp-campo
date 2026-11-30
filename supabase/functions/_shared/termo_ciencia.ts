// Termo de Ciência (v2.11): documento que o RECEBEDOR assina com gov.br (assinatura avançada, A2) ou com certificado
// ICP-Brasil (qualificada, Q3) para dar ciência de um ato fiscal a distância ou quando o fiscal escolhe "gov.br/ICP".
// Gerado só no servidor (Edge Function confirmar-recebimento) a partir dos dados devolvidos pelo banco
// (dfp_srv_ciencia_eletronica, ação 'preparar_termo'). O PDF base fica gravado; o assinado tem de começar exatamente
// com ele (assinatura incremental) — a verificação é feita por verificarPdfAssinado(..., {original: termo}).
import { dataHoraBr, EscritorPdf, fusoValido, rotuloFuso } from "./pdf_escritor.ts";

export interface Declaracao { versao?: string; texto?: string; sha256?: string }
export interface DadosTermo {
  tipo: string; numero: string; codigo: string; emitido_em?: string | null; pdf_sha256?: string | null;
  contribuinte?: string | null; documento_contribuinte?: string | null; natureza?: string | null;
  recebedor: string; cpf_mascarado?: string | null; qualidade?: string | null; cargo?: string | null;
  canal?: string | null; nivel_exigido?: string | null;
  declaracao?: Declaracao | null; privacidade?: Declaracao | null;
  fundamento?: Record<string, unknown> | null;
  gerado_em: string; demonstracao?: boolean; orgao?: string | null;
  /** fuso IANA do município (app.fuso), devolvido pelo banco em preparar_termo */
  fuso?: string | null;
}

export const QUALIDADES: Record<string, string> = {
  TITULAR: "Titular (o próprio sujeito passivo)",
  REPRESENTANTE_LEGAL: "Representante legal",
  PROCURADOR: "Procurador(a)",
  PREPOSTO_GERENTE: "Gerente ou encarregado (preposto)",
  COLABORADOR: "Colaborador(a) no estabelecimento",
  TERCEIRO_NO_DOMICILIO: "Terceiro no domicílio",
  NAO_SE_APLICA: "Não se aplica",
};

export const NIVEIS: Record<string, string> = {
  S1: "S1 — assinatura eletrônica simples identificada (confirmação no celular do recebedor)",
  M2: "M2 — via impressa assinada à mão",
  A2: "A2 — assinatura eletrônica avançada (gov.br)",
  N2: "N2 — assinatura avançada gov.br, via assinada à mão ou ICP-Brasil",
  Q3: "Q3 — assinatura eletrônica qualificada (certificado ICP-Brasil)",
};

export const CANAIS: Record<string, string> = {
  PRESENCIAL: "Entrega pessoal (QR Code mostrado pelo fiscal)",
  PRESENCIAL_GOVBR: "Entrega pessoal — assinatura gov.br ou ICP-Brasil",
  EMAIL: "E-mail com confirmação identificada",
  WHATSAPP: "WhatsApp com confirmação identificada",
};

export function fundamentoTexto(f: Record<string, unknown> | null | undefined): string[] {
  const s = (k: string) => String(f?.[k] ?? "").trim();
  const out: string[] = [];
  if (s("lei_processo_local")) out.push(`Processo administrativo: ${s("lei_processo_local")}`);
  if (s("lei_posturas") || s("artigo_ciencia")) {
    out.push(`Código de Posturas: ${[s("lei_posturas"), s("artigo_ciencia")].filter(Boolean).join(", ")} (ciência pessoal, edital no Diário Oficial, AR ou meio eletrônico com confirmação)`);
  }
  if (s("ato_nivel_minimo")) out.push(`Nível mínimo de assinatura: ${s("ato_nivel_minimo")} (Lei 14.063/2020, art. 5º)`);
  out.push("Lei 14.063/2020 (níveis de assinatura eletrônica) e Lei 9.784/1999 (aplicação subsidiária)");
  return out;
}

/** Monta o PDF do Termo de Ciência. Mesmo conteúdo → mesmo arquivo (datas do PDF fixadas em gerado_em). */
export async function montarTermoCiencia(t: DadosTermo): Promise<Uint8Array> {
  const demo = t.demonstracao === true;
  const fuso = fusoValido(t.fuso);
  const quando = (iso: unknown) => dataHoraBr(iso, fuso);
  const hora = rotuloFuso(fuso);
  const e = await EscritorPdf.criar(`Termo de Ciência — ${t.numero}`, {
    marcaDagua: demo ? "DEMONSTRAÇÃO — dados fictícios" : "",
    rodape: `Termo de Ciência — ${t.tipo} Nº ${t.numero} — gerado pelo servidor do DFP Campo em ${quando(t.gerado_em)} (${hora}). `
      + "Assine sem alterar o conteúdo: qualquer alteração invalida a ciência.",
    criadoEm: new Date(t.gerado_em),
  });
  if (t.orgao) e.texto(t.orgao, { fonte: e.negrito, tam: 11 });
  e.titulo("TERMO DE CIÊNCIA", 16);
  const exigido = t.nivel_exigido === "Q3" ? "Q3 — somente certificado digital ICP-Brasil (assinatura qualificada)"
    : "N2 — assinatura gov.br (avançada) ou certificado ICP-Brasil (qualificada)";
  e.texto(`Documento para assinatura do recebedor — nível exigido: ${exigido}`, { tam: 9.5 });
  if (demo) e.caixa("DEMONSTRAÇÃO — dados fictícios. Este termo não tem validade jurídica.", { negrito: true });

  e.secao("1. Ato fiscal");
  e.campo("Tipo", t.tipo);
  e.campo("Número", t.numero);
  e.campo("Código verificador", t.codigo);
  if (t.emitido_em) e.campo("Emitido em", quando(t.emitido_em));
  e.hash("SHA-256 do PDF do ato (inteiro teor disponibilizado)", t.pdf_sha256);

  e.secao("2. Sujeito passivo");
  e.campo("Nome ou razão social", t.contribuinte);
  e.campo(t.natureza === "PJ" ? "CNPJ" : "CPF/documento", t.documento_contribuinte);
  e.campo("Natureza", t.natureza === "PJ" ? "Pessoa jurídica" : t.natureza === "PF" ? "Pessoa física" : t.natureza);

  e.secao("3. Recebedor");
  e.campo("Nome", t.recebedor);
  e.campo("CPF", t.cpf_mascarado);
  e.campo("Qualidade", QUALIDADES[t.qualidade ?? ""] ?? t.qualidade);
  if (t.cargo) e.campo("Função/cargo", t.cargo);
  e.campo("Canal", CANAIS[t.canal ?? ""] ?? t.canal);

  e.secao("4. Declaração do recebedor");
  e.caixa(t.declaracao?.texto || "Declaro que recebi o inteiro teor do ato acima identificado.");
  e.campo("Versão da declaração", t.declaracao?.versao ?? "TERMO_V1");
  e.hash("SHA-256 do texto da declaração", t.declaracao?.sha256);

  e.secao("5. Fundamento legal");
  for (const f of fundamentoTexto(t.fundamento)) e.texto(`• ${f}`, { tam: 9 });

  e.secao("6. Aviso de privacidade");
  e.texto(t.privacidade?.texto || "Os dados do recebedor são tratados para cumprir obrigação legal (LGPD, art. 7º, II e art. 23).", { tam: 8.5 });
  e.texto(`Versão ${t.privacidade?.versao ?? "PRIVACIDADE_V1"} — SHA-256 ${t.privacidade?.sha256 ?? "—"}`, { tam: 7.5, fonte: e.mono });

  e.secao("7. Como assinar");
  e.texto("1) Salve este arquivo sem alterá-lo. 2) Assine no assinador gov.br (conta prata ou ouro) ou com certificado digital "
    + "ICP-Brasil (e-CPF ou e-CNPJ)" + (t.nivel_exigido === "Q3" ? " — para este ato, somente ICP-Brasil" : "")
    + ". 3) Volte à página de confirmação e envie o arquivo assinado. A ciência só é registrada depois que o servidor confere a "
    + "assinatura, a integridade deste termo e quem assinou.", { tam: 9 });
  e.espaco(4);
  e.campo("Termo gerado em (hora do servidor)", `${quando(t.gerado_em)} (${hora})`);
  return await e.salvar();
}
