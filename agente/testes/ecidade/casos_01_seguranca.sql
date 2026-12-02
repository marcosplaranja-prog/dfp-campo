-- =============================================================================
-- Segurança do pacote: E26, E26b (CRITICA E1), fronteira de confiança (E2)
-- =============================================================================
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
select set_config('search_path', 'dfp_integracao_teste, ' || current_setting('search_path'), false) \g /dev/null

-- ---------------------------------------------------------------- E26b dono e search_path
select ok(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace join pg_roles o on o.oid = p.proowner
                       where n.nspname = 'dfp_integracao' and (o.rolsuper or o.rolname <> 'dfp_integracao_dono')),
          'E26b todas as funções pertencem a dfp_integracao_dono');
select ok((select not rolsuper and not rolcanlogin and not rolcreaterole and not rolcreatedb and not rolinherit from pg_roles where rolname = 'dfp_integracao_dono'),
          'E26b dono não é superusuário, não faz login, não cria papéis/bancos, não herda');
select ok(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                       where n.nspname = 'dfp_integracao'
                         and not exists (select 1 from unnest(p.proconfig) c where c like 'search_path=pg_catalog, %' and c like '%, pg_temp')),
          'E26b toda função com search_path fixo: pg_catalog primeiro e pg_temp por último');
select ok(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace, unnest(p.proconfig) c
                       where n.nspname = 'dfp_integracao' and c like 'search_path=%$user%'),
          'E26b search_path fixo sem "$user"');
select ok(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                       where n.nspname = 'dfp_integracao' and not p.prosecdef), 'E26b todas SECURITY DEFINER');
select ok(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                       where n.nspname = 'dfp_integracao' and has_function_privilege('public', p.oid, 'EXECUTE')),
          'E26b nenhuma função com EXECUTE para PUBLIC');
select ok(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                       where n.nspname = 'dfp_integracao' and not exists (select 1 from unnest(p.proconfig) c where c = 'standard_conforming_strings=off')),
          'E26b toda função roda com standard_conforming_strings=off (PLs do e-Cidade)');
select ok((select strpos(string_agg(prosrc, ' '), chr(92)) = 0 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'dfp_integracao'), 'E26b nenhuma barra invertida no corpo das funções (standard_conforming_strings=off)');
-- tentativa de sequestro por tabela temporária (q17 da CRITICA)
begin;
create function dfp_integracao_teste.conta_procdiver_vulneravel() returns bigint language plpgsql security definer
  as $f$ begin return (select count(*) from procdiver); end $f$;
grant execute on function dfp_integracao_teste.conta_procdiver_vulneravel() to dfp_agente;
grant usage on schema dfp_integracao_teste to dfp_agente;
set local role dfp_agente;
create temp table procdiver as select g as dv09_procdiver from generate_series(1, 999) g;
create temp table arretipo as select 9901 as k00_tipo, 99 as k03_tipo, 1 as k00_instit;
create temp table arrecad (k00_numpre int);
set local search_path = pg_temp, diversos, caixa, public, dfp_integracao_teste;
select ok(dfp_integracao_teste.conta_procdiver_vulneravel() = 999,
          'E26b controle: função SECURITY DEFINER SEM search_path fixo é sequestrada por tabela temporária');
