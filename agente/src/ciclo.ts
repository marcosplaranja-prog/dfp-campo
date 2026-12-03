// Ciclo de trabalho do agente (síntese §6.3 — modelo REDESIM: recebe, confirma, processa, responde).
//
//   laço (intervalo 15 s; ocioso → recuo até 60 s; DFP fora → recuo exponencial até 5 min):
//     1. retornos pendentes do diário → POST /integracao-retorno (repetidos até 2xx; mesmo evento_uuid = idempotente)
//     2. eventos do diário com nova tentativa vencida (erro transitório) ou interrompidos por queda
//     3. POST /integracao-fila/pull (resposta assinada, conferida) → cada envelope conferido contra o contrato v2
//        → gravado no diário (cifrado, fsync) → POST /integracao-fila/ack (ENTREGUE | REJEITADO | ADIAR)
//     4. execução em ordem (documento, sequência) → resultado e retornos no diário → retorno ao DFP → payload apagado
//     e-Cidade, a cada 60 min: fc_varrer_situacoes → ecidade.situacao_atualizada (só mudanças);
//     a cada 24 h (e ao iniciar, se preciso): fc_diagnostico → ecidade.diagnostico (relógio, contadores, impressões digitais).
//
// Idempotência (síntese §6.6): (1) chave única no outbox do DFP; (2) o diário (evento_uuid) — reentrega não reprocessa o
// que já foi feito; (3) o pacote do e-Cidade (vínculo pela chave + advisory lock): repetir um lançamento devolve
// ja_existia=true com o MESMO numpre; (4) marcador [DFP:<documento>] no débito; (5) reconciliação diária.
// Escrita no SEI NUNCA é repetida pelo agente: ack ENTREGUE antes de executar; se o agente cair no meio, o evento volta
// como sei.operacao_incerta (o DFP abre SEI_INCERTO e pede a reconciliação — §7.9).
// Ack amarrado à entrega (DEFEITO-J-3 do ponta a ponta): todo ack leva a `tentativa` do envelope (número da entrega). Com dois
// agentes do mesmo conector e uma reserva vencida, o DFP ignora o ack atrasado da entrega anterior (IGNORADO/ENTREGA_VENCIDA) e
// este agente não executa. Só ENTREGUE autoriza executar; JA_REGISTRADO vale para o e-Cidade (idempotente pela chave), nunca para
// escrita no SEI (ackAutorizaExecucao).
import { ehEscrita, type EnvelopeRetorno as RetornoSei, EVENTOS_CONHECIDOS, ExecutorSei } from "../../supabase/functions/_shared/sei/mod.ts";
import { type EnvelopeRetorno, resumoErros, validarEnvelopeSaida, validarRetorno } from "../../supabase/functions/_shared/integracao/contrato.ts";
import type { ConfigAgente, SegredosAgente } from "./config.ts";
import { ClienteDfp, ErroDfp, type ItemAckAgente } from "./dfp_cliente.ts";
import type { Diario, EventoDiario } from "./diario.ts";
import { ConexaoEcidade, type GanchosConexao, type OpcoesConexao } from "./ecidade/conexao.ts";
import { EVENTOS_LANCAMENTO, ExecutorEcidade, type ResultadoEcidade } from "./ecidade/executor.ts";
import { erroSeguro, type Log } from "./log.ts";
import { type Envelope, montarRetorno } from "./retornos.ts";
import { FabricaSei } from "./sei/executor.ts";
import { PACOTE_ECIDADE_MAIOR, VERSAO_AGENTE } from "./versao.ts";

/** Só testes: queda simulada do processo (propaga para fora do ciclo sem gravar nada). */
export class QuedaSimulada extends Error {
  constructor(m = "queda simulada") {
    super(m);
    this.name = "QuedaSimulada";
  }
}

export interface GanchosAgente extends GanchosConexao {
  /** depois de o executor terminar (e-Cidade: COMMIT feito) e ANTES de gravar o resultado no diário */
  aposExecutar?: (uuid: string, evento: string) => Promise<void> | void;
  /** SEI: depois do ack ENTREGUE e de marcar EXECUTANDO, antes de chamar o SEI */
  antesDeExecutarSei?: (uuid: string, evento: string) => Promise<void> | void;
}

export interface OpcoesAgente {
  cfg: ConfigAgente;
  segredos: SegredosAgente;
  log: Log;
  diario: Diario;
  fetchDfp?: typeof fetch;
  fetchSei?: typeof fetch;
  /** relógio local em ms (testes: relógio adiantado — F13) */
  agora?: () => number;
  ganchos?: GanchosAgente;
  /** só testes: conexão ao e-Cidade substituta (dublê) */
  fabricaConexao?: (o: OpcoesConexao) => ConexaoEcidade;
}

export interface ResumoCiclo {
  conector: string;
  sistema: "ECIDADE" | "SEI";
  puxados: number;
  executados: number;
  retornos: number;
  adiados: number;
  recusados: number;
  pausado: boolean;
  erros: string[];
  /** falha ao falar com o DFP (o laço recua) */
  falhaDfp: string | null;
  ecidadeInacessivel?: boolean;
}

const MAX_ACK = 100;

/** `tentativa` do envelope (número da entrega no DFP): vai em todo ack. Envelope sem ela está fora do contrato (o DFP sempre envia). */
export function tentativaDe(env: Record<string, unknown> | null | undefined): number {
  const t = env?.tentativa;
  return typeof t === "number" && Number.isInteger(t) && t >= 0 ? t : 0;
}

/**
 * O resultado do ack autoriza executar o evento? Só ENTREGUE (esta entrega confirmada agora). JA_REGISTRADO (a mesma entrega já
 * estava confirmada — resposta perdida) autoriza o e-Cidade, que é idempotente pela chave; escrita no SEI NUNCA executa com ele:
 * não há como saber se outra execução já gravou (DEFEITO-J-3). IGNORADO / NAO_ENCONTRADO / INVALIDO / sem resposta: não executa.
 */
export function ackAutorizaExecucao(resultado: string | undefined, e: { sistema: string; evento: string }): boolean {
  if (resultado === "ENTREGUE") return true;
  return resultado === "JA_REGISTRADO" && !(e.sistema === "SEI" && ehEscrita(e.evento));
}

function jitter(ms: number): number {
  return Math.round(ms * (0.8 + Math.random() * 0.4));
}

/** caminhos e mensagens do esquema que o DFP recusou (sem valores: o validador só cita o caminho e a regra) */
function detalhesContrato(ed: ErroDfp | null): string | undefined {
  const d = ed?.extra.detalhes;
  if (!Array.isArray(d)) return undefined;
  return d.slice(0, 5).map((x) => `${(x as Record<string, unknown>)?.caminho ?? "?"}: ${(x as Record<string, unknown>)?.mensagem ?? "?"}`).join("; ").slice(
    0,
    300,
  );
}

function iguais(a: unknown, b: unknown): boolean {
  const ord = (v: unknown): unknown =>
    v && typeof v === "object" && !Array.isArray(v)
      ? Object.fromEntries(Object.keys(v as Record<string, unknown>).sort().map((k) => [k, ord((v as Record<string, unknown>)[k])]))
      : v;
  return JSON.stringify(ord(a)) === JSON.stringify(ord(b));
}

