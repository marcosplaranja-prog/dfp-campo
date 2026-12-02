// Destinos de rede aceitáveis para chamadas que SAEM do DFP com endereço configurado pelo município (webhooks do
// despachar-webhooks; SeiWS.php e WSDL do SEI no modo DIRETO). Sem esta conferência, um endereço de conector apontando para
// 169.254.169.254, 10.x, 127.x ou para um nome que resolve para dentro faria a função da nuvem alcançar a rede interna do
// provedor (SSRF) — e o erro/resultado ainda voltaria ao painel do município.
//   · enderecoPermitido            → conferência do TEXTO do endereço (https, sem credenciais, sem IP/nome local literal);
//   · enderecoPermitidoResolvido   → a mesma, mais a resolução DNS: todo IP devolvido precisa ser público.
// "Rede interna" liberada (DFP_WEBHOOK_REDE_INTERNA=sim): servidor próprio dentro da rede da prefeitura, em que o middleware
// ou o SEI ficam na intranet. Vale para os dois usos. O agente do município (modo PULL) sempre fala com a intranet e passa
// redeInterna = true por conta própria.
// Limite conhecido: a resolução é conferida ANTES do fetch; um DNS malicioso que troque a resposta entre a conferência e a
// conexão (rebinding) não é barrado aqui — a defesa restante é a rede da função não alcançar endereços internos.
// Módulo SEM dependências e sem uso de `Deno` na carga (o cliente do SEI também roda fora do Deno).

export interface Veredito {
  ok: boolean;
  motivo?: string;
}

type Resolver = (nome: string, tipo: "A" | "AAAA") => Promise<string[]>;

// deno-lint-ignore no-explicit-any
const DENO: any = (globalThis as any).Deno;

/** padrão do ambiente: DFP_WEBHOOK_REDE_INTERNA=sim (servidor próprio na rede da prefeitura) */
export function redeInternaLiberada(): boolean {
  try {
    return String(DENO?.env?.get?.("DFP_WEBHOOK_REDE_INTERNA") ?? "").toLowerCase() === "sim";
  } catch {
    return false; // sem permissão para ler o ambiente: fica o padrão seguro
  }
}

/** IP (v4 ou v6, sem colchetes) local, privado ou reservado? Devolve o motivo; null = público. */
export function ipReservado(ip: string): string | null {
  const h = ip.toLowerCase().replace(/^\[|\]$/g, "");
  const v4 = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(h);
  if (v4) {
    const [a, b] = [Number(v4[1]), Number(v4[2])];
    if (
      a === 10 || a === 127 || a === 0 || (a === 169 && b === 254) || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) ||
      (a === 100 && b >= 64 && b <= 127) || a >= 224
    ) {
      return "endereço de rede privada/reservada não permitido";
    }
    return null;
  }
  if (h.includes(":")) {
    // ::ffff:a.b.c.d e ::ffff:xxxx:xxxx (IPv4 mapeado) herdam a regra do IPv4; o resto do mapeado é recusado por inteiro
    const mapeado = /^::ffff:(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})$/.exec(h);
    if (mapeado) return ipReservado(mapeado[1]) ? "endereço IPv6 local/privado não permitido" : null;
    if (h === "::1" || h === "::" || /^f[cd][0-9a-f]{2}:/.test(h) || /^fe[89ab][0-9a-f]:/.test(h) || h.startsWith("::ffff:") || h.startsWith("64:ff9b:")) {
      return "endereço IPv6 local/privado não permitido";
    }
  }
  return null;
}

/** Endereço aceitável pelo TEXTO? Só https, sem credenciais na URL e — salvo rede interna liberada — sem destino
 *  local/privado literal. */
export function enderecoPermitido(url: string, redeInterna: boolean = redeInternaLiberada()): Veredito {
  let u: URL;
  try {
    u = new URL(url);
  } catch {
    return { ok: false, motivo: "endereço inválido" };
  }
  if (u.protocol !== "https:") return { ok: false, motivo: "o endpoint deve usar https" };
  if (u.username || u.password) return { ok: false, motivo: "credenciais na URL não são aceitas (use o segredo do conector)" };
  if (redeInterna) return { ok: true };
  const h = u.hostname.toLowerCase().replace(/^\[|\]$/g, "").replace(/\.$/, "");
  if (h === "localhost" || h.endsWith(".localhost") || h.endsWith(".local") || h.endsWith(".internal") || h === "0.0.0.0") {
    return { ok: false, motivo: "endereço local/interno não permitido" };
  }
  const m = ipReservado(h);
  if (m) return { ok: false, motivo: m };
  return { ok: true };
}

const resolverPadrao: Resolver | null = typeof DENO?.resolveDns === "function" ? (nome, tipo) => DENO.resolveDns(nome, tipo) as Promise<string[]> : null;

/**
 * A conferência do texto e, para nomes, a resolução DNS: se QUALQUER endereço devolvido for local/privado, recusa (um
 * nome público que aponta para dentro, ex.: 127.0.0.1.nip.io). Nome que não resolve passa adiante: o fetch falha sozinho
 * e nada é alcançado. Sem resolvedor disponível no ambiente (fora do Deno), vale só a conferência do texto.
 */
export async function enderecoPermitidoResolvido(url: string, redeInterna: boolean = redeInternaLiberada(), resolver: Resolver | null = resolverPadrao): Promise<Veredito> {
  const v = enderecoPermitido(url, redeInterna);
  if (!v.ok || redeInterna || !resolver) return v;
  const h = new URL(url).hostname.toLowerCase().replace(/^\[|\]$/g, "").replace(/\.$/, "");
  if (/^[\d.]+$/.test(h) || h.includes(":")) return v; // IP literal: já conferido pelo texto
  const ips: string[] = [];
  for (const tipo of ["A", "AAAA"] as const) {
    try {
      ips.push(...(await resolver(h, tipo)).map(String));
    } catch { /* sem registro deste tipo, nome inexistente ou resolvedor indisponível */ }
  }
  for (const ip of ips) {
    if (ipReservado(ip)) return { ok: false, motivo: "o nome do endereço resolve para rede local/privada (não permitido)" };
  }
  return v;
}
