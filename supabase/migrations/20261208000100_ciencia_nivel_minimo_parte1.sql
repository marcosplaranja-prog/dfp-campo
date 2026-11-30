-- =====================================================================
-- DFP Campo v2.11 — NÍVEL MÍNIMO DE CIÊNCIA DO RECEBEDOR (parte 1: estrutura, segredos, núcleo e transição)
--
-- O Código de Posturas admite a ciência: (1) pessoalmente, (2) por edital publicado no Diário Oficial, (3) por AR
-- ou (4) por meio eletrônico COM CONFIRMAÇÃO. Esta versão transforma isso em regras verificáveis no servidor:
--   * níveis da prova de ciência pessoal/eletrônica (Lei 14.063/2020, arts. 4º e 5º):
--       S1 — assinatura eletrônica simples identificada (QR no celular do recebedor, CPF conferido no banco);
--       N2 — via impressa assinada à mão e arquivada (M2) ou assinatura avançada gov.br (A2);
--       Q3 — assinatura qualificada ICP-Brasil;
--     piso legal: S1 só no Termo de Orientação e na Notificação MERAMENTE INFORMATIVA; N2 nos demais atos.
--     Sem o decreto municipal do nível mínimo (art. 5º), S1 e gov.br ficam indisponíveis em produção.
--   * meios autônomos: AR (data do recebimento; Mão Própria no Auto de pessoa física), edital (só pela chefia,
--     frustrados AR e entrega pessoal, ou endereço incerto após diligências; ciência N dias após a publicação),
--     comparecimento espontâneo (Lei 9.784/1999, art. 26, §5º) e domicílio eletrônico (só com lei).
--   * eletrônico: o ENVIO nunca é ciência; vale a confirmação identificada. Ciência tácita e "WhatsApp enviado"
--     deixam de existir; as ciências antigas por esses meios ficam "a renovar".
--   * a regra é CONGELADA no ato na emissão (versão), o prazo começa no 1º dia útil seguinte à ciência e o CPF do
--     recebedor fica só cifrado (LGPD) — nas tabelas de trabalho, HMAC com segredo e máscara.
-- =====================================================================

-- 1. Segredos (gerados no próprio banco; nunca no repositório) ---------------------------------------------------
create table if not exists app.segredos (
  nome text primary key,
  valor bytea not null,
  criado_em timestamptz not null default now()
);
alter table app.segredos enable row level security;
revoke all on app.segredos from public;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'anon') then execute 'revoke all on app.segredos from anon, authenticated, service_role'; end if;
end $$;

create or replace function app.segredo(p_nome text) returns bytea
language plpgsql volatile security definer set search_path = ''
as $$
declare v bytea;
begin
  select s.valor into v from app.segredos s where s.nome = p_nome;
  if v is null then
    insert into app.segredos (nome, valor) values (p_nome, extensions.gen_random_bytes(32)) on conflict (nome) do nothing;
    select s.valor into v from app.segredos s where s.nome = p_nome;
  end if;
  return v;
end $$;
select app.segredo('dfp_cpf_pepper') is not null, app.segredo('dfp_pii_chave') is not null;

-- HMAC do documento (CPF/RNM/passaporte/telefone/e-mail): só serve para comparar DENTRO do banco
create or replace function app.doc_hmac(p_tenant text, p_doc text) returns text
language sql volatile security definer set search_path = ''
as $$ select case when coalesce(upper(regexp_replace(coalesce(p_doc, ''), '[^0-9A-Za-z@._:+-]', '', 'g')), '') = '' then null
  else encode(extensions.hmac(convert_to(coalesce(p_tenant, '') || ':' || upper(regexp_replace(p_doc, '[^0-9A-Za-z@._:+-]', '', 'g')), 'UTF8'),
              app.segredo('dfp_cpf_pepper'), 'sha256'), 'hex') end $$;

create or replace function app.pii_cifrar(p text) returns bytea
language sql volatile security definer set search_path = ''
as $$ select case when coalesce(p, '') = '' then null else extensions.pgp_sym_encrypt(p, encode(app.segredo('dfp_pii_chave'), 'hex')) end $$;

create or replace function app.pii_decifrar(p bytea) returns text
language sql volatile security definer set search_path = ''
as $$ select case when p is null then null else extensions.pgp_sym_decrypt(p, encode(app.segredo('dfp_pii_chave'), 'hex')) end $$;

-- 2. Configuração do município (tenants.settings.ciencia) — padrões rígidos -----------------------------------------
create or replace function app.cfg_ciencia(p_tenant text) returns jsonb
language sql stable security definer set search_path = ''
as $$
  with pad as (select jsonb_build_object(
      'fundamento', jsonb_build_object(
        'lei_posturas', '',            -- ex.: Lei nº 2.624/2008 (Código de Posturas)
        'artigo_ciencia', '',          -- artigo que prevê ciência pessoal, edital no DO, AR ou eletrônico com confirmação
        'ato_nivel_minimo', '',        -- decreto do nível mínimo de assinatura (Lei 14.063/2020, art. 5º)
        'lei_processo_local', '',      -- lei municipal de processo administrativo (prevalece sobre a Lei 9.784/1999)
        'lei_dte', '',                 -- lei do domicílio tributário eletrônico (sem ela, não há DTE)
        'edital_pos_recusa', false),   -- a lei local autoriza o edital logo após a recusa (sem AR)
      'meios', jsonb_build_array('PESSOAL', 'AR', 'EDITAL', 'ELETRONICO_CONFIRMADO'),
      'nivel_minimo', jsonb_build_object(
        'TERMO DE ORIENTAÇÃO', jsonb_build_object('PF', 'S1', 'PJ', 'S1'),
        'NOTIFICAÇÃO INFORMATIVA', jsonb_build_object('PF', 'S1', 'PJ', 'S1'),
        'NOTIFICAÇÃO', jsonb_build_object('PF', 'N2', 'PJ', 'N2'),
        'INTIMAÇÃO', jsonb_build_object('PF', 'N2', 'PJ', 'N2'),
        'AUTO DE INFRAÇÃO', jsonb_build_object('PF', 'N2', 'PJ', 'N2')),
      'pj_colaborador_auto', 'exige_gerente_ausente',   -- exige_gerente_ausente | nao_aceita
      'procurador_poderes_especificos', jsonb_build_array('AUTO DE INFRAÇÃO'),
      'ar_mao_propria_pf', jsonb_build_array('AUTO DE INFRAÇÃO'),
      'edital_dias', 15,
      'edital_diligencias_minimas', 2,
      'eletronico_prazo_confirmacao_dias_uteis', 5,
      'eletronico_link_validade_dias', 30,
      'confirmacao_presencial_minutos', 30,
      'govbr_prazo_horas', 24,
      'via_fisica_prazo_arquivo_dias', 5,
      'pii_retencao_anos', 8,
      'transicao_ate', null) as j),
  cfg as (select coalesce((select case when jsonb_typeof(t.settings->'ciencia') = 'object' then t.settings->'ciencia' end
                             from public.tenants t where t.slug = p_tenant), '{}'::jsonb)
                 - 'eletronica_tacita_dias' - 'whatsapp_envio_gera_ciencia' - 'nivel_minimo_recebedor' - 'otp' as c)
  select (pad.j || (cfg.c - 'fundamento' - 'nivel_minimo'))
      || jsonb_build_object(
           'fundamento', (pad.j->'fundamento') || coalesce(case when jsonb_typeof(cfg.c->'fundamento') = 'object' then cfg.c->'fundamento' end, '{}'::jsonb),
           'nivel_minimo', (select jsonb_object_agg(x.k, (pad.j->'nivel_minimo'->x.k)
                              || coalesce(case when jsonb_typeof(cfg.c->'nivel_minimo'->x.k) = 'object' then cfg.c->'nivel_minimo'->x.k end, '{}'::jsonb))
                              from jsonb_object_keys(pad.j->'nivel_minimo') as x(k)))
    from pad, cfg
$$;

create or replace function app.nivel_rank(p text) returns integer
language sql immutable set search_path = ''
as $$ select case upper(coalesce(p, '')) when 'S1' then 1 when 'N2' then 2 when 'M2' then 2 when 'A2' then 2 when 'Q3' then 3 else 0 end $$;

-- natureza pelo documento do ato: CNPJ (14 alfanuméricos) = PJ; CPF (11 dígitos) = PF; sem documento = indefinida (o fiscal informa)
create or replace function app.natureza_documento(p_doc text) returns text
language sql immutable set search_path = ''
as $$ select case length(regexp_replace(upper(coalesce(p_doc, '')), '[^0-9A-Z]', '', 'g')) when 14 then 'PJ' when 11 then 'PF' end $$;

-- CPF do titular do ato (pessoa física com CPF no campo CNPJ/CPF); null quando o ato só tem inscrição/nome
create or replace function app.cpf_do_ato(p_doc text) returns text
language sql immutable set search_path = ''
as $$ select case when length(app.so_digitos(p_doc)) = 11 and app.cpf_valido(app.so_digitos(p_doc)) then app.so_digitos(p_doc) end $$;

create or replace function app.normalizar_nome(p text) returns text
language sql immutable set search_path = ''
as $$ select trim(regexp_replace(regexp_replace(lower(translate(coalesce(p, ''),
  'ÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇÑáàâãäéèêëíìîïóòôõöúùûüçñ', 'AAAAAEEEEIIIIOOOOOUUUUCNaaaaaeeeeiiiiooooouuuucn')),
  '[^a-z ]', ' ', 'g'), '\s+', ' ', 'g')) $$;

-- primeiro e último nome iguais (sem acentos e sem partículas) — a mesma regra do nomesConferem das Edge Functions
create or replace function app.nomes_conferem(a text, b text) returns boolean
language sql immutable set search_path = ''
as $$
  with x as (select array_remove(array_remove(array_remove(array_remove(array_remove(
                 string_to_array(app.normalizar_nome(a), ' '), 'de'), 'da'), 'do'), 'dos'), 'das') as ta,
                    array_remove(array_remove(array_remove(array_remove(array_remove(
                 string_to_array(app.normalizar_nome(b), ' '), 'de'), 'da'), 'do'), 'dos'), 'das') as tb)
  select coalesce(array_length(ta, 1), 0) >= 2 and coalesce(array_length(tb, 1), 0) >= 2
     and ta[1] = tb[1] and ta[array_length(ta, 1)] = tb[array_length(tb, 1)] from x $$;

-- nomes iguais (sem acentos e sem partículas), para o titular de ato SEM CPF — mais rígido que nomes_conferem
create or replace function app.nomes_iguais(a text, b text) returns boolean
language sql immutable set search_path = ''
as $$
  with x as (select array_remove(array_remove(array_remove(array_remove(array_remove(array_remove(
                 string_to_array(app.normalizar_nome(a), ' '), 'de'), 'da'), 'do'), 'dos'), 'das'), 'e') as ta,
                    array_remove(array_remove(array_remove(array_remove(array_remove(array_remove(
                 string_to_array(app.normalizar_nome(b), ' '), 'de'), 'da'), 'do'), 'dos'), 'das'), 'e') as tb)
  select coalesce(array_length(ta, 1), 0) >= 2 and ta = tb from x $$;

create or replace function app.ato_nivel_ok(p_tenant text) returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce((select t.demonstracao from public.dfp_tenants t where t.id = p_tenant), false)
          or coalesce(app.cfg_ciencia(p_tenant)->'fundamento'->>'ato_nivel_minimo', '') <> '' $$;

create or replace function app.fundamento_ciencia_ok(p_tenant text) returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce(app.cfg_ciencia(p_tenant)->'fundamento'->>'lei_posturas', '') <> ''
         and coalesce(app.cfg_ciencia(p_tenant)->'fundamento'->>'artigo_ciencia', '') <> '' $$;

create or replace function app.em_transicao(p_tenant text) returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce(app.data_valida(app.cfg_ciencia(p_tenant)->>'transicao_ate') >= app.hoje(p_tenant), false) $$;

