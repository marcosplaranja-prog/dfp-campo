-- =============================================================================
-- E37 (CRITICA E13): a checagem de duplicidade não varre diversos.
-- Carrega 10^6 diversos (e arrenumcgm) numa transação desfeita no fim e confere
-- o PLANO da consulta exata do pacote (corpo copiado de
-- dfp_integracao.fc_diverso_marcado para uma função SQL "inlinável").
-- =============================================================================
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
select set_config('search_path', 'dfp_integracao_teste, ' || current_setting('search_path'), false) \g /dev/null

begin;
-- carga em massa: dispensa só as FKs (replica), sem gatilhos do e-Cidade
set local session_replication_role = replica;
insert into diversos.diversos (dv05_coddiver, dv05_numcgm, dv05_dtinsc, dv05_exerc, dv05_numpre, dv05_vlrhis, dv05_procdiver, dv05_numtot,
                               dv05_privenc, dv05_provenc, dv05_diaprox, dv05_oper, dv05_valor, dv05_obs, dv05_instit)
select 90000000 + g, 2000000 + (g % 200000), current_date - (g % 900), 2026, 90000000 + g, 100, (array[21, 22, 23, 9901])[1 + g % 4], 1,
       current_date, current_date, 1, current_date, 100, 'CARGA DE TESTE ' || g || case when g % 1000 = 0 then ' [DFP:carga_' || g || ']' else '' end, 1
  from generate_series(1, 1000000) g;
insert into caixa.arrenumcgm (k00_numcgm, k00_numpre)
select 2000000 + (g % 200000), 90000000 + g from generate_series(1, 1000000) g;
set local session_replication_role = origin;
analyze diversos.diversos;
analyze caixa.arrenumcgm;
select ok((select count(*) from diversos.diversos) >= 1000000, 'E37 10^6 diversos carregados');

do $c$
declare v text;
begin
  select prosrc into v from pg_proc where oid = 'dfp_integracao.fc_diverso_marcado(integer,integer[],text)'::regprocedure;
  execute format('create function pg_temp.dup_teste(p_numcgm integer, p_procdivers integer[], p_marcador text)
                    returns table (coddiver integer, numpre integer) language sql stable as %L', v);
end $c$;
create temp table plano (p json);
do $e$
declare j json;
begin
  execute 'explain (format json, costs off) select * from pg_temp.dup_teste(2000123, array[9901], ''[DFP:doc_x]'')' into j;
  insert into plano values (j);
end $e$;
select ok(not jsonb_path_exists(p::jsonb, '$.** ? (@."Node Type" == "Function Scan")'),
          'E37 a consulta de duplicidade foi expandida no plano (comparação válida)', p::text) from plano;
select ok(jsonb_path_exists(p::jsonb, '$.** ? (@."Relation Name" == "diversos" && @."Node Type" starts with "Index")')
          and not jsonb_path_exists(p::jsonb, '$.** ? (@."Node Type" == "Seq Scan" && @."Relation Name" == "diversos")'),
          'E37 duplicidade sem Seq Scan em diversos (arrenumcgm por CGM -> diversos por numpre)', p::text) from plano;
-- a função real responde e encontra um diverso marcado sem vínculo
select ok((select count(*) from dfp_integracao.fc_diverso_marcado(2000000 + (3000 % 200000), array[21, 22, 23, 9901], '[DFP:carga_3000]')) = 1,
          'E37 a checagem real encontra o diverso marcado sem vínculo');
-- reconciliação diária: filtra por procdiver e data (E13)
create temp table plano2 (p json);
do $e$
declare j json;
begin
  execute 'explain (format json, costs off) select d.dv05_coddiver from diversos.diversos d where d.dv05_procdiver = any (array[9901])
             and d.dv05_dtinsc >= current_date - 400 and strpos(d.dv05_obs, ''[DFP:'') > 0' into j;
  insert into plano2 values (j);
end $e$;
select ok(not jsonb_path_exists(p::jsonb, '$.** ? (@."Node Type" == "Seq Scan" && @."Relation Name" == "diversos")'),
          'E13 reconciliação: busca por procdiver (índice) e data, sem varrer diversos inteiro', p::text) from plano2;
-- o lançamento real com 10^6 linhas continua rápido
create temp table t0 as select clock_timestamp() as t;
create temp table e37 as select implantar(envelope('doc_e37')) as r;
select ok(r ->> 'ok' = 'true' and clock_timestamp() - (select t from t0) < interval '5 seconds', 'E37 lançamento com 10^6 diversos em menos de 5 s',
          (clock_timestamp() - (select t from t0))::text) from e37;
rollback;
