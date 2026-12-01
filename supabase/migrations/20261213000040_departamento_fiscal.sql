-- =====================================================================
-- DFP Campo 2.13.1 — DEPARTAMENTO DO FISCAL ("as demandas são só do departamento vinculado ao fiscal; o fiscal não escolhe")
--   "Departamento" = fiscalização do município (tenant_fiscalizacoes: posturas, obras, meio ambiente, vigilância sanitária…).
--   1. dfp_servidores.fiscalizacao_tipo_key: departamento do servidor (fiscalização ATIVA do município, validada por gatilho).
--      Só a chefia (coordenador da própria equipe, direção, admin) altera — RPC dfp_servidor_definir_departamento ou o
--      cadastro do admin (dfp_admin_salvar_servidor, campo "fiscalizacao"). Toda alteração é auditada
--      (SERVIDOR_DEPARTAMENTO_ALTERADO) e as demandas EM ABERTO do fiscal acompanham o novo departamento — ajuste do
--      sistema que NÃO muda a versão da ficha (o aparelho do fiscal sem sinal não recebe "conflito" por isso).
--   2. Demandas: com fiscal designado, o departamento da demanda é o do fiscal (o "fiscalizacao" do payload é ignorado);
--      sem fiscal (fila geral da chefia) vale o informado pela chefia, senão o da chefia. Redistribuir para fiscal de outro
--      departamento muda o departamento da demanda (auditado: DEMANDA_DEPARTAMENTO_ALTERADO). A CONCLUÍDA guarda o
--      departamento da época (validar ou corrigir não a move).
--   3. Leitura: o fiscal já só lê as PRÓPRIAS demandas (política dfp_demandas_select) e as em aberto estão sempre no
--      departamento dele; as próprias concluídas de outro departamento continuam visíveis (devolvidas pela chefia esperam
--      correção dele). Nas leituras que cruzam fiscais (histórico do contribuinte e dossiê), só o departamento dele; no
--      dossiê, documento de outro departamento aparece só com o mínimo (tipo, número, data, situação).
--      A chefia continua vendo todos os departamentos (com os chips de contexto).
--   Município SEM o módulo multi_fiscalizacoes ou com UMA fiscalização ativa: comportamento idêntico ao da 2.13
--   (o departamento fica gravado no servidor, mas não restringe nada nem altera as demandas).
-- Idempotente. Ordem dos gatilhos BEFORE de dfp_demandas (alfabética): antes_gravar → fase4 → fiscalizacao → zalvo.
-- =====================================================================

-- 1. Coluna do servidor (a carga inicial roda só na primeira aplicação) -----------------------------------------------
select set_config('dfp.departamento_carga', case when exists (
  select 1 from information_schema.columns
   where table_schema = 'public' and table_name = 'dfp_servidores' and column_name = 'fiscalizacao_tipo_key') then 'nao' else 'sim' end, false);
alter table public.dfp_servidores add column if not exists fiscalizacao_tipo_key text not null default 'posturas';
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'dfp_servidores_fiscalizacao_fk') then
    alter table public.dfp_servidores add constraint dfp_servidores_fiscalizacao_fk
      foreign key (fiscalizacao_tipo_key) references public.fiscalizacao_tipos(key);
  end if;
end $$;
create index if not exists dfp_demandas_departamento_idx on public.dfp_demandas (tenant_id, fiscalizacao_tipo_key, fiscal_id);

-- 2. Utilitários ----------------------------------------------------------------------------------------------------
-- fiscalização ativa no município (slug do cadastro operacional)
create or replace function app.fiscalizacao_ativa(p_tenant text, p_key text) returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.tenant_fiscalizacoes f join public.tenants t on t.id = f.tenant_id
                      where t.slug = p_tenant and f.tipo_key = p_key and f.ativo) $$;

-- o município tem alguma fiscalização ativa cadastrada (municípios sem cadastro comercial não validam)
create or replace function app.tem_fiscalizacoes(p_tenant text) returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.tenant_fiscalizacoes f join public.tenants t on t.id = f.tenant_id
                      where t.slug = p_tenant and f.ativo) $$;

