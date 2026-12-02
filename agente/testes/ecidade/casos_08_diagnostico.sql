-- =============================================================================
-- Diagnóstico / preflight (§4.5): E24, E31 (diagnóstico), E10 (detecção de
-- versão), E20 (versão do PostgreSQL), segurança (E1) e privilégios do dono
-- =============================================================================
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
select set_config('search_path', 'dfp_integracao_teste, ' || current_setting('search_path'), false) \g /dev/null

create or replace function pg_temp.diag(p jsonb default '{}')
returns jsonb language sql as $f$
  select dfp_integracao_teste.agente(format('select dfp_integracao.fc_diagnostico(%L::jsonb)', p::text)) -> 'dados'
$f$;
create or replace function pg_temp.tem_falha(p jsonb, p_cod text)
returns boolean language sql as $f$ select exists (select 1 from jsonb_array_elements(p -> 'falhas') f where f ->> 'codigo' = p_cod) $f$;

-- ---------------------------------------------------------------- instalação limpa
create temp table d0 as select pg_temp.diag() as d;
select ok((d ->> 'ok')::boolean and jsonb_array_length(d -> 'falhas') = 0, 'diagnóstico de uma instalação correta: ok=true, sem falhas', (d -> 'falhas')::text) from d0;
select ok(d ->> 'versao_pacote' = '1.0.0' and (d ->> 'pg_versao_num')::int >= 90500 and d ->> 'standard_conforming_strings' = 'off'
          and d ->> 'encoding' = 'LATIN1' and (d #>> '{gatilhos,tg_arrecad_inc}')::boolean and (d #>> '{gatilhos,tg_arrecad_informacaodebito}')::boolean,
          'E20 versão do pacote, PostgreSQL >= 9.5, scs=off, LATIN1, gatilhos de arrecad ativos') from d0;
select ok(jsonb_typeof(d -> 'fingerprints') = 'object' and length(d #>> '{fingerprints,"fc_geraarrecad(integer,integer,boolean,integer,boolean)"}') = 64,
          'fingerprint sha256 de pg_get_functiondef das PLs oficiais') from d0;
select ok(d #>> '{colunas,dv05_login}' = case when to_regclass('caixa.vinculoreceitaprocedencia') is null then 'false' else 'true' end
          and d #>> '{colunas,vinculoreceitaprocedencia}' = case when to_regclass('caixa.vinculoreceitaprocedencia') is null then 'false' else 'true' end
          and d #>> '{colunas,k03_tipoinscricao}' = case when to_regclass('caixa.vinculoreceitaprocedencia') is null then 'false' else 'true' end,
          'D3/E10 detecção de versão: dv05_login, dv05_depto, k03_tipoinscricao e vinculoreceitaprocedencia', (d -> 'colunas')::text) from d0;
select ok(d ->> 'ultima_migracao' = (select max(migration) from public.migrations), 'E10 última migração aplicada no banco aparece no diagnóstico') from d0;
select ok(jsonb_array_length(d -> 'procdivers') >= 1 and d -> 'procdivers' @> '[{"dv09_procdiver":9901,"k03_tipo":7,"v03_tributaria":2}]'
          and d -> 'departamentos' @> '[{"coddepto":9901}]', '§4.2 listas para os seletores do DFP (procdiver com k03_tipo e v03_tributaria, departamentos)') from d0;
select ok(d #> '{configuracao,encargos}' @> '[{"receita":9901,"regra_vigente":true}]', 'J2 regra de juros/multa vigente da receita exibida para a Fazenda confirmar') from d0;
select ok(not (d #>> '{seguranca,dono_superusuario}')::boolean and jsonb_array_length(d #> '{seguranca,execute_public}') = 0
          and jsonb_array_length(d #> '{seguranca,agente_create}') = 0 and jsonb_array_length(d #> '{seguranca,agente_tabelas}') = 0,
          'E1 bloco de segurança limpo') from d0;
select ok(d ? 'agora_servidor' and d ? 'hoje_local', 'E18 hora do servidor no diagnóstico (desvio de relógio)') from d0;

-- ---------------------------------------------------------------- E24 fingerprint e gatilho
begin;
create temp table fp as select d -> 'fingerprints' as f from d0;
create temp table d1 as select pg_temp.diag(jsonb_build_object('fingerprints_aprovados', f)) as d from fp;
select ok((d ->> 'ok')::boolean and not pg_temp.tem_falha(d, 'FINGERPRINT_DIVERGENTE') and not (d -> 'avisos') @> '[{"codigo":"FINGERPRINTS_NAO_APROVADOS"}]',
          'E24 fingerprints aprovados iguais: ok') from d1;
-- atualização do e-Cidade altera fc_geraarrecad
do $alt$
declare v text;
begin
  v := pg_get_functiondef('public.fc_geraarrecad(integer,integer,boolean,integer)'::regprocedure);
  execute replace(v, 'select fc_geraarrecad($1, $2, $3, $4, false);', 'select fc_geraarrecad($1, $2, $3, $4, false); -- alterada');
end $alt$;
create temp table d2 as select pg_temp.diag(jsonb_build_object('fingerprints_aprovados', f)) as d from fp;
select ok(not (d ->> 'ok')::boolean and pg_temp.tem_falha(d, 'FINGERPRINT_DIVERGENTE')
          and (d -> 'falhas') @> '[{"codigo":"FINGERPRINT_DIVERGENTE","funcao":"fc_geraarrecad(integer,integer,boolean,integer)"}]',
          'E24 fc_geraarrecad alterada: ok=false com FINGERPRINT_DIVERGENTE da função', (d -> 'falhas')::text) from d2;
rollback;
begin;
alter table caixa.arrecad disable trigger tg_arrecad_inc;
create temp table d3 as select pg_temp.diag() as d;
select ok(not (d ->> 'ok')::boolean and pg_temp.tem_falha(d, 'GATILHO_AUSENTE_OU_DESABILITADO'), 'E24 tg_arrecad_inc desabilitado: ok=false', (d -> 'falhas')::text) from d3;
rollback;

-- ---------------------------------------------------------------- E31 configuração da procedência
begin;
insert into diversos.procdiver (dv09_procdiver, dv09_descra, dv09_descr, dv09_receit, dv09_hist, dv09_proced, dv09_tipo, dv09_instit, dv09_cobranca)
values (9907, 'MESMA RECEITA', 'OUTRA PROCDIVER NA MESMA RECEITA', 9901, 9901, 9901, 9901, 1, false);
create temp table d4 as select pg_temp.diag() as d;
select ok(not (d ->> 'ok')::boolean and pg_temp.tem_falha(d, 'CONFIG_PROCDIVER'), 'E31 diagnóstico: receita compartilhada bloqueia a ativação', (d -> 'falhas')::text) from d4;
rollback;
begin;
do $v$
begin
  if to_regclass('caixa.vinculoreceitaprocedencia') is not null then
    execute 'delete from caixa.vinculoreceitaprocedencia where k202_receita = 9901';
  else
    perform dfp_integracao.fc_configurar('{"procedencia_divida_manual_aceita": false}');
  end if;
end $v$;
create temp table d5 as select pg_temp.diag() as d;
select ok(not (d ->> 'ok')::boolean and (pg_temp.tem_falha(d, 'CONFIG_PROCED_TRIBUTARIA') or pg_temp.tem_falha(d, 'PROCEDENCIA_DIVIDA_MANUAL')),
          'E31 diagnóstico: sem vínculo receita->procedência de dívida (ou sem procedimento manual) bloqueia', (d -> 'falhas')::text) from d5;
rollback;

-- ---------------------------------------------------------------- segurança e configuração
begin;
grant create on schema public to dfp_agente;
create temp table d6 as select pg_temp.diag() as d;
select ok(not (d ->> 'ok')::boolean and pg_temp.tem_falha(d, 'AGENTE_COM_CREATE'), 'E1 agente com CREATE num esquema do search_path: falha AGENTE_COM_CREATE', (d -> 'falhas')::text) from d6;
rollback;
begin;
grant select on caixa.arrecad to dfp_agente;
create temp table d7 as select pg_temp.diag() as d;
select ok(pg_temp.tem_falha(d, 'AGENTE_COM_ACESSO_A_TABELAS'), 'E26 agente com SELECT em arrecad: falha', (d -> 'falhas')::text) from d7;
rollback;
begin;
revoke insert on caixa.arreinstit from dfp_integracao_dono;
create temp table d8 as select pg_temp.diag() as d;
select ok(pg_temp.tem_falha(d, 'PRIVILEGIO_FALTANDO')
          and (d -> 'falhas') @> '[{"codigo":"PRIVILEGIO_FALTANDO","itens":[{"objeto":"caixa.arreinstit","privilegio":"INSERT","grant":"grant insert on table caixa.arreinstit to dfp_integracao_dono;"}]}]',
          'E1 privilégio que a PL oficial exige e o dono não tem: PRIVILEGIO_FALTANDO com o GRANT pronto', (d -> 'falhas')::text) from d8;
-- e o lançamento falha de forma legível, sem deixar nada
create temp table e8 as select implantar(envelope('doc_d8')) as r;
select ok(r #>> '{dados,codigo}' = 'PRIVILEGIO_INSUFICIENTE' and not exists (select 1 from diversos.diversos where strpos(dv05_obs, '[DFP:doc_d8]') > 0),
          'E1 sem o privilégio, o lançamento é recusado com PRIVILEGIO_INSUFICIENTE e nada gravado', r::text) from e8;
rollback;
begin;
alter role dfp_integracao_dono superuser;
alter function dfp_integracao.fc_versao() reset search_path;
grant execute on function dfp_integracao.fc_versao() to public;
create temp table d9 as select pg_temp.diag() as d;
select ok(pg_temp.tem_falha(d, 'DONO_SUPERUSUARIO') and pg_temp.tem_falha(d, 'SEARCH_PATH_NAO_FIXO') and pg_temp.tem_falha(d, 'EXECUTE_PUBLIC'),
          'E26b diagnóstico acusa dono superusuário, função sem search_path fixo e EXECUTE para PUBLIC', (d -> 'falhas')::text) from d9;
rollback;
begin;
delete from dfp_integracao.parametro where chave in ('tenant_id', 'instit');
create temp table d10 as select pg_temp.diag() as d;
select ok(pg_temp.tem_falha(d, 'CONFIG_AUSENTE'), 'diagnóstico sem configuração do DBA: CONFIG_AUSENTE') from d10;
rollback;
begin;
update configuracoes.db_usuarios set usuarioativo = 0 where id_usuario = 9901;
create temp table d11 as select pg_temp.diag() as d;
select ok(pg_temp.tem_falha(d, 'USUARIO_INVALIDO'), 'diagnóstico: usuário técnico inativo') from d11;
rollback;
-- fc_configurar valida a fronteira de confiança
do $c$
declare k text;
begin
  foreach k in array array['{"instit": 999}', '{"id_usuario": 999999}', '{"procdiver_permitidas": [123456]}',
                           '{"fuso": "Lua/Base"}', '{"chave_inexistente": 1}', '{"tenant_id": "Tenant Invalido"}',
                           '{"modos_permitidos": ["AUTO_FISCAL_NOVO"]}', '{"coddepto": 1, "instit": 2}'] loop
    begin
      perform dfp_integracao.fc_configurar(k::jsonb);
      raise exception 'FALHA - fc_configurar aceitou %', k;
    exception when raise_exception then
      if sqlerrm like 'FALHA%' then raise; end if;
    end;
  end loop;
end $c$;
select ok(true, 'E2 fc_configurar recusa instituição, usuário, procdiver, fuso, chave, tenant, modo e departamento inválidos');