interface EstadoFingerprints {
  base: Record<string, string> | null;
  /** retorno do diagnóstico que avisa a mudança (enquanto não chegar ao DFP, os lançamentos ficam suspensos) */
  pendente_ru: string | null;
  candidato: Record<string, string> | null;
  /** o próprio pacote acusou FINGERPRINT_DIVERGENTE (ecidade.fingerprints_aprovados no config.toml) */
  divergente_pacote: boolean;
}

export class Agente {
  cfg: ConfigAgente;
  segredos: SegredosAgente;
  readonly log: Log;
  readonly diario: Diario;
  dfpEc: ClienteDfp | null = null;
  dfpSei: ClienteDfp | null = null;
  conexao: ConexaoEcidade | null = null;
  executorEc: ExecutorEcidade | null = null;
  fabricaSei: FabricaSei | null = null;
  private parado = false;
  private acordar: (() => void) | null = null;
  private versaoPacote: string | null = null;
  private versaoConferidaEm = 0;
  private ec = { ultimaVarredura: 0, inacessivelDesde: null as number | null, avisoInacessivelEm: 0, avisouInacessivel: false, fpConferidoEm: 0 };
  readonly contadores = { processados: 0, rejeitados: 0, erros: 0, tempo_total_ms: 0 };

  constructor(private readonly o: OpcoesAgente) {
    this.cfg = o.cfg;
    this.segredos = o.segredos;
    this.log = o.log;
    this.diario = o.diario;
    this.montar();
  }

  agora(): number {
    return this.o.agora ? this.o.agora() : Date.now();
  }

  private montar(): void {
    const c = this.cfg;
    if (c.ecidade.ativo) {
      const log = this.log.filho({ conector: c.ecidade.conector, sistema: "ECIDADE" });
      this.dfpEc = new ClienteDfp({
        url: c.dfp.url,
        conector: c.ecidade.conector,
        segredo: () => this.segredos.dfp_segredo_ecidade,
        tempoLimiteMs: c.dfp.tempo_limite_s * 1000,
        permitirHttp: c.dfp.permitir_http,
        agora: this.o.agora,
        fetch: this.o.fetchDfp,
        log,
      });
      const oc: OpcoesConexao = { cfg: c.ecidade, senha: this.segredos.ecidade_senha, log, ganchos: this.o.ganchos };
      this.conexao = this.o.fabricaConexao ? this.o.fabricaConexao(oc) : new ConexaoEcidade(oc);
      this.executorEc = new ExecutorEcidade({
        conector: c.ecidade.conector,
        cfg: c.ecidade,
        conexao: this.conexao,
        log,
        extrasDiagnostico: () => this.extrasDiagnostico(),
      });
    }
    if (c.sei.ativo) {
      const log = this.log.filho({ conector: c.sei.conector, sistema: "SEI" });
      this.dfpSei = new ClienteDfp({
        url: c.dfp.url,
        conector: c.sei.conector,
        segredo: () => this.segredos.dfp_segredo_sei,
        tempoLimiteMs: c.dfp.tempo_limite_s * 1000,
        permitirHttp: c.dfp.permitir_http,
        agora: this.o.agora,
        fetch: this.o.fetchDfp,
        log,
      });
      this.fabricaSei = new FabricaSei({
        cfg: c.sei,
        dfpCfg: c.dfp,
        chaveAcesso: () => this.segredos.sei_chave_acesso,
        dfp: this.dfpSei,
        log,
        fetch: this.o.fetchSei,
        wsdlEsperado: () => this.diario.estado<string>(`sei_wsdl_sha256:${c.sei.conector}`) ?? null,
      });
    }
  }

  /** recarga da configuração e dos segredos (SIGHUP): rotação do segredo do conector sem reiniciar */
  async recarregar(cfg: ConfigAgente, segredos: SegredosAgente): Promise<void> {
    // a conexão antiga é fechada (o papel dfp_agente tem limite de 3 conexões: nada pode ficar pendurado)
    await this.conexao?.encerrar();
    this.cfg = cfg;
    this.segredos = segredos;
    this.montar();
    this.log.info("configuração recarregada", { origem: "SIGHUP" });
  }

  private extrasDiagnostico(): Record<string, unknown> {
    const d = this.dfpEc?.desvio ?? this.dfpSei?.desvio ?? null;
    const n = this.contadores.processados;
    return {
      versao_agente: VERSAO_AGENTE,
      dry_run_agente: this.cfg.ecidade.dry_run,
      desvio_relogio_s: d ? d.s : null,
      contadores: {
        processados: n,
        rejeitados: this.contadores.rejeitados,
        erros: this.contadores.erros,
        tempo_medio_ms: n ? Math.round(this.contadores.tempo_total_ms / n) : 0,
        pedidos_dfp: (this.dfpEc?.contadores.pedidos ?? 0) + (this.dfpSei?.contadores.pedidos ?? 0),
        respostas_rejeitadas: (this.dfpEc?.contadores.respostas_rejeitadas ?? 0) + (this.dfpSei?.contadores.respostas_rejeitadas ?? 0),
      },
      diario: this.diario.resumo(),
    };
  }

  private resumo(sistema: "ECIDADE" | "SEI", conector: string): ResumoCiclo {
    return { conector, sistema, puxados: 0, executados: 0, retornos: 0, adiados: 0, recusados: 0, pausado: false, erros: [], falhaDfp: null };
  }

  private falhaDfp(r: ResumoCiclo, e: unknown, log: Log, etapa: string): void {
    const ed = e instanceof ErroDfp ? e : null;
    r.falhaDfp = ed ? `${ed.status} ${ed.codigo}` : erroSeguro(e);
    if (ed?.codigo === "FORA_DA_JANELA") {
      // CRITICA E18: o DFP recusou o carimbo; o desvio vem do agora_servidor do 401 (não assinado: só para alerta)
      log.erro("relógio do servidor do agente fora da janela do DFP: acerte o NTP", {
        codigo: "RELOGIO_DESSINCRONIZADO",
        desvio_s: ed.extra.desvio_s,
        etapa_ok: false,
        operacao: etapa,
      });
    } else if (ed && (ed.status === 401 || ed.status === 403)) {
      log.erro("o DFP recusou o conector", { http: ed.status, codigo: ed.codigo, operacao: etapa });
    } else {
      log.aviso("falha ao falar com o DFP", {
        http: ed?.status,
        codigo: ed?.codigo,
        erro: ed ? undefined : erroSeguro(e),
        operacao: etapa,
        motivo: detalhesContrato(ed),
      });
    }
  }

