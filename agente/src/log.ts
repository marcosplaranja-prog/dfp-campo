// Logs estruturados do agente (síntese §6.9): uma linha JSON por evento no stdout (journald / docker logs).
//
// Regra de privacidade (LGPD; síntese §6.8-§6.9): o agente NUNCA registra payloads, nomes, CPF/CNPJ, endereços, segredos,
// a IdentificacaoServico do SEI nem arquivos. Isto é garantido por construção, em três camadas:
//   1. lista fechada de campos: qualquer campo fora de CAMPOS_PERMITIDOS é descartado (um objeto de dados passado por
//      engano não chega ao journald);
//   2. textos livres (msg, erro, motivo, resumo…) passam por mascarar(): CPF, CNPJ (inclusive o alfanumérico), e-mail,
//      telefone, sequências longas de dígitos e cadeias hexadecimais longas (segredos, hashes) viram asteriscos;
//   3. erros de terceiros (driver do PostgreSQL, JSON.parse, fetch) passam por erroSeguro(), que descarta trechos de entrada
//      (o JSON.parse do V8 cita o texto que não conseguiu ler — e esse texto pode ser um nome).
export type Nivel = "debug" | "info" | "aviso" | "erro";
const PESO: Record<Nivel, number> = { debug: 10, info: 20, aviso: 30, erro: 40 };

/** Campos aceitos numa linha de log; o resto é descartado. */
const CAMPOS_PERMITIDOS = new Set([
  "conector",
  "sistema",
  "evento_uuid",
  "evento",
  "entidade",
  "sequencia",
  "tentativa",
  "tentativas",
  "duracao_ms",
  "resultado",
  "codigo",
  "status",
  "http",
  "quantidade",
  "puxados",
  "executados",
  "retornos",
  "adiados",
  "recusados",
  "pendentes",
  "desvio_s",
  "proxima_em",
  "operacao",
  "classe",
  "fase",
  "bytes",
  "versao",
  "versao_pacote",
  "pid",
  "motivo",
  "erro",
  "resumo",
  "contadores",
  "dry_run",
  "simulado",
  "ja_existia",
  "numpre",
  "funcao",
  "origem",
  "segundos",
  "comando",
  "arquivo",
  "caminho",
  "limite",
  "pausado",
  "falhas",
  "avisos",
  "sqlstate",
  "estado",
  "retidos",
  "aplicados",
  "ok",
  "itens",
  "diretorio",
  "modo",
  "url",
]);
/** Campos cujo valor é sempre um identificador do contrato (não texto livre): só passam se tiverem o formato esperado. */
const FORMATOS: Record<string, RegExp> = {
  evento_uuid: /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i,
  evento: /^[a-z][a-z0-9_.]{2,80}$/,
  conector: /^[A-Za-z0-9_-]{3,64}$/,
  sistema: /^(ECIDADE|SEI|DFP)$/,
  // id interno do documento no DFP (não é dado pessoal)
  entidade: /^[A-Za-z0-9_-]{1,64}$/,
  codigo: /^[A-Za-z][A-Za-z0-9_<>]{1,80}$/,
  sqlstate: /^[0-9A-Z]{5}$/,
};

const RE_EMAIL = /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/g;
// CNPJ (inclusive o alfanumérico de 2026) formatado: XX.XXX.XXX/XXXX-99
const RE_CNPJ_FMT = /\b[0-9A-Za-z]{2}\.[0-9A-Za-z]{3}\.[0-9A-Za-z]{3}\/[0-9A-Za-z]{4}-\d{2}\b/g;
const RE_CNPJ = /\b\d{2}\.?\d{3}\.?\d{3}\/?\d{4}-?\d{2}\b/g;
const RE_CPF = /\b\d{3}\.?\d{3}\.?\d{3}-?\d{2}\b/g;
// telefone brasileiro: (21) 99999-9999, 21 99999 9999, 2199999999…
const RE_TELEFONE = /(\(?\b\d{2}\)?[\s.-]?)?\b9?\d{4}[\s.-]\d{4}\b/g;
const RE_DIGITOS_LONGOS = /\d{11,}/g;
const RE_HEX_LONGO = /\b[0-9a-fA-F]{32,}\b/g;
const RE_BASE64_LONGO = /\b[A-Za-z0-9+/_-]{40,}={0,2}/g;

/** Mascara dados pessoais e segredos num texto livre. */
export function mascarar(s: string): string {
  return s
    .replace(RE_EMAIL, "***@***")
    .replace(RE_CNPJ_FMT, "**.***.***/****-**")
    .replace(RE_CNPJ, "**.***.***/****-**")
    .replace(RE_CPF, "***.***.***-**")
    .replace(RE_HEX_LONGO, "***")
    .replace(RE_BASE64_LONGO, "***")
    .replace(RE_DIGITOS_LONGOS, "***")
    .replace(RE_TELEFONE, "(**) *****-****");
}

