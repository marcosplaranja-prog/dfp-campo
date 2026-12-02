// Conexão do agente ao PostgreSQL do e-Cidade (síntese §6.5; CRITICA E7, E14, E18).
//
// - Papel dfp_agente (agente/sql/papeis.sql): só EXECUTE nas funções da API do esquema dfp_integracao; nenhuma tabela.
// - O agente NUNCA monta SQL com texto vindo do DFP (E7): cada função tem um comando FIXO e o envelope vai como PARÂMETRO
//   ($1::jsonb). Não há SQL dinâmico neste arquivo.
// - Uma chamada por transação (READ COMMITTED; leitura em READ ONLY). O pacote regrava a sessão do e-Cidade (fc_putsession)
//   a cada chamada e a limpa no fim, inclusive após erro: DISCARD ALL é dispensável (E14).
// - prepare:false (E14): sem prepared statements nomeados — funciona atrás de pooler (pgbouncer em modo transação) e não
//   quebra se alguém der DISCARD ALL na conexão.
// - Sessão: standard_conforming_strings=off (exigido pelas PLs do e-Cidade), statement_timeout 60 s, lock_timeout 10 s,
//   application_name dfp-agente/<versão>, client_encoding UTF8 (o servidor LATIN1 converte; o que não cabe em Latin-1 é
//   recusado com 22P05 e vira CARACTERE_INVALIDO).
// - TLS: sslmode verify-full por padrão (E18), com a CA do município (ecidade.ca) ou a do sistema.
// - Avisos (NOTICE) do servidor são descartados: as PLs do e-Cidade podem emitir valores com dados pessoais.
import postgres from "postgres";
import type { ConfigEcidade } from "../config.ts";
import type { Log } from "../log.ts";
import { APLICACAO_PG } from "../versao.ts";

// deno-lint-ignore no-explicit-any
type Sql = any;

export type FuncaoJsonb =
  | "fc_diagnostico"
  | "fc_verificar_contribuinte"
  | "fc_implantar_documento"
  | "fc_cancelar_documento"
  | "fc_reconciliar"
  | "fc_vincular_lancamento_manual";

export type TipoErroPg = "TRANSITORIO" | "CARACTERE" | "CONFIG" | "OUTRO";

/** Erros de rede/conexão do driver (não têm SQLSTATE). */
const CODIGOS_REDE = new Set([
  "CONNECT_TIMEOUT",
  "CONNECTION_CLOSED",
  "CONNECTION_ENDED",
  "CONNECTION_DESTROYED",
  "ECONNREFUSED",
  "ECONNRESET",
  "ETIMEDOUT",
  "EHOSTUNREACH",
  "ENETUNREACH",
  "ENOTFOUND",
  "EAI_AGAIN",
  "EPIPE",
  "ENOENT",
  "ECONNABORTED",
]);

/**
 * Classifica um erro do PostgreSQL/driver:
 *  TRANSITORIO — classes 08 (conexão), 40 (serialização/deadlock), 53 (recursos), 57 (cancelado/desligado: inclui o
 *                statement_timeout), 58 (sistema), 55P03 (lock_timeout) e falhas de rede: repetir com recuo;
 *  CARACTERE   — 22P05/22021: texto fora do Latin-1 do banco do e-Cidade → CARACTERE_INVALIDO (definitivo);
 *  CONFIG      — privilégio, função/esquema ausente (pacote não instalado), autenticação: o DBA corrige; repetir devagar;
 *  OUTRO       — o resto (erro inesperado do e-Cidade).
 */
export function classificarErroPg(e: unknown): { tipo: TipoErroPg; sqlstate: string | null } {
  const code = (e as { code?: unknown })?.code;
  const c = typeof code === "string" ? code : null;
  if (c && CODIGOS_REDE.has(c)) return { tipo: "TRANSITORIO", sqlstate: null };
  if (c && /^[0-9A-Z]{5}$/.test(c)) {
    if (/^(08|40|53|57|58)/.test(c) || c === "55P03" || c === "55006") return { tipo: "TRANSITORIO", sqlstate: c };
    if (c === "22P05" || c === "22021") return { tipo: "CARACTERE", sqlstate: c };
    if (/^(28|3D|3F)/.test(c) || ["42501", "42883", "42P01", "42704", "0A000"].includes(c)) return { tipo: "CONFIG", sqlstate: c };
    return { tipo: "OUTRO", sqlstate: c };
  }
  // erros de socket do Deno/Node sem código conhecido
  const msg = String((e as Error)?.message ?? "");
  if (/(connect|connection|socket|timeout|network|refused|reset)/i.test(msg)) return { tipo: "TRANSITORIO", sqlstate: null };
  return { tipo: "OUTRO", sqlstate: null };
}

