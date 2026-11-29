-- =====================================================================
-- 2) APAGA O BANCO DA v1 (IRREVERSÍVEL). Só rode depois de conferir o inventário (passo 1)
--    e se NADA for real. Apaga: tudo no esquema public (tabelas, views, funções, tipos), o esquema app
--    e os logins de teste. NÃO apaga arquivos do Storage (o Supabase não permite por SQL): veja o guia.
-- =====================================================================
begin;
drop schema if exists app cascade;
drop trigger if exists dfp_vincular_usuario_auth on auth.users;
do $$
declare r record;
begin
  for r in select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
            where n.nspname = 'public' and c.relkind = 'm' loop
    execute format('drop materialized view if exists public.%I cascade', r.relname);
  end loop;
  for r in select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
            where n.nspname = 'public' and c.relkind = 'v' loop
    execute format('drop view if exists public.%I cascade', r.relname);
  end loop;
  for r in select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
            where n.nspname = 'public' and c.relkind in ('r', 'p') loop
    execute format('drop table if exists public.%I cascade', r.relname);
  end loop;
  for r in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public'
              and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e') loop
    execute 'drop function if exists ' || r.sig || ' cascade';
  end loop;
  for r in select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
            where n.nspname = 'public' and c.relkind = 'S' loop
    execute format('drop sequence if exists public.%I cascade', r.relname);
  end loop;
  for r in select t.typname from pg_type t join pg_namespace n on n.oid = t.typnamespace
            where n.nspname = 'public' and t.typtype in ('e', 'c', 'd')
              and not exists (select 1 from pg_depend d where d.objid = t.oid and d.deptype = 'e')
              and not exists (select 1 from pg_class c where c.reltype = t.oid) loop
    execute format('drop type if exists public.%I cascade', r.typname);
  end loop;
end $$;
-- políticas de storage da v1 (os arquivos continuam lá até você apagá-los pelo painel)
drop policy if exists "dfp_despachos_select" on storage.objects;
drop policy if exists "dfp_despachos_insert" on storage.objects;
drop policy if exists "dfp_despachos_update" on storage.objects;
drop policy if exists "dfp_despachos_delete" on storage.objects;
update storage.buckets set public = false where id = 'dfp_despachos';
-- logins de teste da v1
delete from auth.users;
commit;
select 'ok: banco da v1 apagado. Agora apague os arquivos do bucket dfp_despachos pelo painel (Storage) e rode o passo 3.' as resultado;
