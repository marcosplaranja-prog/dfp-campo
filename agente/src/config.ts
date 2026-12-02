// Configuração do agente (síntese §6.8): /etc/dfp-agente/config.toml — SEM segredos (ver segredos.ts).
// Um agente serve os dois conectores do município (e-Cidade e SEI), cada um com conector_id e segredo próprios.
// Toda chave é validada: tipo, faixa e URL (https; http só com permitir_http, para teste local). Chave desconhecida é erro
// (evita configuração "que parece valer" e não vale), e qualquer chave com cara de segredo é recusada.
import { parse as parseToml } from "@std/toml";
import { type Nivel, nivelValido } from "./log.ts";
import {
  decodificarChaveDiario,
  type ErroSegredo,
  type FonteSegredos,
  lerSegredo,
  type NomeSegredo,
  type OrigemSegredo,
  variavelDoSegredo,
} from "./segredos.ts";

export interface ConfigDfp {
  /** base das Edge Functions: https://<projeto>.supabase.co/functions/v1 (ou o domínio do servidor próprio) */
  url: string;
  permitir_http: boolean;
  tempo_limite_s: number;
  intervalo_s: number;
  intervalo_ocioso_max_s: number;
  recuo_max_s: number;
  limite_pull: number;
  /** tamanho máximo de um PDF baixado pelo executor do SEI (MB) */
  pdf_max_mb: number;
}

export interface ConfigEcidade {
  ativo: boolean;
  conector: string;
  /** host do PostgreSQL do e-Cidade, ou diretório do socket Unix (começa com "/") */
  host: string;
  porta: number;
  banco: string;
  usuario: string;
  /** disable | require | verify-full (padrão: verify-full — CRITICA E18) */
  sslmode: "disable" | "require" | "verify-full";
  /** CA que assina o certificado do PostgreSQL (PEM); vazio = repositório do sistema */
  ca: string | null;
  /** simulação local: o MAIS RESTRITIVO entre isto e o DFP vence (E3). Padrão true até a homologação. */
  dry_run: boolean;
  /** varredura de situação (fc_varrer_situacoes): intervalo em minutos (0 desliga) e linhas por rodada */
  varredura_min: number;
  varredura_limite: number;
  /** diagnóstico espontâneo (fc_diagnostico → ecidade.diagnostico): a cada N horas */
  diagnostico_h: number;
  /** janela de novas tentativas locais de um evento com erro transitório, antes de devolver a rejeição não definitiva */
  retentativa_max_h: number;
  /** e-Cidade inacessível há mais de N minutos → diagnóstico com a falha ECIDADE_INACESSIVEL (bloqueia o lançamento) */
  inacessivel_aviso_min: number;
  /** impressões digitais aprovadas das funções do e-Cidade (opcional; o DFP também confere) */
  fingerprints_aprovados: Record<string, string>;
  conexao_tempo_limite_s: number;
}

export interface ConfigSei {
  ativo: boolean;
  conector: string;
  url_ws: string;
  url_wsdl: string | null;
  sigla_sistema: string;
  orgao_sigla: string;
  id_orgao: string | null;
  unidade_geradora: string | null;
  tempo_limite_s: number;
  permitir_http: boolean;
  espera_reconciliacao_s: number;
}

export interface ConfigAgente {
  arquivo: string | null;
  dfp: ConfigDfp;
  ecidade: ConfigEcidade;
  sei: ConfigSei;
  diario: { diretorio: string; reter_concluidos_dias: number };
  log: { nivel: Nivel };
  segredos: { diretorio: string };
}

/** Segredos resolvidos (nunca registrados). */
export interface SegredosAgente {
  dfp_segredo_ecidade: string | null;
  dfp_segredo_sei: string | null;
  ecidade_senha: string | null;
  sei_chave_acesso: string | null;
  diario_chave: Uint8Array<ArrayBuffer>;
  origens: Partial<Record<NomeSegredo, OrigemSegredo>>;
}

export class ErroConfig extends Error {
  constructor(public readonly problemas: string[]) {
    super("configuração inválida: " + problemas.join("; "));
  }
}