  // ================================================================================================ retornos
  /** confere o retorno contra o contrato; se estiver fora, troca por um retorno seguro (nunca manda algo que o DFP recusaria) */
  private async conferirRetornos(sistema: "ECIDADE" | "SEI", env: Envelope, retornos: EnvelopeRetorno[], log: Log): Promise<EnvelopeRetorno[]> {
    const out: EnvelopeRetorno[] = [];
    for (const [i, ret] of retornos.entries()) {
      try {
        validarRetorno(sistema, ret);
        out.push(ret);
      } catch (e) {
        const msg = String((e as Error).message).slice(0, 300);
        log.erro("retorno fora do contrato v2: substituído", {
          evento_uuid: env.evento_uuid,
          evento: ret.evento,
          codigo: "RETORNO_FORA_DO_CONTRATO",
          erro: msg,
        });
        if (sistema === "ECIDADE") {
          const rej = await this.executorEc!.rejeicao(
            env,
            "ERRO_INTERNO",
            `o agente recebeu do e-Cidade uma resposta fora do contrato v2 (${ret.evento}): ${msg}`,
            false,
          );
          if (rej.tipo === "RETORNOS") out.push(...rej.retornos);
        } else {
          // escrita no SEI que pode ter sido feita: incerta (o DFP reconcilia); leitura: rejeitada como infraestrutura
          const escrita = ehEscrita(env.evento);
          out.push(
            await montarRetorno({
              conector: this.cfg.sei.conector,
              origem: env,
              indice: 900 + i,
              evento: escrita ? "sei.operacao_incerta" : "sei.operacao_rejeitada",
              dados: escrita
                ? {
                  operacao: env.evento,
                  enviado_em: new Date(this.agora()).toISOString(),
                  mensagem: `resposta do executor fora do contrato: ${msg}`.slice(0, 500),
                  tentativa_reconciliacao: false,
                }
                : {
                  operacao: env.evento,
                  classe: "INFRA",
                  codigo: "ERRO_INTERNO",
                  definitivo: false,
                  mensagem: `resposta do executor fora do contrato: ${msg}`.slice(0, 500),
                },
            }),
          );
        }
      }
    }
    return out;
  }

  /** entrega os retornos pendentes de um conector (para no primeiro erro de rede/5xx: o laço recua) */
  private async enviarRetornos(conector: string, dfp: ClienteDfp, r: ResumoCiclo, log: Log): Promise<boolean> {
    const agora = this.agora();
    for (const rt of this.diario.retornosPendentes(conector)) {
      if (rt.proxima_em && rt.proxima_em > agora) continue;
      const corpo = await this.diario.corpoRetorno(rt.ru);
      if (!corpo) {
        await this.diario.marcarRetorno(rt.ru, { bloqueado: "cifra ilegível (chave do diário trocada?)" });
        log.erro("retorno ilegível no diário: descartado", { evento_uuid: rt.origem ?? undefined, evento: rt.evento, codigo: "DIARIO_ILEGIVEL" });
        continue;
      }
      try {
        const resp = await dfp.retorno(corpo);
        await this.diario.marcarRetorno(rt.ru, { entregue: true, resultado: resp.resultado });
        r.retornos++;
        await this.aposEntregarRetorno(rt.ru, corpo);
        const nivel = resp.resultado === "REJEITADO" || resp.resultado === "PENDENCIA" ? "aviso" : "info";
        // REJEITADO/PENDENCIA: o DFP guardou o retorno (reaplicável) — não reenviar
        log.registrar(nivel, "retorno entregue ao DFP", { evento_uuid: rt.origem ?? undefined, evento: rt.evento, resultado: resp.resultado });
      } catch (e) {
        const ed = e instanceof ErroDfp ? e : null;
        if (ed && ed.extra.autenticada === true && (ed.status === 400 || ed.status === 413 || (ed.status === 403 && ed.codigo === "PROIBIDO"))) {
          // fora do contrato / grande demais / documento de outro município (F9): repetir igual não resolve.
          // Só vale com a resposta ASSINADA pelo DFP (E18): um 400/403/413 de proxy, WAF ou gateway no caminho não pode
          // fazer o agente desistir do retorno de uma operação já feita no e-Cidade ou no SEI — sem assinatura, recua e repete.
          await this.diario.marcarRetorno(rt.ru, { bloqueado: `${ed.status} ${ed.codigo}` });
          log.erro("retorno recusado pelo DFP: não será reenviado", {
            evento_uuid: rt.origem ?? undefined,
            evento: rt.evento,
            http: ed.status,
            codigo: ed.codigo,
            motivo: detalhesContrato(ed),
          });
          continue;
        }
        if (ed && ed.extra.autenticada !== true && (ed.status === 400 || ed.status === 413 || ed.status === 403)) {
          log.erro("recusa do retorno sem a assinatura do DFP (proxy ou gateway no caminho?): o retorno continua pendente e será reenviado", {
            evento_uuid: rt.origem ?? undefined,
            evento: rt.evento,
            http: ed.status,
            codigo: "RESPOSTA_NAO_ASSINADA",
          });
        }
        const espera = jitter(Math.min(300_000, 5_000 * 2 ** Math.min(rt.tentativas, 6)));
        await this.diario.marcarRetorno(rt.ru, { proxima_em: this.agora() + espera });
        this.falhaDfp(r, e, log, "retorno");
        return false;
      }
    }
    return true;
  }

  // ================================================================================================ e-Cidade
  private get logEc(): Log {
    return this.log.filho({ conector: this.cfg.ecidade.conector, sistema: "ECIDADE" });
  }

  private fp(): EstadoFingerprints {
    return this.diario.estado<EstadoFingerprints>(`ec_fp:${this.cfg.ecidade.conector}`) ??
      { base: null, pendente_ru: null, candidato: null, divergente_pacote: false };
  }

  /** lançamentos suspensos: funções oficiais do e-Cidade mudaram e o DFP ainda não soube (§6.7, §6.10) */
  escritaSuspensa(): boolean {
    const f = this.fp();
    return f.divergente_pacote || f.pendente_ru !== null;
  }

  private async aposEntregarRetorno(ru: string, corpo: Record<string, unknown>): Promise<void> {
    if (this.cfg.ecidade.ativo && corpo.evento === "ecidade.diagnostico") {
      const f = this.fp();
      if (f.pendente_ru === ru) {
        await this.diario.definirEstado(`ec_fp:${this.cfg.ecidade.conector}`, { ...f, base: f.candidato, pendente_ru: null, candidato: null });
        this.logEc.info("mudança das funções do e-Cidade comunicada ao DFP: lançamentos retomados (o DFP bloqueia até a aprovação)", {
          codigo: "FINGERPRINT_DIVERGENTE",
        });
      }
    }
    if (this.cfg.sei.ativo && corpo.evento === "sei.descoberta") {
      const d = (corpo.dados ?? {}) as Record<string, unknown>;
      if (d.contrato_ok === true && typeof d.wsdl_sha256 === "string" && /^[0-9a-f]{64}$/.test(d.wsdl_sha256) && d.nao_solicitada !== true) {
        await this.diario.definirEstado(`sei_wsdl_sha256:${this.cfg.sei.conector}`, d.wsdl_sha256);
      }
    }
  }

  /** registra um diagnóstico (pedido ou espontâneo) e acompanha as impressões digitais */
  private async registrarDiagnostico(retornos: EnvelopeRetorno[]): Promise<void> {
    const ret = retornos.find((x) => x.evento === "ecidade.diagnostico");
    if (!ret) return;
    const d = ret.dados as Record<string, unknown>;
    const atual = d.fingerprints && typeof d.fingerprints === "object" ? d.fingerprints as Record<string, string> : null;
    const f = this.fp();
    const falhas = Array.isArray(d.falhas) ? d.falhas.map((x) => typeof x === "string" ? x : String((x as Record<string, unknown>)?.codigo ?? "")) : [];
    const novo: EstadoFingerprints = { ...f, divergente_pacote: falhas.includes("FINGERPRINT_DIVERGENTE") };
    if (atual) {
      if (!f.base) novo.base = atual;
      else if (!iguais(f.base, atual)) {
        const mudou = Object.keys({ ...f.base, ...atual }).filter((k) => f.base![k] !== atual[k]);
        d.avisos = [...(Array.isArray(d.avisos) ? d.avisos : []), { codigo: "FINGERPRINT_ALTERADO", funcoes: mudou.slice(0, 50) }];
        novo.pendente_ru = ret.evento_uuid;
        novo.candidato = atual;
        this.logEc.erro("funções oficiais do e-Cidade mudaram desde o último diagnóstico: lançamentos suspensos até o DFP saber", {
          codigo: "FINGERPRINT_DIVERGENTE",
          quantidade: mudou.length,
        });
      }
    }
    if (!iguais(novo, f)) await this.diario.definirEstado(`ec_fp:${this.cfg.ecidade.conector}`, novo);
    await this.diario.definirEstado(`ec_ultimo_diagnostico:${this.cfg.ecidade.conector}`, this.agora());
  }