-- fiscalização padrão do município: a padrão do catálogo (Posturas) se ativa; senão a primeira ativa pela ordem
create or replace function app.fiscalizacao_padrao(p_tenant text) returns text
language sql stable security definer set search_path = ''
as $$ select coalesce((select f.tipo_key from public.tenant_fiscalizacoes f join public.tenants t on t.id = f.tenant_id
                         join public.fiscalizacao_tipos ft on ft.key = f.tipo_key
                        where t.slug = p_tenant and f.ativo order by ft.is_default desc, ft.ordem, f.tipo_key limit 1), 'posturas') $$;

-- departamento restringe? Só com o módulo multi_fiscalizacoes E mais de uma fiscalização ativa (mesma regra dos chips do app)
create or replace function app.departamento_restrito(p_tenant text) returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce((select (select count(*) from public.tenant_fiscalizacoes f where f.tenant_id = t.id and f.ativo) > 1
                               and coalesce((app.modulo_efetivo(t.id, 'multi_fiscalizacoes')->>'enabled')::boolean, false)
                          from public.tenants t where t.slug = p_tenant), false) $$;

-- sessão: departamento do servidor e se ele é um FISCAL restrito ao departamento (usados na política de leitura)
create or replace function app.departamento_atual() returns text
language sql stable security definer set search_path = ''
as $$ select s.fiscalizacao_tipo_key from public.dfp_servidores s where s.auth_user_id = auth.uid() and s.ativo limit 1 $$;

create or replace function app.fiscal_restrito_departamento() returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce((select s.role = 'fiscal' and app.departamento_restrito(s.tenant_id)
                         from public.dfp_servidores s where s.auth_user_id = auth.uid() and s.ativo limit 1), false) $$;

-- 3. Gatilhos do servidor: validação, só a chefia altera, auditoria e demandas em aberto acompanham ---------------------
create or replace function app.servidores_departamento_antes() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores;
begin
  new.fiscalizacao_tipo_key := lower(btrim(coalesce(new.fiscalizacao_tipo_key, '')));
  if tg_op = 'INSERT' then
    -- cadastro sem departamento válido (ex.: padrão 'posturas' num município só de Obras) recebe a fiscalização padrão
    if new.fiscalizacao_tipo_key = '' or (app.tem_fiscalizacoes(new.tenant_id) and not app.fiscalizacao_ativa(new.tenant_id, new.fiscalizacao_tipo_key)) then
      new.fiscalizacao_tipo_key := app.fiscalizacao_padrao(new.tenant_id);
    end if;
    return new;
  end if;
  if new.fiscalizacao_tipo_key is not distinct from old.fiscalizacao_tipo_key then return new; end if;
  -- pelo app: só a chefia do mesmo município (o próprio fiscal nunca altera o seu departamento)
  if auth.uid() is not null then
    select * into v_me from public.dfp_servidores s where s.auth_user_id = auth.uid() and s.ativo limit 1;
    if v_me.id is null or v_me.role not in ('coordenador', 'diretor', 'admin') or v_me.tenant_id <> new.tenant_id or v_me.sandbox then
      raise exception 'DFP: o departamento (fiscalização) do servidor é definido pela chefia' using errcode = '42501';
    end if;
  end if;
  if new.fiscalizacao_tipo_key = '' or (app.tem_fiscalizacoes(new.tenant_id) and not app.fiscalizacao_ativa(new.tenant_id, new.fiscalizacao_tipo_key)) then
    raise exception 'DFP: escolha uma fiscalização ativa do município para o departamento do servidor' using errcode = '22023';
  end if;
  return new;
end $$;
drop trigger if exists dfp_servidores_departamento_antes on public.dfp_servidores;
create trigger dfp_servidores_departamento_antes before insert or update on public.dfp_servidores
  for each row execute function app.servidores_departamento_antes();

