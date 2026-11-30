-- =====================================================================
-- DFP Campo — FASE 6: Férias com CI de dupla assinatura, bloqueios, trava de lotação e avisos D-1
-- (módulo escalas_ferias; o núcleo segue sem RH). Idempotente.
--   • Pedido pelo servidor → CI numerada (CI-ano-seq) com assinatura eletrônica do solicitante (SHA-256), pendente.
--   • Roteamento: fiscal → coordenador da coordenação; coordenador/admin → diretor; diretor → administrador.
--   • Aprovação registra a 2ª assinatura e o código verificador; a Edge Function "ferias" gera o PDF e envia o e-mail.
--   • Bloqueio de datas por alta demanda e limite de servidores simultâneos (absoluto ou %), com quebra justificada.
--   • Notificações no app (dfp_notificacoes, deduplicadas) + avisos D-1 do início e do término (com simulação).
-- =====================================================================

-- 1. Pedidos de férias (estende a tabela da Fase 4) -----------------------------------------------------
alter table public.dfp_ferias add column if not exists status text not null default 'APROVADA';
alter table public.dfp_ferias add column if not exists aprovador_papel text;
alter table public.dfp_ferias add column if not exists aprovador_id text;
alter table public.dfp_ferias add column if not exists ci_numero text;
alter table public.dfp_ferias add column if not exists ci_texto text;
alter table public.dfp_ferias add column if not exists ci_hash_solicitante text;
alter table public.dfp_ferias add column if not exists ci_assinado_solicitante_em timestamptz;
alter table public.dfp_ferias add column if not exists ci_hash_aprovador text;
alter table public.dfp_ferias add column if not exists ci_assinado_aprovador_em timestamptz;
alter table public.dfp_ferias add column if not exists ci_codigo text;
alter table public.dfp_ferias add column if not exists justificativa text;
alter table public.dfp_ferias add column if not exists quebra_justificativa text;
alter table public.dfp_ferias add column if not exists ci_pdf_path text;
alter table public.dfp_ferias add column if not exists ci_pdf_sha256 text;
alter table public.dfp_ferias add column if not exists decidido_em timestamptz;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'dfp_ferias_status_chk') then
    alter table public.dfp_ferias add constraint dfp_ferias_status_chk check (status in ('PENDENTE_CONFIRMACAO', 'APROVADA', 'INDEFERIDA', 'CANCELADA'));
  end if;
end $$;
create unique index if not exists dfp_ferias_ci_uq on public.dfp_ferias (tenant_id, ci_numero) where ci_numero is not null;
update public.dfp_ferias set status = 'CANCELADA' where cancelada and status <> 'CANCELADA';

-- status operacional: só férias APROVADAS contam (Fase 4 usava "não cancelada")
create or replace function app.status_operacional(p_servidor text, p_tenant text, p_hoje date, p_ferias boolean)
returns text language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select case when f.fim - p_hoje <= 2 then 'Férias a Terminar' else 'Em Férias' end from public.dfp_ferias f
      where p_ferias and f.servidor_id = p_servidor and f.status = 'APROVADA' and p_hoje between f.inicio and f.fim limit 1),
    (select 'Férias a Iniciar' from public.dfp_ferias f
      where p_ferias and f.servidor_id = p_servidor and f.status = 'APROVADA' and f.inicio between p_hoje + 1 and p_hoje + 7 limit 1),
    (select case d.status when 'EM_CAMPO' then 'Em Campo' when 'ATENDIMENTO' then 'Atendimento' else 'Indisponível' end
       from public.dfp_disponibilidade d where d.servidor_id = p_servidor and d.tenant_id = p_tenant and (d.ate is null or d.ate >= p_hoje)),
    'Em Campo') $$;

-- 2. Bloqueios de datas (alta demanda) --------------------------------------------------------------------
create table if not exists public.dfp_ferias_bloqueios (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  coordenacao text,                       -- null = todas as coordenações
  inicio date not null,
  fim date not null,
  motivo text not null check (length(motivo) between 5 and 300),
  criado_por text not null,
  criado_em timestamptz not null default now(),
  check (fim >= inicio)
);
select app.politicas_modulo('dfp_ferias_bloqueios', 'escalas_ferias', 'true');

