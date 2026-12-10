\pset pager off
-- 1. SECURITY DEFINER sem search_path
select n.nspname, p.proname, pg_get_function_identity_arguments(p.oid) args
from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where p.prosecdef and n.nspname not in ('pg_catalog','information_schema','auth','storage','extensions','vault','cron','net','graphql','realtime','pgsodium')
  and not exists (select 1 from unnest(coalesce(p.proconfig,'{}')) c where c like 'search_path=%')
order by 1,2;
-- contagens
select n.nspname, count(*) filter (where p.prosecdef) secdef, count(*) total
from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname in ('public','app') group by 1;
-- search_path values in secdef
select c, count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace, unnest(p.proconfig) c
where p.prosecdef and n.nspname in ('public','app') and c like 'search_path%' group by 1 order by 2 desc;
