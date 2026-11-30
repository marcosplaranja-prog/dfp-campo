-- =====================================================================
-- DFP Campo — FASE 5: módulos estratégicos, cada um protegido pela sua feature_key (RLS restritiva + RPC
-- que confere o módulo no servidor). Idempotente.
--   1. dossie_reincidencia       cadastro único do alvo, linha do tempo e alertas (reincidência, intimação vencida)
--   2. ciencia_revistoria        comprovação formal de ciência, prazo contado da ciência, extrato para edital (DO)
--   3. portal_autorregularizacao token/QR no documento, página pública, fila de vistoria remota
--   4. apreensao_deposito        inventário, lacres, depósito e termos com hash SHA-256 encadeado
--   5. contencioso               defesas/recursos, suspensão de exigibilidade, prescrição intercorrente, lançamento
--   6. roteirizacao_campanhas    campanhas preventivas em lote (rota e "perto de mim" ficam no aparelho)
--   7. multi_fiscalizacoes       contexto por fiscalização (tela) — o banco já exige o módulo (Fase 1)
-- =====================================================================

-- utilitário: o módulo do município da sessão (com mensagem clara) -----------------------------------------
create or replace function app.exigir_modulo(p_tenant text, p_modulo text, p_nome text) returns void
language plpgsql stable security definer set search_path = ''
as $$ begin
  if not app.tem_modulo(p_tenant, p_modulo) then
    raise exception 'DFP: módulo "%" não incluído no plano do município', p_nome using errcode = '42501';
  end if;
end $$;

-- política padrão dos módulos: lê só no próprio município, com o módulo ligado e fora do sandbox
create or replace function app.politicas_modulo(p_tabela text, p_modulo text, p_ler text) returns void
language plpgsql security definer set search_path = ''
as $$ begin
  execute format('alter table public.%I enable row level security', p_tabela);
  execute format('revoke all on public.%I from anon, authenticated', p_tabela);
  execute format('grant select on public.%I to authenticated', p_tabela);
  execute format('drop policy if exists %I on public.%I', p_tabela || '_ler', p_tabela);
  execute format('create policy %I on public.%I for select to authenticated using (tenant_id = (select app.tenant_atual()) and (%s))', p_tabela || '_ler', p_tabela, p_ler);
  execute format('drop policy if exists %I on public.%I', p_tabela || '_modulo', p_tabela);
  execute format('create policy %I on public.%I as restrictive for all to authenticated using ((select public.current_tenant_has_feature(%L))) with check ((select public.current_tenant_has_feature(%L)))',
                 p_tabela || '_modulo', p_tabela, p_modulo, p_modulo);
  execute format('drop policy if exists %I on public.%I', p_tabela || '_sandbox', p_tabela);
  execute format('create policy %I on public.%I as restrictive for select to authenticated using (not (select public.is_sandbox_user()))', p_tabela || '_sandbox', p_tabela);
end $$;
revoke all on function app.politicas_modulo(text, text, text) from public, anon, authenticated;