const PADRAO = {
  dfp: { permitir_http: false, tempo_limite_s: 30, intervalo_s: 15, intervalo_ocioso_max_s: 60, recuo_max_s: 300, limite_pull: 10, pdf_max_mb: 64 },
  ecidade: {
    ativo: false,
    porta: 5432,
    usuario: "dfp_agente",
    sslmode: "verify-full",
    ca: null,
    dry_run: true,
    varredura_min: 60,
    varredura_limite: 500,
    diagnostico_h: 24,
    retentativa_max_h: 24,
    inacessivel_aviso_min: 15,
    fingerprints_aprovados: {},
    conexao_tempo_limite_s: 10,
  },
  sei: {
    ativo: false,
    url_wsdl: null,
    sigla_sistema: "DFP",
    id_orgao: null,
    unidade_geradora: null,
    tempo_limite_s: 45,
    permitir_http: false,
    espera_reconciliacao_s: 5,
  },
  diario: { diretorio: "/var/lib/dfp-agente", reter_concluidos_dias: 7 },
  log: { nivel: "info" },
  segredos: { diretorio: "/etc/dfp-agente/segredos" },
};

const CHAVES: Record<string, Set<string>> = {
  dfp: new Set(["url", ...Object.keys(PADRAO.dfp)]),
  ecidade: new Set(["conector", "host", "banco", ...Object.keys(PADRAO.ecidade)]),
  sei: new Set(["conector", "url_ws", "orgao_sigla", ...Object.keys(PADRAO.sei)]),
  diario: new Set(Object.keys(PADRAO.diario)),
  log: new Set(Object.keys(PADRAO.log)),
  segredos: new Set(Object.keys(PADRAO.segredos)),
};

/** Chaves com cara de segredo: recusadas no arquivo (o valor iria para backup, ticket de suporte, controle de versão…). */
const RE_CHAVE_SEGREDO = /(segredo|senha|password|passwd|secret|token|chave_acesso|api_?key|credencia|hmac|^chave$)/i;

function procurarSegredos(o: unknown, caminho: string, achados: string[]) {
  if (!o || typeof o !== "object") return;
  for (const [k, v] of Object.entries(o as Record<string, unknown>)) {
    const c = caminho ? `${caminho}.${k}` : k;
    // exceção: o diretório dos segredos (um caminho, não um segredo)
    if (RE_CHAVE_SEGREDO.test(k) && !(caminho === "" && k === "segredos") && typeof v !== "object") achados.push(c);
    if (k === "fingerprints_aprovados") continue;
    if (v && typeof v === "object" && !Array.isArray(v)) procurarSegredos(v, c, achados);
  }
}

function urlValida(v: unknown, permitirHttp: boolean, campo: string, p: string[]): string {
  if (typeof v !== "string" || !v.trim()) {
    p.push(`${campo}: obrigatório`);
    return "";
  }
  let u: URL;
  try {
    u = new URL(v.trim());
  } catch {
    p.push(`${campo}: URL inválida`);
    return "";
  }
  if (u.protocol !== "https:" && !(permitirHttp && u.protocol === "http:")) p.push(`${campo}: use https (http só com permitir_http = true, em teste local)`);
  if (u.username || u.password) p.push(`${campo}: não ponha usuário/senha na URL`);
  if (u.search || u.hash) p.push(`${campo}: sem query nem fragmento`);
  return u.toString().replace(/\/+$/, "");
}

function num(v: unknown, campo: string, min: number, max: number, p: string[], inteiro = true): number {
  if (typeof v !== "number" || !Number.isFinite(v) || (inteiro && !Number.isInteger(v)) || v < min || v > max) {
    p.push(`${campo}: número${inteiro ? " inteiro" : ""} entre ${min} e ${max}`);
    return min;
  }
  return v;
}
function bool(v: unknown, campo: string, p: string[]): boolean {
  if (typeof v !== "boolean") {
    p.push(`${campo}: true ou false`);
    return false;
  }
  return v;
}
function texto(v: unknown, campo: string, p: string[], re?: RegExp, obrigatorio = true): string {
  if (v === undefined || v === null || v === "") {
    if (obrigatorio) p.push(`${campo}: obrigatório`);
    return "";
  }
  if (typeof v !== "string") {
    p.push(`${campo}: texto`);
    return "";
  }
  if (re && !re.test(v)) p.push(`${campo}: formato inválido`);
  return v;
}

const RE_CONECTOR = /^[A-Za-z0-9_-]{3,64}$/;

