// Contrato de integração v2 — assinatura HMAC-SHA256 (DFP Campo 2.14).
// Módulo SEM dependências (só Web Crypto): é importado pelas Edge Functions E pelo agente do município (dfp-agente),
// para os dois lados calcularem a MESMA mensagem.
//
// Três mensagens assinadas (CRITICA E18 — o HMAC cobre método e rota, para uma assinatura de "ack" não servir no "retorno"):
//   pedido   (conector → DFP):  "<t>.<nonce>.<MÉTODO> <caminho>.<corpo>"
//   resposta (DFP → conector):  "<t>.<nonce do pedido>.RESPOSTA <status> <caminho>.<corpo da resposta>"
//                               (protege contra proxy TLS intermediário na rede da prefeitura que altere a resposta)
//   push     (DFP → conector):  "<t>.<corpo>"   (formato da 2.13, mantido para os receptores existentes)
// Cabeçalho: X-DFP-Assinatura: t=<unix em segundos>,v1=<hex minúsculo de 64 caracteres>
//   (o receptor aceita mais de um v1 no mesmo cabeçalho — útil na rotação do segredo).
// <caminho> é o caminho canônico da função, sem o prefixo "/functions/v1", sem a query e sem "/" final
//   (ex.: "/integracao-fila/pull"): igual na nuvem (Supabase), no servidor próprio (Kong) e no teste local.
// <corpo> é exatamente o texto enviado (bytes UTF-8); corpo vazio = "".
// Janela: |agora − t| ≤ 300 s (configurável por conector: config.janela_assinatura_s, 60–600). Nonce: [A-Za-z0-9_-]{16,64},
// único por conector durante max(600 s, 2 × janela) — repetição = 401.

export const CABECALHO_CONECTOR = "X-DFP-Conector";
export const CABECALHO_NONCE = "X-DFP-Nonce";
export const CABECALHO_ASSINATURA = "X-DFP-Assinatura";
export const CABECALHO_VERSAO = "X-DFP-Versao";
/** Relógio do DFP (unix, s) devolvido nas respostas — o agente calcula o próprio desvio (E18). */
export const CABECALHO_AGORA = "X-DFP-Agora";
/** Janela padrão de tolerância do carimbo de tempo (segundos). */
export const JANELA_PADRAO_S = 300;
export const RE_NONCE = /^[A-Za-z0-9_-]{16,64}$/;
export const RE_CONECTOR = /^[A-Za-z0-9_-]{3,64}$/;
/** Segredo fictício usado quando o conector não existe ou não tem segredo: o tempo de resposta não denuncia a ausência. */
const SEGREDO_AUSENTE = "dfp-sem-segredo-configurado-0000000000000000";

const enc = new TextEncoder();

