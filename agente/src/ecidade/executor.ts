// Executor dos eventos e-Cidade no agente (síntese §6.4-§6.7; CRITICA E3, E7, E14).
// Cada evento da fila vira UMA chamada a uma função do pacote dfp_integracao (lote E), numa transação própria:
//   auto.definitivo / auto.simular       → fc_implantar_documento(envelope + {"execucao": {"dry_run": …}})
//   auto.cancelamento_solicitado         → fc_cancelar_documento(envelope)
//   contribuinte.verificar               → fc_verificar_contribuinte(envelope)
//   ecidade.situacao_solicitada          → fc_situacao_debito(numpre, coddiver, codauto)  (somente leitura)
//   ecidade.reconciliacao_solicitada     → fc_reconciliar(envelope)
//   ecidade.vinculo_manual_solicitado    → fc_vincular_lancamento_manual(envelope)
//   ecidade.diagnostico_solicitado       → fc_diagnostico({fingerprints_aprovados})
// O envelope vai como PARÂMETRO, sem alteração (o pacote confere tenant, instituição, usuário e procedências contra o que o
// DBA configurou — E2), nunca como SQL (E7).
//
// Simulação (E3): o dry_run efetivo é o MAIS RESTRITIVO entre o do envelope (vigente no pull), o do payload e o tipo do
// evento (auto.simular sempre simula). A simulação LOCAL do agente (ecidade.dry_run = true no config.toml) não transforma um
// lançamento real em simulação silenciosa (isso consumiria a chave do lançamento — E3): o agente devolve a rejeição NÃO
// definitiva LANCAMENTO_REAL_DESABILITADO, visível no painel e reenviável depois de ajustar a configuração.
import {
  dryRunEfetivo,
  type EnvelopeRetorno,
  resumoErros,
  validarEnvelopeSaida,
  validarRetorno,
  versaoDoEsquemaDosDados,
} from "../../../supabase/functions/_shared/integracao/contrato.ts";
import type { ConfigEcidade } from "../config.ts";
import type { Log } from "../log.ts";
import { type Envelope, foraDoLatin1, montarRetorno } from "../retornos.ts";
import { VERSAO_AGENTE } from "../versao.ts";
import { classificarErroPg, type ConexaoEcidade } from "./conexao.ts";

/** eventos de saída do e-Cidade que este agente sabe executar */
export const EVENTOS_ECIDADE = new Set([
  "auto.definitivo",
  "auto.simular",
  "auto.cancelamento_solicitado",
  "contribuinte.verificar",
  "ecidade.situacao_solicitada",
  "ecidade.reconciliacao_solicitada",
  "ecidade.vinculo_manual_solicitado",
  "ecidade.diagnostico_solicitado",
]);

/** esquema (e versão) dos dados que o agente conhece, por evento */
const ESQUEMA_DADOS: Record<string, string> = {
  "auto.definitivo": "dfp.auto.definitivo",
  "auto.simular": "dfp.auto.definitivo",
  "auto.cancelamento_solicitado": "dfp.auto.cancelamento",
  "contribuinte.verificar": "dfp.contribuinte.verificar",
};

/** evento de rejeição de cada pedido (contrato v2 — retorno.ecidade.schema.json) */
export const EVENTO_REJEICAO: Record<string, string> = {
  "auto.definitivo": "ecidade.lancamento_rejeitado",
  "auto.simular": "ecidade.lancamento_rejeitado",
  "auto.cancelamento_solicitado": "ecidade.cancelamento_rejeitado",
  "contribuinte.verificar": "ecidade.contribuinte_rejeitado",
  "ecidade.situacao_solicitada": "ecidade.situacao_rejeitada",
  "ecidade.reconciliacao_solicitada": "ecidade.reconciliacao_rejeitada",
  "ecidade.vinculo_manual_solicitado": "ecidade.vinculo_manual_rejeitado",
};

/** eventos que gravam débito/cancelamento no e-Cidade (suspensos se as funções oficiais mudarem — §6.10) */
export const EVENTOS_LANCAMENTO = new Set(["auto.definitivo", "auto.cancelamento_solicitado"]);

/** rejeições do pacote que NÃO são definitivas: o agente tenta de novo (sem devolver ao DFP) até a janela acabar */
const REJEICOES_TRANSITORIAS = new Set(["LIMITE_CONSULTAS", "LANCAMENTO_EM_ANDAMENTO"]);

