-- =====================================================================
-- DFP Campo — FASE 4: "Demandas por Fiscal" e Painel do Gestor (módulo painel_gestor). Idempotente.
--   • Consultas no servidor (1 chamada por tela): pendentes/resolvidas/todas/revistorias vencidas/em validação,
--     1ª vistoria x revistoria, envelhecimento com semáforo SLA, carga ponderada, status operacional.
--   • Rebalanceamento em lote com motivo auditado.
--   • Indicadores: lead time fatiado, retrabalho (devolução), desfechos e radar de endereços crônicos.
--   • Férias ficam no módulo escalas_ferias (tabela própria, bloqueada sem o módulo): o núcleo não tem RH.
-- =====================================================================

-- 1. Utilitários imutáveis (colunas geradas e índices) ---------------------------------------------------
create or replace function app.num_seguro(p text) returns double precision
language sql immutable set search_path = ''
as $$ select case when p ~ '^\s*-?\d{1,3}(\.\d+)?\s*$' then p::double precision end $$;

create or replace function app.endereco_norm(p text) returns text
language sql immutable set search_path = ''
as $$ select nullif(trim(regexp_replace(regexp_replace(lower(translate(coalesce(p, ''),
  'ÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇáàâãäéèêëíìîïóòôõöúùûüç', 'AAAAAEEEEIIIIOOOOOUUUUCaaaaaeeeeiiiiooooouuuuc')),
  '[^a-z0-9 ]', ' ', 'g'), '\s+', ' ', 'g')), '') $$;

-- distância em metros (haversine) — sem depender de PostGIS
create or replace function app.distancia_m(lat1 double precision, lng1 double precision, lat2 double precision, lng2 double precision)
returns double precision language sql immutable set search_path = ''
as $$ select 6371000 * 2 * asin(sqrt(power(sin(radians(lat2 - lat1) / 2), 2)
                                   + cos(radians(lat1)) * cos(radians(lat2)) * power(sin(radians(lng2 - lng1) / 2), 2))) $$;

-- 2. Novas colunas da demanda --------------------------------------------------------------------------
alter table public.dfp_demandas add column if not exists tipo_vistoria text not null default 'PRIMEIRA';
alter table public.dfp_demandas add column if not exists complexidade text not null default 'Baixa';
alter table public.dfp_demandas add column if not exists origem_critica text;
alter table public.dfp_demandas add column if not exists fiscalizacao_tipo_key text not null default 'posturas';
alter table public.dfp_demandas add column if not exists distribuida_em timestamptz;
alter table public.dfp_demandas add column if not exists campo_inicio_em timestamptz;
alter table public.dfp_demandas add column if not exists concluida_em timestamptz;
alter table public.dfp_demandas add column if not exists devolucoes integer not null default 0;
alter table public.dfp_demandas add column if not exists lat double precision generated always as (app.num_seguro(payload->>'lat')) stored;
alter table public.dfp_demandas add column if not exists lng double precision generated always as (app.num_seguro(payload->>'lng')) stored;
alter table public.dfp_demandas add column if not exists endereco_norm text generated always as (app.endereco_norm(payload->>'endereco')) stored;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'dfp_demandas_fase4_chk') then
    alter table public.dfp_demandas add constraint dfp_demandas_fase4_chk check (
      tipo_vistoria in ('PRIMEIRA', 'REVISTORIA') and complexidade in ('Baixa', 'Média', 'Alta')
      and (origem_critica is null or origem_critica in ('MP', 'Ouvidoria', 'Defensoria')));
  end if;
end $$;

-- índices das consultas do painel (por município + situação, radar por CNPJ, endereço e coordenadas)
create index if not exists dfp_demandas_painel_idx on public.dfp_demandas (tenant_id, status, fiscal_id);
create index if not exists dfp_demandas_criacao_idx on public.dfp_demandas (tenant_id, created_at);
create index if not exists dfp_demandas_cnpj_idx on public.dfp_demandas (tenant_id, cnpj) where cnpj <> '';
create index if not exists dfp_demandas_endereco_idx on public.dfp_demandas (tenant_id, endereco_norm) where endereco_norm is not null;
create index if not exists dfp_demandas_geo_idx on public.dfp_demandas (tenant_id, lat, lng) where lat is not null;
create index if not exists dfp_revistorias_demanda_idx on public.dfp_revistorias (demanda_id);