-- =====================================================================
-- 1. DOSSIÊ DO ALVO & REINCIDÊNCIA (dossie_reincidencia)
-- =====================================================================
create table if not exists public.dfp_alvos (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  documento text not null default '',       -- CPF/CNPJ (só letras e dígitos)
  inscricao text not null default '',
  razao text not null default '',
  endereco_norm text,
  lat double precision,
  lng double precision,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
create unique index if not exists dfp_alvos_documento_uq on public.dfp_alvos (tenant_id, documento) where documento <> '';
create index if not exists dfp_alvos_inscricao_idx on public.dfp_alvos (tenant_id, inscricao) where inscricao <> '';
create index if not exists dfp_alvos_endereco_idx on public.dfp_alvos (tenant_id, endereco_norm) where endereco_norm is not null;
select app.politicas_modulo('dfp_alvos', 'dossie_reincidencia', 'true');

alter table public.dfp_demandas add column if not exists alvo_id uuid references public.dfp_alvos(id);
alter table public.dfp_documentos add column if not exists alvo_id uuid references public.dfp_alvos(id);
create index if not exists dfp_demandas_alvo_idx on public.dfp_demandas (alvo_id);
create index if not exists dfp_documentos_alvo_idx on public.dfp_documentos (alvo_id);

-- resolve (ou cria) o alvo: CNPJ/CPF > inscrição > endereço normalizado
create or replace function app.alvo_resolver(p_tenant text, p_doc text, p_insc text, p_razao text, p_end text,
                                             p_lat double precision, p_lng double precision) returns uuid
language plpgsql security definer set search_path = ''
as $$
declare v_doc text := upper(regexp_replace(coalesce(p_doc, ''), '[^0-9A-Za-z]', '', 'g'));
        v_insc text := regexp_replace(coalesce(p_insc, ''), '[^0-9A-Za-z]', '', 'g');
        v_end text := app.endereco_norm(p_end); v_id uuid;
begin
  if length(v_doc) < 11 then v_doc := ''; end if;
  if length(v_insc) < 4 then v_insc := ''; end if;
  if v_doc = '' and v_insc = '' and v_end is null then return null; end if;
  if v_doc <> '' then select a.id into v_id from public.dfp_alvos a where a.tenant_id = p_tenant and a.documento = v_doc; end if;
  if v_id is null and v_insc <> '' then select a.id into v_id from public.dfp_alvos a where a.tenant_id = p_tenant and a.inscricao = v_insc order by a.criado_em limit 1; end if;
  if v_id is null and v_doc = '' and v_end is not null then
    select a.id into v_id from public.dfp_alvos a where a.tenant_id = p_tenant and a.endereco_norm = v_end and a.documento = '' order by a.criado_em limit 1;
  end if;
  if v_id is null then
    insert into public.dfp_alvos (tenant_id, documento, inscricao, razao, endereco_norm, lat, lng)
    values (p_tenant, v_doc, v_insc, left(coalesce(p_razao, ''), 250), v_end, p_lat, p_lng)
    on conflict (tenant_id, documento) where documento <> '' do update set atualizado_em = now()
    returning id into v_id;
  else
    update public.dfp_alvos set razao = coalesce(nullif(left(coalesce(p_razao, ''), 250), ''), razao),
           inscricao = case when inscricao = '' then v_insc else inscricao end,
           endereco_norm = coalesce(endereco_norm, v_end), lat = coalesce(lat, p_lat), lng = coalesce(lng, p_lng), atualizado_em = now()
     where id = v_id;
  end if;
  return v_id;
end $$;

create or replace function app.demandas_alvo() returns trigger
language plpgsql security definer set search_path = ''
as $$ begin
  -- (colunas geradas ainda não estão calculadas no BEFORE: compara o endereço do payload)
  if tg_op = 'INSERT' or new.cnpj is distinct from old.cnpj or (new.payload->>'endereco') is distinct from (old.payload->>'endereco')
     or (new.payload->>'inscricaoMunicipal') is distinct from (old.payload->>'inscricaoMunicipal') or new.alvo_id is null then
    new.alvo_id := app.alvo_resolver(new.tenant_id, new.cnpj, new.payload->>'inscricaoMunicipal', new.razao_social,
                                     new.payload->>'endereco', app.num_seguro(new.payload->>'lat'), app.num_seguro(new.payload->>'lng'));
  end if;
  return new;
end $$;
drop trigger if exists dfp_demandas_zalvo on public.dfp_demandas;
create trigger dfp_demandas_zalvo before insert or update on public.dfp_demandas for each row execute function app.demandas_alvo();

create or replace function app.documentos_alvo() returns trigger
language plpgsql security definer set search_path = ''
as $$ begin
  new.alvo_id := coalesce((select d.alvo_id from public.dfp_demandas d where d.id = new.demanda_id),
                          app.alvo_resolver(new.tenant_id, new.cnpj, new.inscricao, new.razao_social, new.endereco, null, null));
  return new;
end $$;
drop trigger if exists dfp_documentos_alvo on public.dfp_documentos;
create trigger dfp_documentos_alvo before insert on public.dfp_documentos for each row execute function app.documentos_alvo();

-- carga inicial (sem gatilhos de versão/auditoria)
alter table public.dfp_demandas disable trigger user;
update public.dfp_demandas d set alvo_id = app.alvo_resolver(d.tenant_id, d.cnpj, d.payload->>'inscricaoMunicipal', d.razao_social,
       d.payload->>'endereco', d.lat, d.lng) where d.alvo_id is null and d.tenant_id is not null;
alter table public.dfp_demandas enable trigger user;
alter table public.dfp_documentos disable trigger user;
update public.dfp_documentos o set alvo_id = coalesce((select d.alvo_id from public.dfp_demandas d where d.id = o.demanda_id),
       app.alvo_resolver(o.tenant_id, o.cnpj, o.inscricao, o.razao_social, o.endereco, null, null)) where o.alvo_id is null and o.tenant_id is not null;
alter table public.dfp_documentos enable trigger user;

-- linha do tempo única do alvo (compartilhada entre as fiscalizações do município) + alertas de campo
create or replace function public.dfp_dossie(p_alvo uuid default null, p_cnpj text default null, p_inscricao text default null,
                                             p_endereco text default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_hoje date := app.hoje(v_me.tenant_id); v_a public.dfp_alvos;
        v_doc text := upper(regexp_replace(coalesce(p_cnpj, ''), '[^0-9A-Za-z]', '', 'g'));
        v_insc text := regexp_replace(coalesce(p_inscricao, ''), '[^0-9A-Za-z]', '', 'g'); v_end text := app.endereco_norm(p_endereco);
begin
  perform app.exigir_modulo(v_me.tenant_id, 'dossie_reincidencia', 'Dossiê do Alvo e Reincidência');
  if p_alvo is not null then select * into v_a from public.dfp_alvos a where a.id = p_alvo and a.tenant_id = v_me.tenant_id; end if;
  if v_a.id is null and length(v_doc) >= 11 then select * into v_a from public.dfp_alvos a where a.tenant_id = v_me.tenant_id and a.documento = v_doc; end if;
  if v_a.id is null and length(v_insc) >= 4 then select * into v_a from public.dfp_alvos a where a.tenant_id = v_me.tenant_id and a.inscricao = v_insc limit 1; end if;
  if v_a.id is null and v_end is not null then select * into v_a from public.dfp_alvos a where a.tenant_id = v_me.tenant_id and a.endereco_norm = v_end limit 1; end if;
  if v_a.id is null then return jsonb_build_object('alvo', null, 'linha_tempo', '[]'::jsonb, 'alertas', jsonb_build_object('reincidente', false, 'intimacoes_vencidas', '[]'::jsonb)); end if;
  return jsonb_build_object(
    'alvo', jsonb_build_object('id', v_a.id, 'documento', v_a.documento, 'inscricao', v_a.inscricao, 'razao', v_a.razao),
    'linha_tempo', coalesce((select jsonb_agg(x order by x->>'data' desc) from (
        select jsonb_build_object('data', d.created_at::date, 'tipo', 'DEMANDA', 'id', d.id, 'numero', coalesce(nullif(d.numero_ficha, ''), d.referencia_sei),
                                  'situacao', d.status, 'fiscalizacao', d.fiscalizacao_tipo_key, 'detalhe', left(coalesce(d.payload->>'irregularidades', d.payload->>'obsCoord', ''), 200)) x
          from public.dfp_demandas d where d.alvo_id = v_a.id and d.tenant_id = v_me.tenant_id
        union all
        select jsonb_build_object('data', o.emitido_em::date, 'tipo', o.tipo, 'id', o.id, 'numero', o.numero_doc, 'situacao', o.status_doc,
                                  'prazo_vencimento', o.prazo_vencimento, 'vencida', o.tipo = 'INTIMAÇÃO' and o.prazo_vencimento < v_hoje
                                    and coalesce(r.status, 'PENDENTE') = 'PENDENTE',
                                  'revistoria', r.status, 'detalhe', left(coalesce(o.payload->>'exigencia', o.payload->>'relato', o.payload->>'fato', ''), 200))
          from public.dfp_documentos o left join public.dfp_revistorias r on r.documento_id = o.id
         where o.alvo_id = v_a.id and o.tenant_id = v_me.tenant_id and o.status_doc not in ('RASCUNHO')) q), '[]'::jsonb),
    'alertas', jsonb_build_object(
      'reincidente', exists (select 1 from public.dfp_documentos o where o.alvo_id = v_a.id and o.tipo in ('INTIMAÇÃO', 'AUTO DE INFRAÇÃO')
                              and o.status_doc not in ('CANCELADO', 'RETIFICADO', 'RASCUNHO') and o.emitido_em >= now() - interval '12 months'),
      'ocorrencias_12m', (select count(*) from public.dfp_demandas d where d.alvo_id = v_a.id and d.created_at >= now() - interval '12 months'),
      'intimacoes_vencidas', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'numero', o.numero_doc, 'prazo_vencimento', o.prazo_vencimento,
                                        'exigencia', left(coalesce(o.payload->>'exigencia', ''), 200)) order by o.prazo_vencimento)
          from public.dfp_documentos o left join public.dfp_revistorias r on r.documento_id = o.id
         where o.alvo_id = v_a.id and o.tipo = 'INTIMAÇÃO' and o.status_doc not in ('CANCELADO', 'RETIFICADO', 'RASCUNHO')
           and o.prazo_vencimento < v_hoje and coalesce(r.status, 'PENDENTE') = 'PENDENTE'), '[]'::jsonb)));
end $$;

-- =====================================================================
-- 2. CIÊNCIA, PRAZOS & REVISTORIA (ciencia_revistoria)
-- =====================================================================
create table if not exists public.dfp_ciencias (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  documento_id text not null references public.dfp_documentos(id),
  meio text not null check (meio in ('PRESENCIAL', 'RECUSA_TESTEMUNHA', 'LEITURA_DIGITAL', 'DOMICILIO_ELETRONICO', 'AR', 'DIARIO_OFICIAL')),
  ocorrida_em date not null,
  detalhes jsonb not null default '{}'::jsonb,
  registrado_por text not null,
  registrado_em timestamptz not null default now(),
  hash_sha256 text not null
);
create index if not exists dfp_ciencias_doc_idx on public.dfp_ciencias (documento_id);
select app.politicas_modulo('dfp_ciencias', 'ciencia_revistoria', '(select app.eh_chefia()) or registrado_por = (select app.servidor_id_atual()) or exists (select 1 from public.dfp_documentos o where o.id = documento_id and o.fiscal_id = (select app.servidor_id_atual()))');

create or replace function app.gravacao_unica() returns trigger
language plpgsql set search_path = ''
as $$ begin raise exception 'DFP: registro de gravação única (%)', tg_table_name using errcode = '42501'; end $$;
drop trigger if exists dfp_ciencias_unica on public.dfp_ciencias;
create trigger dfp_ciencias_unica before update or delete on public.dfp_ciencias for each row execute function app.gravacao_unica();