create or replace function app.demonstracao(p_tenant text) returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce((select t.demonstracao from public.dfp_tenants t where t.id = p_tenant), false) $$;

-- 3. Prazos: a ciência ocorre no dia do fato; o prazo começa no 1º dia útil seguinte ------------------------------------
-- feriados nacionais (Lei 662/1949, Lei 6.802/1980, Lei 14.759/2023) e móveis pela Páscoa (Carnaval, Sexta-feira Santa,
-- Corpus Christi): sem expediente, não iniciam nem encerram prazo. Os municipais seguem em settings.prazos.feriados.
create or replace function app.pascoa(p_ano integer) returns date
language plpgsql immutable set search_path = ''
as $$
declare a int := p_ano % 19; b int := p_ano / 100; c int := p_ano % 100; d int := b / 4; e int := b % 4; f int := (b + 8) / 25;
        g int := (b - f + 1) / 3; h int := (19 * a + b - d - g + 15) % 30; i int := c / 4; k int := c % 4;
        l int := (32 + 2 * e + 2 * i - h - k) % 7; m int := (a + 11 * h + 22 * l) / 451; mes int; dia int;
begin
  mes := (h + l - 7 * m + 114) / 31; dia := ((h + l - 7 * m + 114) % 31) + 1;
  return make_date(p_ano, mes, dia);
end $$;

create or replace function app.feriado_nacional(p_d date) returns boolean
language sql immutable set search_path = ''
as $$ select to_char(p_d, 'MM-DD') in ('01-01', '04-21', '05-01', '09-07', '10-12', '11-02', '11-15', '11-20', '12-25')
          or p_d in (app.pascoa(extract(year from p_d)::int) - 48, app.pascoa(extract(year from p_d)::int) - 47,
                     app.pascoa(extract(year from p_d)::int) - 2, app.pascoa(extract(year from p_d)::int) + 60) $$;

create or replace function app.dia_util(p_tenant text, p_d date) returns boolean
language sql stable security definer set search_path = ''
as $$ select extract(isodow from p_d) < 6 and not app.feriado_nacional(p_d) and not coalesce((
    select (t.settings->'prazos'->'feriados') ? to_char(p_d, 'YYYY-MM-DD') from public.tenants t where t.slug = p_tenant), false) $$;
create or replace function app.prazo_inicio(p_tenant text, p_data date) returns date
language plpgsql stable security definer set search_path = ''
as $$
declare v date := p_data + 1;
begin
  if p_data is null then return null; end if;
  if coalesce((select (t.settings->'prazos'->>'inicio_dia_util')::boolean from public.tenants t where t.slug = p_tenant), true) then
    while not app.dia_util(p_tenant, v) loop v := v + 1; end loop;
  end if;
  return v;
end $$;

create or replace function app.vencimento_da_ciencia(p_tenant text, p_data date, p_dias integer) returns date
language sql stable security definer set search_path = ''
as $$ select app.vencimento(p_tenant, app.prazo_inicio(p_tenant, p_data) - 1, p_dias) $$;

create or replace function app.mais_dias_uteis(p_tenant text, p_data date, p_n integer) returns date
language plpgsql stable security definer set search_path = ''
as $$
declare v date := p_data; n integer := 0;
begin
  while n < greatest(coalesce(p_n, 0), 0) loop
    v := v + 1;
    if app.dia_util(p_tenant, v) then n := n + 1; end if;
  end loop;
  return v;
end $$;

-- 4. Estrutura -------------------------------------------------------------------------------------------------
alter table public.dfp_documentos add column if not exists sujeito_natureza text;
alter table public.dfp_documentos add column if not exists ciencia_regra jsonb;
alter table public.dfp_documentos add column if not exists ciencia_regra_versao text;
alter table public.dfp_documentos add column if not exists ciencia_nivel text;
alter table public.dfp_documentos add column if not exists ciencia_ocorrida_em timestamptz;
alter table public.dfp_documentos add column if not exists prazo_inicio date;
alter table public.dfp_documentos add column if not exists ciencia_anterior_registro_id uuid;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'dfp_documentos_natureza_ck') then
    alter table public.dfp_documentos add constraint dfp_documentos_natureza_ck check (sujeito_natureza is null or sujeito_natureza in ('PF', 'PJ'));
  end if;
end $$;
alter table public.dfp_documentos drop constraint if exists dfp_documentos_entrega_ck;
alter table public.dfp_documentos add constraint dfp_documentos_entrega_ck
  check (entrega_situacao in ('AGUARDANDO_ASSINATURA', 'PRONTO_PARA_ENTREGA', 'ENVIADO_ELETRONICO', 'AGUARDANDO_AR', 'AGUARDANDO_EDITAL',
                              'CIENTE', 'ELETRONICO_SEM_CONFIRMACAO', 'PESQUISA_ENDERECO', 'BLOQUEADO_CHEFIA', 'CIENCIA_A_RENOVAR'));

alter table public.dfp_ciencias add column if not exists nivel text;
alter table public.dfp_ciencias add column if not exists nivel_minimo text;
alter table public.dfp_ciencias add column if not exists natureza text;
alter table public.dfp_ciencias add column if not exists qualidade text;
alter table public.dfp_ciencias add column if not exists recebedor_nome text;
alter table public.dfp_ciencias add column if not exists recebedor_doc_hmac text;
alter table public.dfp_ciencias add column if not exists recebedor_doc_mascarado text;
alter table public.dfp_ciencias add column if not exists regra_versao text;
alter table public.dfp_ciencias add column if not exists fundamento_legal jsonb;
alter table public.dfp_ciencias add column if not exists ocorrida_ts timestamptz;
alter table public.dfp_ciencias add column if not exists prazo_inicio date;
alter table public.dfp_ciencias add column if not exists hash_anterior text;
alter table public.dfp_ciencias add column if not exists renova_registro_id uuid;
alter table public.dfp_ciencias add column if not exists renovacao boolean not null default false;
alter table public.dfp_ciencias add column if not exists declaracao_versao text;
alter table public.dfp_ciencias drop constraint if exists dfp_ciencias_meio_check;
alter table public.dfp_ciencias add constraint dfp_ciencias_meio_check check (meio in (
  'PRESENCIAL', 'RECUSA_TESTEMUNHA', 'LEITURA_DIGITAL', 'DOMICILIO_ELETRONICO', 'AR', 'DIARIO_OFICIAL',
  'EMAIL_CONFIRMADO', 'WHATSAPP_CONFIRMADO', 'WHATSAPP_ENVIO', 'ELETRONICA_TACITA', 'COMPARECIMENTO'));
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'dfp_ciencias_nivel_ck') then
    alter table public.dfp_ciencias add constraint dfp_ciencias_nivel_ck check (nivel is null or nivel in
      ('S1', 'M2', 'A2', 'Q3', 'AR', 'EDITAL', 'COMPARECIMENTO', 'DOMICILIO'));
    alter table public.dfp_ciencias add constraint dfp_ciencias_qualidade_ck check (qualidade is null or qualidade in
      ('TITULAR', 'REPRESENTANTE_LEGAL', 'PROCURADOR', 'PREPOSTO_GERENTE', 'COLABORADOR', 'TERCEIRO_NO_DOMICILIO', 'NAO_SE_APLICA'));
  end if;
end $$;

-- ciências novas: só meios vigentes e sempre com nível e versão da regra (as linhas antigas ficam como estão)
create or replace function app.ciencia_meio_vigente() returns trigger
language plpgsql set search_path = ''
as $$ begin
  if new.meio in ('ELETRONICA_TACITA', 'WHATSAPP_ENVIO', 'RECUSA_TESTEMUNHA', 'LEITURA_DIGITAL') then
    raise exception 'DFP: meio de ciência não vigente — o Código de Posturas exige confirmação (pessoal, AR, edital ou eletrônico confirmado)' using errcode = '22023';
  end if;
  if new.nivel is null or coalesce(new.regra_versao, '') = '' then
    raise exception 'DFP: ciência sem nível ou sem versão da regra' using errcode = '22023';
  end if;
  return new;
end $$;
drop trigger if exists dfp_ciencias_meio_vigente on public.dfp_ciencias;
create trigger dfp_ciencias_meio_vigente before insert on public.dfp_ciencias for each row execute function app.ciencia_meio_vigente();

alter table public.dfp_entregas drop constraint if exists dfp_entregas_meio_check;
alter table public.dfp_entregas add constraint dfp_entregas_meio_check check (meio in
  ('PRESENCIAL', 'RECUSA', 'AR', 'EDITAL', 'EMAIL', 'WHATSAPP', 'COMPARECIMENTO', 'DOMICILIO', 'DILIGENCIA', 'CHEFIA', 'SISTEMA'));
alter table public.dfp_entregas drop constraint if exists dfp_entregas_evento_check;
alter table public.dfp_entregas add constraint dfp_entregas_evento_check check (evento in
  ('RECEBEDOR_IDENTIFICADO', 'RECUSA_REGISTRADA', 'POSTADO', 'RECEBIDO', 'DEVOLVIDO', 'PUBLICADO', 'ENVIADO',
   'TENTATIVA_FRUSTRADA', 'TEOR_DISPONIBILIZADO', 'PDF_ACESSADO', 'TERMO_GERADO', 'CONFIRMADO', 'CONFIRMACAO_EXPIRADA',
   'CONFIRMACAO_RECUSADA', 'TOKEN_BLOQUEADO', 'AR_RECEBIDO_POR_TERCEIRO', 'VIA_ARQUIVADA', 'DILIGENCIA_CADASTRAL',
   'EDITAL_AUTORIZADO', 'BLOQUEIO_CHEFIA', 'DECISAO_CHEFIA', 'CIENCIA_RENOVACAO_ABERTA', 'COMPARECEU'));
alter table public.dfp_entregas add column if not exists hash_anterior text;
-- a trilha passa a ser lida só por funções (que tiram CPF, telefone, e-mail e HMAC das linhas antigas e novas)
revoke all on public.dfp_entregas from anon, authenticated;
revoke all on public.dfp_ciencias from anon, authenticated;

alter table public.dfp_ciencia_tokens drop constraint if exists dfp_ciencia_tokens_canal_check;
alter table public.dfp_ciencia_tokens add constraint dfp_ciencia_tokens_canal_check check (canal in
  ('PRESENCIAL', 'PRESENCIAL_GOVBR', 'WHATSAPP', 'EMAIL', 'TEOR'));
alter table public.dfp_ciencia_tokens add column if not exists nivel_exigido text;
alter table public.dfp_ciencia_tokens add column if not exists natureza text;
alter table public.dfp_ciencia_tokens add column if not exists cpf_hmac text;
alter table public.dfp_ciencia_tokens add column if not exists tentativas_cpf integer not null default 0;
alter table public.dfp_ciencia_tokens add column if not exists bloqueado_em timestamptz;
alter table public.dfp_ciencia_tokens add column if not exists fiscal_dispositivo_sha256 text;
alter table public.dfp_ciencia_tokens add column if not exists fiscal_ip text;
alter table public.dfp_ciencia_tokens add column if not exists fiscal_ua text;
alter table public.dfp_ciencia_tokens add column if not exists navegador_nonce_sha256 text;
alter table public.dfp_ciencia_tokens add column if not exists pdf_acessado_em timestamptz;
alter table public.dfp_ciencia_tokens add column if not exists pdf_sha256_servido text;
alter table public.dfp_ciencia_tokens add column if not exists identificacao jsonb;
alter table public.dfp_ciencia_tokens add column if not exists termo_path text;
alter table public.dfp_ciencia_tokens add column if not exists termo_sha256 text;
alter table public.dfp_ciencia_tokens add column if not exists termo_gerado_em timestamptz;
alter table public.dfp_ciencia_tokens add column if not exists confirmar_ate timestamptz;
alter table public.dfp_ciencia_tokens add column if not exists origem_canal jsonb;
alter table public.dfp_ciencia_tokens add column if not exists canal_hmac text;
alter table public.dfp_ciencia_tokens add column if not exists canal_compartilhado boolean not null default false;
alter table public.dfp_ciencia_tokens add column if not exists sinais_risco jsonb;
alter table public.dfp_ciencia_tokens add column if not exists comunicacao_id bigint;
-- o SHA-256 simples do CPF (v2.10) é reversível por força bruta: some dos tokens (sem valor de prova)
update public.dfp_ciencia_tokens set cpf_sha256 = null where cpf_sha256 is not null;

