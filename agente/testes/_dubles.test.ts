// Dublês dos testes de unidade do agente (sem testes próprios). Nada aqui é dado real.
//   DfpFalso       — servidor HTTP que se comporta como as Edge Functions do DFP: confere a assinatura de cada pedido
//                    (mesmo código assinatura.ts), registra nonces, assina as respostas e permite programar falhas
//                    (5xx, resposta sem assinatura, adulterada, relógio) — em porta efêmera de 127.0.0.1.
//   ConexaoFalsa   — o e-Cidade visto pelo agente: as funções dfp_integracao.* com respostas programáveis.
//   envelopeExemplo — envelopes v2 VÁLIDOS tirados dos exemplos oficiais do contrato (contratos/integracao/v2/exemplos).
import {
  assinarResposta,
  caminhoCanonico,
  conferirHmac,
  lerCabecalhoAssinatura,
  mensagemPedido,
} from "../../supabase/functions/_shared/integracao/assinatura.ts";
import { Agente, type GanchosAgente } from "../src/ciclo.ts";
import { configDeTexto, type SegredosAgente } from "../src/config.ts";
import { Diario } from "../src/diario.ts";
import type { ConexaoEcidade, OpcoesConexao } from "../src/ecidade/conexao.ts";
import { Log } from "../src/log.ts";

// deno-lint-ignore no-explicit-any
export type J = Record<string, any>;

export const SEGREDO = "segredo-ficticio-unidade-00000000000000000000000000000000000001";
export const CONECTOR = "con_unid_ec";
export const TENANT = "niteroi-rj";
export const CHAVE_DIARIO = new Uint8Array(32).map((_, i) => (i * 13 + 5) & 0xff);

const EXEMPLOS = new URL("../../contratos/integracao/v2/exemplos/", import.meta.url);

/** envelope v2 válido (exemplo oficial do contrato), com uuid, conector e documento próprios */
export function envelopeExemplo(evento: string, o: { doc?: string; conector?: string; mudar?: (e: J) => void } = {}): J {
  const e = JSON.parse(Deno.readTextFileSync(new URL(`saida.${evento}.json`, EXEMPLOS))) as J;
  e.evento_uuid = crypto.randomUUID();
  e.conector_id = o.conector ?? CONECTOR;
  if (o.doc && e.entidade) {
    const antigo = e.entidade.id;
    e.entidade.id = o.doc;
    e.chave_idempotencia = String(e.chave_idempotencia).replace(antigo, o.doc);
    if (e.dados?.auto?.documento_id) e.dados.auto.documento_id = o.doc;
    if (typeof e.dados?.ecidade?.texto_obs === "string") e.dados.ecidade.texto_obs = e.dados.ecidade.texto_obs.replace(antigo, o.doc);
  }
  o.mudar?.(e);
  return e;
}

export interface FalhaProgramada {
  rota: string;
  vezes: number;
  status?: number;
  corpo?: J;
  /** responde sem a assinatura (ou com assinatura que não confere) */
  semAssinatura?: boolean;
  adulterar?: (corpo: J) => J;
}

/** imitação das Edge Functions do DFP (pull/ack/retorno/pdf) com assinatura real nos dois sentidos */
export class DfpFalso {
  fila: J[] = [];
  /** uuid → status no "DFP" */
  status = new Map<string, string>();
  /** uuid → tentativa da entrega ATUAL (a do último pull); o ack com outra tentativa é ignorado, como no banco (DEFEITO-J-3) */
  tentativas = new Map<string, number>();
  acks: J[] = [];
  retornos: J[] = [];
  nonces = new Set<string>();
  pedidos: { rota: string; nonce: string; corpo: string; t: number }[] = [];
  falhas: FalhaProgramada[] = [];
  pausado: string | null = null;
  janela = 300;
  agora = () => Math.floor(Date.now() / 1000);
  /** resultado devolvido para cada retorno (padrão APLICADO) */
  resultadoRetorno: (env: J) => { status?: number; corpo?: J } = () => ({});
  /** hook: chamado no ack (testes conferem o diário nesse instante) */
  aoReceberAck?: (itens: J[]) => void;
  private srv: Deno.HttpServer | null = null;
  url = "";

  constructor(readonly segredos: Record<string, string> = { [CONECTOR]: SEGREDO }) {}

  iniciar(): this {
    this.srv = Deno.serve({ port: 0, hostname: "127.0.0.1", onListen() {} }, (req) => this.tratar(req));
    this.url = `http://127.0.0.1:${(this.srv.addr as Deno.NetAddr).port}/functions/v1`;
    return this;
  }

