-- =============================================================================
-- DFP Campo - desinstalação do pacote dfp_integracao do banco do e-Cidade
-- Arquivo: agente/sql/desinstalar.sql
--
--   psql -d <banco_ecidade> -v ON_ERROR_STOP=1 -f desinstalar.sql
--
-- Remove o esquema dfp_integracao (funções, vínculos, trilha) e os papéis
-- dfp_agente e dfp_integracao_dono. NÃO toca em nenhum débito lançado: diversos,
-- arrecad, arrehist, cancdebitos e autos continuam no e-Cidade (o marcador
-- [DFP:<id>] no dv05_obs/y50_obs preserva a origem).
--
-- Antes de rodar, guarde a tabela de vínculos (prova da origem de cada débito):
--   \copy dfp_integracao.vinculo to 'vinculos_dfp.csv' csv header
-- =============================================================================

begin;
set local client_min_messages = warning;

do $des$
declare
  r record;
begin
  -- encerra conexões do agente (o papel não pode cair com sessões abertas)
  perform pg_terminate_backend(pid) from pg_stat_activity
   where usename = 'dfp_agente' and pid <> pg_backend_pid();

  if exists (select 1 from pg_roles where rolname = 'dfp_agente') then
    execute format('revoke connect on database %I from dfp_agente', current_database());
    if to_regnamespace('dfp_integracao') is not null then
      execute 'revoke all on all functions in schema dfp_integracao from dfp_agente';
      execute 'revoke usage on schema dfp_integracao from dfp_agente';
    end if;
    execute format('alter role dfp_agente in database %I reset all', current_database());
    -- o papel é do cluster: só é removido se não tiver objetos/privilégios em outro banco
    begin
      execute 'drop role dfp_agente';
    exception when dependent_objects_still_exist then
      -- o papel é do cluster: outro banco (ex.: homologação) ainda usa o pacote;
      -- fica, mas sem nenhum privilégio neste banco
      raise warning 'dfp_agente tem privilégios em outro banco do cluster; papel mantido, sem acesso a este banco';
    end;
  end if;

  if to_regnamespace('dfp_integracao') is not null then
    execute 'drop schema dfp_integracao cascade';
  end if;

  if exists (select 1 from pg_roles where rolname = 'dfp_integracao_dono') then
    -- remove só os privilégios concedidos a ele neste banco (os débitos não são do papel)
    execute 'drop owned by dfp_integracao_dono';
    begin
      execute 'drop role dfp_integracao_dono';
    exception when dependent_objects_still_exist then
      raise warning 'dfp_integracao_dono tem privilégios em outro banco do cluster; papel mantido';
    end;
  end if;
end $des$;

commit;
select 'dfp_integracao removido; débitos lançados preservados' as resultado;
