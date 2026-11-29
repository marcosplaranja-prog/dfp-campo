-- =====================================================================
-- DFP Campo v2.3 — (1) verificação de assinaturas digitais no servidor, (2) aviso de entrega e confirmação
-- de recebimento dos e-mails oficiais, (3) sugestões da aba Leis por município.
-- Idempotente. Depende de 20261128000100_dfp_base.sql.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Assinaturas digitais: o PDF assinado só entra depois que o SERVIDOR confere a assinatura
-- ---------------------------------------------------------------------
alter table public.dfp_documentos add column if not exists assinatura_status text
  check (assinatura_status is null or assinatura_status in ('VALIDA', 'VALIDA_SEM_CADEIA', 'INVALIDA', 'SEM_ASSINATURA'));
alter table public.dfp_documentos add column if not exists assinatura_assinante text;
alter table public.dfp_documentos add column if not exists assinatura_data timestamptz;
alter table public.dfp_documentos add column if not exists assinatura_verificada_em timestamptz;

-- Registro de cada verificação (aceita ou recusada), só acrescenta
create table if not exists public.dfp_verificacoes_assinatura (
  id bigint generated always as identity primary key,
  tenant_id text not null references public.dfp_tenants(id),
  documento_id text not null,
  numero_doc text not null,
  arquivo_path text,
  hash_arquivo_sha256 text not null check (hash_arquivo_sha256 ~ '^[0-9a-f]{64}$'),
  status text not null check (status in ('VALIDA', 'VALIDA_SEM_CADEIA', 'INVALIDA', 'SEM_ASSINATURA')),
  aceito boolean not null,
  resultado jsonb not null default '{}'::jsonb,
  servidor_id text,
  verificado_em timestamptz not null default now(),
  hash_registro_sha256 text
);
create index if not exists dfp_verificacoes_assinatura_doc_idx on public.dfp_verificacoes_assinatura (tenant_id, documento_id, verificado_em desc);
create index if not exists dfp_verificacoes_assinatura_hash_idx on public.dfp_verificacoes_assinatura (hash_arquivo_sha256);