export type ResultadoEcidade =
  | { tipo: "RETORNOS"; retornos: EnvelopeRetorno[]; resumo: string; codigo?: string; simulado?: boolean; ja_existia?: boolean }
  | { tipo: "REPETIR"; codigo: string; mensagem: string; sqlstate?: string | null; espera_s?: number; resumo: string };

export interface OpcoesExecutorEcidade {
  conector: string;
  cfg: ConfigEcidade;
  conexao: ConexaoEcidade;
  log: Log;
  /** dados acrescentados ao diagnóstico (desvio de relógio, contadores, versão do agente) */
  extrasDiagnostico?: () => Record<string, unknown>;
  agora?: () => Date;
}

function inteiro(v: unknown): number | null {
  return typeof v === "number" && Number.isInteger(v) && v > 0 && v <= 2_147_483_647 ? v : null;
}

export class ExecutorEcidade {
  constructor(private readonly o: OpcoesExecutorEcidade) {}

  /**
   * Conferência ANTES do ack (o que não serve é recusado com ack REJEITADO, sem gravar nada):
   * versão do contrato, evento conhecido, esquema dos dados conhecido, envelope dentro do contrato v2 e do conector.
   */
  validar(env: Record<string, unknown>): { codigo: string; motivo: string } | null {
    if (env.versao !== 2) {
      return { codigo: "CONTRATO_VERSAO_NAO_SUPORTADA", motivo: `versão ${JSON.stringify(env.versao ?? null)} do contrato (o agente conhece a 2)` };
    }
    const ev = String(env.evento ?? "");
    if (!EVENTOS_ECIDADE.has(ev)) return { codigo: "CONTRATO_VERSAO_NAO_SUPORTADA", motivo: `evento desconhecido pelo agente: ${ev.slice(0, 60)}` };
    const esperado = ESQUEMA_DADOS[ev];
    if (esperado) {
      const sch = (env.dados as Record<string, unknown> | undefined)?.schema;
      if (typeof sch !== "string" || !sch.startsWith(esperado + "/")) return { codigo: "ESQUEMA_INVALIDO", motivo: `dados.schema deveria ser ${esperado}/2` };
      if (versaoDoEsquemaDosDados(env.dados) !== 2) return { codigo: "CONTRATO_VERSAO_NAO_SUPORTADA", motivo: `${sch} (o agente conhece a versão 2)` };
    }
    const v = validarEnvelopeSaida(env);
    if (!v.ok) return { codigo: "ESQUEMA_INVALIDO", motivo: `envelope fora do contrato v2: ${resumoErros(v.erros, 3)}`.slice(0, 480) };
    if (env.conector_id !== this.o.conector) return { codigo: "ESQUEMA_INVALIDO", motivo: "evento de outro conector" };
    return null;
  }

  private retorno(
    env: Envelope,
    indice: number,
    evento: string,
    dados: Record<string, unknown>,
    extra: { versaoExterna?: number | null; entidadeId?: string | null; chave?: string | null } = {},
  ) {
    return montarRetorno({ conector: this.o.conector, origem: env, indice, evento, dados, agora: this.o.agora?.(), ...extra });
  }

  /** rejeição como RETORNO (o DFP marca o evento REJEITADO e abre a pendência pelo código) */
  async rejeicao(env: Envelope, codigo: string, mensagem: string, definitivo: boolean, campo?: string): Promise<ResultadoEcidade> {
    if (env.evento === "ecidade.diagnostico_solicitado") {
      const r = await this.retorno(env, 0, "ecidade.diagnostico", {
        ok: false,
        falhas: [codigo],
        avisos: [mensagem.slice(0, 300)],
        versao_pacote: null,
        ...this.extras(),
      });
      return { tipo: "RETORNOS", retornos: [r], resumo: `diagnóstico com falha ${codigo}`, codigo };
    }
    const dados: Record<string, unknown> = { codigo, mensagem: mensagem.slice(0, 2000), definitivo };
    if (campo) dados.campo = campo.slice(0, 200);
    const ev = EVENTO_REJEICAO[env.evento] ?? "ecidade.lancamento_rejeitado";
    return { tipo: "RETORNOS", retornos: [await this.retorno(env, 0, ev, dados)], resumo: `rejeitado: ${codigo}`, codigo };
  }

