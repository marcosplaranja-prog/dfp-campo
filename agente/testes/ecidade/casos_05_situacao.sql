-- =============================================================================
-- Situação do débito (só leitura): E14, E15, E17-E21, E29, E32, E33, E34,
-- suspensão, bloqueio, transação somente leitura e proteção contra oráculo.
-- =============================================================================
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
select set_config('search_path', 'dfp_integracao_teste, ' || current_setting('search_path'), false) \g /dev/null

-- helper local: lança e devolve o numpre
create or replace function pg_temp.lancar(p_doc text, p_extra jsonb default '{}')
returns integer language plpgsql as $f$
declare r jsonb;
begin
  r := dfp_integracao_teste.implantar(dfp_integracao_teste.envelope(p_doc, p_extra));
  if r ->> 'ok' <> 'true' then raise exception 'lançamento falhou: %', r; end if;
  return (r #>> '{dados,numpre}')::integer;
end $f$;

-- ---------------------------------------------------------------- E14 / E15
begin;
create temp table n as select pg_temp.lancar('doc_s1') as np;
create temp table s1 as select situacao(np) as r from n;
select ok(r #>> '{dados,situacao}' = 'LANCADO' and not (r #>> '{dados,bloqueado}')::boolean and (r #>> '{dados,valor_atualizado,total}')::numeric = 2286.32,
          'E14 logo após o lançamento: LANCADO com valor atualizado', r::text) from s1;
select fc_teste_bloquear((select np from n)) \g /dev/null
select ok((situacao((select np from n)) #>> '{dados,bloqueado}')::boolean, 'numprebloqpag: sinal bloqueado=true sem mudar a situação');
select fc_teste_pagar((select np from n), date '2026-12-10', 15.40) \g /dev/null
create temp table s2 as select situacao(np) as r from n;
select ok(r #>> '{dados,situacao}' = 'PAGO' and r #>> '{dados,motivo_extincao}' = 'PAGAMENTO' and r #>> '{dados,pagamento,data}' = '2026-12-10'
          and (r #>> '{dados,pagamento,valor_total}')::numeric = 2301.72, 'E15 pago: PAGO com data e valor total (principal + juros)', r::text) from s2;
rollback;

-- ---------------------------------------------------------------- E17 / E18 / E32
begin;
create temp table n as select pg_temp.lancar('doc_s2') as np;
create temp table d as select fc_teste_inscrever_divida(np, date '2027-03-01', 12, 34) as coddiv from n;
create temp table s3 as select situacao(np) as r from n;
select ok(r #>> '{dados,situacao}' = 'DIVIDA_ATIVA' and (r #>> '{dados,divida,coddiv}')::int = (select coddiv from d)
          and r #>> '{dados,divida,dtinsc}' = '2027-03-01' and (r #>> '{dados,divida,livro}')::int = 12 and (r #>> '{dados,divida,folha}')::int = 34
          and jsonb_array_length(r #> '{dados,cadeia}') = 2 and jsonb_array_length(r #> '{dados,pendencias}') = 0,
          'E17 inscrição: DIVIDA_ATIVA com coddiv, dtinsc, livro, folha e cadeia [diverso, dívida]', r::text) from s3;
select fc_teste_emitir_cda((select coddiv from d)) \g /dev/null
create temp table s4 as select situacao(np) as r from n;
select ok(r #>> '{dados,situacao}' = 'DIVIDA_ATIVA' and (r #>> '{dados,cda,numero}') is not null and (r #>> '{dados,cda,data_emissao}') is not null,
          'E17 CDA: número (v14_certid) e data de emissão', r::text) from s4;
select fc_teste_ajuizar((select coddiv from d), '0012345-67.2027.8.19.0002') \g /dev/null
create temp table s5 as select situacao(np) as r from n;
select ok(r #>> '{dados,situacao}' = 'EXECUCAO_FISCAL' and (r #>> '{dados,execucao,inicial}') is not null
          and r #>> '{dados,execucao,processo_foro}' = '0012345-67.2027.8.19.0002', 'E18 ajuizamento: EXECUCAO_FISCAL com inicial e processo do foro', r::text) from s5;
-- E34 parcelamento da execução (termoini)
create temp table t as select fc_teste_parcelar_inicial((r #>> '{dados,execucao,inicial}')::int, 2) as parcel from s5;
create temp table s6 as select situacao(np) as r from n;
select ok(r #>> '{dados,situacao}' = 'PARCELADO' and (r #>> '{dados,parcelamento,termo}')::int = (select parcel from t),
          'E34 parcelamento da execução (termoini): PARCELADO', r::text) from s6;
rollback;

begin;
-- E32 dívida inscrita com procedência TRIBUTÁRIA (operador escolheu errado na tela)
create temp table n as select pg_temp.lancar('doc_s3') as np;
select fc_teste_inscrever_divida(np, current_date, 1, 1, 9902) from n \g /dev/null
create temp table s7 as select situacao(np) as r from n;
select ok(r #>> '{dados,situacao}' = 'DIVIDA_ATIVA' and r #> '{dados,pendencias}' @> '[{"codigo":"PROCEDENCIA_DIVIDA_INCOMPATIVEL"}]',
          'E32 DIVIDA_ATIVA com v01_proced tributária: pendência PROCEDENCIA_DIVIDA_INCOMPATIVEL', r::text) from s7;
rollback;

-- ---------------------------------------------------------------- E19 / E34 parcelamentos
begin;
create temp table n as select pg_temp.lancar('doc_s4') as np;
create temp table t as select fc_teste_parcelar(np, 3) as parcel from n;
create temp table s8 as select situacao(np) as r from n;
select ok(r #>> '{dados,situacao}' = 'PARCELADO' and (r #>> '{dados,parcelamento,parcelas}')::int = 3
          and (r #>> '{dados,parcelamento,parcelas_pagas}')::int = 0 and r #>> '{dados,parcelamento,situacao}' = 'ATIVO',
          'E19 parcelamento do diverso (termodiver, v07_situacao=1): PARCELADO', r::text) from s8;
select fc_teste_pagar_parcela((select v07_numpre from divida.termo where v07_parcel = (select parcel from t)), 1) \g /dev/null
select ok((situacao((select np from n)) #>> '{dados,parcelamento,parcelas_pagas}')::int = 1, 'E19 parcela paga contada no parcelamento');
-- E34 reparcelamento (situação 3 -> segue termoreparc)
create temp table t2 as select fc_teste_reparcelar((select parcel from t), 6) as parcel;
create temp table s9 as select situacao(np) as r from n;
select ok(r #>> '{dados,situacao}' = 'PARCELADO' and (r #>> '{dados,parcelamento,termo}')::int = (select parcel from t2)
          and (r #>> '{dados,parcelamento,origem_reparcelamento}')::int = (select parcel from t),
          'E34 reparcelamento (v07_situacao=3): segue termoreparc até o termo ativo', r::text) from s9;
select fc_teste_pagar((select v07_numpre from divida.termo where v07_parcel = (select parcel from t2))) \g /dev/null
create temp table s10 as select situacao(np) as r from n;
select ok(r #>> '{dados,situacao}' = 'PAGO', 'E19 todas as parcelas do termo vigente pagas: PAGO', r::text) from s10;
rollback;

begin;
create temp table n as select pg_temp.lancar('doc_s5') as np;
create temp table t as select fc_teste_parcelar(np, 2) as parcel from n;
select fc_teste_anular_parcelamento((select parcel from t)) \g /dev/null
create temp table s11 as select situacao(np) as r from n;
select ok(r #>> '{dados,situacao}' = 'LANCADO' and r #> '{dados,avisos}' @> '[{"codigo":"PARCELAMENTO_ROMPIDO"}]',
          'E34 parcelamento anulado (v07_situacao=2): volta à situação anterior com aviso', r::text) from s11;
-- parcelamento da DÍVIDA (termodiv)
create temp table d as select fc_teste_inscrever_divida(np, current_date, 1, 1) as coddiv from n;
create temp table t2 as select fc_teste_parcelar_divida(coddiv, 4) as parcel from d;
create temp table s12 as select situacao(np) as r from n;
select ok(r #>> '{dados,situacao}' = 'PARCELADO' and (r #>> '{dados,parcelamento,termo}')::int = (select parcel from t2)
          and (r #>> '{dados,divida,coddiv}')::int = (select coddiv from d), 'E34 parcelamento da dívida (termodiv): PARCELADO, com a dívida de origem', r::text) from s12;
select fc_teste_anular_parcelamento((select parcel from t2)) \g /dev/null
select ok((situacao((select np from n)) #>> '{dados,situacao}') = 'DIVIDA_ATIVA', 'E34 parcelamento da dívida anulado: volta a DIVIDA_ATIVA (rompido)');
rollback;

-- ---------------------------------------------------------------- E20 / E21 / suspensão / cancelamento na tela
begin;
create temp table n as select pg_temp.lancar('doc_s6') as np;
create temp table c as select fc_teste_cobranca_adm(np) as cod from n;
create temp table s13 as select situacao(np) as r from n;
select ok(r #>> '{dados,situacao}' = 'COBRANCA_ADMINISTRATIVA' and (r #>> '{dados,cobranca_adm,coddiver}')::int = (select cod from c)
          and jsonb_array_length(r #> '{dados,cadeia}') = 2, 'E20 cobrança administrativa: segue o numpre do novo diverso', r::text) from s13;
select fc_teste_inscrever_divida((r #>> '{dados,cobranca_adm,numpre}')::int, current_date, 2, 2) from s13 \g /dev/null
select ok((situacao((select np from n)) #>> '{dados,situacao}') = 'DIVIDA_ATIVA', 'E20 cobrança administrativa inscrita em dívida: DIVIDA_ATIVA (cadeia de 3)');
rollback;
begin;
create temp table n as select pg_temp.lancar('doc_s7') as np;
select fc_teste_prescrever(np) from n \g /dev/null
create temp table s14 as select situacao(np) as r from n;
select ok(r #>> '{dados,situacao}' = 'EXTINTO' and r #>> '{dados,motivo_extincao}' = 'PRESCRICAO', 'E21 prescrição: EXTINTO (PRESCRICAO)', r::text) from s14;
rollback;
begin;
create temp table n as select pg_temp.lancar('doc_s8') as np;
select fc_teste_suspender(np) from n \g /dev/null
create temp table s15 as select situacao(np) as r from n;
select ok(r #>> '{dados,situacao}' = 'SUSPENSO_JUDICIAL', 'suspensão ativa (arresusp + suspensao.ar18_situacao=1): SUSPENSO_JUDICIAL', r::text) from s15;
rollback;

-- ---------------------------------------------------------------- E29 troca de titular (E4)
begin;
create temp table n as select pg_temp.lancar('doc_s9', '{"dados":{"sujeito_passivo":{"natureza":"PJ","nome":"Comercio de Teste DFP Ltda","cpf_cnpj":"99000001000101","inscricao_municipal":"99001"},"ecidade":{"origem_preferida":"INSCRICAO_SE_TITULAR"}}}') as np;
select ok((situacao((select np from n)) #> '{dados,pendencias}') = '[]'::jsonb, 'E29 antes da troca: sem pendência');
select fc_teste_trocar_titular(99001, 990002) \g /dev/null
select ok((select k00_numcgm from caixa.arrecad where k00_numpre = (select np from n)) = 990002, 'E29 o gatilho oficial moveu o débito para o novo titular (o risco)');
create temp table s16 as select situacao(np) as r from n;
select ok(r #> '{dados,pendencias}' @> '[{"codigo":"TITULAR_ALTERADO","numcgm_autuado":990001,"numcgm_atual":990002}]',
          'E29 TITULAR_ALTERADO detectado (pendência humana, bloqueia CDA no DFP)', r::text) from s16;
rollback;

-- ---------------------------------------------------------------- E33 fc_calcula indisponível (E9)
begin;
create temp table n as select pg_temp.lancar('doc_s10') as np;
select dfp_integracao_teste.sessao() \g /dev/null
select ok((dfp_integracao.fc_interpretar_calcula(fc_calcula((select np from n), 1, 1, current_date, current_date, extract(year from current_date)::int)))
            ->> 'aviso' = 'CALCULO_INDISPONIVEL_9', 'E33 retorno real da PL com código 9 (receita errada): valor nulo + CALCULO_INDISPONIVEL_9');
update caixa.tabrec set k02_codjm = 62 where k02_codigo = 9901;    -- regra com correção por INPC sem inflator cadastrado
set local dfp_integracao.agora_teste = '2027-06-01 12:00:00-03';
create temp table s17 as select situacao(np) as r from n;
select ok(r #>> '{dados,situacao}' = 'LANCADO' and not (r -> 'dados' ? 'valor_atualizado')
          and r #> '{dados,avisos}' @> '[{"codigo":"CALCULO_INDISPONIVEL_INFLATOR"}]',
          'E33 correção indisponível (inflator ausente, PL devolve -1): sem valor_atualizado (nunca 0,00) e com aviso', r::text) from s17;
rollback;

-- ---------------------------------------------------------------- oráculo e débito inexistente
begin;
create temp table so as select situacao((select min(k00_numpre) from caixa.arrecad where not exists (select 1 from diversos.diversos where dv05_numpre = k00_numpre))) as r;
select ok(r #>> '{dados,codigo}' = 'NAO_ENCONTRADO', 'débito que não é do DFP: NAO_ENCONTRADO (a função não vira oráculo financeiro)', r::text) from so;
create temp table so2 as select situacao(999999999) as r;
select ok(r #>> '{dados,codigo}' = 'NAO_ENCONTRADO', 'numpre inexistente: NAO_ENCONTRADO', r::text) from so2;
rollback;
