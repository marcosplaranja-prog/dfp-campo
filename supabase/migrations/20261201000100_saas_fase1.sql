-- =====================================================================
-- DFP Campo — FASE 1 (SaaS): planos comerciais, módulos (feature flags), tenants comerciais, overrides,
-- administradores da plataforma, usuários por município, trilha de auditoria comercial, multi-fiscalizações,
-- legislação municipal versionada e funções de direito de acesso (fail-closed). Idempotente.
--
-- Arquitetura: public.tenants é a camada COMERCIAL (uuid), ligada 1:1 ao cadastro operacional
-- public.dfp_tenants pelo slug (= dfp_tenants.id). Todo município novo em dfp_tenants ganha um tenant
-- automaticamente (plano Essencial em avaliação de 30 dias; demonstração = cortesia com tudo).
-- Precedência dos módulos: status do tenant → override vigente → matriz do plano → false.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Catálogo comercial
-- ---------------------------------------------------------------------
create table if not exists public.plans (
  id text primary key check (id ~ '^[a-z][a-z0-9_]{2,40}$'),
  name text not null,
  description text not null default '',
  max_active_users integer check (max_active_users is null or max_active_users > 0),
  is_billable boolean not null default true,
  is_customizable boolean not null default false,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.features (
  key text primary key check (key ~ '^[a-z][a-z0-9_]{2,40}$'),
  name text not null,
  category text not null check (category in ('core', 'gestao', 'enterprise', 'addon')),
  is_addon_eligible boolean not null default false,
  default_config jsonb not null default '{}'::jsonb,
  description text not null default ''
);

create table if not exists public.plan_features (
  plan_id text not null references public.plans(id) on delete cascade,
  feature_key text not null references public.features(key) on delete cascade,
  enabled boolean not null default true,
  config jsonb not null default '{}'::jsonb,
  primary key (plan_id, feature_key)
);

insert into public.plans (id, name, description, max_active_users, is_billable, is_customizable) values
  ('essencial', 'Essencial (Campo)', 'Operação de campo: demandas, vistoria, documentos fiscais, offline e validador.', 10, true, false),
  ('gestao', 'Gestão (Profissional)', 'Essencial + painel do gestor, dossiê e reincidência, ciência e revistoria, IA de enquadramento.', 40, true, false),
  ('enterprise', 'Enterprise (Governo Digital)', 'Gestão + portal de autorregularização, contencioso, roteirização, multi-fiscalizações e API/webhooks.', 500, true, false),
  ('personalizado_cortesia', 'Personalizado (Sem Cobrança)', 'Modalidade sem cobrança: os módulos são liberados de forma personalizada (overrides).', null, false, true)
on conflict (id) do update set name = excluded.name, description = excluded.description, max_active_users = excluded.max_active_users,
  is_billable = excluded.is_billable, is_customizable = excluded.is_customizable;

insert into public.features (key, name, category, is_addon_eligible, description) values
  ('campo_core', 'Campo (núcleo)', 'core', false, 'Demandas, ficha de vistoria, notificação/intimação/auto, talão digital, offline, validador público.'),
  ('painel_gestor', 'Painel do Gestor', 'gestao', false, 'Demandas por fiscal, indicadores, rebalanceamento e análise gerencial.'),
  ('dossie_reincidencia', 'Dossiê do Alvo e Reincidência', 'gestao', false, 'Linha do tempo única por alvo, alerta de reincidência e de intimação vencida.'),
  ('ciencia_revistoria', 'Ciência, Prazos e Revistoria', 'gestao', false, 'Comprovação de ciência, contagem de prazos e revistoria automática.'),
  ('ia_enquadramento', 'IA de Enquadramento', 'gestao', false, 'Consulta legal, enquadramento de multas e classificação automática de leis por IA.'),
  ('portal_autorregularizacao', 'Portal de Autorregularização', 'enterprise', false, 'QR Code para o contribuinte enviar comprovantes e pedir prorrogação.'),
  ('contencioso', 'Contencioso e Pós-Autuação', 'enterprise', false, 'Defesas, recursos, suspensão de exigibilidade e prescrição.'),
  ('roteirizacao_campanhas', 'Roteirização e Campanhas', 'enterprise', false, 'Perto de mim, rota do dia e campanhas preventivas em lote.'),
  ('multi_fiscalizacoes', 'Multi-Fiscalizações', 'enterprise', false, 'Mais de uma fiscalização ativa no município (obras, meio ambiente, vigilância sanitária...).'),
  ('api_webhooks', 'API e Webhooks', 'enterprise', false, 'Conectores assinados (HMAC) para SEI e sistemas tributários.'),
  ('apreensao_deposito', 'Apreensão, Lacres e Depósito', 'addon', true, 'Cadeia de custódia: inventário, lacres, depósito, devolução e descarte.'),
  ('escalas_ferias', 'Escalas, Plantões, Férias e CI', 'addon', true, 'Férias com CI de dupla assinatura, bloqueios de lotação e avisos D-1.')
on conflict (key) do update set name = excluded.name, category = excluded.category,
  is_addon_eligible = excluded.is_addon_eligible, description = excluded.description;

-- matriz dos planos (o Personalizado não tem nada pela matriz: tudo vem dos overrides)
insert into public.plan_features (plan_id, feature_key, enabled)
select p.plan_id, p.feature_key, true from (values
  ('essencial', 'campo_core'),
  ('gestao', 'campo_core'), ('gestao', 'painel_gestor'), ('gestao', 'dossie_reincidencia'), ('gestao', 'ciencia_revistoria'), ('gestao', 'ia_enquadramento'),
  ('enterprise', 'campo_core'), ('enterprise', 'painel_gestor'), ('enterprise', 'dossie_reincidencia'), ('enterprise', 'ciencia_revistoria'),
  ('enterprise', 'ia_enquadramento'), ('enterprise', 'portal_autorregularizacao'), ('enterprise', 'contencioso'),
  ('enterprise', 'roteirizacao_campanhas'), ('enterprise', 'multi_fiscalizacoes'), ('enterprise', 'api_webhooks')
) as p(plan_id, feature_key)
on conflict (plan_id, feature_key) do nothing;

-- ---------------------------------------------------------------------
-- 2. Tenants comerciais, overrides, administradores da plataforma, usuários
-- ---------------------------------------------------------------------
create table if not exists public.tenants (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique references public.dfp_tenants(id) on update cascade on delete restrict,
  name text not null,
  uf char(2),
  ibge_code text check (ibge_code is null or ibge_code ~ '^\d{7}$'),
  plan_id text not null references public.plans(id),
  status text not null default 'trial' check (status in ('trial', 'active', 'suspended', 'canceled')),
  trial_ends_at timestamptz,
  settings jsonb not null default '{}'::jsonb check (jsonb_typeof(settings) = 'object'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.tenant_feature_overrides (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  feature_key text not null references public.features(key) on delete cascade,
  enabled boolean not null,
  config jsonb not null default '{}'::jsonb,
  reason text not null default '',
  expires_at timestamptz,
  updated_by uuid,
  updated_at timestamptz not null default now(),
  unique (tenant_id, feature_key)
);

create table if not exists public.platform_admins (
  user_id uuid primary key,
  created_at timestamptz not null default now()
);

create table if not exists public.tenant_users (
  user_id uuid primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  role text not null check (role in ('admin_municipio', 'diretor', 'coordenador', 'gestor', 'fiscal', 'atendimento')),
  supervisor_id uuid,
  fiscalizacoes_permitidas text[] not null default '{}',
  is_sandbox boolean not null default false,
  active boolean not null default true
);
create index if not exists tenant_users_tenant_idx on public.tenant_users (tenant_id, role);

create table if not exists public.feature_audit_log (
  id bigint generated always as identity primary key,
  tenant_id uuid,
  evento text not null,
  alvo text,
  antes jsonb,
  depois jsonb,
  motivo text,
  ator uuid,
  ocorrido_em timestamptz not null default now(),
  hash_sha256 text
);
create index if not exists feature_audit_log_tenant_idx on public.feature_audit_log (tenant_id, ocorrido_em desc);

-- ---------------------------------------------------------------------
-- 3. Multi-fiscalizações
-- ---------------------------------------------------------------------
create table if not exists public.fiscalizacao_tipos (
  key text primary key check (key ~ '^[a-z][a-z0-9_]{2,40}$'),
  nome text not null,
  descricao text not null default '',
  is_default boolean not null default false,
  status text not null default 'disponivel' check (status in ('disponivel', 'a_desenvolver')),
  ordem integer not null default 100,
  config_padrao jsonb not null default '{}'::jsonb
);
insert into public.fiscalizacao_tipos (key, nome, descricao, is_default, status, ordem, config_padrao) values
  ('posturas', 'Fiscalização de Posturas', 'Uso do espaço público, comércio, publicidade, licenciamento e sossego.', true, 'disponivel', 1, '{"checklist": ["alvara", "publicidade", "ocupacao_passeio", "pta"]}'),
  ('obras', 'Fiscalização de Obras', 'Obras e edificações, licenças de construção, embargos e passeios.', false, 'disponivel', 2, '{"checklist": ["licenca_obra", "responsavel_tecnico", "placa_obra", "passeio"]}'),
  ('meio_ambiente', 'Fiscalização de Meio Ambiente', 'Poluição sonora, resíduos, supressão de vegetação e licenciamento ambiental.', false, 'disponivel', 3, '{"checklist": ["licenca_ambiental", "ruido_db", "residuos"]}'),
  ('vigilancia_sanitaria', 'Vigilância Sanitária', 'Estabelecimentos de alimentos, saúde e interesse sanitário.', false, 'disponivel', 4, '{"checklist": ["licenca_sanitaria", "manipulacao", "validade_produtos"]}'),
  ('tributos', 'Fiscalização de Tributos', 'ISS, taxas e cadastros mobiliário e imobiliário (estrutura preparada).', false, 'a_desenvolver', 5, '{"checklist": [], "observacao": "Módulo a desenvolver: estrutura de legislação e ativação já disponíveis."}')
on conflict (key) do update set nome = excluded.nome, descricao = excluded.descricao, is_default = excluded.is_default,
  status = excluded.status, ordem = excluded.ordem, config_padrao = excluded.config_padrao;

create table if not exists public.tenant_fiscalizacoes (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  tipo_key text not null references public.fiscalizacao_tipos(key),
  nome_exibicao text not null,
  secretaria_vinculada text not null default '',
  ativo boolean not null default true,
  config jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  unique (tenant_id, tipo_key)
);

-- ---------------------------------------------------------------------
-- 4. Legislação municipal versionada
-- ---------------------------------------------------------------------
create table if not exists public.tenant_leis (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  escopo text not null check (escopo in ('geral_municipio', 'especifica_fiscalizacao')),
  fiscalizacao_tipo_key text references public.fiscalizacao_tipos(key),
  titulo text not null check (length(titulo) between 3 and 300),
  numero_lei text,
  ano integer check (ano is null or ano between 1800 and 2200),
  ementa text not null default '',
  arquivo_url text,
  texto_extraido text,
  origem text not null check (origem in ('upload_manual', 'busca_automatica')),
  status_validacao text not null default 'pendente_revisao' check (status_validacao in ('pendente_revisao', 'ativa', 'revogada')),
  vigencia_inicio date,
  vigencia_fim date,
  sha256_hash text check (sha256_hash is null or sha256_hash ~ '^[0-9a-f]{64}$'),
  criado_por uuid,
  aprovado_por uuid,
  aprovado_em timestamptz,
  created_at timestamptz not null default now(),
  check ((escopo = 'geral_municipio' and fiscalizacao_tipo_key is null) or (escopo = 'especifica_fiscalizacao' and fiscalizacao_tipo_key is not null)),
  check (vigencia_fim is null or vigencia_inicio is null or vigencia_fim >= vigencia_inicio)
);
create unique index if not exists tenant_leis_hash_uq on public.tenant_leis (tenant_id, sha256_hash) where sha256_hash is not null;
create unique index if not exists tenant_leis_numero_uq on public.tenant_leis (tenant_id, coalesce(fiscalizacao_tipo_key, ''), lower(numero_lei), ano)
  where numero_lei is not null and ano is not null and status_validacao <> 'revogada';
create index if not exists tenant_leis_tenant_idx on public.tenant_leis (tenant_id, status_validacao);

create table if not exists public.tenant_lei_dispositivos (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  lei_id uuid not null references public.tenant_leis(id) on delete cascade,
  tipo text not null default 'artigo' check (tipo in ('artigo', 'paragrafo', 'inciso', 'alinea', 'anexo')),
  rotulo text not null,
  secao text not null default '',
  texto text not null,
  ordem integer not null default 0,
  fiscalizacoes_relacionadas text[] not null default '{}',
  admite_intimacao_previa boolean,
  prazo_padrao_dias integer check (prazo_padrao_dias is null or prazo_padrao_dias between 0 and 3650),
  penalidade_base text not null default '',
  palavras_chave text[] not null default '{}',
  status_validacao text not null default 'pendente_revisao' check (status_validacao in ('pendente_revisao', 'ativo', 'rejeitado')),
  classificado_por text not null default 'manual' check (classificado_por in ('ia', 'heuristica', 'manual', 'importacao')),
  busca tsvector,
  created_at timestamptz not null default now(),
  unique (lei_id, rotulo)
);
create index if not exists tenant_lei_dispositivos_lei_idx on public.tenant_lei_dispositivos (lei_id, ordem);
create index if not exists tenant_lei_dispositivos_busca_idx on public.tenant_lei_dispositivos using gin (busca);
create index if not exists tenant_lei_dispositivos_fisc_idx on public.tenant_lei_dispositivos using gin (fiscalizacoes_relacionadas);

-- ---------------------------------------------------------------------
-- 5. Funções de direito de acesso (fail-closed)
-- ---------------------------------------------------------------------
create or replace function public.is_platform_admin() returns boolean
language sql stable security definer set search_path = ''
as $$ select auth.uid() is not null and exists (select 1 from public.platform_admins p where p.user_id = auth.uid()) $$;

create or replace function public.get_my_tenant_id() returns uuid
language sql stable security definer set search_path = ''
as $$ select tu.tenant_id from public.tenant_users tu where tu.user_id = auth.uid() and tu.active limit 1 $$;

create or replace function public.get_my_role() returns text
language sql stable security definer set search_path = ''
as $$ select tu.role from public.tenant_users tu where tu.user_id = auth.uid() and tu.active limit 1 $$;

create or replace function public.is_sandbox_user() returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce((select tu.is_sandbox from public.tenant_users tu where tu.user_id = auth.uid() limit 1), false) $$;

create or replace function public.is_tenant_active(p_tenant uuid) returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce((select t.status = 'active' or (t.status = 'trial' and (t.trial_ends_at is null or t.trial_ends_at > now()))
                        from public.tenants t where t.id = p_tenant), false) $$;

-- núcleo sem restrição de quem pergunta (uso interno de gatilhos e funções)
create or replace function app.modulo_efetivo(p_tenant uuid, p_feature text) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_o public.tenant_feature_overrides; v_plano boolean;
begin
  if not exists (select 1 from public.features f where f.key = p_feature) then
    return jsonb_build_object('enabled', false, 'origem', 'inexistente');
  end if;
  if not public.is_tenant_active(p_tenant) then
    return jsonb_build_object('enabled', false, 'origem', 'tenant_inativo');
  end if;
  select * into v_o from public.tenant_feature_overrides o
   where o.tenant_id = p_tenant and o.feature_key = p_feature and (o.expires_at is null or o.expires_at > now());
  if v_o.id is not null then
    return jsonb_build_object('enabled', v_o.enabled, 'origem', 'personalizado', 'expires_at', v_o.expires_at);
  end if;
  select pf.enabled into v_plano from public.plan_features pf join public.tenants t on t.plan_id = pf.plan_id
   where t.id = p_tenant and pf.feature_key = p_feature;
  return jsonb_build_object('enabled', coalesce(v_plano, false), 'origem', case when v_plano is null then 'fora_do_plano' else 'plano' end);
end $$;

-- pública: o usuário só pergunta pelo próprio município (admin da plataforma e servidor perguntam por qualquer um)
create or replace function public.tenant_has_feature(p_tenant uuid, p_feature text) returns boolean
language plpgsql stable security definer set search_path = ''
as $$ begin
  if auth.uid() is not null and not public.is_platform_admin() and p_tenant is distinct from public.get_my_tenant_id() then
    return false;
  end if;
  return coalesce((app.modulo_efetivo(p_tenant, p_feature)->>'enabled')::boolean, false);
end $$;

create or replace function public.current_tenant_has_feature(p_feature text) returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce((app.modulo_efetivo(public.get_my_tenant_id(), p_feature)->>'enabled')::boolean, false) $$;

-- usado pelas Edge Functions (service_role), que conhecem o município pelo slug
create or replace function public.dfp_srv_tem_modulo(p_slug text, p_feature text) returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce((app.modulo_efetivo((select t.id from public.tenants t where t.slug = p_slug), p_feature)->>'enabled')::boolean, false) $$;

create or replace function public.get_my_entitlements() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_tu public.tenant_users; v_t public.tenants; v_p public.plans; v_feat jsonb := '{}'::jsonb; f record;
begin
  select * into v_tu from public.tenant_users tu where tu.user_id = auth.uid() and tu.active;
  if v_tu.user_id is not null then
    select * into v_t from public.tenants t where t.id = v_tu.tenant_id;
    select * into v_p from public.plans p where p.id = v_t.plan_id;
  end if;
  for f in select * from public.features order by category, key loop
    v_feat := v_feat || jsonb_build_object(f.key, case when v_t.id is null
      then jsonb_build_object('enabled', false, 'origem', 'sem_municipio')
      else app.modulo_efetivo(v_t.id, f.key) end || jsonb_build_object('nome', f.name, 'categoria', f.category));
  end loop;
  return jsonb_build_object(
    'is_platform_admin', public.is_platform_admin(),
    'role', v_tu.role,
    'is_sandbox', coalesce(v_tu.is_sandbox, false),
    'fiscalizacoes_permitidas', coalesce(to_jsonb(v_tu.fiscalizacoes_permitidas), '[]'::jsonb),
    'tenant', case when v_t.id is null then null else jsonb_build_object(
      'id', v_t.id, 'slug', v_t.slug, 'name', v_t.name, 'uf', v_t.uf, 'ibge_code', v_t.ibge_code,
      'plan_id', v_t.plan_id, 'plan_name', v_p.name, 'is_billable', v_p.is_billable,
      'status', v_t.status, 'trial_ends_at', v_t.trial_ends_at, 'ativo', public.is_tenant_active(v_t.id),
      'settings', v_t.settings) end,
    'features', v_feat,
    'fiscalizacoes', coalesce((select jsonb_agg(jsonb_build_object('tipo_key', tf.tipo_key, 'nome', tf.nome_exibicao,
        'secretaria', tf.secretaria_vinculada, 'status_tipo', ft.status, 'config', tf.config) order by ft.ordem)
      from public.tenant_fiscalizacoes tf join public.fiscalizacao_tipos ft on ft.key = tf.tipo_key
      where tf.tenant_id = v_t.id and tf.ativo), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------------
-- 6. Gatilhos: ponte com dfp_tenants, sincronia de usuários, regras e auditoria
-- ---------------------------------------------------------------------
create or replace function app.tenant_comercial_de(p_slug text) returns uuid
language sql stable security definer set search_path = ''
as $$ select t.id from public.tenants t where t.slug = p_slug $$;

-- município novo no cadastro operacional → tenant comercial (Essencial em avaliação; demonstração = cortesia)
create or replace function app.dfp_tenants_ponte() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_id uuid;
begin
  if tg_op = 'INSERT' then
    insert into public.tenants (slug, name, uf, plan_id, status, trial_ends_at)
    values (new.id, new.nome_municipio, new.uf,
            case when new.demonstracao then 'personalizado_cortesia' else 'essencial' end,
            case when new.demonstracao then 'active' else 'trial' end,
            case when new.demonstracao then null else now() + interval '30 days' end)
    on conflict (slug) do nothing
    returning id into v_id;
    if v_id is not null and new.demonstracao then
      insert into public.tenant_feature_overrides (tenant_id, feature_key, enabled, reason)
      select v_id, f.key, true, 'Ambiente de demonstração: todos os módulos liberados' from public.features f
      on conflict (tenant_id, feature_key) do nothing;
    end if;
  elsif new.nome_municipio is distinct from old.nome_municipio or new.uf is distinct from old.uf then
    update public.tenants set name = new.nome_municipio, uf = new.uf, updated_at = now() where slug = new.id;
  end if;
  return null;
end $$;
drop trigger if exists dfp_tenants_ponte on public.dfp_tenants;
create trigger dfp_tenants_ponte after insert or update on public.dfp_tenants
  for each row execute function app.dfp_tenants_ponte();

-- todo tenant nasce com Posturas ativa
create or replace function app.tenant_fiscalizacao_padrao() returns trigger
language plpgsql security definer set search_path = ''
as $$ begin
  insert into public.tenant_fiscalizacoes (tenant_id, tipo_key, nome_exibicao, ativo, config)
  select new.id, ft.key, ft.nome, true, ft.config_padrao from public.fiscalizacao_tipos ft where ft.is_default
  on conflict (tenant_id, tipo_key) do nothing;
  return null;
end $$;
drop trigger if exists tenants_fiscalizacao_padrao on public.tenants;
create trigger tenants_fiscalizacao_padrao after insert on public.tenants
  for each row execute function app.tenant_fiscalizacao_padrao();

-- servidores (cadastro operacional) → tenant_users (identidade para RLS comercial)
create or replace function app.papel_comercial(p_role text) returns text
language sql immutable set search_path = ''
as $$ select case p_role when 'admin' then 'admin_municipio' else p_role end $$;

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
  insert into public.tenant_users (user_id, tenant_id, role, active)
  values (new.auth_user_id, v_t, app.papel_comercial(new.role), new.ativo)
  on conflict (user_id) do update set tenant_id = excluded.tenant_id, role = excluded.role, active = excluded.active;
  return null;
end $$;
drop trigger if exists dfp_servidores_sincronizar_usuarios on public.dfp_servidores;
create trigger dfp_servidores_sincronizar_usuarios after insert or update of auth_user_id, role, tenant_id, ativo on public.dfp_servidores
  for each row execute function app.servidores_sincronizar_usuarios();

-- regras dos overrides: justificativa obrigatória quando feito por pessoa; autor e data pelo banco
create or replace function app.overrides_antes_gravar() returns trigger
language plpgsql security definer set search_path = ''
as $$ begin
  new.updated_at := now();
  new.updated_by := coalesce(auth.uid(), new.updated_by);
  if auth.uid() is not null and length(trim(coalesce(new.reason, ''))) < 5 then
    raise exception 'DFP: informe a justificativa da personalização (mín. 5 caracteres)';
  end if;
  if new.expires_at is not null and new.expires_at <= now() then
    raise exception 'DFP: a data de expiração precisa estar no futuro';
  end if;
  return new;
end $$;
drop trigger if exists tenant_feature_overrides_antes on public.tenant_feature_overrides;
create trigger tenant_feature_overrides_antes before insert or update on public.tenant_feature_overrides
  for each row execute function app.overrides_antes_gravar();

-- fiscalizações: pelo menos uma ativa; mais de uma exige o módulo multi_fiscalizacoes
create or replace function app.fiscalizacoes_regras() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_outras integer;
begin
  if tg_op = 'DELETE' then
    if old.ativo and not exists (select 1 from public.tenant_fiscalizacoes x where x.tenant_id = old.tenant_id and x.id <> old.id and x.ativo)
       and exists (select 1 from public.tenants t where t.id = old.tenant_id) then
      raise exception 'DFP: o município precisa de pelo menos uma fiscalização ativa';
    end if;
    return old;
  end if;
  new.nome_exibicao := coalesce(nullif(trim(new.nome_exibicao), ''), (select ft.nome from public.fiscalizacao_tipos ft where ft.key = new.tipo_key));
  if tg_op = 'UPDATE' and old.ativo and not new.ativo
     and not exists (select 1 from public.tenant_fiscalizacoes x where x.tenant_id = new.tenant_id and x.tipo_key <> new.tipo_key and x.ativo) then
    raise exception 'DFP: o município precisa de pelo menos uma fiscalização ativa';
  end if;
  if new.ativo and (select ft.status from public.fiscalizacao_tipos ft where ft.key = new.tipo_key) = 'a_desenvolver' then
    raise exception 'DFP: esta fiscalização está a desenvolver: cadastre-a desativada (a legislação já pode ser preparada)';
  end if;
  if new.ativo then
    -- compara por tipo (não por id): no INSERT ... ON CONFLICT a linha existente do mesmo tipo não conta como outra
    select count(*) into v_outras from public.tenant_fiscalizacoes x where x.tenant_id = new.tenant_id and x.ativo and x.tipo_key <> new.tipo_key;
    if v_outras >= 1 and not coalesce((app.modulo_efetivo(new.tenant_id, 'multi_fiscalizacoes')->>'enabled')::boolean, false) then
      raise exception 'DFP: mais de uma fiscalização ativa exige o módulo Multi-Fiscalizações (plano Enterprise ou personalizado)';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists tenant_fiscalizacoes_regras on public.tenant_fiscalizacoes;
create trigger tenant_fiscalizacoes_regras before insert or update or delete on public.tenant_fiscalizacoes
  for each row execute function app.fiscalizacoes_regras();

-- trilha comercial imutável (plano, status, overrides, fiscalizações)
create or replace function app.feature_audit_hash() returns trigger
language plpgsql set search_path = ''
as $$ begin
  new.ocorrido_em := now();
  new.ator := coalesce(new.ator, auth.uid());
  new.hash_sha256 := app.sha256_hex(concat_ws('|', new.tenant_id::text, new.evento, new.alvo, new.antes::text, new.depois::text,
    new.motivo, new.ator::text, to_char(new.ocorrido_em at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US'),
    (select a.hash_sha256 from public.feature_audit_log a order by a.id desc limit 1)));
  return new;
end $$;
drop trigger if exists feature_audit_log_hash on public.feature_audit_log;
create trigger feature_audit_log_hash before insert on public.feature_audit_log for each row execute function app.feature_audit_hash();
drop trigger if exists feature_audit_log_imutavel on public.feature_audit_log;
create trigger feature_audit_log_imutavel before update or delete on public.feature_audit_log for each row execute function app.bloquear_alteracao();

create or replace function app.feature_auditar() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_tenant uuid; v_evento text; v_alvo text; v_antes jsonb; v_depois jsonb; v_motivo text;
begin
  if tg_table_name = 'tenants' then
    if tg_op = 'INSERT' then
      v_tenant := new.id; v_evento := 'TENANT_CRIADO'; v_alvo := new.slug;
      v_depois := jsonb_build_object('plan_id', new.plan_id, 'status', new.status, 'trial_ends_at', new.trial_ends_at);
    elsif new.plan_id is distinct from old.plan_id or new.status is distinct from old.status or new.trial_ends_at is distinct from old.trial_ends_at then
      v_tenant := new.id; v_evento := case when new.plan_id is distinct from old.plan_id then 'PLANO_ALTERADO' else 'STATUS_ALTERADO' end; v_alvo := new.slug;
      v_antes := jsonb_build_object('plan_id', old.plan_id, 'status', old.status, 'trial_ends_at', old.trial_ends_at);
      v_depois := jsonb_build_object('plan_id', new.plan_id, 'status', new.status, 'trial_ends_at', new.trial_ends_at);
    else
      return null;
    end if;
  elsif tg_table_name = 'tenant_feature_overrides' then
    v_tenant := coalesce(new.tenant_id, old.tenant_id); v_alvo := coalesce(new.feature_key, old.feature_key);
    v_evento := case tg_op when 'INSERT' then 'MODULO_PERSONALIZADO' when 'UPDATE' then 'MODULO_PERSONALIZADO_ALTERADO' else 'MODULO_PERSONALIZACAO_REMOVIDA' end;
    v_antes := case when tg_op <> 'INSERT' then jsonb_build_object('enabled', old.enabled, 'expires_at', old.expires_at) end;
    v_depois := case when tg_op <> 'DELETE' then jsonb_build_object('enabled', new.enabled, 'expires_at', new.expires_at) end;
    v_motivo := case when tg_op <> 'DELETE' then new.reason else old.reason end;
  else -- tenant_fiscalizacoes
    v_tenant := coalesce(new.tenant_id, old.tenant_id); v_alvo := coalesce(new.tipo_key, old.tipo_key);
    if tg_op = 'UPDATE' and new.ativo is not distinct from old.ativo and new.nome_exibicao is not distinct from old.nome_exibicao
       and new.secretaria_vinculada is not distinct from old.secretaria_vinculada then
      return null;
    end if;
    v_evento := case when tg_op = 'INSERT' then 'FISCALIZACAO_ADICIONADA' when tg_op = 'DELETE' then 'FISCALIZACAO_REMOVIDA'
                     when new.ativo and not old.ativo then 'FISCALIZACAO_ATIVADA' when old.ativo and not new.ativo then 'FISCALIZACAO_DESATIVADA'
                     else 'FISCALIZACAO_ALTERADA' end;
    v_antes := case when tg_op <> 'INSERT' then jsonb_build_object('ativo', old.ativo, 'nome', old.nome_exibicao, 'secretaria', old.secretaria_vinculada) end;
    v_depois := case when tg_op <> 'DELETE' then jsonb_build_object('ativo', new.ativo, 'nome', new.nome_exibicao, 'secretaria', new.secretaria_vinculada) end;
  end if;
  insert into public.feature_audit_log (tenant_id, evento, alvo, antes, depois, motivo) values (v_tenant, v_evento, v_alvo, v_antes, v_depois, v_motivo);
  return null;
end $$;
drop trigger if exists tenants_auditar on public.tenants;
create trigger tenants_auditar after insert or update on public.tenants for each row execute function app.feature_auditar();
drop trigger if exists tenant_feature_overrides_auditar on public.tenant_feature_overrides;
create trigger tenant_feature_overrides_auditar after insert or update or delete on public.tenant_feature_overrides for each row execute function app.feature_auditar();
drop trigger if exists tenant_fiscalizacoes_auditar on public.tenant_fiscalizacoes;
create trigger tenant_fiscalizacoes_auditar after insert or update or delete on public.tenant_fiscalizacoes for each row execute function app.feature_auditar();

create or replace function app.tenants_antes_gravar() returns trigger
language plpgsql set search_path = ''
as $$ begin
  new.updated_at := now();
  if new.status = 'trial' and new.trial_ends_at is null and tg_op = 'UPDATE' and old.status <> 'trial' then
    new.trial_ends_at := now() + interval '30 days';
  end if;
  return new;
end $$;
drop trigger if exists tenants_antes_gravar on public.tenants;
create trigger tenants_antes_gravar before insert or update on public.tenants for each row execute function app.tenants_antes_gravar();

-- legislação: tenant e autor pelo banco; aprovação só por admin; busca textual
create or replace function app.eh_admin_do_tenant(p_tenant uuid) returns boolean
language sql stable security definer set search_path = ''
as $$ select public.is_platform_admin() or (public.get_my_tenant_id() = p_tenant and public.get_my_role() = 'admin_municipio') $$;

create or replace function app.leis_antes_gravar() returns trigger
language plpgsql security definer set search_path = ''
as $$ begin
  if auth.uid() is not null then
    if not app.eh_admin_do_tenant(new.tenant_id) then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
    if tg_op = 'INSERT' then new.criado_por := auth.uid(); end if;
  end if;
  if new.status_validacao = 'ativa' and (tg_op = 'INSERT' or old.status_validacao <> 'ativa') then
    new.aprovado_por := coalesce(auth.uid(), new.aprovado_por); new.aprovado_em := now();
  end if;
  return new;
end $$;
drop trigger if exists tenant_leis_antes_gravar on public.tenant_leis;
create trigger tenant_leis_antes_gravar before insert or update on public.tenant_leis for each row execute function app.leis_antes_gravar();

create or replace function app.dispositivos_antes_gravar() returns trigger
language plpgsql security definer set search_path = ''
as $$ begin
  new.tenant_id := (select l.tenant_id from public.tenant_leis l where l.id = new.lei_id);
  if auth.uid() is not null and not app.eh_admin_do_tenant(new.tenant_id) then
    raise exception 'DFP: apenas administradores' using errcode = '42501';
  end if;
  new.busca := to_tsvector('portuguese', coalesce(new.rotulo, '') || ' ' || coalesce(new.secao, '') || ' ' || coalesce(new.texto, '') || ' '
                           || coalesce(array_to_string(new.palavras_chave, ' '), '') || ' ' || coalesce(new.penalidade_base, ''));
  return new;
end $$;
drop trigger if exists tenant_lei_dispositivos_antes_gravar on public.tenant_lei_dispositivos;
create trigger tenant_lei_dispositivos_antes_gravar before insert or update on public.tenant_lei_dispositivos for each row execute function app.dispositivos_antes_gravar();

-- ---------------------------------------------------------------------
-- 7. Painel da plataforma (somente platform_admins)
-- ---------------------------------------------------------------------
create or replace function public.plataforma_municipios() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$ begin
  if not public.is_platform_admin() then raise exception 'DFP: exclusivo da administração da plataforma' using errcode = '42501'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', t.id, 'slug', t.slug, 'name', t.name, 'uf', t.uf, 'ibge_code', t.ibge_code, 'plan_id', t.plan_id,
      'plan_name', p.name, 'is_billable', p.is_billable, 'status', t.status, 'trial_ends_at', t.trial_ends_at,
      'ativo', public.is_tenant_active(t.id), 'max_active_users', p.max_active_users,
      'usuarios_ativos', (select count(*) from public.dfp_servidores s where s.tenant_id = t.slug and s.ativo),
      'fiscalizacoes_ativas', (select count(*) from public.tenant_fiscalizacoes f where f.tenant_id = t.id and f.ativo),
      'leis_pendentes', (select count(*) from public.tenant_leis l where l.tenant_id = t.id and l.status_validacao = 'pendente_revisao')
             + (select count(*) from public.tenant_lei_dispositivos d where d.tenant_id = t.id and d.status_validacao = 'pendente_revisao'))
    order by t.name) from public.tenants t join public.plans p on p.id = t.plan_id), '[]'::jsonb);
end $$;

create or replace function public.plataforma_modulos(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$ begin
  if not public.is_platform_admin() then raise exception 'DFP: exclusivo da administração da plataforma' using errcode = '42501'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'key', f.key, 'nome', f.name, 'categoria', f.category, 'addon', f.is_addon_eligible, 'descricao', f.description,
      'no_plano', coalesce(pf.enabled, false),
      'override', case when o.id is null then null else jsonb_build_object('enabled', o.enabled, 'expires_at', o.expires_at,
                    'reason', o.reason, 'updated_at', o.updated_at, 'vigente', o.expires_at is null or o.expires_at > now()) end,
      'efetivo', app.modulo_efetivo(p_tenant, f.key))
    order by array_position(array['core', 'gestao', 'enterprise', 'addon'], f.category), f.key)
    from public.features f
    join public.tenants t on t.id = p_tenant
    left join public.plan_features pf on pf.plan_id = t.plan_id and pf.feature_key = f.key
    left join public.tenant_feature_overrides o on o.tenant_id = p_tenant and o.feature_key = f.key), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------------