  private extras(): Record<string, unknown> {
    try {
      return this.o.extrasDiagnostico?.() ?? { versao_agente: VERSAO_AGENTE };
    } catch {
      return { versao_agente: VERSAO_AGENTE };
    }
  }

  /** resultado do pacote ({ok, evento, dados, …}) → retorno(s) v2 */
  private async doPacote(env: Envelope, r: Record<string, unknown>): Promise<ResultadoEcidade> {
    const evento = typeof r.evento === "string" ? r.evento : "";
    const dados = (r.dados && typeof r.dados === "object" && !Array.isArray(r.dados) ? r.dados : {}) as Record<string, unknown>;
    if (!/^ecidade\.[a-z][a-z0-9_]{2,60}$/.test(evento)) {
      return {
        tipo: "REPETIR",
        codigo: "ERRO_ECIDADE",
        mensagem: "o pacote dfp_integracao devolveu resposta sem evento (versão incompatível?)",
        resumo: "resposta inválida do pacote",
      };
    }
    if (r.ok === false && REJEICOES_TRANSITORIAS.has(String(dados.codigo ?? "")) && dados.definitivo === false) {
      const espera = dados.codigo === "LIMITE_CONSULTAS" ? 900 : 60;
      return {
        tipo: "REPETIR",
        codigo: String(dados.codigo),
        mensagem: String(dados.mensagem ?? dados.codigo).slice(0, 300),
        espera_s: espera,
        resumo: `adiado: ${dados.codigo}`,
      };
    }
    const vext = typeof r.versao_externa === "number" ? r.versao_externa : (typeof dados.versao_externa === "number" ? dados.versao_externa as number : null);
    const ret = await this.retorno(env, 0, evento, dados, { versaoExterna: vext });
    return {
      tipo: "RETORNOS",
      retornos: [ret],
      resumo: r.ok === false ? `rejeitado pelo e-Cidade: ${dados.codigo ?? "?"}` : evento,
      codigo: r.ok === false ? String(dados.codigo ?? "") : undefined,
      simulado: dados.simulado === true || r.simulado === true,
      ja_existia: dados.ja_existia === true,
    };
  }

