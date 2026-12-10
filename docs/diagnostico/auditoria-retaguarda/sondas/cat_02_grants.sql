\pset pager off
-- funções executáveis por anon (public/app)
select n.nspname, p.proname, pg_get_function_identity_arguments(p.oid) args, p.prosecdef
from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname in ('public','app','storage') and has_function_privilege('anon', p.oid, 'execute')
order by 1,2;
-- tabelas/vistas com privilégio a anon
select table_schema, table_name, string_agg(privilege_type, ',' order by privilege_type)
from information_schema.role_table_grants where grantee in ('anon','PUBLIC') and table_schema in ('public','app','storage')
group by 1,2 order by 1,2;
-- tabelas em public sem RLS
select n.nspname, c.relname, c.relkind, c.relrowsecurity, c.relforcerowsecurity
from pg_class c join pg_namespace n on n.oid=c.relnamespace
where n.nspname in ('public') and c.relkind in ('r','p') and not c.relrowsecurity order by 2;
-- vistas em public e security_invoker
select c.relname, c.reloptions, has_table_privilege('authenticated', c.oid, 'select') auth_sel, has_table_privilege('anon', c.oid,'select') anon_sel
from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind in ('v','m') order by 1;
-- schema app usage
select nspname, has_schema_privilege('authenticated', oid, 'usage') auth, has_schema_privilege('anon', oid, 'usage') anon from pg_namespace where nspname in ('app','public','storage','auth');