create or replace function public.dfp_registrar_ciencia(p_documento_id text, p_meio text, p_data date, p_detalhes jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_doc public.dfp_documentos; v_det jsonb := coalesce(p_detalhes, '{}'::jsonb);
        v_primeira boolean; v_prev date; v_hash text;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'ciencia_revistoria', 'Ciência, Prazos e Revistoria');
  select * into v_doc from public.dfp_documentos o where o.id = p_documento_id and o.tenant_id = v_me.tenant_id;
  if v_doc.id is null then raise exception 'DFP: documento não encontrado' using errcode = '22023'; end if;
  if v_doc.fiscal_id <> v_me.id and v_me.role = 'fiscal' then raise exception 'DFP: sem permissão para este documento' using errcode = '42501'; end if;
  if v_doc.status_doc in ('CANCELADO', 'RETIFICADO') then raise exception 'DFP: documento cancelado/retificado' using errcode = '22023'; end if;
  if p_data is null or p_data > app.hoje(v_me.tenant_id) or p_data < v_doc.emitido_em::date then raise exception 'DFP: data da ciência inválida' using errcode = '22023'; end if;
  case p_meio
    when 'RECUSA_TESTEMUNHA' then if length(coalesce(v_det->>'testemunha_nome', '')) < 5 then raise exception 'DFP: informe o nome da testemunha da recusa'; end if;
    when 'AR' then if coalesce(v_det->>'codigo_ar', '') !~ '^[A-Z]{2}\d{9}[A-Z]{2}$' then raise exception 'DFP: código do AR inválido (ex.: AB123456789BR)'; end if;
    when 'DIARIO_OFICIAL' then if length(coalesce(v_det->>'edicao', '')) < 1 then raise exception 'DFP: informe a edição do Diário Oficial'; end if;
    when 'DOMICILIO_ELETRONICO' then if length(coalesce(v_det->>'protocolo', '')) < 4 then raise exception 'DFP: informe o protocolo do Domicílio Eletrônico'; end if;
    when 'PRESENCIAL', 'LEITURA_DIGITAL' then null;
    else raise exception 'DFP: meio de ciência inválido' using errcode = '22023';
  end case;
  v_primeira := not exists (select 1 from public.dfp_ciencias c where c.documento_id = v_doc.id);
  v_hash := encode(extensions.digest(convert_to(jsonb_build_object('documento', v_doc.numero_doc, 'meio', p_meio, 'data', p_data,
              'detalhes', v_det, 'servidor', v_me.id, 'em', now())::text, 'UTF8'), 'sha256'), 'hex');
  insert into public.dfp_ciencias (tenant_id, documento_id, meio, ocorrida_em, detalhes, registrado_por, hash_sha256)
  values (v_me.tenant_id, v_doc.id, p_meio, p_data, v_det, v_me.id, v_hash);
  -- intimação cuja ciência é posterior à emissão (AR, edital, domicílio, leitura): o prazo conta da ciência
  if v_primeira and v_doc.tipo = 'INTIMAÇÃO' and coalesce(v_doc.prazo_dias, 0) > 0 and p_data > v_doc.emitido_em::date then
    v_prev := app.vencimento(v_me.tenant_id, p_data, v_doc.prazo_dias);
    update public.dfp_revistorias set previsto_para = v_prev, atualizado_em = now() where documento_id = v_doc.id and status = 'PENDENTE';
  end if;
  perform app.auditar('CIENCIA_REGISTRADA', 'documento', v_doc.id, jsonb_build_object('meio', p_meio, 'data', p_data, 'hash', v_hash), v_me.tenant_id);
  return jsonb_build_object('hash_sha256', v_hash, 'revistoria_em', coalesce(v_prev, (select r.previsto_para from public.dfp_revistorias r where r.documento_id = v_doc.id)));
end $$;

-- extrato para publicação de edital no Diário Oficial: atos sem ciência registrada (CPF mascarado)
create or replace function public.dfp_edital_extrato(p_tipo text default null, p_desde date default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor();
begin
  perform app.exigir_modulo(v_me.tenant_id, 'ciencia_revistoria', 'Ciência, Prazos e Revistoria');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: extrato de edital é atribuição da chefia' using errcode = '42501'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'tipo', o.tipo, 'numero', o.numero_doc, 'emitido_em', o.emitido_em::date,
      'razao', o.razao_social, 'documento', case when length(regexp_replace(o.cnpj, '\D', '', 'g')) = 11
                 then '***.' || substr(regexp_replace(o.cnpj, '\D', '', 'g'), 4, 3) || '.' || substr(regexp_replace(o.cnpj, '\D', '', 'g'), 7, 3) || '-**' else o.cnpj end,
      'endereco', o.endereco, 'prazo_dias', o.prazo_dias) order by o.emitido_em)
    from public.dfp_documentos o
   where o.tenant_id = v_me.tenant_id and o.status_doc not in ('CANCELADO', 'RETIFICADO', 'RASCUNHO')
     and o.tipo in ('NOTIFICAÇÃO', 'INTIMAÇÃO', 'AUTO DE INFRAÇÃO')
     and (p_tipo is null or o.tipo = p_tipo) and (p_desde is null or o.emitido_em >= p_desde)
     and not exists (select 1 from public.dfp_ciencias c where c.documento_id = o.id)
     and coalesce(o.payload->>'ciencia', '') not in ('ASSINADO', 'PREPOSTO')), '[]'::jsonb);
end $$;

-- =====================================================================
-- 3. PORTAL DE AUTORREGULARIZAÇÃO POR QR CODE (portal_autorregularizacao)
-- =====================================================================
create table if not exists public.dfp_portal_tokens (
  token_sha256 text primary key,
  tenant_id text not null references public.dfp_tenants(id),
  documento_id text not null unique references public.dfp_documentos(id),
  criado_por text not null,
  criado_em timestamptz not null default now(),
  expira_em timestamptz not null default now() + interval '18 months'
);
select app.politicas_modulo('dfp_portal_tokens', 'portal_autorregularizacao', '(select app.eh_chefia()) or criado_por = (select app.servidor_id_atual())');

create table if not exists public.dfp_portal_envios (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  documento_id text not null references public.dfp_documentos(id),
  tipo text not null check (tipo in ('COMPROVANTE', 'PRORROGACAO')),
  mensagem text not null default '' check (length(mensagem) <= 2000),
  contato text not null default '' check (length(contato) <= 160),
  dias_solicitados integer check (dias_solicitados is null or dias_solicitados between 1 and 90),
  status text not null default 'PENDENTE' check (status in ('PENDENTE', 'DEFERIDO', 'INDEFERIDO')),
  parecer text,
  decidido_por text,
  decidido_em timestamptz,
  criado_em timestamptz not null default now()
);
create index if not exists dfp_portal_envios_fila_idx on public.dfp_portal_envios (tenant_id, status, criado_em);
select app.politicas_modulo('dfp_portal_envios', 'portal_autorregularizacao', '(select app.eh_chefia()) or exists (select 1 from public.dfp_documentos o where o.id = documento_id and o.fiscal_id = (select app.servidor_id_atual()))');

create table if not exists public.dfp_portal_arquivos (
  id uuid primary key default gen_random_uuid(),
  envio_id uuid not null references public.dfp_portal_envios(id) on delete cascade,
  tenant_id text not null references public.dfp_tenants(id),
  nome text not null,
  mime text not null check (mime in ('image/jpeg', 'image/png', 'image/webp', 'application/pdf')),
  conteudo bytea not null check (octet_length(conteudo) <= 3145728),
  sha256 text not null
);
alter table public.dfp_portal_arquivos enable row level security;
revoke all on public.dfp_portal_arquivos from anon, authenticated;   -- só pelas funções

create or replace function app.portal_doc(p_token text) returns public.dfp_documentos
language plpgsql stable security definer set search_path = ''
as $$
declare v_t public.dfp_portal_tokens; v_doc public.dfp_documentos;
begin
  if coalesce(p_token, '') !~ '^[0-9a-f]{32,64}$' then raise exception 'DFP: link inválido ou expirado' using errcode = '22023'; end if;
  select * into v_t from public.dfp_portal_tokens t where t.token_sha256 = encode(extensions.digest(p_token, 'sha256'), 'hex') and t.expira_em > now();
  if v_t.token_sha256 is null then raise exception 'DFP: link inválido ou expirado' using errcode = '22023'; end if;
  if not app.tem_modulo(v_t.tenant_id, 'portal_autorregularizacao') then raise exception 'DFP: portal indisponível para este município' using errcode = '42501'; end if;
  select * into v_doc from public.dfp_documentos o where o.id = v_t.documento_id;
  if v_doc.status_doc in ('CANCELADO', 'RETIFICADO') then raise exception 'DFP: documento cancelado ou retificado' using errcode = '22023'; end if;
  return v_doc;
end $$;