  /** conexão + versão do pacote (major igual ao do agente) */
  private async conferirEcidade(log: Log): Promise<{ ok: boolean; falha?: string }> {
    if (!(await this.conexao!.saudavel())) return { ok: false, falha: "ECIDADE_INACESSIVEL" };
    if (!this.versaoPacote || this.agora() - this.versaoConferidaEm > 3_600_000) {
      try {
        this.versaoPacote = await this.conexao!.versao();
        this.versaoConferidaEm = this.agora();
      } catch (e) {
        log.erro("pacote dfp_integracao não encontrado no e-Cidade (instale agente/sql/dfp_integracao_ecidade.sql)", {
          codigo: "PACOTE_AUSENTE",
          erro: this.conexao!.descreverErro(e),
        });
        this.versaoPacote = null;
        return { ok: false, falha: "PACOTE_AUSENTE" };
      }
    }
    const maior = Number(String(this.versaoPacote).split(".")[0]);
    if (maior !== PACOTE_ECIDADE_MAIOR) {
      log.erro("versão do pacote dfp_integracao incompatível com o agente", {
        codigo: "PACOTE_INCOMPATIVEL",
        versao_pacote: this.versaoPacote,
        versao: VERSAO_AGENTE,
      });
      return { ok: false, falha: "PACOTE_INCOMPATIVEL" };
    }
    return { ok: true };
  }

  /** e-Cidade fora (ou pacote ausente): não puxa eventos; depois de N min avisa o DFP com um diagnóstico com falha (bloqueia o lançamento) */
  private async ecidadeIndisponivel(falha: string, r: ResumoCiclo, log: Log): Promise<void> {
    const agora = this.agora();
    this.ec.inacessivelDesde ??= agora;
    r.ecidadeInacessivel = true;
    const limite = this.cfg.ecidade.inacessivel_aviso_min * 60_000;
    if (agora - this.ec.inacessivelDesde >= limite && agora - this.ec.avisoInacessivelEm >= 3_600_000) {
      const ret = await montarRetorno({
        conector: this.cfg.ecidade.conector,
        origem: null,
        indice: `inacessivel:${agora}`,
        evento: "ecidade.diagnostico",
        dados: {
          ok: false,
          falhas: [falha],
          avisos: [`e-Cidade indisponível para o agente desde ${new Date(this.ec.inacessivelDesde).toISOString()}`],
          versao_pacote: this.versaoPacote,
          ...this.extrasDiagnostico(),
        },
        agora: new Date(agora),
      });
      await this.diario.registrarRetornos(null, this.cfg.ecidade.conector, [ret]);
      this.ec.avisoInacessivelEm = agora;
      this.ec.avisouInacessivel = true;
      log.erro("e-Cidade indisponível: DFP avisado por diagnóstico", { codigo: falha });
      await this.enviarRetornos(this.cfg.ecidade.conector, this.dfpEc!, r, log);
    }
  }

  private async diagnosticoEspontaneo(r: ResumoCiclo, log: Log, motivo: string): Promise<void> {
    try {
      const dados = await this.executorEc!.diagnosticoDados();
      this.ec.fpConferidoEm = this.agora();
      const ret = await montarRetorno({
        conector: this.cfg.ecidade.conector,
        origem: null,
        indice: `diagnostico:${this.agora()}`,
        evento: "ecidade.diagnostico",
        dados,
        agora: new Date(this.agora()),
      });
      await this.registrarDiagnostico([ret]);
      const [c] = await this.conferirRetornos("ECIDADE", { evento_uuid: ret.evento_uuid, evento: "ecidade.diagnostico_solicitado" } as Envelope, [ret], log);
      await this.diario.registrarRetornos(null, this.cfg.ecidade.conector, [c]);
      log.info("diagnóstico enviado ao DFP", { motivo, ok: dados.ok === true });
    } catch (e) {
      log.aviso("diagnóstico espontâneo falhou", { erro: this.conexao!.descreverErro(e) });
      r.erros.push("diagnóstico");
    }
  }

  /** executa (ou reexecuta, depois de queda — idempotente) um evento e-Cidade já confirmado */
  private async processarEcidade(e: EventoDiario, r: ResumoCiclo, log: Log): Promise<void> {
    const env = await this.diario.envelope(e.uuid) as Envelope | null;
    if (!env) {
      // payload ilegível (chave do diário trocada): o DFP reentrega pelo prazo do ENTREGUE (E11) e o agente reabre
      await this.diario.marcarAck([{ uuid: e.uuid, ack: e.ack ?? "ENTREGUE", fase: "DESCARTADO", codigo: "DIARIO_ILEGIVEL" }]);
      log.erro("evento ilegível no diário: aguardando reentrega do DFP", { evento_uuid: e.uuid, evento: e.evento, codigo: "DIARIO_ILEGIVEL" });
      return;
    }
    if (EVENTOS_LANCAMENTO.has(e.evento) && this.escritaSuspensa()) {
      await this.diario.marcar(e.uuid, { fase: "AGUARDANDO", proxima_em: this.agora() + 3_600_000, codigo: "FINGERPRINT_DIVERGENTE" });
      r.adiados++;
      return;
    }
    const t0 = this.agora();
    await this.diario.marcar(e.uuid, { fase: "EXECUTANDO", executando_em: t0, tentativas: e.tentativas + 1 });
    let res: ResultadoEcidade = await this.executorEc!.executar(env);
    await this.o.ganchos?.aposExecutar?.(e.uuid, e.evento);
    r.executados++;
    if (res.tipo === "REPETIR") {
      const primeira = e.primeira_falha_em ?? t0;
      const janela = this.cfg.ecidade.retentativa_max_h * 3_600_000;
      if (this.agora() - primeira < janela) {
        const base = Math.max((res.espera_s ?? 0) * 1000, Math.min(900_000, 30_000 * 2 ** Math.min(e.tentativas, 5)));
        const proxima = this.agora() + jitter(base);
        await this.diario.marcar(e.uuid, { fase: "AGUARDANDO", primeira_falha_em: primeira, proxima_em: proxima, codigo: res.codigo });
        this.contadores.erros++;
        log.aviso("evento adiado no agente (nova tentativa local)", {
          evento_uuid: e.uuid,
          evento: e.evento,
          entidade: e.entidade,
          codigo: res.codigo,
          sqlstate: res.sqlstate,
          tentativas: e.tentativas + 1,
          proxima_em: new Date(proxima).toISOString(),
        });
        r.adiados++;
        return;
      }
      // janela esgotada: devolve ao DFP a rejeição NÃO definitiva (pendência; "Reenviar" depois de corrigir)
      res = await this.executorEc!.rejeicao(env, res.codigo, `${res.mensagem} — o agente tentou por ${this.cfg.ecidade.retentativa_max_h} h`, false);
    }
    const retornos = await this.conferirRetornos("ECIDADE", env, res.tipo === "RETORNOS" ? res.retornos : [], log);
    if (env.evento === "ecidade.diagnostico_solicitado") await this.registrarDiagnostico(retornos);
    await this.diario.registrarRetornos(e.uuid, this.cfg.ecidade.conector, retornos, "EXECUTADO", {
      codigo: res.tipo === "RETORNOS" ? res.codigo ?? null : null,
      proxima_em: null,
    });
    const dur = this.agora() - t0;
    this.contadores.processados++;
    this.contadores.tempo_total_ms += dur;
    if (res.tipo === "RETORNOS" && res.codigo) this.contadores.rejeitados++;
    log.info("evento executado no e-Cidade", {
      evento_uuid: e.uuid,
      evento: e.evento,
      entidade: e.entidade,
      sequencia: e.sequencia,
      duracao_ms: dur,
      resultado: res.tipo === "RETORNOS" ? res.resumo : "",
      codigo: res.tipo === "RETORNOS" ? res.codigo : undefined,
      simulado: res.tipo === "RETORNOS" ? res.simulado : undefined,
      ja_existia: res.tipo === "RETORNOS" ? res.ja_existia : undefined,
    });
  }