  /** executa um evento já confirmado (ack ENTREGUE). Nunca lança: erro do banco vira REPETIR ou rejeição. */
  async executar(env: Envelope): Promise<ResultadoEcidade> {
    const ev = env.evento;
    try {
      // texto fora do Latin-1: o banco recusaria o parâmetro inteiro (22P05); responde já, apontando o campo
      if ((await this.o.conexao.codificacao()).toUpperCase().startsWith("LATIN")) {
        const campo = foraDoLatin1(env);
        if (campo) return await this.rejeicao(env, "CARACTERE_INVALIDO", `caractere fora do Latin-1 (não aceito pelo e-Cidade) em ${campo}`, true, campo);
      }
      switch (ev) {
        case "auto.definitivo":
        case "auto.simular": {
          const dry = dryRunEfetivo(env);
          if (!dry && this.o.cfg.dry_run) {
            return await this.rejeicao(
              env,
              "LANCAMENTO_REAL_DESABILITADO",
              "o agente do município está em simulação (ecidade.dry_run = true no config.toml): lançamento real não executado. Desligue a simulação do agente depois da homologação e reenvie.",
              false,
            );
          }
          const r = await this.o.conexao.chamar("fc_implantar_documento", { ...env, execucao: { dry_run: dry } });
          return await this.doPacote(env, r);
        }
        case "auto.cancelamento_solicitado": {
          if (dryRunEfetivo(env) || this.o.cfg.dry_run) {
            // cancelamento simulado não pode voltar como "debito_cancelado" (o DFP extinguiria a cobrança): rejeição não definitiva
            return await this.rejeicao(
              env,
              "LANCAMENTO_REAL_DESABILITADO",
              "cancelamento não executado: simulação ligada (no DFP ou no agente). Execute de novo depois da homologação.",
              false,
            );
          }
          const r = await this.o.conexao.chamar("fc_cancelar_documento", { ...env, execucao: { dry_run: false } });
          return await this.doPacote(env, r);
        }
        case "contribuinte.verificar":
          return await this.doPacote(env, await this.o.conexao.chamar("fc_verificar_contribuinte", env));
        case "ecidade.reconciliacao_solicitada":
          return await this.doPacote(env, await this.o.conexao.chamar("fc_reconciliar", env));
        case "ecidade.vinculo_manual_solicitado":
          return await this.doPacote(env, await this.o.conexao.chamar("fc_vincular_lancamento_manual", env));
        case "ecidade.situacao_solicitada": {
          const d = (env.dados ?? {}) as Record<string, unknown>;
          const numpre = inteiro(d.numpre);
          if (!numpre) return await this.rejeicao(env, "ESQUEMA_INVALIDO", "dados.numpre inteiro positivo obrigatório", true, "dados.numpre");
          const r = await this.o.conexao.situacao(numpre, inteiro(d.coddiver), inteiro(d.codauto));
          return await this.doPacote(env, r);
        }
        case "ecidade.diagnostico_solicitado":
          return await this.diagnostico(env);
      }
      return await this.rejeicao(env, "CONTRATO_VERSAO_NAO_SUPORTADA", `evento desconhecido: ${ev}`, true);
    } catch (e) {
      const k = classificarErroPg(e);
      const msg = this.o.conexao.descreverErro(e);
      // o diagnóstico pedido pelo administrador responde na hora, com a falha (não espera a janela de novas tentativas)
      if (ev === "ecidade.diagnostico_solicitado") {
        const falha = k.tipo === "TRANSITORIO"
          ? "ECIDADE_INACESSIVEL"
          : k.sqlstate === "42883" || k.sqlstate === "3F000"
          ? "PACOTE_AUSENTE"
          : k.sqlstate === "42501"
          ? "PRIVILEGIO_INSUFICIENTE"
          : "ERRO_ECIDADE";
        return await this.rejeicao(env, falha, msg, false);
      }
      if (k.tipo === "CARACTERE") {
        return await this.rejeicao(env, "CARACTERE_INVALIDO", "texto com caractere que o banco do e-Cidade (Latin-1) não aceita", true);
      }
      if (k.tipo === "CONFIG") {
        const codigo = k.sqlstate === "42501" ? "PRIVILEGIO_INSUFICIENTE" : "ERRO_ECIDADE";
        return {
          tipo: "REPETIR",
          codigo,
          mensagem: `configuração do e-Cidade (pacote/papel): ${msg}`,
          sqlstate: k.sqlstate,
          espera_s: 600,
          resumo: `configuração: ${codigo}`,
        };
      }
      if (k.tipo === "TRANSITORIO") {
        return { tipo: "REPETIR", codigo: "ECIDADE_INDISPONIVEL", mensagem: `e-Cidade indisponível: ${msg}`, sqlstate: k.sqlstate, resumo: "transitório" };
      }
      return { tipo: "REPETIR", codigo: "ERRO_ECIDADE", mensagem: `erro do e-Cidade: ${msg}`, sqlstate: k.sqlstate, espera_s: 300, resumo: "erro inesperado" };
    }
  }

  /** fc_diagnostico + dados do agente (relógio, contadores, versão) — usado no pedido do DFP e no diagnóstico espontâneo */
  async diagnosticoDados(): Promise<Record<string, unknown>> {
    const r = await this.o.conexao.chamar("fc_diagnostico", { fingerprints_aprovados: this.o.cfg.fingerprints_aprovados });
    const dados = (r.dados && typeof r.dados === "object" ? r.dados : r) as Record<string, unknown>;
    const avisos = Array.isArray(dados.avisos) ? [...dados.avisos] : [];
    if (this.o.cfg.dry_run) {
      avisos.push({
        codigo: "AGENTE_EM_SIMULACAO",
        mensagem: "o agente está com ecidade.dry_run = true: lançamentos reais são recusados (LANCAMENTO_REAL_DESABILITADO) até a TI desligar a simulação",
      });
    }
    return { ...dados, avisos, ...this.extras() };
  }

  private async diagnostico(env: Envelope): Promise<ResultadoEcidade> {
    const dados = await this.diagnosticoDados();
    const ret = await this.retorno(env, 0, "ecidade.diagnostico", dados);
    return { tipo: "RETORNOS", retornos: [ret], resumo: `diagnóstico ok=${dados.ok === true}` };
  }

  /** confere um retorno contra o contrato antes de enviar (o DFP confere de novo) */
  static conferir(ret: EnvelopeRetorno): string | null {
    try {
      validarRetorno("ECIDADE", ret);
      return null;
    } catch (e) {
      return String((e as Error).message).slice(0, 400);
    }
  }
}