-- o fiscal ativa o token (gerado no aparelho e impresso no QR do PDF) logo após emitir
create or replace function public.dfp_portal_ativar(p_documento_id text, p_token text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_doc public.dfp_documentos;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'portal_autorregularizacao', 'Portal de Autorregularização');
  if coalesce(p_token, '') !~ '^[0-9a-f]{32,64}$' then raise exception 'DFP: token inválido' using errcode = '22023'; end if;
  select * into v_doc from public.dfp_documentos o where o.id = p_documento_id and o.tenant_id = v_me.tenant_id;
  if v_doc.id is null or (v_doc.fiscal_id <> v_me.id and v_me.role = 'fiscal') then raise exception 'DFP: documento não encontrado' using errcode = '42501'; end if;
  if v_doc.tipo not in ('NOTIFICAÇÃO', 'INTIMAÇÃO', 'AUTO DE INFRAÇÃO') then raise exception 'DFP: o portal vale para notificação, intimação e auto' using errcode = '22023'; end if;
  insert into public.dfp_portal_tokens (token_sha256, tenant_id, documento_id, criado_por)
  values (encode(extensions.digest(p_token, 'sha256'), 'hex'), v_me.tenant_id, v_doc.id, v_me.id)
  on conflict (documento_id) do nothing;
  return jsonb_build_object('ativo', true);
end $$;

-- página pública (sem login): o contribuinte consulta o ato e o que já enviou
create or replace function public.dfp_portal_consultar(p_token text) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_doc public.dfp_documentos := app.portal_doc(p_token); v_t public.dfp_tenants;
begin
  select * into v_t from public.dfp_tenants where id = v_doc.tenant_id;
  return jsonb_build_object(
    'municipio', v_t.nome_municipio, 'orgao', v_t.sigla_orgao, 'identidade', v_t.identidade, 'canais', v_t.canais, 'demonstracao', v_t.demonstracao,
    'tipo', v_doc.tipo, 'numero', v_doc.numero_doc, 'emitido_em', v_doc.emitido_em::date, 'razao', v_doc.razao_social, 'endereco', v_doc.endereco,
    'exigencia', coalesce(v_doc.payload->>'exigencia', v_doc.payload->>'relato', v_doc.payload->>'fato', ''),
    'base_legal', coalesce(v_doc.payload->>'baseLegal', v_doc.payload->>'infringencia', ''),
    'prazo_vencimento', (select r.previsto_para from public.dfp_revistorias r where r.documento_id = v_doc.id),
    'revistoria', (select r.status from public.dfp_revistorias r where r.documento_id = v_doc.id),
    'envios', coalesce((select jsonb_agg(jsonb_build_object('tipo', e.tipo, 'status', e.status, 'criado_em', e.criado_em, 'parecer', e.parecer) order by e.criado_em desc)
                          from public.dfp_portal_envios e where e.documento_id = v_doc.id), '[]'::jsonb));
end $$;

-- envio do contribuinte: comprovante/fotos de cumprimento ou pedido de prorrogação (vai para a fila de vistoria remota)
create or replace function public.dfp_portal_enviar(p_token text, p_tipo text, p_mensagem text, p_contato text default '',
                                                    p_dias integer default null, p_arquivos jsonb default '[]'::jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_doc public.dfp_documentos := app.portal_doc(p_token); v_id uuid; a jsonb; v_bin bytea; n integer := 0;
begin
  if p_tipo not in ('COMPROVANTE', 'PRORROGACAO') then raise exception 'DFP: tipo de envio inválido' using errcode = '22023'; end if;
  if (select count(*) from public.dfp_portal_envios e where e.documento_id = v_doc.id and e.criado_em > now() - interval '1 day') >= 5 then
    raise exception 'DFP: limite de envios por dia atingido para este documento' using errcode = '54000';
  end if;
  if p_tipo = 'PRORROGACAO' and (p_dias is null or p_dias not between 1 and 90) then raise exception 'DFP: informe quantos dias de prorrogação (1 a 90)' using errcode = '22023'; end if;
  if p_tipo = 'COMPROVANTE' and jsonb_array_length(coalesce(p_arquivos, '[]'::jsonb)) = 0 and length(trim(coalesce(p_mensagem, ''))) < 10 then
    raise exception 'DFP: envie ao menos uma foto/arquivo ou descreva o que foi feito' using errcode = '22023';
  end if;
  if jsonb_array_length(coalesce(p_arquivos, '[]'::jsonb)) > 3 then raise exception 'DFP: no máximo 3 arquivos' using errcode = '22023'; end if;
  insert into public.dfp_portal_envios (tenant_id, documento_id, tipo, mensagem, contato, dias_solicitados)
  values (v_doc.tenant_id, v_doc.id, p_tipo, left(trim(coalesce(p_mensagem, '')), 2000), left(trim(coalesce(p_contato, '')), 160),
          case when p_tipo = 'PRORROGACAO' then p_dias end)
  returning id into v_id;
  for a in select * from jsonb_array_elements(coalesce(p_arquivos, '[]'::jsonb)) loop
    v_bin := decode(regexp_replace(coalesce(a->>'base64', ''), '\s', '', 'g'), 'base64');
    if octet_length(v_bin) = 0 or octet_length(v_bin) > 3145728 then raise exception 'DFP: arquivo vazio ou maior que 3 MB' using errcode = '22023'; end if;
    if coalesce(a->>'mime', '') not in ('image/jpeg', 'image/png', 'image/webp', 'application/pdf') then raise exception 'DFP: envie foto (JPG/PNG) ou PDF' using errcode = '22023'; end if;
    insert into public.dfp_portal_arquivos (envio_id, tenant_id, nome, mime, conteudo, sha256)
    values (v_id, v_doc.tenant_id, left(regexp_replace(coalesce(a->>'nome', 'arquivo'), '[^A-Za-z0-9._ -]', '_', 'g'), 120), a->>'mime', v_bin,
            encode(extensions.digest(v_bin, 'sha256'), 'hex'));
    n := n + 1;
  end loop;
  perform app.auditar('PORTAL_ENVIO', 'documento', v_doc.id, jsonb_build_object('tipo', p_tipo, 'arquivos', n, 'envio', v_id, 'via', 'portal'), v_doc.tenant_id, 'sistema');
  return jsonb_build_object('protocolo', upper(substr(replace(v_id::text, '-', ''), 1, 10)), 'status', 'PENDENTE');
end $$;

-- fila de vistoria remota (fiscal do documento ou chefia)
create or replace function public.dfp_portal_fila(p_status text default 'PENDENTE') returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor();
begin
  perform app.exigir_modulo(v_me.tenant_id, 'portal_autorregularizacao', 'Portal de Autorregularização');
  return coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'tipo', e.tipo, 'status', e.status, 'mensagem', e.mensagem, 'contato', e.contato,
      'dias', e.dias_solicitados, 'criado_em', e.criado_em, 'documento_id', o.id, 'numero', o.numero_doc, 'doc_tipo', o.tipo, 'razao', o.razao_social,
      'revistoria_em', (select r.previsto_para from public.dfp_revistorias r where r.documento_id = o.id),
      'arquivos', coalesce((select jsonb_agg(jsonb_build_object('id', f.id, 'nome', f.nome, 'mime', f.mime, 'tamanho', octet_length(f.conteudo)))
                              from public.dfp_portal_arquivos f where f.envio_id = e.id), '[]'::jsonb)) order by e.criado_em)
    from public.dfp_portal_envios e join public.dfp_documentos o on o.id = e.documento_id
   where e.tenant_id = v_me.tenant_id and (p_status is null or e.status = p_status)
     and (v_me.role <> 'fiscal' or o.fiscal_id = v_me.id)), '[]'::jsonb);
end $$;

create or replace function public.dfp_portal_arquivo(p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'portal_autorregularizacao', 'Portal de Autorregularização');
  select jsonb_build_object('nome', f.nome, 'mime', f.mime, 'base64', encode(f.conteudo, 'base64'), 'sha256', f.sha256) into v
    from public.dfp_portal_arquivos f join public.dfp_portal_envios e on e.id = f.envio_id join public.dfp_documentos o on o.id = e.documento_id
   where f.id = p_id and f.tenant_id = v_me.tenant_id and (v_me.role <> 'fiscal' or o.fiscal_id = v_me.id);
  if v is null then raise exception 'DFP: arquivo não encontrado' using errcode = '42501'; end if;
  return v;
end $$;