-- 3. Notificações do app (com deduplicação) ---------------------------------------------------------------
create table if not exists public.dfp_notificacoes (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  servidor_id text not null references public.dfp_servidores(id),
  tipo text not null check (tipo in ('CI_PENDENTE', 'CI_APROVADA', 'CI_INDEFERIDA', 'FERIAS_INICIO_D1', 'FERIAS_FIM_D1')),
  referencia_id text,
  chave_dedup text not null unique,
  titulo text not null,
  mensagem text not null default '',
  email_status text not null default 'PENDENTE' check (email_status in ('PENDENTE', 'ENVIADO', 'SIMULADO', 'FALHA', 'NAO_APLICA')),
  email_em timestamptz,
  criado_em timestamptz not null default now(),
  lida_em timestamptz
);
create index if not exists dfp_notificacoes_dest_idx on public.dfp_notificacoes (servidor_id, lida_em, criado_em desc);
create index if not exists dfp_notificacoes_email_idx on public.dfp_notificacoes (email_status) where email_status = 'PENDENTE';
alter table public.dfp_notificacoes enable row level security;
revoke all on public.dfp_notificacoes from anon, authenticated;
grant select on public.dfp_notificacoes to authenticated;
drop policy if exists dfp_notificacoes_ler on public.dfp_notificacoes;
create policy dfp_notificacoes_ler on public.dfp_notificacoes for select to authenticated using (
  tenant_id = (select app.tenant_atual()) and servidor_id = (select app.servidor_id_atual()));
drop policy if exists dfp_notificacoes_sandbox on public.dfp_notificacoes;
create policy dfp_notificacoes_sandbox on public.dfp_notificacoes as restrictive for select to authenticated using (not (select public.is_sandbox_user()));

create or replace function app.notificar(p_tenant text, p_servidor text, p_tipo text, p_ref text, p_dedup text, p_titulo text, p_msg text)
returns boolean language plpgsql security definer set search_path = ''
as $$ begin
  insert into public.dfp_notificacoes (tenant_id, servidor_id, tipo, referencia_id, chave_dedup, titulo, mensagem)
  values (p_tenant, p_servidor, p_tipo, p_ref, p_dedup, left(p_titulo, 200), left(p_msg, 1000))
  on conflict (chave_dedup) do nothing;
  return found;
end $$;

-- 4. Regras: aprovador, lotação, bloqueio -------------------------------------------------------------------
create or replace function app.ferias_aprovador_papel(p_role text) returns text
language sql immutable set search_path = ''
as $$ select case when p_role in ('coordenador', 'admin') then 'diretor' when p_role = 'diretor' then 'admin' else 'coordenador' end $$;

-- quem pode aprovar o pedido (chefia imediata; sem coordenador na coordenação, a direção assume)
create or replace function app.ferias_aprovadores(p_tenant text, p_solicitante text) returns setof public.dfp_servidores
language plpgsql stable security definer set search_path = ''
as $$
declare v_s public.dfp_servidores;
begin
  select * into v_s from public.dfp_servidores where id = p_solicitante;
  if app.ferias_aprovador_papel(v_s.role) = 'coordenador' then
    return query select s.* from public.dfp_servidores s where s.tenant_id = p_tenant and s.ativo and not s.sandbox and s.role = 'coordenador' and s.coord = v_s.coord and s.id <> v_s.id;
    if found then return; end if;
    return query select s.* from public.dfp_servidores s where s.tenant_id = p_tenant and s.ativo and not s.sandbox and s.role = 'diretor';
  elsif app.ferias_aprovador_papel(v_s.role) = 'diretor' then
    return query select s.* from public.dfp_servidores s where s.tenant_id = p_tenant and s.ativo and not s.sandbox and s.role = 'diretor' and s.id <> v_s.id;
  else
    return query select s.* from public.dfp_servidores s where s.tenant_id = p_tenant and s.ativo and not s.sandbox and s.role = 'admin' and s.id <> v_s.id;
  end if;
end $$;

-- limite de férias simultâneas da coordenação: tenants.settings.ferias_limites = {"<coord>": {"max": 2, "pct": 30}}
create or replace function app.ferias_limite(p_tenant text, p_coord text) returns integer
language plpgsql stable security definer set search_path = ''
as $$
declare v jsonb; v_equipe int; v_max int; v_pct int;
begin
  select t.settings->'ferias_limites'->coalesce(p_coord, '') into v from public.tenants t where t.slug = p_tenant;
  if v is null then select t.settings->'ferias_limites'->'*' into v from public.tenants t where t.slug = p_tenant; end if;
  if v is null then return null; end if;
  v_max := nullif(v->>'max', '')::int; v_pct := nullif(v->>'pct', '')::int;
  select count(*) into v_equipe from public.dfp_servidores s where s.tenant_id = p_tenant and s.ativo and not s.sandbox and s.coord = p_coord;
  if v_pct is not null then v_pct := greatest(1, floor(v_equipe * v_pct / 100.0)::int); end if;
  return case when v_max is null then v_pct when v_pct is null then v_max else least(v_max, v_pct) end;
end $$;