  /**
   * Antes de confirmar lançamentos (auto.definitivo / cancelamento), confere as impressões digitais das funções oficiais do
   * e-Cidade (fc_diagnostico, ~50-100 ms) se a última conferência tiver mais de 10 min. Mudou → manda o diagnóstico ao DFP e
   * suspende os lançamentos até ele chegar (§6.7, §6.10): uma atualização do e-Cidade não lança nada com funções não homologadas.
   */
  private async conferirFingerprints(r: ResumoCiclo, log: Log): Promise<void> {
    if (this.agora() - this.ec.fpConferidoEm < 600_000) return;
    try {
      const dados = await this.executorEc!.diagnosticoDados();
      this.ec.fpConferidoEm = this.agora();
      const atual = dados.fingerprints && typeof dados.fingerprints === "object" ? dados.fingerprints as Record<string, string> : null;
      const f = this.fp();
      const divergentePacote = Array.isArray(dados.falhas) &&
        dados.falhas.some((x) => (typeof x === "string" ? x : (x as Record<string, unknown>)?.codigo) === "FINGERPRINT_DIVERGENTE");
      if ((atual && f.base && !iguais(atual, f.base) && f.pendente_ru === null) || divergentePacote !== f.divergente_pacote) {
        const ret = await montarRetorno({
          conector: this.cfg.ecidade.conector,
          origem: null,
          indice: `fingerprints:${this.agora()}`,
          evento: "ecidade.diagnostico",
          dados,
          agora: new Date(this.agora()),
        });
        await this.registrarDiagnostico([ret]);
        const [c] = await this.conferirRetornos("ECIDADE", { evento_uuid: ret.evento_uuid, evento: "ecidade.diagnostico_solicitado" } as Envelope, [ret], log);
        await this.diario.registrarRetornos(null, this.cfg.ecidade.conector, [c]);
      }
    } catch (e) {
      log.aviso("conferência das funções do e-Cidade falhou: lançamentos adiados por precaução", { erro: this.conexao!.descreverErro(e) });
      r.erros.push("fingerprints");
      throw e;
    }
  }

  /** varredura de situação: grava os retornos no diário ANTES do COMMIT no e-Cidade (nenhuma mudança se perde) */
  private async varredura(r: ResumoCiclo, log: Log): Promise<void> {
    const conector = this.cfg.ecidade.conector;
    let n = 0;
    try {
      await this.conexao!.varrer(this.cfg.ecidade.varredura_limite, async (linhas) => {
        const rets: EnvelopeRetorno[] = [];
        for (const l of linhas) {
          if (typeof l.documento_id !== "string" || !l.dados || typeof l.evento !== "string") continue;
          const chave = typeof l.chave_idempotencia === "string" ? l.chave_idempotencia : null;
          const ret = await montarRetorno({
            conector,
            origem: null,
            indice: `varredura:${chave ?? `${l.documento_id}:${l.versao_externa}`}`,
            evento: l.evento,
            dados: l.dados as Record<string, unknown>,
            entidadeId: l.documento_id,
            chave,
            versaoExterna: typeof l.versao_externa === "number" ? l.versao_externa : null,
            agora: new Date(this.agora()),
          });
          rets.push(ret);
        }
        const ok = await this.conferirRetornos(
          "ECIDADE",
          { evento_uuid: "00000000-0000-4000-8000-000000000000", evento: "ecidade.situacao_solicitada" } as Envelope,
          rets,
          log,
        );
        await this.diario.registrarRetornos(null, conector, ok.filter((x) => x.evento === "ecidade.situacao_atualizada"));
        n = ok.length;
      });
      this.ec.ultimaVarredura = this.agora();
      if (n) log.info("varredura de situação: mudanças encontradas", { quantidade: n });
    } catch (e) {
      log.aviso("varredura de situação falhou (repete no próximo ciclo)", { erro: this.conexao!.descreverErro(e) });
      r.erros.push("varredura");
    }
  }