-- dados pessoais completos: só cifrados, sem acesso direto de nenhum usuário do app
create table if not exists public.dfp_entrega_pii (
  entrega_id uuid primary key references public.dfp_entregas(id),
  tenant_id text not null references public.dfp_tenants(id),
  doc_cifrado bytea,
  telefone_cifrado bytea,
  email_cifrado bytea,
  ip text,
  user_agent text,
  geo jsonb,
  anonimizar_apos date not null,
  retencao_suspensa boolean not null default false,
  anonimizado_em timestamptz,
  criado_em timestamptz not null default now()
);
alter table public.dfp_entrega_pii enable row level security;
revoke all on public.dfp_entrega_pii from anon, authenticated;

create table if not exists public.dfp_recebedor_provas (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  documento_id text not null references public.dfp_documentos(id),
  entrega_id uuid references public.dfp_entregas(id),
  tipo text not null check (tipo in ('QSA_DADOS_ABERTOS', 'ATO_CONSTITUTIVO', 'CARTAO_CNPJ', 'PROCURACAO', 'DOC_OUTORGANTE', 'DOC_INCAPAZ',
                                     'ECNPJ', 'DOC_VIAGEM', 'COMPROVANTE_DTE', 'MANIFESTACAO', 'DILIGENCIA')),
  path text,
  sha256 text check (sha256 is null or sha256 ~ '^[0-9a-f]{64}$'),
  resultado jsonb not null default '{}'::jsonb,
  doc_hmac text,
  conferido_por text not null,
  conferido_em timestamptz not null default now(),
  hash_sha256 text not null
);
create index if not exists dfp_recebedor_provas_doc_idx on public.dfp_recebedor_provas (documento_id, conferido_em);
alter table public.dfp_recebedor_provas enable row level security;
revoke all on public.dfp_recebedor_provas from anon, authenticated;
drop trigger if exists dfp_recebedor_provas_unica on public.dfp_recebedor_provas;
create trigger dfp_recebedor_provas_unica before update or delete on public.dfp_recebedor_provas for each row execute function app.gravacao_unica();

-- textos versionados das declarações (o SHA-256 do texto aceito fica na ciência)
create table if not exists public.dfp_ciencia_declaracoes (
  versao text primary key,
  finalidade text not null,
  texto text not null,
  sha256 text not null,
  vigente_desde timestamptz not null default now()
);
alter table public.dfp_ciencia_declaracoes enable row level security;
revoke all on public.dfp_ciencia_declaracoes from anon, authenticated;
insert into public.dfp_ciencia_declaracoes (versao, finalidade, texto, sha256)
select v.versao, v.finalidade, v.texto, app.sha256_texto(v.texto) from (values
  ('S1_V1', 'Confirmação no celular do recebedor (assinatura eletrônica simples identificada)',
   'Declaro, sob as penas da lei, que sou a pessoa identificada acima, que recebi e acessei o inteiro teor do documento oficial indicado e que dele tomo ciência nesta data. A ciência não implica concordância com o seu conteúdo (Lei 9.784/1999, art. 27) nem renúncia ao direito de defesa.'),
  ('TERMO_V1', 'Termo de Ciência assinado com gov.br ou certificado ICP-Brasil',
   'Declaro, sob as penas da lei, que recebi e acessei o inteiro teor do documento oficial identificado neste termo (número, código verificador e resumo SHA-256), na qualidade indicada, e que dele tomo ciência na data da assinatura deste termo. A ciência não implica concordância com o seu conteúdo (Lei 9.784/1999, art. 27) nem renúncia ao direito de defesa.'),
  ('VIA_V1', 'Recibo de entrega e ciência impresso na via física',
   'Recebi a via deste documento e dele tomo ciência na data e hora indicadas. A ciência não implica concordância com o seu conteúdo (Lei 9.784/1999, art. 27) nem renúncia ao direito de defesa.'),
  ('COLABORADOR_V1', 'Declaração do colaborador ou preposto que recebe pela pessoa jurídica',
   'Declaro que trabalho no estabelecimento, na função indicada, e que entregarei este documento ao responsável legal da pessoa jurídica.'),
  ('PRIVACIDADE_V1', 'Aviso de privacidade (LGPD, art. 9º)',
   'Os dados do recebedor (nome, documento, qualidade, data, hora, endereço IP e aparelho) são tratados pelo município para cumprir obrigação legal e executar política pública (LGPD, art. 7º, II e III, e art. 23), com a finalidade exclusiva de provar a ciência do ato administrativo. O CPF completo fica cifrado e acessível apenas à chefia, com registro de cada acesso. Os dados podem ser compartilhados com a procuradoria e o Poder Judiciário e são guardados pelo prazo de prescrição da ação punitiva com margem de segurança. Para exercer seus direitos, procure o encarregado de dados do município.')
) as v(versao, finalidade, texto) on conflict (versao) do nothing;
drop trigger if exists dfp_ciencia_declaracoes_unica on public.dfp_ciencia_declaracoes;
create trigger dfp_ciencia_declaracoes_unica before update or delete on public.dfp_ciencia_declaracoes for each row execute function app.gravacao_unica();

-- versões da regra de ciência do município (cada ato guarda a versão vigente na emissão)
create table if not exists public.dfp_ciencia_regras_versoes (
  tenant_id text not null references public.dfp_tenants(id),
  versao text not null,
  config jsonb not null,
  vigente_de timestamptz not null default now(),
  vigente_ate timestamptz,
  primary key (tenant_id, versao)
);
alter table public.dfp_ciencia_regras_versoes enable row level security;
revoke all on public.dfp_ciencia_regras_versoes from anon, authenticated;
create or replace function app.regras_versoes_unica() returns trigger
language plpgsql set search_path = ''
as $$ begin
  if tg_op = 'DELETE' or (new.tenant_id, new.versao, new.config, new.vigente_de) is distinct from (old.tenant_id, old.versao, old.config, old.vigente_de)
     or old.vigente_ate is not null then
    raise exception 'DFP: versão da regra de ciência é de gravação única' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists dfp_ciencia_regras_versoes_unica on public.dfp_ciencia_regras_versoes;
create trigger dfp_ciencia_regras_versoes_unica before update or delete on public.dfp_ciencia_regras_versoes
  for each row execute function app.regras_versoes_unica();
create unique index if not exists dfp_ciencia_regras_versoes_vigente_uq on public.dfp_ciencia_regras_versoes (tenant_id) where vigente_ate is null;

-- comprovante de ciência (PDF gerado no servidor, UMA vez por ciência)
create table if not exists public.dfp_ciencia_comprovantes (
  ciencia_id uuid primary key references public.dfp_ciencias(id),
  tenant_id text not null references public.dfp_tenants(id),
  documento_id text not null references public.dfp_documentos(id),
  numero text not null,
  path text not null,
  sha256 text not null check (sha256 ~ '^[0-9a-f]{64}$'),
  modelo_versao text not null,
  gerado_em timestamptz not null default now()
);
alter table public.dfp_ciencia_comprovantes enable row level security;
revoke all on public.dfp_ciencia_comprovantes from anon, authenticated;
drop trigger if exists dfp_ciencia_comprovantes_unica on public.dfp_ciencia_comprovantes;
create trigger dfp_ciencia_comprovantes_unica before update or delete on public.dfp_ciencia_comprovantes for each row execute function app.gravacao_unica();

-- âncora diária: SHA-256 dos registros do dia (publicável/enviável à controladoria)
create table if not exists public.dfp_ancoras (
  tenant_id text not null references public.dfp_tenants(id),
  dia date not null,
  qtd integer not null,
  hash_raiz text not null,
  criado_em timestamptz not null default now(),
  primary key (tenant_id, dia)
);
alter table public.dfp_ancoras enable row level security;
revoke all on public.dfp_ancoras from anon, authenticated;
drop trigger if exists dfp_ancoras_unica on public.dfp_ancoras;
create trigger dfp_ancoras_unica before update or delete on public.dfp_ancoras for each row execute function app.gravacao_unica();

-- QSA FICTÍCIO: só para municípios de demonstração (nunca se consulta CNPJ fictício na rede)
create table if not exists public.dfp_qsa_demo (
  cnpj text not null,
  nome text not null,
  cpf_mascarado text not null,
  qualificacao text not null,
  primary key (cnpj, nome)
);
alter table public.dfp_qsa_demo enable row level security;
revoke all on public.dfp_qsa_demo from anon, authenticated;
insert into public.dfp_qsa_demo (cnpj, nome, cpf_mascarado, qualificacao) values
  ('11444777000161', 'MARIA DEMONSTRACAO SOUZA', '***.982.247-**', 'Sócio-Administrador'),
  ('11444777000161', 'JOSE FICTICIO PEREIRA', '***.456.789-**', 'Sócio')
on conflict do nothing;

-- limite de requisições da página pública de confirmação
create table if not exists public.dfp_ciencia_acessos (
  id bigint generated always as identity primary key,
  token_prefixo text not null,
  ip text,
  acao text not null,
  em timestamptz not null default now()
);
create index if not exists dfp_ciencia_acessos_idx on public.dfp_ciencia_acessos (token_prefixo, em);
create index if not exists dfp_ciencia_acessos_ip_idx on public.dfp_ciencia_acessos (ip, em);
alter table public.dfp_ciencia_acessos enable row level security;
revoke all on public.dfp_ciencia_acessos from anon, authenticated;

-- notificações novas para a chefia/fiscal
alter table public.dfp_notificacoes drop constraint if exists dfp_notificacoes_tipo_check;
alter table public.dfp_notificacoes add constraint dfp_notificacoes_tipo_check check (tipo in (
  'CI_PENDENTE', 'CI_APROVADA', 'CI_INDEFERIDA', 'FERIAS_INICIO_D1', 'FERIAS_FIM_D1',
  'ENTREGA_SEM_CONFIRMACAO', 'ENTREGA_BLOQUEADA', 'CANAL_COMPARTILHADO', 'CIENCIA_A_RENOVAR', 'VIA_FISICA_PENDENTE',
  'CONFIG_CIENCIA_PENDENTE', 'CIENCIA_SINAL_RISCO', 'EDITAL_PENDENTE'));

create or replace function app.notificar_chefia(p_tenant text, p_tipo text, p_ref text, p_titulo text, p_msg text) returns integer
language plpgsql security definer set search_path = ''
as $$
declare r record; n integer := 0;
begin
  for r in select s.id from public.dfp_servidores s
            where s.tenant_id = p_tenant and s.ativo and not coalesce(s.sandbox, false) and s.role in ('coordenador', 'diretor') loop
    if app.notificar(p_tenant, r.id, p_tipo, p_ref, p_tipo || ':' || coalesce(p_ref, '') || ':' || r.id || ':' || to_char(app.hoje(p_tenant), 'YYYYMMDD'),
                     p_titulo, p_msg) then n := n + 1; end if;
  end loop;
  return n;
end $$;