create or replace function app.servidores_departamento_depois() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_n integer := 0;
begin
  -- com o departamento restringindo, as demandas EM ABERTO do fiscal vão com ele (a concluída guarda o departamento da época)
  -- (ajuste do sistema: dfp.departamento_sync faz o gatilho da demanda manter versão, data e autor da última edição)
  if app.departamento_restrito(new.tenant_id) then
    perform set_config('dfp.departamento_sync', '1', true);
    update public.dfp_demandas d set payload = coalesce(d.payload, '{}'::jsonb) || jsonb_build_object('fiscalizacao', new.fiscalizacao_tipo_key)
     where d.fiscal_id = new.id and d.tenant_id = new.tenant_id and d.status <> 'Concluída'
       and d.fiscalizacao_tipo_key is distinct from new.fiscalizacao_tipo_key;
    get diagnostics v_n = row_count;
    perform set_config('dfp.departamento_sync', '', true);
  end if;
  perform set_config('dfp.departamento_movidas', v_n::text, true);
  perform app.auditar('SERVIDOR_DEPARTAMENTO_ALTERADO', 'servidor', new.id,
    jsonb_build_object('de', old.fiscalizacao_tipo_key, 'para', new.fiscalizacao_tipo_key, 'demandas_movidas', v_n,
                       'motivo', nullif(left(coalesce(current_setting('dfp.departamento_motivo', true), ''), 300), '')), new.tenant_id);
  return null;
end $$;
drop trigger if exists dfp_servidores_departamento_depois on public.dfp_servidores;
create trigger dfp_servidores_departamento_depois after update on public.dfp_servidores
  for each row when (old.fiscalizacao_tipo_key is distinct from new.fiscalizacao_tipo_key)
  execute function app.servidores_departamento_depois();

-- 4. Gatilho da demanda: o departamento segue o fiscal designado ------------------------------------------------------
create or replace function app.demandas_departamento() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_key text; v_chefia text;
begin
  -- ajuste feito pelo sistema (departamento acompanhando o fiscal remanejado / alinhamento): não é edição da ficha — mantém
  -- versão, data e autor da última edição; senão toda edição feita sem sinal pelo fiscal voltaria como "conflito"
  if tg_op = 'UPDATE' and coalesce(current_setting('dfp.departamento_sync', true), '') = '1' then
    new.versao := old.versao; new.updated_at := old.updated_at; new.atualizado_por := old.atualizado_por;
  end if;
  if not app.departamento_restrito(new.tenant_id) then return new; end if;   -- 2.13: nada muda
  if coalesce(new.fiscal_id, '') <> '' then
    if tg_op = 'UPDATE' and old.status = 'Concluída' and new.status = 'Concluída' and new.fiscal_id is not distinct from old.fiscal_id
       and coalesce(old.fiscalizacao_tipo_key, '') <> '' then
      -- concluída (validação, devolução, correção da devolvida): guarda o departamento da época
      v_key := old.fiscalizacao_tipo_key;
    else
      select s.fiscalizacao_tipo_key into v_key from public.dfp_servidores s where s.id = new.fiscal_id and s.tenant_id = new.tenant_id;
    end if;
  end if;
  if v_key is null then
    -- fila geral (sem fiscal): vale o informado pela chefia (o gatilho fase4 já leu o payload); na criação sem informação,
    -- o departamento de quem cria (chefia); sem sessão (importação/sistema), a fiscalização padrão do município
    v_key := new.fiscalizacao_tipo_key;
    if tg_op = 'INSERT' and coalesce(new.payload->>'fiscalizacao', '') = '' then
      select s.fiscalizacao_tipo_key into v_chefia from public.dfp_servidores s where s.auth_user_id = auth.uid() and s.ativo limit 1;
      v_key := case when app.fiscalizacao_ativa(new.tenant_id, v_chefia) then v_chefia else app.fiscalizacao_padrao(new.tenant_id) end;
    end if;
    if (tg_op = 'INSERT' or v_key is distinct from old.fiscalizacao_tipo_key) and not app.fiscalizacao_ativa(new.tenant_id, v_key) then
      raise exception 'DFP: fiscalização "%" inválida ou inativa no município', v_key using errcode = '22023';
    end if;
  end if;
  new.fiscalizacao_tipo_key := v_key;
  if new.payload->>'fiscalizacao' is distinct from v_key then
    new.payload := coalesce(new.payload, '{}'::jsonb) || jsonb_build_object('fiscalizacao', v_key);
  end if;
  return new;