  /** um ciclo do conector e-Cidade */
  async cicloEcidade(): Promise<ResumoCiclo> {
    const c = this.cfg.ecidade;
    const dfp = this.dfpEc!;
    const log = this.logEc;
    const r = this.resumo("ECIDADE", c.conector);
    // 1. retornos pendentes (o DFP só libera o próximo evento do documento depois do retorno do anterior)
    if (!(await this.enviarRetornos(c.conector, dfp, r, log))) return r;
    // 2. e-Cidade e pacote
    const saude = await this.conferirEcidade(log);
    if (!saude.ok) {
      await this.ecidadeIndisponivel(saude.falha!, r, log);
      return r;
    }
    if (this.ec.inacessivelDesde !== null) {
      log.info("e-Cidade acessível de novo", { codigo: "ECIDADE_DISPONIVEL" });
      const avisou = this.ec.avisouInacessivel;
      this.ec = { ...this.ec, inacessivelDesde: null, avisouInacessivel: false, avisoInacessivelEm: 0 };
      if (avisou) await this.diagnosticoEspontaneo(r, log, "e-Cidade disponível de novo");
    }
    // 3. eventos do diário: confirmados e não executados, interrompidos por queda (EXECUTANDO), novas tentativas vencidas
    const vivos = this.diario.vivos(c.conector);
    const naoConfirmados = vivos.filter((e) => e.fase === "RECEBIDO" && e.ack !== "ENTREGUE");
    if (naoConfirmados.length) await this.confirmar(dfp, naoConfirmados.map((e) => ({ e, ack: "ENTREGUE" as const })), r, log);
    for (const e of this.diario.vivos(c.conector)) {
      if (this.parado) break;
      if (e.fase === "EXECUTADO" || (e.fase === "RECEBIDO" && e.ack !== "ENTREGUE")) continue;
      if (e.fase === "AGUARDANDO" && (e.proxima_em ?? 0) > this.agora()) continue;
      if (e.fase === "EXECUTANDO") {
        log.aviso("retomando evento interrompido (reexecução idempotente no e-Cidade)", { evento_uuid: e.uuid, evento: e.evento, entidade: e.entidade });
      }
      await this.processarEcidade(e, r, log);
    }
    // 4. pull
    if (!this.parado) {
      let p;
      try {
        p = await dfp.pull(this.cfg.dfp.limite_pull, { versao: VERSAO_AGENTE, pacote_ecidade: this.versaoPacote ?? undefined });
      } catch (e) {
        this.falhaDfp(r, e, log, "pull");
        return r;
      }
      r.pausado = p.pausado;
      if (p.pausado) log.aviso("conector pausado no DFP", { motivo: p.motivo_pausa ?? "" });
      r.puxados = p.eventos.length;
      const validos: Envelope[] = [];
      const recusas: ItemAckAgente[] = [];
      for (const env of p.eventos) {
        const inv = this.executorEc!.validar(env);
        if (inv) {
          if (typeof env.evento_uuid === "string") {
            recusas.push({
              evento_uuid: env.evento_uuid,
              tentativa: tentativaDe(env),
              status: "REJEITADO",
              codigo: inv.codigo,
              motivo: inv.motivo.slice(0, 500),
            });
          }
          log.erro("evento recusado (fora do contrato do agente)", {
            evento_uuid: env.evento_uuid,
            evento: env.evento,
            codigo: inv.codigo,
            motivo: inv.motivo,
          });
          continue;
        }
        validos.push(env as Envelope);
      }
      // e-Cidade é idempotente pela chave: evento já concluído e reentregue (ex.: prazo do ENTREGUE vencido — E11) é reexecutado
      const reg = await this.diario.registrarEventos(validos.map((env) => ({ envelope: env, conector: c.conector, sistema: "ECIDADE" as const })), () => true);
      let fpFalhou = false;
      if (validos.some((env) => EVENTOS_LANCAMENTO.has(env.evento))) {
        try {
          await this.conferirFingerprints(r, log);
        } catch {
          fpFalhou = true;
        }
      }
      const acks: { e: EventoDiario; ack: "ENTREGUE" | "ADIAR"; codigo?: string; motivo?: string; segundos?: number }[] = [];
      for (const env of validos) {
        const e = this.diario.obter(env.evento_uuid)!;
        if (reg.get(env.evento_uuid) !== "EXISTENTE" && EVENTOS_LANCAMENTO.has(env.evento) && fpFalhou) {
          acks.push({ e, ack: "ADIAR", codigo: "ECIDADE_INDISPONIVEL", motivo: "não foi possível conferir as funções do e-Cidade", segundos: 300 });
        } else if (reg.get(env.evento_uuid) !== "EXISTENTE" && EVENTOS_LANCAMENTO.has(env.evento) && this.escritaSuspensa()) {
          acks.push({
            e,
            ack: "ADIAR",
            codigo: "FINGERPRINT_DIVERGENTE",
            motivo: "funções oficiais do e-Cidade mudaram: aprove as novas impressões digitais no DFP",
            segundos: 3600,
          });
        } else acks.push({ e, ack: "ENTREGUE" });
      }
      await this.confirmar(dfp, acks, r, log, recusas);
      // 5. execução, em ordem de chegada (o DFP entrega no máximo um evento por documento, na sequência)
      for (const env of validos) {
        if (this.parado) break;
        const e = this.diario.obter(env.evento_uuid);
        if (!e || e.ack !== "ENTREGUE" || (e.fase !== "RECEBIDO" && e.fase !== "EXECUTANDO")) continue;
        await this.processarEcidade(e, r, log);
      }
    }
    // 6. diagnóstico na primeira vez / a cada diagnostico_h (depois do pull: o desvio de relógio já foi medido numa resposta
    //    assinada). As impressões digitais das funções oficiais são conferidas aqui (§6.7).
    const ultDiag = this.diario.estado<number>(`ec_ultimo_diagnostico:${c.conector}`) ?? 0;
    if (!this.parado && this.agora() - ultDiag >= c.diagnostico_h * 3_600_000) await this.diagnosticoEspontaneo(r, log, "periódico");
    // 7. retornos
    await this.enviarRetornos(c.conector, dfp, r, log);
    // 8. varredura periódica
    if (!this.parado && c.varredura_min > 0 && this.agora() - this.ec.ultimaVarredura >= c.varredura_min * 60_000) {
      await this.varredura(r, log);
      await this.enviarRetornos(c.conector, dfp, r, log);
    }
    await this.diario.manutencao();
    return r;
  }

  /** ack em lotes de até 100; só marca no diário o que o DFP confirmou */
  private async confirmar(
    dfp: ClienteDfp,
    itens: { e: EventoDiario; ack: "ENTREGUE" | "ADIAR" | "REJEITADO"; codigo?: string; motivo?: string; segundos?: number }[],
    r: ResumoCiclo,
    log: Log,
    recusas: ItemAckAgente[] = [],
  ): Promise<boolean> {
    const doDiario = new Map(itens.map((i) => [i.e.uuid, i.e]));
    const todos: ItemAckAgente[] = [
      ...recusas,
      ...itens.map((i) => {
        // a tentativa é a da entrega que este agente recebeu (o diário a atualiza a cada reentrega do mesmo evento)
        const a: ItemAckAgente = { evento_uuid: i.e.uuid, tentativa: i.e.tentativa_dfp, status: i.ack };
        if (i.codigo) a.codigo = i.codigo;
        if (i.motivo) a.motivo = i.motivo.slice(0, 500);
        if (i.ack === "ADIAR") a.adiar_segundos = Math.max(30, Math.min(86_400, i.segundos ?? 300));
        return a;
      }),
    ];
    for (let k = 0; k < todos.length; k += MAX_ACK) {
      const lote = todos.slice(k, k + MAX_ACK);
      let resp;
      try {
        resp = await dfp.ack(lote);
      } catch (e) {
        this.falhaDfp(r, e, log, "ack");
        return false;
      }
      const res = new Map(resp.itens.map((x) => [x.evento_uuid, x.resultado]));
      const cods = new Map(resp.itens.map((x) => [x.evento_uuid, x.codigo]));
      const marcas: Parameters<Diario["marcarAck"]>[0] = [];
      for (const a of lote) {
        const resultado = res.get(a.evento_uuid);
        const ev = doDiario.get(a.evento_uuid);
        if (a.status === "REJEITADO") {
          r.recusados++;
          if (this.diario.obter(a.evento_uuid)) marcas.push({ uuid: a.evento_uuid, ack: "REJEITADO", fase: "DESCARTADO", codigo: a.codigo ?? null });
        } else if (a.status === "ADIAR") {
          r.adiados++;
          marcas.push({ uuid: a.evento_uuid, ack: "ADIAR", fase: "DESCARTADO", codigo: a.codigo ?? null });
        } else if (ackAutorizaExecucao(resultado, ev ?? { sistema: "SEI", evento: "sei.documento_registrar" })) {
          marcas.push({ uuid: a.evento_uuid, ack: "ENTREGUE" });
        } else {
          // NAO_ENCONTRADO/IGNORADO/INVALIDO: a reserva venceu (outro agente pode ter recebido o evento) ou o evento mudou no DFP;
          // JA_REGISTRADO de escrita no SEI: não se sabe se outra execução já gravou. Não executa; o DFP reentrega se for o caso
          // (escrita no SEI sem retorno vira INCERTO com pendência — nunca é repetida sozinha)
          log.aviso("o DFP não confirmou o recebimento: evento não será executado agora", {
            evento_uuid: a.evento_uuid,
            evento: ev?.evento,
            resultado: resultado ?? "?",
            codigo: cods.get(a.evento_uuid),
            tentativa: a.tentativa,
          });
          marcas.push({ uuid: a.evento_uuid, ack: "ADIAR", fase: "DESCARTADO", codigo: `ACK_${resultado ?? "SEM_RESPOSTA"}` });
        }
      }
      await this.diario.marcarAck(marcas);
    }
    return true;
  }