-- carga inicial das colunas (sem disparar os gatilhos de versão/auditoria)
alter table public.dfp_demandas disable trigger user;
update public.dfp_demandas set
  tipo_vistoria = case when payload->>'tipoAcao' ilike 'retorno%' or payload->>'tipoAcao' ilike 'revistoria%' then 'REVISTORIA' else 'PRIMEIRA' end,
  complexidade = case payload->>'complexidade' when 'Alta' then 'Alta' when 'Média' then 'Média' when 'Media' then 'Média' else 'Baixa' end,
  origem_critica = case when payload->>'origemCritica' in ('MP', 'Ouvidoria', 'Defensoria') then payload->>'origemCritica' end,
  fiscalizacao_tipo_key = coalesce(nullif(payload->>'fiscalizacao', ''), 'posturas'),
  distribuida_em = coalesce(distribuida_em, case when coalesce(fiscal_id, '') <> '' then created_at end),
  campo_inicio_em = coalesce(campo_inicio_em, case when status in ('Em atendimento', 'Concluída') then created_at end),
  concluida_em = coalesce(concluida_em, case when status = 'Concluída' then coalesce(validacao_em, updated_at) end)
 where distribuida_em is null and campo_inicio_em is null and concluida_em is null;
alter table public.dfp_demandas enable trigger user;

-- 3. Gatilho: marcos do fluxo (lead time), retrabalho e campos de triagem (só a chefia altera) -------------
create or replace function app.demandas_fase4() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_p jsonb := coalesce(new.payload, '{}'::jsonb); v_fiscal boolean := coalesce(app.papel_atual(), '') = 'fiscal';
begin
  new.tipo_vistoria := case when v_p->>'tipoAcao' ilike 'retorno%' or v_p->>'tipoAcao' ilike 'revistoria%' then 'REVISTORIA' else 'PRIMEIRA' end;
  if tg_op = 'UPDATE' and v_fiscal then
    new.complexidade := old.complexidade; new.origem_critica := old.origem_critica; new.fiscalizacao_tipo_key := old.fiscalizacao_tipo_key;
  else
    new.complexidade := case v_p->>'complexidade' when 'Alta' then 'Alta' when 'Média' then 'Média' when 'Media' then 'Média' when 'Baixa' then 'Baixa'
                          else coalesce(case when tg_op = 'UPDATE' then old.complexidade end, 'Baixa') end;
    new.origem_critica := case when v_p->>'origemCritica' in ('MP', 'Ouvidoria', 'Defensoria') then v_p->>'origemCritica'
                            when v_p ? 'origemCritica' then null
                            when tg_op = 'UPDATE' then old.origem_critica end;
    new.fiscalizacao_tipo_key := coalesce(nullif(v_p->>'fiscalizacao', ''), case when tg_op = 'UPDATE' then old.fiscalizacao_tipo_key end, 'posturas');
  end if;
  if tg_op = 'INSERT' then
    new.distribuida_em := case when coalesce(new.fiscal_id, '') <> '' then now() end;
    new.campo_inicio_em := case when new.status in ('Em atendimento', 'Concluída') then now() end;
    new.concluida_em := case when new.status = 'Concluída' then now() end;
    new.devolucoes := 0;
  else
    new.distribuida_em := coalesce(old.distribuida_em, case when coalesce(new.fiscal_id, '') <> '' then now() end);
    new.campo_inicio_em := coalesce(old.campo_inicio_em, case when new.status in ('Em atendimento', 'Concluída') then now() end);
    new.concluida_em := case when new.status = 'Concluída' then coalesce(old.concluida_em, now()) end;
    new.devolucoes := old.devolucoes + case when new.validacao_status = 'Não Validada' and old.validacao_status is distinct from 'Não Validada' then 1 else 0 end;
  end if;
  return new;
end $$;
drop trigger if exists dfp_demandas_fase4 on public.dfp_demandas;
create trigger dfp_demandas_fase4 before insert or update on public.dfp_demandas
  for each row execute function app.demandas_fase4();