/** Texto curto e mascarado para log. */
export function textoSeguro(s: unknown, max = 300): string {
  const t = mascarar(String(s ?? ""));
  return t.length > max ? t.slice(0, max) + "…" : t;
}

/**
 * Mensagem de erro segura para log: SyntaxError (JSON.parse cita o texto lido) vira "JSON inválido"; erro do PostgreSQL
 * vira "<SQLSTATE>: <mensagem>" (sem detail/hint/where, que podem trazer valores); o resto é mascarado e cortado.
 */
export function erroSeguro(e: unknown, max = 300): string {
  if (e instanceof SyntaxError) return "JSON inválido";
  const x = e as { code?: unknown; message?: unknown; name?: unknown } | null;
  if (x && typeof x === "object") {
    const msg = typeof x.message === "string" ? x.message : String(e);
    const code = typeof x.code === "string" && /^[0-9A-Z]{5}$/.test(x.code) ? x.code : null;
    // mensagens do PostgreSQL de violação de chave citam o valor: "Key (x)=(valor) already exists" vem no detail, mas
    // por segurança qualquer "(…)=(…)" é cortado também da mensagem
    const limpa = msg.replace(/\([^)]*\)=\([^)]*\)/g, "(…)=(…)");
    return textoSeguro(code ? `${code}: ${limpa}` : limpa, max);
  }
  return textoSeguro(String(e), max);
}

function limparValor(campo: string, v: unknown, prof = 0): unknown {
  if (v === null || v === undefined) return undefined;
  if (typeof v === "number") return Number.isFinite(v) ? v : undefined;
  if (typeof v === "boolean") return v;
  if (typeof v === "string") {
    const f = FORMATOS[campo];
    if (f) return f.test(v) ? v : "(formato inválido)";
    return textoSeguro(v);
  }
  if (prof >= 2) return undefined;
  if (Array.isArray(v)) return v.slice(0, 20).map((x) => limparValor("", x, prof + 1)).filter((x) => x !== undefined);
  if (typeof v === "object") {
    // objetos só de contadores/códigos (ex.: contadores, falhas): chaves curtas, valores escalares mascarados
    const o: Record<string, unknown> = {};
    for (const [k, x] of Object.entries(v as Record<string, unknown>).slice(0, 30)) {
      if (!/^[A-Za-z0-9_]{1,40}$/.test(k)) continue;
      const y = limparValor("", x, prof + 1);
      if (y !== undefined) o[k] = y;
    }
    return o;
  }
  return undefined;
}

export interface OpcoesLog {
  nivel?: Nivel;
  /** destino de cada linha (padrão: console.log → stdout) */
  saida?: (linha: string) => void;
  agora?: () => Date;
  /** campos fixos (ex.: conector, sistema) */
  base?: Record<string, unknown>;
}

export class Log {
  readonly nivel: Nivel;
  private readonly saida: (linha: string) => void;
  private readonly agora: () => Date;
  private readonly base: Record<string, unknown>;

  constructor(o: OpcoesLog = {}) {
    this.nivel = o.nivel ?? "info";
    this.saida = o.saida ?? ((l) => console.log(l));
    this.agora = o.agora ?? (() => new Date());
    this.base = o.base ?? {};
  }

  /** logger com campos fixos acrescentados (ex.: {conector, sistema}) */
  filho(base: Record<string, unknown>): Log {
    return new Log({ nivel: this.nivel, saida: this.saida, agora: this.agora, base: { ...this.base, ...base } });
  }

  registrar(nivel: Nivel, msg: string, campos: Record<string, unknown> = {}): void {
    if (PESO[nivel] < PESO[this.nivel]) return;
    const linha: Record<string, unknown> = { ts: this.agora().toISOString(), nivel, msg: textoSeguro(msg, 200) };
    for (const [k, v] of Object.entries({ ...this.base, ...campos })) {
      if (!CAMPOS_PERMITIDOS.has(k)) continue;
      const x = limparValor(k, v);
      if (x !== undefined) linha[k] = x;
    }
    try {
      this.saida(JSON.stringify(linha));
    } catch { /* o log nunca derruba o agente */ }
  }

  debug(msg: string, campos?: Record<string, unknown>) {
    this.registrar("debug", msg, campos);
  }
  info(msg: string, campos?: Record<string, unknown>) {
    this.registrar("info", msg, campos);
  }
  aviso(msg: string, campos?: Record<string, unknown>) {
    this.registrar("aviso", msg, campos);
  }
  erro(msg: string, campos?: Record<string, unknown>) {
    this.registrar("erro", msg, campos);
  }
}

export function nivelValido(n: unknown): n is Nivel {
  return n === "debug" || n === "info" || n === "aviso" || n === "erro";
}
