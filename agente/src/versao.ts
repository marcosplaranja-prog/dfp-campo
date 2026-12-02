// Versões do agente do DFP Campo (dfp-agente) — contrato de integração v2 (DFP Campo 2.14).
export const VERSAO_AGENTE = "1.0.0";
/** Número MAIOR do pacote SQL dfp_integracao (agente/sql/dfp_integracao_ecidade.sql) que este agente sabe chamar. */
export const PACOTE_ECIDADE_MAIOR = 1;
/** Versão do contrato de integração (envelopes v2). */
export const VERSAO_CONTRATO = 2;
export const NOME_APLICACAO = "dfp-agente";
/** application_name das conexões ao PostgreSQL do e-Cidade (aparece em pg_stat_activity). */
export const APLICACAO_PG = `${NOME_APLICACAO}/${VERSAO_AGENTE}`;