  async parar(): Promise<void> {
    await this.srv?.shutdown();
  }

  private json(status: number, corpo: J, extra: Record<string, string> = {}): Response {
    return new Response(JSON.stringify(corpo), { status, headers: { "Content-Type": "application/json", "X-DFP-Agora": String(this.agora()), ...extra } });
  }

  private async tratar(req: Request): Promise<Response> {
    const rota = caminhoCanonico(new URL(req.url));
    const corpo = await req.text();
    const conector = req.headers.get("X-DFP-Conector") ?? "";
    const nonce = req.headers.get("X-DFP-Nonce") ?? "";
    const a = lerCabecalhoAssinatura(req.headers.get("X-DFP-Assinatura"));
    this.pedidos.push({ rota, nonce, corpo, t: a?.t ?? 0 });
    const seg = this.segredos[conector];
    if (!a || !seg || (await conferirHmac([seg], mensagemPedido(a.t, nonce, req.method, rota, corpo), a.v1)) < 0) {
      return this.json(401, { ok: false, codigo: "ASSINATURA_INVALIDA", erro: "assinatura", agora_servidor: this.agora() });
    }
    if (Math.abs(a.t - this.agora()) > this.janela) {
      return this.json(401, { ok: false, codigo: "FORA_DA_JANELA", erro: "janela", agora_servidor: this.agora(), desvio_s: a.t - this.agora() });
    }
    if (this.nonces.has(nonce)) return this.json(401, { ok: false, codigo: "NONCE_REPETIDO", erro: "nonce", agora_servidor: this.agora() });
    this.nonces.add(nonce);
    const assinar = async (status: number, c: J, falha?: FalhaProgramada): Promise<Response> => {
      let texto = JSON.stringify(c);
      const ass = await assinarResposta({ segredo: seg, nonce, status, caminho: rota, corpo: texto, t: this.agora() });
      if (falha?.adulterar) texto = JSON.stringify(falha.adulterar(JSON.parse(texto)));
      const cab: Record<string, string> = { "Content-Type": "application/json", "X-DFP-Agora": String(this.agora()) };
      if (!falha?.semAssinatura) cab["X-DFP-Assinatura"] = ass;
      return new Response(texto, { status, headers: cab });
    };
    const f = this.falhas.find((x) => x.rota === rota && x.vezes > 0);
    if (f) {
      f.vezes--;
      if (f.status && !f.semAssinatura && !f.adulterar) {
        return await assinar(f.status, f.corpo ?? { ok: false, codigo: "INDISPONIVEL", erro: "falha programada" });
      }
    }
    const pedido = corpo ? JSON.parse(corpo) : {};
    let st = 200;
    let resp: J;
    if (rota === "/integracao-fila/pull") {
      const eventos = this.pausado
        ? []
        : this.fila.filter((e) => ["PENDENTE"].includes(this.status.get(e.evento_uuid) ?? "PENDENTE")).slice(0, pedido.limite ?? 20);
      for (const e of eventos) {
        this.status.set(e.evento_uuid, "RESERVADO");
        if (typeof e.tentativa === "number") this.tentativas.set(e.evento_uuid, e.tentativa);
      }
      resp = { ok: true, eventos, pausado: !!this.pausado, motivo_pausa: this.pausado, retidos: 0, agora: new Date().toISOString() };
    } else if (rota === "/integracao-fila/ack") {
      this.aoReceberAck?.(pedido.itens);
      this.acks.push(...pedido.itens);
      const itens = (pedido.itens as J[]).map((i) => {
        const atual = this.status.get(i.evento_uuid);
        if (!atual) return { evento_uuid: i.evento_uuid, resultado: "NAO_ENCONTRADO" };
        const t = this.tentativas.get(i.evento_uuid);
        if (typeof i.tentativa === "number" && t !== undefined && i.tentativa !== t) {
          return { evento_uuid: i.evento_uuid, resultado: "IGNORADO", codigo: "ENTREGA_VENCIDA", status: atual };
        }
        if (i.status === "ENTREGUE") {
          if (atual === "ENTREGUE") return { evento_uuid: i.evento_uuid, resultado: "JA_REGISTRADO", status: atual };
          this.status.set(i.evento_uuid, "ENTREGUE");
          return { evento_uuid: i.evento_uuid, resultado: "ENTREGUE", status: "ENTREGUE" };
        }
        this.status.set(i.evento_uuid, i.status === "ADIAR" ? "PENDENTE_ADIADO" : "REJEITADO");
        return { evento_uuid: i.evento_uuid, resultado: i.status === "ADIAR" ? "ADIADO" : "REJEITADO", status: this.status.get(i.evento_uuid) };
      });
      resp = { ok: true, itens, aplicados: itens.length };
    } else if (rota === "/integracao-retorno") {
      const r = this.resultadoRetorno(pedido);
      if (r.status && r.status !== 200) {
        st = r.status;
        resp = r.corpo ?? { ok: false, codigo: "INDISPONIVEL", erro: "x" };
      } else {
        const dup = this.retornos.some((x) => x.evento_uuid === pedido.evento_uuid);
        this.retornos.push(pedido);
        if (pedido.em_resposta_a && !dup) this.status.set(pedido.em_resposta_a, "CONCLUIDO");
        resp = { ok: true, resultado: dup ? "IGNORADO_DUPLICADO" : "APLICADO", entrada_id: this.retornos.length, ...(r.corpo ?? {}) };
      }
    } else {
      st = 404;
      resp = { ok: false, codigo: "ROTA_DESCONHECIDA", erro: "rota" };
    }
    return await assinar(st, resp, f);
  }
}