/** Valida o objeto lido do TOML (já mesclado com os padrões) e devolve a configuração tipada. */
export function validarConfig(bruto: Record<string, unknown>, arquivo: string | null = null): ConfigAgente {
  const p: string[] = [];
  const achados: string[] = [];
  procurarSegredos(bruto, "", achados);
  for (const a of achados) p.push(`${a}: segredo no arquivo de configuração — use LoadCredential do systemd, variável de ambiente ou /etc/dfp-agente/segredos`);
  for (const k of Object.keys(bruto)) if (!CHAVES[k]) p.push(`seção desconhecida: [${k}]`);
  for (const [sec, chaves] of Object.entries(CHAVES)) {
    const o = bruto[sec];
    if (o === undefined) continue;
    if (typeof o !== "object" || o === null || Array.isArray(o)) {
      p.push(`[${sec}] deve ser uma seção`);
      continue;
    }
    for (const k of Object.keys(o)) if (!chaves.has(k) && !RE_CHAVE_SEGREDO.test(k)) p.push(`chave desconhecida: ${sec}.${k}`);
  }
  const sec = (s: keyof typeof PADRAO) => ({ ...PADRAO[s], ...((bruto[s] as Record<string, unknown>) ?? {}) }) as Record<string, unknown>;
  const d = sec("dfp"), e = sec("ecidade"), s = sec("sei"), di = sec("diario"), lg = sec("log"), sg = sec("segredos");

  const permitirHttp = bool(d.permitir_http, "dfp.permitir_http", p);
  const dfp: ConfigDfp = {
    url: urlValida(d.url, permitirHttp, "dfp.url", p),
    permitir_http: permitirHttp,
    tempo_limite_s: num(d.tempo_limite_s, "dfp.tempo_limite_s", 5, 300, p),
    intervalo_s: num(d.intervalo_s, "dfp.intervalo_s", 1, 3600, p),
    intervalo_ocioso_max_s: num(d.intervalo_ocioso_max_s, "dfp.intervalo_ocioso_max_s", 1, 3600, p),
    recuo_max_s: num(d.recuo_max_s, "dfp.recuo_max_s", 5, 3600, p),
    limite_pull: num(d.limite_pull, "dfp.limite_pull", 1, 100, p),
    pdf_max_mb: num(d.pdf_max_mb, "dfp.pdf_max_mb", 1, 512, p),
  };

  const ecAtivo = bool(e.ativo, "ecidade.ativo", p);
  const sslmode = texto(e.sslmode, "ecidade.sslmode", p, /^(disable|require|verify-full)$/) as ConfigEcidade["sslmode"];
  const fps = e.fingerprints_aprovados;
  const fingerprints: Record<string, string> = {};
  if (fps && typeof fps === "object" && !Array.isArray(fps)) {
    for (const [k, v] of Object.entries(fps as Record<string, unknown>)) {
      if (typeof v !== "string" || !/^[0-9a-f]{64}$/.test(v) || !/^[A-Za-z0-9_.()]{1,120}$/.test(k)) {
        p.push(`ecidade.fingerprints_aprovados.${k}: sha256 em hexadecimal minúsculo`);
      } else fingerprints[k] = v;
    }
  } else if (fps !== undefined) p.push("ecidade.fingerprints_aprovados: tabela {função = sha256}");
  const ecidade: ConfigEcidade = {
    ativo: ecAtivo,
    conector: texto(e.conector, "ecidade.conector", p, RE_CONECTOR, ecAtivo),
    host: texto(e.host, "ecidade.host", p, /^[A-Za-z0-9_.:/\[\]-]{1,255}$/, ecAtivo),
    porta: num(e.porta, "ecidade.porta", 1, 65535, p),
    banco: texto(e.banco, "ecidade.banco", p, /^[A-Za-z0-9_.-]{1,63}$/, ecAtivo),
    usuario: texto(e.usuario, "ecidade.usuario", p, /^[A-Za-z0-9_.-]{1,63}$/),
    sslmode,
    ca: e.ca === null || e.ca === "" || e.ca === undefined ? null : texto(e.ca, "ecidade.ca", p),
    dry_run: bool(e.dry_run, "ecidade.dry_run", p),
    varredura_min: num(e.varredura_min, "ecidade.varredura_min", 0, 1440, p),
    varredura_limite: num(e.varredura_limite, "ecidade.varredura_limite", 1, 5000, p),
    diagnostico_h: num(e.diagnostico_h, "ecidade.diagnostico_h", 1, 168, p),
    retentativa_max_h: num(e.retentativa_max_h, "ecidade.retentativa_max_h", 0, 168, p, false),
    inacessivel_aviso_min: num(e.inacessivel_aviso_min, "ecidade.inacessivel_aviso_min", 1, 1440, p),
    fingerprints_aprovados: fingerprints,
    conexao_tempo_limite_s: num(e.conexao_tempo_limite_s, "ecidade.conexao_tempo_limite_s", 1, 120, p),
  };
  if (ecAtivo && ecidade.usuario === "postgres") p.push("ecidade.usuario: use o papel dfp_agente (agente/sql/papeis.sql), nunca um superusuário");
  if (ecAtivo && ecidade.host.startsWith("/") && sslmode === "verify-full") {
    // socket Unix local não tem TLS: aceita sem TLS (só na mesma máquina)
    ecidade.sslmode = "disable";
  }

  const seiAtivo = bool(s.ativo, "sei.ativo", p);
  const seiHttp = bool(s.permitir_http, "sei.permitir_http", p);
  const sei: ConfigSei = {
    ativo: seiAtivo,
    conector: texto(s.conector, "sei.conector", p, RE_CONECTOR, seiAtivo),
    url_ws: seiAtivo ? urlValida(s.url_ws, seiHttp, "sei.url_ws", p) : String(s.url_ws ?? ""),
    url_wsdl: s.url_wsdl ? (seiAtivo ? urlValidaWsdl(s.url_wsdl, seiHttp, p) : String(s.url_wsdl)) : null,
    sigla_sistema: texto(s.sigla_sistema, "sei.sigla_sistema", p, /^[A-Za-z0-9_.-]{1,30}$/),
    orgao_sigla: texto(s.orgao_sigla, "sei.orgao_sigla", p, /^[A-Z][A-Z0-9]{1,9}$/, seiAtivo),
    id_orgao: s.id_orgao === null || s.id_orgao === undefined || s.id_orgao === "" ? null : texto(String(s.id_orgao), "sei.id_orgao", p, /^[0-9]{1,12}$/),
    unidade_geradora: s.unidade_geradora === null || s.unidade_geradora === undefined || s.unidade_geradora === ""
      ? null
      : texto(String(s.unidade_geradora), "sei.unidade_geradora", p, /^[0-9]{1,15}$/),
    tempo_limite_s: num(s.tempo_limite_s, "sei.tempo_limite_s", 5, 300, p),
    permitir_http: seiHttp,
    espera_reconciliacao_s: num(s.espera_reconciliacao_s, "sei.espera_reconciliacao_s", 0, 120, p),
  };
  if (seiAtivo && ecAtivo && sei.conector === ecidade.conector) p.push("sei.conector e ecidade.conector devem ser conectores diferentes");
  if (!seiAtivo && !ecAtivo) p.push("nenhum conector ativo: ligue [ecidade] ativo = true e/ou [sei] ativo = true");

  const nivel = lg.nivel;
  if (!nivelValido(nivel)) p.push("log.nivel: debug, info, aviso ou erro");
  const cfg: ConfigAgente = {
    arquivo,
    dfp,
    ecidade,
    sei,
    diario: {
      diretorio: texto(di.diretorio, "diario.diretorio", p, /^\/|^[A-Za-z]:[\\/]|^\./),
      reter_concluidos_dias: num(di.reter_concluidos_dias, "diario.reter_concluidos_dias", 0, 90, p),
    },
    log: { nivel: nivelValido(nivel) ? nivel : "info" },
    segredos: { diretorio: texto(sg.diretorio, "segredos.diretorio", p) },
  };
  if (p.length) throw new ErroConfig(p);
  return cfg;
}