-- 4. Status operacional (núcleo) e férias (módulo escalas_ferias) ----------------------------------------
create table if not exists public.dfp_disponibilidade (
  servidor_id text primary key references public.dfp_servidores(id),
  tenant_id text not null references public.dfp_tenants(id),
  status text not null check (status in ('EM_CAMPO', 'ATENDIMENTO', 'INDISPONIVEL')),
  ate date,
  observacao text not null default '' check (length(observacao) <= 200),
  atualizado_por text,
  atualizado_em timestamptz not null default now()
);
alter table public.dfp_disponibilidade enable row level security;
revoke all on public.dfp_disponibilidade from anon, authenticated;
grant select on public.dfp_disponibilidade to authenticated;
drop policy if exists dfp_disponibilidade_ler on public.dfp_disponibilidade;
create policy dfp_disponibilidade_ler on public.dfp_disponibilidade for select to authenticated using (
  tenant_id = (select app.tenant_atual()) and ((select app.eh_chefia()) or servidor_id = (select app.servidor_id_atual())));
drop policy if exists dfp_disponibilidade_sandbox on public.dfp_disponibilidade;
create policy dfp_disponibilidade_sandbox on public.dfp_disponibilidade as restrictive for select to authenticated using (not (select public.is_sandbox_user()));

create table if not exists public.dfp_ferias (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  servidor_id text not null references public.dfp_servidores(id),
  inicio date not null,
  fim date not null,
  cancelada boolean not null default false,
  criado_por text,
  criado_em timestamptz not null default now(),
  check (fim >= inicio and fim - inicio <= 60)
);
create index if not exists dfp_ferias_idx on public.dfp_ferias (tenant_id, servidor_id, inicio);
alter table public.dfp_ferias enable row level security;
revoke all on public.dfp_ferias from anon, authenticated;
grant select on public.dfp_ferias to authenticated;
drop policy if exists dfp_ferias_ler on public.dfp_ferias;
create policy dfp_ferias_ler on public.dfp_ferias for select to authenticated using (
  tenant_id = (select app.tenant_atual()) and ((select app.eh_chefia()) or servidor_id = (select app.servidor_id_atual())));
drop policy if exists dfp_ferias_modulo on public.dfp_ferias;
create policy dfp_ferias_modulo on public.dfp_ferias as restrictive for all to authenticated
  using ((select public.current_tenant_has_feature('escalas_ferias'))) with check ((select public.current_tenant_has_feature('escalas_ferias')));
drop policy if exists dfp_ferias_sandbox on public.dfp_ferias;
create policy dfp_ferias_sandbox on public.dfp_ferias as restrictive for select to authenticated using (not (select public.is_sandbox_user()));

create or replace function app.tem_modulo(p_tenant text, p_modulo text) returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce((app.modulo_efetivo(app.tenant_comercial_de(p_tenant), p_modulo)->>'enabled')::boolean, false) $$;

-- Em Férias / Férias a Terminar (≤ 2 dias) / Férias a Iniciar (≤ 7 dias) só com o módulo; depois o status manual
-- (Em Campo, Atendimento, Indisponível, com validade opcional); sem nada: Em Campo.
create or replace function app.status_operacional(p_servidor text, p_tenant text, p_hoje date, p_ferias boolean)
returns text language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select case when f.fim - p_hoje <= 2 then 'Férias a Terminar' else 'Em Férias' end from public.dfp_ferias f
      where p_ferias and f.servidor_id = p_servidor and not f.cancelada and p_hoje between f.inicio and f.fim limit 1),
    (select 'Férias a Iniciar' from public.dfp_ferias f
      where p_ferias and f.servidor_id = p_servidor and not f.cancelada and f.inicio between p_hoje + 1 and p_hoje + 7 limit 1),
    (select case d.status when 'EM_CAMPO' then 'Em Campo' when 'ATENDIMENTO' then 'Atendimento' else 'Indisponível' end
       from public.dfp_disponibilidade d where d.servidor_id = p_servidor and d.tenant_id = p_tenant and (d.ate is null or d.ate >= p_hoje)),
    'Em Campo') $$;

