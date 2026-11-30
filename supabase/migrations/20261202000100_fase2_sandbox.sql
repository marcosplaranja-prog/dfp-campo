-- =====================================================================
-- DFP Campo — FASE 2: fim do "Modo Teste" e USUÁRIO SANDBOX (ambiente de testes) com dupla blindagem.
-- Trava no banco (esta migração): usuário com tenant_users.is_sandbox = true NÃO grava nada em nenhuma tabela
-- do esquema public (gatilho por comando em todas as tabelas), não lê dados operacionais/pessoais (políticas
-- restritivas), não usa o armazenamento e não executa as funções operacionais (app.exigir_servidor).
-- Ele só abre o próprio perfil, os direitos do município e o catálogo normativo; o app simula o resto no aparelho.
-- Idempotente. Novas tabelas: rode select app.instalar_trava_sandbox(); ao fim de cada migração.
-- =====================================================================

-- 1. Marca de sandbox no cadastro do servidor (copiada para tenant_users) -------------------------------
alter table public.dfp_servidores add column if not exists sandbox boolean not null default false;

create or replace function app.servidores_sincronizar_usuarios() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_t uuid;
begin
  if tg_op = 'UPDATE' and old.auth_user_id is not null and old.auth_user_id is distinct from new.auth_user_id then
    delete from public.tenant_users where user_id = old.auth_user_id;
  end if;
  if new.auth_user_id is null then return null; end if;
  v_t := app.tenant_comercial_de(new.tenant_id);
  if v_t is null then return null; end if;
  insert into public.tenant_users (user_id, tenant_id, role, active, is_sandbox)
  values (new.auth_user_id, v_t, app.papel_comercial(new.role), new.ativo, new.sandbox)
  on conflict (user_id) do update set tenant_id = excluded.tenant_id, role = excluded.role, active = excluded.active,
                                      is_sandbox = excluded.is_sandbox;
  return null;
end $$;
drop trigger if exists dfp_servidores_sincronizar_usuarios on public.dfp_servidores;
create trigger dfp_servidores_sincronizar_usuarios after insert or update of auth_user_id, role, tenant_id, ativo, sandbox on public.dfp_servidores
  for each row execute function app.servidores_sincronizar_usuarios();
update public.tenant_users tu set is_sandbox = s.sandbox from public.dfp_servidores s where s.auth_user_id = tu.user_id and tu.is_sandbox <> s.sandbox;

-- sandbox nunca é administrador da plataforma
delete from public.platform_admins p using public.tenant_users tu where tu.user_id = p.user_id and tu.is_sandbox;

-- 2. Trava de ESCRITA: gatilho por comando em TODAS as tabelas do esquema public ---------------------------
create or replace function app.bloquear_sandbox() returns trigger
language plpgsql security definer set search_path = ''
as $$ begin
  if public.is_sandbox_user() then
    raise exception 'DFP: ambiente de testes (sandbox) — nada é gravado no banco oficial (%)', tg_table_name using errcode = '42501';
  end if;
  return null;
end $$;

create or replace function app.instalar_trava_sandbox() returns integer
language plpgsql security definer set search_path = ''
as $$
declare r record; n integer := 0;
begin
  for r in select c.relname from pg_class c join pg_namespace ns on ns.oid = c.relnamespace
            where ns.nspname = 'public' and c.relkind in ('r', 'p') loop
    if not exists (select 1 from pg_trigger t join pg_class c2 on c2.oid = t.tgrelid join pg_namespace n2 on n2.oid = c2.relnamespace
                    where n2.nspname = 'public' and c2.relname = r.relname and t.tgname = 'zz_trava_sandbox') then
      execute format('create trigger zz_trava_sandbox before insert or update or delete on public.%I for each statement execute function app.bloquear_sandbox()', r.relname);
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;
select app.instalar_trava_sandbox();

-- 3. Trava de LEITURA: dados operacionais e pessoais ficam invisíveis para o sandbox -----------------------
do $$
declare t text;
begin
  foreach t in array array['dfp_demandas', 'dfp_documentos', 'dfp_comunicacoes', 'dfp_comunicacoes_eventos', 'dfp_auditoria',
                           'dfp_numeracao_reservas', 'dfp_verificacoes_assinatura', 'dfp_usuarios', 'dfp_conectores',
                           'dfp_eventos_saida', 'dfp_leis_monitoradas', 'tenant_lei_dispositivos', 'tenant_leis'] loop
    if to_regclass('public.' || t) is not null then
      execute format('drop policy if exists %I on public.%I', t || '_sandbox', t);
      execute format('create policy %I on public.%I as restrictive for select to authenticated using (not (select public.is_sandbox_user()))', t || '_sandbox', t);
    end if;
  end loop;
end $$;
-- diretório de servidores: o sandbox vê só o próprio cadastro
drop policy if exists dfp_servidores_sandbox on public.dfp_servidores;
create policy dfp_servidores_sandbox on public.dfp_servidores as restrictive for select to authenticated
  using (not (select public.is_sandbox_user()) or auth_user_id = auth.uid());
