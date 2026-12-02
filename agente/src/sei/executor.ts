// Executor do SEI no modo PULL (síntese §7.2; lote G): o MESMO executor da Edge Function sei-direto
// (supabase/functions/_shared/sei), rodando na rede do município, onde o SeiWS.php da instância é alcançável.
// Diferenças em relação ao DIRETO: a chave de acesso vem dos segredos locais (nunca do DFP), o PDF vem por integracao-pdf
// (URL assinada de 5 min, SHA-256 conferido) e a impressão digital do WSDL homologado é a que o DFP informa no envelope
// (vigente no pull) ou, na falta, a da última descoberta com contrato_ok — as duas guardadas no diário. S1: WSDL alterado →
// escrita adiada + descoberta não solicitada ao DFP; impressão desconhecida (diário novo e DFP sem informar) → escrita adiada.
// O SEI do município fica na rede interna: o agente fala com endereço privado (redeInterna), o que o modo DIRETO não faz.
import {
  baixarWsdl,
  ClienteSei,
  ExecutorSei,
  OperacoesSei,
  prepararInstancia,
  type PreparoInstancia,
  type RegistroChamada,
  urlDoWsdl,
} from "../../../supabase/functions/_shared/sei/mod.ts";
import type { ConfigDfp, ConfigSei } from "../config.ts";
import type { ClienteDfp } from "../dfp_cliente.ts";
import { sha256Hex } from "../diario.ts";
import type { Log } from "../log.ts";

export interface OpcoesSeiPull {
  cfg: ConfigSei;
  dfpCfg: ConfigDfp;
  chaveAcesso: () => string | null;
  dfp: ClienteDfp;
  log: Log;
  /** impressão digital do WSDL homologado: a informada pelo DFP no envelope ou a da última descoberta com contrato_ok (diário) */
  wsdlEsperado: () => string | null;
  /** fetch para o SEI (testes: simulador) */
  fetch?: typeof fetch;
  agora?: () => Date;
}

export class FabricaSei {
  constructor(private readonly o: OpcoesSeiPull) {}

  private baixar(): Promise<string> {
    return baixarWsdl(urlDoWsdl(this.o.cfg.url_wsdl, this.o.cfg.url_ws), {
      fetch: this.o.fetch,
      permitirHttp: this.o.cfg.permitir_http,
      redeInterna: true,
      tempoLimiteMs: this.o.cfg.tempo_limite_s * 1000,
    });
  }

  /** confere o WSDL da instância contra o homologado (só quando há comando além da descoberta); com ESCRITA no lote, a
   *  impressão homologada precisa ser conhecida — sem ela a escrita fica bloqueada (adiada) */
  async preparar(eventos: string[], haEscrita = false): Promise<PreparoInstancia | undefined> {
    if (!eventos.some((e) => e !== "sei.descoberta_solicitada")) return undefined;
    const prep = await prepararInstancia({ baixar: () => this.baixar(), esperadoSha256: this.o.wsdlEsperado(), exigirEsperado: haEscrita });
    if (prep.bloqueio) this.o.log.aviso("escrita no SEI bloqueada neste ciclo", { codigo: prep.bloqueio.codigo, motivo: prep.bloqueio.motivo });
    return prep;
  }

  criar(prep: PreparoInstancia | undefined): ExecutorSei {
    const chave = this.o.chaveAcesso();
    if (!chave) throw new Error("chave de acesso do SEI (sei_chave_acesso) não configurada");
    const registrar = (x: RegistroChamada | Record<string, unknown>) => {
      const r = x as Record<string, unknown>;
      // só metadados da chamada (operação, duração, http, classe): nunca conteúdo
      this.o.log.debug("chamada ao SEI", {
        operacao: r.operacao,
        duracao_ms: r.duracao_ms,
        http: r.http,
        resultado: r.resultado,
        classe: r.classe,
        fase: r.fase,
        bytes: r.bytes_resposta,
      });
    };
    const cliente = new ClienteSei({
      urlWs: this.o.cfg.url_ws,
      siglaSistema: this.o.cfg.sigla_sistema,
      chaveAcesso: chave,
      contrato: prep?.contrato,
      tempoLimiteMs: this.o.cfg.tempo_limite_s * 1000,
      fetch: this.o.fetch,
      permitirHttp: this.o.cfg.permitir_http,
      redeInterna: true,
      registrar,
    });
    const maxPdf = this.o.dfpCfg.pdf_max_mb * 1024 * 1024;
    return new ExecutorSei({
      ops: new OperacoesSei(cliente),
      siglaSistema: this.o.cfg.sigla_sistema,
      instancia: prep,
      agora: this.o.agora,
      esperaReconciliacaoMs: this.o.cfg.espera_reconciliacao_s * 1000,
      descoberta: {
        baixarWsdl: () => this.baixar(),
        orgaoSigla: this.o.cfg.orgao_sigla,
        idUnidade: this.o.cfg.unidade_geradora,
        idOrgao: this.o.cfg.id_orgao,
      },
      // PDF do ato pela integracao-pdf (só sai com o evento deste conector em andamento — B10); o executor confere o SHA-256
      obterPdf: async (documentoId: string, papel: string) => {
        const info = await this.o.dfp.pdf(documentoId, papel);
        const bytes = await this.o.dfp.baixar(info.url, maxPdf);
        if (info.sha256 && (await sha256Hex(bytes)) !== info.sha256.toLowerCase()) {
          throw new Error("o arquivo baixado não confere com o SHA-256 informado pelo DFP");
        }
        return { bytes, sha256: info.sha256 ?? undefined, nome: info.nome };
      },
      registrar: (l: Record<string, unknown>) => this.o.log.debug("executor SEI", { operacao: l.operacao, resultado: l.resultado, codigo: l.codigo }),
    });
  }
}