end $$;
drop trigger if exists dfp_demandas_fiscalizacao on public.dfp_demandas;
create trigger dfp_demandas_fiscalizacao before insert or update on public.dfp_demandas
  for each row execute function app.demandas_departamento();

create or replace function app.demandas_departamento_auditar() returns trigger
language plpgsql security definer set search_path = ''
as $$ begin
  perform app.auditar('DEMANDA_DEPARTAMENTO_ALTERADO', 'demanda', new.id,
    jsonb_build_object('de', old.fiscalizacao_tipo_key, 'para', new.fiscalizacao_tipo_key,
                       'fiscal_anterior', nullif(old.fiscal_id, ''), 'fiscal', nullif(new.fiscal_id, '')), new.tenant_id);
  return null;
end $$;
drop trigger if exists dfp_demandas_departamento_auditar on public.dfp_demandas;
create trigger dfp_demandas_departamento_auditar after update on public.dfp_demandas
  for each row when (old.fiscalizacao_tipo_key is distinct from new.fiscalizacao_tipo_key)
  execute function app.demandas_departamento_auditar();

-- 5. Alinhamento (carga inicial e manutenção): demandas EM ABERTO acompanham o departamento do fiscal designado ----------
create or replace function app.departamento_alinhar(p_tenant text default null) returns integer
language plpgsql security definer set search_path = ''
as $$
declare v_n integer;
begin
  perform set_config('dfp.departamento_sync', '1', true);   -- ajuste do sistema: a versão das fichas não muda
  update public.dfp_demandas d set payload = coalesce(d.payload, '{}'::jsonb) || jsonb_build_object('fiscalizacao', s.fiscalizacao_tipo_key)
    from public.dfp_servidores s
   where s.id = d.fiscal_id and s.tenant_id = d.tenant_id and (p_tenant is null or d.tenant_id = p_tenant)
     and d.status <> 'Concluída' and d.fiscalizacao_tipo_key is distinct from s.fiscalizacao_tipo_key
     and app.departamento_restrito(d.tenant_id);
  get diagnostics v_n = row_count;
  perform set_config('dfp.departamento_sync', '', true);
  return v_n;
end $$;

-- carga inicial: cada servidor recebe a fiscalização ATIVA mais frequente nas suas demandas (em aberto primeiro);
-- sem histórico, a fiscalização padrão do município. Depois, alinha as demandas em aberto (só onde o departamento restringe).
create or replace function app.departamento_carga_inicial() returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_s integer; v_d integer; v_aud bigint := coalesce((select max(a.id) from public.dfp_auditoria a), 0);
begin
  perform set_config('dfp.departamento_motivo', 'carga inicial da versão 2.13.1 (fiscalização mais frequente nas demandas do servidor)', true);
  update public.dfp_servidores s set fiscalizacao_tipo_key = x.k, updated_at = now()
    from (select s2.id,
                 coalesce((select d.fiscalizacao_tipo_key from public.dfp_demandas d
                            where d.fiscal_id = s2.id and d.tenant_id = s2.tenant_id and app.fiscalizacao_ativa(s2.tenant_id, d.fiscalizacao_tipo_key)
                            group by d.fiscalizacao_tipo_key
                            order by count(*) filter (where d.status <> 'Concluída') desc, count(*) desc,
                                     (select ft.ordem from public.fiscalizacao_tipos ft where ft.key = d.fiscalizacao_tipo_key), d.fiscalizacao_tipo_key
                            limit 1),
                          app.fiscalizacao_padrao(s2.tenant_id)) as k
            from public.dfp_servidores s2) x
   where x.id = s.id and s.fiscalizacao_tipo_key is distinct from x.k;
  get diagnostics v_s = row_count;
  perform set_config('dfp.departamento_motivo', '', true);
  perform app.departamento_alinhar(null);
  -- demandas que mudaram de departamento (acompanhando o fiscal ou no alinhamento), contadas pela auditoria desta carga
  select count(*) into v_d from public.dfp_auditoria a where a.id > v_aud and a.acao = 'DEMANDA_DEPARTAMENTO_ALTERADO';
  return jsonb_build_object('servidores', v_s, 'demandas_alinhadas', v_d);