-- 8. Carga inicial: municípios já existentes ganham tenant comercial e Posturas ativa
-- ---------------------------------------------------------------------
insert into public.tenants (slug, name, uf, plan_id, status, trial_ends_at)
select d.id, d.nome_municipio, d.uf,
       case when d.demonstracao then 'personalizado_cortesia' else 'essencial' end,
       case when d.demonstracao then 'active' else 'trial' end,
       case when d.demonstracao then null else now() + interval '30 days' end
  from public.dfp_tenants d
on conflict (slug) do nothing;
insert into public.tenant_feature_overrides (tenant_id, feature_key, enabled, reason)
select t.id, f.key, true, 'Ambiente de demonstração: todos os módulos liberados'
  from public.tenants t join public.dfp_tenants d on d.id = t.slug and d.demonstracao cross join public.features f
on conflict (tenant_id, feature_key) do nothing;
insert into public.tenant_fiscalizacoes (tenant_id, tipo_key, nome_exibicao, ativo, config)
select t.id, ft.key, ft.nome, true, ft.config_padrao from public.tenants t cross join public.fiscalizacao_tipos ft where ft.is_default
on conflict (tenant_id, tipo_key) do nothing;
insert into public.tenant_users (user_id, tenant_id, role, active)
select s.auth_user_id, t.id, app.papel_comercial(s.role), s.ativo
  from public.dfp_servidores s join public.tenants t on t.slug = s.tenant_id where s.auth_user_id is not null