create or replace function public.dfp_portal_decidir(p_envio uuid, p_deferir boolean, p_parecer text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_e public.dfp_portal_envios; v_doc public.dfp_documentos; v_rev date;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'portal_autorregularizacao', 'Portal de Autorregularização');
  select * into v_e from public.dfp_portal_envios e where e.id = p_envio and e.tenant_id = v_me.tenant_id for update;
  if v_e.id is null then raise exception 'DFP: envio não encontrado' using errcode = '22023'; end if;
  select * into v_doc from public.dfp_documentos o where o.id = v_e.documento_id;
  if v_doc.fiscal_id <> v_me.id and v_me.role = 'fiscal' then raise exception 'DFP: sem permissão' using errcode = '42501'; end if;
  if v_e.status <> 'PENDENTE' then raise exception 'DFP: envio já decidido (%)', v_e.status using errcode = '22023'; end if;
  if length(trim(coalesce(p_parecer, ''))) < 5 then raise exception 'DFP: escreva o parecer (fica visível ao contribuinte)' using errcode = '22023'; end if;
  update public.dfp_portal_envios set status = case when p_deferir then 'DEFERIDO' else 'INDEFERIDO' end, parecer = left(trim(p_parecer), 1000),
         decidido_por = v_me.id, decidido_em = now() where id = v_e.id;
  if p_deferir and v_e.tipo = 'COMPROVANTE' then
    update public.dfp_revistorias set status = 'CUMPRIDA', atualizado_em = now() where documento_id = v_doc.id and status = 'PENDENTE';
  elsif p_deferir and v_e.tipo = 'PRORROGACAO' then
    update public.dfp_revistorias set previsto_para = app.vencimento(v_me.tenant_id, previsto_para, v_e.dias_solicitados), atualizado_em = now()
     where documento_id = v_doc.id and status = 'PENDENTE' returning previsto_para into v_rev;
  end if;
  perform app.auditar('VISTORIA_REMOTA_' || case when p_deferir then 'DEFERIDA' else 'INDEFERIDA' end, 'documento', v_doc.id,
                      jsonb_build_object('envio', v_e.id, 'tipo', v_e.tipo), v_me.tenant_id);
  return jsonb_build_object('status', case when p_deferir then 'DEFERIDO' else 'INDEFERIDO' end, 'revistoria_em', v_rev,
                            'revistoria', (select r.status from public.dfp_revistorias r where r.documento_id = v_doc.id));
end $$;

-- =====================================================================
-- 4. CADEIA DE CUSTÓDIA: APREENSÃO, LACRES & DEPÓSITO (apreensao_deposito)
-- =====================================================================
create table if not exists public.dfp_apreensoes (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  numero text not null,
  demanda_id text,
  documento_id text,
  fiscal_id text not null,
  deposito text not null,
  prazo_guarda date not null,
  status text not null default 'EM_DEPOSITO' check (status in ('EM_DEPOSITO', 'DEVOLVIDO', 'DOADO', 'DESCARTADO')),
  criado_em timestamptz not null default now(),
  unique (tenant_id, numero)
);
select app.politicas_modulo('dfp_apreensoes', 'apreensao_deposito', 'true');
create table if not exists public.dfp_apreensao_itens (
  id uuid primary key default gen_random_uuid(),
  apreensao_id uuid not null references public.dfp_apreensoes(id),
  tenant_id text not null references public.dfp_tenants(id),
  descricao text not null check (length(descricao) between 2 and 300),
  quantidade numeric not null check (quantidade > 0),
  unidade text not null default 'un',
  foto_path text,
  foto_sha256 text,
  lacre_numero text
);
select app.politicas_modulo('dfp_apreensao_itens', 'apreensao_deposito', 'true');
create table if not exists public.dfp_lacres (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  numero text not null,
  tipo text not null check (tipo in ('INTERDICAO', 'EMBARGO', 'APREENSAO')),
  demanda_id text,
  documento_id text,
  endereco text not null default '',
  aplicado_em timestamptz not null default now(),
  aplicado_por text not null,
  status text not null default 'ATIVO' check (status in ('ATIVO', 'REMOVIDO', 'VIOLADO')),
  atualizado_em timestamptz,
  motivo text,
  unique (tenant_id, numero)
);
select app.politicas_modulo('dfp_lacres', 'apreensao_deposito', 'true');
create table if not exists public.dfp_custodia_eventos (
  id bigint generated always as identity primary key,
  tenant_id text not null references public.dfp_tenants(id),
  apreensao_id uuid not null references public.dfp_apreensoes(id),
  tipo text not null check (tipo in ('ENTRADA_DEPOSITO', 'DEVOLUCAO', 'DOACAO', 'DESCARTE')),
  termo text not null,
  recebedor text not null default '',
  ocorrido_em timestamptz not null default now(),
  registrado_por text not null,
  hash_anterior text,
  hash_sha256 text not null
);
select app.politicas_modulo('dfp_custodia_eventos', 'apreensao_deposito', 'true');
drop trigger if exists dfp_custodia_unica on public.dfp_custodia_eventos;
create trigger dfp_custodia_unica before update or delete on public.dfp_custodia_eventos for each row execute function app.gravacao_unica();