end $$;

do $$
declare r jsonb;
begin
  if current_setting('dfp.departamento_carga', true) = 'sim' then
    r := app.departamento_carga_inicial();
    raise notice 'DFP 2.13.1: departamento do fiscal — % servidor(es) receberam o departamento pelas próprias demandas; % demanda(s) em aberto acompanharam o fiscal',
      r->>'servidores', r->>'demandas_alinhadas';
  end if;
end $$;
select set_config('dfp.departamento_carga', '', false);

-- 6. Leitura da tabela: SEM política extra. A política-base (dfp_demandas_select) já limita o fiscal às PRÓPRIAS demandas,
--    e as em aberto acompanham o departamento dele; uma política restritiva por departamento só esconderia do fiscal as
--    próprias concluídas de outro departamento — inclusive as devolvidas como "Não Validada", que esperam correção dele (e
--    dfp_salvar_demanda, que respeita a RLS, cairia no INSERT com chave duplicada). Revisão independente da 2.13.1.
drop policy if exists dfp_demandas_departamento on public.dfp_demandas;

-- 7. RPC da chefia: definir o departamento de um servidor -------------------------------------------------------------
create or replace function public.dfp_servidor_definir_departamento(p_servidor_id text, p_fiscalizacao text, p_motivo text default null)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_s public.dfp_servidores;
        v_key text := lower(btrim(coalesce(p_fiscalizacao, ''))); v_n integer;
begin
  if v_me.role not in ('coordenador', 'diretor', 'admin') then
    raise exception 'DFP: o departamento (fiscalização) do servidor é definido pela chefia' using errcode = '42501';
  end if;
  select * into v_s from public.dfp_servidores s where s.id = p_servidor_id and s.tenant_id = v_me.tenant_id for update;
  if v_s.id is null then raise exception 'DFP: servidor não encontrado' using errcode = '22023'; end if;
  if v_me.role = 'coordenador' and v_s.id <> v_me.id and (v_s.role <> 'fiscal' or v_s.coord is distinct from v_me.coord) then
    raise exception 'DFP: o coordenador define o departamento só dos fiscais da própria coordenação' using errcode = '42501';
  end if;
  if not app.fiscalizacao_ativa(v_me.tenant_id, v_key) then
    raise exception 'DFP: escolha uma fiscalização ativa do município' using errcode = '22023';
  end if;
  if v_s.fiscalizacao_tipo_key = v_key then
    return jsonb_build_object('status', 'ok', 'alterado', false, 'servidor_id', v_s.id, 'fiscalizacao', v_key, 'demandas_movidas', 0);
  end if;
  perform set_config('dfp.departamento_motivo', left(btrim(coalesce(p_motivo, '')), 300), true);
  perform set_config('dfp.departamento_movidas', '0', true);
  update public.dfp_servidores set fiscalizacao_tipo_key = v_key, updated_at = now() where id = v_s.id;
  v_n := coalesce(nullif(current_setting('dfp.departamento_movidas', true), '')::integer, 0);
  perform set_config('dfp.departamento_motivo', '', true);
  return jsonb_build_object('status', 'ok', 'alterado', true, 'servidor_id', v_s.id, 'de', v_s.fiscalizacao_tipo_key,
                            'fiscalizacao', v_key, 'demandas_movidas', v_n);
end $$;

