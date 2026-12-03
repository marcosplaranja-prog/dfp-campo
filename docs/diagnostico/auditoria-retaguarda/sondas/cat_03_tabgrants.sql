\pset pager off
select table_name, string_agg(privilege_type, ',' order by privilege_type) privs
from information_schema.role_table_grants where grantee='authenticated' and table_schema='public'
group by 1 order by 1;
select count(*) total_tabelas_public from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and relkind='r';
-- colunas com grant de update coluna-a-coluna
select table_name, string_agg(column_name||':'||privilege_type, ', ') from information_schema.column_privileges where grantee='authenticated' and table_schema='public' and privilege_type in ('UPDATE','INSERT')
 and (table_name, privilege_type) not in (select table_name, privilege_type from information_schema.role_table_grants where grantee='authenticated' and table_schema='public')
group by 1 order by 1;
-- políticas
select tablename, policyname, cmd, roles, left(qual,160) qual, left(with_check,160) wc from pg_policies where schemaname='public' order by 1,2;