-- 5. Desfecho da demanda (documentos emitidos > desfecho informado > marcações da ficha) ---------------------
create or replace function app.desfecho_demanda(p_id text, p_payload jsonb) returns text
language sql stable security definer set search_path = ''
as $$ select coalesce(
    case when p_payload->>'desfecho' in ('Regularizado', 'Improcedente') then p_payload->>'desfecho' end,
    (select case max(case d.tipo when 'AUTO DE INFRAÇÃO' then 4 when 'INTIMAÇÃO' then 3 when 'NOTIFICAÇÃO' then 2 when 'TERMO DE ORIENTAÇÃO' then 1 end)
              when 4 then 'Autuado' when 3 then 'Intimado' when 2 then 'Notificado' when 1 then 'Orientado' end
       from public.dfp_documentos d where d.demanda_id = p_id and d.status_doc not in ('CANCELADO', 'RASCUNHO')),
    case when (p_payload->>'autuado') = 'true' then 'Autuado' when (p_payload->>'intimado') = 'true' then 'Intimado'
         when (p_payload->>'notificado') = 'true' then 'Notificado' end) $$;

-- 6. Escopo e filtros comuns do painel --------------------------------------------------------------------
create or replace function app.painel_exigir() returns public.dfp_servidores
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor();
begin
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: painel restrito à chefia' using errcode = '42501'; end if;
  if not app.tem_modulo(v_me.tenant_id, 'painel_gestor') then
    raise exception 'DFP: Painel do Gestor não incluído no plano do município' using errcode = '42501';
  end if;
  return v_me;
end $$;

-- demandas visíveis ao gestor + filtros (fiscalização, período, bairro, origem, prioridade, coordenação)
create or replace function app.painel_demandas(p_me public.dfp_servidores, p jsonb)
returns setof public.dfp_demandas language sql stable security definer set search_path = ''
as $$
  select d.* from public.dfp_demandas d
   where d.tenant_id = p_me.tenant_id
     and (p_me.role in ('diretor', 'admin') or d.coordenacao = p_me.coord or d.criado_por = p_me.id)
     and (coalesce(p->>'fiscalizacao', '') = '' or d.fiscalizacao_tipo_key = p->>'fiscalizacao')
     and (coalesce(p->>'coordenacao', '') = '' or d.coordenacao = p->>'coordenacao')
     and (coalesce(p->>'bairro', '') = '' or d.bairro = p->>'bairro')
     and (coalesce(p->>'origem', '') = '' or d.payload->>'canal' = p->>'origem')
     and (coalesce(p->>'prioridade', '') = '' or d.payload->>'prioridade' = p->>'prioridade')
     and (app.data_valida(p->>'de') is null or d.created_at >= app.data_valida(p->>'de'))
     and (app.data_valida(p->>'ate') is null or d.created_at < app.data_valida(p->>'ate') + 1) $$;