-- 5. Regra de ciência: versão, regra por ato e disponibilidade ----------------------------------------------------------
create or replace function app.ciencia_versao_atual(p_tenant text) returns text
language plpgsql volatile security definer set search_path = ''
as $$
declare v_cfg jsonb := app.cfg_ciencia(p_tenant); v_atual public.dfp_ciencia_regras_versoes; v_ver text;
begin
  perform pg_advisory_xact_lock(hashtext('dfp_ciencia_versao:' || p_tenant));
  select * into v_atual from public.dfp_ciencia_regras_versoes r where r.tenant_id = p_tenant and r.vigente_ate is null
   order by r.vigente_de desc limit 1;
  if v_atual.versao is not null and v_atual.config = v_cfg then return v_atual.versao; end if;
  v_ver := to_char(clock_timestamp() at time zone 'UTC', 'YYYYMMDD"T"HH24MISSUS') || '-' || left(app.sha256_texto(v_cfg::text), 8);
  update public.dfp_ciencia_regras_versoes set vigente_ate = clock_timestamp() where tenant_id = p_tenant and vigente_ate is null;
  insert into public.dfp_ciencia_regras_versoes (tenant_id, versao, config, vigente_de) values (p_tenant, v_ver, v_cfg, clock_timestamp());
  return v_ver;
end $$;

create or replace function app.ciencia_regra(p_tenant text, p_versao text, p_tipo text, p_natureza text, p_informativa boolean) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_cfg jsonb; v_ver text := p_versao; v_chave text; v_nat text := case when p_natureza = 'PJ' then 'PJ' else 'PF' end;
        v_piso text; v_min text; v_quals jsonb; v_remoto jsonb; v_colab text; v_def integer;
begin
  v_def := coalesce(case when (select t.canais->>'prazo_defesa_intimacao' from public.dfp_tenants t where t.id = p_tenant) ~ '^\d{1,3}$'
                         then (select (t.canais->>'prazo_defesa_intimacao')::integer from public.dfp_tenants t where t.id = p_tenant) end, 30);
  select r.config into v_cfg from public.dfp_ciencia_regras_versoes r where r.tenant_id = p_tenant and r.versao = p_versao;
  if v_cfg is null then
    v_cfg := app.cfg_ciencia(p_tenant);
    v_ver := coalesce((select r.versao from public.dfp_ciencia_regras_versoes r where r.tenant_id = p_tenant and r.vigente_ate is null
                        and r.config = v_cfg order by r.vigente_de desc limit 1), 'NAO_VERSIONADA');
  end if;
  v_chave := case when p_tipo = 'NOTIFICAÇÃO' and coalesce(p_informativa, false) then 'NOTIFICAÇÃO INFORMATIVA' else p_tipo end;
  v_piso := case when v_chave in ('TERMO DE ORIENTAÇÃO', 'NOTIFICAÇÃO INFORMATIVA') then 'S1' else 'N2' end;
  v_min := upper(coalesce(v_cfg->'nivel_minimo'->v_chave->>v_nat, v_piso));
  if v_min not in ('S1', 'N2', 'Q3') or app.nivel_rank(v_min) < app.nivel_rank(v_piso) then v_min := v_piso; end if;
  v_colab := case when p_tipo = 'AUTO DE INFRAÇÃO' then coalesce(v_cfg->>'pj_colaborador_auto', 'exige_gerente_ausente') else 'aceita' end;
  if v_nat = 'PF' then
    v_quals := jsonb_build_array('TITULAR', 'REPRESENTANTE_LEGAL', 'PROCURADOR');
    v_remoto := jsonb_build_array('TITULAR');
  else
    v_quals := jsonb_build_array('REPRESENTANTE_LEGAL', 'PROCURADOR', 'PREPOSTO_GERENTE')
               || case when v_colab = 'nao_aceita' then '[]'::jsonb else jsonb_build_array('COLABORADOR') end;
    v_remoto := jsonb_build_array('REPRESENTANTE_LEGAL')
               || case when v_min = 'S1' then jsonb_build_array('PREPOSTO_GERENTE', 'COLABORADOR') else '[]'::jsonb end;
  end if;
  return jsonb_build_object(
    'versao', v_ver, 'tipo', p_tipo, 'tipo_regra', v_chave, 'natureza', v_nat, 'informativa', v_chave = 'NOTIFICAÇÃO INFORMATIVA',
    'minimo', v_min, 'piso', v_piso,
    'qualidades_presencial', v_quals, 'qualidades_remoto', v_remoto,
    'meios', coalesce(v_cfg->'meios', jsonb_build_array('PESSOAL', 'AR', 'EDITAL', 'ELETRONICO_CONFIRMADO')),
    'edital_dias', app.cfg_int(v_cfg, 'edital_dias', 15, 15, 60),
    'edital_pos_recusa', coalesce((v_cfg->'fundamento'->>'edital_pos_recusa')::boolean, false),
    'edital_diligencias_minimas', app.cfg_int(v_cfg, 'edital_diligencias_minimas', 2, 2, 5),
    'ar_mao_propria', v_nat = 'PF' and coalesce(v_cfg->'ar_mao_propria_pf', '["AUTO DE INFRAÇÃO"]'::jsonb) ? p_tipo,
    'procurador_especifico', coalesce(v_cfg->'procurador_poderes_especificos', '["AUTO DE INFRAÇÃO"]'::jsonb) ? p_tipo,
    'pj_colaborador_auto', v_colab,
    'defesa_dias', case when p_tipo = 'AUTO DE INFRAÇÃO' then v_def end,
    'fundamento', jsonb_build_object('lei_posturas', coalesce(v_cfg->'fundamento'->>'lei_posturas', ''),
        'artigo_ciencia', coalesce(v_cfg->'fundamento'->>'artigo_ciencia', ''),
        'ato_nivel_minimo', coalesce(v_cfg->'fundamento'->>'ato_nivel_minimo', ''),
        'lei_processo_local', coalesce(v_cfg->'fundamento'->>'lei_processo_local', ''),
        'lei_dte', coalesce(v_cfg->'fundamento'->>'lei_dte', '')));
end $$;

create or replace function app.regra_do_documento(p_doc public.dfp_documentos) returns jsonb
language sql stable security definer set search_path = ''
as $$ select coalesce(p_doc.ciencia_regra, app.ciencia_regra(p_doc.tenant_id, p_doc.ciencia_regra_versao, p_doc.tipo,
    coalesce(p_doc.sujeito_natureza, app.natureza_documento(p_doc.cnpj), 'PF'), coalesce((p_doc.payload->>'notificacao_informativa')::boolean, false))) $$;

create or replace function app.ciencia_vigente(p_doc public.dfp_documentos) returns boolean
language sql stable set search_path = ''
as $$ select p_doc.ciencia_em is not null and p_doc.entrega_situacao = 'CIENTE' $$;

-- nível exigido para a confirmação eletrônica (e-mail ou WhatsApp) e para a forma gov.br/ICP no pessoal
create or replace function app.nivel_eletronico(p_regra jsonb, p_ato_ok boolean, p_canal text) returns text
language sql immutable set search_path = ''
as $$ select case when not p_ato_ok or p_regra->>'minimo' = 'Q3' then 'Q3'
                  when p_canal = 'EMAIL' and p_regra->>'minimo' = 'S1' then 'S1'
                  else 'N2' end $$;

-- 6. Pressupostos do edital (Súmula 414 do STJ, por analogia; CPC, art. 256, §3º) ---------------------------------------
create or replace function app.edital_pressupostos(p_doc public.dfp_documentos) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_regra jsonb := app.regra_do_documento(p_doc); v_corte timestamptz; v_recusa boolean; v_ar_frustrado boolean; v_ar_endereco boolean;
        v_tent integer; v_tent_pos integer; v_ult_dev timestamptz; v_dilig_nao integer; v_dilig_cad integer; v_falecido boolean;
        v_faltam text[] := '{}'; v_min integer; v_novo_sem_tentativa boolean := false;
begin
  if not ((v_regra->'meios') ? 'EDITAL') then
    return jsonb_build_object('ok', false, 'base', null, 'faltam', jsonb_build_array('o edital não é meio previsto no Código de Posturas do município'));
  end if;
  if exists (select 1 from public.dfp_entregas e where e.documento_id = p_doc.id and e.meio = 'AR' and e.evento = 'DEVOLVIDO' and e.detalhes->>'motivo' = 'FALECIDO') then
    return jsonb_build_object('ok', false, 'base', null, 'faltam', jsonb_build_array('AR devolvido: falecido — a chefia decide (CF, art. 5º, XLV)'));
  end if;
  -- endereço localizado por diligência: só valem os fatos posteriores; e é preciso tentar no endereço localizado
  select max(e.registrado_em) into v_corte from public.dfp_entregas e
   where e.documento_id = p_doc.id and e.evento = 'DILIGENCIA_CADASTRAL' and e.detalhes->>'endereco_localizado' = 'SIM';
  if v_corte is not null and not exists (select 1 from public.dfp_entregas e where e.documento_id = p_doc.id and e.registrado_em > v_corte
                                           and e.evento in ('TENTATIVA_FRUSTRADA', 'POSTADO', 'RECUSA_REGISTRADA')) then
    v_novo_sem_tentativa := true;
  end if;
  v_corte := coalesce(v_corte, '-infinity'::timestamptz);
  select coalesce(bool_or(e.evento = 'RECUSA_REGISTRADA'), false),
         coalesce(bool_or(e.meio = 'AR' and e.evento = 'DEVOLVIDO' and e.detalhes->>'motivo' in ('AUSENTE', 'NAO_PROCURADO', 'RECUSADO')), false),
         coalesce(bool_or(e.meio = 'AR' and e.evento = 'DEVOLVIDO' and e.detalhes->>'motivo' in ('MUDOU_SE', 'DESCONHECIDO', 'ENDERECO_INSUFICIENTE', 'NAO_EXISTE_NUMERO')), false),
         count(*) filter (where e.evento = 'TENTATIVA_FRUSTRADA'),
         max(e.registrado_em) filter (where e.meio = 'AR' and e.evento = 'DEVOLVIDO'
                                        and e.detalhes->>'motivo' in ('MUDOU_SE', 'DESCONHECIDO', 'ENDERECO_INSUFICIENTE', 'NAO_EXISTE_NUMERO'))
    into v_recusa, v_ar_frustrado, v_ar_endereco, v_tent, v_ult_dev
    from public.dfp_entregas e where e.documento_id = p_doc.id and e.registrado_em > v_corte;
  -- diligências que NÃO localizaram endereço, depois do AR devolvido por endereço (ao menos uma em cadastro oficial)
  select count(*), count(*) filter (where e.detalhes->>'tipo' in ('CADASTRO_MOBILIARIO', 'CADASTRO_IMOBILIARIO', 'CNPJ_RECEITA', 'CONCESSIONARIA'))
    into v_dilig_nao, v_dilig_cad
    from public.dfp_entregas e where e.documento_id = p_doc.id and e.evento = 'DILIGENCIA_CADASTRAL' and e.detalhes->>'endereco_localizado' = 'NAO'
     and e.registrado_em > greatest(v_corte, coalesce(v_ult_dev, '-infinity'::timestamptz));
  select count(*) into v_tent_pos from public.dfp_entregas e where e.documento_id = p_doc.id and e.evento = 'TENTATIVA_FRUSTRADA'
     and e.registrado_em > greatest(v_corte, coalesce(v_ult_dev, '-infinity'::timestamptz));
  v_min := (v_regra->>'edital_diligencias_minimas')::integer;
  if v_novo_sem_tentativa then
    return jsonb_build_object('ok', false, 'base', null,
      'faltam', jsonb_build_array('a diligência localizou endereço: tente a entrega pessoal ou o AR nesse endereço antes do edital'));
  end if;
  if v_recusa and (v_regra->>'edital_pos_recusa')::boolean then
    return jsonb_build_object('ok', true, 'base', 'RECUSA_LEI_LOCAL', 'faltam', '[]'::jsonb);
  end if;
  if v_ar_frustrado and (v_tent > 0 or v_recusa) then
    return jsonb_build_object('ok', true, 'base', 'AR_E_PESSOAL_FRUSTRADOS', 'faltam', '[]'::jsonb);
  end if;
  if v_ar_endereco and v_dilig_cad >= 1 and v_dilig_nao + least(v_tent_pos, 1) >= v_min then
    return jsonb_build_object('ok', true, 'base', 'ENDERECO_INCERTO', 'faltam', '[]'::jsonb);
  end if;
  if not v_ar_frustrado and not v_ar_endereco then
    v_faltam := v_faltam || 'AR devolvido (ausente, não procurado ou recusado) somado à entrega pessoal frustrada, ou AR devolvido por endereço inexistente/mudança'::text;
  end if;
  if v_ar_frustrado and v_tent = 0 and not v_recusa then v_faltam := v_faltam || 'tentativa de entrega pessoal frustrada (com foto) ou recusa registrada'::text; end if;
  if v_ar_endereco and (v_dilig_cad < 1 or v_dilig_nao + least(v_tent_pos, 1) < v_min) then
    v_faltam := v_faltam || format('endereço incerto: depois do AR devolvido, ao menos %s diligências que não localizaram o sujeito, uma delas em cadastro oficial (mobiliário, imobiliário, CNPJ ou concessionária)', v_min)::text;
  end if;
  if v_recusa and not (v_regra->>'edital_pos_recusa')::boolean and not v_ar_frustrado then
    v_faltam := v_faltam || 'depois da recusa, envie por AR: a lei local não autoriza o edital direto'::text;
  end if;
  return jsonb_build_object('ok', false, 'base', null, 'faltam', to_jsonb(v_faltam));
