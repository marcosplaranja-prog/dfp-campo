-- =====================================================================
-- 1) INVENTÁRIO (só leitura — não altera nada). Cole no SQL Editor do projeto e clique em Run.
-- Mostra o que existe antes de apagar: tabelas com nº de linhas, funções, buckets e logins.
-- =====================================================================
select tipo, nome, quantidade from (
  select 1 as o, 'tabela' as tipo, n.nspname || '.' || c.relname as nome,
         (xpath('/row/c/text()', query_to_xml(format('select count(*) as c from %I.%I', n.nspname, c.relname), false, true, '')))[1]::text::bigint as quantidade
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname in ('public', 'app') and c.relkind in ('r', 'p')
  union all
  select 2, 'view', n.nspname || '.' || c.relname, null
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname in ('public', 'app') and c.relkind in ('v', 'm')
  union all
  select 3, 'funcao', n.nspname || '.' || p.proname, null
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname in ('public', 'app')
     and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
  union all
  select 4, 'bucket' || case when b.public then ' (PÚBLICO!)' else '' end, b.id,
         (select count(*) from storage.objects o where o.bucket_id = b.id)
    from storage.buckets b
  union all
  select 5, 'logins (auth.users)', 'total', (select count(*) from auth.users)
  union all
  select 6, 'login (amostra)', u.email, null from (select email from auth.users order by created_at limit 10) u
) x
order by o, nome;
