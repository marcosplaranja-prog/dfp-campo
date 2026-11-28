-- =====================================================================
-- DFP Campo v2.1 — Esquema-base (genérico, sem dados de nenhum município)
-- Supabase / PostgreSQL 15+
--
-- Este arquivo NÃO contém dados de município. Depois dele:
--   • protótipo/demonstração:  supabase/seed.sql            (município fictício)
--   • prefeitura real:         supabase/municipios/<id>.sql (município, coordenações, valores)
--   • banco v1 existente:      supabase/legado/migrar_v1.sql (define dfp.tenant_legado e chama este arquivo)
-- Mudanças futuras: crie um NOVO arquivo em migrations/ (não edite este depois de aplicado em produção).
--
-- O que esta migração faz (idempotente — pode ser executada de novo):
--   1. Liga cada servidor a um usuário do Supabase Auth (sem senhas no app).
--   2. RLS real por município (tenant), papel e coordenação.
--   3. Numeração oficial atômica + talão digital (faixas reservadas) para uso offline.
--   4. Documentos oficiais imutáveis (sem UPDATE/DELETE direto; só via funções).
--   5. Validador público com código obrigatório, dados mínimos e limite de tentativas.
--   6. Trilha de auditoria append-only com hash encadeado (SHA-256) e verificação.
--   7. Buckets privados, escrita única, por pasta de município.
--   8. Saída de webhooks (outbox) processada no servidor, com segredo HMAC fora do app.
--   9. Tabela de valores por vigência (data do fato) e base jurídica por município.
--  10. Migra os dados da v1 e fecha as políticas abertas ("using (true)").
--
-- Execute no SQL Editor do projeto (papel postgres). Faça backup antes.
-- =====================================================================

begin;

create schema if not exists app;
revoke all on schema app from public;
grant usage on schema app to authenticated, service_role;

-- ---------------------------------------------------------------------
-- 0. Utilitários puros
-- ---------------------------------------------------------------------
create or replace function app.sha256_hex(p text)
returns text language sql immutable parallel safe set search_path = ''
as $$ select encode(sha256(convert_to(coalesce(p, ''), 'UTF8')), 'hex') $$;

create or replace function app.zpad(p_n integer, p_len integer)
returns text language sql immutable parallel safe set search_path = ''
as $$ select case when length(p_n::text) >= p_len then p_n::text else lpad(p_n::text, p_len, '0') end $$;

-- CNPJ numérico e alfanumérico (IN RFB 2.229/2024, em produção desde jul/2026):
-- cada caractere vale (código ASCII − 48); DV por módulo 11.
create or replace function app.cnpj_valido(p text)
returns boolean language plpgsql immutable set search_path = ''
as $$
declare
  s text := upper(regexp_replace(coalesce(p, ''), '[^0-9A-Za-z]', '', 'g'));
  w1 integer[] := array[5,4,3,2,9,8,7,6,5,4,3,2];
  w2 integer[] := array[6,5,4,3,2,9,8,7,6,5,4,3,2];
  soma integer; r integer; i integer;
begin
  if s !~ '^[0-9A-Z]{12}[0-9]{2}$' or s ~ '^(.)\1{13}$' then return false; end if;
  soma := 0;
  for i in 1..12 loop soma := soma + (ascii(substr(s, i, 1)) - 48) * w1[i]; end loop;
  r := soma % 11; r := case when r < 2 then 0 else 11 - r end;
  if r <> substr(s, 13, 1)::integer then return false; end if;
  soma := 0;
  for i in 1..13 loop soma := soma + (ascii(substr(s, i, 1)) - 48) * w2[i]; end loop;
  r := soma % 11; r := case when r < 2 then 0 else 11 - r end;
  return r = substr(s, 14, 1)::integer;
end $$;

create or replace function app.cpf_valido(p text)
returns boolean language plpgsql immutable set search_path = ''
as $$
declare s text := regexp_replace(coalesce(p, ''), '[^0-9]', '', 'g'); soma integer; r integer; i integer;
begin
  if length(s) <> 11 or s ~ '^(.)\1{10}$' then return false; end if;
  soma := 0; for i in 1..9 loop soma := soma + substr(s, i, 1)::integer * (11 - i); end loop;
  r := (soma * 10) % 11; if r = 10 then r := 0; end if;
  if r <> substr(s, 10, 1)::integer then return false; end if;
  soma := 0; for i in 1..10 loop soma := soma + substr(s, i, 1)::integer * (12 - i); end loop;
  r := (soma * 10) % 11; if r = 10 then r := 0; end if;
  return r = substr(s, 11, 1)::integer;
end $$;

create or replace function app.documento_fiscal_valido(p text)
returns boolean language sql immutable set search_path = ''
as $$
  select case
    when coalesce(trim(p), '') = '' then true
    when length(regexp_replace(p, '[^0-9A-Za-z]', '', 'g')) = 11 then app.cpf_valido(p)
    else app.cnpj_valido(p)
  end
$$;

create or replace function app.data_valida(p text)
returns date language plpgsql immutable set search_path = ''
as $$ begin
  if p is null or p !~ '^\d{4}-\d{2}-\d{2}' then return null; end if;
  return substr(p, 1, 10)::date;
exception when others then return null;
end $$;