end $$;

create or replace function app.ciencia_disponibilidade(p_doc public.dfp_documentos) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_regra jsonb := app.regra_do_documento(p_doc); v_ok boolean := app.ato_nivel_ok(p_doc.tenant_id);
        v_formas jsonb := '[]'::jsonb; v_bloq text[] := '{}'; v_demo boolean := app.demonstracao(p_doc.tenant_id);
begin
  if v_regra->>'minimo' = 'S1' and v_ok then v_formas := v_formas || '["CONFIRMACAO_CELULAR"]'::jsonb; end if;
  v_formas := v_formas || '["GOVBR_ICP"]'::jsonb;
  if v_regra->>'minimo' <> 'Q3' then v_formas := v_formas || '["VIA_ASSINADA"]'::jsonb; end if;
  if not v_ok then v_bloq := v_bloq || 'S1 e gov.br indisponíveis: falta o decreto do nível mínimo (Lei 14.063/2020, art. 5º) — use via assinada, ICP-Brasil ou AR'::text; end if;
  if not v_demo and not app.fundamento_ciencia_ok(p_doc.tenant_id) then
    v_bloq := v_bloq || case when app.em_transicao(p_doc.tenant_id) then 'transição: cadastre o artigo do Código de Posturas sobre a ciência até ' || to_char(app.data_valida(app.cfg_ciencia(p_doc.tenant_id)->>'transicao_ate'), 'DD/MM/YYYY')
                             else 'cadastre o artigo do Código de Posturas sobre a ciência (Administração → Preferências)' end;
  end if;
  return jsonb_build_object('ato_ok', v_ok, 'demonstracao', v_demo, 'transicao', app.em_transicao(p_doc.tenant_id),
    'formas_presenciais', v_formas, 'govbr_somente_icp', not v_ok or v_regra->>'minimo' = 'Q3',
    'eletronico', (v_regra->'meios') ? 'ELETRONICO_CONFIRMADO',
    'nivel_email', app.nivel_eletronico(v_regra, v_ok, 'EMAIL'), 'nivel_whatsapp', app.nivel_eletronico(v_regra, v_ok, 'WHATSAPP'),
    'edital', app.edital_pressupostos(p_doc), 'bloqueios', to_jsonb(v_bloq));
end $$;

-- 7. Gravação única com renovação controlada ----------------------------------------------------------------------------
create or replace function app.documentos_fase3_imutaveis() returns trigger
language plpgsql set search_path = ''
as $$
declare v_renov boolean;
begin
  v_renov := new.ciencia_registro_id is distinct from old.ciencia_registro_id and old.ciencia_em is not null
             and exists (select 1 from public.dfp_ciencias c where c.id = new.ciencia_registro_id and c.documento_id = old.id and c.renovacao
                           and c.renova_registro_id is not distinct from old.ciencia_registro_id);
  if (new.prazo_dias, new.auto_hipotese, new.intimacao_vinculada_id, new.dispositivo_autuacao_id, new.fundamento_autuacao_direta)
     is distinct from (old.prazo_dias, old.auto_hipotese, old.intimacao_vinculada_id, old.dispositivo_autuacao_id, old.fundamento_autuacao_direta)
     or (old.prazo_vencimento is not null and new.prazo_vencimento is distinct from old.prazo_vencimento and not v_renov)
     or (old.prazo_inicio is not null and new.prazo_inicio is distinct from old.prazo_inicio and not v_renov)
     or (old.sujeito_natureza is not null and new.sujeito_natureza is distinct from old.sujeito_natureza)
     or (old.ciencia_regra is not null and new.ciencia_regra is distinct from old.ciencia_regra)
     or (old.ciencia_regra_versao is not null and new.ciencia_regra_versao is distinct from old.ciencia_regra_versao) then
    raise exception 'DFP: documento oficial é imutável — emita um ato retificador' using errcode = '42501';
  end if;
  return new;
end $$;

create or replace function app.documentos_ciencia_unica() returns trigger
language plpgsql set search_path = ''
as $$ begin
  if old.ciencia_em is not null and (new.ciencia_em, new.ciencia_meio, new.ciencia_registro_id) is distinct from (old.ciencia_em, old.ciencia_meio, old.ciencia_registro_id)
     and not (old.entrega_situacao <> 'CIENTE'
              and exists (select 1 from public.dfp_ciencias c where c.id = new.ciencia_registro_id and c.documento_id = old.id and c.renovacao
                            and c.renova_registro_id is not distinct from old.ciencia_registro_id)) then
    raise exception 'DFP: a ciência é de gravação única' using errcode = '42501';
  end if;
  if old.assinatura_meio is not null and new.assinatura_meio is distinct from old.assinatura_meio then
    raise exception 'DFP: o meio de assinatura é de gravação única' using errcode = '42501';
  end if;
  if old.entrega_situacao = 'CIENTE' and new.entrega_situacao <> 'CIENTE'
     and not (new.entrega_situacao = 'CIENCIA_A_RENOVAR' and exists (select 1 from public.dfp_entregas e where e.documento_id = old.id
              and e.evento = 'CIENCIA_RENOVACAO_ABERTA' and e.detalhes->>'ciencia_registro_id' is not distinct from old.ciencia_registro_id::text)) then
    raise exception 'DFP: documento com ciência não volta a pendente de entrega' using errcode = '42501';
  end if;
  return new;
end $$;

-- 8. Núcleo da entrega ----------------------------------------------------------------------------------------------------
-- arquivo de prova: na pasta de ciência do município, com o id do documento no nome e enviado pelo próprio usuário
create or replace function app.arquivo_ciencia_ok(p_tenant text, p_path text, p_sha text, p_dono text default null, p_documento text default null) returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce(p_path, '') like p_tenant || '/ciencia/%' and coalesce(p_path, '') not like '%..%' and coalesce(p_sha, '') ~ '^[0-9a-f]{64}$'
   and (p_documento is null or position(p_documento in substr(p_path, length(p_tenant) + 10)) > 0)
   and exists (select 1 from storage.objects o where o.bucket_id = 'dfp-documentos' and o.name = p_path
                 and (p_dono is null or o.owner_id = p_dono)) $$;

create or replace function app.registrar_pii(p_entrega uuid, p_tenant text, p jsonb) returns void
language plpgsql security definer set search_path = ''
as $$
declare v_anos integer := app.cfg_int(app.cfg_ciencia(p_tenant), 'pii_retencao_anos', 8, 5, 30);
begin
  if p is null or p = '{}'::jsonb then return; end if;
  insert into public.dfp_entrega_pii (entrega_id, tenant_id, doc_cifrado, telefone_cifrado, email_cifrado, ip, user_agent, geo, anonimizar_apos)
  values (p_entrega, p_tenant, app.pii_cifrar(p->>'doc'), app.pii_cifrar(p->>'telefone'), app.pii_cifrar(p->>'email'),
          left(p->>'ip', 64), left(p->>'user_agent', 300), case when jsonb_typeof(p->'geo') = 'object' then p->'geo' end,
          app.hoje(p_tenant) + make_interval(years => v_anos))
  on conflict (entrega_id) do nothing;
end $$;

create or replace function app.ip_truncado(p text) returns text
language sql immutable set search_path = ''
as $$ select case when coalesce(p, '') ~ '^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}' then regexp_replace(split_part(p, ',', 1), '\.\d{1,3}\s*$', '.0') || '/24'
                  when position(':' in coalesce(p, '')) > 0 then array_to_string((string_to_array(split_part(p, ',', 1), ':'))[1:3], ':') || '::/48'
                  else '' end $$;

create or replace function app.navegador_familia(p text) returns text
language sql immutable set search_path = ''
as $$ select case when p ~* 'edg/' then 'Edge' when p ~* 'samsungbrowser' then 'Samsung Internet' when p ~* '(chrome|crios)/' then 'Chrome'
                  when p ~* '(firefox|fxios)/' then 'Firefox' when p ~* 'safari/' then 'Safari' when coalesce(p, '') = '' then '' else 'outro' end
              || case when p ~* 'android' then ' (Android)' when p ~* '(iphone|ipad|ios)' then ' (iOS)' when p ~* 'windows' then ' (Windows)'
                      when p ~* 'mac os' then ' (macOS)' when p ~* 'linux' then ' (Linux)' else '' end $$;

-- trilha da entrega: hash encadeado por documento; CPF/telefone/e-mail/IP completos vão só para a tabela cifrada
create or replace function app.registrar_entrega(p_doc public.dfp_documentos, p_meio text, p_evento text, p_det jsonb, p_por text) returns uuid
language plpgsql security definer set search_path = ''
as $$
declare v_id uuid; v_ant text; v_det jsonb := coalesce(p_det, '{}'::jsonb); v_pii jsonb; v_doc text; v_em timestamptz := clock_timestamp();
begin
  perform 1 from public.dfp_documentos d where d.id = p_doc.id for update;
  select e.hash_sha256 into v_ant from public.dfp_entregas e where e.documento_id = p_doc.id order by e.registrado_em desc, e.id desc limit 1;
  v_doc := coalesce(nullif(v_det->>'cpf', ''), nullif(v_det->>'doc_numero', ''));
  v_pii := jsonb_strip_nulls(jsonb_build_object('doc', v_doc, 'telefone', nullif(v_det->>'telefone', ''), 'email', nullif(v_det->>'email', ''),
             'ip', nullif(v_det->>'ip', ''), 'user_agent', nullif(v_det->>'user_agent', ''),
             'geo', case when jsonb_typeof(v_det->'geo') = 'object' then v_det->'geo' end));
  if v_doc is not null then
    v_det := v_det || jsonb_build_object('doc_hmac', app.doc_hmac(p_doc.tenant_id, v_doc),
                                         'doc_mascarado', case when length(app.so_digitos(v_doc)) = 11 and coalesce(v_det->>'doc_tipo', 'CPF') = 'CPF'
                                                               then app.cpf_mascarado(v_doc) else '***' || right(v_doc, 3) end);
  end if;
  if v_det->>'ip' is not null then v_det := v_det || jsonb_build_object('ip_truncado', app.ip_truncado(v_det->>'ip')); end if;
  if v_det->>'user_agent' is not null then v_det := v_det || jsonb_build_object('navegador', app.navegador_familia(v_det->>'user_agent')); end if;
  if jsonb_typeof(v_det->'geo') = 'object' and (v_det->'geo'->>'lat') ~ '^-?\d+(\.\d+)?$' and (v_det->'geo'->>'lng') ~ '^-?\d+(\.\d+)?$' then
    v_det := v_det || jsonb_build_object('geo_aprox', jsonb_build_object('lat', round((v_det->'geo'->>'lat')::numeric, 3),
                                         'lng', round((v_det->'geo'->>'lng')::numeric, 3), 'precisao_m', v_det->'geo'->'precisao'));
  end if;
  v_det := v_det - 'cpf' - 'doc_numero' - 'telefone' - 'email' - 'ip' - 'user_agent' - 'geo';
  insert into public.dfp_entregas (tenant_id, documento_id, meio, evento, detalhes, registrado_por, registrado_em, hash_anterior, hash_sha256)
  values (p_doc.tenant_id, p_doc.id, p_meio, p_evento, v_det, p_por, v_em, v_ant,
          encode(extensions.digest(convert_to(jsonb_build_object('documento', p_doc.numero_doc, 'meio', p_meio, 'evento', p_evento,
            'detalhes', v_det, 'por', p_por, 'em', v_em, 'anterior', v_ant)::text, 'UTF8'), 'sha256'), 'hex'))
  returning id into v_id;
  if v_pii <> '{}'::jsonb then perform app.registrar_pii(v_id, p_doc.tenant_id, v_pii); end if;
  perform app.auditar('ENTREGA_' || p_meio || '_' || p_evento, 'documento', p_doc.numero_doc,
    jsonb_build_object('entrega_id', v_id) || (v_det - 'doc_hmac'), p_doc.tenant_id);
  return v_id;