create or replace function app.custodia_evento(p_tenant text, p_apreensao uuid, p_tipo text, p_termo text, p_recebedor text, p_servidor text) returns text
language plpgsql security definer set search_path = ''
as $$
declare v_ant text; v_hash text;
begin
  select e.hash_sha256 into v_ant from public.dfp_custodia_eventos e where e.apreensao_id = p_apreensao order by e.id desc limit 1;
  v_hash := encode(extensions.digest(convert_to(coalesce(v_ant, '') || '|' || p_apreensao || '|' || p_tipo || '|' || p_termo || '|' || coalesce(p_recebedor, '')
              || '|' || p_servidor || '|' || to_char(now() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US'), 'UTF8'), 'sha256'), 'hex');
  insert into public.dfp_custodia_eventos (tenant_id, apreensao_id, tipo, termo, recebedor, registrado_por, hash_anterior, hash_sha256)
  values (p_tenant, p_apreensao, p_tipo, p_termo, coalesce(p_recebedor, ''), p_servidor, v_ant, v_hash);
  return v_hash;
end $$;

-- p: {demanda_id, documento_id, deposito, prazo_guarda_dias, itens: [{descricao, quantidade, unidade, foto_path, foto_sha256, lacre_numero}]}
create or replace function public.dfp_apreensao_registrar(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_id uuid; v_num text; v_ano int; v_seq int; i jsonb; v_hash text; n int := 0;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'apreensao_deposito', 'Apreensão, Lacres e Depósito');
  if jsonb_array_length(coalesce(p->'itens', '[]'::jsonb)) = 0 then raise exception 'DFP: informe ao menos um item apreendido' using errcode = '22023'; end if;
  if length(trim(coalesce(p->>'deposito', ''))) < 3 then raise exception 'DFP: informe o depósito de destino' using errcode = '22023'; end if;
  v_ano := extract(year from app.hoje(v_me.tenant_id));
  perform pg_advisory_xact_lock(hashtext('dfp_apreensao:' || v_me.tenant_id || ':' || v_ano));
  select coalesce(max(split_part(a.numero, '-', 3)::int), 0) + 1 into v_seq from public.dfp_apreensoes a
   where a.tenant_id = v_me.tenant_id and a.numero like 'AP-' || v_ano || '-%';
  v_num := 'AP-' || v_ano || '-' || lpad(v_seq::text, 4, '0');
  insert into public.dfp_apreensoes (tenant_id, numero, demanda_id, documento_id, fiscal_id, deposito, prazo_guarda)
  values (v_me.tenant_id, v_num, nullif(p->>'demanda_id', ''), nullif(p->>'documento_id', ''), v_me.id, left(trim(p->>'deposito'), 200),
          app.hoje(v_me.tenant_id) + greatest(1, least(coalesce((p->>'prazo_guarda_dias')::int, 30), 365)))
  returning id into v_id;
  for i in select * from jsonb_array_elements(p->'itens') loop
    insert into public.dfp_apreensao_itens (apreensao_id, tenant_id, descricao, quantidade, unidade, foto_path, foto_sha256, lacre_numero)
    values (v_id, v_me.tenant_id, left(trim(i->>'descricao'), 300), coalesce((i->>'quantidade')::numeric, 1), left(coalesce(nullif(i->>'unidade', ''), 'un'), 20),
            case when i->>'foto_path' like v_me.tenant_id || '/%' then i->>'foto_path' end, nullif(lower(i->>'foto_sha256'), ''), nullif(i->>'lacre_numero', ''));
    n := n + 1;
  end loop;
  v_hash := app.custodia_evento(v_me.tenant_id, v_id, 'ENTRADA_DEPOSITO',
              format('Entrada no depósito %s de %s item(ns) apreendido(s) — %s', p->>'deposito', n, v_num), '', v_me.id);
  perform app.auditar('APREENSAO_REGISTRADA', 'apreensao', v_id::text, jsonb_build_object('numero', v_num, 'itens', n), v_me.tenant_id);
  return jsonb_build_object('id', v_id, 'numero', v_num, 'hash_sha256', v_hash);
end $$;

create or replace function public.dfp_custodia_registrar(p_apreensao uuid, p_tipo text, p_termo text, p_recebedor text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_a public.dfp_apreensoes; v_hash text;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'apreensao_deposito', 'Apreensão, Lacres e Depósito');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: destinação de bens é atribuição da chefia' using errcode = '42501'; end if;
  select * into v_a from public.dfp_apreensoes a where a.id = p_apreensao and a.tenant_id = v_me.tenant_id for update;
  if v_a.id is null then raise exception 'DFP: apreensão não encontrada' using errcode = '22023'; end if;
  if v_a.status <> 'EM_DEPOSITO' then raise exception 'DFP: bens já destinados (%)', v_a.status using errcode = '22023'; end if;
  if p_tipo not in ('DEVOLUCAO', 'DOACAO', 'DESCARTE') then raise exception 'DFP: destinação inválida' using errcode = '22023'; end if;
  if length(trim(coalesce(p_termo, ''))) < 10 then raise exception 'DFP: descreva o termo (mínimo 10 caracteres)' using errcode = '22023'; end if;
  if p_tipo in ('DEVOLUCAO', 'DOACAO') and length(trim(coalesce(p_recebedor, ''))) < 3 then raise exception 'DFP: informe quem recebeu os bens' using errcode = '22023'; end if;
  v_hash := app.custodia_evento(v_me.tenant_id, v_a.id, p_tipo, left(trim(p_termo), 2000), left(trim(coalesce(p_recebedor, '')), 200), v_me.id);
  update public.dfp_apreensoes set status = case p_tipo when 'DEVOLUCAO' then 'DEVOLVIDO' when 'DOACAO' then 'DOADO' else 'DESCARTADO' end where id = v_a.id;
  perform app.auditar('CUSTODIA_' || p_tipo, 'apreensao', v_a.id::text, jsonb_build_object('numero', v_a.numero, 'hash', v_hash), v_me.tenant_id);
  return jsonb_build_object('hash_sha256', v_hash);
end $$;

create or replace function public.dfp_lacre_registrar(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_id uuid;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'apreensao_deposito', 'Apreensão, Lacres e Depósito');
  if coalesce(p->>'numero', '') !~ '^[A-Za-z0-9./-]{3,30}$' then raise exception 'DFP: número do lacre inválido' using errcode = '22023'; end if;
  begin
    insert into public.dfp_lacres (tenant_id, numero, tipo, demanda_id, documento_id, endereco, aplicado_por)
    values (v_me.tenant_id, upper(p->>'numero'), p->>'tipo', nullif(p->>'demanda_id', ''), nullif(p->>'documento_id', ''), left(coalesce(p->>'endereco', ''), 300), v_me.id)
    returning id into v_id;
  exception when unique_violation then raise exception 'DFP: o lacre % já foi utilizado', upper(p->>'numero') using errcode = '23505';
  end;
  perform app.auditar('LACRE_APLICADO', 'lacre', v_id::text, jsonb_build_object('numero', upper(p->>'numero'), 'tipo', p->>'tipo'), v_me.tenant_id);
  return jsonb_build_object('id', v_id, 'numero', upper(p->>'numero'));
end $$;

create or replace function public.dfp_lacre_atualizar(p_id uuid, p_status text, p_motivo text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_l public.dfp_lacres;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'apreensao_deposito', 'Apreensão, Lacres e Depósito');
  select * into v_l from public.dfp_lacres l where l.id = p_id and l.tenant_id = v_me.tenant_id for update;
  if v_l.id is null then raise exception 'DFP: lacre não encontrado' using errcode = '22023'; end if;
  if v_l.status <> 'ATIVO' or p_status not in ('REMOVIDO', 'VIOLADO') then raise exception 'DFP: situação inválida para o lacre' using errcode = '22023'; end if;
  if length(trim(coalesce(p_motivo, ''))) < 5 then raise exception 'DFP: informe o motivo' using errcode = '22023'; end if;
  update public.dfp_lacres set status = p_status, motivo = left(trim(p_motivo), 300), atualizado_em = now() where id = v_l.id;
  perform app.auditar('LACRE_' || p_status, 'lacre', v_l.id::text, jsonb_build_object('numero', v_l.numero, 'motivo', p_motivo), v_me.tenant_id);
  return jsonb_build_object('status', p_status);
end $$;

create or replace function public.dfp_custodia_painel() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_hoje date := app.hoje(v_me.tenant_id);
begin
  perform app.exigir_modulo(v_me.tenant_id, 'apreensao_deposito', 'Apreensão, Lacres e Depósito');
  return jsonb_build_object(
    'apreensoes', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'numero', a.numero, 'deposito', a.deposito, 'prazo_guarda', a.prazo_guarda,
        'status', a.status, 'criado_em', a.criado_em, 'alerta_prazo', a.status = 'EM_DEPOSITO' and a.prazo_guarda <= v_hoje + 7,
        'itens', (select jsonb_agg(jsonb_build_object('descricao', i.descricao, 'quantidade', i.quantidade, 'unidade', i.unidade, 'lacre', i.lacre_numero, 'foto', i.foto_path is not null))
                    from public.dfp_apreensao_itens i where i.apreensao_id = a.id),
        'eventos', (select jsonb_agg(jsonb_build_object('tipo', e.tipo, 'em', e.ocorrido_em, 'hash', e.hash_sha256, 'recebedor', e.recebedor) order by e.id)
                      from public.dfp_custodia_eventos e where e.apreensao_id = a.id)) order by a.criado_em desc)
      from public.dfp_apreensoes a where a.tenant_id = v_me.tenant_id), '[]'::jsonb),
    'lacres', coalesce((select jsonb_agg(jsonb_build_object('id', l.id, 'numero', l.numero, 'tipo', l.tipo, 'endereco', l.endereco, 'status', l.status,
        'aplicado_em', l.aplicado_em) order by l.aplicado_em desc) from public.dfp_lacres l where l.tenant_id = v_me.tenant_id), '[]'::jsonb),
    'cadeia_integra', not exists (
        select 1 from public.dfp_custodia_eventos e join public.dfp_apreensoes a on a.id = e.apreensao_id and a.tenant_id = v_me.tenant_id
         where e.hash_anterior is distinct from (select p.hash_sha256 from public.dfp_custodia_eventos p where p.apreensao_id = e.apreensao_id and p.id < e.id order by p.id desc limit 1)));
end $$;

-- =====================================================================
-- 5. CONTENCIOSO & PÓS-AUTUAÇÃO (contencioso)
-- =====================================================================
create table if not exists public.dfp_contencioso (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  documento_id text not null references public.dfp_documentos(id),
  instancia smallint not null check (instancia in (1, 2)),
  tipo text not null check (tipo in ('DEFESA', 'RECURSO')),
  protocolo text not null,
  protocolado_em date not null,
  suspende_exigibilidade boolean not null default true,
  status text not null default 'EM_ANALISE' check (status in ('EM_ANALISE', 'PROCEDENTE', 'IMPROCEDENTE', 'PARCIAL')),
  decisao text,
  decidido_em timestamptz,
  decidido_por text,
  ultima_movimentacao timestamptz not null default now(),
  criado_por text not null,
  criado_em timestamptz not null default now(),
  unique (documento_id, instancia)
);
select app.politicas_modulo('dfp_contencioso', 'contencioso', '(select app.eh_chefia()) or exists (select 1 from public.dfp_documentos o where o.id = documento_id and o.fiscal_id = (select app.servidor_id_atual()))');

