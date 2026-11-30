// Utilitários compartilhados das Edge Functions do DFP Campo v2.
// Segredos ficam SOMENTE em variáveis de ambiente das funções (supabase secrets set ...).
import { createClient, type SupabaseClient } from "npm:@supabase/supabase-js@2";

export const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
// Chave de serviço: prefere a chave secreta NOVA (sb_secret_…), que continua valendo depois que as chaves
// legadas (anon/service_role JWT) são desativadas no painel; a legada fica como reserva.
function chaveServico(): string {
  try {
    const novas = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}") as Record<string, string>;
    if (novas.default) return novas.default;
  } catch { /* variável ausente ou fora do formato: usa a legada */ }
  return Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
}
const SERVICE_ROLE_KEY = chaveServico();
export const AMBIENTE = (Deno.env.get("DFP_AMBIENTE") ?? "producao").trim().toLowerCase();

/** Cliente com privilégio de serviço — nunca sai do servidor. */
export function clienteServico(): SupabaseClient {
  return createClient(SUPABASE_URL, SERVICE_ROLE_KEY, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

/** CORS restrito às origens oficiais configuradas (DFP_ALLOWED_ORIGINS="https://dfp.niteroi.rj.gov.br,https://..."). */
export function cabecalhosCors(req: Request): Record<string, string> {
  const permitidas = (Deno.env.get("DFP_ALLOWED_ORIGINS") ?? "")
    .split(",").map((s) => s.trim()).filter(Boolean);
  const origem = req.headers.get("origin") ?? "";
  const liberada = permitidas.length === 0 ? "" : (permitidas.includes(origem) ? origem : permitidas[0]);
  return {
    "Access-Control-Allow-Origin": liberada,
    "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
    "Access-Control-Allow-Methods": "POST, GET, OPTIONS",
    "Access-Control-Max-Age": "86400",
    "Vary": "Origin",
  };
}

export function origemPermitida(req: Request): boolean {
  const permitidas = (Deno.env.get("DFP_ALLOWED_ORIGINS") ?? "")
    .split(",").map((s) => s.trim()).filter(Boolean);
  const origem = req.headers.get("origin");
  if (!origem) return true; // chamadas servidor-a-servidor
  return permitidas.length === 0 || permitidas.includes(origem);
}

export function json(req: Request, status: number, corpo: unknown): Response {
  return new Response(JSON.stringify(corpo), {
    status,
    headers: { ...cabecalhosCors(req), "Content-Type": "application/json; charset=utf-8" },
  });
}

export interface Servidor {
  id: string;
  tenant_id: string;
  nome: string;
  matricula: string;
  coord: string;
  role: "fiscal" | "coordenador" | "diretor" | "admin";
  email: string;
}

/** Valida o JWT do USUÁRIO (não aceita a chave pública) e devolve o servidor ativo vinculado. */
export async function exigirServidor(req: Request, admin: SupabaseClient): Promise<{ servidor: Servidor; authId: string }> {
  const token = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "").trim();
  if (!token || token.startsWith("sb_publishable_")) throw new ErroHttp(401, "Sessão de usuário obrigatória.");
  const { data, error } = await admin.auth.getUser(token);
  if (error || !data?.user) throw new ErroHttp(401, "Sessão inválida ou expirada.");
  const { data: s, error: e2 } = await admin
    .from("dfp_servidores")
    .select("id, tenant_id, nome, matricula, coord, role, email, sandbox")
    .eq("auth_user_id", data.user.id)
    .eq("ativo", true)
    .maybeSingle();
  if (e2 || !s) throw new ErroHttp(403, "Usuário sem servidor ativo vinculado.");
  // Fase 2: o usuário do ambiente de testes nunca usa IA, e-mail nem assinatura reais (nada é gravado no banco oficial)
  if (s.sandbox === true) throw new ErroHttp(403, "Ambiente de testes: esta ação é só simulada no aparelho.");
  const { sandbox: _sb, ...servidor } = s as Servidor & { sandbox?: boolean };
  return { servidor: servidor as Servidor, authId: data.user.id };
}

/** Fase 1 (SaaS): o município precisa estar com contrato ativo e com o módulo liberado (fail-closed).
 *  Consulta a mesma regra do banco (status → personalização vigente → plano → desligado). */
export async function exigirModulo(admin: SupabaseClient, tenantSlug: string, modulo: string): Promise<void> {
  const { data, error } = await admin.rpc("dfp_srv_tem_modulo", { p_slug: tenantSlug, p_feature: modulo });
  if (error) throw new ErroHttp(503, "Não foi possível conferir o contrato do município. Tente novamente.");
  if (data !== true) {
    throw new ErroHttp(403, "Recurso não incluído no plano do município (ou contrato inativo). Fale com a administração da plataforma.");
  }
}

export class ErroHttp extends Error {
  constructor(public status: number, mensagem: string) {
    super(mensagem);
  }
}

export async function sha256Hex(dados: Uint8Array | string): Promise<string> {
  const bytes = typeof dados === "string" ? new TextEncoder().encode(dados) : dados;
  const dig = await crypto.subtle.digest("SHA-256", bytes as BufferSource);
  return Array.from(new Uint8Array(dig)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

export async function hmacSha256Hex(segredo: string, mensagem: string): Promise<string> {
  const chave = await crypto.subtle.importKey("raw", new TextEncoder().encode(segredo), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const sig = await crypto.subtle.sign("HMAC", chave, new TextEncoder().encode(mensagem));
  return Array.from(new Uint8Array(sig)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

export function base64DeBytes(bytes: Uint8Array): string {
  let bin = "";
  for (let i = 0; i < bytes.length; i += 0x8000) {
    bin += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  }
  return btoa(bin);
}

/** IP do cidadão, lido do cabeçalho que o SEU proxy preenche (o cliente não consegue forjá-lo ali).
 *  DFP_IP_CABECALHO permite escolher: "cf-connecting-ip" (Cloudflare), "x-real-ip" (nginx/Kong), etc.
 *  Em x-forwarded-for, usa o primeiro valor (padrão do Supabase hospedado). */
export function ipCliente(req: Request): string {
  const escolhido = (Deno.env.get("DFP_IP_CABECALHO") ?? "").trim().toLowerCase();
  const candidatos = escolhido ? [escolhido] : ["cf-connecting-ip", "x-real-ip", "x-forwarded-for"];
  for (const h of candidatos) {
    const v = (req.headers.get(h) ?? "").split(",")[0].trim();
    if (v) return v.slice(0, 64);
  }
  return "";
}

/** Comparação de segredos em tempo constante (não revela, pelo tempo de resposta, quantos caracteres acertou). */
export function iguaisTempoConstante(a: string, b: string): boolean {
  const ea = new TextEncoder().encode(a);
  const eb = new TextEncoder().encode(b);
  let dif = ea.length ^ eb.length;
  for (let i = 0; i < Math.max(ea.length, eb.length); i++) dif |= (ea[i] ?? 0) ^ (eb[i] ?? 0);
  return dif === 0;
}