end $$;

-- a função antiga (5 argumentos) não registra mais nada
create or replace function app.registrar_ciencia(p_doc public.dfp_documentos, p_meio text, p_data date, p_det jsonb, p_por text) returns jsonb
language plpgsql security definer set search_path = ''
as $$ begin
  raise exception 'DFP: app.registrar_ciencia (5 argumentos) foi substituída — use a versão com nível e qualidade' using errcode = '0A000';
end $$;

create or replace function app.registrar_ciencia(p_doc public.dfp_documentos, p_meio text, p_data date, p_ocorrida_em timestamptz,
  p_nivel text, p_qualidade text, p_det jsonb, p_por text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v public.dfp_documentos; v_regra jsonb; v_meio_regra text; v_nivel text := upper(coalesce(p_nivel, '')); v_qual text := upper(coalesce(p_qualidade, ''));
        v_renov boolean; v_ini date; v_venc date; v_def_venc date; v_def integer; v_id uuid; v_hash text; v_ant text; v_det jsonb := coalesce(p_det, '{}'::jsonb);
        v_hoje date; v_min text; v_em timestamptz := clock_timestamp(); v_emissao date;
begin
  select * into v from public.dfp_documentos d where d.id = p_doc.id for update;
  if v.status_doc in ('CANCELADO', 'RETIFICADO', 'RASCUNHO') or v.assinatura_meio is null then
    raise exception 'DFP: documento cancelado/retificado ou sem assinatura juridicamente válida — não recebe ciência' using errcode = '22023';
  end if;
  v_emissao := (v.emitido_em at time zone app.fuso(v.tenant_id))::date;
  if v.ciencia_em is not null and v.entrega_situacao = 'CIENTE' then
    return jsonb_build_object('ja_registrada', true, 'ciencia_em', v.ciencia_em, 'prazo_vencimento', v.prazo_vencimento, 'nivel', v.ciencia_nivel);
  end if;
  v_renov := v.ciencia_em is not null;
  v_hoje := app.hoje(v.tenant_id);
  v_regra := app.regra_do_documento(v);
  v_meio_regra := case p_meio when 'PRESENCIAL' then 'PESSOAL' when 'AR' then 'AR' when 'DIARIO_OFICIAL' then 'EDITAL'
                              when 'EMAIL_CONFIRMADO' then 'ELETRONICO_CONFIRMADO' when 'WHATSAPP_CONFIRMADO' then 'ELETRONICO_CONFIRMADO'
                              when 'DOMICILIO_ELETRONICO' then 'DOMICILIO_ELETRONICO' when 'COMPARECIMENTO' then 'COMPARECIMENTO' end;
  if v_meio_regra is null then raise exception 'DFP: meio de ciência não vigente — o Código de Posturas exige confirmação' using errcode = '22023'; end if;
  if v_meio_regra not in ('COMPARECIMENTO', 'DOMICILIO_ELETRONICO') and not ((v_regra->'meios') ? v_meio_regra) then
    raise exception 'DFP: meio de ciência não previsto no Código de Posturas do município (%)', v_meio_regra using errcode = '22023';
  end if;
  v_min := v_regra->>'minimo';
  if p_meio in ('PRESENCIAL', 'EMAIL_CONFIRMADO', 'WHATSAPP_CONFIRMADO') then
    if v_nivel not in ('S1', 'M2', 'A2', 'Q3') then raise exception 'DFP: nível da ciência inválido' using errcode = '22023'; end if;
    if app.nivel_rank(v_nivel) < app.nivel_rank(v_min) then
      raise exception 'DFP: nível abaixo do mínimo deste ato (exigido %: %)', v_min,
        case v_min when 'Q3' then 'assinatura qualificada ICP-Brasil' else 'via assinada à mão, gov.br ou ICP-Brasil' end using errcode = '22023';
    end if;
    if v_nivel in ('S1', 'A2') and not app.ato_nivel_ok(v.tenant_id) then
      raise exception 'DFP: S1 e gov.br indisponíveis — falta o decreto do nível mínimo (Lei 14.063/2020, art. 5º). Use via assinada, ICP-Brasil ou AR' using errcode = '22023';
    end if;
    if not ((case when p_meio = 'PRESENCIAL' then v_regra->'qualidades_presencial' else v_regra->'qualidades_remoto' end) ? v_qual) then
      raise exception 'DFP: qualidade do recebedor não aceita para este ato (%, %)', v_regra->>'tipo_regra', v_regra->>'natureza' using errcode = '22023';
    end if;
  else
    v_nivel := case p_meio when 'AR' then 'AR' when 'DIARIO_OFICIAL' then 'EDITAL' when 'COMPARECIMENTO' then 'COMPARECIMENTO' else 'DOMICILIO' end;
    v_min := null;
    if v_qual = '' then v_qual := 'NAO_SE_APLICA'; end if;
  end if;
  if p_data is null or p_data < v_emissao or (p_meio <> 'DIARIO_OFICIAL' and p_data > v_hoje) then
    raise exception 'DFP: data da ciência inválida (entre a emissão e hoje)' using errcode = '22023';
  end if;
  v_ini := app.prazo_inicio(v.tenant_id, p_data);
  if v.tipo = 'INTIMAÇÃO' and coalesce(v.prazo_dias, 0) > 0 then
    v_venc := app.vencimento(v.tenant_id, v_ini - 1, v.prazo_dias);
  elsif v.tipo = 'AUTO DE INFRAÇÃO' then
    -- prazo de defesa congelado na regra do ato (emissão); gravado como vencimento do Auto
    v_def := coalesce((v_regra->>'defesa_dias')::integer,
                      case when (select t.canais->>'prazo_defesa_intimacao' from public.dfp_tenants t where t.id = v.tenant_id) ~ '^\d{1,3}$'
                           then (select (t.canais->>'prazo_defesa_intimacao')::integer from public.dfp_tenants t where t.id = v.tenant_id) end, 30);
    v_def_venc := app.vencimento(v.tenant_id, v_ini - 1, v_def);
    v_venc := v_def_venc;
  end if;
  select e.hash_sha256 into v_ant from public.dfp_entregas e where e.documento_id = v.id order by e.registrado_em desc, e.id desc limit 1;
  v_hash := encode(extensions.digest(convert_to(jsonb_build_object('documento', v.numero_doc, 'meio', p_meio, 'data', p_data, 'nivel', v_nivel,
              'qualidade', v_qual, 'regra_versao', coalesce(v.ciencia_regra_versao, v_regra->>'versao'), 'detalhes', v_det - 'doc_hmac',
              'por', p_por, 'em', v_em, 'anterior', v_ant)::text, 'UTF8'), 'sha256'), 'hex');
  insert into public.dfp_ciencias (tenant_id, documento_id, meio, ocorrida_em, detalhes, registrado_por, registrado_em, hash_sha256,
         nivel, nivel_minimo, natureza, qualidade, recebedor_nome, recebedor_doc_hmac, recebedor_doc_mascarado, regra_versao, fundamento_legal,
         ocorrida_ts, prazo_inicio, hash_anterior, renova_registro_id, renovacao, declaracao_versao)
  values (v.tenant_id, v.id, p_meio, p_data, v_det - 'doc_hmac', p_por, v_em, v_hash,
          v_nivel, v_min, v_regra->>'natureza', v_qual, left(nullif(v_det->>'recebedor', ''), 160), nullif(v_det->>'doc_hmac', ''),
          nullif(v_det->>'doc_mascarado', ''), coalesce(v.ciencia_regra_versao, v_regra->>'versao'),
          (v_regra->'fundamento') || jsonb_build_object('lei_9784', 'Lei 9.784/1999, arts. 26 e 66 (subsidiária)'),
          coalesce(p_ocorrida_em, clock_timestamp()), v_ini, v_ant, case when v_renov then v.ciencia_registro_id end, v_renov,
          nullif(v_det->>'declaracao_versao', ''))
  returning id into v_id;
  if v.tipo = 'INTIMAÇÃO' and v_venc is not null then
    insert into public.dfp_revistorias (tenant_id, documento_id, demanda_id, fiscal_id, numero_doc, razao_social, previsto_para)
    values (v.tenant_id, v.id, v.demanda_id, v.fiscal_id, v.numero_doc, coalesce(v.razao_social, ''), v_venc)
    on conflict (documento_id) do update set previsto_para = excluded.previsto_para, atualizado_em = now()
      where public.dfp_revistorias.status = 'PENDENTE';
  end if;
  update public.dfp_documentos set ciencia_em = p_data, ciencia_meio = p_meio, ciencia_registro_id = v_id, entrega_situacao = 'CIENTE',
         ciencia_nivel = v_nivel, ciencia_ocorrida_em = coalesce(p_ocorrida_em, clock_timestamp()), prazo_inicio = v_ini,
         ciencia_anterior_registro_id = case when v_renov then v.ciencia_registro_id else ciencia_anterior_registro_id end,
         prazo_vencimento = case when v_venc is not null then v_venc else prazo_vencimento end,
         sujeito_natureza = coalesce(sujeito_natureza, v_regra->>'natureza'),
         status_doc = case when status_doc in ('EMITIDO', 'ASSINADO') then 'ENVIADO' else status_doc end
   where id = v.id;
  perform app.auditar(case when v_renov then 'CIENCIA_RENOVADA' else 'CIENCIA_REGISTRADA' end, 'documento', v.numero_doc,
    jsonb_build_object('meio', p_meio, 'data', p_data, 'nivel', v_nivel, 'minimo', v_min, 'qualidade', v_qual, 'hash', v_hash,
                       'prazo_inicio', v_ini, 'prazo_vencimento', v_venc, 'renova', case when v_renov then v.ciencia_registro_id end), v.tenant_id);
  return jsonb_build_object('ciencia_em', p_data, 'meio', p_meio, 'nivel', v_nivel, 'nivel_minimo', v_min, 'qualidade', v_qual,
    'hash_sha256', v_hash, 'prazo_inicio', v_ini, 'prazo_vencimento', v_venc, 'revistoria_em', case when v.tipo = 'INTIMAÇÃO' then v_venc end, 'defesa_vencimento', v_def_venc,
    'renovacao', v_renov, 'ciencia_id', v_id);
end $$;

-- documento do servidor e condição de entrega (aceita a renovação; bloqueio da chefia; fundamento legal)
create or replace function app.doc_para_entrega(p_documento_id text, p_me public.dfp_servidores) returns public.dfp_documentos
language plpgsql volatile security definer set search_path = ''
as $$
declare v public.dfp_documentos; v_chefia boolean := p_me.role in ('coordenador', 'diretor', 'admin');
begin
  select * into v from public.dfp_documentos d where d.id = p_documento_id and d.tenant_id = p_me.tenant_id;
  if v.id is null then raise exception 'DFP: documento não encontrado' using errcode = '22023'; end if;
  if v.fiscal_id is distinct from p_me.id and not v_chefia then
    raise exception 'DFP: sem permissão para este documento' using errcode = '42501';
  end if;
  if v.status_doc in ('CANCELADO', 'RETIFICADO') then raise exception 'DFP: documento cancelado/retificado' using errcode = '22023'; end if;
  if v.ciencia_em is not null and v.entrega_situacao = 'CIENTE' then
    raise exception 'DFP: a ciência deste documento já foi registrada em %', to_char(v.ciencia_em, 'DD/MM/YYYY') using errcode = '22023';
  end if;
  if v.entrega_situacao = 'BLOQUEADO_CHEFIA' and not v_chefia then
    raise exception 'DFP: entrega bloqueada — aguarde a decisão da chefia' using errcode = '42501';
  end if;
  if v.assinatura_meio is null then
    raise exception 'DFP: o documento ainda não foi assinado por meio juridicamente válido (gov.br, ICP-Brasil ou SEI) e não pode ser entregue'
      using errcode = '22023';
  end if;
  if not app.demonstracao(v.tenant_id) and not app.fundamento_ciencia_ok(v.tenant_id) then
    if not app.em_transicao(v.tenant_id) then
      raise exception 'DFP: cadastre o fundamento legal da ciência (lei e artigo do Código de Posturas) em Administração → Preferências antes de entregar documentos'
        using errcode = '22023';
    end if;
    perform app.notificar_chefia(v.tenant_id, 'CONFIG_CIENCIA_PENDENTE', 'fundamento', 'Fundamento legal da ciência pendente',
      'Cadastre a lei e o artigo do Código de Posturas sobre a ciência antes do fim da transição.');
  end if;
  return v;
end $$;

-- validação do recebedor na entrega pessoal (qualidade, documento, provas, maioridade, gerente ausente, localização)
create or replace function app.validar_recebedor(p_doc public.dfp_documentos, p_regra jsonb, p jsonb, p_forma text) returns jsonb
language plpgsql volatile security definer set search_path = ''
as $$
declare v_nome text := trim(coalesce(p->>'nome', '')); v_tipo_doc text := upper(coalesce(nullif(p->>'doc_tipo', ''), 'CPF'));
        v_cpf text := app.so_digitos(p->>'cpf'); v_qual text := upper(coalesce(p->>'qualidade', '')); v_cargo text := trim(coalesce(p->>'cargo', ''));
        v_nat text := p_regra->>'natureza'; v_cpf_ato text := app.cpf_do_ato(p_doc.cnpj); v_det jsonb; v_provas jsonb := '[]'::jsonb;
        v_dono text := auth.uid()::text; v_poderes text := upper(coalesce(p->>'poderes', '')); v_qsa uuid; v_geo jsonb;
begin
  if length(v_nome) < 5 or v_nome !~ '\S+\s+\S+' then raise exception 'DFP: informe o nome completo de quem recebe' using errcode = '22023'; end if;
  if v_tipo_doc not in ('CPF', 'RNM', 'PASSAPORTE') then raise exception 'DFP: documento do recebedor inválido (CPF, RNM ou passaporte)' using errcode = '22023'; end if;
  if v_tipo_doc = 'CPF' then
    if length(v_cpf) <> 11 or not app.cpf_valido(v_cpf) then raise exception 'DFP: CPF do recebedor inválido' using errcode = '22023'; end if;
  else
    if p_forma <> 'VIA_ASSINADA' then raise exception 'DFP: recebedor sem CPF (RNM ou passaporte) só assina a via impressa' using errcode = '22023'; end if;
    if length(regexp_replace(coalesce(p->>'doc_numero', ''), '[^0-9A-Za-z]', '', 'g')) < 5 or length(trim(coalesce(p->>'doc_pais', ''))) < 2 then
      raise exception 'DFP: informe o número e o país do documento do recebedor' using errcode = '22023';
    end if;
  end if;
  if not coalesce((p->>'maior_idade')::boolean, false) then
    raise exception 'DFP: confirme que o recebedor é maior de 18 anos (Código Civil, art. 5º)' using errcode = '22023';
  end if;
  if not coalesce((p->>'doc_conferido')::boolean, false) then
    raise exception 'DFP: confira o documento de identidade original do recebedor e marque a conferência' using errcode = '22023';
  end if;
  if v_qual = '' then raise exception 'DFP: marque a qualidade de quem recebe' using errcode = '22023'; end if;
  if v_nat = 'PF' and v_qual in ('PREPOSTO_GERENTE', 'COLABORADOR') then
    raise exception 'DFP: pessoa física: recebe o próprio titular, o representante legal ou o procurador — colaborador não recebe' using errcode = '22023';
  end if;
  if not ((p_regra->'qualidades_presencial') ? v_qual) then
    raise exception 'DFP: qualidade do recebedor não aceita para este ato (%, %)', p_regra->>'tipo_regra', v_nat using errcode = '22023';
  end if;
  if v_qual = 'TITULAR' then
    if v_cpf_ato is not null then
      if v_tipo_doc <> 'CPF' or v_cpf <> v_cpf_ato then raise exception 'DFP: o CPF do recebedor não é o do titular do ato' using errcode = '22023'; end if;
    elsif not app.nomes_iguais(v_nome, p_doc.razao_social) then
      raise exception 'DFP: o nome do recebedor não é o do titular do ato (ato sem CPF: o nome completo tem de ser igual) — use representante legal ou procurador' using errcode = '22023';
    end if;
  elsif v_qual = 'REPRESENTANTE_LEGAL' then
    if v_nat = 'PF' then
      if not app.arquivo_ciencia_ok(p_doc.tenant_id, p->'incapaz_doc'->>'path', p->'incapaz_doc'->>'sha256', v_dono, p_doc.id) then
        raise exception 'DFP: anexe o documento que comprova a representação legal (tutela, curatela ou guarda)' using errcode = '22023';
      end if;
      v_provas := v_provas || jsonb_build_object('tipo', 'DOC_INCAPAZ', 'path', p->'incapaz_doc'->>'path', 'sha256', p->'incapaz_doc'->>'sha256');
    else
      v_qsa := case when (p->>'qsa_prova_id') ~* '^[0-9a-f-]{36}$' then (p->>'qsa_prova_id')::uuid end;
      if v_qsa is not null and exists (select 1 from public.dfp_recebedor_provas r where r.id = v_qsa and r.documento_id = p_doc.id
            and r.tipo = 'QSA_DADOS_ABERTOS' and r.resultado->>'resultado' = 'CONFERE' and r.conferido_em > now() - interval '24 hours'
            and r.resultado->>'qualificacao' ~* '(administrador|diretor|presidente|titular|empres[aá]rio|s[oó]cio[- ]gerente|representante)'
            and r.doc_hmac = app.doc_hmac(p_doc.tenant_id, v_cpf)) then
        v_provas := v_provas || jsonb_build_object('tipo', 'QSA_DADOS_ABERTOS', 'prova_id', v_qsa);
      elsif upper(coalesce(p->'prova'->>'tipo', '')) = 'ATO_CONSTITUTIVO'
            and app.arquivo_ciencia_ok(p_doc.tenant_id, p->'prova'->>'path', p->'prova'->>'sha256', v_dono, p_doc.id) then
        v_provas := v_provas || jsonb_build_object('tipo', upper(p->'prova'->>'tipo'), 'path', p->'prova'->>'path', 'sha256', p->'prova'->>'sha256');
      else
        raise exception 'DFP: comprove a representação legal da empresa: QSA conferido (dados abertos do CNPJ) com o CPF de um administrador, ou foto do ato constitutivo (contrato social/estatuto e ata) que lhe dê poderes' using errcode = '22023';
      end if;
    end if;
  elsif v_qual = 'PROCURADOR' then
    if not app.arquivo_ciencia_ok(p_doc.tenant_id, p->'procuracao'->>'path', p->'procuracao'->>'sha256', v_dono, p_doc.id)
       or not app.arquivo_ciencia_ok(p_doc.tenant_id, p->'outorgante_doc'->>'path', p->'outorgante_doc'->>'sha256', v_dono, p_doc.id) then
      raise exception 'DFP: anexe a procuração e o documento de identidade do outorgante' using errcode = '22023';
    end if;
    if not coalesce((p->>'outorgante_assinatura_conferida')::boolean, false) then
      raise exception 'DFP: confira a assinatura do outorgante com o documento dele (Lei 13.726/2018, art. 3º, I)' using errcode = '22023';
    end if;
    if v_poderes not in ('GERAIS', 'ESPECIFICOS') then raise exception 'DFP: informe se a procuração tem poderes gerais ou específicos' using errcode = '22023'; end if;
    if coalesce((p_regra->>'procurador_especifico')::boolean, false) and v_poderes <> 'ESPECIFICOS' then
      raise exception 'DFP: neste ato a procuração precisa de poderes específicos para receber a comunicação (CPC, art. 105, por analogia)' using errcode = '22023';
    end if;
    v_provas := v_provas || jsonb_build_object('tipo', 'PROCURACAO', 'path', p->'procuracao'->>'path', 'sha256', p->'procuracao'->>'sha256')
                         || jsonb_build_object('tipo', 'DOC_OUTORGANTE', 'path', p->'outorgante_doc'->>'path', 'sha256', p->'outorgante_doc'->>'sha256');
  end if;
  if v_qual in ('PREPOSTO_GERENTE', 'COLABORADOR') then
    if length(v_cargo) < 3 then raise exception 'DFP: informe a função/cargo de quem recebe' using errcode = '22023'; end if;
    if not (coalesce(p->>'lat', '') ~ '^-?\d+(\.\d+)?$' and coalesce(p->>'lng', '') ~ '^-?\d+(\.\d+)?$') and length(trim(coalesce(p->>'geo_justificativa', ''))) < 15 then
      raise exception 'DFP: sem a localização do aparelho, justifique por que não foi possível obtê-la (mínimo 15 caracteres)' using errcode = '22023';
    end if;
    if v_qual = 'COLABORADOR' and p_doc.tipo = 'AUTO DE INFRAÇÃO' then
      if p_regra->>'pj_colaborador_auto' = 'nao_aceita' then
        raise exception 'DFP: neste município o Auto de Infração não é entregue a colaborador' using errcode = '22023';
      end if;
      if not coalesce((p->>'gerente_ausente')::boolean, false) or length(trim(coalesce(p->>'responsavel_procurado', ''))) < 5 then
        raise exception 'DFP: no Auto de Infração, o colaborador só recebe se o gerente/responsável estiver ausente — informe quem foi procurado' using errcode = '22023';
      end if;
    end if;
  end if;
  if (p->>'lat') ~ '^-?\d+(\.\d+)?$' and (p->>'lng') ~ '^-?\d+(\.\d+)?$' then
    v_geo := jsonb_build_object('lat', (p->>'lat')::numeric, 'lng', (p->>'lng')::numeric,
                                'precisao', case when (p->>'precisao') ~ '^\d+(\.\d+)?$' then round((p->>'precisao')::numeric) end);
  end if;
  v_det := jsonb_strip_nulls(jsonb_build_object('nome', left(v_nome, 160), 'recebedor', left(v_nome, 160), 'doc_tipo', v_tipo_doc,
    'cpf', case when v_tipo_doc = 'CPF' then v_cpf end,
    'doc_numero', case when v_tipo_doc <> 'CPF' then upper(regexp_replace(p->>'doc_numero', '[^0-9A-Za-z]', '', 'g')) end,
    'doc_pais', case when v_tipo_doc <> 'CPF' then left(trim(p->>'doc_pais'), 60) end,
    'qualidade', v_qual, 'cargo', nullif(left(v_cargo, 80), ''), 'maior_idade', true, 'doc_conferido', true,
    'poderes', nullif(v_poderes, ''), 'gerente_ausente', case when v_qual = 'COLABORADOR' then coalesce((p->>'gerente_ausente')::boolean, false) end,
    'responsavel_procurado', nullif(left(trim(coalesce(p->>'responsavel_procurado', '')), 160), ''),
    'geo', v_geo, 'geo_justificativa', nullif(left(trim(coalesce(p->>'geo_justificativa', '')), 300), ''),
    'local', left(coalesce(nullif(p->>'local', ''), p_doc.endereco), 300),
    'declaracao_colaborador', case when v_qual in ('PREPOSTO_GERENTE', 'COLABORADOR') then 'COLABORADOR_V1' end,
    'provas', case when jsonb_array_length(v_provas) > 0 then v_provas end));
  return v_det;
end $$;

create or replace function app.registrar_provas(p_doc public.dfp_documentos, p_entrega uuid, p_provas jsonb, p_cpf text, p_por text) returns void
language plpgsql security definer set search_path = ''
as $$
declare r jsonb;
begin
  for r in select * from jsonb_array_elements(coalesce(p_provas, '[]'::jsonb)) loop
    if r ? 'path' then
      insert into public.dfp_recebedor_provas (tenant_id, documento_id, entrega_id, tipo, path, sha256, resultado, doc_hmac, conferido_por, hash_sha256)
      values (p_doc.tenant_id, p_doc.id, p_entrega, r->>'tipo', r->>'path', r->>'sha256', jsonb_build_object('conferido_pelo_agente', true),
              app.doc_hmac(p_doc.tenant_id, p_cpf), p_por,
              app.sha256_texto(jsonb_build_object('documento', p_doc.numero_doc, 'tipo', r->>'tipo', 'sha256', r->>'sha256', 'entrega', p_entrega)::text));
    end if;
  end loop;
end $$;

-- 9. Carga e transição -------------------------------------------------------------------------------------------------------
-- natureza do sujeito passivo
update public.dfp_documentos d set sujeito_natureza = coalesce(app.natureza_documento(d.cnpj), 'PF') where d.sujeito_natureza is null;

-- configuração legada → nova (o nível "avançada" da v2.10 sobe o Termo e a Notificação informativa para N2)
update public.tenants t set settings = jsonb_set(t.settings, '{ciencia}',
    ((t.settings->'ciencia') - 'eletronica_tacita_dias' - 'whatsapp_envio_gera_ciencia' - 'nivel_minimo_recebedor' - 'otp')
    || case when t.settings->'ciencia'->>'nivel_minimo_recebedor' = 'avancada'
            then jsonb_build_object('nivel_minimo', jsonb_build_object('TERMO DE ORIENTAÇÃO', jsonb_build_object('PF', 'N2', 'PJ', 'N2'),
                                                                       'NOTIFICAÇÃO INFORMATIVA', jsonb_build_object('PF', 'N2', 'PJ', 'N2')))
            else '{}'::jsonb end)
 where jsonb_typeof(t.settings->'ciencia') = 'object'
   and (t.settings->'ciencia' ?| array['eletronica_tacita_dias', 'whatsapp_envio_gera_ciencia', 'nivel_minimo_recebedor', 'otp']);

-- municípios de demonstração: fundamentos FICTÍCIOS (a tela avisa que são de demonstração)
update public.tenants t set settings = jsonb_set(coalesce(t.settings, '{}'::jsonb), '{ciencia}',
    coalesce(case when jsonb_typeof(t.settings->'ciencia') = 'object' then t.settings->'ciencia' end, '{}'::jsonb)
    || jsonb_build_object('fundamento', jsonb_build_object(
         'lei_posturas', 'Lei nº 0000/0000 — fictícia, demonstração', 'artigo_ciencia', 'art. 0º — fictício, demonstração',
         'ato_nivel_minimo', 'Decreto nº 0000/0000 — fictício, demonstração', 'lei_processo_local', '', 'lei_dte', '', 'edital_pos_recusa', false)
       || coalesce(case when jsonb_typeof(t.settings->'ciencia'->'fundamento') = 'object' then t.settings->'ciencia'->'fundamento' end, '{}'::jsonb)))
  from public.dfp_tenants d
 where d.id = t.slug and d.demonstracao and coalesce(t.settings->'ciencia'->'fundamento'->>'lei_posturas', '') = '';

-- produção sem fundamento: 30 dias de transição
update public.tenants t set settings = jsonb_set(coalesce(t.settings, '{}'::jsonb), '{ciencia}',
    coalesce(case when jsonb_typeof(t.settings->'ciencia') = 'object' then t.settings->'ciencia' end, '{}'::jsonb)
    || jsonb_build_object('transicao_ate', to_char(app.hoje(d.id) + 30, 'YYYY-MM-DD')))
  from public.dfp_tenants d
 where d.id = t.slug and not d.demonstracao
   and (coalesce(t.settings->'ciencia'->'fundamento'->>'lei_posturas', '') = '' or coalesce(t.settings->'ciencia'->'fundamento'->>'artigo_ciencia', '') = ''
        or coalesce(t.settings->'ciencia'->'fundamento'->>'ato_nivel_minimo', '') = '')
   and coalesce(t.settings->'ciencia'->>'transicao_ate', '') = '';

-- regra congelada nos atos ainda sem ciência (e nos que terão a ciência renovada)
do $$
declare r record; v_ver text;
begin
  for r in select distinct d.tenant_id from public.dfp_documentos d where d.ciencia_regra is null loop
    v_ver := app.ciencia_versao_atual(r.tenant_id);
    update public.dfp_documentos d set ciencia_regra = app.ciencia_regra(d.tenant_id, v_ver, d.tipo, d.sujeito_natureza,
             coalesce((d.payload->>'notificacao_informativa')::boolean, false)) || jsonb_build_object('origem', 'MIGRACAO_2_11'),
           ciencia_regra_versao = v_ver
     where d.tenant_id = r.tenant_id and d.ciencia_regra is null
       and d.tipo in ('TERMO DE ORIENTAÇÃO', 'NOTIFICAÇÃO', 'INTIMAÇÃO', 'AUTO DE INFRAÇÃO');
  end loop;
end $$;

-- links pendentes da v2.10 deixam de valer (a confirmação passa a ser identificada)
do $$
declare r record;
begin
  for r in select distinct k.documento_id from public.dfp_ciencia_tokens k where k.usado_em is null and k.expira_em > now() and k.nivel_exigido is null loop
    perform app.registrar_entrega((select d from public.dfp_documentos d where d.id = r.documento_id), 'SISTEMA', 'CONFIRMACAO_EXPIRADA',
      jsonb_build_object('motivo', 'MIGRACAO_2_11', 'explicacao', 'link de confirmação da versão anterior substituído pela confirmação identificada'), 'SISTEMA');
  end loop;
  update public.dfp_ciencia_tokens set expira_em = now() where usado_em is null and expira_em > now() and nivel_exigido is null;
  if to_regclass('public.dfp_comunicacoes_tokens') is not null then
    execute 'update public.dfp_comunicacoes_tokens set expira_em = now() where usado_em is null and expira_em > now()';
  end if;
  update public.dfp_documentos d set entrega_situacao = 'ELETRONICO_SEM_CONFIRMACAO'
   where d.entrega_situacao = 'ENVIADO_ELETRONICO' and d.ciencia_em is null
     and not exists (select 1 from public.dfp_ciencia_tokens k where k.documento_id = d.id and k.nivel_exigido is not null
                       and k.usado_em is null and k.expira_em > now());
end $$;

-- ciências da v2.10 por meio não vigente → a renovar: sem confirmação (tácita, WhatsApp enviado, clique no link, legado) em
-- qualquer ato; confirmação simples (S1) antiga só onde o mínimo é N2. Autos já lançados ficam no relatório para a procuradoria.
do $$
declare r public.dfp_documentos;
begin
  for r in
    select d.* from public.dfp_documentos d
      left join public.dfp_ciencias c on c.id = d.ciencia_registro_id
     where d.ciencia_em is not null and d.entrega_situacao = 'CIENTE' and d.status_doc not in ('CANCELADO', 'RETIFICADO')
       and d.tipo in ('TERMO DE ORIENTAÇÃO', 'NOTIFICAÇÃO', 'INTIMAÇÃO', 'AUTO DE INFRAÇÃO')
       and c.nivel is null
       and (d.ciencia_meio like 'LEGADO_%' or d.ciencia_meio in ('ELETRONICA_TACITA', 'WHATSAPP_ENVIO', 'RECUSA_TESTEMUNHA', 'LEITURA_DIGITAL',
                                                                 'EMAIL_CONFIRMADO', 'WHATSAPP_CONFIRMADO')
            or (d.ciencia_meio = 'PRESENCIAL' and coalesce(c.detalhes->>'assinatura', '') not in ('MANUSCRITA_EM_VIA_IMPRESSA', 'GOVBR_AVANCADA', 'ICP_BRASIL_QUALIFICADA')
                and d.tipo <> 'TERMO DE ORIENTAÇÃO' and not coalesce((d.payload->>'notificacao_informativa')::boolean, false)))
       and not exists (select 1 from public.dfp_auditoria a where a.entidade_id = d.id and a.acao = 'MULTA_LANCADA')
  loop
    perform app.registrar_entrega(r, 'SISTEMA', 'CIENCIA_RENOVACAO_ABERTA', jsonb_build_object('motivo', 'MEIO_NAO_VIGENTE_MIGRACAO_2_11',
      'meio_anterior', r.ciencia_meio, 'ciencia_registro_id', r.ciencia_registro_id,
      'explicacao', 'ciência registrada por meio que não atende ao Código de Posturas (pessoal identificada com nível mínimo, AR, edital ou eletrônico confirmado)'), 'SISTEMA');
    update public.dfp_documentos set entrega_situacao = 'CIENCIA_A_RENOVAR' where id = r.id;
    perform app.notificar_chefia(r.tenant_id, 'CIENCIA_A_RENOVAR', r.id, 'Ciência a renovar: ' || r.numero_doc,
      'A ciência do ' || r.tipo || ' ' || r.numero_doc || ' foi registrada por meio não vigente. Renove a entrega antes de usar os prazos.');
  end loop;
end $$;

-- pg_cron: a ciência tácita deixa de existir
do $$ begin
  if to_regclass('cron.job') is not null then
    perform cron.unschedule(j.jobid) from cron.job j where j.jobname = 'dfp-ciencia-tacita';
  end if;
exception when others then null;
end $$;

-- 10. Permissões do núcleo ----------------------------------------------------------------------------------------------
do $$
declare f text;
begin
  foreach f in array array['app.segredo(text)', 'app.doc_hmac(text, text)', 'app.pii_cifrar(text)', 'app.pii_decifrar(bytea)',
      'app.ciencia_versao_atual(text)', 'app.ciencia_regra(text, text, text, text, boolean)', 'app.regra_do_documento(public.dfp_documentos)',
      'app.edital_pressupostos(public.dfp_documentos)', 'app.ciencia_disponibilidade(public.dfp_documentos)',
      'app.registrar_pii(uuid, text, jsonb)', 'app.registrar_entrega(public.dfp_documentos, text, text, jsonb, text)',
      'app.registrar_ciencia(public.dfp_documentos, text, date, jsonb, text)',
      'app.registrar_ciencia(public.dfp_documentos, text, date, timestamptz, text, text, jsonb, text)',
      'app.doc_para_entrega(text, public.dfp_servidores)', 'app.validar_recebedor(public.dfp_documentos, jsonb, jsonb, text)',
      'app.registrar_provas(public.dfp_documentos, uuid, jsonb, text, text)', 'app.notificar_chefia(text, text, text, text, text)',
      'app.arquivo_ciencia_ok(text, text, text, text, text)', 'app.cfg_ciencia(text)', 'app.prazo_inicio(text, date)',
      'app.vencimento_da_ciencia(text, date, integer)', 'app.mais_dias_uteis(text, date, integer)'] loop
    execute format('revoke all on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then execute format('revoke all on function %s from anon, authenticated', f); end if;
  end loop;
end $$;