/** e-Cidade falso: as funções do pacote dfp_integracao com comportamento programável */
export class ConexaoFalsa {
  readonly contadores = { chamadas: 0, erros: 0 };
  chamadas: { funcao: string; arg: J }[] = [];
  saudavelOk = true;
  encoding = "LATIN1";
  versaoPacote = "1.0.0";
  fingerprints: Record<string, string> = { "fc_geraarrecad(integer,integer,boolean,integer,boolean)": "a".repeat(64) };
  /** erro (ou resposta) programado por função: consumido na ordem */
  programado: { funcao: string; erro?: unknown; resposta?: J }[] = [];
  /** débitos "lançados" (chave → numpre): repetir a chave devolve ja_existia=true */
  lancados = new Map<string, number>();
  varreduraPendente: J[] = [];
  numpre = 900100;
  /** só testes: depois da função e antes do "COMMIT" */
  antesDoCommit?: (funcao: string) => void | Promise<void>;

  constructor(readonly o?: OpcoesConexao) {}

  async saudavel(): Promise<boolean> {
    return await Promise.resolve(this.saudavelOk);
  }
  async codificacao(): Promise<string> {
    return await Promise.resolve(this.encoding);
  }
  descreverErro(e: unknown): string {
    const x = e as { code?: string; message?: string };
    return x?.code ? `${x.code}: ${x.message}` : String(x?.message ?? e);
  }
  async versao(): Promise<string> {
    return await Promise.resolve(this.versaoPacote);
  }
  private prog(funcao: string): J | null {
    const i = this.programado.findIndex((p) => p.funcao === funcao);
    if (i < 0) return null;
    const p = this.programado.splice(i, 1)[0];
    if (p.erro) throw p.erro;
    return p.resposta ?? null;
  }
  async chamar(funcao: string, arg: J): Promise<J> {
    this.contadores.chamadas++;
    this.chamadas.push({ funcao, arg: JSON.parse(JSON.stringify(arg)) });
    const p = this.prog(funcao);
    if (p) return p;
    let r: J;
    if (funcao === "fc_diagnostico") {
      r = {
        ok: true,
        evento: "ecidade.diagnostico",
        dados: { ok: true, versao_pacote: this.versaoPacote, falhas: [], avisos: [], fingerprints: { ...this.fingerprints } },
      };
    } else if (funcao === "fc_implantar_documento") {
      const dry = arg.execucao?.dry_run === true;
      const chave = String(arg.chave_idempotencia);
      const ja = this.lancados.has(chave);
      const numpre = ja ? this.lancados.get(chave)! : ++this.numpre;
      if (!dry) this.lancados.set(chave, numpre);
      r = {
        ok: true,
        evento: dry ? "ecidade.lancamento_simulado" : "ecidade.debito_lancado",
        simulado: dry,
        dados: {
          modo: "DIVERSOS",
          numpre,
          numpar: [1],
          numtot: 1,
          coddiver: 4000 + (numpre % 1000),
          codauto: null,
          numcgm: 5001,
          origem: "CGM",
          inscr: null,
          matric: null,
          receita: 9901,
          tipo_debito: 9901,
          historico: 9901,
          valor_lancado: arg.dados?.valor?.definitivo ?? 1,
          vencimento: "2027-01-05",
          data_lancamento: "2026-12-01",
          exercicio: 2026,
          cgm_criado: false,
          ja_existia: ja,
          avisos: [],
          ...(dry ? { simulado: true } : {}),
        },
      };
    } else if (funcao === "fc_cancelar_documento") {
      r = {
        ok: true,
        evento: "ecidade.debito_cancelado",
        dados: { numpre: arg.dados?.vinculo?.numpre ?? 1, cancdebitos: 77, data: "2026-12-01", motivo: arg.dados?.motivo, ja_existia: false },
      };
    } else if (funcao === "fc_verificar_contribuinte") {
      r = { ok: true, evento: "ecidade.contribuinte_verificado", dados: { situacao: "ENCONTRADO", numcgm: 5001, inscricoes_ativas: [] } };
    } else if (funcao === "fc_reconciliar") {
      r = { ok: true, evento: "ecidade.reconciliacao_resultado", dados: { data: "2026-12-01", total: 0, divergencias: [] } };
    } else {
      r = {
        ok: true,
        evento: "ecidade.situacao_atualizada",
        dados: { numpre: arg.dados?.numpre ?? 1, situacao: "LANCADO", bloqueado: false, cadeia: [], avisos: [], pendencias: [] },
      };
    }
    await this.antesDoCommit?.(funcao);
    return r;
  }
  async situacao(numpre: number): Promise<J> {
    this.contadores.chamadas++;
    this.chamadas.push({ funcao: "fc_situacao_debito", arg: { numpre } });
    const p = this.prog("fc_situacao_debito");
    if (p) return p;
    return await Promise.resolve({
      ok: true,
      evento: "ecidade.situacao_atualizada",
      documento_id: "x",
      versao: 1,
      dados: { numpre, situacao: "LANCADO", bloqueado: false, cadeia: [numpre], avisos: [], pendencias: [] },
    });
  }
  async varrer(_limite: number, antesDoCommit: (l: J[]) => Promise<void>): Promise<J[]> {
    this.chamadas.push({ funcao: "fc_varrer_situacoes", arg: {} });
    const p = this.prog("fc_varrer_situacoes");
    void p;
    const l = this.varreduraPendente.splice(0);
    await antesDoCommit(l);
    return l;
  }
  async encerrar(): Promise<void> {}
}

