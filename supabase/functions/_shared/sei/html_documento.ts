// Estratégia gerado_bloco_sei (síntese §7.5 b, fase 2): o ato vira documento GERADO no editor do SEI (Tipo "G"), com o
// HTML montado aqui a partir da LISTA FECHADA de campos que o banco envia (conteudo.campos — sem CPF, sem contatos).
// Charset (sei-ws.md §4, §14.1; S12): o SEI guarda em ISO-8859-1 e espera o Base64 de bytes UTF-8 na maioria das
// instâncias; algumas leem Latin-1. config.conteudo_charset escolhe ("UTF-8" padrão | "ISO-8859-1"). No Latin-1, o que não
// existe na tabela (—, “ ”, …) vai como referência numérica HTML (&#8212;), que é ASCII e sobrevive a qualquer charset.
// verificarAcentuacao() acusa a configuração errada comparando o texto enviado com o que a instância mostrou.

const ROTULOS: [string, string][] = [
  ["razao", "Autuado"], ["inscricao", "Inscrição municipal"], ["endereco", "Local"], ["processo", "Processo"],
  ["fato", "Fato"], ["relato", "Relato"], ["exigencia", "Exigência"], ["baseLegal", "Base legal"], ["fundamentoDireto", "Fundamento"],
  ["hipotese", "Hipótese"], ["sancaoPrevista", "Sanção prevista"], ["multa", "Multa"], ["prazo", "Prazo"], ["orientacao", "Orientação"],
  ["textoInformativo", "Informações"], ["intimacaoVinculadaNumero", "Intimação vinculada"],
];

export function escaparHtml(s: string): string {
  return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;").replace(/'/g, "&#39;");
}

/** mascara CPF que tenha escapado para os textos livres (o banco já não manda; defesa em profundidade, §7.6) */
function semCpf(s: string): string {
  return s.replace(/\b\d{3}\.?\d{3}\.?\d{3}-?\d{2}\b/g, "***.***.***-**");
}

function texto(v: unknown): string {
  if (v === null || v === undefined) return "";
  if (typeof v === "string") return v;
  if (typeof v === "number" || typeof v === "boolean") return String(v);
  return JSON.stringify(v);
}

export interface DadosHtml {
  tipo: string;
  numero: string;
  data?: string;
  campos: Record<string, unknown>;
  rodape?: string;
}

/** HTML do corpo do documento gerado, com as classes de parágrafo do editor do SEI */
export function montarHtmlDocumento(d: DadosHtml): string {
  const linhas: string[] = [];
  linhas.push(`<p class="Texto_Centralizado_Maiusculas_Negrito">${escaparHtml(d.tipo)} Nº ${escaparHtml(d.numero)}</p>`);
  for (const [k, rot] of ROTULOS) {
    const v = texto(d.campos[k]).trim();
    if (!v) continue;
    const corpo = escaparHtml(semCpf(v)).replace(/\r?\n/g, "<br />");
    linhas.push(`<p class="Texto_Justificado"><strong>${escaparHtml(rot)}:</strong> ${corpo}</p>`);
  }
  if (d.data) linhas.push(`<p class="Texto_Alinhado_Direita">${escaparHtml(d.data)}</p>`);
  if (d.rodape) linhas.push(`<p class="Texto_Justificado_Recuo_Primeira_Linha">${escaparHtml(d.rodape)}</p>`);
  return linhas.join("\n");
}

export type Charset = "UTF-8" | "ISO-8859-1";

export function normalizarCharset(c: unknown): Charset {
  return /^(iso-?8859-?1|latin-?1|windows-1252)$/i.test(String(c ?? "").trim()) ? "ISO-8859-1" : "UTF-8";
}

/** bytes do HTML no charset da instância (Latin-1: fora da tabela → &#n;) */
export function codificarHtml(html: string, charset: Charset): Uint8Array {
  if (charset === "UTF-8") return new TextEncoder().encode(html);
  const out: number[] = [];
  for (const ch of html) {
    const cp = ch.codePointAt(0)!;
    if (cp <= 0xff) out.push(cp);
    else for (const b of new TextEncoder().encode(`&#${cp};`)) out.push(b);
  }
  return Uint8Array.from(out);
}

export function base64DeBytes(bytes: Uint8Array): string {
  let bin = "";
  for (let i = 0; i < bytes.length; i += 0x8000) bin += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(bin);
}

export function bytesDeBase64(b64: string): Uint8Array {
  const bin = atob(b64);
  const r = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) r[i] = bin.charCodeAt(i);
  return r;
}

/** Conteudo (Base64) do documento gerado */
export function conteudoBase64(html: string, charset: Charset): string {
  return base64DeBytes(codificarHtml(html, charset));
}

export interface ResultadoAcentuacao {
  ok: boolean;
  problema?: "UTF8_LIDO_COMO_LATIN1" | "LATIN1_LIDO_COMO_UTF8";
  sugestao?: string;
}

/**
 * Teste de acentuação (S12): compara o texto que o DFP enviou com o que a instância mostra no editor (homologação: o
 * operador copia o parágrafo; simulador: estado). Acusa a configuração do conteudo_charset quando os acentos chegaram trocados.
 */
export function verificarAcentuacao(enviado: string, mostrado: string): ResultadoAcentuacao {
  if (enviado === mostrado) return { ok: true };
  const temAcento = /[À-ÿ]/.test(enviado);
  if (temAcento && /Ã[\u0080-¿§£©¡µ³ª­‡ƒ]/.test(mostrado)) {
    return { ok: false, problema: "UTF8_LIDO_COMO_LATIN1", sugestao: 'a instância lê o conteúdo como ISO-8859-1: configure conteudo_charset = "ISO-8859-1"' };
  }
  if (temAcento && mostrado.includes("�")) {
    return { ok: false, problema: "LATIN1_LIDO_COMO_UTF8", sugestao: 'a instância lê o conteúdo como UTF-8: configure conteudo_charset = "UTF-8"' };
  }
  return { ok: mostrado.normalize("NFC") === enviado.normalize("NFC") };
}
