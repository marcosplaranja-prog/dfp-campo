// Conferência do representante legal de PJ pelo QSA (quadro de sócios e administradores) nos DADOS ABERTOS do CNPJ.
// É DILIGÊNCIA, não certidão: os dados públicos da Receita trazem o nome e o CPF mascarado (6 dígitos centrais) do sócio.
// URL configurável em DFP_QSA_URL ({cnpj} é substituído; padrão: BrasilAPI). Sem chave, sem dados pessoais na consulta
// além do CNPJ. Limite de 5 s. No município de DEMONSTRAÇÃO nunca consulta a rede: usa dfp_srv_qsa_demo (QSA fictício).
import type { SupabaseClient } from "npm:@supabase/supabase-js@2";
import { nomesConferem } from "./assinatura_pdf.ts";
import { sha256Hex } from "./comum.ts";

export interface Socio { nome: string; cpf_mascarado: string; qualificacao: string }
export interface ConsultaQsa { socios: Socio[]; sha256_resposta: string; fonte: string; consultado_em: string }
export type ResultadoRepresentante = "CONFERE" | "NAO_CONFERE" | "NAO_CONFERIDO";

export const FONTE_QSA = "dados abertos do CNPJ — diligência, não certidão";
const URL_PADRAO = "https://brasilapi.com.br/api/cnpj/v1/{cnpj}";

/** Qualificações do QSA que indicam poder de administração/representação — a MESMA lista do banco (app.* e
 *  dfp_srv_ciencia_assinada): administrador, diretor, presidente, titular, empresário, sócio-gerente, representante.
 *  "Sócio" sem administração NÃO representa a empresa por si só; liquidante, síndico etc. → ato constitutivo/procuração. */
export const QUALIFICACAO_REPRESENTANTE = /administrador|diretor|presidente|titular|empres[aá]rio|s[oó]cio[- ]gerente|representante/i;

export function cnpjNormalizado(cnpj: string): string {
  return String(cnpj ?? "").toUpperCase().replace(/[^0-9A-Z]/g, "");
}

export function cpfValido(cpf: string): boolean {
  const d = String(cpf ?? "").replace(/\D/g, "");
  if (d.length !== 11 || /^(\d)\1{10}$/.test(d)) return false;
  for (const n of [9, 10]) {
    let s = 0;
    for (let i = 0; i < n; i++) s += Number(d[i]) * (n + 1 - i);
    const dv = ((s * 10) % 11) % 10;
    if (dv !== Number(d[n])) return false;
  }
  return true;
}

/** CPF mascarado no padrão ***.NNN.NNN-** a partir das formas usadas pelos serviços ("***982247**", "***.982.247-**"). */
export function mascaraCpf(v: unknown): string {
  const s = String(v ?? "");
  const d = s.replace(/\D/g, "");
  if (/[*X]/i.test(s) && d.length === 6) return `***.${d.slice(0, 3)}.${d.slice(3)}-**`;
  if (d.length === 11) return `***.${d.slice(3, 6)}.${d.slice(6, 9)}-**`;
  return "";
}

/** Normaliza as respostas mais comuns (BrasilAPI / minhareceita: qsa[].nome_socio; ReceitaWS: qsa[].nome/qual; genérico: socios[]). */
export function normalizarQsa(resp: unknown): Socio[] {
  // deno-lint-ignore no-explicit-any
  const r = (resp ?? {}) as Record<string, any>;
  const lista: unknown[] = Array.isArray(r.qsa) ? r.qsa : Array.isArray(r.socios) ? r.socios : Array.isArray(r) ? r as unknown[] : [];
  return lista.map((x) => {
    // deno-lint-ignore no-explicit-any
    const s = (x ?? {}) as Record<string, any>;
    return {
      nome: String(s.nome_socio ?? s.nome ?? "").trim().slice(0, 160),
      cpf_mascarado: mascaraCpf(s.cnpj_cpf_do_socio ?? s.cpf_mascarado ?? s.cpf_cnpj_socio ?? ""),
      qualificacao: String(s.qualificacao_socio ?? s.qualificacao ?? s.qual ?? "").replace(/^\d+-/, "").trim().slice(0, 120),
    };
  }).filter((s) => s.nome);
}