function hex(buf: ArrayBuffer): string {
  return Array.from(new Uint8Array(buf)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

/** HMAC-SHA256(segredo, mensagem) em hexadecimal minúsculo (segredo e mensagem em UTF-8). */
export async function hmacHex(segredo: string, mensagem: string): Promise<string> {
  if (!segredo) throw new Error("segredo vazio");
  const chave = await crypto.subtle.importKey("raw", enc.encode(segredo), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return hex(await crypto.subtle.sign("HMAC", chave, enc.encode(mensagem)));
}

/** SHA-256 em hexadecimal minúsculo (texto em UTF-8 ou bytes). */
export async function sha256Hex(dados: string | Uint8Array): Promise<string> {
  const bytes = typeof dados === "string" ? enc.encode(dados) : dados;
  return hex(await crypto.subtle.digest("SHA-256", bytes as BufferSource));
}

/** Comparação em tempo constante (não revela, pelo tempo, quantos caracteres conferem nem o tamanho esperado). */
export function iguaisTempoConstante(a: string, b: string): boolean {
  const ea = enc.encode(a);
  const eb = enc.encode(b);
  let dif = ea.length ^ eb.length;
  const n = Math.max(ea.length, eb.length);
  for (let i = 0; i < n; i++) dif |= (ea[i] ?? 0) ^ (eb[i] ?? 0);
  return dif === 0;
}

/** Nonce aleatório (24 bytes → 32 caracteres base64url), no formato aceito pelo DFP ([A-Za-z0-9_-]{16,64}). */
export function novoNonce(): string {
  const b = crypto.getRandomValues(new Uint8Array(24));
  let s = "";
  for (const x of b) s += String.fromCharCode(x);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

/** Caminho canônico assinado: tira o prefixo "/functions/v1" (Supabase na nuvem ou Kong do servidor próprio), a query, o
 *  fragmento, barras repetidas e a "/" final. Aceita URL completa, objeto URL ou só o caminho. */
export function caminhoCanonico(url: string | URL): string {
  let p: string;
  if (url instanceof URL) p = url.pathname;
  else if (/^https?:\/\//i.test(url)) p = new URL(url).pathname;
  else p = url.split("?")[0].split("#")[0];
  try {
    p = decodeURIComponent(p);
  } catch { /* caminho com % inválido: fica como veio (e não confere) */ }
  const i = p.indexOf("/functions/v1/");
  if (i >= 0) p = p.slice(i + "/functions/v1".length);
  p = p.replace(/\/{2,}/g, "/");
  if (p.length > 1) p = p.replace(/\/+$/, "");
  return p.startsWith("/") ? p : "/" + p;
}

export function mensagemPedido(t: number | string, nonce: string, metodo: string, caminho: string, corpo: string): string {
  return `${t}.${nonce}.${metodo.toUpperCase()} ${caminho}.${corpo}`;
}

export function mensagemResposta(t: number | string, nonce: string, status: number, caminho: string, corpo: string): string {
  return `${t}.${nonce}.RESPOSTA ${status} ${caminho}.${corpo}`;
}

export function mensagemPush(t: number | string, corpo: string): string {
  return `${t}.${corpo}`;
}

export function cabecalhoAssinatura(t: number, ...v1: string[]): string {
  return [`t=${t}`, ...v1.map((h) => `v1=${h}`)].join(",");
}

export interface AssinaturaLida {
  t: number;
  v1: string[];
}

/** Lê "t=<unix>,v1=<hex>[,v1=<hex>]". Devolve null se o formato estiver errado (o chamador responde 401). Chaves
 *  desconhecidas (versões futuras do esquema de assinatura, ex.: "v2=") são ignoradas; no máximo 4 assinaturas v1. */
export function lerCabecalhoAssinatura(valor: string | null | undefined): AssinaturaLida | null {
  if (!valor || valor.length > 600) return null;
  let t: number | null = null;
  const v1: string[] = [];
  for (const parte of valor.split(",")) {
    const [k, ...resto] = parte.trim().split("=");
    const v = resto.join("=").trim();
    if (k === "t") {
      if (!/^[0-9]{9,12}$/.test(v) || t !== null) return null;
      t = Number(v);
    } else if (k === "v1") {
      if (!/^[0-9a-fA-F]{64}$/.test(v)) return null;
      v1.push(v.toLowerCase());
    }
  }
  if (t === null || v1.length === 0 || v1.length > 4) return null;
  return { t, v1 };
}

/** Confere uma mensagem contra um ou mais segredos (atual e anterior, na rotação). Devolve o índice do segredo que conferiu,
 *  ou -1. Calcula TODAS as combinações (o tempo não depende de qual conferiu nem de o segredo existir). */
export async function conferirHmac(segredos: (string | null | undefined)[], mensagem: string, recebidas: string[]): Promise<number> {
  let achou = -1;
  for (let i = 0; i < segredos.length; i++) {
    const s = segredos[i];
    const esperado = await hmacHex(s || SEGREDO_AUSENTE, mensagem);
    for (const r of recebidas) {
      if (iguaisTempoConstante(esperado, r) && s && achou < 0) achou = i;
    }
  }
  return achou;
}

export function agoraUnix(): number {
  return Math.floor(Date.now() / 1000);
}

/** Desvio do carimbo em segundos (positivo = relógio de quem assinou adiantado). */
export function desvioRelogio(t: number, agora = agoraUnix()): number {
  return t - agora;
}

export function dentroDaJanela(t: number, janelaS = JANELA_PADRAO_S, agora = agoraUnix()): boolean {
  return Math.abs(t - agora) <= janelaS;
}

/** Cabeçalhos de um pedido assinado (lado do conector/agente). */
export async function assinarPedido(o: {
  conector: string;
  segredo: string;
  metodo: string;
  caminho: string;
  corpo: string;
  t?: number;
  nonce?: string;
}): Promise<Record<string, string>> {
  const t = o.t ?? agoraUnix();
  const nonce = o.nonce ?? novoNonce();
  const caminho = caminhoCanonico(o.caminho);
  const v1 = await hmacHex(o.segredo, mensagemPedido(t, nonce, o.metodo, caminho, o.corpo));
  return {
    [CABECALHO_CONECTOR]: o.conector,
    [CABECALHO_NONCE]: nonce,
    [CABECALHO_ASSINATURA]: cabecalhoAssinatura(t, v1),
    [CABECALHO_VERSAO]: "2",
  };
}

/** Confere um pedido (lado do DFP, usado por auth.ts; exposto para testes e para outros receptores). */
export async function verificarPedido(o: {
  segredos: (string | null | undefined)[];
  nonce: string;
  metodo: string;
  caminho: string;
  corpo: string;
  cabecalho: string | null;
  janelaS?: number;
  agora?: number;
}): Promise<{ ok: boolean; indice: number; motivo?: "FORMATO" | "ASSINATURA" | "JANELA"; desvio_s?: number }> {
  const a = lerCabecalhoAssinatura(o.cabecalho);
  if (!a || !RE_NONCE.test(o.nonce)) return { ok: false, indice: -1, motivo: "FORMATO" };
  const i = await conferirHmac(o.segredos, mensagemPedido(a.t, o.nonce, o.metodo, caminhoCanonico(o.caminho), o.corpo), a.v1);
  if (i < 0) return { ok: false, indice: -1, motivo: "ASSINATURA" };
  const agora = o.agora ?? agoraUnix();
  const desvio = desvioRelogio(a.t, agora);
  if (!dentroDaJanela(a.t, o.janelaS ?? JANELA_PADRAO_S, agora)) return { ok: false, indice: i, motivo: "JANELA", desvio_s: desvio };
  return { ok: true, indice: i, desvio_s: desvio };
}

/** Assina a resposta (lado do DFP) com o MESMO segredo que conferiu o pedido. */
export async function assinarResposta(o: { segredo: string; nonce: string; status: number; caminho: string; corpo: string; t?: number }): Promise<string> {
  const t = o.t ?? agoraUnix();
  return cabecalhoAssinatura(t, await hmacHex(o.segredo, mensagemResposta(t, o.nonce, o.status, caminhoCanonico(o.caminho), o.corpo)));
}

/** Confere a resposta do DFP (lado do agente). Sem assinatura válida, o agente DESCARTA a resposta (não processa eventos). */
export async function verificarResposta(o: {
  segredos: string[];
  nonce: string;
  status: number;
  caminho: string;
  corpo: string;
  cabecalho: string | null;
  janelaS?: number;
  agora?: number;
}): Promise<{ ok: boolean; motivo?: string; desvio_s?: number }> {
  const a = lerCabecalhoAssinatura(o.cabecalho);
  if (!a) return { ok: false, motivo: "resposta sem assinatura válida" };
  const agora = o.agora ?? agoraUnix();
  const i = await conferirHmac(o.segredos, mensagemResposta(a.t, o.nonce, o.status, caminhoCanonico(o.caminho), o.corpo), a.v1);
  if (i < 0) return { ok: false, motivo: "assinatura da resposta não confere" };
  if (!dentroDaJanela(a.t, o.janelaS ?? JANELA_PADRAO_S, agora)) {
    return { ok: false, motivo: "carimbo de tempo da resposta fora da janela", desvio_s: a.t - agora };
  }
  return { ok: true };
}

/** Assinatura do push (DFP → endpoint do município): formato da 2.13 ("<t>.<corpo>"). */
export async function assinarPush(segredo: string, corpo: string, t = agoraUnix()): Promise<string> {
  return cabecalhoAssinatura(t, await hmacHex(segredo, mensagemPush(t, corpo)));
}

/** Conferência do push pelo receptor (referência para o middleware do município; em PHP:
 *  hash_equals(hash_hmac('sha256', "$t.$corpo", $segredo), $v1) e abs(time() - $t) <= 300; e recusar X-DFP-Evento-Id repetido). */
export async function verificarPush(segredo: string, cabecalho: string | null, corpo: string, janelaS = JANELA_PADRAO_S, agora = agoraUnix()): Promise<boolean> {
  const a = lerCabecalhoAssinatura(cabecalho);
  if (!a || !dentroDaJanela(a.t, janelaS, agora)) return false;
  return (await conferirHmac([segredo], mensagemPush(a.t, corpo), a.v1)) === 0;
}

/** UUID determinístico (formato v5-like, com SHA-256) a partir de um texto: o mesmo pedido legado gera o mesmo evento_uuid,
 *  e a repetição pelo middleware vira IGNORADO_DUPLICADO na caixa de entrada. */
export async function uuidDeterministico(texto: string): Promise<string> {
  const h = await sha256Hex("dfp-campo:integracao:v2:" + texto);
  const b = h.slice(0, 32).split("");
  b[12] = "5";                                                     // versão
  b[16] = ((parseInt(b[16], 16) & 0x3) | 0x8).toString(16);        // variante RFC 4122
  const s = b.join("");
  return `${s.slice(0, 8)}-${s.slice(8, 12)}-${s.slice(12, 16)}-${s.slice(16, 20)}-${s.slice(20, 32)}`;
}