export function tomlUnidade(url: string, o: { dir: string; dryRun?: boolean; sei?: boolean; extra?: string } = { dir: "" }): string {
  return `
[dfp]
url = "${url}"
permitir_http = true
tempo_limite_s = 5
intervalo_s = 1
limite_pull = 20

[ecidade]
ativo = true
conector = "${CONECTOR}"
host = "127.0.0.1"
banco = "ecidade_falso"
sslmode = "disable"
dry_run = ${o.dryRun ?? false}

[diario]
diretorio = "${o.dir}"
${o.extra ?? ""}`;
}

export interface AmbienteUnidade {
  dfp: DfpFalso;
  ec: ConexaoFalsa;
  agente: Agente;
  diario: Diario;
  linhas: string[];
  dir: string;
  relogio: { ms: number | null };
  fechar(): Promise<void>;
}

/** agente completo (ciclo real) contra o DFP falso e o e-Cidade falso */
export async function ambienteUnidade(
  o: { dryRun?: boolean; extra?: string; ganchos?: GanchosAgente; dir?: string; ec?: ConexaoFalsa; dfp?: DfpFalso } = {},
): Promise<AmbienteUnidade> {
  const dfp = o.dfp ?? new DfpFalso().iniciar();
  const dir = o.dir ?? await Deno.makeTempDir({ prefix: "dfp-agente-unid-" });
  const cfg = configDeTexto(tomlUnidade(dfp.url, { dir, dryRun: o.dryRun, extra: o.extra }));
  const seg: SegredosAgente = {
    dfp_segredo_ecidade: SEGREDO,
    dfp_segredo_sei: null,
    ecidade_senha: null,
    sei_chave_acesso: null,
    diario_chave: CHAVE_DIARIO,
    origens: {},
  };
  const linhas: string[] = [];
  const log = new Log({ nivel: "debug", saida: (l) => linhas.push(l) });
  const relogio = { ms: null as number | null };
  const diario = await Diario.abrir(dir, CHAVE_DIARIO, { agora: () => relogio.ms ?? Date.now() });
  const ec = o.ec ?? new ConexaoFalsa();
  const agente = new Agente({
    cfg,
    segredos: seg,
    log,
    diario,
    ganchos: o.ganchos,
    agora: () => relogio.ms ?? Date.now(),
    fabricaConexao: () => ec as unknown as ConexaoEcidade,
  });
  return {
    dfp,
    ec,
    agente,
    diario,
    linhas,
    dir,
    relogio,
    async fechar() {
      await agente.encerrar();
      diario.fechar();
      if (!o.dfp) await dfp.parar();
    },
  };
}