-- ---------------------------------------------------------------------
-- 1. Municípios (tenants), coordenações e servidores
-- ---------------------------------------------------------------------
create table if not exists public.dfp_tenants (
  id text primary key check (id ~ '^[a-z0-9][a-z0-9_-]{1,40}$'),
  nome_municipio text not null,
  uf char(2) not null default 'RJ',
  sigla_orgao text,
  dominio_email text,
  validation_base_url text check (validation_base_url is null or validation_base_url ~ '^https://'),
  identidade jsonb not null default '{}'::jsonb,
  canais jsonb not null default '{}'::jsonb,
  geo_layers jsonb not null default '{}'::jsonb,
  limites jsonb not null default '{"ia_por_hora": 60, "emails_por_hora": 30}'::jsonb,
  ativo boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.dfp_tenants alter column uf drop default;
-- v2.1: configuração por município (nada disso fica no código)
alter table public.dfp_tenants add column if not exists fuso_horario text not null default 'America/Sao_Paulo';
alter table public.dfp_tenants add column if not exists numeracao jsonb not null
  default '{"prefixos": {"AI": "AI", "INT": "INT"}, "digitos": 4, "talao_validade_dias": 45}'::jsonb;
alter table public.dfp_tenants add column if not exists territorio jsonb not null default '{}'::jsonb;
alter table public.dfp_tenants add column if not exists legado_v1 boolean not null default false;
alter table public.dfp_tenants add column if not exists demonstracao boolean not null default false;

-- Fuso do município (AC, AM, MT, MS, RO, RR e Noronha não usam o horário de Brasília)
create or replace function app.fuso_valido(p text) returns boolean
language plpgsql stable set search_path = ''
as $$ begin
  perform now() at time zone p;
  return coalesce(p, '') <> '';
exception when others then return false;
end $$;

create or replace function app.fuso(p_tenant text) returns text
language sql stable security definer set search_path = ''
as $$ select coalesce((select t.fuso_horario from public.dfp_tenants t where t.id = p_tenant), 'America/Sao_Paulo') $$;

create or replace function app.hoje(p_tenant text) returns date
language sql stable security definer set search_path = ''
as $$ select (now() at time zone app.fuso(p_tenant))::date $$;

-- Prefixo oficial da série no município (ex.: AI, INT; outro município pode usar AIF, NOT…)
create or replace function app.prefixo(p_tenant text, p_serie text) returns text
language sql stable security definer set search_path = ''
as $$ select coalesce(upper(nullif(trim((select t.numeracao->'prefixos'->>p_serie from public.dfp_tenants t where t.id = p_tenant)), '')), p_serie) $$;

create or replace function app.digitos(p_tenant text) returns integer
language sql stable security definer set search_path = ''
as $$ select least(8, greatest(3, coalesce((select (t.numeracao->>'digitos')::integer from public.dfp_tenants t where t.id = p_tenant), 4))) $$;

-- Banco da v1 (dados sem município): exige que o operador diga a qual município eles pertencem.
-- Uso: set dfp.tenant_legado = 'niteroi-rj';  (feito por supabase/legado/migrar_v1.sql)
create or replace function app.tenant_legado() returns text
language plpgsql volatile set search_path = ''
as $$
declare v text := nullif(trim(coalesce(current_setting('dfp.tenant_legado', true), '')), '');
begin
  if v is null then
    raise exception 'DFP: banco da v1 detectado (registros sem município). Rode supabase/legado/migrar_v1.sql — veja docs/IMPLANTACAO.md' using errcode = 'P0001';
  end if;
  insert into public.dfp_tenants (id, nome_municipio, uf, legado_v1) values (v, v, 'XX', true)
  on conflict (id) do update set legado_v1 = true;
  return v;
end $$;

create table if not exists public.dfp_coordenacoes (
  tenant_id text not null references public.dfp_tenants(id) on delete cascade,
  nome text not null check (length(trim(nome)) between 2 and 80),
  ordem integer not null default 0,
  created_at timestamptz not null default now(),
  primary key (tenant_id, nome)
);


create table if not exists public.dfp_servidores (
  id text primary key check (id ~ '^[A-Za-z0-9_.-]{2,60}$'),
  tenant_id text not null references public.dfp_tenants(id),
  auth_user_id uuid unique,
  nome text not null,
  matricula text not null default '',
  coord text not null default '',
  role text not null default 'fiscal' check (role in ('fiscal', 'coordenador', 'diretor', 'admin')),
  email text not null,
  ativo boolean not null default true,
  seq_ficha integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists dfp_servidores_email_uk on public.dfp_servidores (lower(email));
create index if not exists dfp_servidores_tenant_idx on public.dfp_servidores (tenant_id, role) where ativo;

do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'dfp_servidores_auth_fk') then
    alter table public.dfp_servidores
      add constraint dfp_servidores_auth_fk foreign key (auth_user_id) references auth.users(id) on delete set null;
  end if;
end $$;

-- Migração da v1: dfp_usuarios -> dfp_servidores (sem senhas) e fechamento da tabela antiga
do $$ begin
  if to_regclass('public.dfp_usuarios') is not null then
    insert into public.dfp_servidores (id, tenant_id, nome, matricula, coord, role, email, seq_ficha)
    select u.id, app.tenant_legado(), u.nome, coalesce(u.matricula, ''), coalesce(u.coord, ''),
           case when u.role in ('fiscal', 'coordenador', 'diretor', 'admin') then u.role else 'fiscal' end,
           lower(trim(u.email)), coalesce(u.seq, 0)
      from public.dfp_usuarios u
     where coalesce(trim(u.email), '') <> ''
    on conflict do nothing;
    execute 'drop policy if exists "dfp_usuarios_all" on public.dfp_usuarios';
    execute 'revoke all on table public.dfp_usuarios from anon, authenticated';
    execute 'update public.dfp_usuarios set senha_hash = '''' where coalesce(senha_hash, '''') <> ''''';
    raise notice 'DFP: dfp_usuarios migrada para dfp_servidores e fechada. Após conferir, execute: drop table public.dfp_usuarios;';
  end if;
end $$;

insert into public.dfp_coordenacoes (tenant_id, nome)
select distinct s.tenant_id, s.coord from public.dfp_servidores s where coalesce(trim(s.coord), '') <> ''
on conflict do nothing;

-- ---------------------------------------------------------------------
-- 2. Identidade da sessão (usadas pelas políticas RLS)
-- ---------------------------------------------------------------------
create or replace function app.servidor_id_atual() returns text
language sql stable security definer set search_path = ''
as $$ select s.id from public.dfp_servidores s where s.auth_user_id = auth.uid() and s.ativo limit 1 $$;

create or replace function app.tenant_atual() returns text
language sql stable security definer set search_path = ''
as $$ select s.tenant_id from public.dfp_servidores s where s.auth_user_id = auth.uid() and s.ativo limit 1 $$;

create or replace function app.papel_atual() returns text
language sql stable security definer set search_path = ''
as $$ select s.role from public.dfp_servidores s where s.auth_user_id = auth.uid() and s.ativo limit 1 $$;

create or replace function app.coord_atual() returns text
language sql stable security definer set search_path = ''
as $$ select s.coord from public.dfp_servidores s where s.auth_user_id = auth.uid() and s.ativo limit 1 $$;

create or replace function app.eh_chefia() returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce((select s.role in ('coordenador', 'diretor', 'admin') from public.dfp_servidores s
                        where s.auth_user_id = auth.uid() and s.ativo limit 1), false) $$;

create or replace function app.eh_gestor_geral() returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce((select s.role in ('diretor', 'admin') from public.dfp_servidores s
                        where s.auth_user_id = auth.uid() and s.ativo limit 1), false) $$;

create or replace function app.eh_admin() returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce((select s.role = 'admin' from public.dfp_servidores s
                        where s.auth_user_id = auth.uid() and s.ativo limit 1), false) $$;

create or replace function app.exigir_servidor() returns public.dfp_servidores
language plpgsql stable security definer set search_path = ''
as $$
declare v public.dfp_servidores;
begin
  select * into v from public.dfp_servidores s where s.auth_user_id = auth.uid() and s.ativo limit 1;
  if v.id is null then
    raise exception 'DFP: acesso negado — usuário sem servidor ativo vinculado' using errcode = '42501';
  end if;
  return v;
end $$;

-- ---------------------------------------------------------------------
-- 3. Vínculo automático Auth -> servidor (bloqueia e-mails não cadastrados)
-- ---------------------------------------------------------------------
create or replace function app.vincular_usuario_auth() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_id text;
begin
  update public.dfp_servidores s
     set auth_user_id = new.id, updated_at = now()
   where lower(s.email) = lower(new.email) and s.ativo and s.auth_user_id is null
  returning s.id into v_id;
  if v_id is null then
    raise exception 'DFP: e-mail não autorizado. Solicite o cadastro ao administrador.' using errcode = 'P0001';
  end if;
  return new;
end $$;

drop trigger if exists dfp_vincular_usuario_auth on auth.users;
create trigger dfp_vincular_usuario_auth
  after insert on auth.users for each row execute function app.vincular_usuario_auth();

-- Vincula usuários Auth que já existiam (ex.: criados manualmente no painel)
update public.dfp_servidores s
   set auth_user_id = u.id
  from auth.users u
 where s.auth_user_id is null and lower(u.email) = lower(s.email)
   and not exists (select 1 from public.dfp_servidores x where x.auth_user_id = u.id);

-- ---------------------------------------------------------------------
-- 4. Trilha de auditoria append-only com hash encadeado
-- ---------------------------------------------------------------------
create sequence if not exists public.dfp_auditoria_cadeia_seq;

create table if not exists public.dfp_auditoria (
  id bigint generated always as identity primary key,
  seq_cadeia bigint not null default 0,
  tenant_id text not null,
  ocorrido_em timestamptz not null default clock_timestamp(),
  servidor_id text,
  auth_user_id uuid,
  papel text,
  origem text not null default 'app' check (origem in ('app', 'banco', 'sistema')),
  acao text not null check (acao ~ '^[A-Z][A-Z0-9_]{2,50}$'),
  entidade_tipo text not null,
  entidade_id text,
  detalhes jsonb not null default '{}'::jsonb,
  dispositivo_id text,
  user_agent text,
  latitude double precision,
  longitude double precision,
  precisao_metros double precision,
  capturado_em_dispositivo timestamptz,
  hash_anterior text,
  hash text not null default ''
);
create index if not exists dfp_auditoria_tenant_seq_idx on public.dfp_auditoria (tenant_id, seq_cadeia desc);
create index if not exists dfp_auditoria_entidade_idx on public.dfp_auditoria (tenant_id, entidade_tipo, entidade_id);

create or replace function app.auditoria_hash(a public.dfp_auditoria) returns text
language sql immutable set search_path = ''
as $$
  select app.sha256_hex(
    coalesce(a.hash_anterior, 'GENESIS') || '|' || a.tenant_id || '|' || a.seq_cadeia::text || '|' ||
    to_char(a.ocorrido_em at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US') || '|' ||
    coalesce(a.servidor_id, '') || '|' || a.origem || '|' || a.acao || '|' || a.entidade_tipo || '|' ||
    coalesce(a.entidade_id, '') || '|' || coalesce(a.detalhes::text, '{}'))
$$;

create or replace function app.auditoria_encadear() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_prev text;
begin
  perform pg_advisory_xact_lock(hashtext('dfp_auditoria:' || new.tenant_id));
  select a.hash into v_prev from public.dfp_auditoria a
   where a.tenant_id = new.tenant_id order by a.seq_cadeia desc limit 1;
  new.seq_cadeia := nextval('public.dfp_auditoria_cadeia_seq');
  new.ocorrido_em := clock_timestamp();
  new.hash_anterior := v_prev;
  new.hash := app.auditoria_hash(new);
  return new;
end $$;

create or replace function app.bloquear_alteracao() returns trigger
language plpgsql set search_path = ''
as $$ begin
  raise exception 'DFP: registro append-only (%), alteração/exclusão proibida', tg_table_name using errcode = '42501';
end $$;

drop trigger if exists dfp_auditoria_encadear on public.dfp_auditoria;
create trigger dfp_auditoria_encadear before insert on public.dfp_auditoria
  for each row execute function app.auditoria_encadear();
drop trigger if exists dfp_auditoria_imutavel on public.dfp_auditoria;
create trigger dfp_auditoria_imutavel before update or delete on public.dfp_auditoria
  for each row execute function app.bloquear_alteracao();

create or replace function app.auditar(p_acao text, p_entidade_tipo text, p_entidade_id text,
                                       p_detalhes jsonb default '{}'::jsonb, p_tenant text default null,
                                       p_origem text default 'banco', p_contexto jsonb default '{}'::jsonb)
returns void language plpgsql security definer set search_path = ''
as $$
declare v public.dfp_servidores;
begin
  select * into v from public.dfp_servidores s where s.auth_user_id = auth.uid() and s.ativo limit 1;
  insert into public.dfp_auditoria (tenant_id, servidor_id, auth_user_id, papel, origem, acao, entidade_tipo, entidade_id,
                                    detalhes, dispositivo_id, user_agent, latitude, longitude, precisao_metros, capturado_em_dispositivo)
  values (coalesce(p_tenant, v.tenant_id, 'sistema'), v.id, auth.uid(), coalesce(v.role, 'sistema'),
          case when v.id is null and p_origem = 'banco' then 'sistema' else p_origem end,
          p_acao, p_entidade_tipo, p_entidade_id, coalesce(p_detalhes, '{}'::jsonb),
          left(p_contexto->>'dispositivo_id', 80), left(p_contexto->>'user_agent', 200),
          (p_contexto->>'latitude')::double precision, (p_contexto->>'longitude')::double precision,
          (p_contexto->>'precisao_metros')::double precision,
          case when (p_contexto->>'capturado_em') ~ '^\d{4}-' then (p_contexto->>'capturado_em')::timestamptz end);
end $$;

-- ---------------------------------------------------------------------
-- 5. Numeração oficial e talão digital
-- ---------------------------------------------------------------------
create table if not exists public.dfp_numeracao (
  tenant_id text not null references public.dfp_tenants(id),
  serie text not null,
  ano integer not null,
  ultimo integer not null default 0 check (ultimo >= 0),
  updated_at timestamptz not null default now(),
  primary key (tenant_id, serie, ano)
);

create table if not exists public.dfp_numeracao_reservas (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  serie text not null,
  ano integer not null,
  inicio integer not null,
  fim integer not null check (fim >= inicio),
  servidor_id text not null references public.dfp_servidores(id),
  dispositivo_id text,
  criada_em timestamptz not null default now(),
  inutilizada_em timestamptz,
  inutilizada_por text,
  motivo_inutilizacao text
);
create index if not exists dfp_reservas_busca_idx on public.dfp_numeracao_reservas (tenant_id, serie, ano, servidor_id);

create or replace function app.serie_do_tipo(p_tipo text) returns text
language sql immutable set search_path = ''
as $$ select case
  when upper(coalesce(p_tipo, '')) like 'AUTO%' then 'AI'
  when upper(coalesce(p_tipo, '')) like 'INTIMA%' then 'INT'
  when upper(coalesce(p_tipo, '')) = 'FICHA' then 'FICHA'
  else null end $$;

create or replace function app.alocar_numeros(p_tenant text, p_serie text, p_ano integer, p_qtd integer)
returns table (inicio integer, fim integer)
language plpgsql security definer set search_path = ''
as $$
declare v_fim integer;
begin
  if p_qtd is null or p_qtd < 1 or p_qtd > 50 then raise exception 'DFP: quantidade inválida'; end if;
  insert into public.dfp_numeracao as n (tenant_id, serie, ano, ultimo)
  values (p_tenant, p_serie, p_ano, p_qtd)
  on conflict (tenant_id, serie, ano) do update set ultimo = n.ultimo + excluded.ultimo, updated_at = now()
  returning n.ultimo into v_fim;
  inicio := v_fim - p_qtd + 1;
  fim := v_fim;
  return next;
end $$;

drop function if exists app.formatar_numero(text, integer, integer);
create or replace function app.formatar_numero(p_tenant text, p_serie text, p_ano integer, p_seq integer)
returns text language plpgsql stable security definer set search_path = ''
as $$
declare v_mat text;
begin
  if p_serie in ('AI', 'INT') then
    return app.prefixo(p_tenant, p_serie) || '-' || p_ano::text || '-' || app.zpad(p_seq, app.digitos(p_tenant));
  elsif p_serie like 'FICHA:%' then
    select regexp_replace(s.matricula, '[^0-9]', '', 'g') into v_mat
      from public.dfp_servidores s where s.id = substr(p_serie, 7);
    return coalesce(nullif(v_mat, ''), 'F') || '-' || app.zpad(p_seq, 3);
  end if;
  raise exception 'DFP: série desconhecida: %', p_serie;
end $$;

create or replace function public.dfp_reservar_talao(p_tipo text, p_qtd integer default 10, p_dispositivo_id text default null)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_me public.dfp_servidores := app.exigir_servidor();
  v_serie text; v_ano integer; v_ini integer; v_fim integer; v_id uuid; v_abertas integer; v_nums jsonb;
begin
  if p_qtd is null or p_qtd < 1 or p_qtd > 25 then raise exception 'DFP: reserve entre 1 e 25 números por vez'; end if;
  v_serie := app.serie_do_tipo(p_tipo);
  if v_serie is null then raise exception 'DFP: tipo de talão inválido: %', p_tipo; end if;
  if v_serie = 'FICHA' then
    v_serie := 'FICHA:' || v_me.id; v_ano := 0;
  else
    v_ano := extract(year from app.hoje(v_me.tenant_id))::integer;
  end if;
  select count(*) into v_abertas from public.dfp_numeracao_reservas r
   where r.servidor_id = v_me.id and r.serie = v_serie and r.criada_em > now() - interval '24 hours';
  if v_abertas >= 6 then
    raise exception 'DFP: limite diário de reservas atingido para % — fale com a chefia', p_tipo using errcode = '54000';
  end if;
  select a.inicio, a.fim into v_ini, v_fim from app.alocar_numeros(v_me.tenant_id, v_serie, v_ano, p_qtd) a;
  insert into public.dfp_numeracao_reservas (tenant_id, serie, ano, inicio, fim, servidor_id, dispositivo_id)
  values (v_me.tenant_id, v_serie, v_ano, v_ini, v_fim, v_me.id, left(p_dispositivo_id, 80))
  returning id into v_id;
  select jsonb_agg(jsonb_build_object('seq', g, 'numero', app.formatar_numero(v_me.tenant_id, v_serie, v_ano, g)) order by g)
    into v_nums from generate_series(v_ini, v_fim) g;
  perform app.auditar('RESERVAR_TALAO', 'numeracao', v_id::text,
                      jsonb_build_object('serie', v_serie, 'ano', v_ano, 'inicio', v_ini, 'fim', v_fim), v_me.tenant_id);
  return jsonb_build_object('reserva_id', v_id, 'tipo', upper(p_tipo), 'serie', v_serie, 'ano', v_ano, 'numeros', v_nums);
end $$;

create or replace function public.dfp_inutilizar_reserva(p_reserva_id uuid, p_motivo text)
returns void language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_r public.dfp_numeracao_reservas;
begin
  select * into v_r from public.dfp_numeracao_reservas r where r.id = p_reserva_id and r.tenant_id = v_me.tenant_id;
  if v_r.id is null then raise exception 'DFP: reserva não encontrada'; end if;
  if v_r.servidor_id <> v_me.id and v_me.role not in ('coordenador', 'diretor', 'admin') then
    raise exception 'DFP: sem permissão para inutilizar esta reserva' using errcode = '42501';
  end if;
  if coalesce(trim(p_motivo), '') = '' then raise exception 'DFP: informe o motivo (ex.: aparelho extraviado)'; end if;
  update public.dfp_numeracao_reservas set inutilizada_em = now(), inutilizada_por = v_me.id, motivo_inutilizacao = left(p_motivo, 300)
   where id = p_reserva_id and inutilizada_em is null;
  perform app.auditar('INUTILIZAR_RESERVA', 'numeracao', p_reserva_id::text, jsonb_build_object('motivo', p_motivo), v_me.tenant_id);
end $$;

-- v2.1: relatório da numeração para a chefia — quantos números de cada faixa foram usados e quais sobraram.
-- (números que não serão usados precisam ser inutilizados com motivo, para a série oficial não ter "buracos" sem explicação)
create or replace function public.dfp_relatorio_talao(p_ano integer default null)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_ano integer;
begin
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: relatório restrito à chefia' using errcode = '42501'; end if;
  v_ano := coalesce(p_ano, extract(year from app.hoje(v_me.tenant_id))::integer);
  return coalesce((
    select jsonb_agg(x order by x->>'criada_em') from (
      select jsonb_build_object(
        'reserva_id', r.id, 'serie', r.serie, 'ano', r.ano, 'inicio', r.inicio, 'fim', r.fim,
        'servidor_id', r.servidor_id, 'servidor', s.nome, 'criada_em', r.criada_em,
        'inutilizada_em', r.inutilizada_em, 'motivo_inutilizacao', r.motivo_inutilizacao,
        'usados', (select count(*) from public.dfp_documentos d where d.reserva_id = r.id),
        'nao_usados', (select coalesce(jsonb_agg(app.formatar_numero(r.tenant_id, r.serie, r.ano, g) order by g), '[]'::jsonb)
                         from generate_series(r.inicio, r.fim) g
                        where not exists (select 1 from public.dfp_documentos d
                                           where d.tenant_id = r.tenant_id and d.ano = r.ano and d.seq_num = g
                                             and app.serie_do_tipo(d.tipo) = r.serie))) as x
        from public.dfp_numeracao_reservas r
        join public.dfp_servidores s on s.id = r.servidor_id
       where r.tenant_id = v_me.tenant_id and r.ano = v_ano and r.serie in ('AI', 'INT')
         and (v_me.role in ('diretor', 'admin') or s.coord = v_me.coord)) q), '[]'::jsonb);
end $$;

-- v2.1: inutiliza faixas antigas (padrão: numeracao.talao_validade_dias do município, 45 dias).
-- Seguro para documentos offline: o modo campo expira em 12 h e a fila sobe no próximo login online.
create or replace function public.dfp_inutilizar_faixas_vencidas(p_dias integer default null)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_dias integer; v_n integer;
begin
  if v_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
  select coalesce(p_dias, (t.numeracao->>'talao_validade_dias')::integer, 45) into v_dias from public.dfp_tenants t where t.id = v_me.tenant_id;
  if v_dias < 7 then raise exception 'DFP: use pelo menos 7 dias (documentos offline ainda podem estar na fila)'; end if;
  with alvo as (
    update public.dfp_numeracao_reservas r set inutilizada_em = now(), inutilizada_por = v_me.id,
           motivo_inutilizacao = format('faixa vencida (mais de %s dias) — números não utilizados', v_dias)
     where r.tenant_id = v_me.tenant_id and r.inutilizada_em is null and r.serie in ('AI', 'INT')
       and r.criada_em < now() - make_interval(days => v_dias)
    returning r.id)
  select count(*) into v_n from alvo;
  perform app.auditar('INUTILIZAR_FAIXAS_VENCIDAS', 'numeracao', null, jsonb_build_object('dias', v_dias, 'faixas', v_n), v_me.tenant_id);
  return jsonb_build_object('status', 'ok', 'faixas_inutilizadas', v_n, 'dias', v_dias);
end $$;

-- ---------------------------------------------------------------------
-- 6. Demandas / fichas de vistoria
-- ---------------------------------------------------------------------
create table if not exists public.dfp_demandas (
  id text primary key,
  numero_ficha text default '',
  status text default 'Cadastrada',
  fiscal_id text default '',
  fiscal_email text default '',
  coordenacao text default '',
  referencia_sei text default '',
  razao_social text default '',
  bairro text default '',
  validacao_status text default 'Pendente',
  pdf_url text default '',
  payload jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
alter table public.dfp_demandas add column if not exists tenant_id text;
alter table public.dfp_demandas add column if not exists versao integer not null default 1;
alter table public.dfp_demandas add column if not exists criado_por text;
alter table public.dfp_demandas add column if not exists atualizado_por text;
alter table public.dfp_demandas add column if not exists created_at timestamptz not null default now();
alter table public.dfp_demandas add column if not exists pdf_path text;
alter table public.dfp_demandas add column if not exists cnpj text default '';
alter table public.dfp_demandas add column if not exists prazo_limite date;
alter table public.dfp_demandas add column if not exists validacao_autor_id text;
alter table public.dfp_demandas add column if not exists validacao_em timestamptz;
do $$ begin
  if exists (select 1 from public.dfp_demandas where tenant_id is null) then
    update public.dfp_demandas set tenant_id = app.tenant_legado() where tenant_id is null;
  end if;
end $$;
alter table public.dfp_demandas alter column tenant_id set not null;
create index if not exists dfp_demandas_tenant_fiscal_idx on public.dfp_demandas (tenant_id, fiscal_id);
create index if not exists dfp_demandas_tenant_coord_idx on public.dfp_demandas (tenant_id, coordenacao);
create index if not exists dfp_demandas_cnpj_idx on public.dfp_demandas (tenant_id, cnpj) where cnpj <> '';
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'dfp_demandas_tenant_fk') then
    alter table public.dfp_demandas add constraint dfp_demandas_tenant_fk foreign key (tenant_id) references public.dfp_tenants(id);
  end if;
  begin
    create unique index if not exists dfp_demandas_ficha_uk on public.dfp_demandas (tenant_id, numero_ficha)
      where coalesce(numero_ficha, '') <> '' and numero_ficha not like 'TESTE-%' and numero_ficha not like 'PROV-%';
  exception when unique_violation then
    raise warning 'DFP: existem números de ficha duplicados herdados da v1 — corrija e recrie o índice dfp_demandas_ficha_uk';
  end;
end $$;

create or replace function app.demandas_antes_gravar() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores;
begin
  if auth.uid() is null then
    if tg_op = 'UPDATE' then new.versao := old.versao + 1; end if;
    new.updated_at := now();
    return new;
  end if;
  v_me := app.exigir_servidor();
  if new.tenant_id is distinct from v_me.tenant_id then
    raise exception 'DFP: município inválido para esta demanda' using errcode = '42501';
  end if;
  if tg_op = 'INSERT' then
    new.versao := 1;
    new.criado_por := v_me.id;
    new.created_at := now();
    if v_me.role = 'fiscal' then
      if new.fiscal_id is distinct from v_me.id then
        raise exception 'DFP: o fiscal só pode criar demandas próprias (ofício)' using errcode = '42501';
      end if;
      new.validacao_status := 'Pendente';
    end if;
  else
    if new.id is distinct from old.id or new.tenant_id is distinct from old.tenant_id then
      raise exception 'DFP: identificador/município da demanda não podem mudar' using errcode = '42501';
    end if;
    if v_me.role = 'fiscal' then
      if new.fiscal_id is distinct from old.fiscal_id then
        raise exception 'DFP: redistribuição é atribuição da chefia' using errcode = '42501';
      end if;
      if old.validacao_status = 'Validada' then
        raise exception 'DFP: ficha já validada pela chefia — solicite a reabertura' using errcode = '42501';
      end if;
      if new.validacao_status is distinct from old.validacao_status
         and not (old.validacao_status = 'Não Validada' and new.validacao_status = 'Pendente') then
        raise exception 'DFP: apenas a chefia valida fichas' using errcode = '42501';
      end if;
    end if;
    new.versao := old.versao + 1;
    new.created_at := old.created_at;
    new.criado_por := old.criado_por;
    if new.validacao_status is distinct from old.validacao_status and v_me.role <> 'fiscal' then
      new.validacao_autor_id := v_me.id;
      new.validacao_em := now();
    else
      new.validacao_autor_id := old.validacao_autor_id;
      new.validacao_em := old.validacao_em;
    end if;
  end if;
  new.atualizado_por := v_me.id;
  new.updated_at := now();
  return new;
end $$;

drop trigger if exists dfp_demandas_antes_gravar on public.dfp_demandas;
create trigger dfp_demandas_antes_gravar before insert or update on public.dfp_demandas
  for each row execute function app.demandas_antes_gravar();

create or replace function app.demandas_auditar() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_campos text[];
begin
  if tg_op = 'INSERT' then
    perform app.auditar('DEMANDA_CRIADA', 'demanda', new.id,
      jsonb_build_object('status', new.status, 'fiscal_id', new.fiscal_id, 'coordenacao', new.coordenacao), new.tenant_id);
  else
    select array_agg(k order by k) into v_campos from (
      select n.key as k from jsonb_each(new.payload) n where (old.payload -> n.key) is distinct from n.value
      union select o.key from jsonb_each(old.payload) o where not (new.payload ? o.key)
    ) x;
    perform app.auditar(
      case when new.validacao_status is distinct from old.validacao_status then
             case new.validacao_status when 'Validada' then 'FICHA_VALIDADA' when 'Não Validada' then 'AJUSTE_SOLICITADO' else 'FICHA_REENVIADA' end
           when new.fiscal_id is distinct from old.fiscal_id then 'DEMANDA_REDISTRIBUIDA'
           else 'DEMANDA_ATUALIZADA' end,
      'demanda', new.id,
      jsonb_build_object('versao', new.versao, 'status', new.status, 'validacao_status', new.validacao_status,
                         'campos_alterados', coalesce(to_jsonb(v_campos), '[]'::jsonb)), new.tenant_id);
  end if;
  return null;
end $$;

drop trigger if exists dfp_demandas_auditar on public.dfp_demandas;
create trigger dfp_demandas_auditar after insert or update on public.dfp_demandas
  for each row execute function app.demandas_auditar();

-- Gravação com controle de concorrência otimista (versão) — respeita RLS (security invoker)
create or replace function public.dfp_salvar_demanda(p_demanda jsonb, p_versao_esperada integer default null)
returns jsonb language plpgsql security invoker set search_path = ''
as $$
declare
  v_me public.dfp_servidores := app.exigir_servidor();
  v_id text := nullif(trim(coalesce(p_demanda->>'id', '')), '');
  v_old public.dfp_demandas;
  v_row public.dfp_demandas;
  v_existe boolean := false;
  v_payload jsonb;
  v_fiscal text; v_status text; v_valid text; v_ficha text; v_coord text; v_fim integer;
begin
  if v_id is null or length(v_id) > 80 or v_id !~ '^[A-Za-z0-9_.:-]+$' then
    raise exception 'DFP: identificador de demanda inválido' using errcode = '22023';
  end if;
  if pg_column_size(p_demanda) > 600000 then
    raise exception 'DFP: ficha excede 600 KB — anexos devem ir para o armazenamento' using errcode = '54000';
  end if;
  if coalesce(p_demanda->>'isTest', 'false') = 'true' then
    raise exception 'DFP: registros do Modo Teste não são gravados na nuvem' using errcode = '22023';
  end if;

  v_payload := p_demanda - '_versao' - '_conflito' - '_pendente';
  v_payload := v_payload || jsonb_build_object(
    'fotos', coalesce((select jsonb_agg(f - 'dataUrl') from jsonb_array_elements(
                        case when jsonb_typeof(v_payload->'fotos') = 'array' then v_payload->'fotos' else '[]'::jsonb end) f), '[]'::jsonb),
    'docsFiscais', coalesce((select jsonb_agg(f - 'dataUrl') from jsonb_array_elements(
                        case when jsonb_typeof(v_payload->'docsFiscais') = 'array' then v_payload->'docsFiscais' else '[]'::jsonb end) f), '[]'::jsonb));

  select * into v_old from public.dfp_demandas d where d.id = v_id for update;
  v_existe := found;

  if v_existe then
    if p_versao_esperada is not null and v_old.versao <> p_versao_esperada then
      return jsonb_build_object('status', 'conflito', 'versao_servidor', v_old.versao,
        'atualizado_por', v_old.atualizado_por, 'updated_at', v_old.updated_at,
        'servidor', v_old.payload || jsonb_build_object('_versao', v_old.versao));
    end if;
    v_fiscal := case when v_me.role = 'fiscal' then v_old.fiscal_id
                     else coalesce(nullif(v_payload->>'fiscalId', ''), v_old.fiscal_id) end;
    v_status := coalesce(nullif(v_payload->>'status', ''), v_old.status);
    if v_me.role = 'fiscal' then
      v_valid := coalesce(v_old.validacao_status, 'Pendente');
      if v_valid = 'Não Validada' and v_status = 'Concluída' then v_valid := 'Pendente'; end if;
      v_payload := v_payload || jsonb_strip_nulls(jsonb_build_object(
        'validacaoParecer', v_old.payload->'validacaoParecer',
        'validacaoData', v_old.payload->'validacaoData',
        'validacaoAutor', v_old.payload->'validacaoAutor'));
    else
      v_valid := coalesce(nullif(v_payload->>'validacaoStatus', ''), v_old.validacao_status, 'Pendente');
    end if;
    v_ficha := coalesce(nullif(v_old.numero_ficha, ''), nullif(v_payload->>'numeroFicha', ''), '');
    if v_ficha like 'PROV-%' and coalesce(v_payload->>'numeroFicha', '') not like 'PROV-%' then
      v_ficha := coalesce(nullif(v_payload->>'numeroFicha', ''), v_ficha);
    end if;
  else
    if v_me.role = 'fiscal' and coalesce(nullif(v_payload->>'fiscalId', ''), v_me.id) <> v_me.id then
      raise exception 'DFP: o fiscal só pode criar demandas próprias (ofício)' using errcode = '42501';
    end if;
    v_fiscal := case when v_me.role = 'fiscal' then v_me.id else nullif(v_payload->>'fiscalId', '') end;
    v_status := coalesce(nullif(v_payload->>'status', ''), 'Cadastrada');
    v_valid := case when v_me.role = 'fiscal' then 'Pendente' else coalesce(nullif(v_payload->>'validacaoStatus', ''), 'Pendente') end;
    v_ficha := coalesce(v_payload->>'numeroFicha', '');
  end if;

  if v_status not in ('Cadastrada', 'Em atendimento', 'Concluída') then raise exception 'DFP: status inválido: %', v_status; end if;
  if v_valid not in ('Pendente', 'Validada', 'Não Validada') then v_valid := 'Pendente'; end if;

  -- Número definitivo da ficha, se concluída sem número (ou com número provisório offline)
  if v_status = 'Concluída' and v_fiscal is not null and (v_ficha = '' or v_ficha like 'PROV-%') then
    select a.fim into v_fim from app.alocar_numeros(v_me.tenant_id, 'FICHA:' || v_fiscal, 0, 1) a;
    v_ficha := app.formatar_numero(v_me.tenant_id, 'FICHA:' || v_fiscal, 0, v_fim);
  end if;

  -- Autoria da validação é definida pelo servidor, não pelo aparelho
  if v_me.role <> 'fiscal' and v_valid is distinct from coalesce(v_old.validacao_status, 'Pendente') then
    v_payload := v_payload || jsonb_build_object('validacaoAutor', v_me.nome,
      'validacaoData', to_char(now() at time zone app.fuso(v_me.tenant_id), 'DD/MM/YYYY HH24:MI'));
  end if;

  select s.coord into v_coord from public.dfp_servidores s where s.id = v_fiscal;
  v_coord := coalesce(nullif(v_payload->>'coord', ''), v_coord, v_old.coordenacao, '');
  v_payload := v_payload || jsonb_build_object('numeroFicha', v_ficha, 'fiscalId', v_fiscal, 'status', v_status,
                                               'validacaoStatus', v_valid, 'coord', v_coord);

  if v_existe then
    update public.dfp_demandas d set
      numero_ficha = v_ficha, status = v_status, fiscal_id = v_fiscal,
      fiscal_email = coalesce((select s.email from public.dfp_servidores s where s.id = v_fiscal), ''),
      coordenacao = v_coord,
      referencia_sei = left(coalesce(v_payload->>'referencia', ''), 120),
      razao_social = left(coalesce(v_payload->>'razaoSocial', ''), 250),
      bairro = left(coalesce(v_payload->>'bairro', ''), 80),
      cnpj = upper(regexp_replace(coalesce(v_payload->>'cnpj', ''), '[^0-9A-Za-z]', '', 'g')),
      prazo_limite = app.data_valida(v_payload->>'prazoLimite'),
      validacao_status = v_valid,
      pdf_path = coalesce(nullif(v_payload->>'pdfPath', ''), d.pdf_path),
      payload = v_payload
    where d.id = v_id
    returning * into v_row;
  else
    insert into public.dfp_demandas (id, tenant_id, numero_ficha, status, fiscal_id, fiscal_email, coordenacao,
      referencia_sei, razao_social, bairro, cnpj, prazo_limite, validacao_status, pdf_path, payload)
    values (v_id, v_me.tenant_id, v_ficha, v_status, v_fiscal,
      coalesce((select s.email from public.dfp_servidores s where s.id = v_fiscal), ''), v_coord,
      left(coalesce(v_payload->>'referencia', ''), 120), left(coalesce(v_payload->>'razaoSocial', ''), 250),
      left(coalesce(v_payload->>'bairro', ''), 80),
      upper(regexp_replace(coalesce(v_payload->>'cnpj', ''), '[^0-9A-Za-z]', '', 'g')),
      app.data_valida(v_payload->>'prazoLimite'), v_valid, nullif(v_payload->>'pdfPath', ''), v_payload)
    returning * into v_row;
  end if;

  return jsonb_build_object('status', 'ok', 'versao', v_row.versao, 'numero_ficha', v_row.numero_ficha,
    'validacao_status', v_row.validacao_status, 'demanda', v_row.payload || jsonb_build_object('_versao', v_row.versao));
end $$;

-- Histórico mínimo de um contribuinte (para alerta de reincidência de qualquer fiscal)
create or replace function public.dfp_historico_contribuinte(p_cnpj text default null, p_inscricao text default null, p_razao text default null)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  v_me public.dfp_servidores := app.exigir_servidor();
  v_cnpj text := upper(regexp_replace(coalesce(p_cnpj, ''), '[^0-9A-Za-z]', '', 'g'));
  v_im text := regexp_replace(coalesce(p_inscricao, ''), '[^0-9]', '', 'g');
  v_razao text := lower(trim(coalesce(p_razao, '')));
begin
  if length(v_cnpj) < 11 and length(v_im) < 4 and length(v_razao) < 6 then return '[]'::jsonb; end if;
  return coalesce((
    select jsonb_agg(x order by x->>'data' desc) from (
      select jsonb_build_object(
        'id', d.id, 'data', coalesce(d.payload->>'data', d.payload->>'dataCriacao'), 'numero_ficha', d.numero_ficha,
        'razao_social', d.razao_social, 'bairro', d.bairro, 'status', d.status,
        'notificado', coalesce((d.payload->>'notificado')::boolean, false), 'notificadoNum', d.payload->>'notificadoNum',
        'intimado', coalesce((d.payload->>'intimado')::boolean, false), 'intimadoNum', d.payload->>'intimadoNum',
        'autuado', coalesce((d.payload->>'autuado')::boolean, false), 'autuadoNum', d.payload->>'autuadoNum',
        'prazoLimite', d.payload->>'prazoLimite') as x
      from public.dfp_demandas d
      where d.tenant_id = v_me.tenant_id
        and ((length(v_cnpj) >= 11 and d.cnpj = v_cnpj)
          or (length(v_im) >= 4 and regexp_replace(coalesce(d.payload->>'inscricaoMunicipal', ''), '[^0-9]', '', 'g') = v_im)
          or (length(v_razao) >= 6 and lower(trim(d.razao_social)) = v_razao))
      limit 50) q), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------------
-- 7. Documentos oficiais (Intimação / Auto de Infração) — imutáveis
-- ---------------------------------------------------------------------
create table if not exists public.dfp_documentos (
  id text primary key,
  tipo text not null,
  ano integer not null,
  seq_num integer not null,
  numero_doc text not null,
  razao_social text default '',
  cnpj text default '',
  inscricao text default '',
  endereco text default '',
  whatsapp text default '',
  email text default '',
  pdf_url text default '',
  assinado_govbr boolean default false,
  fiscal_nome text default '',
  fiscal_matricula text default '',
  payload jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
alter table public.dfp_documentos add column if not exists tenant_id text;
alter table public.dfp_documentos add column if not exists fiscal_id text;
alter table public.dfp_documentos add column if not exists demanda_id text;
alter table public.dfp_documentos add column if not exists data_fato date;
alter table public.dfp_documentos add column if not exists norma_versao_id text;
alter table public.dfp_documentos add column if not exists norma_snapshot jsonb not null default '{}'::jsonb;
alter table public.dfp_documentos add column if not exists status_doc text not null default 'EMITIDO';
alter table public.dfp_documentos add column if not exists codigo_verificacao text;
alter table public.dfp_documentos add column if not exists hash_conteudo_sha256 text;
alter table public.dfp_documentos add column if not exists hash_pdf_sha256 text;
alter table public.dfp_documentos add column if not exists hash_manifesto_sha256 text;
alter table public.dfp_documentos add column if not exists hashes_anexos jsonb not null default '[]'::jsonb;
alter table public.dfp_documentos add column if not exists pdf_path text;
alter table public.dfp_documentos add column if not exists pdf_assinado_path text;
alter table public.dfp_documentos add column if not exists hash_pdf_assinado_sha256 text;
alter table public.dfp_documentos add column if not exists retifica_documento_id text;
alter table public.dfp_documentos add column if not exists retificado_por_documento_id text;
alter table public.dfp_documentos add column if not exists cancelado_em timestamptz;
alter table public.dfp_documentos add column if not exists cancelado_por text;
alter table public.dfp_documentos add column if not exists motivo_cancelamento text;
alter table public.dfp_documentos add column if not exists ia_sugestao jsonb;
alter table public.dfp_documentos add column if not exists ia_revisao text;
alter table public.dfp_documentos add column if not exists origem text not null default 'ONLINE';
alter table public.dfp_documentos add column if not exists reserva_id uuid;
alter table public.dfp_documentos add column if not exists emitido_em timestamptz not null default now();
alter table public.dfp_documentos add column if not exists created_at timestamptz not null default now();

-- Ajuste de registros legados da v1 (antes de ligar a imutabilidade)
do $$ begin
  if exists (select 1 from pg_trigger where tgname = 'dfp_documentos_imutaveis') then
    execute 'alter table public.dfp_documentos disable trigger dfp_documentos_imutaveis';
  end if;
  if exists (select 1 from public.dfp_documentos where tenant_id is null) then
    update public.dfp_documentos set tenant_id = app.tenant_legado() where tenant_id is null;
  end if;
  update public.dfp_documentos set codigo_verificacao = upper(payload->>'codigoVerificacao')
   where codigo_verificacao is null and coalesce(payload->>'codigoVerificacao', '') <> '';
  update public.dfp_documentos set origem = 'LEGADO_V1' where origem = 'ONLINE' and pdf_path is null and coalesce(pdf_url, '') <> '';
  if exists (select 1 from pg_trigger where tgname = 'dfp_documentos_imutaveis') then
    execute 'alter table public.dfp_documentos enable trigger dfp_documentos_imutaveis';
  end if;
end $$;
alter table public.dfp_documentos alter column tenant_id set not null;

do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'dfp_documentos_tenant_fk') then
    alter table public.dfp_documentos add constraint dfp_documentos_tenant_fk foreign key (tenant_id) references public.dfp_tenants(id);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'dfp_documentos_status_ck') then
    alter table public.dfp_documentos add constraint dfp_documentos_status_ck
      check (status_doc in ('RASCUNHO', 'EMITIDO', 'ASSINADO', 'ENVIADO', 'CANCELADO', 'RETIFICADO'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'dfp_documentos_numero_uk') then
    begin
      alter table public.dfp_documentos add constraint dfp_documentos_numero_uk unique (tenant_id, numero_doc);
    exception when unique_violation then
      raise warning 'DFP: números de documento duplicados herdados da v1 — corrija antes de criar dfp_documentos_numero_uk';
    end;
  end if;
end $$;
create index if not exists dfp_documentos_validacao_idx on public.dfp_documentos (numero_doc, codigo_verificacao);
create index if not exists dfp_documentos_fiscal_idx on public.dfp_documentos (tenant_id, fiscal_id);

-- Contadores iniciais a partir dos dados legados (evita repetir números já usados)
insert into public.dfp_numeracao (tenant_id, serie, ano, ultimo)
select d.tenant_id, app.serie_do_tipo(d.tipo), d.ano, max(d.seq_num)
  from public.dfp_documentos d where app.serie_do_tipo(d.tipo) in ('AI', 'INT')
 group by 1, 2, 3
on conflict (tenant_id, serie, ano) do update set ultimo = greatest(public.dfp_numeracao.ultimo, excluded.ultimo);

insert into public.dfp_numeracao (tenant_id, serie, ano, ultimo)
select s.tenant_id, 'FICHA:' || s.id, 0, greatest(s.seq_ficha, coalesce((
         select max(nullif(regexp_replace(split_part(d.numero_ficha, '-', 2), '[^0-9]', '', 'g'), '')::integer)
           from public.dfp_demandas d where d.fiscal_id = s.id), 0))
  from public.dfp_servidores s
on conflict (tenant_id, serie, ano) do update set ultimo = greatest(public.dfp_numeracao.ultimo, excluded.ultimo);

create or replace function app.documentos_imutaveis() returns trigger
language plpgsql set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'DFP: documento oficial não pode ser excluído — use cancelamento motivado' using errcode = '42501';
  end if;
  if (new.id, new.tenant_id, new.tipo, new.ano, new.seq_num, new.numero_doc, new.codigo_verificacao, new.razao_social,
      new.cnpj, new.inscricao, new.endereco, new.data_fato, new.norma_versao_id, new.norma_snapshot, new.fiscal_id,
      new.fiscal_nome, new.fiscal_matricula, new.payload, new.emitido_em, new.retifica_documento_id,
      new.hash_conteudo_sha256, new.ia_sugestao, new.ia_revisao, new.origem, new.reserva_id, new.demanda_id)
     is distinct from
     (old.id, old.tenant_id, old.tipo, old.ano, old.seq_num, old.numero_doc, old.codigo_verificacao, old.razao_social,
      old.cnpj, old.inscricao, old.endereco, old.data_fato, old.norma_versao_id, old.norma_snapshot, old.fiscal_id,
      old.fiscal_nome, old.fiscal_matricula, old.payload, old.emitido_em, old.retifica_documento_id,
      old.hash_conteudo_sha256, old.ia_sugestao, old.ia_revisao, old.origem, old.reserva_id, old.demanda_id) then
    raise exception 'DFP: documento oficial é imutável — emita um ato retificador' using errcode = '42501';
  end if;
  if coalesce(old.hash_pdf_sha256, '') <> '' and new.hash_pdf_sha256 is distinct from old.hash_pdf_sha256
     or coalesce(old.pdf_path, '') <> '' and new.pdf_path is distinct from old.pdf_path
     or coalesce(old.hash_manifesto_sha256, '') <> '' and new.hash_manifesto_sha256 is distinct from old.hash_manifesto_sha256
     or coalesce(old.pdf_assinado_path, '') <> '' and new.pdf_assinado_path is distinct from old.pdf_assinado_path
     or coalesce(old.hash_pdf_assinado_sha256, '') <> '' and new.hash_pdf_assinado_sha256 is distinct from old.hash_pdf_assinado_sha256
     or old.hashes_anexos <> '[]'::jsonb and new.hashes_anexos is distinct from old.hashes_anexos
     or old.retificado_por_documento_id is not null and new.retificado_por_documento_id is distinct from old.retificado_por_documento_id then
    raise exception 'DFP: artefatos e hashes do documento são de gravação única' using errcode = '42501';
  end if;
  if new.status_doc is distinct from old.status_doc and not (
       (old.status_doc = 'RASCUNHO' and new.status_doc in ('EMITIDO', 'ASSINADO', 'CANCELADO'))
    or (old.status_doc = 'EMITIDO' and new.status_doc in ('ASSINADO', 'ENVIADO', 'CANCELADO', 'RETIFICADO'))
    or (old.status_doc = 'ASSINADO' and new.status_doc in ('ENVIADO', 'CANCELADO', 'RETIFICADO'))
    or (old.status_doc = 'ENVIADO' and new.status_doc in ('CANCELADO', 'RETIFICADO'))) then
    raise exception 'DFP: transição de situação inválida (% → %)', old.status_doc, new.status_doc using errcode = '42501';
  end if;
  new.updated_at := now();
  return new;
end $$;

drop trigger if exists dfp_documentos_imutaveis on public.dfp_documentos;
create trigger dfp_documentos_imutaveis before update or delete on public.dfp_documentos
  for each row execute function app.documentos_imutaveis();

create or replace function app.documentos_auditar() returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    perform app.auditar('DOCUMENTO_EMITIDO', 'documento', new.numero_doc,
      jsonb_build_object('id', new.id, 'tipo', new.tipo, 'origem', new.origem, 'status', new.status_doc,
                         'hash_pdf_sha256', new.hash_pdf_sha256, 'hash_manifesto_sha256', new.hash_manifesto_sha256,
                         'retifica', new.retifica_documento_id, 'ia_revisao', new.ia_revisao), new.tenant_id);
  elsif new.status_doc is distinct from old.status_doc or new.pdf_assinado_path is distinct from old.pdf_assinado_path then
    perform app.auditar('DOCUMENTO_' || new.status_doc, 'documento', new.numero_doc,
      jsonb_build_object('id', new.id, 'de', old.status_doc, 'para', new.status_doc,
                         'motivo', new.motivo_cancelamento, 'retificado_por', new.retificado_por_documento_id,
                         'hash_pdf_assinado_sha256', new.hash_pdf_assinado_sha256), new.tenant_id);
  end if;
  return null;
end $$;

drop trigger if exists dfp_documentos_auditar on public.dfp_documentos;
create trigger dfp_documentos_auditar after insert or update on public.dfp_documentos
  for each row execute function app.documentos_auditar();

-- Emissão: número precisa vir de um talão reservado pelo próprio fiscal; PDF já enviado ao storage
create or replace function public.dfp_emitir_documento(p_doc jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_me public.dfp_servidores := app.exigir_servidor();
  v_id text := nullif(trim(coalesce(p_doc->>'id', '')), '');
  v_tipo text := upper(trim(coalesce(p_doc->>'tipo', '')));
  v_serie text := app.serie_do_tipo(p_doc->>'tipo');
  v_num text := upper(trim(coalesce(p_doc->>'numero_reservado', '')));
  v_cod text := upper(trim(coalesce(p_doc->>'codigo_verificacao', '')));
  v_path text := nullif(trim(coalesce(p_doc->>'pdf_path', '')), '');
  v_hash text := lower(trim(coalesce(p_doc->>'hash_pdf_sha256', '')));
  v_data_fato date := app.data_valida(p_doc->>'data_fato');
  v_hoje date := app.hoje(v_me.tenant_id);
  v_doc_fiscal text := coalesce(p_doc->>'cnpj', '');
  v_ano integer; v_seq integer; v_reserva uuid; v_erros text[] := '{}'; v_prazo integer;
  v_exist public.dfp_documentos; v_ret public.dfp_documentos; v_owner text;
begin
  if v_id is null or v_id !~ '^[A-Za-z0-9_-]{8,80}$' then raise exception 'DFP: identificador do documento inválido' using errcode = '22023'; end if;
  if v_tipo not in ('INTIMAÇÃO', 'AUTO DE INFRAÇÃO') then raise exception 'DFP: tipo de documento inválido' using errcode = '22023'; end if;

  -- Idempotência: reenvio do mesmo documento (fila offline) devolve o registro existente
  select * into v_exist from public.dfp_documentos d where d.id = v_id;
  if v_exist.id is not null then
    if v_exist.fiscal_id = v_me.id then
      return jsonb_build_object('status', 'ja_emitido', 'id', v_exist.id, 'numero', v_exist.numero_doc,
                                'codigo_verificacao', v_exist.codigo_verificacao, 'emitido_em', v_exist.emitido_em);
    end if;
    raise exception 'DFP: identificador já utilizado' using errcode = '23505';
  end if;

  -- Validação jurídica mínima no servidor (o app valida antes, mas a regra vale aqui)
  if v_data_fato is null then v_erros := v_erros || 'data do fato obrigatória'::text;
  elsif v_data_fato > v_hoje then v_erros := v_erros || 'data do fato no futuro'::text;
  elsif v_data_fato < v_hoje - interval '5 years' then v_erros := v_erros || 'data do fato além do prazo quinquenal — verifique'::text;
  end if;
  if coalesce(trim(p_doc->>'razao'), '') = '' then v_erros := v_erros || 'razão social/nome obrigatório'::text; end if;
  if coalesce(trim(p_doc->>'endereco'), '') = '' then v_erros := v_erros || 'endereço obrigatório'::text; end if;
  if not app.documento_fiscal_valido(v_doc_fiscal) then v_erros := v_erros || 'CNPJ/CPF com dígito verificador inválido'::text; end if;
  if v_tipo = 'AUTO DE INFRAÇÃO' then
    if coalesce(trim(p_doc->>'relato'), '') = '' then v_erros := v_erros || 'relato obrigatório'::text; end if;
    if coalesce(trim(p_doc->>'infringencia'), '') = '' then v_erros := v_erros || 'infringência obrigatória'::text; end if;
    if coalesce(trim(p_doc->>'sancao'), '') = '' then v_erros := v_erros || 'sanção obrigatória'::text; end if;
    if coalesce(trim(p_doc->>'multa'), '') = '' then v_erros := v_erros || 'multa obrigatória'::text; end if;
  else
    if coalesce(trim(p_doc->>'exigencia'), '') = '' then v_erros := v_erros || 'exigência obrigatória'::text; end if;
    if coalesce(trim(p_doc->>'baseLegal'), '') = '' then v_erros := v_erros || 'base legal obrigatória'::text; end if;
    v_prazo := case when (p_doc->>'prazo') ~ '^\s*\d{1,3}\s*$' then (p_doc->>'prazo')::integer end;
    if v_prazo is null or v_prazo < 1 or v_prazo > 365 then v_erros := v_erros || 'prazo deve estar entre 1 e 365 dias'::text; end if;
  end if;
  if coalesce(p_doc->'ia_sugestao', 'null'::jsonb) <> 'null'::jsonb and coalesce(p_doc->>'ia_revisao', '') = '' then
    v_erros := v_erros || 'enquadramento sugerido pela IA sem confirmação do fiscal'::text;
  end if;
  if array_length(v_erros, 1) > 0 then
    raise exception 'DFP: %', array_to_string(v_erros, '; ') using errcode = '22023';
  end if;

  -- Número: obrigatoriamente de talão reservado pelo próprio fiscal (prefixo e dígitos do município)
  if v_num !~ '^[A-Z]{1,6}-\d{4}-\d{3,8}$' or split_part(v_num, '-', 1) <> app.prefixo(v_me.tenant_id, v_serie) then
    raise exception 'DFP: número reservado ausente ou incompatível com o tipo' using errcode = '22023';
  end if;
  v_ano := split_part(v_num, '-', 2)::integer;
  v_seq := split_part(v_num, '-', 3)::integer;
  if v_num <> app.formatar_numero(v_me.tenant_id, v_serie, v_ano, v_seq) then
    raise exception 'DFP: número reservado fora do padrão do município' using errcode = '22023';
  end if;
  select r.id into v_reserva from public.dfp_numeracao_reservas r
   where r.tenant_id = v_me.tenant_id and r.serie = v_serie and r.ano = v_ano and r.servidor_id = v_me.id
     and v_seq between r.inicio and r.fim and r.inutilizada_em is null
   limit 1;
  if v_reserva is null then
    raise exception 'DFP: o número % não pertence a um talão ativo reservado por você', v_num using errcode = '42501';
  end if;
  if v_cod !~ '^[A-HJ-NP-Z2-9]{10}$' then
    raise exception 'DFP: código verificador inválido' using errcode = '22023';
  end if;

  -- PDF: precisa existir no bucket privado, na pasta do município, enviado pelo próprio usuário
  if v_path is null or v_path not like v_me.tenant_id || '/%' or position(v_num in v_path) = 0 then
    raise exception 'DFP: caminho do PDF inválido' using errcode = '22023';
  end if;
  select o.owner_id into v_owner from storage.objects o where o.bucket_id = 'dfp-documentos' and o.name = v_path;
  if v_owner is null or v_owner <> auth.uid()::text then
    raise exception 'DFP: PDF não encontrado no armazenamento ou enviado por outro usuário' using errcode = '42501';
  end if;
  if v_hash !~ '^[0-9a-f]{64}$' then raise exception 'DFP: hash SHA-256 do PDF inválido' using errcode = '22023'; end if;

  -- Retificação
  if nullif(p_doc->>'retifica_documento_id', '') is not null then
    select * into v_ret from public.dfp_documentos d where d.id = p_doc->>'retifica_documento_id' and d.tenant_id = v_me.tenant_id;
    if v_ret.id is null then raise exception 'DFP: documento a retificar não encontrado'; end if;
    if v_ret.fiscal_id is distinct from v_me.id and v_me.role not in ('coordenador', 'diretor', 'admin') then
      raise exception 'DFP: sem permissão para retificar este documento' using errcode = '42501';
    end if;
    if v_ret.status_doc in ('CANCELADO', 'RETIFICADO') then raise exception 'DFP: documento original já cancelado/retificado'; end if;
  end if;

  begin
    insert into public.dfp_documentos (
      id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, origem, reserva_id,
      demanda_id, data_fato, norma_versao_id, norma_snapshot, razao_social, cnpj, inscricao, endereco, whatsapp, email,
      fiscal_id, fiscal_nome, fiscal_matricula, hash_conteudo_sha256, hash_pdf_sha256, hash_manifesto_sha256, hashes_anexos,
      pdf_path, retifica_documento_id, ia_sugestao, ia_revisao, payload, emitido_em)
    values (
      v_id, v_me.tenant_id, v_tipo, v_ano, v_seq, v_num, v_cod,
      case when coalesce((p_doc->>'assinado')::boolean, false) then 'ASSINADO' else 'EMITIDO' end,
      case when coalesce((p_doc->>'offline')::boolean, false) then 'TALAO_OFFLINE' else 'ONLINE' end, v_reserva,
      nullif(p_doc->>'demanda_id', ''), v_data_fato, left(p_doc->>'norma_versao_id', 80),
      coalesce(p_doc->'norma_snapshot', '{}'::jsonb), left(trim(p_doc->>'razao'), 250), left(v_doc_fiscal, 30),
      left(coalesce(p_doc->>'inscricao', ''), 30), left(trim(p_doc->>'endereco'), 300),
      left(coalesce(p_doc->>'whatsapp', ''), 30), left(lower(coalesce(p_doc->>'email', '')), 160),
      v_me.id, v_me.nome, v_me.matricula, lower(nullif(p_doc->>'hash_conteudo_sha256', '')), v_hash,
      lower(nullif(p_doc->>'hash_manifesto_sha256', '')), coalesce(p_doc->'hashes_anexos', '[]'::jsonb),
      v_path, v_ret.id, p_doc->'ia_sugestao', nullif(p_doc->>'ia_revisao', ''),
      p_doc - 'numero_reservado' - 'pdf_path' - 'pdfBase64',
      coalesce(case when (p_doc->>'emitido_em_dispositivo') ~ '^\d{4}-' then (p_doc->>'emitido_em_dispositivo')::timestamptz end, now()));
  exception when unique_violation then
    raise exception 'DFP: o número % já foi utilizado', v_num using errcode = '23505';
  end;

  if v_ret.id is not null then
    update public.dfp_documentos set status_doc = 'RETIFICADO', retificado_por_documento_id = v_id where id = v_ret.id;
  end if;

  return jsonb_build_object('status', 'emitido', 'id', v_id, 'numero', v_num, 'codigo_verificacao', v_cod, 'emitido_em', now());
end $$;

create or replace function public.dfp_anexar_pdf_assinado(p_documento_id text, p_pdf_path text, p_hash_sha256 text)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_d public.dfp_documentos; v_owner text;
begin
  select * into v_d from public.dfp_documentos d where d.id = p_documento_id and d.tenant_id = v_me.tenant_id;
  if v_d.id is null then raise exception 'DFP: documento não encontrado'; end if;
  if v_d.fiscal_id is distinct from v_me.id and v_me.role not in ('coordenador', 'diretor', 'admin') then
    raise exception 'DFP: sem permissão' using errcode = '42501';
  end if;
  if v_d.status_doc in ('CANCELADO', 'RETIFICADO') then raise exception 'DFP: documento cancelado/retificado'; end if;
  if p_pdf_path not like v_me.tenant_id || '/%' then raise exception 'DFP: caminho inválido'; end if;
  select o.owner_id into v_owner from storage.objects o where o.bucket_id = 'dfp-documentos' and o.name = p_pdf_path;
  if v_owner is null or v_owner <> auth.uid()::text then raise exception 'DFP: PDF assinado não encontrado no armazenamento' using errcode = '42501'; end if;
  if lower(p_hash_sha256) !~ '^[0-9a-f]{64}$' then raise exception 'DFP: hash inválido'; end if;
  update public.dfp_documentos set pdf_assinado_path = p_pdf_path, hash_pdf_assinado_sha256 = lower(p_hash_sha256),
         assinado_govbr = true, status_doc = case when status_doc = 'EMITIDO' then 'ASSINADO' else status_doc end
   where id = v_d.id;
  return jsonb_build_object('status', 'ok');
end $$;

create or replace function public.dfp_cancelar_documento(p_documento_id text, p_motivo text)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_d public.dfp_documentos;
begin
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: cancelamento é atribuição da chefia' using errcode = '42501'; end if;
  if length(trim(coalesce(p_motivo, ''))) < 10 then raise exception 'DFP: motivo do cancelamento deve ser fundamentado (mín. 10 caracteres)'; end if;
  select * into v_d from public.dfp_documentos d where d.id = p_documento_id and d.tenant_id = v_me.tenant_id;
  if v_d.id is null then raise exception 'DFP: documento não encontrado'; end if;
  update public.dfp_documentos set status_doc = 'CANCELADO', cancelado_em = now(), cancelado_por = v_me.id,
         motivo_cancelamento = left(p_motivo, 1000)
   where id = v_d.id;
  return jsonb_build_object('status', 'cancelado');
end $$;

-- ---------------------------------------------------------------------
-- 8. Validador público (QR Code) — código obrigatório, dados mínimos
-- ---------------------------------------------------------------------
create table if not exists public.dfp_validacao_tentativas (
  id bigint generated always as identity primary key,
  numero_doc text not null,
  ip text,
  sucesso boolean not null,
  tentado_em timestamptz not null default now()
);
alter table public.dfp_validacao_tentativas add column if not exists tenant_id text;
create index if not exists dfp_validacao_tentativas_idx on public.dfp_validacao_tentativas (numero_doc, tentado_em desc);
create index if not exists dfp_validacao_tentativas_ip_idx on public.dfp_validacao_tentativas (ip, tentado_em desc);

-- v2.1: (a) o bloqueio é por NÚMERO + IP — um terceiro não consegue mais "travar" a validação de um documento
--       alheio errando o código de propósito; (b) a busca é por município (o mesmo número existe em vários);
--       (c) só a Edge Function (service_role) chama esta função, então o IP não pode ser forjado pelo cliente.
drop function if exists public.dfp_validar_documento(text, text, text);
create or replace function public.dfp_validar_documento(p_numero text, p_codigo text, p_ip text default null, p_municipio text default null)
returns jsonb language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_num text := upper(trim(coalesce(p_numero, '')));
  v_cod text := upper(regexp_replace(coalesce(p_codigo, ''), '[^A-Za-z0-9]', '', 'g'));
  v_ip text := left(coalesce(p_ip, ''), 64);
  v_mun text := nullif(lower(trim(coalesce(p_municipio, ''))), '');
  v_falhas integer; v_falhas_ip integer := 0; v_d public.dfp_documentos; v_t public.dfp_tenants; v_novo text;
begin
  if v_num !~ '^[A-Z]{1,6}-\d{4}-\d{3,8}$' then return jsonb_build_object('status', 'formato_invalido'); end if;
  if length(v_cod) < 8 then return jsonb_build_object('status', 'codigo_obrigatorio'); end if;
  if v_ip <> '' then
    select count(*) into v_falhas from public.dfp_validacao_tentativas t
     where t.numero_doc = v_num and t.ip = v_ip and not t.sucesso and t.tentado_em > now() - interval '1 hour';
    select count(*) into v_falhas_ip from public.dfp_validacao_tentativas t
     where t.ip = v_ip and not t.sucesso and t.tentado_em > now() - interval '1 hour';
    if v_falhas >= 10 or v_falhas_ip >= 30 then return jsonb_build_object('status', 'bloqueado_temporariamente'); end if;
  else
    -- sem IP (proxy mal configurado): limite mais alto por número, só como freio
    select count(*) into v_falhas from public.dfp_validacao_tentativas t
     where t.numero_doc = v_num and not t.sucesso and t.tentado_em > now() - interval '1 hour';
    if v_falhas >= 50 then return jsonb_build_object('status', 'bloqueado_temporariamente'); end if;
  end if;
  select * into v_d from public.dfp_documentos d
   where d.numero_doc = v_num and d.codigo_verificacao = v_cod and (v_mun is null or d.tenant_id = v_mun)
   limit 1;
  insert into public.dfp_validacao_tentativas (numero_doc, ip, sucesso, tenant_id)
  values (v_num, nullif(v_ip, ''), v_d.id is not null, coalesce(v_d.tenant_id, v_mun));
  if random() < 0.02 then delete from public.dfp_validacao_tentativas where tentado_em < now() - interval '3 days'; end if;
  if v_d.id is null then return jsonb_build_object('status', 'nao_confere'); end if;
  select * into v_t from public.dfp_tenants t where t.id = v_d.tenant_id;
  if v_d.retificado_por_documento_id is not null then
    select d.numero_doc into v_novo from public.dfp_documentos d where d.id = v_d.retificado_por_documento_id;
  end if;
  return jsonb_build_object(
    'status', 'autentico',
    'municipio', v_d.tenant_id,
    'demonstracao', coalesce(v_t.demonstracao, false),
    'tipo', v_d.tipo, 'numero', v_d.numero_doc, 'situacao', v_d.status_doc,
    'emitido_em', v_d.emitido_em, 'data_fato', v_d.data_fato,
    'orgao', coalesce(v_t.sigla_orgao, '') || ' • ' || coalesce(v_t.nome_municipio, ''),
    'contribuinte', v_d.razao_social,
    'documento_contribuinte', case when length(regexp_replace(coalesce(v_d.cnpj, ''), '[^0-9A-Za-z]', '', 'g')) >= 11
        then left(regexp_replace(v_d.cnpj, '[^0-9A-Za-z]', '', 'g'), 2) || '.***.***/****-' || right(regexp_replace(v_d.cnpj, '[^0-9A-Za-z]', '', 'g'), 2) else null end,
    'fiscal', v_d.fiscal_nome,
    'hash_pdf_sha256', v_d.hash_pdf_sha256,
    'hash_pdf_assinado_sha256', v_d.hash_pdf_assinado_sha256,
    'assinado_govbr', coalesce(v_d.assinado_govbr, false),
    'retificado_por', v_novo,
    'cancelado_em', v_d.cancelado_em,
    'pdf_disponivel', v_d.pdf_path is not null);
end $$;

-- ---------------------------------------------------------------------
-- 9. Comunicações oficiais (append-only)
-- ---------------------------------------------------------------------
create table if not exists public.dfp_comunicacoes (
  id bigint generated always as identity primary key,
  tenant_id text not null references public.dfp_tenants(id),
  documento_id text,
  numero_doc text,
  canal text not null check (canal in ('EMAIL', 'WHATSAPP_COMPARTILHAMENTO', 'IMPRESSO', 'PRESENCIAL')),
  destinatario text,
  status text not null check (status in ('ENVIADO', 'FALHA', 'COMPARTILHADO_PELO_FISCAL', 'ENTREGUE_EM_MAOS', 'RECUSADO', 'SANDBOX')),
  protocolo_provedor text,
  servidor_id text,
  ocorrido_em timestamptz not null default now(),
  detalhes jsonb not null default '{}'::jsonb,
  hash_comprovante_sha256 text
);
create index if not exists dfp_comunicacoes_doc_idx on public.dfp_comunicacoes (tenant_id, documento_id);

create or replace function app.comunicacao_hash() returns trigger
language plpgsql set search_path = ''
as $$ begin
  new.ocorrido_em := now();
  new.hash_comprovante_sha256 := app.sha256_hex(concat_ws('|', new.tenant_id, new.documento_id, new.numero_doc, new.canal,
    new.destinatario, new.status, new.protocolo_provedor, new.servidor_id,
    to_char(new.ocorrido_em at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US'), new.detalhes::text));
  return new;
end $$;
drop trigger if exists dfp_comunicacoes_hash on public.dfp_comunicacoes;
create trigger dfp_comunicacoes_hash before insert on public.dfp_comunicacoes for each row execute function app.comunicacao_hash();
drop trigger if exists dfp_comunicacoes_imutavel on public.dfp_comunicacoes;
create trigger dfp_comunicacoes_imutavel before update or delete on public.dfp_comunicacoes for each row execute function app.bloquear_alteracao();

create or replace function public.dfp_registrar_comunicacao(p_documento_id text, p_canal text, p_destinatario text,
                                                           p_status text, p_detalhes jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_d public.dfp_documentos; v_id bigint; v_hash text;
begin
  if p_canal not in ('WHATSAPP_COMPARTILHAMENTO', 'IMPRESSO', 'PRESENCIAL') then
    raise exception 'DFP: canal não permitido pelo aplicativo (e-mail é registrado pelo servidor de envio)' using errcode = '22023';
  end if;
  if p_status not in ('COMPARTILHADO_PELO_FISCAL', 'ENTREGUE_EM_MAOS', 'RECUSADO') then raise exception 'DFP: status inválido'; end if;
  select * into v_d from public.dfp_documentos d where d.id = p_documento_id and d.tenant_id = v_me.tenant_id;
  if v_d.id is null then raise exception 'DFP: documento não encontrado'; end if;
  if v_d.fiscal_id is distinct from v_me.id and v_me.role not in ('coordenador', 'diretor', 'admin') then
    raise exception 'DFP: sem permissão' using errcode = '42501';
  end if;
  insert into public.dfp_comunicacoes (tenant_id, documento_id, numero_doc, canal, destinatario, status, servidor_id, detalhes)
  values (v_me.tenant_id, v_d.id, v_d.numero_doc, p_canal, left(p_destinatario, 160), p_status, v_me.id, coalesce(p_detalhes, '{}'::jsonb))
  returning id, hash_comprovante_sha256 into v_id, v_hash;
  if v_d.status_doc in ('EMITIDO', 'ASSINADO') then update public.dfp_documentos set status_doc = 'ENVIADO' where id = v_d.id; end if;
  perform app.auditar('COMUNICACAO_' || p_canal, 'documento', v_d.numero_doc,
    jsonb_build_object('status', p_status, 'comunicacao_id', v_id, 'hash', v_hash), v_me.tenant_id);
  return jsonb_build_object('id', v_id, 'hash_comprovante_sha256', v_hash);
end $$;

-- ---------------------------------------------------------------------
-- 10. Base jurídica e tabela de valores por vigência
-- ---------------------------------------------------------------------
create table if not exists public.dfp_legislacao (
  id text primary key,
  titulo text not null,
  categoria text default 'Outros',
  ano text default '2026',
  articles jsonb not null default '[]'::jsonb,
  uploaded_by text default '',
  updated_at timestamptz not null default now()
);
alter table public.dfp_legislacao add column if not exists tenant_id text;
alter table public.dfp_legislacao add column if not exists vigencia_inicio date;
alter table public.dfp_legislacao add column if not exists vigencia_fim date;
alter table public.dfp_legislacao add column if not exists revogado boolean not null default false;
do $$ begin
  if exists (select 1 from public.dfp_legislacao where tenant_id is null) then
    update public.dfp_legislacao set tenant_id = app.tenant_legado() where tenant_id is null;
  end if;
end $$;
alter table public.dfp_legislacao alter column tenant_id set not null;

create or replace function app.legislacao_antes_gravar() returns trigger
language plpgsql security definer set search_path = ''
as $$ begin
  if auth.uid() is not null then
    new.tenant_id := app.tenant_atual();
    new.uploaded_by := coalesce(app.servidor_id_atual(), new.uploaded_by);
  end if;
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists dfp_legislacao_antes_gravar on public.dfp_legislacao;
create trigger dfp_legislacao_antes_gravar before insert or update on public.dfp_legislacao
  for each row execute function app.legislacao_antes_gravar();

create table if not exists public.dfp_tabela_valores (
  tenant_id text not null references public.dfp_tenants(id),
  codigo text not null,
  faixa text,
  vigencia_inicio date not null,
  vigencia_fim date,
  valor numeric(14, 2) not null check (valor >= 0),
  norma text not null,
  primary key (tenant_id, codigo, vigencia_inicio)
);


-- v2.1: valor oficial vigente na data do fato (substitui colunas fixas "2026"/"2027")
create or replace function public.dfp_valor_vigente(p_codigo text, p_data date default null)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_data date; r public.dfp_tabela_valores;
begin
  v_data := coalesce(p_data, app.hoje(v_me.tenant_id));
  select * into r from public.dfp_tabela_valores v
   where v.tenant_id = v_me.tenant_id and upper(v.codigo) = upper(trim(p_codigo))
     and v.vigencia_inicio <= v_data and (v.vigencia_fim is null or v.vigencia_fim >= v_data)
   order by v.vigencia_inicio desc limit 1;
  if r.codigo is null then return jsonb_build_object('status', 'sem_valor', 'codigo', p_codigo, 'data', v_data); end if;
  return jsonb_build_object('status', 'ok', 'codigo', r.codigo, 'faixa', r.faixa, 'valor', r.valor, 'norma', r.norma,
                            'vigencia_inicio', r.vigencia_inicio, 'vigencia_fim', r.vigencia_fim, 'data', v_data);
end $$;

-- ---------------------------------------------------------------------
-- 11. Integrações: conectores, segredos e fila de saída (outbox)
-- ---------------------------------------------------------------------
create table if not exists public.dfp_conectores (
  id text primary key,
  tenant_id text not null references public.dfp_tenants(id),
  tipo text not null,
  nome text not null,
  endpoint_url text not null check (endpoint_url ~ '^https://'),
  metodo text not null default 'POST' check (metodo in ('POST', 'PUT')),
  eventos text[] not null default array['documento.emitido']::text[],
  ativo boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table if not exists public.dfp_conectores_segredos (
  conector_id text primary key references public.dfp_conectores(id) on delete cascade,
  hmac_secret text not null,
  atualizado_em timestamptz not null default now()
);
create table if not exists public.dfp_eventos_saida (
  id bigint generated always as identity primary key,
  tenant_id text not null,
  conector_id text not null references public.dfp_conectores(id) on delete cascade,
  evento_tipo text not null,
  entidade_id text,
  payload jsonb not null,
  status text not null default 'PENDENTE' check (status in ('PENDENTE', 'ENVIANDO', 'SUCESSO', 'DEAD_LETTER')),
  tentativas integer not null default 0,
  proxima_tentativa_em timestamptz not null default now(),
  http_status integer,
  ultimo_erro text,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
create index if not exists dfp_eventos_saida_fila_idx on public.dfp_eventos_saida (status, proxima_tentativa_em);

create or replace function app.documentos_enfileirar_eventos() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_evento text;
begin
  v_evento := case when tg_op = 'INSERT' then 'documento.emitido' else 'documento.' || lower(new.status_doc) end;
  if tg_op = 'UPDATE' and new.status_doc is not distinct from old.status_doc then return null; end if;
  insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload)
  select new.tenant_id, c.id, v_evento, new.id,
         jsonb_build_object('evento', v_evento, 'tenant_id', new.tenant_id, 'documento_id', new.id, 'numero', new.numero_doc,
                            'tipo', new.tipo, 'situacao', new.status_doc, 'data_fato', new.data_fato, 'emitido_em', new.emitido_em)
    from public.dfp_conectores c
   where c.tenant_id = new.tenant_id and c.ativo and (v_evento = any(c.eventos) or 'documento.*' = any(c.eventos));
  return null;
end $$;
drop trigger if exists dfp_documentos_eventos on public.dfp_documentos;
create trigger dfp_documentos_eventos after insert or update on public.dfp_documentos
  for each row execute function app.documentos_enfileirar_eventos();

-- v2.1: reserva atômica de um lote da fila (só service_role). Eventos presos em ENVIANDO
-- (função interrompida no meio do envio) voltam para PENDENTE após 5 minutos.
alter table public.dfp_eventos_saida add column if not exists reservado_em timestamptz;
create or replace function public.dfp_fila_reservar_eventos(p_lote integer default 20)
returns setof public.dfp_eventos_saida language plpgsql volatile security definer set search_path = ''
as $$
begin
  update public.dfp_eventos_saida e set status = 'PENDENTE', reservado_em = null, atualizado_em = now(),
         ultimo_erro = coalesce(e.ultimo_erro, 'envio interrompido — reenfileirado')
   where e.status = 'ENVIANDO' and coalesce(e.reservado_em, e.atualizado_em) < now() - interval '5 minutes';
  return query
  update public.dfp_eventos_saida e set status = 'ENVIANDO', reservado_em = now(), atualizado_em = now()
   where e.id in (select x.id from public.dfp_eventos_saida x
                   where x.status = 'PENDENTE' and x.proxima_tentativa_em <= now()
                   order by x.id limit least(greatest(coalesce(p_lote, 20), 1), 100)
                   for update skip locked)
  returning e.*;
end $$;

-- ---------------------------------------------------------------------
-- 12. Uso de IA (limite por servidor) — gravado só pela Edge Function
-- ---------------------------------------------------------------------
create table if not exists public.dfp_ia_uso (
  id bigint generated always as identity primary key,
  tenant_id text not null,
  servidor_id text not null,
  acao text not null,
  bytes_entrada integer,
  sucesso boolean,
  ocorrido_em timestamptz not null default now()
);
create index if not exists dfp_ia_uso_idx on public.dfp_ia_uso (servidor_id, ocorrido_em desc);

-- ---------------------------------------------------------------------
-- 13. Funções de perfil, auditoria pelo app e administração
-- ---------------------------------------------------------------------
create or replace function public.dfp_meu_perfil()
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare v public.dfp_servidores := app.exigir_servidor(); t public.dfp_tenants;
begin
  select * into t from public.dfp_tenants where id = v.tenant_id;
  return jsonb_build_object(
    'servidor', jsonb_build_object('id', v.id, 'nome', v.nome, 'matricula', v.matricula, 'coord', v.coord,
                                   'role', v.role, 'email', v.email, 'tenant_id', v.tenant_id),
    'tenant', jsonb_build_object('id', t.id, 'nome_municipio', t.nome_municipio, 'uf', t.uf, 'sigla_orgao', t.sigla_orgao,
                                 'dominio_email', t.dominio_email, 'validation_base_url', t.validation_base_url,
                                 'identidade', t.identidade, 'canais', t.canais, 'geo_layers', t.geo_layers,
                                 'fuso_horario', t.fuso_horario, 'numeracao', t.numeracao, 'territorio', t.territorio,
                                 'demonstracao', t.demonstracao),
    'coordenacoes', coalesce((select jsonb_agg(c.nome order by c.ordem, c.nome) from public.dfp_coordenacoes c where c.tenant_id = v.tenant_id), '[]'::jsonb));
end $$;

create or replace function public.dfp_registrar_auditoria(p_acao text, p_entidade_tipo text, p_entidade_id text,
                                                         p_detalhes jsonb default '{}'::jsonb, p_contexto jsonb default '{}'::jsonb)
returns void language plpgsql security definer set search_path = ''
as $$
declare v public.dfp_servidores := app.exigir_servidor();
begin
  if upper(p_acao) !~ '^[A-Z][A-Z0-9_]{2,50}$' then raise exception 'DFP: ação de auditoria inválida'; end if;
  if pg_column_size(p_detalhes) > 20000 then raise exception 'DFP: detalhes de auditoria muito grandes'; end if;
  perform app.auditar(upper(p_acao), left(coalesce(p_entidade_tipo, 'interface'), 40), left(p_entidade_id, 120),
                      p_detalhes, v.tenant_id, 'app', p_contexto);
end $$;

create or replace function public.dfp_verificar_cadeia_auditoria(p_limite integer default 20000)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare v public.dfp_servidores := app.exigir_servidor(); r public.dfp_auditoria; v_prev text; v_n integer := 0;
begin
  if v.role not in ('diretor', 'admin') then raise exception 'DFP: verificação restrita à direção/admin' using errcode = '42501'; end if;
  for r in select * from public.dfp_auditoria a where a.tenant_id = v.tenant_id order by a.seq_cadeia asc limit greatest(1, least(p_limite, 200000)) loop
    v_n := v_n + 1;
    if r.hash_anterior is distinct from v_prev or r.hash <> app.auditoria_hash(r) then
      return jsonb_build_object('status', 'violada', 'verificados', v_n, 'registro_id', r.id, 'ocorrido_em', r.ocorrido_em);
    end if;
    v_prev := r.hash;
  end loop;
  return jsonb_build_object('status', 'integra', 'verificados', v_n, 'ultimo_hash', v_prev);
end $$;

create or replace function public.dfp_admin_salvar_servidor(p jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_me public.dfp_servidores := app.exigir_servidor();
  v_t public.dfp_tenants;
  v_id text := nullif(trim(coalesce(p->>'id', '')), '');
  v_email text := lower(trim(coalesce(p->>'email', '')));
  v_role text := coalesce(nullif(p->>'role', ''), 'fiscal');
  v_coord text := trim(coalesce(p->>'coord', ''));
  v_old public.dfp_servidores;
  v_admins integer;
begin
  if v_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
  select * into v_t from public.dfp_tenants where id = v_me.tenant_id;
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'DFP: e-mail inválido'; end if;
  if coalesce(v_t.dominio_email, '') <> '' and v_email not like '%@' || lower(v_t.dominio_email) then
    raise exception 'DFP: use o e-mail institucional @%', v_t.dominio_email;
  end if;
  if v_role not in ('fiscal', 'coordenador', 'diretor', 'admin') then raise exception 'DFP: perfil inválido'; end if;
  if v_coord <> '' then
    insert into public.dfp_coordenacoes (tenant_id, nome) values (v_me.tenant_id, v_coord) on conflict do nothing;
  end if;
  if v_id is not null then select * into v_old from public.dfp_servidores where id = v_id; end if;
  if v_old.id is not null then
    if v_old.tenant_id <> v_me.tenant_id then raise exception 'DFP: servidor de outro município' using errcode = '42501'; end if;
    if v_old.role = 'admin' and v_role <> 'admin' then
      select count(*) into v_admins from public.dfp_servidores where tenant_id = v_me.tenant_id and role = 'admin' and ativo;
      if v_admins <= 1 then raise exception 'DFP: mantenha pelo menos 1 administrador ativo'; end if;
    end if;
    update public.dfp_servidores set
      nome = coalesce(nullif(upper(trim(p->>'nome')), ''), nome),
      matricula = coalesce(nullif(trim(p->>'matricula'), ''), matricula),
      email = v_email, coord = coalesce(nullif(v_coord, ''), coord), role = v_role, updated_at = now()
    where id = v_old.id;
  else
    v_id := coalesce(v_id, 'u_' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 12));
    if coalesce(trim(p->>'nome'), '') = '' then raise exception 'DFP: nome obrigatório'; end if;
    insert into public.dfp_servidores (id, tenant_id, nome, matricula, coord, role, email)
    values (v_id, v_me.tenant_id, upper(trim(p->>'nome')), trim(coalesce(p->>'matricula', '')), v_coord, v_role, v_email);
  end if;
  update public.dfp_servidores s set auth_user_id = u.id
    from auth.users u
   where s.id = v_id and s.auth_user_id is null and lower(u.email) = v_email
     and not exists (select 1 from public.dfp_servidores x where x.auth_user_id = u.id);
  return jsonb_build_object('status', 'ok', 'id', v_id);
end $$;

create or replace function public.dfp_admin_definir_ativo(p_id text, p_ativo boolean)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_s public.dfp_servidores; v_admins integer;
begin
  if v_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
  select * into v_s from public.dfp_servidores where id = p_id and tenant_id = v_me.tenant_id;
  if v_s.id is null then raise exception 'DFP: servidor não encontrado'; end if;
  if v_s.id = v_me.id and not p_ativo then raise exception 'DFP: você não pode desativar o próprio acesso'; end if;
  if v_s.role = 'admin' and not p_ativo then
    select count(*) into v_admins from public.dfp_servidores where tenant_id = v_me.tenant_id and role = 'admin' and ativo;
    if v_admins <= 1 then raise exception 'DFP: mantenha pelo menos 1 administrador ativo'; end if;
  end if;
  update public.dfp_servidores set ativo = p_ativo, updated_at = now() where id = v_s.id;
  return jsonb_build_object('status', 'ok');
end $$;

create or replace function public.dfp_admin_salvar_coordenacao(p_nome text, p_nome_antigo text default null)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_nome text := trim(coalesce(p_nome, ''));
begin
  if v_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
  if length(v_nome) < 2 then raise exception 'DFP: nome de coordenação inválido'; end if;
  if nullif(trim(coalesce(p_nome_antigo, '')), '') is null then
    insert into public.dfp_coordenacoes (tenant_id, nome) values (v_me.tenant_id, v_nome) on conflict do nothing;
  else
    if exists (select 1 from public.dfp_coordenacoes where tenant_id = v_me.tenant_id and lower(nome) = lower(v_nome) and nome <> p_nome_antigo) then
      raise exception 'DFP: já existe uma coordenação com esse nome';
    end if;
    update public.dfp_coordenacoes set nome = v_nome where tenant_id = v_me.tenant_id and nome = p_nome_antigo;
    update public.dfp_servidores set coord = v_nome, updated_at = now() where tenant_id = v_me.tenant_id and coord = p_nome_antigo;
    update public.dfp_demandas set coordenacao = v_nome, payload = jsonb_set(payload, '{coord}', to_jsonb(v_nome))
     where tenant_id = v_me.tenant_id and coordenacao = p_nome_antigo;
  end if;
  return jsonb_build_object('status', 'ok');
end $$;

create or replace function public.dfp_admin_remover_coordenacao(p_nome text)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_n integer;
begin
  if v_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
  select count(*) into v_n from public.dfp_servidores where tenant_id = v_me.tenant_id and coord = p_nome and ativo;
  if v_n > 0 then raise exception 'DFP: mova os % servidor(es) desta coordenação antes de removê-la', v_n; end if;
  delete from public.dfp_coordenacoes where tenant_id = v_me.tenant_id and nome = p_nome;
  return jsonb_build_object('status', 'ok');
end $$;

create or replace function public.dfp_admin_salvar_tenant(p jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_url text := nullif(trim(coalesce(p->>'validation_base_url', '')), '');
begin
  if v_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
  if v_url is not null and v_url !~ '^https://' then raise exception 'DFP: a URL do validador precisa ser HTTPS (domínio oficial)'; end if;
  if nullif(p->>'fuso_horario', '') is not null and not app.fuso_valido(p->>'fuso_horario') then
    raise exception 'DFP: fuso horário inválido (use o nome IANA, ex.: America/Manaus)';
  end if;
  if jsonb_typeof(p->'numeracao') = 'object' then
    if coalesce(p->'numeracao'->'prefixos'->>'AI', 'AI') !~ '^[A-Z]{1,6}$' or coalesce(p->'numeracao'->'prefixos'->>'INT', 'INT') !~ '^[A-Z]{1,6}$'
       or coalesce(p->'numeracao'->'prefixos'->>'AI', 'AI') = coalesce(p->'numeracao'->'prefixos'->>'INT', 'INT') then
      raise exception 'DFP: prefixos de numeração inválidos (1 a 6 letras maiúsculas, diferentes entre si)';
    end if;
    if exists (select 1 from public.dfp_documentos d where d.tenant_id = v_me.tenant_id)
       and (select t.numeracao->'prefixos' from public.dfp_tenants t where t.id = v_me.tenant_id) is distinct from (p->'numeracao'->'prefixos') then
      raise exception 'DFP: os prefixos não podem mudar depois que há documentos emitidos';
    end if;
  end if;
  update public.dfp_tenants set
    fuso_horario = coalesce(nullif(p->>'fuso_horario', ''), fuso_horario),
    numeracao = case when jsonb_typeof(p->'numeracao') = 'object' then numeracao || (p->'numeracao') else numeracao end,
    territorio = case when jsonb_typeof(p->'territorio') = 'object' then p->'territorio' else territorio end,
    nome_municipio = coalesce(nullif(trim(p->>'nome_municipio'), ''), nome_municipio),
    sigla_orgao = coalesce(nullif(trim(p->>'sigla_orgao'), ''), sigla_orgao),
    validation_base_url = coalesce(v_url, validation_base_url),
    identidade = case when jsonb_typeof(p->'identidade') = 'object' then p->'identidade' else identidade end,
    canais = case when jsonb_typeof(p->'canais') = 'object' then p->'canais' else canais end,
    geo_layers = case when jsonb_typeof(p->'geo_layers') = 'object' then p->'geo_layers' else geo_layers end,
    updated_at = now()
  where id = v_me.tenant_id;
  perform app.auditar('TENANT_ATUALIZADO', 'tenant', v_me.tenant_id, p - 'identidade', v_me.tenant_id);
  return jsonb_build_object('status', 'ok');
end $$;

create or replace function public.dfp_admin_salvar_conector(p jsonb, p_segredo text default null)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_id text := coalesce(nullif(p->>'id', ''), 'con_' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 12));
begin
  if v_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
  if coalesce(p->>'endpoint_url', '') !~ '^https://' then raise exception 'DFP: endpoint precisa ser HTTPS'; end if;
  if exists (select 1 from public.dfp_conectores where id = v_id and tenant_id <> v_me.tenant_id) then raise exception 'DFP: conector de outro município'; end if;
  insert into public.dfp_conectores (id, tenant_id, tipo, nome, endpoint_url, metodo, eventos, ativo)
  values (v_id, v_me.tenant_id, coalesce(p->>'tipo', 'WEBHOOK_GENERICO'), coalesce(nullif(p->>'nome', ''), 'Conector'),
          p->>'endpoint_url', coalesce(nullif(p->>'metodo', ''), 'POST'),
          coalesce((select array_agg(x) from jsonb_array_elements_text(p->'eventos') x), array['documento.emitido']),
          coalesce((p->>'ativo')::boolean, false))
  on conflict (id) do update set tipo = excluded.tipo, nome = excluded.nome, endpoint_url = excluded.endpoint_url,
     metodo = excluded.metodo, eventos = excluded.eventos, ativo = excluded.ativo, updated_at = now();
  if nullif(p_segredo, '') is not null then
    if length(p_segredo) < 24 then raise exception 'DFP: o segredo HMAC deve ter ao menos 24 caracteres'; end if;
    insert into public.dfp_conectores_segredos (conector_id, hmac_secret) values (v_id, p_segredo)
    on conflict (conector_id) do update set hmac_secret = excluded.hmac_secret, atualizado_em = now();
  end if;
  perform app.auditar('CONECTOR_SALVO', 'conector', v_id, jsonb_build_object('endpoint', p->>'endpoint_url', 'ativo', p->>'ativo',
                      'segredo_alterado', nullif(p_segredo, '') is not null), v_me.tenant_id);
  return jsonb_build_object('status', 'ok', 'id', v_id,
    'tem_segredo', exists (select 1 from public.dfp_conectores_segredos where conector_id = v_id));
end $$;

create or replace function app.servidores_auditar() returns trigger
language plpgsql security definer set search_path = ''
as $$ begin
  if tg_op = 'INSERT' then
    perform app.auditar('SERVIDOR_INCLUIDO', 'servidor', new.id, jsonb_build_object('role', new.role, 'coord', new.coord), new.tenant_id);
  elsif (new.role, new.coord, new.ativo, new.email) is distinct from (old.role, old.coord, old.ativo, old.email) then
    perform app.auditar('SERVIDOR_ALTERADO', 'servidor', new.id,
      jsonb_build_object('role', jsonb_build_array(old.role, new.role), 'coord', jsonb_build_array(old.coord, new.coord),
                         'ativo', jsonb_build_array(old.ativo, new.ativo), 'email_alterado', new.email is distinct from old.email), new.tenant_id);
  elsif new.auth_user_id is distinct from old.auth_user_id then
    perform app.auditar('SERVIDOR_ACESSO_VINCULADO', 'servidor', new.id, jsonb_build_object('vinculado', new.auth_user_id is not null), new.tenant_id);
  end if;
  return null;
end $$;
drop trigger if exists dfp_servidores_auditar on public.dfp_servidores;
create trigger dfp_servidores_auditar after insert or update on public.dfp_servidores
  for each row execute function app.servidores_auditar();

-- ---------------------------------------------------------------------
-- 14. RLS — políticas por município, papel e coordenação
-- ---------------------------------------------------------------------
do $$
declare t text; p record;
begin
  foreach t in array array['dfp_tenants', 'dfp_coordenacoes', 'dfp_servidores', 'dfp_auditoria', 'dfp_numeracao',
                           'dfp_numeracao_reservas', 'dfp_demandas', 'dfp_documentos', 'dfp_validacao_tentativas',
                           'dfp_comunicacoes', 'dfp_legislacao', 'dfp_tabela_valores', 'dfp_conectores',
                           'dfp_conectores_segredos', 'dfp_eventos_saida', 'dfp_ia_uso'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from anon, authenticated', t);
    for p in select policyname from pg_policies where schemaname = 'public' and tablename = t loop
      execute format('drop policy %I on public.%I', p.policyname, t);
    end loop;
  end loop;
end $$;

create policy dfp_tenants_select on public.dfp_tenants for select to authenticated
  using (id = (select app.tenant_atual()));
create policy dfp_coordenacoes_select on public.dfp_coordenacoes for select to authenticated
  using (tenant_id = (select app.tenant_atual()));
create policy dfp_servidores_select on public.dfp_servidores for select to authenticated
  using (tenant_id = (select app.tenant_atual()));
create policy dfp_auditoria_select on public.dfp_auditoria for select to authenticated
  using (tenant_id = (select app.tenant_atual()) and ((select app.eh_gestor_geral()) or servidor_id = (select app.servidor_id_atual())));
create policy dfp_reservas_select on public.dfp_numeracao_reservas for select to authenticated
  using (tenant_id = (select app.tenant_atual()) and ((select app.eh_chefia()) or servidor_id = (select app.servidor_id_atual())));

create policy dfp_demandas_select on public.dfp_demandas for select to authenticated using (
  tenant_id = (select app.tenant_atual()) and (
    (select app.eh_gestor_geral())
    or ((select app.papel_atual()) = 'coordenador' and (coordenacao = (select app.coord_atual()) or criado_por = (select app.servidor_id_atual())))
    or fiscal_id = (select app.servidor_id_atual())));
create policy dfp_demandas_insert on public.dfp_demandas for insert to authenticated with check (
  tenant_id = (select app.tenant_atual()) and ((select app.eh_chefia()) or fiscal_id = (select app.servidor_id_atual())));
create policy dfp_demandas_update on public.dfp_demandas for update to authenticated using (
  tenant_id = (select app.tenant_atual()) and (
    (select app.eh_gestor_geral())
    or ((select app.papel_atual()) = 'coordenador' and (coordenacao = (select app.coord_atual()) or criado_por = (select app.servidor_id_atual())))
    or fiscal_id = (select app.servidor_id_atual())))
  with check (tenant_id = (select app.tenant_atual()));
create policy dfp_demandas_delete on public.dfp_demandas for delete to authenticated using (
  tenant_id = (select app.tenant_atual()) and (select app.eh_admin()));

create policy dfp_documentos_select on public.dfp_documentos for select to authenticated using (
  tenant_id = (select app.tenant_atual()) and ((select app.eh_chefia()) or fiscal_id = (select app.servidor_id_atual())));
create policy dfp_comunicacoes_select on public.dfp_comunicacoes for select to authenticated using (
  tenant_id = (select app.tenant_atual()) and ((select app.eh_chefia()) or servidor_id = (select app.servidor_id_atual())));

create policy dfp_legislacao_select on public.dfp_legislacao for select to authenticated using (tenant_id = (select app.tenant_atual()));
create policy dfp_legislacao_insert on public.dfp_legislacao for insert to authenticated with check ((select app.eh_admin()));
create policy dfp_legislacao_update on public.dfp_legislacao for update to authenticated
  using (tenant_id = (select app.tenant_atual()) and (select app.eh_admin())) with check ((select app.eh_admin()));
create policy dfp_legislacao_delete on public.dfp_legislacao for delete to authenticated
  using (tenant_id = (select app.tenant_atual()) and (select app.eh_admin()));
create policy dfp_tabela_valores_select on public.dfp_tabela_valores for select to authenticated using (tenant_id = (select app.tenant_atual()));
create policy dfp_conectores_select on public.dfp_conectores for select to authenticated
  using (tenant_id = (select app.tenant_atual()) and (select app.eh_admin()));
create policy dfp_eventos_saida_select on public.dfp_eventos_saida for select to authenticated
  using (tenant_id = (select app.tenant_atual()) and (select app.eh_admin()));

grant select on public.dfp_tenants, public.dfp_coordenacoes, public.dfp_servidores, public.dfp_auditoria,
                public.dfp_numeracao_reservas, public.dfp_documentos, public.dfp_comunicacoes,
                public.dfp_tabela_valores, public.dfp_conectores, public.dfp_eventos_saida to authenticated;
grant select, insert, update, delete on public.dfp_demandas to authenticated;
grant select, insert, update, delete on public.dfp_legislacao to authenticated;
-- dfp_numeracao, dfp_conectores_segredos, dfp_validacao_tentativas, dfp_ia_uso: sem acesso direto (somente funções/servidor)

-- ---------------------------------------------------------------------
-- 15. Armazenamento: buckets privados, escrita única, pasta por município
-- ---------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values
  ('dfp-documentos', 'dfp-documentos', false, 20971520, array['application/pdf']),
  ('dfp-evidencias', 'dfp-evidencias', false, 15728640, array['image/jpeg', 'image/png', 'image/webp', 'application/pdf'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;
update storage.buckets set public = false where id = 'dfp_despachos';

drop policy if exists "dfp_despachos_select" on storage.objects;
drop policy if exists "dfp_despachos_insert" on storage.objects;
drop policy if exists "dfp_despachos_update" on storage.objects;
drop policy if exists dfp_storage_select on storage.objects;
drop policy if exists dfp_storage_insert on storage.objects;

-- v2.1: (a) parênteses — antes "A and B or C and D" deixava a chefia de QUALQUER município ler o bucket legado;
--       (b) leitura segue a mesma regra das fichas: quem enviou, a chefia, ou quem enxerga o documento/demanda (RLS).
create or replace function app.tenant_legado_v1_atual() returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce((select t.legado_v1 from public.dfp_tenants t where t.id = app.tenant_atual()), false) $$;

create policy dfp_storage_select on storage.objects for select to authenticated using (
  (
    bucket_id in ('dfp-documentos', 'dfp-evidencias')
    and (storage.foldername(name))[1] = (select app.tenant_atual())
    and (
      owner_id = (select auth.uid())::text
      or (select app.eh_chefia())
      or (bucket_id = 'dfp-documentos' and exists (
            select 1 from public.dfp_documentos d where d.pdf_path = storage.objects.name or d.pdf_assinado_path = storage.objects.name))
      or (bucket_id = 'dfp-documentos' and (storage.foldername(name))[2] = 'despachos' and exists (
            select 1 from public.dfp_demandas dm where dm.id = (storage.foldername(storage.objects.name))[3]))
      or (bucket_id = 'dfp-evidencias' and exists (
            select 1 from public.dfp_demandas dm where dm.id = (storage.foldername(storage.objects.name))[2]))
    )
  )
  or (bucket_id = 'dfp_despachos' and (select app.eh_chefia()) and (select app.tenant_legado_v1_atual()))
);
create policy dfp_storage_insert on storage.objects for insert to authenticated with check (
  bucket_id in ('dfp-documentos', 'dfp-evidencias')
  and (storage.foldername(name))[1] = (select app.tenant_atual()));
-- Sem políticas de UPDATE/DELETE: arquivos são de gravação única.

-- ---------------------------------------------------------------------
-- 16. Limpeza da v1: funções e tabelas abertas
-- ---------------------------------------------------------------------
do $$
declare r record; t text;
begin
  for r in select p.oid::regprocedure as sig from pg_proc p
            where p.pronamespace = 'public'::regnamespace and p.proname in ('next_dfp_doc_num', 'sync_dfp_demanda_safe') loop
    execute 'drop function ' || r.sig::text;
  end loop;
  foreach t in array array['audit_logs', 'comunicacoes_oficiais', 'integracoes_conectores', 'integracoes_eventos_log', 'tenants', 'tenant_configs'] loop
    if to_regclass('public.' || t) is not null then
      execute format('revoke all on table public.%I from anon, authenticated', t);
      raise notice 'DFP: tabela legada public.% fechada (sem acesso pelo app). Migre o que for útil e remova.', t;
    end if;
  end loop;
end $$;

-- ---------------------------------------------------------------------
-- 17. Privilégios de execução (nada exposto ao anon além do validador)
-- ---------------------------------------------------------------------
do $$
declare r record;
begin
  for r in select p.oid::regprocedure as sig, n.nspname as esquema, p.proname
             from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where (n.nspname = 'public' and p.proname like 'dfp\_%') or n.nspname = 'app' loop
    execute format('revoke all on function %s from public, anon', r.sig);
    execute format('grant execute on function %s to authenticated, service_role', r.sig);
  end loop;
end $$;
-- Funções chamadas só pelas Edge Functions (service_role): nem anon nem usuários logados
revoke execute on function public.dfp_validar_documento(text, text, text, text) from authenticated;
revoke execute on function public.dfp_fila_reservar_eventos(integer) from authenticated;
revoke execute on function app.tenant_legado() from authenticated;

notify pgrst, 'reload schema';

commit;