create or replace function public.dfp_contencioso_registrar(p_documento_id text, p_protocolo text, p_data date) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_doc public.dfp_documentos; v_ant public.dfp_contencioso; v_inst smallint; v_id uuid;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'contencioso', 'Contencioso e Pós-Autuação');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: protocolo de defesa/recurso é registrado pela chefia/cartório' using errcode = '42501'; end if;
  select * into v_doc from public.dfp_documentos o where o.id = p_documento_id and o.tenant_id = v_me.tenant_id;
  if v_doc.id is null or v_doc.tipo <> 'AUTO DE INFRAÇÃO' then raise exception 'DFP: defesa e recurso valem para auto de infração' using errcode = '22023'; end if;
  if length(trim(coalesce(p_protocolo, ''))) < 3 or p_data is null or p_data > app.hoje(v_me.tenant_id) then raise exception 'DFP: protocolo/data inválidos' using errcode = '22023'; end if;
  select * into v_ant from public.dfp_contencioso c where c.documento_id = v_doc.id order by c.instancia desc limit 1;
  if v_ant.id is null then v_inst := 1;
  elsif v_ant.instancia = 1 and v_ant.status in ('IMPROCEDENTE', 'PARCIAL') then v_inst := 2;
  elsif v_ant.status = 'EM_ANALISE' then raise exception 'DFP: já existe %/% em análise', v_ant.tipo, v_ant.instancia using errcode = '22023';
  else raise exception 'DFP: não cabe nova instância para este auto' using errcode = '22023';
  end if;
  insert into public.dfp_contencioso (tenant_id, documento_id, instancia, tipo, protocolo, protocolado_em, criado_por)
  values (v_me.tenant_id, v_doc.id, v_inst, case v_inst when 1 then 'DEFESA' else 'RECURSO' end, left(trim(p_protocolo), 60), p_data, v_me.id)
  returning id into v_id;
  perform app.auditar('CONTENCIOSO_PROTOCOLADO', 'documento', v_doc.id, jsonb_build_object('instancia', v_inst, 'protocolo', p_protocolo), v_me.tenant_id);
  return jsonb_build_object('id', v_id, 'instancia', v_inst, 'tipo', case v_inst when 1 then 'DEFESA' else 'RECURSO' end, 'exigibilidade_suspensa', true);
end $$;

create or replace function public.dfp_contencioso_decidir(p_id uuid, p_resultado text, p_texto text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_c public.dfp_contencioso;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'contencioso', 'Contencioso e Pós-Autuação');
  if v_me.role not in ('diretor', 'admin', 'coordenador') then raise exception 'DFP: decisão restrita à autoridade julgadora' using errcode = '42501'; end if;
  select * into v_c from public.dfp_contencioso c where c.id = p_id and c.tenant_id = v_me.tenant_id for update;
  if v_c.id is null or v_c.status <> 'EM_ANALISE' then raise exception 'DFP: processo não encontrado ou já decidido' using errcode = '22023'; end if;
  if v_c.instancia = 2 and v_me.role = 'coordenador' then raise exception 'DFP: recurso (2ª instância) é decidido pela direção/conselho' using errcode = '42501'; end if;
  if p_resultado not in ('PROCEDENTE', 'IMPROCEDENTE', 'PARCIAL') or length(trim(coalesce(p_texto, ''))) < 10 then
    raise exception 'DFP: resultado inválido ou decisão sem fundamentação' using errcode = '22023';
  end if;
  update public.dfp_contencioso set status = p_resultado, decisao = left(trim(p_texto), 4000), decidido_em = now(), decidido_por = v_me.id,
         suspende_exigibilidade = false, ultima_movimentacao = now() where id = v_c.id;
  perform app.auditar('CONTENCIOSO_DECIDIDO', 'documento', v_c.documento_id, jsonb_build_object('instancia', v_c.instancia, 'resultado', p_resultado), v_me.tenant_id);
  return jsonb_build_object('status', p_resultado);
end $$;

-- situação do auto: EM_PRAZO_DE_DEFESA | SUSPENSO | DEFINITIVO | ANULADO | LANCADO
create or replace function app.situacao_auto(p_doc public.dfp_documentos, p_hoje date, p_prazo_defesa int) returns text
language sql stable security definer set search_path = ''
as $$ select case
  when exists (select 1 from public.dfp_auditoria a where a.entidade_id = p_doc.id and a.acao = 'MULTA_LANCADA') then 'LANCADO'
  when exists (select 1 from public.dfp_contencioso c where c.documento_id = p_doc.id and c.status = 'EM_ANALISE') then 'SUSPENSO'
  when exists (select 1 from public.dfp_contencioso c where c.documento_id = p_doc.id and c.status = 'PROCEDENTE') then 'ANULADO'
  when exists (select 1 from public.dfp_contencioso c where c.documento_id = p_doc.id) then 'DEFINITIVO'
  when p_doc.emitido_em::date + p_prazo_defesa < p_hoje then 'DEFINITIVO'
  else 'EM_PRAZO_DE_DEFESA' end $$;

create or replace function public.dfp_contencioso_painel() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_hoje date := app.hoje(v_me.tenant_id); v_t public.dfp_tenants;
        v_presc int; v_def int;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'contencioso', 'Contencioso e Pós-Autuação');
  select * into v_t from public.dfp_tenants where id = v_me.tenant_id;
  v_presc := coalesce((select (t.settings->>'prescricao_intercorrente_dias')::int from public.tenants t where t.slug = v_me.tenant_id), 1095);
  v_def := coalesce(nullif(v_t.canais->>'prazo_defesa_intimacao', '')::int, 30);
  return jsonb_build_object('prescricao_dias', v_presc, 'autos', coalesce((select jsonb_agg(x order by x->>'emitido_em' desc) from (
    select jsonb_build_object('documento_id', o.id, 'numero', o.numero_doc, 'razao', o.razao_social, 'emitido_em', o.emitido_em::date,
      'multa', coalesce(o.payload->>'multa', ''), 'situacao', app.situacao_auto(o, v_hoje, v_def),
      'processos', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'instancia', c.instancia, 'tipo', c.tipo, 'protocolo', c.protocolo,
           'status', c.status, 'suspende', c.suspende_exigibilidade, 'parado_dias', (v_hoje - c.ultima_movimentacao::date),
           'prescricao', case when c.status = 'EM_ANALISE' and v_hoje - c.ultima_movimentacao::date >= v_presc then 'PRESCRITO'
                              when c.status = 'EM_ANALISE' and v_hoje - c.ultima_movimentacao::date >= v_presc - 90 then 'ALERTA' end) order by c.instancia)
         from public.dfp_contencioso c where c.documento_id = o.id), '[]'::jsonb)) x
      from public.dfp_documentos o
     where o.tenant_id = v_me.tenant_id and o.tipo = 'AUTO DE INFRAÇÃO' and o.status_doc not in ('CANCELADO', 'RETIFICADO', 'RASCUNHO')
       and (v_me.role <> 'fiscal' or o.fiscal_id = v_me.id)
     order by o.emitido_em desc limit 300) q), '[]'::jsonb));
end $$;

