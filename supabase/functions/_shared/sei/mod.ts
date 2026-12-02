// Ponto de entrada do cliente SEI do DFP Campo — o MESMO código na Edge Function sei-direto (modo DIRETO) e no
// dfp-agente (modo PULL, lote F: `import { ExecutorSei, ClienteSei, OperacoesSei, prepararInstancia } from
// "../../supabase/functions/_shared/sei/mod.ts"`). Sem dependências externas nem do runtime das Edge Functions.
export { ClienteSei, classificarFault, ErroSei, faseDaFalhaDeRede, LEITURA, mascararPii, NAO_IDEMPOTENTES } from "./cliente.ts";
export type { ClasseFalha, ConfigCliente, FaseFalha, RegistroChamada } from "./cliente.ts";
export { CAMPOS_ESSENCIAIS, CONTRATO_REFERENCIA, OPERACOES_USADAS, REFERENCIA_SHA256, REFERENCIA_USADO_SHA256 } from "./contrato_wsdl.ts";
export { dataHoraSei, dataIsoParaSei, dataSei, deslocamentoDoIso, epochDeDataHoraSei, isoComFuso } from "./datas.ts";
export type { Fuso } from "./datas.ts";
export { baixarWsdl, descobrir, prepararInstancia, urlDoWsdl, verificarContrato } from "./descoberta.ts";
export type { PreparoInstancia, VerificacaoContrato } from "./descoberta.ts";
export { ehEscrita, EVENTOS_CONHECIDOS, EVENTOS_ESCRITA, ExecutorSei, uuidDerivado } from "./fluxos.ts";
export type { ArquivoPdf, ContextoSei, EnvelopeComando, EnvelopeRetorno, ResultadoExecucao } from "./fluxos.ts";
export { codificarHtml, montarHtmlDocumento, normalizarCharset, verificarAcentuacao } from "./html_documento.ts";
export { md5Hex } from "./md5.ts";
export { OperacoesSei, validarAcesso, validarDocumento } from "./operacoes.ts";
export { compararContrato, impressaoDigital, lerWsdl, versaoInferida } from "./wsdl.ts";
export type { ContratoSei } from "./wsdl.ts";
