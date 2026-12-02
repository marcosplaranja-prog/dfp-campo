-- =============================================================================
-- DFP Campo - papel de banco do agente (dfp-agente) no e-Cidade
-- Arquivo: agente/sql/papeis.sql
--
-- Executar DEPOIS de dfp_integracao_ecidade.sql, como superusuário (DBA):
--
--   psql -d <banco_ecidade> -v ON_ERROR_STOP=1 -v senha_agente="<senha forte>" -f papeis.sql
--
-- A senha NUNCA fica neste arquivo: vem da variável do psql (ou do cofre do
-- município). Mínimo de 16 caracteres; troque-a anualmente (valid until).
--
-- O papel dfp_agente:
--   * só faz LOGIN e EXECUTE nas funções da API do esquema dfp_integracao;
--   * não lê nem grava nenhuma tabela (nem do e-Cidade, nem do pacote);
--   * não herda papéis (noinherit) e não é membro de nenhum;
--   * no máximo 3 conexões; statement_timeout 60 s; lock_timeout 10 s;
--   * standard_conforming_strings = off (exigência das PLs do e-Cidade).
--
-- Recomendações para o pg_hba.conf (CRITICA E18), fora deste arquivo:
--   hostssl <banco> dfp_agente <IP do agente>/32 scram-sha-256
-- e no agente: sslmode=verify-full.
-- =============================================================================

\if :{?senha_agente}
\else
  \echo 'ERRO: informe a senha com -v senha_agente="..." (nunca grave a senha em arquivo)'
  \quit
\endif

begin;
-- a senha não vai para o log do servidor nem para a saída do psql
set local log_statement = 'none';
set local log_min_duration_statement = -1;
select set_config('dfp.senha_agente', :'senha_agente', true) \g /dev/null

do $papel$
declare
  v_senha text := current_setting('dfp.senha_agente');
  v_validade text := to_char(now() + interval '1 year', 'YYYY-MM-DD');
begin
  if length(v_senha) < 16 then
    raise exception 'papeis.sql: a senha do agente precisa ter pelo menos 16 caracteres';
  end if;
  if to_regnamespace('dfp_integracao') is null then
    raise exception 'papeis.sql: instale antes o pacote dfp_integracao_ecidade.sql';
  end if;
  if not exists (select 1 from pg_roles where rolname = 'dfp_agente') then
    execute format('create role dfp_agente login noinherit nosuperuser nocreatedb nocreaterole noreplication password %L', v_senha);
  else
    execute format('alter role dfp_agente login noinherit nosuperuser nocreatedb nocreaterole noreplication password %L', v_senha);
  end if;
  execute format('alter role dfp_agente connection limit 3 valid until %L', v_validade);
  execute format('alter role dfp_agente in database %I set statement_timeout = %L', current_database(), '60s');
  execute format('alter role dfp_agente in database %I set lock_timeout = %L', current_database(), '10s');
  execute format('alter role dfp_agente in database %I set idle_in_transaction_session_timeout = %L', current_database(), '120s');
  execute format('alter role dfp_agente in database %I set standard_conforming_strings = off', current_database());
  execute format('alter role dfp_agente in database %I set application_name = %L', current_database(), 'dfp-agente');
  -- não pode ser membro de papel nenhum (herdaria privilégios)
  perform 1 from pg_auth_members m join pg_roles a on a.oid = m.member where a.rolname = 'dfp_agente';
  if found then
    raise exception 'papeis.sql: dfp_agente é membro de outro papel; remova (revoke <papel> from dfp_agente)';
  end if;
  execute format('grant connect on database %I to dfp_agente', current_database());
end $papel$;

select set_config('dfp.senha_agente', '', true) \g /dev/null

-- só a API; nada de tabela
grant usage on schema dfp_integracao to dfp_agente;
revoke all on all tables in schema dfp_integracao from dfp_agente;
revoke all on all sequences in schema dfp_integracao from dfp_agente;
revoke all on all functions in schema dfp_integracao from dfp_agente;
grant execute on function
  dfp_integracao.fc_versao(),
  dfp_integracao.fc_diagnostico(jsonb),
  dfp_integracao.fc_verificar_contribuinte(jsonb),
  dfp_integracao.fc_implantar_documento(jsonb),
  dfp_integracao.fc_cancelar_documento(jsonb),
  dfp_integracao.fc_situacao_debito(integer, integer, integer),
  dfp_integracao.fc_varrer_situacoes(integer),
  dfp_integracao.fc_reconciliar(jsonb),
  dfp_integracao.fc_vincular_lancamento_manual(jsonb)
to dfp_agente;

-- O agente não deve conseguir criar objetos em esquema nenhum do search_path
-- (risco de sequestro de nomes). Em PostgreSQL <= 14 o esquema public dá CREATE
-- a PUBLIC; o diagnóstico (AGENTE_COM_CREATE) acusa. A correção é do DBA:
--   revoke create on schema public from public;
-- (avalie antes o impacto nos demais usuários do e-Cidade).

commit;

select 'papel dfp_agente pronto' as resultado,
       (select rolconnlimit from pg_roles where rolname = 'dfp_agente') as limite_conexoes,
       (select rolvaliduntil from pg_roles where rolname = 'dfp_agente') as valido_ate;