  // ================================================================================================ SEI
  private get logSei(): Log {
    return this.log.filho({ conector: this.cfg.sei.conector, sistema: "SEI" });
  }

  /** um ciclo do conector SEI (modo PULL) */
  async cicloSei(): Promise<ResumoCiclo> {
    const c = this.cfg.sei;
    const dfp = this.dfpSei!;
    const log = this.logSei;
    const r = this.resumo("SEI", c.conector);
    if (!(await this.enviarRetornos(c.conector, dfp, r, log))) return r;
    // 1. queda no meio de uma operação: escrita → incerta (nunca repetir); leitura → executa de novo
    for (const e of this.diario.vivos(c.conector)) {
      if (e.fase !== "EXECUTANDO") continue;
      const env = await this.diario.envelope(e.uuid) as Envelope | null;
      if (ehEscrita(e.evento)) {
        const dados: Record<string, unknown> = {
          operacao: e.evento,
          enviado_em: new Date(e.executando_em ?? e.recebido_em).toISOString(),
          mensagem: "o agente foi interrompido durante a operação no SEI: confira no SEI antes de repetir",
          tentativa_reconciliacao: false,
        };
        const marcador = (env?.dados as Record<string, unknown> | undefined)?.marcador;
        if (typeof marcador === "string") dados.marcador = marcador;
        const ret = await montarRetorno({
          conector: c.conector,
          origem: env ??
            ({ evento_uuid: e.uuid, chave_idempotencia: e.chave, entidade: e.entidade ? { tipo: "documento", id: e.entidade } : null } as unknown as Envelope),
          indice: "interrompido",
          evento: "sei.operacao_incerta",
          dados,
          entidadeId: e.entidade,
          agora: new Date(this.agora()),
        });
        await this.diario.registrarRetornos(e.uuid, c.conector, [ret], "EXECUTADO", { codigo: "INTERROMPIDO" });
        log.erro("escrita no SEI interrompida por queda: informada como incerta (sem repetir)", {
          evento_uuid: e.uuid,
          evento: e.evento,
          entidade: e.entidade,
          codigo: "SEI_INCERTO",
        });
      } else {
        await this.diario.marcar(e.uuid, { fase: "RECEBIDO" });
      }
    }
    await this.enviarRetornos(c.conector, dfp, r, log);
    // 2. pull
    let p;
    try {
      p = await dfp.pull(this.cfg.dfp.limite_pull, { versao: VERSAO_AGENTE });
    } catch (e) {
      this.falhaDfp(r, e, log, "pull");
      return r;
    }
    r.pausado = p.pausado;
    if (p.pausado) log.aviso("conector pausado no DFP", { motivo: p.motivo_pausa ?? "" });
    r.puxados = p.eventos.length;
    const validador = new ExecutorSei({} as ConstructorParameters<typeof ExecutorSei>[0]);
    const validos: Envelope[] = [];
    const recusas: ItemAckAgente[] = [];
    for (const env of p.eventos) {
      let inv = validador.validar(env as never);
      if (!inv) {
        const v = validarEnvelopeSaida(env);
        if (!v.ok) inv = { codigo: "ESQUEMA_INVALIDO", motivo: `envelope fora do contrato v2: ${resumoErros(v.erros, 3)}`.slice(0, 480) };
        else if (env.conector_id !== c.conector) inv = { codigo: "ESQUEMA_INVALIDO", motivo: "evento de outro conector" };
        else if (!EVENTOS_CONHECIDOS.has(String(env.evento))) inv = { codigo: "CONTRATO_VERSAO_NAO_SUPORTADA", motivo: "evento desconhecido" };
      }
      if (inv) {
        if (typeof env.evento_uuid === "string") {
          recusas.push({
            evento_uuid: env.evento_uuid,
            tentativa: tentativaDe(env),
            status: "REJEITADO",
            codigo: inv.codigo,
            motivo: inv.motivo.slice(0, 500),
          });
        }
        log.erro("evento recusado (fora do contrato do agente)", { evento_uuid: env.evento_uuid, evento: env.evento, codigo: inv.codigo, motivo: inv.motivo });
        continue;
      }
      validos.push(env as Envelope);
    }
    if (recusas.length) await this.confirmar(dfp, [], r, log, recusas);
    // S1: o DFP informa em cada envelope a impressão do WSDL homologado vigente no conector (decidida no pull). Ela fica no
    // diário e é a referência para conferir o WSDL da instância antes de gravar — o agente reinstalado (diário novo) não
    // depende de ter feito a descoberta para saber qual WSDL foi homologado.
    const impressao = validos.map((env) => (env as unknown as Record<string, unknown>).contrato_wsdl_sha256)
      .find((x) => typeof x === "string" && /^[0-9a-f]{64}$/.test(x)) as string | undefined;
    if (impressao && impressao !== this.diario.estado<string>(`sei_wsdl_sha256:${c.conector}`)) {
      await this.diario.definirEstado(`sei_wsdl_sha256:${c.conector}`, impressao);
    }
    // leitura do SEI pode ser repetida sem risco; escrita concluída e reentregue NÃO é reexecutada
    const reg = await this.diario.registrarEventos(
      validos.map((env) => ({ envelope: env, conector: c.conector, sistema: "SEI" as const })),
      (e) => !ehEscrita(e.evento),
    );
    for (const env of validos) {
      const e = this.diario.obter(env.evento_uuid)!;
      if (reg.get(env.evento_uuid) === "EXISTENTE" && e.fase === "CONCLUIDO" && ehEscrita(e.evento)) {
        // o DFP reentregou uma escrita que o agente já executou e respondeu: reconfirma e reenvia os mesmos retornos
        log.aviso("escrita do SEI já executada foi reentregue: retornos reenviados, sem repetir a operação", { evento_uuid: e.uuid, evento: e.evento });
        await this.confirmar(dfp, [{ e, ack: "ENTREGUE" }], r, log);
        if ((await this.diario.reenviarRetornos(e.uuid)) === 0) {
          // sem os retornos guardados (retenção vencida): o resultado é incerto para o agente — o DFP reconcilia
          const ret = await montarRetorno({
            conector: c.conector,
            origem: env,
            indice: "reentregue",
            evento: "sei.operacao_incerta",
            agora: new Date(this.agora()),
            dados: {
              operacao: e.evento,
              enviado_em: new Date(e.executando_em ?? e.recebido_em).toISOString(),
              tentativa_reconciliacao: false,
              mensagem: "comando já executado pelo agente e reentregue pelo DFP: confira no SEI (o agente não repete escritas)",
            },
          });
          await this.diario.registrarRetornos(null, c.conector, [ret]);
        }
      }
    }
    // 3. execução (eventos novos e pendentes do diário) — conector pausado no DFP (ex.: acesso negado pelo SEI): espera o "Retomar"
    if (p.pausado) {
      await this.enviarRetornos(c.conector, dfp, r, log);
      return r;
    }
    const fila = this.diario.vivos(c.conector).filter((e) =>
      (e.fase === "RECEBIDO" || (e.fase === "AGUARDANDO" && (e.proxima_em ?? 0) <= this.agora())) && (e.ack === "ENTREGUE" || e.ack === null)
    );
    if (fila.length && !this.parado) {
      let prep;
      try {
        // S1: a impressão do WSDL homologado vem do DFP no envelope (vigente no pull) e é guardada no diário; sem ela, escrita não sai
        prep = await this.fabricaSei!.preparar(fila.map((e) => e.evento), fila.some((e) => ehEscrita(e.evento)));
      } catch (e) {
        log.erro("falha ao conferir o WSDL do SEI", { erro: erroSeguro(e) });
        prep = undefined;
      }
      let executor: ExecutorSei;
      try {
        executor = this.fabricaSei!.criar(prep);
      } catch (e) {
        log.erro("executor do SEI indisponível", { erro: erroSeguro(e) });
        r.erros.push("executor");
        return r;
      }
      let parar = false;
      for (const e of fila) {
        if (this.parado) break;
        const env = await this.diario.envelope(e.uuid) as Envelope | null;
        if (!env) {
          await this.diario.marcarAck([{ uuid: e.uuid, ack: e.ack ?? "ADIAR", fase: "DESCARTADO", codigo: "DIARIO_ILEGIVEL" }]);
          continue;
        }
        const escrita = ehEscrita(e.evento);
        if (parar) {
          if (e.ack !== "ENTREGUE") {
            await this.confirmar(
              dfp,
              [{ e, ack: "ADIAR", codigo: "SEI_ACESSO_NEGADO", motivo: "SEI recusou o acesso: lote interrompido", segundos: 300 }],
              r,
              log,
            );
          }
          continue;
        }
        if (escrita && !prep?.bloqueio && e.ack !== "ENTREGUE") {
          // entrega confirmada ANTES de gravar no SEI (sem confirmação, nada é executado: a reserva vence e o evento volta)
          if (!(await this.confirmar(dfp, [{ e, ack: "ENTREGUE" }], r, log))) break;
          if (this.diario.obter(e.uuid)?.ack !== "ENTREGUE") continue;
        }
        const t0 = this.agora();
        await this.diario.marcar(e.uuid, { fase: "EXECUTANDO", executando_em: t0, tentativas: e.tentativas + 1 });
        await this.o.ganchos?.antesDeExecutarSei?.(e.uuid, e.evento);
        const res = await executor.executar(env as never);
        await this.o.ganchos?.aposExecutar?.(e.uuid, e.evento);
        r.executados++;
        const retornos = await this.conferirRetornos("SEI", env, res.retornos as unknown as EnvelopeRetorno[], log);
        await this.diario.registrarRetornos(e.uuid, c.conector, retornos, "EXECUTADO", { codigo: res.ack?.codigo ?? res.adiar?.codigo ?? null });
        if (res.ack) {
          await this.confirmar(dfp, [{ e: this.diario.obter(e.uuid)!, ack: "REJEITADO", codigo: res.ack.codigo, motivo: res.ack.motivo }], r, log);
        } else if (res.adiar) {
          await this.confirmar(
            dfp,
            [{ e: this.diario.obter(e.uuid)!, ack: "ADIAR", codigo: res.adiar.codigo, motivo: res.adiar.motivo, segundos: res.adiar.segundos }],
            r,
            log,
          );
        }
        const dur = this.agora() - t0;
        this.contadores.processados++;
        this.contadores.tempo_total_ms += dur;
        log.info("comando executado no SEI", {
          evento_uuid: e.uuid,
          evento: e.evento,
          entidade: e.entidade,
          duracao_ms: dur,
          resultado: res.resumo,
          codigo: res.ack?.codigo ?? res.adiar?.codigo,
        });
        if (
          (retornos as unknown as RetornoSei[]).some((x) => x.evento === "sei.operacao_rejeitada" && (x.dados as Record<string, unknown>).classe === "ACESSO")
        ) {
          parar = true;
          log.erro("o SEI recusou o acesso: lote interrompido (o DFP pausa o conector)", { codigo: "SEI_ACESSO_NEGADO" });
        }
      }
    }
    await this.enviarRetornos(c.conector, dfp, r, log);
    await this.diario.manutencao();
    return r;
  }