-- armazenamento (PDFs, fotos, leis): nem lê nem envia
drop policy if exists dfp_storage_sandbox on storage.objects;
create policy dfp_storage_sandbox on storage.objects as restrictive for all to authenticated
  using (not (select public.is_sandbox_user())) with check (not (select public.is_sandbox_user()));

-- 4. Funções operacionais recusam o sandbox; o perfil (login) continua permitido ---------------------------
create or replace function app.servidor_da_sessao() returns public.dfp_servidores
language plpgsql stable security definer set search_path = ''
as $$
declare v public.dfp_servidores;
begin
  select * into v from public.dfp_servidores s where s.auth_user_id = auth.uid() and s.ativo limit 1;
  if v.id is null then
    raise exception 'DFP: acesso negado — usuário sem servidor ativo vinculado' using errcode = '42501';
  end if;
  if not coalesce((app.modulo_efetivo(app.tenant_comercial_de(v.tenant_id), 'campo_core')->>'enabled')::boolean, false) then
    raise exception 'DFP: município sem contrato ativo ou sem o módulo de campo (procure a administração da plataforma)' using errcode = '42501';
  end if;
  return v;
end $$;

create or replace function app.exigir_servidor() returns public.dfp_servidores
language plpgsql stable security definer set search_path = ''
as $$
declare v public.dfp_servidores := app.servidor_da_sessao();
begin
  if v.sandbox or public.is_sandbox_user() then
    raise exception 'DFP: ambiente de testes (sandbox) — esta operação só é simulada no aparelho' using errcode = '42501';
  end if;
  return v;
end $$;

create or replace function public.dfp_meu_perfil()
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare v public.dfp_servidores := app.servidor_da_sessao(); t public.dfp_tenants;
begin
  select * into t from public.dfp_tenants where id = v.tenant_id;
  return jsonb_build_object(
    'servidor', jsonb_build_object('id', v.id, 'nome', v.nome, 'matricula', v.matricula, 'coord', v.coord,
                                   'role', v.role, 'email', v.email, 'tenant_id', v.tenant_id, 'sandbox', v.sandbox),
    'tenant', jsonb_build_object('id', t.id, 'nome_municipio', t.nome_municipio, 'uf', t.uf, 'sigla_orgao', t.sigla_orgao,
                                 'dominio_email', t.dominio_email, 'validation_base_url', t.validation_base_url,
                                 'identidade', t.identidade, 'canais', t.canais, 'geo_layers', t.geo_layers,
                                 'fuso_horario', t.fuso_horario, 'numeracao', t.numeracao, 'territorio', t.territorio,
                                 'demonstracao', t.demonstracao, 'sugestoes_legislacao', t.sugestoes_legislacao),
    'coordenacoes', coalesce((select jsonb_agg(c.nome order by c.ordem, c.nome) from public.dfp_coordenacoes c where c.tenant_id = v.tenant_id), '[]'::jsonb));
end $$;

-- usuário de testes não conta no limite de usuários do plano
create or replace function public.plataforma_municipios() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$ begin
  if not public.is_platform_admin() then raise exception 'DFP: exclusivo da administração da plataforma' using errcode = '42501'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', t.id, 'slug', t.slug, 'name', t.name, 'uf', t.uf, 'ibge_code', t.ibge_code, 'plan_id', t.plan_id,
      'plan_name', p.name, 'is_billable', p.is_billable, 'status', t.status, 'trial_ends_at', t.trial_ends_at,
      'ativo', public.is_tenant_active(t.id), 'max_active_users', p.max_active_users,
      'usuarios_ativos', (select count(*) from public.dfp_servidores s where s.tenant_id = t.slug and s.ativo and not s.sandbox),
      'usuarios_sandbox', (select count(*) from public.dfp_servidores s where s.tenant_id = t.slug and s.ativo and s.sandbox),
      'fiscalizacoes_ativas', (select count(*) from public.tenant_fiscalizacoes f where f.tenant_id = t.id and f.ativo),
      'leis_pendentes', (select count(*) from public.tenant_leis l where l.tenant_id = t.id and l.status_validacao = 'pendente_revisao')
             + (select count(*) from public.tenant_lei_dispositivos d where d.tenant_id = t.id and d.status_validacao = 'pendente_revisao'))
    order by t.name) from public.tenants t join public.plans p on p.id = t.plan_id), '[]'::jsonb);
end $$;

-- 5. Permissões ---------------------------------------------------------------------------------------
revoke all on function app.bloquear_sandbox() from public, anon, authenticated;
revoke all on function app.instalar_trava_sandbox() from public, anon, authenticated;
revoke all on function app.servidor_da_sessao() from public, anon;
grant execute on function app.servidor_da_sessao() to authenticated, service_role;
grant execute on function app.exigir_servidor() to authenticated, service_role;
revoke all on function public.dfp_meu_perfil() from public, anon;
grant execute on function public.dfp_meu_perfil() to authenticated, service_role;
revoke all on function public.plataforma_municipios() from public, anon;
grant execute on function public.plataforma_municipios() to authenticated, service_role;

notify pgrst, 'reload schema';