-- 8. Cadastro do admin: aceita "fiscalizacao" (departamento); sem o campo, mantém o atual (novo: a padrão do município) ----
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
  v_fisc text := nullif(lower(btrim(coalesce(p->>'fiscalizacao', p->>'fiscalizacao_tipo_key', ''))), '');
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
  -- só a TROCA de departamento exige fiscalização ativa: o app manda o departamento atual em toda edição (e-mail, perfil,
  -- coordenação) e o servidor de uma fiscalização desativada precisa continuar editável
  if v_fisc is not null and v_fisc is distinct from v_old.fiscalizacao_tipo_key and not app.fiscalizacao_ativa(v_me.tenant_id, v_fisc) then
    raise exception 'DFP: escolha uma fiscalização ativa do município' using errcode = '22023';
  end if;
  if v_old.id is not null then
    if v_old.tenant_id <> v_me.tenant_id then raise exception 'DFP: servidor de outro município' using errcode = '42501'; end if;
    if v_old.role = 'admin' and v_role <> 'admin' then
      select count(*) into v_admins from public.dfp_servidores where tenant_id = v_me.tenant_id and role = 'admin' and ativo;
      if v_admins <= 1 then raise exception 'DFP: mantenha pelo menos 1 administrador ativo'; end if;
    end if;
    perform set_config('dfp.departamento_motivo', 'cadastro do servidor (administração)', true);
    update public.dfp_servidores set
      nome = coalesce(nullif(upper(trim(p->>'nome')), ''), nome),
      matricula = coalesce(nullif(trim(p->>'matricula'), ''), matricula),
      email = v_email, coord = coalesce(nullif(v_coord, ''), coord), role = v_role,
      fiscalizacao_tipo_key = coalesce(v_fisc, fiscalizacao_tipo_key), updated_at = now()
    where id = v_old.id;
    perform set_config('dfp.departamento_motivo', '', true);
  else
    v_id := coalesce(v_id, 'u_' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 12));
    if coalesce(trim(p->>'nome'), '') = '' then raise exception 'DFP: nome obrigatório'; end if;
    insert into public.dfp_servidores (id, tenant_id, nome, matricula, coord, role, email, fiscalizacao_tipo_key)
    values (v_id, v_me.tenant_id, upper(trim(p->>'nome')), trim(coalesce(p->>'matricula', '')), v_coord, v_role, v_email,
            coalesce(v_fisc, app.fiscalizacao_padrao(v_me.tenant_id)));
  end if;
  update public.dfp_servidores s set auth_user_id = u.id
    from auth.users u
   where s.id = v_id and s.auth_user_id is null and lower(u.email) = v_email
     and not exists (select 1 from public.dfp_servidores x where x.auth_user_id = u.id);
  return jsonb_build_object('status', 'ok', 'id', v_id,
    'fiscalizacao', (select s.fiscalizacao_tipo_key from public.dfp_servidores s where s.id = v_id));
end $$;

-- 9. Perfil: o app sabe o departamento do servidor e se ele restringe (fiscal sem chips nem seletor) -------------------
create or replace function public.dfp_meu_perfil()
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare v public.dfp_servidores := app.servidor_da_sessao(); t public.dfp_tenants;
begin
  select * into t from public.dfp_tenants where id = v.tenant_id;
  return jsonb_build_object(
    'servidor', jsonb_build_object('id', v.id, 'nome', v.nome, 'matricula', v.matricula, 'coord', v.coord,
                                   'role', v.role, 'email', v.email, 'tenant_id', v.tenant_id, 'sandbox', v.sandbox,
                                   'fiscalizacao', v.fiscalizacao_tipo_key,
                                   'fiscalizacao_nome', coalesce((select f.nome_exibicao from public.tenant_fiscalizacoes f join public.tenants x on x.id = f.tenant_id
                                                                   where x.slug = v.tenant_id and f.tipo_key = v.fiscalizacao_tipo_key),
                                                                 (select ft.nome from public.fiscalizacao_tipos ft where ft.key = v.fiscalizacao_tipo_key))),
    'departamento_restrito', app.departamento_restrito(v.tenant_id),
    'tenant', jsonb_build_object('id', t.id, 'nome_municipio', t.nome_municipio, 'uf', t.uf, 'sigla_orgao', t.sigla_orgao,
                                 'dominio_email', t.dominio_email, 'validation_base_url', t.validation_base_url,
                                 'identidade', t.identidade, 'canais', t.canais, 'geo_layers', t.geo_layers,
                                 'fuso_horario', t.fuso_horario, 'numeracao', t.numeracao, 'territorio', t.territorio,
                                 'demonstracao', t.demonstracao, 'sugestoes_legislacao', t.sugestoes_legislacao),
    'coordenacoes', coalesce((select jsonb_agg(c.nome order by c.ordem, c.nome) from public.dfp_coordenacoes c where c.tenant_id = v.tenant_id), '[]'::jsonb));