-- gatilho para o sistema tributário: auto definitivo → evento "multa.definitiva" nos conectores (webhook assinado)
create or replace function public.dfp_contencioso_lancar(p_documento_id text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_doc public.dfp_documentos; v_t public.dfp_tenants; v_sit text; n int;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'contencioso', 'Contencioso e Pós-Autuação');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: lançamento restrito à chefia' using errcode = '42501'; end if;
  select * into v_doc from public.dfp_documentos o where o.id = p_documento_id and o.tenant_id = v_me.tenant_id;
  select * into v_t from public.dfp_tenants where id = v_me.tenant_id;
  v_sit := app.situacao_auto(v_doc, app.hoje(v_me.tenant_id), coalesce(nullif(v_t.canais->>'prazo_defesa_intimacao', '')::int, 30));
  if v_doc.id is null or v_sit <> 'DEFINITIVO' then raise exception 'DFP: só auto definitivo é lançado (situação: %)', coalesce(v_sit, 'não encontrado') using errcode = '22023'; end if;
  insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload)
  select v_me.tenant_id, c.id, 'multa.definitiva', v_doc.id,
         jsonb_build_object('evento', 'multa.definitiva', 'tenant_id', v_me.tenant_id, 'documento_id', v_doc.id, 'numero', v_doc.numero_doc,
                            'contribuinte', v_doc.razao_social, 'documento_fiscal', v_doc.cnpj, 'inscricao', v_doc.inscricao,
                            'valor', v_doc.payload->>'multa', 'data_fato', v_doc.data_fato, 'emitido_em', v_doc.emitido_em)
    from public.dfp_conectores c where c.tenant_id = v_me.tenant_id and c.ativo and ('multa.definitiva' = any(c.eventos) or 'multa.*' = any(c.eventos));
  get diagnostics n = row_count;
  perform app.auditar('MULTA_LANCADA', 'documento', v_doc.id, jsonb_build_object('conectores', n), v_me.tenant_id);
  return jsonb_build_object('eventos', n);
end $$;

-- =====================================================================
-- 6. ROTEIRIZAÇÃO & CAMPANHAS (roteirizacao_campanhas)
-- =====================================================================
create table if not exists public.dfp_campanhas (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  nome text not null check (length(nome) between 3 and 120),
  descricao text not null default '',
  total integer not null default 0,
  criado_por text not null,
  criado_em timestamptz not null default now()
);
select app.politicas_modulo('dfp_campanhas', 'roteirizacao_campanhas', '(select app.eh_chefia())');
alter table public.dfp_demandas add column if not exists campanha_id uuid references public.dfp_campanhas(id);

-- p: {nome, descricao, fiscais: [ids], alvos: [{razao, endereco, bairro, cnpj}]} — distribui em rodízio, sem depender de denúncia
create or replace function public.dfp_campanha_criar(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_id uuid; v_fis text[]; a jsonb; k int := 0; v_f public.dfp_servidores; v_did text;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'roteirizacao_campanhas', 'Roteirização e Campanhas');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: campanhas são criadas pela chefia' using errcode = '42501'; end if;
  select array_agg(s.id order by s.nome) into v_fis from public.dfp_servidores s
   where s.id in (select jsonb_array_elements_text(coalesce(p->'fiscais', '[]'::jsonb))) and s.tenant_id = v_me.tenant_id and s.ativo and not s.sandbox
     and s.role = 'fiscal' and (v_me.role in ('diretor', 'admin') or s.coord = v_me.coord);
  if coalesce(array_length(v_fis, 1), 0) = 0 then raise exception 'DFP: escolha ao menos um fiscal da sua equipe' using errcode = '22023'; end if;
  if jsonb_array_length(coalesce(p->'alvos', '[]'::jsonb)) not between 1 and 300 then raise exception 'DFP: informe de 1 a 300 alvos' using errcode = '22023'; end if;
  insert into public.dfp_campanhas (tenant_id, nome, descricao, criado_por) values (v_me.tenant_id, left(trim(p->>'nome'), 120), left(coalesce(p->>'descricao', ''), 500), v_me.id)
  returning id into v_id;
  for a in select * from jsonb_array_elements(p->'alvos') loop
    if length(trim(coalesce(a->>'razao', ''))) < 2 or length(trim(coalesce(a->>'endereco', ''))) < 3 then continue; end if;
    select * into v_f from public.dfp_servidores s where s.id = v_fis[1 + (k % array_length(v_fis, 1))];
    k := k + 1;
    v_did := 'camp_' || replace(v_id::text, '-', '') || '_' || k;
    insert into public.dfp_demandas (id, tenant_id, status, fiscal_id, fiscal_email, coordenacao, referencia_sei, razao_social, bairro, cnpj, campanha_id, payload)
    values (v_did, v_me.tenant_id, 'Cadastrada', v_f.id, v_f.email, v_f.coord, 'Campanha: ' || left(trim(p->>'nome'), 80), left(trim(a->>'razao'), 250),
            left(coalesce(a->>'bairro', ''), 80), upper(regexp_replace(coalesce(a->>'cnpj', ''), '[^0-9A-Za-z]', '', 'g')), v_id,
            jsonb_build_object('id', v_did, 'status', 'Cadastrada', 'fiscalId', v_f.id, 'coord', v_f.coord, 'canal', 'Campanha preventiva',
              'tipoAcao', '1ª Diligência', 'prioridade', 'Normal', 'referencia', 'Campanha: ' || left(trim(p->>'nome'), 80),
              'razaoSocial', left(trim(a->>'razao'), 250), 'endereco', left(trim(a->>'endereco'), 300), 'bairro', left(coalesce(a->>'bairro', ''), 80),
              'cnpj', coalesce(a->>'cnpj', ''), 'obsCoord', left(coalesce(p->>'descricao', ''), 500), 'dataCriacao', to_char(app.hoje(v_me.tenant_id), 'YYYY-MM-DD'),
              'fiscalizacao', coalesce(nullif(p->>'fiscalizacao', ''), 'posturas'), 'validacaoStatus', 'Pendente', 'docsFiscais', '[]'::jsonb, 'fotos', '[]'::jsonb));
  end loop;
  update public.dfp_campanhas set total = k where id = v_id;
  perform app.auditar('CAMPANHA_CRIADA', 'campanha', v_id::text, jsonb_build_object('nome', p->>'nome', 'demandas', k, 'fiscais', to_jsonb(v_fis)), v_me.tenant_id);
  return jsonb_build_object('id', v_id, 'demandas', k, 'fiscais', array_length(v_fis, 1));
end $$;

-- =====================================================================
-- Permissões e travas
-- =====================================================================
revoke all on function app.exigir_modulo(text, text, text) from public, anon, authenticated;
revoke all on function app.alvo_resolver(text, text, text, text, text, double precision, double precision) from public, anon, authenticated;
revoke all on function app.demandas_alvo() from public, anon, authenticated;
revoke all on function app.documentos_alvo() from public, anon, authenticated;
revoke all on function app.portal_doc(text) from public, anon, authenticated;
revoke all on function app.custodia_evento(text, uuid, text, text, text, text) from public, anon, authenticated;
revoke all on function app.situacao_auto(public.dfp_documentos, date, int) from public, anon, authenticated;
do $$
declare f text;
begin
  foreach f in array array['public.dfp_dossie(uuid, text, text, text)', 'public.dfp_registrar_ciencia(text, text, date, jsonb)',
      'public.dfp_edital_extrato(text, date)', 'public.dfp_portal_ativar(text, text)', 'public.dfp_portal_fila(text)',
      'public.dfp_portal_arquivo(uuid)', 'public.dfp_portal_decidir(uuid, boolean, text)', 'public.dfp_apreensao_registrar(jsonb)',
      'public.dfp_custodia_registrar(uuid, text, text, text)', 'public.dfp_lacre_registrar(jsonb)', 'public.dfp_lacre_atualizar(uuid, text, text)',
      'public.dfp_custodia_painel()', 'public.dfp_contencioso_registrar(text, text, date)', 'public.dfp_contencioso_decidir(uuid, text, text)',
      'public.dfp_contencioso_painel()', 'public.dfp_contencioso_lancar(text)', 'public.dfp_campanha_criar(jsonb)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
  -- portal público: o contribuinte usa só o token do QR (sem login)
  foreach f in array array['public.dfp_portal_consultar(text)', 'public.dfp_portal_enviar(text, text, text, text, integer, jsonb)'] loop
    execute format('revoke all on function %s from public', f);
    execute format('grant execute on function %s to anon, authenticated, service_role', f);
  end loop;
end $$;
select app.instalar_trava_sandbox();

notify pgrst, 'reload schema';