-- maior ocupação diária (aprovadas + pendentes) da coordenação no período
create or replace function app.ferias_ocupacao(p_tenant text, p_coord text, p_inicio date, p_fim date, p_excluir uuid) returns integer
language sql stable security definer set search_path = ''
as $$ select coalesce(max(n), 0)::int from (
  select g.dia, count(f.id) n from generate_series(p_inicio, p_fim, interval '1 day') g(dia)
    join public.dfp_ferias f on f.tenant_id = p_tenant and f.status in ('PENDENTE_CONFIRMACAO', 'APROVADA') and g.dia::date between f.inicio and f.fim
     and f.id is distinct from p_excluir
    join public.dfp_servidores s on s.id = f.servidor_id and s.coord = p_coord
   group by g.dia) x $$;

create or replace function app.ferias_bloqueio(p_tenant text, p_coord text, p_inicio date, p_fim date) returns text
language sql stable security definer set search_path = ''
as $$ select b.motivo || ' (' || to_char(b.inicio, 'DD/MM') || ' a ' || to_char(b.fim, 'DD/MM') || ')' from public.dfp_ferias_bloqueios b
 where b.tenant_id = p_tenant and (b.coordenacao is null or b.coordenacao = p_coord) and b.inicio <= p_fim and b.fim >= p_inicio
 order by b.inicio limit 1 $$;