export interface GanchosConexao {
  /** só testes: chamado DENTRO da transação, depois da função e antes do COMMIT (queda no meio da transação — F6) */
  antesDoCommit?: (funcao: string, tx: Sql) => Promise<void>;
}

export interface OpcoesConexao {
  cfg: ConfigEcidade;
  senha: string | null;
  log: Log;
  ganchos?: GanchosConexao;
}

export class ConexaoEcidade {
  private sqlCache: Sql | null = null;
  private encoding: string | null = null;
  /** contadores para o diagnóstico */
  readonly contadores = { chamadas: 0, erros: 0 };

  constructor(private readonly o: OpcoesConexao) {}

  private async tls(): Promise<unknown> {
    const c = this.o.cfg;
    if (c.sslmode === "disable" || c.host.startsWith("/")) return false;
    if (c.sslmode === "require") return "require";
    const opcoes: Record<string, unknown> = { rejectUnauthorized: true, servername: c.host };
    if (c.ca) opcoes.ca = await Deno.readTextFile(c.ca);
    return opcoes;
  }

  private async sql(): Promise<Sql> {
    if (this.sqlCache) return this.sqlCache;
    const c = this.o.cfg;
    // deno-lint-ignore no-explicit-any
    this.sqlCache = postgres({
      host: c.host,
      port: c.porta,
      database: c.banco,
      username: c.usuario,
      password: this.o.senha ?? undefined,
      ssl: await this.tls(),
      max: 1, // o papel dfp_agente tem limite de 3 conexões; uma basta (uma chamada por vez)
      prepare: false,
      fetch_types: false,
      idle_timeout: 300,
      max_lifetime: 3600,
      connect_timeout: c.conexao_tempo_limite_s,
      onnotice: () => {},
      onparameter: () => {},
      connection: {
        application_name: APLICACAO_PG,
        standard_conforming_strings: "off",
        statement_timeout: "60000",
        lock_timeout: "10000",
        idle_in_transaction_session_timeout: "120000",
      },
    } as any);
    return this.sqlCache;
  }

  /** testa a conexão (e lê a codificação do servidor) */
  async saudavel(): Promise<boolean> {
    try {
      const sql = await this.sql();
      const r = await sql`select current_setting('server_encoding') as e`;
      this.encoding = String(r[0]?.e ?? "");
      return true;
    } catch (e) {
      this.contadores.erros++;
      const k = classificarErroPg(e);
      this.o.log.aviso("e-Cidade inacessível", { codigo: "ECIDADE_INACESSIVEL", sqlstate: k.sqlstate, erro: this.descreverErro(e) });
      return false;
    }
  }

  /** codificação do banco do e-Cidade (LATIN1 no e-Cidade de produção) */
  async codificacao(): Promise<string> {
    if (this.encoding === null) await this.saudavel();
    return this.encoding ?? "";
  }

