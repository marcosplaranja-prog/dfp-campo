-- =============================================================================
-- Desinstalação: remove esquema e papéis SEM tocar nos débitos lançados; a
-- reinstalação em seguida funciona. GRAVA (cópia descartável). Rodar por último.
-- Variável do psql: sqldir (pasta agente/sql).
-- =============================================================================
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned

create temp table antes as
select (select count(*) from diversos.diversos where strpos(dv05_obs, '[DFP:') > 0) as div,
       (select count(*) from caixa.arrecad a where exists (select 1 from diversos.diversos d where d.dv05_numpre = a.k00_numpre and strpos(d.dv05_obs, '[DFP:') > 0)) as arr,
       (select count(*) from caixa.arrehist h where strpos(h.k00_histtxt, 'DFP Campo') > 0) as hist;
select 'ok - desinstalação: ' || div || ' diversos do DFP antes' from antes where div > 0;

\i :sqldir/desinstalar.sql

select case when to_regnamespace('dfp_integracao') is null then 'ok - desinstalação remove o esquema dfp_integracao'
            else 'FALHA - esquema dfp_integracao ainda existe' end;
-- papéis são do CLUSTER: se outro banco ainda tem o pacote, ficam, mas sem nada neste banco
select case when not exists (select 1 from pg_roles where rolname = 'dfp_agente')
              or (not exists (select 1 from pg_db_role_setting s join pg_database d on d.oid = s.setdatabase join pg_roles r on r.oid = s.setrole
                               where r.rolname = 'dfp_agente' and d.datname = current_database())
                  and not has_table_privilege('dfp_agente', 'caixa.arrecad', 'select')
                  and not exists (select 1 from pg_database d, aclexplode(d.datacl) a
                                   where d.datname = current_database() and a.grantee = (select oid from pg_roles where rolname = 'dfp_agente')))
            then 'ok - desinstalação remove o papel dfp_agente (ou, se outro banco o usa, tira tudo dele neste banco)'
            else 'FALHA - dfp_agente ainda tem configuração ou privilégio neste banco' end;
select case when not exists (select 1 from pg_roles where rolname = 'dfp_integracao_dono')
              or (not has_table_privilege('dfp_integracao_dono', 'caixa.arrecad', 'insert')
                  and not has_table_privilege('dfp_integracao_dono', 'diversos.diversos', 'select'))
            then 'ok - desinstalação remove o dono (ou todos os privilégios dele neste banco)'
            else 'FALHA - dfp_integracao_dono ainda tem privilégios neste banco' end;
select case when (select count(*) from diversos.diversos where strpos(dv05_obs, '[DFP:') > 0) = div
             and (select count(*) from caixa.arrecad a where exists (select 1 from diversos.diversos d where d.dv05_numpre = a.k00_numpre and strpos(d.dv05_obs, '[DFP:') > 0)) = arr
             and (select count(*) from caixa.arrehist h where strpos(h.k00_histtxt, 'DFP Campo') > 0) = hist
            then 'ok - desinstalação preserva diversos, arrecad e arrehist lançados'
            else 'FALHA - débitos alterados pela desinstalação' end from antes;
select case when not has_table_privilege('ecidade', 'caixa.arrecad', 'select') then 'FALHA - privilégios do dono do banco afetados'
            else 'ok - desinstalação não mexe nos privilégios do e-Cidade' end;

-- reinstalação depois da desinstalação
\i :sqldir/dfp_integracao_ecidade.sql
select case when dfp_integracao.fc_versao() = '1.0.0' and not exists (select 1 from dfp_integracao.vinculo)
            then 'ok - reinstalação limpa depois da desinstalação' else 'FALHA - reinstalação' end;