-- 7. Tela "Demandas por Fiscal" ---------------------------------------------------------------------------
create or replace function public.dfp_painel_fiscais(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_me public.dfp_servidores := app.painel_exigir();
  v_hoje date := app.hoje(v_me.tenant_id);
  v_sit text := coalesce(nullif(p->>'situacao', ''), 'pendentes');
  v_ferias boolean := app.tem_modulo(v_me.tenant_id, 'escalas_ferias');
  v_out jsonb;
begin
  if v_sit not in ('pendentes', 'resolvidas', 'todas', 'revistorias_vencidas', 'em_validacao') then
    raise exception 'DFP: situação inválida' using errcode = '22023';
  end if;
  with base as (
    select d.*, coalesce(nullif(d.fiscal_id, ''), '') as fid,
           (v_hoje - d.created_at::date) as idade,
           exists (select 1 from public.dfp_revistorias r where r.demanda_id = d.id and r.status = 'PENDENTE' and r.previsto_para < v_hoje)
             or (d.tipo_vistoria = 'REVISTORIA' and d.status in ('Cadastrada', 'Em atendimento') and d.prazo_limite < v_hoje) as rev_vencida
      from app.painel_demandas(v_me, p) d
  ), cls as (
    select b.*,
           b.status in ('Cadastrada', 'Em atendimento') as pendente,
           b.status = 'Concluída' and b.validacao_status = 'Validada' as resolvida,
           b.status = 'Concluída' and b.validacao_status <> 'Validada' as em_validacao,
           case when b.idade > 15 or b.origem_critica is not null or (b.prazo_limite is not null and b.prazo_limite <= v_hoje + 2) then 'vermelho'
                when b.idade >= 6 then 'ambar' else 'verde' end as semaforo,
           case b.complexidade when 'Alta' then 3 when 'Média' then 2 else 1 end as peso
      from base b
  ), sel as (
    select c.* from cls c
     where case v_sit when 'pendentes' then c.pendente when 'resolvidas' then c.resolvida when 'em_validacao' then c.em_validacao
                      when 'revistorias_vencidas' then c.rev_vencida else true end
  ), lim as (
    -- só as 500 mais urgentes vão para a lista (e só elas passam pelo radar)
    select * from sel order by case semaforo when 'vermelho' then 0 when 'ambar' then 1 else 2 end, idade desc, id limit 500
  ), radar as (
    -- reincidência em 12 meses: 3 buscas por índice (CNPJ, endereço normalizado, caixa de ~30 m + haversine)
    select l.id, count(distinct u.oid) as n, bool_or(u.m = 'CNPJ') as por_cnpj, bool_or(u.m = 'endereço') as por_endereco
      from lim l
      left join lateral (
        select o.id as oid, 'CNPJ' as m from public.dfp_demandas o
         where length(l.cnpj) >= 11 and o.tenant_id = l.tenant_id and o.cnpj = l.cnpj and o.cnpj <> '' and o.id <> l.id and o.created_at >= now() - interval '12 months'
        union all
        select o.id, 'endereço' from public.dfp_demandas o
         where l.endereco_norm is not null and o.tenant_id = l.tenant_id and o.endereco_norm = l.endereco_norm and o.id <> l.id
           and o.created_at >= now() - interval '12 months'
        union all
        select o.id, 'raio' from public.dfp_demandas o
         where l.lat is not null and o.tenant_id = l.tenant_id and o.lat between l.lat - 0.0003 and l.lat + 0.0003
           and o.lng between l.lng - 0.0004 and l.lng + 0.0004 and o.id <> l.id and o.created_at >= now() - interval '12 months'
           and app.distancia_m(l.lat, l.lng, o.lat, o.lng) <= 30) u on true
     group by l.id
  ), fiscais as (
    select s.id, s.nome, s.coord, s.matricula from public.dfp_servidores s
     where s.tenant_id = v_me.tenant_id and s.ativo and not s.sandbox and s.role = 'fiscal'
       and (v_me.role in ('diretor', 'admin') or s.coord = v_me.coord)
  )
  select jsonb_build_object(
    'hoje', v_hoje, 'situacao', v_sit, 'modulo_ferias', v_ferias,
    'totais', (select jsonb_build_object('pendentes', count(*) filter (where pendente), 'resolvidas', count(*) filter (where resolvida),
                 'em_validacao', count(*) filter (where em_validacao), 'revistorias_vencidas', count(*) filter (where rev_vencida),
                 'todas', count(*)) from cls),
    'fiscais', coalesce((select jsonb_agg(x order by (x->>'carga')::int desc, x->>'nome') from (
        select jsonb_build_object('servidor_id', f.id, 'nome', f.nome, 'coord', f.coord, 'matricula', f.matricula,
          'status_operacional', app.status_operacional(f.id, v_me.tenant_id, v_hoje, v_ferias),
          'total', count(s.id), 'novas', count(s.id) filter (where s.tipo_vistoria = 'PRIMEIRA'),
          'revistorias', count(s.id) filter (where s.tipo_vistoria = 'REVISTORIA'),
          'verde', count(s.id) filter (where s.semaforo = 'verde'), 'ambar', count(s.id) filter (where s.semaforo = 'ambar'),
          'vermelho', count(s.id) filter (where s.semaforo = 'vermelho'), 'carga', coalesce(sum(s.peso), 0),
          'revistorias_vencidas', (select count(*) from public.dfp_revistorias r where r.fiscal_id = f.id and r.status = 'PENDENTE' and r.previsto_para < v_hoje)) x
          from fiscais f left join sel s on s.fid = f.id group by f.id, f.nome, f.coord, f.matricula) y), '[]'::jsonb),
    'fila_geral', (select jsonb_build_object('total', count(*), 'vermelho', count(*) filter (where semaforo = 'vermelho'), 'carga', coalesce(sum(peso), 0))
                     from sel where fid = '' or fid not in (select id from fiscais)),
    'demandas', coalesce((select jsonb_agg(jsonb_build_object(
        'id', s.id, 'fiscal_id', s.fid, 'referencia', s.referencia_sei, 'razao', s.razao_social, 'bairro', s.bairro, 'status', s.status,
        'validacao', s.validacao_status, 'tipo_vistoria', s.tipo_vistoria, 'idade_dias', s.idade, 'semaforo', s.semaforo,
        'complexidade', s.complexidade, 'origem_critica', s.origem_critica, 'prioridade', s.payload->>'prioridade',
        'canal', s.payload->>'canal', 'prazo_limite', s.prazo_limite, 'revistoria_vencida', s.rev_vencida,
        'radar', case when r.n > 0 then jsonb_build_object('ocorrencias', r.n,
                   'motivo', case when r.por_cnpj then 'CNPJ' when r.por_endereco then 'endereço' else 'raio de 30 m' end, 'cronico', r.n >= 2) end)
        order by case s.semaforo when 'vermelho' then 0 when 'ambar' then 1 else 2 end, s.idade desc, s.id)
        from lim s join radar r on r.id = s.id), '[]'::jsonb)
  ) into v_out;
  return v_out;
end $$;

-- 8. Indicadores de alta decisão --------------------------------------------------------------------------
create or replace function public.dfp_painel_indicadores(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_me public.dfp_servidores := app.painel_exigir();
  v_p jsonb := p;
begin
  if coalesce(p->>'de', '') = '' and coalesce(p->>'ate', '') = '' then
    v_p := p || jsonb_build_object('de', to_char(app.hoje(v_me.tenant_id) - 90, 'YYYY-MM-DD'));
  end if;
  return (
    with d as (select * from app.painel_demandas(v_me, v_p)),
    conc as (select d.*, app.desfecho_demanda(d.id, d.payload) as desfecho from d where d.status = 'Concluída'),
    cron as (
      select x.chave, x.tipo, x.n, x.razao, x.bairro from (
        select 'cnpj:' || o.cnpj as chave, 'CNPJ' as tipo, count(*) as n, max(o.razao_social) as razao, max(o.bairro) as bairro
          from public.dfp_demandas o where o.tenant_id = v_me.tenant_id and o.cnpj <> '' and length(o.cnpj) >= 11
           and o.created_at >= now() - interval '12 months' group by o.cnpj having count(*) >= 3
        union all
        select 'end:' || o.endereco_norm, 'endereço', count(*), max(o.razao_social), max(o.bairro)
          from public.dfp_demandas o where o.tenant_id = v_me.tenant_id and o.endereco_norm is not null
           and o.created_at >= now() - interval '12 months' group by o.endereco_norm having count(*) >= 3) x
      order by x.n desc limit 5)
    select jsonb_build_object(
      'periodo', jsonb_build_object('de', v_p->>'de', 'ate', v_p->>'ate'),
      'lead_time', jsonb_build_object(
        'triagem_dias', round(avg(extract(epoch from (distribuida_em - created_at)) / 86400)::numeric, 1),
        'campo_dias', round(avg(extract(epoch from (concluida_em - distribuida_em)) / 86400) filter (where concluida_em is not null)::numeric, 1),
        'validacao_dias', round(avg(extract(epoch from (validacao_em - concluida_em)) / 86400) filter (where validacao_status = 'Validada' and validacao_em >= concluida_em)::numeric, 1),
        'amostra', count(*) filter (where distribuida_em is not null)),
      'retrabalho', jsonb_build_object(
        'devolvidas', count(*) filter (where devolucoes > 0),
        'avaliadas', count(*) filter (where devolucoes > 0 or validacao_status = 'Validada'),
        'pct', round(100.0 * count(*) filter (where devolucoes > 0) / nullif(count(*) filter (where devolucoes > 0 or validacao_status = 'Validada'), 0), 1)),
      'desfechos', (select jsonb_build_object(
          'Notificado', count(*) filter (where desfecho = 'Notificado'), 'Orientado', count(*) filter (where desfecho = 'Orientado'),
          'Intimado', count(*) filter (where desfecho = 'Intimado'), 'Autuado', count(*) filter (where desfecho = 'Autuado'),
          'Regularizado', count(*) filter (where desfecho = 'Regularizado'), 'Improcedente', count(*) filter (where desfecho = 'Improcedente'),
          'Sem desfecho', count(*) filter (where desfecho is null)) from conc),
      'radar', coalesce((select jsonb_agg(jsonb_build_object('tipo', c.tipo, 'ocorrencias', c.n, 'razao', c.razao, 'bairro', c.bairro)) from cron c), '[]'::jsonb),
      'total', count(*))
    from d);
end $$;

-- 9. Rebalanceamento em lote (1 toque), com motivo auditado -------------------------------------------------
create or replace function public.dfp_rebalancear_demandas(p_ids text[], p_destino text, p_motivo text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_me public.dfp_servidores := app.painel_exigir();
  v_dest public.dfp_servidores; v_destino text := nullif(trim(coalesce(p_destino, '')), '');
  v_motivo text := trim(coalesce(p_motivo, '')); v_movidas text[] := '{}'; v_origens jsonb := '{}'::jsonb; r record;
begin
  if coalesce(array_length(p_ids, 1), 0) = 0 or array_length(p_ids, 1) > 500 then raise exception 'DFP: selecione de 1 a 500 demandas' using errcode = '22023'; end if;
  if length(v_motivo) < 5 then raise exception 'DFP: informe o motivo da transferência' using errcode = '22023'; end if;
  if v_destino is not null then
    select * into v_dest from public.dfp_servidores s where s.id = v_destino and s.tenant_id = v_me.tenant_id and s.ativo and not s.sandbox;
    if v_dest.id is null then raise exception 'DFP: fiscal de destino não encontrado ou inativo' using errcode = '22023'; end if;
    if v_me.role = 'coordenador' and v_dest.coord is distinct from v_me.coord then
      raise exception 'DFP: o coordenador só transfere para fiscais da própria coordenação' using errcode = '42501';
    end if;
  end if;
  for r in select d.id, d.fiscal_id from app.painel_demandas(v_me, '{}'::jsonb) d
            where d.id = any (p_ids) and d.status in ('Cadastrada', 'Em atendimento')
              and coalesce(d.fiscal_id, '') is distinct from coalesce(v_destino, '') loop
    update public.dfp_demandas set
      fiscal_id = coalesce(v_destino, ''), fiscal_email = coalesce(v_dest.email, ''),
      coordenacao = coalesce(v_dest.coord, coordenacao),
      payload = payload || jsonb_build_object('fiscalId', coalesce(v_destino, ''), 'coord', coalesce(v_dest.coord, payload->>'coord'),
                                              'rebalanceamento', jsonb_build_object('motivo', left(v_motivo, 300), 'de', r.fiscal_id, 'em', now(), 'por', v_me.id))
     where id = r.id;
    v_movidas := v_movidas || r.id;
    v_origens := v_origens || jsonb_build_object(r.id, coalesce(r.fiscal_id, ''));
  end loop;
  perform app.auditar('DEMANDAS_REBALANCEADAS', 'lote', left(array_to_string(v_movidas, ','), 200),
    jsonb_build_object('destino', coalesce(v_destino, 'FILA_GERAL'), 'motivo', left(v_motivo, 300), 'origens', v_origens,
                       'quantidade', coalesce(array_length(v_movidas, 1), 0)), v_me.tenant_id);
  return jsonb_build_object('movidas', coalesce(array_length(v_movidas, 1), 0), 'ignoradas', array_length(p_ids, 1) - coalesce(array_length(v_movidas, 1), 0),
                            'destino', coalesce(v_dest.nome, 'Fila geral'));
end $$;

-- 10. Status operacional e férias --------------------------------------------------------------------------
create or replace function public.dfp_definir_disponibilidade(p_servidor text, p_status text, p_ate date default null, p_obs text default '')
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_alvo public.dfp_servidores;
begin
  select * into v_alvo from public.dfp_servidores s where s.id = p_servidor and s.tenant_id = v_me.tenant_id and s.ativo;
  if v_alvo.id is null then raise exception 'DFP: servidor não encontrado' using errcode = '22023'; end if;
  if v_alvo.id <> v_me.id and not (v_me.role in ('diretor', 'admin') or (v_me.role = 'coordenador' and v_alvo.coord = v_me.coord)) then
    raise exception 'DFP: sem permissão para alterar a disponibilidade deste servidor' using errcode = '42501';
  end if;
  if coalesce(p_status, '') = '' then
    delete from public.dfp_disponibilidade where servidor_id = v_alvo.id;
  else
    if p_status not in ('EM_CAMPO', 'ATENDIMENTO', 'INDISPONIVEL') then raise exception 'DFP: status inválido' using errcode = '22023'; end if;
    if p_ate is not null and p_ate < app.hoje(v_me.tenant_id) then raise exception 'DFP: data final no passado' using errcode = '22023'; end if;
    insert into public.dfp_disponibilidade (servidor_id, tenant_id, status, ate, observacao, atualizado_por, atualizado_em)
    values (v_alvo.id, v_me.tenant_id, p_status, p_ate, left(coalesce(p_obs, ''), 200), v_me.id, now())
    on conflict (servidor_id) do update set status = excluded.status, ate = excluded.ate, observacao = excluded.observacao,
                                            atualizado_por = excluded.atualizado_por, atualizado_em = now();
  end if;
  perform app.auditar('DISPONIBILIDADE_ALTERADA', 'servidor', v_alvo.id, jsonb_build_object('status', coalesce(p_status, 'AUTOMATICO'), 'ate', p_ate), v_me.tenant_id);
  return jsonb_build_object('status', app.status_operacional(v_alvo.id, v_me.tenant_id, app.hoje(v_me.tenant_id), app.tem_modulo(v_me.tenant_id, 'escalas_ferias')));
end $$;

create or replace function public.dfp_ferias_registrar(p_servidor text, p_inicio date, p_fim date) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_alvo public.dfp_servidores; v_id uuid;
begin
  if not app.tem_modulo(v_me.tenant_id, 'escalas_ferias') then raise exception 'DFP: módulo Escalas e Férias não incluído no plano' using errcode = '42501'; end if;
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: registro de férias é atribuição da chefia' using errcode = '42501'; end if;
  select * into v_alvo from public.dfp_servidores s where s.id = p_servidor and s.tenant_id = v_me.tenant_id and s.ativo;
  if v_alvo.id is null or (v_me.role = 'coordenador' and v_alvo.coord is distinct from v_me.coord) then raise exception 'DFP: servidor fora da sua equipe' using errcode = '42501'; end if;
  if p_inicio is null or p_fim is null or p_fim < p_inicio or p_fim - p_inicio > 60 then raise exception 'DFP: período inválido (até 60 dias)' using errcode = '22023'; end if;
  insert into public.dfp_ferias (tenant_id, servidor_id, inicio, fim, criado_por) values (v_me.tenant_id, v_alvo.id, p_inicio, p_fim, v_me.id) returning id into v_id;
  perform app.auditar('FERIAS_REGISTRADAS', 'servidor', v_alvo.id, jsonb_build_object('inicio', p_inicio, 'fim', p_fim), v_me.tenant_id);
  return jsonb_build_object('id', v_id);
end $$;

-- 11. Permissões e travas -------------------------------------------------------------------------------
revoke all on function app.demandas_fase4() from public, anon, authenticated;
revoke all on function app.status_operacional(text, text, date, boolean) from public, anon, authenticated;
revoke all on function app.desfecho_demanda(text, jsonb) from public, anon, authenticated;
revoke all on function app.painel_exigir() from public, anon, authenticated;
revoke all on function app.painel_demandas(public.dfp_servidores, jsonb) from public, anon, authenticated;
revoke all on function app.tem_modulo(text, text) from public, anon, authenticated;
do $$
declare f text;
begin
  foreach f in array array['public.dfp_painel_fiscais(jsonb)', 'public.dfp_painel_indicadores(jsonb)',
                           'public.dfp_rebalancear_demandas(text[], text, text)', 'public.dfp_definir_disponibilidade(text, text, date, text)',
                           'public.dfp_ferias_registrar(text, date, date)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
end $$;
select app.instalar_trava_sandbox();

notify pgrst, 'reload schema';