  // ================================================================================================ laço
  private dormir(ms: number): Promise<void> {
    if (this.parado || ms <= 0) return Promise.resolve();
    return new Promise((res) => {
      const t = setTimeout(() => {
        this.acordar = null;
        res();
      }, ms);
      this.acordar = () => {
        clearTimeout(t);
        this.acordar = null;
        res();
      };
    });
  }

  private async laco(nome: "ECIDADE" | "SEI", ciclo: () => Promise<ResumoCiclo>): Promise<void> {
    const d = this.cfg.dfp;
    let ocioso = d.intervalo_s * 1000;
    let falhas = 0;
    while (!this.parado) {
      let r: ResumoCiclo | null = null;
      try {
        r = await ciclo();
      } catch (e) {
        if (e instanceof QuedaSimulada) throw e;
        this.log.erro("erro inesperado no ciclo", { sistema: nome, erro: erroSeguro(e) });
      }
      let espera: number;
      if (!r || r.falhaDfp || r.ecidadeInacessivel) {
        falhas++;
        espera = jitter(Math.min(d.recuo_max_s * 1000, d.intervalo_s * 1000 * 2 ** Math.min(falhas, 10)));
      } else {
        falhas = 0;
        if (r.puxados >= d.limite_pull) espera = 0; // há mais na fila
        else if (r.puxados === 0 && r.executados === 0) {
          espera = ocioso;
          ocioso = Math.min(d.intervalo_ocioso_max_s * 1000, ocioso * 2);
        } else {
          ocioso = d.intervalo_s * 1000;
          espera = ocioso;
        }
      }
      await this.dormir(espera);
    }
  }

  /** roda os laços dos conectores ativos até parar() */
  async executar(): Promise<void> {
    this.parado = false;
    const lacos: Promise<void>[] = [];
    if (this.cfg.ecidade.ativo) lacos.push(this.laco("ECIDADE", () => this.cicloEcidade()));
    if (this.cfg.sei.ativo) lacos.push(this.laco("SEI", () => this.cicloSei()));
    this.log.info("agente iniciado", { versao: VERSAO_AGENTE, ok: true });
    await Promise.all(lacos);
    this.log.info("agente parado", { versao: VERSAO_AGENTE });
  }

  /** antecipa a varredura de situação para o próximo ciclo (também usado pelo comando "varrer" e pelos testes) */
  agendarVarredura(): void {
    this.ec.ultimaVarredura = 0;
  }

  /** antecipa o diagnóstico espontâneo para o próximo ciclo */
  async agendarDiagnostico(): Promise<void> {
    this.ec.fpConferidoEm = 0;
    if (this.cfg.ecidade.ativo) await this.diario.definirEstado(`ec_ultimo_diagnostico:${this.cfg.ecidade.conector}`, 0);
  }

  /** pede a parada: termina o evento em andamento e sai do laço */
  parar(): void {
    this.parado = true;
    this.acordar?.();
  }

  /** encerra recursos (conexão com o e-Cidade); o diário é fechado por quem o abriu */
  async encerrar(): Promise<void> {
    this.parar();
    await this.conexao?.encerrar();
  }
}