end $$;

-- 10. Leituras do fiscal que cruzam fiscais: histórico do contribuinte e dossiê — só as demandas do departamento dele, além
--     das próprias (de qualquer departamento: o trabalho dele nunca some). No dossiê, documento (auto, intimação…) de outro
--     departamento aparece só com o mínimo — tipo, número, data, situação e o departamento, como o aviso ao lavrar mostra o
--     documento de outro fiscal —, sem o texto (exigência/relato/fato) e sem entrar nas "intimações vencidas" (que oferecem
--     lavrar o auto da hipótese A); o indicador de reincidência continua considerando todos. Departamento do documento: o da
--     demanda de origem; sem demanda, o atual de quem o lavrou. -------------------------------------------------------------
create or replace function public.dfp_historico_contribuinte(p_cnpj text default null, p_inscricao text default null, p_razao text default null)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  v_me public.dfp_servidores := app.exigir_servidor();
  v_cnpj text := upper(regexp_replace(coalesce(p_cnpj, ''), '[^0-9A-Za-z]', '', 'g'));
  v_im text := regexp_replace(coalesce(p_inscricao, ''), '[^0-9]', '', 'g');
  v_razao text := lower(trim(coalesce(p_razao, '')));
  v_dep text := case when v_me.role = 'fiscal' and app.departamento_restrito(v_me.tenant_id) then v_me.fiscalizacao_tipo_key end;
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
        and (v_dep is null or d.fiscalizacao_tipo_key = v_dep or d.fiscal_id = v_me.id)
        and ((length(v_cnpj) >= 11 and d.cnpj = v_cnpj)
          or (length(v_im) >= 4 and regexp_replace(coalesce(d.payload->>'inscricaoMunicipal', ''), '[^0-9]', '', 'g') = v_im)
          or (length(v_razao) >= 6 and lower(trim(d.razao_social)) = v_razao))
      limit 50) q), '[]'::jsonb);
end $$;