function urlValidaWsdl(v: unknown, permitirHttp: boolean, p: string[]): string {
  if (typeof v !== "string") {
    p.push("sei.url_wsdl: texto");
    return "";
  }
  try {
    const u = new URL(v);
    if (u.protocol !== "https:" && !(permitirHttp && u.protocol === "http:")) p.push("sei.url_wsdl: use https");
    return u.toString();
  } catch {
    p.push("sei.url_wsdl: URL inválida");
    return "";
  }
}

/** Lê e valida o arquivo TOML. */
export async function carregarConfig(arquivo: string): Promise<ConfigAgente> {
  let txt: string;
  try {
    txt = await Deno.readTextFile(arquivo);
  } catch (e) {
    throw new ErroConfig([`não foi possível ler ${arquivo}: ${(e as Error).name}`]);
  }
  return configDeTexto(txt, arquivo);
}

export function configDeTexto(txt: string, arquivo: string | null = null): ConfigAgente {
  let bruto: Record<string, unknown>;
  try {
    bruto = parseToml(txt) as Record<string, unknown>;
  } catch (e) {
    // a mensagem do leitor TOML pode citar a linha (e a linha pode ter um segredo colado por engano): só a posição
    const m = /line (\d+)/i.exec(String((e as Error).message));
    throw new ErroConfig([`TOML inválido${m ? ` (linha ${m[1]})` : ""}`]);
  }
  return validarConfig(bruto, arquivo);
}