create temp table e26 as select dfp_integracao.fc_implantar_documento(dfp_integracao_teste.envelope('doc_e26')) as r;
reset role;
select ok(r ->> 'ok' = 'true' and (r #>> '{dados,receita}')::int = 9901, 'E26b o pacote ignora as tabelas temporárias do atacante e lança certo', r::text) from e26;
select ok((select count(*) from caixa.arrecad where k00_numpre = (select (r #>> '{dados,numpre}')::int from e26)) = 1,
          'E26b débito gravado na tabela real caixa.arrecad');
rollback;

-- ---------------------------------------------------------------- E26 papel do agente
select ok((select rolcanlogin and not rolsuper and not rolinherit and rolconnlimit = 3 and rolvaliduntil is not null from pg_roles where rolname = 'dfp_agente'),
          'E26 dfp_agente: login, não superusuário, noinherit, 3 conexões, senha com validade');
select ok(not exists (select 1 from pg_auth_members m join pg_roles a on a.oid = m.member where a.rolname = 'dfp_agente'), 'E26 dfp_agente não é membro de papel algum');
select ok(exists (select 1 from pg_db_role_setting s join pg_roles r on r.oid = s.setrole, unnest(s.setconfig) c
                   where r.rolname = 'dfp_agente' and c = 'statement_timeout=60s')
          and exists (select 1 from pg_db_role_setting s join pg_roles r on r.oid = s.setrole, unnest(s.setconfig) c
                   where r.rolname = 'dfp_agente' and c = 'standard_conforming_strings=off'),
          'E26 dfp_agente com statement_timeout 60s e standard_conforming_strings=off');
select ok((select array_agg(p.proname order by p.proname) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'dfp_integracao' and has_function_privilege('dfp_agente', p.oid, 'EXECUTE'))
          = array['fc_cancelar_documento','fc_diagnostico','fc_implantar_documento','fc_reconciliar','fc_situacao_debito',
                  'fc_varrer_situacoes','fc_verificar_contribuinte','fc_versao','fc_vincular_lancamento_manual']::name[],
          'E26 agente executa só as 9 funções da API');
select ok(not exists (select 1 from information_schema.role_table_grants where grantee = 'dfp_agente'), 'E26 agente sem GRANT em tabela alguma');
select ok(not has_table_privilege('dfp_agente', 'caixa.arrecad', 'SELECT') and not has_table_privilege('dfp_agente', 'diversos.diversos', 'INSERT')
          and not has_table_privilege('dfp_agente', 'protocolo.cgm', 'SELECT') and not has_table_privilege('dfp_agente', 'dfp_integracao.vinculo', 'SELECT')
          and not has_table_privilege('dfp_agente', 'dfp_integracao.parametro', 'UPDATE'),
          'E26 agente não lê arrecad/cgm nem grava diversos/parametro');
select ok(not exists (select 1 from unnest(string_to_array((select valor #>> '{}' from dfp_integracao.parametro where chave = 'search_path_fixo'), ', ')
                                             || array['dfp_integracao']) s
                       where s <> 'pg_temp' and to_regnamespace(s) is not null and has_schema_privilege('dfp_agente', s, 'CREATE')),
          'E26 agente sem CREATE em nenhum esquema do search_path fixo');
do $t$
declare f text;
begin
  perform set_config('role', 'dfp_agente', true);
  begin
    perform count(*) from caixa.arrecad;
    raise exception 'FALHA - E26 o agente leu caixa.arrecad';
  exception when insufficient_privilege then null;
  end;
  foreach f in array array['select dfp_integracao.fc_configurar(''{"valor_maximo": 1}'')',
                           'select dfp_integracao.fc_lancar_diversos(''{}'')',
                           'select dfp_integracao.fc_cgm_criar(''{}'')',
                           'select dfp_integracao.fc_sessao_abrir(1, 1, 1, ''x'', current_date, null)',
                           'select * from dfp_integracao.fc_privilegios_necessarios()',
                           'update dfp_integracao.parametro set valor = ''1'' where chave = ''valor_maximo''',
                           'select * from dfp_integracao.vinculo'] loop
    begin
      execute f;
      raise exception 'FALHA - E26 o agente executou: %', f;
    exception when insufficient_privilege then null;
    end;
  end loop;
  perform set_config('role', 'none', true);
end $t$;
select ok(true, 'E26 agente não executa funções internas, fc_configurar nem lê/grava as tabelas do pacote');

-- ---------------------------------------------------------------- E1 privilégios do dono
select ok(not exists (select 1 from dfp_integracao.fc_privilegios_necessarios() n
                       where not case n.tipo when 'TABLE' then has_table_privilege('dfp_integracao_dono', n.objeto, n.privilegio)
                                             when 'SCHEMA' then has_schema_privilege('dfp_integracao_dono', n.objeto, 'USAGE')
                                             else has_sequence_privilege('dfp_integracao_dono', n.objeto, 'USAGE') end),
          'E1 o dono tem todos os privilégios exigidos pelas PLs/gatilhos oficiais alcançados (análise estática)');
select ok((select count(*) from dfp_integracao.fc_privilegios_necessarios()) > 50, 'E1 a análise estática percorreu o grafo de PLs (sanidade)');
select ok(not has_table_privilege('dfp_integracao_dono', 'configuracoes.db_usuarios', 'UPDATE')
          and not has_table_privilege('dfp_integracao_dono', 'caixa.arrepaga', 'INSERT')
          and not has_table_privilege('dfp_integracao_dono', 'divida.divida', 'INSERT'),
          'E1 privilégio mínimo: o dono não grava usuários, pagamentos nem dívida');

-- ---------------------------------------------------------------- E2 fronteira de confiança
begin;
create temp table e2a as select implantar(envelope('doc_e2a', '{"dados":{"ecidade":{"id_usuario":1}}}')) as r;
select ok(r #>> '{dados,codigo}' = 'CONFIG_DIVERGENTE' and r #>> '{dados,campo}' = 'dados.ecidade.id_usuario', 'E36 id_usuario do payload diferente do parâmetro: CONFIG_DIVERGENTE', r::text) from e2a;
create temp table e2b as select implantar(envelope('doc_e2b', '{"dados":{"ecidade":{"instit":2}}}')) as r;
select ok(r #>> '{dados,codigo}' = 'CONFIG_DIVERGENTE' and r #>> '{dados,campo}' = 'dados.ecidade.instit', 'E36 instit do payload diferente (autarquia de água): CONFIG_DIVERGENTE', r::text) from e2b;
create temp table e2c as select implantar(envelope('doc_e2c', '{"tenant_id":"sao-goncalo-rj","chave_idempotencia":"sao-goncalo-rj:doc_e2c:auto.definitivo:v1"}')) as r;
select ok(r #>> '{dados,codigo}' = 'CONFIG_DIVERGENTE' and r #>> '{dados,campo}' = 'tenant_id', 'E36 tenant de outro município: CONFIG_DIVERGENTE', r::text) from e2c;
create temp table e2d as select implantar(envelope('doc_e2d', '{"dados":{"ecidade":{"procdiver":21,"receita_esperada":null,"tipo_debito_esperado":null,"historico_esperado":null}}}')) as r;
select ok(r #>> '{dados,codigo}' = 'PROCDIVER_NAO_AUTORIZADA', 'E36 procdiver fora da lista do DBA: PROCDIVER_NAO_AUTORIZADA', r::text) from e2d;
select dfp_integracao.fc_configurar('{"valor_maximo": 5000}') \g /dev/null
create temp table e2e as select implantar(envelope('doc_e2e', '{"dados":{"valor":{"definitivo":5000.01}}}')) as r;
select ok(r #>> '{dados,codigo}' = 'VALOR_ACIMA_DO_LIMITE', 'E36 valor acima do teto do DBA: VALOR_ACIMA_DO_LIMITE', r::text) from e2e;
create temp table e2f as select implantar(envelope('doc_e2f', '{"dados":{"ecidade":{"modo_lancamento":"AUTO_FISCAL_NOVO"}}}')) as r;
select ok(r #>> '{dados,codigo}' = 'CONFIG_DIVERGENTE', 'E36 modo de lançamento não autorizado', r::text) from e2f;
select ok((select count(*) from diversos.diversos where strpos(dv05_obs, '[DFP:doc_e2') > 0) = 0, 'E36 nenhuma rejeição gravou diverso');
select ok((select count(*) from dfp_integracao.consulta_log where documento_id like 'doc_e2%' and resultado = 'REJEITADO') = 6,
          'E2 todas as rejeições ficaram na trilha consulta_log');
rollback;
