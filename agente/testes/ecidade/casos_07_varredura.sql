-- =============================================================================
-- Varredura (E27), reconciliação (E28), verificação de contribuinte e vínculo
-- de lançamento manual (modo MANUAL, F10)
-- =============================================================================
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
select set_config('search_path', 'dfp_integracao_teste, ' || current_setting('search_path'), false) \g /dev/null

create or replace function pg_temp.lancar(p_doc text, p_extra jsonb default '{}')
returns integer language plpgsql as $f$
declare r jsonb;
begin
  r := dfp_integracao_teste.implantar(dfp_integracao_teste.envelope(p_doc, p_extra));
  if r ->> 'ok' <> 'true' then raise exception 'lançamento falhou: %', r; end if;
  return (r #>> '{dados,numpre}')::integer;
end $f$;
create or replace function pg_temp.varrer()
returns jsonb language sql as $f$
  select dfp_integracao_teste.agente('select coalesce(jsonb_agg(x), ''[]''::jsonb) from dfp_integracao.fc_varrer_situacoes(500) x')
$f$;

-- ---------------------------------------------------------------- E27
begin;
update dfp_integracao.vinculo set verificado_em = now() where verificado_em is null;   -- isola dos vínculos de outros casos
create temp table n as select pg_temp.lancar('doc_v1') as a, pg_temp.lancar('doc_v2') as b;
create temp table v2 as select pg_temp.varrer() as r;
select ok(r = '[]'::jsonb, 'E27 varredura sem mudança: nada a enviar (a situação inicial foi registrada no lançamento)', r::text) from v2;
select ok((select bool_and(situacao_hash is not null and verificado_em is not null) from dfp_integracao.vinculo where documento_id in ('doc_v1', 'doc_v2')),
          'E27 o vínculo nasce com o hash da situação');
set local dfp_integracao.agora_teste = '2027-02-01 12:00:00-03';   -- valor atualizado muda; situação não
create temp table v2b as select pg_temp.varrer() as r;
select ok(r = '[]'::jsonb, 'E27 só o valor atualizado mudou: nada a enviar (sem retorno diário)', r::text) from v2b;
select fc_teste_pagar(a) from n \g /dev/null
create temp table v3 as select pg_temp.varrer() as r;
select ok(jsonb_array_length(r) = 1 and r -> 0 ->> 'documento_id' = 'doc_v1' and (r -> 0 ->> 'versao_externa')::int = 2
          and r -> 0 #>> '{dados,situacao}' = 'PAGO' and r -> 0 ->> 'chave_idempotencia' = 'niteroi-rj:doc_v1:ecidade.situacao:2',
          'E27 com mudança: 1 retorno com versao_externa+1 e chave estável', r::text) from v3;
create temp table v4 as select pg_temp.varrer() as r;
select ok(r = '[]'::jsonb, 'E27 terminal (PAGO) sai da varredura', r::text) from v4;
rollback;

-- ---------------------------------------------------------------- E28 reconciliação
begin;
create temp table n as select pg_temp.lancar('doc_r1') as a, pg_temp.lancar('doc_r2') as b;
-- lançamento manual na tela com o marcador de um documento do DFP, sem vínculo
select dfp_integracao_teste.sessao() \g /dev/null
create temp table man as select nextval('caixa.numpref_k03_numpre_seq')::int as np, nextval('diversos.diversos_dv05_coddiver_seq')::int as cod;
insert into diversos.diversos (dv05_coddiver, dv05_numcgm, dv05_dtinsc, dv05_exerc, dv05_numpre, dv05_vlrhis, dv05_procdiver, dv05_numtot,
                               dv05_privenc, dv05_provenc, dv05_diaprox, dv05_oper, dv05_valor, dv05_obs, dv05_instit)
select cod, 990002, current_date, 2026, np, 10, 9901, 1, current_date + 30, current_date + 30, 1, current_date, 10, 'TELA [DFP:doc_manual]', 1 from man;
select fc_geraarrecad(7, (select np from man), true, 2) \g /dev/null
-- valor alterado na tela (dvr3_diversos006) no doc_r2
update diversos.diversos set dv05_vlrhis = 999.99, dv05_valor = 999.99 where dv05_numpre = (select b from n);
create temp table rc as select agente(format('select dfp_integracao.fc_reconciliar(%L::jsonb)', jsonb_build_object(
    'versao', 2, 'evento_uuid', gen_random_uuid(), 'evento', 'ecidade.reconciliacao_solicitada', 'tenant_id', 'niteroi-rj',
    'chave_idempotencia', 'niteroi-rj::ecidade.reconciliacao:2026-12-01',
    'dados', jsonb_build_object('itens', jsonb_build_array(
        jsonb_build_object('documento_id', 'doc_r1', 'numpre', (select a from n), 'versao_externa', 0),
        jsonb_build_object('documento_id', 'doc_r2', 'numpre', (select b from n), 'versao_externa', 1),
        jsonb_build_object('documento_id', 'doc_fantasma', 'numpre', 987654321, 'versao_externa', 1))))::text)) as r;
select ok(r ->> 'evento' = 'ecidade.reconciliacao_resultado' and (r #>> '{dados,total}')::int = 3, 'E28 reconciliação processa o lote', r::text) from rc;
select ok(r #> '{dados,divergencias}' @> '[{"tipo":"SO_NO_ECIDADE","documento_id":"doc_manual"}]', 'E28 diverso com [DFP:x] sem vínculo: SO_NO_ECIDADE', r::text) from rc;
select ok(r #> '{dados,divergencias}' @> '[{"tipo":"SO_NO_DFP","documento_id":"doc_fantasma"}]', 'E28 vínculo do DFP sem débito no e-Cidade: SO_NO_DFP', r::text) from rc;
select ok(r #> '{dados,divergencias}' @> '[{"tipo":"VALOR_DIFERENTE","documento_id":"doc_r2"}]', 'E28 valor alterado na tela: VALOR_DIFERENTE', r::text) from rc;
select ok(r #> '{dados,divergencias}' @> '[{"tipo":"SITUACAO_DIFERENTE","documento_id":"doc_r1"}]', 'E28 versão externa do DFP atrasada: SITUACAO_DIFERENTE', r::text) from rc;
rollback;

-- ---------------------------------------------------------------- verificação de contribuinte
begin;
create or replace function pg_temp.verificar(p_doc text)
returns jsonb language sql as $f$
  select dfp_integracao_teste.agente(format('select dfp_integracao.fc_verificar_contribuinte(%L::jsonb)', jsonb_build_object(
    'versao', 2, 'evento_uuid', gen_random_uuid(), 'evento', 'contribuinte.verificar', 'tenant_id', 'niteroi-rj',
    'entidade', jsonb_build_object('tipo', 'documento', 'id', 'doc_cv'), 'chave_idempotencia', 'niteroi-rj:doc_cv:contribuinte.verificar:v1',
    'dados', jsonb_build_object('schema', 'dfp.contribuinte.verificar/2', 'sujeito_passivo', jsonb_build_object('cpf_cnpj', p_doc),
                                'ecidade', jsonb_build_object('instit', 1, 'id_usuario', 9901)))::text))
$f$;
create temp table cgm_antes as select count(*) as n from protocolo.cgm;
select ok((pg_temp.verificar('99.000.001/0001-01') #>> '{dados,situacao}') = 'ENCONTRADO'
          and (pg_temp.verificar('99000001000101') #> '{dados,inscricoes_ativas}') @> '[{"q02_inscr":99001}]', 'verificar: ENCONTRADO com inscrições ativas');
select ok((pg_temp.verificar('99000000211') #>> '{dados,situacao}') = 'AMBIGUO' and jsonb_array_length(pg_temp.verificar('99000000211') #> '{dados,candidatos}') = 2,
          'verificar: AMBIGUO com candidatos');
select ok(not ((pg_temp.verificar('99000000211') #> '{dados,candidatos,0}') ?| array['z01_ender', 'z01_email', 'z01_telef', 'endereco', 'email']),
          'verificar: candidatos minimizados (sem endereço, e-mail ou telefone - LGPD)');
select ok((pg_temp.verificar('99000000645') #>> '{dados,situacao}') = 'NAO_ENCONTRADO', 'verificar: NAO_ENCONTRADO');
select ok((pg_temp.verificar('12ABC34501DE35') #>> '{dados,motivo}') = 'CNPJ_ALFANUMERICO_SEM_SUPORTE_ECIDADE'
          and (pg_temp.verificar('123') #>> '{dados,situacao}') = 'SEM_SUPORTE', 'verificar: SEM_SUPORTE (alfanumérico, inválido)');
select ok((select count(*) from protocolo.cgm) = (select n from cgm_antes), 'verificar: não cria CGM');
select ok((select count(*) from dfp_integracao.consulta_log where funcao = 'fc_verificar_contribuinte' and documento = '99000000645') >= 1,
          'E2 verificar: consulta registrada com o documento consultado');
select dfp_integracao.fc_configurar('{"limite_consultas_hora": 3}') \g /dev/null
select ok((pg_temp.verificar('99000000130') #>> '{dados,codigo}') = 'LIMITE_CONSULTAS'
          and not (pg_temp.verificar('99000000130') #>> '{dados,definitivo}')::boolean, 'E2 limite de consultas por hora (oráculo de CPF): LIMITE_CONSULTAS, não definitivo');
rollback;

-- ---------------------------------------------------------------- vínculo manual (modo MANUAL, F10)
begin;
select dfp_integracao_teste.sessao() \g /dev/null
create temp table man as select nextval('caixa.numpref_k03_numpre_seq')::int as np, nextval('diversos.diversos_dv05_coddiver_seq')::int as cod;
insert into diversos.diversos (dv05_coddiver, dv05_numcgm, dv05_dtinsc, dv05_exerc, dv05_numpre, dv05_vlrhis, dv05_procdiver, dv05_numtot,
                               dv05_privenc, dv05_provenc, dv05_diaprox, dv05_oper, dv05_valor, dv05_obs, dv05_instit)
select cod, 990002, current_date, 2026, np, 300, 9901, 1, current_date + 30, current_date + 30, 1, current_date, 300, 'GUIA DE IMPLANTACAO AI 7/2026 [DFP:doc_m1]', 1 from man;
select fc_geraarrecad(7, (select np from man), true, 2) \g /dev/null
create or replace function pg_temp.vincular(p_doc text, p_np integer)
returns jsonb language sql as $f$
  select dfp_integracao_teste.agente(format('select dfp_integracao.fc_vincular_lancamento_manual(%L::jsonb)', jsonb_build_object(
    'versao', 2, 'evento_uuid', gen_random_uuid(), 'evento', 'ecidade.vinculo_manual_solicitado', 'tenant_id', 'niteroi-rj',
    'entidade', jsonb_build_object('tipo', 'documento', 'id', p_doc), 'chave_idempotencia', 'niteroi-rj:' || p_doc || ':ecidade.vinculo_manual:v1',
    'dados', jsonb_build_object('versao_constituicao', 1, 'numpre', p_np))::text))
$f$;
create temp table m1 as select pg_temp.vincular('doc_m1', np) as r from man;
select ok(r ->> 'evento' = 'ecidade.situacao_atualizada' and r #>> '{dados,situacao}' = 'LANCADO', 'F10 numpre informado pela Fazenda: vínculo manual + situação LANCADO', r::text) from m1;
select ok(exists (select 1 from dfp_integracao.vinculo where documento_id = 'doc_m1' and modo = 'MANUAL' and numpre = (select np from man) and valor = 300),
          'F10 vínculo MANUAL gravado (entra na varredura)');
create temp table m2 as select pg_temp.vincular('doc_outro', np) as r from man;
select ok(r #>> '{dados,codigo}' in ('NAO_ENCONTRADO', 'DUPLICIDADE_SUSPEITA'), 'F10 numpre sem o marcador do documento informado é recusado', r::text) from m2;
create temp table m3 as select pg_temp.vincular('doc_m1', np) as r from man;
select ok(r ->> 'evento' = 'ecidade.situacao_atualizada', 'F10 vínculo manual repetido é idempotente', r::text) from m3;
rollback;
