-- =============================================================================
-- Modo AUTO_FISCAL_LEGADO (§1.5): E22 completo, inflator ausente, valor > 99.999,99
-- =============================================================================
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
select set_config('search_path', 'dfp_integracao_teste, ' || current_setting('search_path'), false) \g /dev/null

begin;
create temp table a1 as select implantar(envelope('doc_a1', '{"dados":{"ecidade":{"modo_lancamento":"AUTO_FISCAL_LEGADO","fiscalproc":9901,"procdiver":null,"receita_esperada":null,"tipo_debito_esperado":null,"historico_esperado":null}}}')) as r;
select ok(r ->> 'ok' = 'true' and r #>> '{dados,modo}' = 'AUTO_FISCAL_LEGADO' and (r #>> '{dados,codauto}') is not null and (r #>> '{dados,numpre}') is not null,
          'E22 AUTO_FISCAL_LEGADO: auto criado e calculado por fc_autodeinfracao', r::text) from a1;
create temp table a1n as select (r #>> '{dados,codauto}')::int as auto, (r #>> '{dados,numpre}')::int as np from a1;
select ok(exists (select 1 from fiscal.autonumpre where y17_codauto = (select auto from a1n) and y17_numpre = (select np from a1n)), 'E22 autonumpre ligado ao numpre');
select ok((select round(sum(k00_valor)::numeric, 2) = 2286.32 and bool_and(k00_receit = 9905 and k00_tipo = 9906 and k00_numcgm = 990002)
             from caixa.arrecad where k00_numpre = (select np from a1n)), 'E22 arrecad com receita da procedência, tipo do parfiscal e valor exato');
select ok((select strpos(y50_obs, '[DFP:doc_a1]') > 0 and y50_setor = 9901 and y50_codtipo = 9901 and y50_numbloco = '2026000123' and y50_dtvenc = '2027-01-05'
             from fiscal.auto where y50_codauto = (select auto from a1n)), 'E22 auto com marcador, departamento, tipo de fiscalização, nº do bloco e vencimento');
select ok(exists (select 1 from fiscal.autocgm where y54_codauto = (select auto from a1n) and y54_numcgm = 990002)
          and exists (select 1 from fiscal.autolocal where y14_codauto = (select auto from a1n) and y14_codigo = 9901 and y14_codi = 9901)
          and exists (select 1 from fiscal.autotipo where y59_codauto = (select auto from a1n) and y59_codtipo = 9901)
          and exists (select 1 from fiscal.autoandam where y58_codauto = (select auto from a1n)),
          'E22 autocgm (nunca automatric), endereço "não informado", procedência e andamento');
select ok(exists (select 1 from caixa.arrehist where k00_numpre = (select np from a1n) and k00_hist = 84), 'E22 arrehist com o histórico configurado (84 vira parâmetro)');
select ok(exists (select 1 from dfp_integracao.vinculo where documento_id = 'doc_a1' and modo = 'AUTO_FISCAL_LEGADO' and codauto = (select auto from a1n)),
          'E22 vínculo com codauto');
-- situação pelo codauto
create temp table a1s as select agente(format('select dfp_integracao.fc_situacao_debito(null, null, %s)', (select auto from a1n))) as r;
select ok(r #>> '{dados,situacao}' = 'LANCADO', 'E22 situação lida pelo codauto (autonumpre)', r::text) from a1s;
-- idempotência
create temp table a1b as select implantar(envelope('doc_a1', '{"dados":{"ecidade":{"modo_lancamento":"AUTO_FISCAL_LEGADO","fiscalproc":9901,"procdiver":null,"receita_esperada":null,"tipo_debito_esperado":null,"historico_esperado":null}}}')) as r;
select ok((r #>> '{dados,ja_existia}')::boolean and (r #>> '{dados,codauto}')::int = (select auto from a1n), 'E22 mesma chave: mesmo auto', r::text) from a1b;
-- cancelamento com trilha e baixa das procedências (modelo do módulo novo; nunca DELETE arrecad)
create temp table a1c as select agente(format('select dfp_integracao.fc_cancelar_documento(%L::jsonb)',
          envelope_cancelamento('doc_a1', (select np from a1n))::text)) as r;
select ok(r ->> 'evento' = 'ecidade.debito_cancelado', 'E22 cancelamento do auto: debito_cancelado', r::text) from a1c;
select ok(exists (select 1 from fiscal.autotipobaixa b join fiscal.autotipo t on t.y59_codigo = b.y86_codautotipo where t.y59_codauto = (select auto from a1n))
          and exists (select 1 from caixa.cancdebitosreg where k21_numpre = (select np from a1n))
          and exists (select 1 from caixa.arrecant where k00_numpre = (select np from a1n)),
          'E22 cancelamento: autotipobaixa + cancdebitos* + arrecant (trilha financeira)');
rollback;

-- E15: fc_autodeinfracao grava k00_dtoper = CURRENT_DATE; com o agente em outro
-- fuso, o pacote põe a sessão no fuso do município durante a chamada
begin;
set local timezone = 'Pacific/Kiritimati';
create temp table a6 as select implantar(envelope('doc_a6', '{"dados":{"ecidade":{"modo_lancamento":"AUTO_FISCAL_LEGADO","fiscalproc":9901}}}')) as r;
select ok(r ->> 'ok' = 'true' and (select bool_and(k00_dtoper = (now() at time zone 'America/Sao_Paulo')::date) from caixa.arrecad
                                    where k00_numpre = (r #>> '{dados,numpre}')::int),
          'E15 CURRENT_DATE das PLs do e-Cidade no fuso do município (sessão do agente em UTC+14)', r::text) from a6;
select ok(current_setting('timezone') = 'Pacific/Kiritimati', 'E15 fuso da sessão restaurado depois da chamada');
rollback;

begin;
delete from inflatores.infla where i02_codigo = 'URM' and extract(year from i02_data) = extract(year from current_date);
create temp table a2 as select implantar(envelope('doc_a2', '{"dados":{"ecidade":{"modo_lancamento":"AUTO_FISCAL_LEGADO","fiscalproc":9901}}}')) as r;
select ok(r #>> '{dados,codigo}' = 'CONFIG_INFLATOR', 'E22 inflator do ano ausente: CONFIG_INFLATOR (falha sazonal de janeiro)', r::text) from a2;
rollback;

begin;
create temp table a3 as select implantar(envelope('doc_a3', '{"dados":{"valor":{"definitivo":100000.00},"ecidade":{"modo_lancamento":"AUTO_FISCAL_LEGADO","fiscalproc":9901}}}')) as r;
select ok(r #>> '{dados,codigo}' = 'VALOR_PRECISAO', 'E22 valor > 99.999,99 no modo AUTO (y59_valor real): VALOR_PRECISAO', r::text) from a3;
create temp table a4 as select implantar(envelope('doc_a4', '{"dados":{"ecidade":{"modo_lancamento":"AUTO_FISCAL_LEGADO","fiscalproc":12345}}}')) as r;
select ok(r #>> '{dados,codigo}' = 'PROCDIVER_NAO_AUTORIZADA', 'E22 procedência fiscal fora da lista do DBA', r::text) from a4;
update fiscal.fiscalprocrec set y45_vlrfixo = true where y45_codtipo = 9901;
create temp table a5 as select implantar(envelope('doc_a5', '{"dados":{"ecidade":{"modo_lancamento":"AUTO_FISCAL_LEGADO","fiscalproc":9901}}}')) as r;
select ok(r #>> '{dados,codigo}' = 'CONFIG_FISCALPROC', 'E22 procedência com valor fixo (ignoraria o valor do DFP): CONFIG_FISCALPROC', r::text) from a5;
rollback;