  descreverErro(e: unknown): string {
    const x = e as { code?: string; message?: string };
    const msg = String(x?.message ?? e).replace(/\([^)]*\)=\([^)]*\)/g, "(…)=(…)").slice(0, 200);
    return x?.code ? `${x.code}: ${msg}` : msg;
  }

  /** fc_versao() → '1.0.0' */
  async versao(): Promise<string> {
    const sql = await this.sql();
    this.contadores.chamadas++;
    const r = await sql`select dfp_integracao.fc_versao() as v`;
    return String(r[0]?.v ?? "");
  }

  /**
   * Chama uma função jsonb→jsonb da API numa transação própria. O comando é fixo por função (nada do DFP vira SQL);
   * o envelope vai como parâmetro. Leitura (somenteLeitura) roda em BEGIN READ ONLY.
   */
  async chamar(funcao: FuncaoJsonb, arg: unknown, o: { somenteLeitura?: boolean } = {}): Promise<Record<string, unknown>> {
    const sql = await this.sql();
    // o objeto vai como parâmetro jsonb: o driver descreve o comando (o servidor informa o tipo) e serializa o JSON.
    // (Um TEXTO JSON aqui viraria uma string JSON dentro do jsonb.) O texto vai em UTF-8; o servidor LATIN1 converte.
    const param = arg ?? {};
    this.contadores.chamadas++;
    try {
      const r = await sql.begin(o.somenteLeitura ? "read only" : "read write", async (tx: Sql) => {
        let linhas;
        switch (funcao) {
          case "fc_implantar_documento":
            linhas = await tx`select dfp_integracao.fc_implantar_documento(${param}::jsonb) as r`;
            break;
          case "fc_cancelar_documento":
            linhas = await tx`select dfp_integracao.fc_cancelar_documento(${param}::jsonb) as r`;
            break;
          case "fc_verificar_contribuinte":
            linhas = await tx`select dfp_integracao.fc_verificar_contribuinte(${param}::jsonb) as r`;
            break;
          case "fc_reconciliar":
            linhas = await tx`select dfp_integracao.fc_reconciliar(${param}::jsonb) as r`;
            break;
          case "fc_vincular_lancamento_manual":
            linhas = await tx`select dfp_integracao.fc_vincular_lancamento_manual(${param}::jsonb) as r`;
            break;
          case "fc_diagnostico":
            linhas = await tx`select dfp_integracao.fc_diagnostico(${param}::jsonb) as r`;
            break;
          default:
            throw new Error(`função fora da API: ${funcao}`);
        }
        if (this.o.ganchos?.antesDoCommit) await this.o.ganchos.antesDoCommit(funcao, tx);
        return linhas[0]?.r;
      });
      return normalizarJsonb(r);
    } catch (e) {
      this.contadores.erros++;
      throw e;
    }
  }

  /** fc_situacao_debito(numpre, coddiver, codauto) em transação somente leitura */
  async situacao(numpre: number, coddiver: number | null, codauto: number | null): Promise<Record<string, unknown>> {
    const sql = await this.sql();
    this.contadores.chamadas++;
    try {
      const r = await sql.begin("read only", async (tx: Sql) => {
        const l = await tx`select dfp_integracao.fc_situacao_debito(${numpre}::integer, ${coddiver}::integer, ${codauto}::integer) as r`;
        if (this.o.ganchos?.antesDoCommit) await this.o.ganchos.antesDoCommit("fc_situacao_debito", tx);
        return l[0]?.r;
      });
      return normalizarJsonb(r);
    } catch (e) {
      this.contadores.erros++;
      throw e;
    }
  }

  /**
   * Varredura de situação (fc_varrer_situacoes): a função GRAVA no pacote o novo hash/versão de cada vínculo que mudou.
   * Para não perder uma mudança se o agente cair, os retornos são gravados no diário (callback) ANTES do COMMIT: se cair
   * antes do commit, a próxima varredura devolve a mesma mudança (mesma versão e mesma chave → o DFP descarta repetido).
   */
  async varrer(limite: number, antesDoCommit: (linhas: Record<string, unknown>[]) => Promise<void>): Promise<Record<string, unknown>[]> {
    const sql = await this.sql();
    this.contadores.chamadas++;
    try {
      return await sql.begin(async (tx: Sql) => {
        const l = await tx`select r from dfp_integracao.fc_varrer_situacoes(${limite}::integer) as r`;
        const linhas = l.map((x: { r: unknown }) => normalizarJsonb(x.r));
        await antesDoCommit(linhas);
        if (this.o.ganchos?.antesDoCommit) await this.o.ganchos.antesDoCommit("fc_varrer_situacoes", tx);
        return linhas;
      });
    } catch (e) {
      this.contadores.erros++;
      throw e;
    }
  }

  async encerrar(): Promise<void> {
    const s = this.sqlCache;
    this.sqlCache = null;
    if (s) await s.end({ timeout: 5 }).catch(() => {});
  }
}

/** o driver devolve jsonb já como objeto; se vier texto (configuração do servidor), converte */
function normalizarJsonb(v: unknown): Record<string, unknown> {
  if (typeof v === "string") {
    try {
      v = JSON.parse(v);
    } catch {
      return {};
    }
  }
  return v && typeof v === "object" && !Array.isArray(v) ? v as Record<string, unknown> : {};
}
