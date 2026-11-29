// Utilitários de segurança do e-mail oficial: endereço estrito, texto sem caracteres de controle (evita injeção de
// cabeçalho), token de confirmação de recebimento e verificação da assinatura dos avisos do provedor (Svix/Resend).
import { iguaisTempoConstante, sha256Hex } from "./comum.ts";

/** Um único endereço, sem nome, sem vírgula, sem quebra de linha; domínio com ponto e rótulos válidos. */
export function emailValido(v: string): boolean {
  const e = String(v ?? "").trim().toLowerCase();
  if (e.length < 6 || e.length > 254 || /[\s,;<>"()\\\r\n]/.test(e)) return false;
  const m = /^([a-z0-9!#$%&'*+/=?^_`{|}~.-]{1,64})@([a-z0-9-]{1,63}(?:\.[a-z0-9-]{1,63})+)$/.exec(e);
  if (!m) return false;
  const [, local, dominio] = m;
  if (local.startsWith(".") || local.endsWith(".") || local.includes("..")) return false;
  return dominio.split(".").every((r) => !r.startsWith("-") && !r.endsWith("-")) && /[a-z]{2,}$/.test(dominio);
}

/** Remove quebras de linha e caracteres de controle (assunto e cabeçalhos nunca recebem texto multilinha).
 *  O \s seguinte também troca os separadores Unicode U+2028/U+2029 por espaço. */
export function semControle(v: unknown, max = 200): string {
  return String(v ?? "").replace(/[\u0000-\u001f\u007f]/g, " ").replace(/\s+/g, " ").trim().slice(0, max);
}

function base64url(bytes: Uint8Array): string {
  let bin = "";
  for (const b of bytes) bin += String.fromCharCode(b);
  return btoa(bin).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

/** Token de 256 bits para o link "Confirmar recebimento". No banco fica só o SHA-256. */
export async function novoTokenConfirmacao(): Promise<{ token: string; hash: string }> {
  const token = base64url(crypto.getRandomValues(new Uint8Array(32)));
  return { token, hash: await sha256Hex(token) };
}

export function tokenFormatoValido(t: string): boolean {
  return /^[A-Za-z0-9_-]{43}$/.test(String(t ?? ""));
}

/** Confere a assinatura de um aviso do provedor (padrão Svix, usado pela Resend):
 *  conteúdo assinado = `${svix-id}.${svix-timestamp}.${corpo}`, HMAC-SHA256 com o segredo "whsec_…" (base64),
 *  cabeçalho "svix-signature" = "v1,<base64> v1,<base64>…". Recusa avisos com mais de 5 minutos (repetição). */
export async function verificarAssinaturaSvix(segredo: string, id: string, ts: string, corpo: string, assinaturas: string, agoraSeg = Math.floor(Date.now() / 1000)): Promise<boolean> {
  if (!segredo || !id || !ts || !assinaturas) return false;
  const t = Number(ts);
  if (!Number.isFinite(t) || Math.abs(agoraSeg - t) > 300) return false;
  const chaveB64 = segredo.startsWith("whsec_") ? segredo.slice(6) : segredo;
  let chave: Uint8Array;
  try { chave = Uint8Array.from(atob(chaveB64), (c) => c.charCodeAt(0)); } catch { return false; }
  const k = await crypto.subtle.importKey("raw", chave as BufferSource, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const sig = new Uint8Array(await crypto.subtle.sign("HMAC", k, new TextEncoder().encode(`${id}.${ts}.${corpo}`)));
  let esperado = "";
  for (const b of sig) esperado += String.fromCharCode(b);
  esperado = btoa(esperado);
  return assinaturas.split(" ").some((p) => {
    const [ver, valor] = p.split(",");
    return ver === "v1" && !!valor && iguaisTempoConstante(valor, esperado);
  });
}

/** Tipos de aviso da Resend → tipo do evento gravado. Abertura/clique NÃO são registrados (sem rastreamento: LGPD). */
export const EVENTOS_PROVEDOR: Record<string, string> = {
  "email.sent": "ENVIO_ACEITO",
  "email.delivered": "ENTREGUE",
  "email.delivery_delayed": "ATRASADO",
  "email.bounced": "DEVOLVIDO",
  "email.complained": "RECLAMACAO",
  "email.failed": "FALHA",
};