/** Resolve os segredos exigidos pela configuração (ver segredos.ts). */
export async function carregarSegredos(cfg: ConfigAgente, fonte: FonteSegredos = {}): Promise<SegredosAgente> {
  const f: FonteSegredos = { diretorioSegredos: cfg.segredos.diretorio, ...fonte };
  const p: string[] = [];
  const origens: SegredosAgente["origens"] = {};
  const ler = async (n: NomeSegredo, obrigatorio: boolean): Promise<string | null> => {
    try {
      const s = await lerSegredo(n, f);
      if (s) {
        origens[n] = s.origem;
        return s.valor;
      }
    } catch (e) {
      p.push((e as Error).message);
      return null;
    }
    if (obrigatorio) p.push(`segredo ${n} não encontrado (LoadCredential=${n}:…, variável ${variavelDoSegredo(n)} ou ${f.diretorioSegredos}/${n})`);
    return null;
  };
  const segEc = await ler("dfp_segredo_ecidade", cfg.ecidade.ativo);
  const senha = await ler("ecidade_senha", false);
  const segSei = await ler("dfp_segredo_sei", cfg.sei.ativo);
  const chaveSei = await ler("sei_chave_acesso", cfg.sei.ativo);
  const chaveDiario = await ler("diario_chave", true);
  let chave: Uint8Array<ArrayBuffer> = new Uint8Array(0);
  if (chaveDiario) {
    try {
      chave = decodificarChaveDiario(chaveDiario);
    } catch (e) {
      p.push((e as ErroSegredo).message);
    }
  }
  for (const [n, v] of [["dfp_segredo_ecidade", segEc], ["dfp_segredo_sei", segSei]] as const) {
    if (v && v.length < 32) p.push(`${n}: curto demais (o DFP gera 64 caracteres; copie o valor inteiro)`);
  }
  if (p.length) throw new ErroConfig(p);
  return { dfp_segredo_ecidade: segEc, dfp_segredo_sei: segSei, ecidade_senha: senha, sei_chave_acesso: chaveSei, diario_chave: chave, origens };
}

/** Resumo da configuração para "verificar" (sem segredos). */
export function descreverConfig(cfg: ConfigAgente, seg?: SegredosAgente): Record<string, unknown> {
  return {
    arquivo: cfg.arquivo,
    dfp: { url: cfg.dfp.url, limite_pull: cfg.dfp.limite_pull, intervalo_s: cfg.dfp.intervalo_s },
    ecidade: cfg.ecidade.ativo
      ? {
        conector: cfg.ecidade.conector,
        host: cfg.ecidade.host,
        porta: cfg.ecidade.porta,
        banco: cfg.ecidade.banco,
        usuario: cfg.ecidade.usuario,
        sslmode: cfg.ecidade.sslmode,
        dry_run: cfg.ecidade.dry_run,
      }
      : { ativo: false },
    sei: cfg.sei.ativo ? { conector: cfg.sei.conector, url_ws: cfg.sei.url_ws, orgao_sigla: cfg.sei.orgao_sigla } : { ativo: false },
    diario: cfg.diario.diretorio,
    segredos: seg ? Object.fromEntries(Object.entries(seg.origens)) : undefined,
  };
}