on conflict (user_id) do update set tenant_id = excluded.tenant_id, role = excluded.role, active = excluded.active;

-- ---------------------------------------------------------------------
-- 9. Bloqueio comercial nas operações (fail-closed)
-- ---------------------------------------------------------------------
-- Toda RPC operacional passa por app.exigir_servidor(): município suspenso, cancelado, com avaliação vencida
-- ou sem o núcleo de campo não opera.
create or replace function app.exigir_servidor() returns public.dfp_servidores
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

-- ---------------------------------------------------------------------
-- 10. Armazenamento das leis (bucket privado, pasta por município)
-- ---------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('dfp-leis', 'dfp-leis', false, 52428800, array['application/pdf', 'text/plain'])
on conflict (id) do nothing;

drop policy if exists dfp_leis_ler on storage.objects;
drop policy if exists dfp_leis_enviar on storage.objects;
drop policy if exists dfp_leis_apagar on storage.objects;
create policy dfp_leis_ler on storage.objects for select to authenticated using (
  bucket_id = 'dfp-leis' and (public.is_platform_admin() or (storage.foldername(name))[1] = (select app.tenant_atual())));
create policy dfp_leis_enviar on storage.objects for insert to authenticated with check (
  bucket_id = 'dfp-leis' and (public.is_platform_admin()
    or ((storage.foldername(name))[1] = (select app.tenant_atual()) and (select public.get_my_role()) = 'admin_municipio')));