create or replace function public.dfp_dossie(p_alvo uuid default null, p_cnpj text default null, p_inscricao text default null,
                                             p_endereco text default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_hoje date := app.hoje(v_me.tenant_id); v_a public.dfp_alvos;
        v_doc text := upper(regexp_replace(coalesce(p_cnpj, ''), '[^0-9A-Za-z]', '', 'g'));
        v_insc text := regexp_replace(coalesce(p_inscricao, ''), '[^0-9A-Za-z]', '', 'g'); v_end text := app.endereco_norm(p_endereco);
        v_dep text := case when v_me.role = 'fiscal' and app.departamento_restrito(v_me.tenant_id) then v_me.fiscalizacao_tipo_key end;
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
           and (v_dep is null or d.fiscalizacao_tipo_key = v_dep or d.fiscal_id = v_me.id)
        union all
        select case when v_dep is null or o.fiscal_id = v_me.id or k.dep is not distinct from v_dep then
                 jsonb_build_object('data', o.emitido_em::date, 'tipo', o.tipo, 'id', o.id, 'numero', o.numero_doc, 'situacao', o.status_doc,
                                    'prazo_vencimento', o.prazo_vencimento, 'vencida', o.tipo = 'INTIMAÇÃO' and o.prazo_vencimento < v_hoje
                                      and coalesce(r.status, 'PENDENTE') = 'PENDENTE',
                                    'revistoria', r.status, 'detalhe', left(coalesce(o.payload->>'exigencia', o.payload->>'relato', o.payload->>'fato', ''), 200))
               else jsonb_build_object('data', o.emitido_em::date, 'tipo', o.tipo, 'id', o.id, 'numero', o.numero_doc, 'situacao', o.status_doc,
                                       'outro_departamento', true, 'departamento', k.dep) end
          from public.dfp_documentos o left join public.dfp_revistorias r on r.documento_id = o.id
          cross join lateral (select coalesce((select d2.fiscalizacao_tipo_key from public.dfp_demandas d2 where d2.id = o.demanda_id),
                                              (select s.fiscalizacao_tipo_key from public.dfp_servidores s where s.id = o.fiscal_id)) as dep) k
         where o.alvo_id = v_a.id and o.tenant_id = v_me.tenant_id and o.status_doc not in ('RASCUNHO')) q), '[]'::jsonb),
    'alertas', jsonb_build_object(
      'reincidente', exists (select 1 from public.dfp_documentos o where o.alvo_id = v_a.id and o.tipo in ('INTIMAÇÃO', 'AUTO DE INFRAÇÃO')
                              and o.status_doc not in ('CANCELADO', 'RETIFICADO', 'RASCUNHO') and o.emitido_em >= now() - interval '12 months'),
      'ocorrencias_12m', (select count(*) from public.dfp_demandas d where d.alvo_id = v_a.id and d.created_at >= now() - interval '12 months'
                            and (v_dep is null or d.fiscalizacao_tipo_key = v_dep or d.fiscal_id = v_me.id)),
      'intimacoes_vencidas', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'numero', o.numero_doc, 'prazo_vencimento', o.prazo_vencimento,
                                        'exigencia', left(coalesce(o.payload->>'exigencia', ''), 200)) order by o.prazo_vencimento)
          from public.dfp_documentos o left join public.dfp_revistorias r on r.documento_id = o.id
         where o.alvo_id = v_a.id and o.tipo = 'INTIMAÇÃO' and o.status_doc not in ('CANCELADO', 'RETIFICADO', 'RASCUNHO')
           and o.prazo_vencimento < v_hoje and coalesce(r.status, 'PENDENTE') = 'PENDENTE'
           and (v_dep is null or o.fiscal_id = v_me.id
                or coalesce((select d2.fiscalizacao_tipo_key from public.dfp_demandas d2 where d2.id = o.demanda_id),
                            (select s.fiscalizacao_tipo_key from public.dfp_servidores s where s.id = o.fiscal_id)) is not distinct from v_dep)), '[]'::jsonb)));
end $$;

-- 11. Permissões ------------------------------------------------------------------------------------------------------
-- utilitários de sessão (a política restritiva que os usava foi retirada; mantidos para leituras futuras)
revoke all on function app.departamento_atual() from public, anon;
revoke all on function app.fiscal_restrito_departamento() from public, anon;
grant execute on function app.departamento_atual() to authenticated, service_role;
grant execute on function app.fiscal_restrito_departamento() to authenticated, service_role;
-- internas (gatilhos e funções do banco)
revoke all on function app.fiscalizacao_ativa(text, text) from public, anon, authenticated;
revoke all on function app.tem_fiscalizacoes(text) from public, anon, authenticated;
revoke all on function app.fiscalizacao_padrao(text) from public, anon, authenticated;
revoke all on function app.departamento_restrito(text) from public, anon, authenticated;
revoke all on function app.servidores_departamento_antes() from public, anon, authenticated;
revoke all on function app.servidores_departamento_depois() from public, anon, authenticated;
revoke all on function app.demandas_departamento() from public, anon, authenticated;
revoke all on function app.demandas_departamento_auditar() from public, anon, authenticated;
revoke all on function app.departamento_alinhar(text) from public, anon, authenticated;
revoke all on function app.departamento_carga_inicial() from public, anon, authenticated;
-- RPCs
do $$
declare f text;
begin
  foreach f in array array['public.dfp_servidor_definir_departamento(text, text, text)', 'public.dfp_admin_salvar_servidor(jsonb)',
                           'public.dfp_meu_perfil()', 'public.dfp_historico_contribuinte(text, text, text)',
                           'public.dfp_dossie(uuid, text, text, text)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
end $$;

notify pgrst, 'reload schema';