-- 5. Solicitação (gera a CI com a assinatura do solicitante) ----------------------------------------------------
create or replace function public.dfp_ferias_solicitar(p_inicio date, p_fim date) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_hoje date := app.hoje(v_me.tenant_id); v_bloq text; v_lim int; v_ocup int;
        v_ano int; v_seq int; v_num text; v_texto text; v_agora timestamptz := now(); v_id uuid; v_papel text; a public.dfp_servidores; v_t public.dfp_tenants;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if p_inicio is null or p_fim is null or p_inicio <= v_hoje or p_fim < p_inicio then raise exception 'DFP: período inválido (o início deve ser a partir de amanhã)' using errcode = '22023'; end if;
  if p_fim - p_inicio + 1 not between 5 and 30 then raise exception 'DFP: cada período de férias deve ter de 5 a 30 dias' using errcode = '22023'; end if;
  if exists (select 1 from public.dfp_ferias f where f.servidor_id = v_me.id and f.status in ('PENDENTE_CONFIRMACAO', 'APROVADA') and f.inicio <= p_fim and f.fim >= p_inicio) then
    raise exception 'DFP: você já tem férias pedidas ou aprovadas nesse período' using errcode = '22023';
  end if;
  v_bloq := app.ferias_bloqueio(v_me.tenant_id, v_me.coord, p_inicio, p_fim);
  if v_bloq is not null then raise exception 'DFP: período bloqueado pela chefia: %', v_bloq using errcode = '22023'; end if;
  v_lim := app.ferias_limite(v_me.tenant_id, v_me.coord);
  v_ocup := app.ferias_ocupacao(v_me.tenant_id, v_me.coord, p_inicio, p_fim, null);
  if v_lim is not null and v_ocup + 1 > v_lim then
    raise exception 'DFP: lotação de férias da equipe atingida no período (% de % servidores) — escolha outro período', v_ocup, v_lim using errcode = '22023';
  end if;
  v_papel := app.ferias_aprovador_papel(v_me.role);
  if not exists (select 1 from app.ferias_aprovadores(v_me.tenant_id, v_me.id)) then raise exception 'DFP: não há chefia cadastrada para aprovar o pedido' using errcode = '22023'; end if;
  select * into v_t from public.dfp_tenants where id = v_me.tenant_id;
  v_ano := extract(year from v_hoje);
  perform pg_advisory_xact_lock(hashtext('dfp_ci:' || v_me.tenant_id || ':' || v_ano));
  select coalesce(max(split_part(f.ci_numero, '-', 3)::int), 0) + 1 into v_seq from public.dfp_ferias f where f.tenant_id = v_me.tenant_id and f.ci_numero like 'CI-' || v_ano || '-%';
  v_num := 'CI-' || v_ano || '-' || lpad(v_seq::text, 4, '0');
  v_texto := format('COMUNICAÇÃO INTERNA Nº %s — %s. De: %s, matrícula %s, %s (%s). Para: %s. Assunto: férias regulamentares. '
                    || 'Solicito o gozo de férias no período de %s a %s (%s dias).',
                    v_num, coalesce(v_t.sigla_orgao, ''), v_me.nome, v_me.matricula, v_me.role, coalesce(v_me.coord, ''),
                    case v_papel when 'coordenador' then 'Chefia imediata (Coordenação)' when 'diretor' then 'Direção' else 'Administração' end,
                    to_char(p_inicio, 'DD/MM/YYYY'), to_char(p_fim, 'DD/MM/YYYY'), p_fim - p_inicio + 1);
  insert into public.dfp_ferias (tenant_id, servidor_id, inicio, fim, status, aprovador_papel, ci_numero, ci_texto, ci_hash_solicitante,
                                 ci_assinado_solicitante_em, criado_por)
  values (v_me.tenant_id, v_me.id, p_inicio, p_fim, 'PENDENTE_CONFIRMACAO', v_papel, v_num, v_texto,
          encode(extensions.digest(convert_to(v_texto || '|' || v_me.id || '|' || to_char(v_agora at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US'), 'UTF8'), 'sha256'), 'hex'),
          v_agora, v_me.id)
  returning id into v_id;
  for a in select * from app.ferias_aprovadores(v_me.tenant_id, v_me.id) loop
    perform app.notificar(v_me.tenant_id, a.id, 'CI_PENDENTE', v_id::text, 'ci_pend:' || v_id || ':' || a.id,
      format('%s aguarda sua confirmação', v_num), format('%s pediu férias de %s a %s.', v_me.nome, to_char(p_inicio, 'DD/MM'), to_char(p_fim, 'DD/MM')));
  end loop;
  perform app.auditar('FERIAS_SOLICITADAS', 'ferias', v_id::text, jsonb_build_object('ci', v_num, 'inicio', p_inicio, 'fim', p_fim), v_me.tenant_id);
  return jsonb_build_object('id', v_id, 'ci_numero', v_num, 'status', 'PENDENTE_CONFIRMACAO', 'aprovador_papel', v_papel);
end $$;

-- 6. Decisão da chefia (2ª assinatura) ---------------------------------------------------------------------------
create or replace function public.dfp_ferias_decidir(p_id uuid, p_aprovar boolean, p_justificativa text default '', p_quebra text default '')
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_f public.dfp_ferias; v_s public.dfp_servidores; v_bloq text; v_lim int; v_ocup int;
        v_agora timestamptz := now(); v_cod text; v_hash text; v_alerta text;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into v_f from public.dfp_ferias f where f.id = p_id and f.tenant_id = v_me.tenant_id for update;
  if v_f.id is null then raise exception 'DFP: pedido não encontrado' using errcode = '22023'; end if;
  if v_f.status <> 'PENDENTE_CONFIRMACAO' then raise exception 'DFP: pedido já decidido (%)', v_f.status using errcode = '22023'; end if;
  if not exists (select 1 from app.ferias_aprovadores(v_me.tenant_id, v_f.servidor_id) a where a.id = v_me.id) then
    raise exception 'DFP: este pedido deve ser confirmado pela % do servidor', case v_f.aprovador_papel when 'coordenador' then 'chefia imediata' when 'diretor' then 'direção' else 'administração' end
      using errcode = '42501';
  end if;
  select * into v_s from public.dfp_servidores where id = v_f.servidor_id;
  if not p_aprovar then
    if length(trim(coalesce(p_justificativa, ''))) < 10 then raise exception 'DFP: o indeferimento exige justificativa (mínimo 10 caracteres)' using errcode = '22023'; end if;
    update public.dfp_ferias set status = 'INDEFERIDA', justificativa = left(trim(p_justificativa), 1000), aprovador_id = v_me.id, decidido_em = v_agora where id = v_f.id;
    perform app.notificar(v_me.tenant_id, v_f.servidor_id, 'CI_INDEFERIDA', v_f.id::text, 'ci_indef:' || v_f.id,
      format('%s indeferida', v_f.ci_numero), format('Justificativa: %s', trim(p_justificativa)));
    perform app.auditar('FERIAS_INDEFERIDAS', 'ferias', v_f.id::text, jsonb_build_object('ci', v_f.ci_numero), v_me.tenant_id);
    return jsonb_build_object('status', 'INDEFERIDA');
  end if;
  v_bloq := app.ferias_bloqueio(v_me.tenant_id, v_s.coord, v_f.inicio, v_f.fim);
  v_lim := app.ferias_limite(v_me.tenant_id, v_s.coord);
  v_ocup := app.ferias_ocupacao(v_me.tenant_id, v_s.coord, v_f.inicio, v_f.fim, v_f.id);
  v_alerta := case when v_bloq is not null then 'período bloqueado: ' || v_bloq
                   when v_lim is not null and v_ocup + 1 > v_lim then format('lotação atingida (%s de %s)', v_ocup, v_lim) end;
  if v_alerta is not null and length(trim(coalesce(p_quebra, ''))) < 10 then
    raise exception 'DFP: % — para aprovar mesmo assim, registre a justificativa da quebra', v_alerta using errcode = '22023';
  end if;
  v_cod := (select string_agg(substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789', 1 + (get_byte(b, i) % 32), 1), '')
              from (select extensions.gen_random_bytes(10) b) x, generate_series(0, 9) i);
  v_hash := encode(extensions.digest(convert_to(v_f.ci_texto || '|' || v_f.ci_hash_solicitante || '|' || v_me.id || '|'
              || to_char(v_agora at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US'), 'UTF8'), 'sha256'), 'hex');
  update public.dfp_ferias set status = 'APROVADA', aprovador_id = v_me.id, ci_hash_aprovador = v_hash, ci_assinado_aprovador_em = v_agora,
         ci_codigo = v_cod, decidido_em = v_agora, quebra_justificativa = case when v_alerta is not null then left(trim(p_quebra), 1000) end
   where id = v_f.id;
  perform app.notificar(v_me.tenant_id, v_f.servidor_id, 'CI_APROVADA', v_f.id::text, 'ci_aprov:' || v_f.id,
    format('%s confirmada — férias de %s a %s', v_f.ci_numero, to_char(v_f.inicio, 'DD/MM'), to_char(v_f.fim, 'DD/MM')),
    format('Confirmada por %s. Código verificador %s.', v_me.nome, v_cod));
  perform app.auditar('FERIAS_APROVADAS', 'ferias', v_f.id::text, jsonb_build_object('ci', v_f.ci_numero, 'quebra', v_alerta), v_me.tenant_id);
  return jsonb_build_object('status', 'APROVADA', 'ci_codigo', v_cod, 'quebra', v_alerta);
end $$;

create or replace function public.dfp_ferias_cancelar(p_id uuid) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_f public.dfp_ferias;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into v_f from public.dfp_ferias f where f.id = p_id and f.tenant_id = v_me.tenant_id for update;
  if v_f.id is null or v_f.status not in ('PENDENTE_CONFIRMACAO', 'APROVADA') then raise exception 'DFP: pedido não encontrado ou encerrado' using errcode = '22023'; end if;
  if v_f.servidor_id <> v_me.id and v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: sem permissão' using errcode = '42501'; end if;
  if v_f.status = 'APROVADA' and v_f.inicio <= app.hoje(v_me.tenant_id) then raise exception 'DFP: férias já iniciadas não podem ser canceladas aqui' using errcode = '22023'; end if;
  update public.dfp_ferias set status = 'CANCELADA', cancelada = true where id = v_f.id;
  perform app.auditar('FERIAS_CANCELADAS', 'ferias', v_f.id::text, jsonb_build_object('ci', v_f.ci_numero), v_me.tenant_id);
  return jsonb_build_object('status', 'CANCELADA');
end $$;

-- 7. Governança da chefia: bloqueios e limite de lotação --------------------------------------------------------
create or replace function public.dfp_ferias_bloquear(p_inicio date, p_fim date, p_motivo text, p_coord text default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_id uuid;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: bloqueio de datas é atribuição da chefia' using errcode = '42501'; end if;
  if p_inicio is null or p_fim is null or p_fim < p_inicio or length(trim(coalesce(p_motivo, ''))) < 5 then raise exception 'DFP: período ou motivo inválido' using errcode = '22023'; end if;
  insert into public.dfp_ferias_bloqueios (tenant_id, coordenacao, inicio, fim, motivo, criado_por)
  values (v_me.tenant_id, case when v_me.role = 'coordenador' then v_me.coord else nullif(trim(coalesce(p_coord, '')), '') end, p_inicio, p_fim, left(trim(p_motivo), 300), v_me.id)
  returning id into v_id;
  perform app.auditar('FERIAS_BLOQUEIO', 'ferias_bloqueio', v_id::text, jsonb_build_object('inicio', p_inicio, 'fim', p_fim, 'motivo', p_motivo), v_me.tenant_id);
  return jsonb_build_object('id', v_id);
end $$;

create or replace function public.dfp_ferias_desbloquear(p_id uuid) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_b public.dfp_ferias_bloqueios;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into v_b from public.dfp_ferias_bloqueios b where b.id = p_id and b.tenant_id = v_me.tenant_id;
  if v_b.id is null or v_me.role not in ('coordenador', 'diretor', 'admin') or (v_me.role = 'coordenador' and v_b.coordenacao is distinct from v_me.coord) then
    raise exception 'DFP: sem permissão' using errcode = '42501';
  end if;
  delete from public.dfp_ferias_bloqueios where id = v_b.id;
  perform app.auditar('FERIAS_DESBLOQUEIO', 'ferias_bloqueio', v_b.id::text, jsonb_build_object('motivo', v_b.motivo), v_me.tenant_id);
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.dfp_ferias_definir_limite(p_coord text, p_max integer, p_pct integer) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_coord text := coalesce(nullif(trim(coalesce(p_coord, '')), ''), '*');
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if v_me.role not in ('coordenador', 'diretor', 'admin') or (v_me.role = 'coordenador' and v_coord is distinct from v_me.coord) then
    raise exception 'DFP: o coordenador define o limite só da própria equipe' using errcode = '42501';
  end if;
  if (p_max is not null and p_max not between 1 and 500) or (p_pct is not null and p_pct not between 1 and 100) then raise exception 'DFP: limite inválido' using errcode = '22023'; end if;
  update public.tenants set settings = jsonb_set(coalesce(settings, '{}'::jsonb) || jsonb_build_object('ferias_limites', coalesce(settings->'ferias_limites', '{}'::jsonb)),
         array['ferias_limites', v_coord], case when p_max is null and p_pct is null then 'null'::jsonb else jsonb_strip_nulls(jsonb_build_object('max', p_max, 'pct', p_pct)) end)
   where slug = v_me.tenant_id;
  perform app.auditar('FERIAS_LIMITE', 'tenant', v_me.tenant_id, jsonb_build_object('coord', v_coord, 'max', p_max, 'pct', p_pct), v_me.tenant_id);
  return jsonb_build_object('limite', app.ferias_limite(v_me.tenant_id, case when v_coord = '*' then v_me.coord else v_coord end));
end $$;

-- 8. Calendário visual (bloqueios, lotação por dia, pedidos) ---------------------------------------------------
create or replace function public.dfp_ferias_calendario(p_de date default null, p_ate date default null, p_coord text default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_hoje date := app.hoje(v_me.tenant_id);
        v_de date := coalesce(p_de, date_trunc('month', v_hoje)::date); v_ate date := coalesce(p_ate, (date_trunc('month', v_hoje) + interval '2 months' - interval '1 day')::date);
        v_coord text := case when v_me.role in ('diretor', 'admin') then coalesce(nullif(p_coord, ''), v_me.coord) else v_me.coord end;
        v_chefia boolean := v_me.role in ('coordenador', 'diretor', 'admin');
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if v_ate - v_de > 400 then raise exception 'DFP: período longo demais' using errcode = '22023'; end if;
  return jsonb_build_object(
    'hoje', v_hoje, 'coord', v_coord, 'limite', app.ferias_limite(v_me.tenant_id, v_coord),
    'equipe', (select count(*) from public.dfp_servidores s where s.tenant_id = v_me.tenant_id and s.ativo and not s.sandbox and s.coord = v_coord),
    'dias', (select jsonb_agg(jsonb_build_object('dia', g.dia::date,
        'ocupacao', (select count(*) from public.dfp_ferias f join public.dfp_servidores s on s.id = f.servidor_id and s.coord = v_coord
                      where f.tenant_id = v_me.tenant_id and f.status in ('PENDENTE_CONFIRMACAO', 'APROVADA') and g.dia::date between f.inicio and f.fim),
        'bloqueio', app.ferias_bloqueio(v_me.tenant_id, v_coord, g.dia::date, g.dia::date)) order by g.dia)
      from generate_series(v_de, v_ate, interval '1 day') g(dia)),
    'meus', coalesce((select jsonb_agg(jsonb_build_object('id', f.id, 'inicio', f.inicio, 'fim', f.fim, 'status', f.status, 'ci_numero', f.ci_numero,
        'ci_codigo', f.ci_codigo, 'justificativa', f.justificativa, 'pdf', f.ci_pdf_path is not null, 'aprovador_papel', f.aprovador_papel) order by f.inicio desc)
      from public.dfp_ferias f where f.servidor_id = v_me.id and f.status <> 'CANCELADA'), '[]'::jsonb),
    'para_aprovar', case when v_chefia then coalesce((select jsonb_agg(jsonb_build_object('id', f.id, 'servidor', s.nome, 'coord', s.coord, 'inicio', f.inicio, 'fim', f.fim,
        'ci_numero', f.ci_numero, 'ci_texto', f.ci_texto,
        'alerta', coalesce('período bloqueado: ' || app.ferias_bloqueio(v_me.tenant_id, s.coord, f.inicio, f.fim),
                    case when app.ferias_limite(v_me.tenant_id, s.coord) is not null
                          and app.ferias_ocupacao(v_me.tenant_id, s.coord, f.inicio, f.fim, f.id) + 1 > app.ferias_limite(v_me.tenant_id, s.coord)
                         then 'lotação atingida' end)) order by f.inicio)
      from public.dfp_ferias f join public.dfp_servidores s on s.id = f.servidor_id
     where f.tenant_id = v_me.tenant_id and f.status = 'PENDENTE_CONFIRMACAO'
       and exists (select 1 from app.ferias_aprovadores(v_me.tenant_id, f.servidor_id) a where a.id = v_me.id)), '[]'::jsonb) else '[]'::jsonb end,
    'equipe_ferias', case when v_chefia then coalesce((select jsonb_agg(jsonb_build_object('servidor_id', s.id, 'servidor', s.nome, 'inicio', f.inicio, 'fim', f.fim, 'status', f.status) order by f.inicio)
      from public.dfp_ferias f join public.dfp_servidores s on s.id = f.servidor_id
     where f.tenant_id = v_me.tenant_id and f.status in ('PENDENTE_CONFIRMACAO', 'APROVADA') and f.fim >= v_hoje
       and (v_me.role in ('diretor', 'admin') or s.coord = v_me.coord)), '[]'::jsonb) else '[]'::jsonb end,
    'bloqueios', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'inicio', b.inicio, 'fim', b.fim, 'motivo', b.motivo, 'coordenacao', b.coordenacao) order by b.inicio)
      from public.dfp_ferias_bloqueios b where b.tenant_id = v_me.tenant_id and b.fim >= v_hoje and (b.coordenacao is null or b.coordenacao = v_coord or v_me.role in ('diretor', 'admin'))), '[]'::jsonb));
end $$;

-- 9. Notificações do usuário -----------------------------------------------------------------------------------
create or replace function public.dfp_notificacoes_minhas() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor();
begin
  return jsonb_build_object(
    'nao_lidas', (select count(*) from public.dfp_notificacoes n where n.servidor_id = v_me.id and n.lida_em is null),
    'itens', coalesce((select jsonb_agg(jsonb_build_object('id', n.id, 'tipo', n.tipo, 'titulo', n.titulo, 'mensagem', n.mensagem, 'referencia_id', n.referencia_id,
        'criado_em', n.criado_em, 'lida', n.lida_em is not null) order by n.criado_em desc)
      from (select * from public.dfp_notificacoes n where n.servidor_id = v_me.id order by n.criado_em desc limit 30) n), '[]'::jsonb));
end $$;

create or replace function public.dfp_notificacoes_marcar_lidas() returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); n int;
begin
  update public.dfp_notificacoes set lida_em = now() where servidor_id = v_me.id and lida_em is null;
  get diagnostics n = row_count;
  return jsonb_build_object('marcadas', n);
end $$;

-- 10. Avisos D-1 (início e término): previsão (dry-run) e geração deduplicada ----------------------------------
create or replace function app.ferias_alertas_previstos(p_tenant text, p_data date)
returns table (tipo text, pedido_id uuid, servidor_id text, destinatario_id text, destinatario text, titulo text, mensagem text, chave text)
language sql stable security definer set search_path = ''
as $$
  with alvo as (
    select f.*, s.nome, s.coord, s.role,
           case when f.inicio = p_data + 1 then 'FERIAS_INICIO_D1' else 'FERIAS_FIM_D1' end as tipo
      from public.dfp_ferias f join public.dfp_servidores s on s.id = f.servidor_id
     where f.tenant_id = p_tenant and f.status = 'APROVADA' and (f.inicio = p_data + 1 or f.fim = p_data + 1)
  ), dest as (
    select a.*, a.servidor_id as dest_id from alvo a
    union
    select a.*, g.id from alvo a join public.dfp_servidores g on g.tenant_id = a.tenant_id and g.ativo and not g.sandbox and g.id <> a.servidor_id
      and ((g.role = 'coordenador' and g.coord = a.coord) or g.role = 'diretor')
  )
  select d.tipo, d.id, d.servidor_id, d.dest_id, (select s.nome from public.dfp_servidores s where s.id = d.dest_id),
         case when d.tipo = 'FERIAS_INICIO_D1' then format('Férias de %s começam amanhã (%s)', d.nome, to_char(d.inicio, 'DD/MM'))
              else format('Férias de %s terminam amanhã (%s) — retorno em %s', d.nome, to_char(d.fim, 'DD/MM'), to_char(d.fim + 1, 'DD/MM')) end,
         case when d.tipo = 'FERIAS_INICIO_D1' and d.dest_id <> d.servidor_id then 'Redistribua as demandas pendentes em Distribuição → Demandas por Fiscal (Transferir).'
              when d.tipo = 'FERIAS_INICIO_D1' then 'Boas férias! Suas demandas pendentes podem ser redistribuídas pela chefia.'
              else 'Planeje a retomada das demandas no retorno.' end,
         lower(d.tipo) || ':' || d.id || ':' || d.dest_id
    from dest d $$;

-- simulação (dry-run) para a direção/administração: o que seria enviado na data informada
create or replace function public.dfp_ferias_alertas_simular(p_data date default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor();
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if v_me.role not in ('diretor', 'admin', 'coordenador') then raise exception 'DFP: simulação restrita à chefia' using errcode = '42501'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('tipo', x.tipo, 'destinatario', x.destinatario, 'titulo', x.titulo,
      'ja_enviado', exists (select 1 from public.dfp_notificacoes n where n.chave_dedup = x.chave)))
    from app.ferias_alertas_previstos(v_me.tenant_id, coalesce(p_data, app.hoje(v_me.tenant_id))) x), '[]'::jsonb);
end $$;

-- geração real (cron / Edge Function, só service_role): todos os municípios com o módulo
create or replace function public.dfp_srv_ferias_alertas(p_data date default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare t record; x record; n int := 0;
begin
  for t in select d.id from public.dfp_tenants d where app.tem_modulo(d.id, 'escalas_ferias') loop
    for x in select * from app.ferias_alertas_previstos(t.id, coalesce(p_data, app.hoje(t.id))) loop
      if app.notificar(t.id, x.destinatario_id, x.tipo, x.pedido_id::text, x.chave, x.titulo, x.mensagem) then n := n + 1; end if;
    end loop;
  end loop;
  return jsonb_build_object('geradas', n, 'emails_pendentes', coalesce((select jsonb_agg(jsonb_build_object('id', nt.id, 'email', s.email, 'nome', s.nome,
      'titulo', nt.titulo, 'mensagem', nt.mensagem, 'tipo', nt.tipo, 'tenant_id', nt.tenant_id)) from public.dfp_notificacoes nt
      join public.dfp_servidores s on s.id = nt.servidor_id where nt.email_status = 'PENDENTE' and nt.tipo <> 'CI_APROVADA' and nt.criado_em > now() - interval '3 days'), '[]'::jsonb));
end $$;

create or replace function public.dfp_srv_notificacao_email(p_id uuid, p_status text) returns void
language sql security definer set search_path = ''
as $$ update public.dfp_notificacoes set email_status = p_status, email_em = now() where id = p_id and p_status in ('ENVIADO', 'SIMULADO', 'FALHA', 'NAO_APLICA') $$;

-- dados da CI para a Edge Function (PDF + e-mail) e registro do PDF gerado
create or replace function public.dfp_srv_ferias_ci(p_id uuid) returns jsonb
language sql stable security definer set search_path = ''
as $$ select jsonb_build_object('id', f.id, 'tenant_id', f.tenant_id, 'status', f.status, 'ci_numero', f.ci_numero, 'ci_texto', f.ci_texto,
    'ci_codigo', f.ci_codigo, 'inicio', f.inicio, 'fim', f.fim, 'ci_pdf_path', f.ci_pdf_path,
    'solicitante', jsonb_build_object('id', s.id, 'nome', s.nome, 'matricula', s.matricula, 'cargo', s.role, 'coord', s.coord, 'email', s.email,
                                      'hash', f.ci_hash_solicitante, 'em', f.ci_assinado_solicitante_em),
    'aprovador', jsonb_build_object('id', a.id, 'nome', a.nome, 'matricula', a.matricula, 'cargo', a.role, 'hash', f.ci_hash_aprovador, 'em', f.ci_assinado_aprovador_em),
    'quebra', f.quebra_justificativa,
    'municipio', jsonb_build_object('nome', t.nome_municipio, 'orgao', t.sigla_orgao, 'identidade', t.identidade, 'validacao', t.validation_base_url, 'demonstracao', t.demonstracao),
    'notificacao_id', (select n.id from public.dfp_notificacoes n where n.chave_dedup = 'ci_aprov:' || f.id))
  from public.dfp_ferias f join public.dfp_servidores s on s.id = f.servidor_id left join public.dfp_servidores a on a.id = f.aprovador_id
  join public.dfp_tenants t on t.id = f.tenant_id where f.id = p_id $$;

create or replace function public.dfp_srv_ferias_ci_pdf(p_id uuid, p_path text, p_sha256 text) returns void
language sql security definer set search_path = ''
as $$ update public.dfp_ferias set ci_pdf_path = p_path, ci_pdf_sha256 = lower(p_sha256)
       where id = p_id and status = 'APROVADA' and ci_pdf_path is null and p_sha256 ~* '^[0-9a-f]{64}$' $$;

-- 11. Permissões e travas -------------------------------------------------------------------------------------
do $$
declare f text;
begin
  foreach f in array array['app.notificar(text, text, text, text, text, text, text)', 'app.ferias_aprovadores(text, text)', 'app.ferias_limite(text, text)',
      'app.ferias_ocupacao(text, text, date, date, uuid)', 'app.ferias_bloqueio(text, text, date, date)', 'app.ferias_alertas_previstos(text, date)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
  foreach f in array array['public.dfp_ferias_solicitar(date, date)', 'public.dfp_ferias_decidir(uuid, boolean, text, text)', 'public.dfp_ferias_cancelar(uuid)',
      'public.dfp_ferias_bloquear(date, date, text, text)', 'public.dfp_ferias_desbloquear(uuid)', 'public.dfp_ferias_definir_limite(text, integer, integer)',
      'public.dfp_ferias_calendario(date, date, text)', 'public.dfp_notificacoes_minhas()', 'public.dfp_notificacoes_marcar_lidas()',
      'public.dfp_ferias_alertas_simular(date)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
  foreach f in array array['public.dfp_srv_ferias_alertas(date)', 'public.dfp_srv_notificacao_email(uuid, text)', 'public.dfp_srv_ferias_ci(uuid)',
      'public.dfp_srv_ferias_ci_pdf(uuid, text, text)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
select app.instalar_trava_sandbox();

notify pgrst, 'reload schema';