/** Consulta o QSA do CNPJ no serviço público configurado. Lança erro em falha de rede, tempo esgotado ou resposta inválida. */
export async function consultarQsa(cnpj: string, opts: { url?: string; timeoutMs?: number; fetcher?: typeof fetch } = {}): Promise<ConsultaQsa> {
  const c = cnpjNormalizado(cnpj);
  if (!/^[0-9A-Z]{12}\d{2}$/.test(c)) throw new Error("CNPJ inválido");
  const modelo = opts.url ?? (Deno.env.get("DFP_QSA_URL") || URL_PADRAO);
  const url = modelo.includes("{cnpj}") ? modelo.replace("{cnpj}", encodeURIComponent(c)) : `${modelo.replace(/\/$/, "")}/${encodeURIComponent(c)}`;
  if (!/^https:\/\//i.test(url)) throw new Error("DFP_QSA_URL deve usar https");
  const r = await (opts.fetcher ?? fetch)(url, {
    headers: { "Accept": "application/json", "User-Agent": "DFP-Campo/2.11 (conferencia de QSA)" },
    signal: AbortSignal.timeout(opts.timeoutMs ?? 5000),
  });
  const corpo = await r.text();
  if (!r.ok) throw new Error(`serviço de dados abertos respondeu HTTP ${r.status}`);
  let json: unknown;
  try { json = JSON.parse(corpo); } catch { throw new Error("resposta do serviço não é JSON"); }
  return { socios: normalizarQsa(json), sha256_resposta: await sha256Hex(corpo), fonte: new URL(url).host, consultado_em: new Date().toISOString() };
}

/** O sócio do QSA que corresponde ao nome (mesma regra de nomesConferem) e aos 6 dígitos centrais do CPF. */
export function socioCorrespondente(socios: Socio[], nome: string, cpf: string): Socio | null {
  const d = String(cpf ?? "").replace(/\D/g, "");
  return socios.find((s) => nomesConferem(s.nome, nome) && s.cpf_mascarado.replace(/\D/g, "") === d.slice(3, 9) && d.length === 11) ?? null;
}

/** CONFERE: nome e CPF (6 dígitos centrais) de um sócio com poder de administração;
 *  NAO_CONFERE: o QSA foi lido e a pessoa não consta dele (ou o CPF não bate);
 *  NAO_CONFERIDO: sem dados para concluir (QSA vazio, sem CPF mascarado, ou sócio sem poder de administração —
 *  use o ato constitutivo, o e-CNPJ ou receba de procurador — o cartão CNPJ não prova poderes). */
export function conferirRepresentante(socios: Socio[], nome: string, cpf: string): ResultadoRepresentante {
  if (!Array.isArray(socios) || !socios.length) return "NAO_CONFERIDO";
  const d = String(cpf ?? "").replace(/\D/g, "");
  if (d.length !== 11) return "NAO_CONFERIDO";
  const pelosNomes = socios.filter((s) => nomesConferem(s.nome, nome));
  if (!pelosNomes.length) return "NAO_CONFERE";
  const comCpf = pelosNomes.filter((s) => s.cpf_mascarado.replace(/\D/g, "").length === 6);
  if (!comCpf.length) return "NAO_CONFERIDO";
  const certo = comCpf.find((s) => s.cpf_mascarado.replace(/\D/g, "") === d.slice(3, 9));
  if (!certo) return "NAO_CONFERE";
  return QUALIFICACAO_REPRESENTANTE.test(certo.qualificacao) ? "CONFERE" : "NAO_CONFERIDO";
}

export interface ProvaQsa {
  resultado: ResultadoRepresentante; fonte: string; consultado_em: string; sha256_resposta: string;
  nome_informado: string; qualificacao: string; demonstracao: boolean; socios: Socio[]; erro?: string;
}

/** Consulta (demonstração: QSA fictício do banco; produção: dados abertos) e confere o representante.
 *  Falha de rede → NAO_CONFERIDO (nunca CONFERE por omissão). */
export async function qsaDoRecebedor(admin: SupabaseClient, tenant: string, cnpj: string, nome: string, cpf: string): Promise<ProvaQsa> {
  const base = { nome_informado: String(nome ?? "").trim().slice(0, 160), consultado_em: new Date().toISOString() };
  const { data: demo, error } = await admin.rpc("dfp_srv_qsa_demo", { p_tenant: tenant, p_cnpj: cnpjNormalizado(cnpj) });
  if (error) {
    return { ...base, resultado: "NAO_CONFERIDO", fonte: "indisponível", sha256_resposta: "", qualificacao: "", demonstracao: false, socios: [], erro: "não foi possível conferir o município" };
  }
  // deno-lint-ignore no-explicit-any
  const dm = (demo ?? {}) as Record<string, any>;
  let consulta: ConsultaQsa;
  if (dm.demonstracao === true) {
    const socios = normalizarQsa({ socios: dm.socios ?? [] });
    consulta = { socios, sha256_resposta: await sha256Hex(JSON.stringify(dm.socios ?? [])), fonte: "demonstração — QSA fictício", consultado_em: base.consultado_em };
  } else {
    try {
      consulta = await consultarQsa(cnpj);
    } catch (e) {
      return { ...base, resultado: "NAO_CONFERIDO", fonte: "dados abertos do CNPJ (sem resposta)", sha256_resposta: "", qualificacao: "",
        demonstracao: false, socios: [], erro: String((e as Error).message ?? e).slice(0, 160) };
    }
  }
  const resultado = conferirRepresentante(consulta.socios, nome, cpf);
  const socio = socioCorrespondente(consulta.socios, nome, cpf);
  return { ...base, resultado, fonte: consulta.fonte, consultado_em: consulta.consultado_em, sha256_resposta: consulta.sha256_resposta,
    qualificacao: socio?.qualificacao ?? "", demonstracao: dm.demonstracao === true, socios: consulta.socios };
}

/** Só o que pode ser gravado/enviado ao banco como prova (sem a lista de sócios). */
export function provaParaBanco(p: ProvaQsa): Record<string, string> {
  return { resultado: p.resultado, fonte: p.fonte, consultado_em: p.consultado_em, sha256_resposta: p.sha256_resposta,
    nome_informado: p.nome_informado, qualificacao: p.qualificacao };
}

/** Página pública (remoto, e-mail/WhatsApp): consulta o QSA para o CPF informado (ou o do certificado), grava a prova
 *  ligada ao documento do link (dfp_srv_recebedor_prova_token; o banco calcula o HMAC do CPF) e devolve o id da prova,
 *  que vai em qsa_prova_id. O banco NÃO aceita mais o objeto "qsa" no corpo. Falha ao gravar → prova_id null (o banco
 *  responde representacao_nao_conferida). */
export async function provaQsaToken(admin: SupabaseClient, tokenSha256: string, tenant: string, cnpj: string, nome: string, cpf: string):
  Promise<{ prova: ProvaQsa; prova_id: string | null }> {
  const prova = await qsaDoRecebedor(admin, tenant, cnpj, nome, cpf);
  const { data, error } = await admin.rpc("dfp_srv_recebedor_prova_token", {
    p_token_sha256: tokenSha256, p_cpf: String(cpf ?? "").replace(/\D/g, ""), p_resultado: provaParaBanco(prova),
  });
  if (error) {
    console.error("qsa (prova do link):", error.message);
    return { prova, prova_id: null };
  }
  return { prova, prova_id: typeof data === "string" ? data : (data ? String(data) : null) };
}