create or replace function app.verificacao_assinatura_hash() returns trigger
language plpgsql set search_path = ''
as $$ begin
  new.verificado_em := now();
  new.hash_registro_sha256 := app.sha256_hex(concat_ws('|', new.tenant_id, new.documento_id, new.numero_doc, new.hash_arquivo_sha256,
    new.status, new.aceito::text, new.servidor_id, to_char(new.verificado_em at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US'), new.resultado::text));
  return new;
end $$;
drop trigger if exists dfp_verificacoes_assinatura_hash on public.dfp_verificacoes_assinatura;
create trigger dfp_verificacoes_assinatura_hash before insert on public.dfp_verificacoes_assinatura
  for each row execute function app.verificacao_assinatura_hash();
drop trigger if exists dfp_verificacoes_assinatura_imutavel on public.dfp_verificacoes_assinatura;
create trigger dfp_verificacoes_assinatura_imutavel before update or delete on public.dfp_verificacoes_assinatura
  for each row execute function app.bloquear_alteracao();

-- O app não anexa mais PDF assinado direto: quem anexa é a Edge Function "verificar-assinatura", depois de conferir.
revoke execute on function public.dfp_anexar_pdf_assinado(text, text, text) from public, anon, authenticated;

-- Chamada SOMENTE pela Edge Function (service_role). Repete as regras de permissão do antigo RPC para o usuário informado.
create or replace function public.dfp_srv_registrar_assinatura(
  p_auth_uid uuid, p_documento_id text, p_pdf_path text, p_hash_sha256 text, p_status text, p_resultado jsonb,
  p_assinante text, p_data_assinatura timestamptz)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores; v_d public.dfp_documentos; v_owner text; v_aceito boolean; v_id bigint;
begin
  select * into v_me from public.dfp_servidores s where s.auth_user_id = p_auth_uid and s.ativo;
  if v_me.id is null then raise exception 'DFP: servidor não encontrado' using errcode = '42501'; end if;
  select * into v_d from public.dfp_documentos d where d.id = p_documento_id and d.tenant_id = v_me.tenant_id;
  if v_d.id is null then raise exception 'DFP: documento não encontrado'; end if;
  if v_d.fiscal_id is distinct from v_me.id and v_me.role not in ('coordenador', 'diretor', 'admin') then
    raise exception 'DFP: sem permissão' using errcode = '42501';
  end if;
  if v_d.status_doc in ('CANCELADO', 'RETIFICADO') then raise exception 'DFP: documento cancelado/retificado'; end if;
  if p_pdf_path not like v_me.tenant_id || '/%' then raise exception 'DFP: caminho inválido'; end if;
  select o.owner_id into v_owner from storage.objects o where o.bucket_id = 'dfp-documentos' and o.name = p_pdf_path;
  if v_owner is null or v_owner <> p_auth_uid::text then raise exception 'DFP: PDF assinado não encontrado no armazenamento' using errcode = '42501'; end if;
  if lower(p_hash_sha256) !~ '^[0-9a-f]{64}$' then raise exception 'DFP: hash inválido'; end if;
  if p_status not in ('VALIDA', 'VALIDA_SEM_CADEIA', 'INVALIDA', 'SEM_ASSINATURA') then raise exception 'DFP: status inválido'; end if;
  v_aceito := p_status in ('VALIDA', 'VALIDA_SEM_CADEIA') and v_d.pdf_assinado_path is null;

  insert into public.dfp_verificacoes_assinatura (tenant_id, documento_id, numero_doc, arquivo_path, hash_arquivo_sha256, status, aceito, resultado, servidor_id)
  values (v_d.tenant_id, v_d.id, v_d.numero_doc, p_pdf_path, lower(p_hash_sha256), p_status, v_aceito, coalesce(p_resultado, '{}'::jsonb), v_me.id)
  returning id into v_id;
  perform app.auditar(case when v_aceito then 'ASSINATURA_ACEITA' else 'ASSINATURA_RECUSADA' end, 'documento', v_d.numero_doc,
    jsonb_build_object('verificacao_id', v_id, 'status', p_status, 'hash_sha256', lower(p_hash_sha256), 'assinante', left(coalesce(p_assinante, ''), 160)), v_d.tenant_id);

  if v_aceito then
    update public.dfp_documentos set pdf_assinado_path = p_pdf_path, hash_pdf_assinado_sha256 = lower(p_hash_sha256),
           assinado_govbr = true, assinatura_status = p_status, assinatura_assinante = left(coalesce(p_assinante, ''), 160),
           assinatura_data = p_data_assinatura, assinatura_verificada_em = now(),
           status_doc = case when status_doc = 'EMITIDO' then 'ASSINADO' else status_doc end
     where id = v_d.id;
  end if;
  return jsonb_build_object('aceito', v_aceito, 'verificacao_id', v_id,
    'motivo', case when not v_aceito and v_d.pdf_assinado_path is not null then 'ja_existe_versao_assinada' end);
end $$;
revoke execute on function public.dfp_srv_registrar_assinatura(uuid, text, text, text, text, jsonb, text, timestamptz) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 2. E-mail oficial: eventos de entrega (provedor) e confirmação de recebimento (contribuinte)
-- ---------------------------------------------------------------------
create table if not exists public.dfp_comunicacoes_eventos (
  id bigint generated always as identity primary key,
  tenant_id text not null references public.dfp_tenants(id),
  comunicacao_id bigint not null references public.dfp_comunicacoes(id),
  documento_id text,
  tipo text not null check (tipo in ('ENVIO_ACEITO', 'ENTREGUE', 'ATRASADO', 'DEVOLVIDO', 'RECLAMACAO', 'FALHA', 'RECEBIMENTO_CONFIRMADO')),
  origem text not null check (origem in ('PROVEDOR', 'CONTRIBUINTE')),
  id_externo text unique,
  ocorrido_em timestamptz not null default now(),
  registrado_em timestamptz not null default now(),
  detalhes jsonb not null default '{}'::jsonb,
  hash_registro_sha256 text
);
create index if not exists dfp_comunicacoes_eventos_com_idx on public.dfp_comunicacoes_eventos (comunicacao_id, ocorrido_em);
create index if not exists dfp_comunicacoes_eventos_doc_idx on public.dfp_comunicacoes_eventos (tenant_id, documento_id);

create or replace function app.comunicacao_evento_hash() returns trigger
language plpgsql set search_path = ''
as $$ begin
  new.registrado_em := now();
  new.hash_registro_sha256 := app.sha256_hex(concat_ws('|', new.tenant_id, new.comunicacao_id::text, new.documento_id, new.tipo, new.origem,
    new.id_externo, to_char(new.ocorrido_em at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US'),
    to_char(new.registrado_em at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US'), new.detalhes::text));
  return new;
end $$;
drop trigger if exists dfp_comunicacoes_eventos_hash on public.dfp_comunicacoes_eventos;
create trigger dfp_comunicacoes_eventos_hash before insert on public.dfp_comunicacoes_eventos
  for each row execute function app.comunicacao_evento_hash();
drop trigger if exists dfp_comunicacoes_eventos_imutavel on public.dfp_comunicacoes_eventos;
create trigger dfp_comunicacoes_eventos_imutavel before update or delete on public.dfp_comunicacoes_eventos
  for each row execute function app.bloquear_alteracao();

create or replace function app.comunicacao_evento_auditar() returns trigger
language plpgsql security definer set search_path = ''
as $$ begin
  perform app.auditar('EMAIL_' || new.tipo, 'documento', coalesce((select c.numero_doc from public.dfp_comunicacoes c where c.id = new.comunicacao_id), new.documento_id),
    jsonb_build_object('comunicacao_id', new.comunicacao_id, 'evento_id', new.id, 'origem', new.origem, 'hash', new.hash_registro_sha256), new.tenant_id);
  return null;
end $$;
drop trigger if exists dfp_comunicacoes_eventos_auditar on public.dfp_comunicacoes_eventos;
create trigger dfp_comunicacoes_eventos_auditar after insert on public.dfp_comunicacoes_eventos
  for each row execute function app.comunicacao_evento_auditar();

-- Tokens do link "Confirmar recebimento": só o resumo SHA-256 fica no banco; uso único; validade de 60 dias
create table if not exists public.dfp_comunicacoes_tokens (
  token_sha256 text primary key check (token_sha256 ~ '^[0-9a-f]{64}$'),
  tenant_id text not null references public.dfp_tenants(id),
  comunicacao_id bigint not null references public.dfp_comunicacoes(id),
  documento_id text not null,
  criado_em timestamptz not null default now(),
  expira_em timestamptz not null default now() + interval '60 days',
  usado_em timestamptz
);

-- ---------------------------------------------------------------------
-- 3. Sugestões de pesquisa da aba Leis: por município (nada de norma de um município no código)
-- ---------------------------------------------------------------------
alter table public.dfp_tenants add column if not exists sugestoes_legislacao jsonb not null default '{}'::jsonb;

create or replace function app.sugestoes_validas(p jsonb) returns boolean
language sql immutable set search_path = ''
as $$
  select jsonb_typeof(p) = 'object'
     and not exists (select 1 from jsonb_object_keys(p) k where k not in ('consulta', 'multas'))
     and coalesce((select bool_and(jsonb_typeof(v) = 'array' and jsonb_array_length(v) <= 8
                     and not exists (select 1 from jsonb_array_elements(v) e
                                      where jsonb_typeof(e) <> 'string' or length(e #>> '{}') not between 3 and 140))
                   from jsonb_each(p) as x(k, v)), true)
$$;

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
  if p ? 'sugestoes_legislacao' and not app.sugestoes_validas(p->'sugestoes_legislacao') then
    raise exception 'DFP: sugestões inválidas (até 8 por lista, de 3 a 140 caracteres cada)';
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
    sugestoes_legislacao = case when jsonb_typeof(p->'sugestoes_legislacao') = 'object' then p->'sugestoes_legislacao' else sugestoes_legislacao end,
    updated_at = now()
  where id = v_me.tenant_id;
  perform app.auditar('TENANT_ATUALIZADO', 'tenant', v_me.tenant_id, p - 'identidade', v_me.tenant_id);
  return jsonb_build_object('status', 'ok');
end $$;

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
                                 'demonstracao', t.demonstracao, 'sugestoes_legislacao', t.sugestoes_legislacao),
    'coordenacoes', coalesce((select jsonb_agg(c.nome order by c.ordem, c.nome) from public.dfp_coordenacoes c where c.tenant_id = v.tenant_id), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------------
-- 4. Validador público: inclui o resultado da verificação da assinatura e a ciência eletrônica
-- ---------------------------------------------------------------------
create or replace function public.dfp_validar_documento(p_numero text, p_codigo text, p_ip text default null, p_municipio text default null)
returns jsonb language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_num text := upper(trim(coalesce(p_numero, '')));
  v_cod text := upper(regexp_replace(coalesce(p_codigo, ''), '[^A-Za-z0-9]', '', 'g'));
  v_ip text := left(coalesce(p_ip, ''), 64);
  v_mun text := nullif(lower(trim(coalesce(p_municipio, ''))), '');
  v_falhas integer; v_falhas_ip integer := 0; v_d public.dfp_documentos; v_t public.dfp_tenants; v_novo text;
  v_ciencia timestamptz; v_entregue timestamptz;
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
  select min(e.ocorrido_em) filter (where e.tipo = 'RECEBIMENTO_CONFIRMADO'), min(e.ocorrido_em) filter (where e.tipo = 'ENTREGUE')
    into v_ciencia, v_entregue
    from public.dfp_comunicacoes_eventos e where e.tenant_id = v_d.tenant_id and e.documento_id = v_d.id;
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
    'assinatura_status', v_d.assinatura_status,
    'assinatura_assinante', v_d.assinatura_assinante,
    'assinatura_data', v_d.assinatura_data,
    'assinatura_verificada_em', v_d.assinatura_verificada_em,
    'entregue_em', v_entregue,
    'ciencia_eletronica_em', v_ciencia,
    'retificado_por', v_novo,
    'cancelado_em', v_d.cancelado_em,
    'pdf_disponivel', v_d.pdf_path is not null);
end $$;
revoke execute on function public.dfp_validar_documento(text, text, text, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 5. RLS e permissões
-- ---------------------------------------------------------------------
do $$
declare t text; p record;
begin
  foreach t in array array['dfp_verificacoes_assinatura', 'dfp_comunicacoes_eventos', 'dfp_comunicacoes_tokens'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from anon, authenticated', t);
    for p in select policyname from pg_policies where schemaname = 'public' and tablename = t loop
      execute format('drop policy %I on public.%I', p.policyname, t);
    end loop;
  end loop;
end $$;

create policy dfp_verificacoes_assinatura_select on public.dfp_verificacoes_assinatura for select to authenticated using (
  tenant_id = (select app.tenant_atual()) and ((select app.eh_chefia())
    or exists (select 1 from public.dfp_documentos d where d.id = documento_id and d.fiscal_id = (select app.servidor_id_atual()))));
create policy dfp_comunicacoes_eventos_select on public.dfp_comunicacoes_eventos for select to authenticated using (
  tenant_id = (select app.tenant_atual()) and ((select app.eh_chefia())
    or exists (select 1 from public.dfp_comunicacoes c where c.id = comunicacao_id and c.servidor_id = (select app.servidor_id_atual()))));
grant select on public.dfp_verificacoes_assinatura, public.dfp_comunicacoes_eventos to authenticated;
-- dfp_comunicacoes_tokens: sem acesso pelo app (somente Edge Functions)

revoke all on function app.verificacao_assinatura_hash() from public, anon, authenticated;
revoke all on function app.comunicacao_evento_hash() from public, anon, authenticated;
revoke all on function app.comunicacao_evento_auditar() from public, anon, authenticated;
revoke all on function app.sugestoes_validas(jsonb) from public, anon, authenticated;
grant execute on function public.dfp_srv_registrar_assinatura(uuid, text, text, text, text, jsonb, text, timestamptz) to service_role;
grant execute on function public.dfp_validar_documento(text, text, text, text) to service_role;

notify pgrst, 'reload schema';