create policy dfp_leis_apagar on storage.objects for delete to authenticated using (
  bucket_id = 'dfp-leis' and public.is_platform_admin());

-- ---------------------------------------------------------------------
-- 11. RLS e permissões
-- ---------------------------------------------------------------------
do $$
declare t text; p record;
begin
  foreach t in array array['plans', 'features', 'plan_features', 'tenants', 'tenant_feature_overrides', 'platform_admins',
                           'tenant_users', 'feature_audit_log', 'fiscalizacao_tipos', 'tenant_fiscalizacoes', 'tenant_leis',
                           'tenant_lei_dispositivos'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from anon, authenticated', t);
    for p in select policyname from pg_policies where schemaname = 'public' and tablename = t loop
      execute format('drop policy %I on public.%I', p.policyname, t);
    end loop;
  end loop;
end $$;

-- comerciais: exclusivo da plataforma (o usuário recebe o que precisa por get_my_entitlements)
create policy plans_plataforma on public.plans for all to authenticated
  using ((select public.is_platform_admin())) with check ((select public.is_platform_admin()));
create policy features_plataforma on public.features for all to authenticated
  using ((select public.is_platform_admin())) with check ((select public.is_platform_admin()));
create policy plan_features_plataforma on public.plan_features for all to authenticated
  using ((select public.is_platform_admin())) with check ((select public.is_platform_admin()));
create policy tenants_plataforma on public.tenants for all to authenticated
  using ((select public.is_platform_admin())) with check ((select public.is_platform_admin()));
create policy overrides_plataforma on public.tenant_feature_overrides for all to authenticated
  using ((select public.is_platform_admin())) with check ((select public.is_platform_admin()));
create policy feature_audit_plataforma on public.feature_audit_log for select to authenticated
  using ((select public.is_platform_admin()));
-- platform_admins: nenhuma política (só SQL Editor / service_role)

create policy tenant_users_ler on public.tenant_users for select to authenticated using (
  user_id = auth.uid() or (select public.is_platform_admin())
  or (tenant_id = (select public.get_my_tenant_id()) and (select public.get_my_role()) in ('admin_municipio', 'diretor', 'coordenador')));
create policy tenant_users_plataforma on public.tenant_users for update to authenticated
  using ((select public.is_platform_admin())) with check ((select public.is_platform_admin()));

create policy fiscalizacao_tipos_ler on public.fiscalizacao_tipos for select to authenticated using (true);
create policy fiscalizacao_tipos_plataforma on public.fiscalizacao_tipos for all to authenticated
  using ((select public.is_platform_admin())) with check ((select public.is_platform_admin()));

create policy tenant_fiscalizacoes_ler on public.tenant_fiscalizacoes for select to authenticated using (
  tenant_id = (select public.get_my_tenant_id()) or (select public.is_platform_admin()));
create policy tenant_fiscalizacoes_plataforma on public.tenant_fiscalizacoes for all to authenticated
  using ((select public.is_platform_admin())) with check ((select public.is_platform_admin()));

create policy tenant_leis_ler on public.tenant_leis for select to authenticated using (
  (select public.is_platform_admin())
  or (tenant_id = (select public.get_my_tenant_id())
      and (status_validacao = 'ativa' or (select public.get_my_role()) in ('admin_municipio', 'diretor', 'coordenador'))));
create policy tenant_leis_gravar on public.tenant_leis for insert to authenticated with check (app.eh_admin_do_tenant(tenant_id));
create policy tenant_leis_alterar on public.tenant_leis for update to authenticated
  using (app.eh_admin_do_tenant(tenant_id)) with check (app.eh_admin_do_tenant(tenant_id));
create policy tenant_leis_apagar on public.tenant_leis for delete to authenticated
  using (app.eh_admin_do_tenant(tenant_id) and status_validacao <> 'ativa');

create policy tenant_lei_dispositivos_ler on public.tenant_lei_dispositivos for select to authenticated using (
  (select public.is_platform_admin())
  or (tenant_id = (select public.get_my_tenant_id())
      and (status_validacao = 'ativo' or (select public.get_my_role()) in ('admin_municipio', 'diretor', 'coordenador'))));
create policy tenant_lei_dispositivos_gravar on public.tenant_lei_dispositivos for insert to authenticated with check (app.eh_admin_do_tenant(tenant_id));
create policy tenant_lei_dispositivos_alterar on public.tenant_lei_dispositivos for update to authenticated
  using (app.eh_admin_do_tenant(tenant_id)) with check (app.eh_admin_do_tenant(tenant_id));
create policy tenant_lei_dispositivos_apagar on public.tenant_lei_dispositivos for delete to authenticated
  using (app.eh_admin_do_tenant(tenant_id));

grant select, insert, update, delete on public.plans, public.features, public.plan_features, public.tenants,
  public.tenant_feature_overrides, public.fiscalizacao_tipos, public.tenant_fiscalizacoes, public.tenant_leis,
  public.tenant_lei_dispositivos to authenticated;
grant select, update on public.tenant_users to authenticated;
grant select on public.feature_audit_log to authenticated;

-- módulos operacionais existentes: exigem o módulo no município (política RESTRITIVA, soma-se às atuais)
do $$
declare r record;
begin
  for r in select * from (values ('dfp_demandas', 'campo_core'), ('dfp_documentos', 'campo_core'), ('dfp_numeracao_reservas', 'campo_core'),
                                 ('dfp_comunicacoes', 'campo_core'), ('dfp_comunicacoes_eventos', 'campo_core'),
                                 ('dfp_verificacoes_assinatura', 'campo_core'), ('dfp_legislacao', 'campo_core'),
                                 ('dfp_conectores', 'api_webhooks'), ('dfp_eventos_saida', 'api_webhooks')) as x(tabela, modulo) loop
    if to_regclass('public.' || r.tabela) is not null then
      execute format('drop policy if exists %I on public.%I', r.tabela || '_modulo', r.tabela);
      execute format('create policy %I on public.%I as restrictive for all to authenticated using ((select public.current_tenant_has_feature(%L))) with check ((select public.current_tenant_has_feature(%L)))',
                     r.tabela || '_modulo', r.tabela, r.modulo, r.modulo);
    end if;
  end loop;
end $$;

-- funções: o app chama só as públicas de leitura de direitos; as internas e as de servidor ficam fechadas
revoke all on function app.modulo_efetivo(uuid, text) from public, anon, authenticated;
revoke all on function app.tenant_comercial_de(text) from public, anon, authenticated;
revoke all on function app.dfp_tenants_ponte() from public, anon, authenticated;
revoke all on function app.tenant_fiscalizacao_padrao() from public, anon, authenticated;
revoke all on function app.papel_comercial(text) from public, anon, authenticated;
revoke all on function app.servidores_sincronizar_usuarios() from public, anon, authenticated;
revoke all on function app.overrides_antes_gravar() from public, anon, authenticated;
revoke all on function app.fiscalizacoes_regras() from public, anon, authenticated;
revoke all on function app.feature_audit_hash() from public, anon, authenticated;
revoke all on function app.feature_auditar() from public, anon, authenticated;
revoke all on function app.tenants_antes_gravar() from public, anon, authenticated;
revoke all on function app.leis_antes_gravar() from public, anon, authenticated;
revoke all on function app.dispositivos_antes_gravar() from public, anon, authenticated;
grant execute on function app.eh_admin_do_tenant(uuid) to authenticated, service_role;
revoke all on function app.eh_admin_do_tenant(uuid) from public, anon;
grant execute on function app.exigir_servidor() to authenticated, service_role;

do $$
declare f text;
begin
  foreach f in array array['public.is_platform_admin()', 'public.get_my_tenant_id()', 'public.get_my_role()', 'public.is_sandbox_user()',
                           'public.is_tenant_active(uuid)', 'public.tenant_has_feature(uuid, text)', 'public.current_tenant_has_feature(text)',
                           'public.get_my_entitlements()', 'public.plataforma_municipios()', 'public.plataforma_modulos(uuid)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
end $$;
revoke all on function public.dfp_srv_tem_modulo(text, text) from public, anon, authenticated;
grant execute on function public.dfp_srv_tem_modulo(text, text) to service_role;

notify pgrst, 'reload schema';
