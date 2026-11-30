-- =====================================================================
-- Testes da FASE 2 — usuário de testes (sandbox) com ZERO gravação no banco oficial.
-- Roda depois de 06 e de ../nuvem/usuario-sandbox.sql (login mplaranja no município niteroi-rj).
-- =====================================================================
\set ON_ERROR_STOP 1
\set uid_fa '33333333-3333-3333-3333-333333333333'

reset role;
select set_config('request.jwt.claim.sub', '', false);
select auth_user_id as uid_sb from public.dfp_servidores where id = 'u_sandbox_mplaranja' \gset

do $$ declare n integer; t integer; begin
  if (select count(*) from public.tenant_users tu join public.dfp_servidores s on s.auth_user_id = tu.user_id
       where s.id = 'u_sandbox_mplaranja' and tu.is_sandbox and tu.role = 'fiscal' and s.tenant_id = 'niteroi-rj') <> 1 then
    raise exception 'FALHOU: usuário sandbox provisionado'; end if;
  if (select encrypted_password from auth.users where email = 'mplaranja@sandbox.dfp-campo.test') = 'cloud7' then
    raise exception 'FALHOU: senha em texto puro'; end if;
  select count(*) into t from pg_class c join pg_namespace ns on ns.oid = c.relnamespace where ns.nspname = 'public' and c.relkind in ('r', 'p');
  select count(*) into n from pg_trigger tg join pg_class c on c.oid = tg.tgrelid join pg_namespace ns on ns.oid = c.relnamespace
   where ns.nspname = 'public' and tg.tgname = 'zz_trava_sandbox';
  if n <> t then raise exception 'FALHOU: trava em %/% tabelas', n, t; end if;
  raise notice 'ok: login mplaranja provisionado (fiscal, sandbox, senha só como hash) e trava instalada nas % tabelas do esquema public', t;
end $$;

-- foto do banco ANTES (quantidade de linhas de todas as tabelas públicas + objetos do armazenamento)
create temp table antes as
  select c.relname::text as tabela, (xpath('/row/n/text()', query_to_xml(format('select count(*) as n from public.%I', c.relname), false, true, '')))[1]::text::bigint as n
    from pg_class c join pg_namespace ns on ns.oid = c.relnamespace where ns.nspname = 'public' and c.relkind = 'r'
  union all select 'storage.objects', count(*) from storage.objects;
create temp table antes_hash as select md5(string_agg(t::text, '|' order by t::text)) as h from public.dfp_tenants t;
grant select on antes, antes_hash to authenticated;

select set_config('request.jwt.claim.sub', :'uid_sb', false);
set role authenticated;
do $$ declare e jsonb; p jsonb; begin
  p := public.dfp_meu_perfil();
  e := public.get_my_entitlements();
  if p->'servidor'->>'id' <> 'u_sandbox_mplaranja' or not (p->'servidor'->>'sandbox')::boolean then raise exception 'FALHOU: perfil do sandbox: %', p; end if;
  if not (e->>'is_sandbox')::boolean or (e->>'is_platform_admin')::boolean or e->'tenant'->>'slug' <> 'niteroi-rj' then raise exception 'FALHOU: direitos do sandbox: %', e; end if;
  if exists (select 1 from public.dfp_demandas) or exists (select 1 from public.dfp_documentos) or exists (select 1 from public.dfp_auditoria)
     or exists (select 1 from public.dfp_comunicacoes) or exists (select 1 from public.dfp_numeracao_reservas) then
    raise exception 'FALHOU: sandbox lê dados operacionais'; end if;
  if (select count(*) from public.dfp_servidores) <> 1 then raise exception 'FALHOU: sandbox vê o diretório de servidores'; end if;
  if not exists (select 1 from public.dfp_tabela_valores) or not exists (select 1 from public.dfp_tenants) then raise exception 'FALHOU: catálogo/município legíveis'; end if;
  if exists (select 1 from storage.objects) then raise exception 'FALHOU: sandbox lê arquivos'; end if;
  raise notice 'ok: sandbox entra (perfil e direitos), lê só município e valores; não vê fichas, documentos, auditoria, servidores nem arquivos';
end $$;
select teste.deve_falhar($q$select public.dfp_salvar_demanda('{"id":"d_sb1","fiscalId":"u_sandbox_mplaranja","status":"Em atendimento","razaoSocial":"Teste"}'::jsonb)$q$, 'ambiente de testes');
select teste.deve_falhar($q$select public.dfp_reservar_talao('INTIMAÇÃO', 5)$q$, 'ambiente de testes');
select teste.deve_falhar($q$select public.dfp_registrar_auditoria('LOGIN', 'sessao', 'x', '{}'::jsonb, '{}'::jsonb)$q$, 'ambiente de testes');
select teste.deve_falhar($q$select public.dfp_historico_contribuinte('12345678000190', '', '')$q$, 'ambiente de testes');
select teste.deve_falhar($q$insert into public.dfp_demandas (id, tenant_id, status) values ('d_sb2', 'niteroi-rj', 'Cadastrada')$q$, 'ambiente de testes');
select teste.deve_falhar($q$update public.dfp_tenants set nome_municipio = 'Invadido'$q$, null);  -- sem permissão ou trava: qualquer bloqueio serve
select teste.deve_falhar($q$update public.dfp_servidores set nome = 'X' where id = 'u_sandbox_mplaranja'$q$, null);  -- sem permissão ou trava: qualquer bloqueio serve
select teste.deve_falhar($q$delete from public.dfp_tabela_valores$q$, null);  -- sem permissão ou trava: qualquer bloqueio serve
select teste.deve_falhar($q$insert into public.tenant_leis (tenant_id, escopo, titulo, origem) values (public.get_my_tenant_id(), 'geral_municipio', 'X', 'upload_manual')$q$, 'ambiente de testes');
select teste.deve_falhar($q$insert into storage.objects (bucket_id, name) values ('dfp-evidencias', 'niteroi-rj/x/foto.jpg')$q$, 'row-level security');
reset role;

-- foto DEPOIS: nada mudou
do $$ declare r record; n bigint; dif text := ''; begin
  for r in select * from antes loop
    if r.tabela = 'storage.objects' then select count(*) into n from storage.objects;
    else execute format('select count(*) from public.%I', r.tabela) into n; end if;
    if n <> r.n then dif := dif || format(' %s: %s→%s', r.tabela, r.n, n); end if;
  end loop;
  if dif <> '' then raise exception 'FALHOU: o sandbox alterou o banco:%', dif; end if;
  if (select md5(string_agg(t::text, '|' order by t::text)) from public.dfp_tenants t) <> (select h from antes_hash) then raise exception 'FALHOU: cadastro do município alterado'; end if;
  raise notice 'ok: ZERO registros inseridos, alterados ou apagados pelo sandbox em % tabelas + armazenamento', (select count(*) - 1 from antes);
end $$;

-- servidor comum continua gravando normalmente
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_salvar_demanda('{"id":"d_pos_sb","fiscalId":"u_fa","status":"Em atendimento","razaoSocial":"Depois do Sandbox Ltda"}'::jsonb, null);
  if r->>'status' <> 'ok' then raise exception 'FALHOU: fiscal comum depois da trava: %', r; end if;
  raise notice 'ok: a trava atinge só o sandbox (fiscal comum segue gravando)';
end $$;
reset role;
select set_config('request.jwt.claim.sub', '', false);
