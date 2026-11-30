-- =====================================================================
-- DFP Campo v2.10 — ENTREGA E CIÊNCIA DEPOIS DA EMISSÃO, ASSINATURA JURIDICAMENTE VÁLIDA E INTIMAÇÃO RÍGIDA
-- (parte 1: estrutura, configuração e funções de entrega; a parte 2 redefine emissão, assinatura e validador)
--
-- Regras adotadas (parâmetros rígidos, configuráveis por município só para mais rigor ou por lei local):
--   * o documento é EMITIDO (número, PDF, hash) e só pode ser ENTREGUE depois de assinado por meio juridicamente
--     válido: gov.br (assinatura avançada) ou ICP-Brasil (qualificada) conferidas no servidor, ou SEI
--     (Lei 14.063/2020, arts. 4º e 5º; MP 2.200-2/2001, art. 10). A assinatura desenhada na tela foi abolida.
--   * a CIÊNCIA é registrada depois da entrega, pelo meio efetivamente usado (Lei 9.784/1999, art. 26, §3º:
--     meio que assegure a certeza da ciência; Decreto 70.235/1972, art. 23, aplicado por analogia):
--       - pessoal: recebedor identificado (nome, CPF, responsável legal ou colaborador) que confirma no próprio
--         celular (assinatura eletrônica simples, com evidências) ou assina com gov.br/ICP-Brasil, ou assina a via
--         impressa (foto/digitalização anexada);
--       - recusa: NÃO gera ciência — obriga AR (ciência na data do recebimento) ou edital no Diário Oficial
--         (ciência N dias após a publicação; padrão 15);
--       - e-mail/WhatsApp informados pelo contribuinte: ciência na confirmação de recebimento; se o contribuinte
--         autorizou o canal (adesão expressa), ciência tácita N dias após o envio (padrão 15).
--   * o prazo da intimação conta da CIÊNCIA (excluído o dia do começo), nunca da emissão; sem ciência não há
--     prazo vencido e, portanto, não há Auto de Infração pela hipótese A.
-- =====================================================================

-- 1. Configuração por município (tenants.settings.ciencia) com padrões rígidos ---------------------------
create or replace function app.cfg_ciencia(p_tenant text) returns jsonb
language sql stable security definer set search_path = ''
as $$ select jsonb_build_object(
    'nivel_minimo_recebedor', 'simples',         -- 'simples' (confirmação no celular com CPF) | 'avancada' (só gov.br/ICP)
    'edital_dias', 15,                           -- ciência presumida N dias após a publicação do edital
    'eletronica_tacita_dias', 15,                -- e-mail/WhatsApp autorizados: ciência N dias após o envio
    'whatsapp_envio_gera_ciencia', false,        -- só com lei municipal expressa: o envio pelo WhatsApp vale como ciência
    'confirmacao_presencial_minutos', 30)        -- validade do QR de confirmação mostrado ao recebedor
  || coalesce((select case when jsonb_typeof(t.settings->'ciencia') = 'object' then t.settings->'ciencia' end
                 from public.tenants t where t.slug = p_tenant), '{}'::jsonb) $$;

create or replace function app.cfg_int(p_cfg jsonb, p_chave text, p_padrao integer, p_min integer, p_max integer) returns integer
language sql immutable set search_path = ''
as $$ select greatest(p_min, least(p_max, coalesce(case when (p_cfg->>p_chave) ~ '^\d{1,4}$' then (p_cfg->>p_chave)::integer end, p_padrao))) $$;

create or replace function app.so_digitos(p text) returns text
language sql immutable set search_path = ''
as $$ select regexp_replace(coalesce(p, ''), '\D', '', 'g') $$;

create or replace function app.cpf_mascarado(p text) returns text
language sql immutable set search_path = ''
as $$ select case when length(app.so_digitos(p)) = 11
  then '***.' || substr(app.so_digitos(p), 4, 3) || '.' || substr(app.so_digitos(p), 7, 3) || '-**' else '' end $$;

-- 2. Documento: situação da entrega, meio da assinatura e ciência (gravação única) ------------------------
alter table public.dfp_documentos add column if not exists assinatura_meio text;
alter table public.dfp_documentos add column if not exists entrega_situacao text not null default 'AGUARDANDO_ASSINATURA';
alter table public.dfp_documentos add column if not exists ciencia_em date;
alter table public.dfp_documentos add column if not exists ciencia_meio text;
alter table public.dfp_documentos add column if not exists ciencia_registro_id uuid;
alter table public.dfp_documentos add column if not exists sei_protocolo text;
alter table public.dfp_documentos add column if not exists sei_solicitado_em timestamptz;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'dfp_documentos_assinatura_meio_ck') then
    alter table public.dfp_documentos add constraint dfp_documentos_assinatura_meio_ck
      check (assinatura_meio is null or assinatura_meio in ('GOVBR', 'ICP', 'SEI', 'SIMULADA_DEMO'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'dfp_documentos_entrega_ck') then
    alter table public.dfp_documentos add constraint dfp_documentos_entrega_ck
      check (entrega_situacao in ('AGUARDANDO_ASSINATURA', 'PRONTO_PARA_ENTREGA', 'ENVIADO_ELETRONICO', 'AGUARDANDO_AR',
                                  'AGUARDANDO_EDITAL', 'CIENTE'));
  end if;
end $$;

alter table public.dfp_documentos drop constraint if exists dfp_documentos_assinatura_status_check;
alter table public.dfp_documentos add constraint dfp_documentos_assinatura_status_check
  check (assinatura_status is null or assinatura_status in ('VALIDA', 'VALIDA_SEM_CADEIA', 'INVALIDA', 'SEM_ASSINATURA', 'SIMULADA_DEMO'));

-- 3. Ciência: novos meios ------------------------------------------------------------------------------------
alter table public.dfp_ciencias drop constraint if exists dfp_ciencias_meio_check;
alter table public.dfp_ciencias add constraint dfp_ciencias_meio_check check (meio in (
  'PRESENCIAL', 'RECUSA_TESTEMUNHA', 'LEITURA_DIGITAL', 'DOMICILIO_ELETRONICO', 'AR', 'DIARIO_OFICIAL',
  'EMAIL_CONFIRMADO', 'WHATSAPP_CONFIRMADO', 'WHATSAPP_ENVIO', 'ELETRONICA_TACITA'));

-- 4. Trilha da entrega (tentativas e eventos; gravação única) ---------------------------------------------------
create table if not exists public.dfp_entregas (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  documento_id text not null references public.dfp_documentos(id),
  meio text not null check (meio in ('PRESENCIAL', 'RECUSA', 'AR', 'EDITAL', 'EMAIL', 'WHATSAPP')),
  evento text not null check (evento in ('RECEBEDOR_IDENTIFICADO', 'RECUSA_REGISTRADA', 'POSTADO', 'RECEBIDO', 'DEVOLVIDO', 'PUBLICADO', 'ENVIADO')),
  detalhes jsonb not null default '{}'::jsonb,
  registrado_por text not null,
  registrado_em timestamptz not null default now(),
  hash_sha256 text not null
);
create index if not exists dfp_entregas_doc_idx on public.dfp_entregas (documento_id, registrado_em);
select app.politicas_modulo('dfp_entregas', 'campo_core', '(select app.eh_chefia()) or registrado_por = (select app.servidor_id_atual()) or exists (select 1 from public.dfp_documentos o where o.id = documento_id and o.fiscal_id = (select app.servidor_id_atual()))');
drop trigger if exists dfp_entregas_unica on public.dfp_entregas;
create trigger dfp_entregas_unica before update or delete on public.dfp_entregas for each row execute function app.gravacao_unica();

-- tokens de confirmação (QR presencial, WhatsApp, gov.br do recebedor): só o SHA-256 fica no banco
create table if not exists public.dfp_ciencia_tokens (
  token_sha256 text primary key check (token_sha256 ~ '^[0-9a-f]{64}$'),
  tenant_id text not null references public.dfp_tenants(id),
  documento_id text not null references public.dfp_documentos(id),
  entrega_id uuid not null references public.dfp_entregas(id),
  canal text not null check (canal in ('PRESENCIAL', 'PRESENCIAL_GOVBR', 'WHATSAPP')),
  cpf_sha256 text,
  criado_em timestamptz not null default now(),
  expira_em timestamptz not null,
  usado_em timestamptz
);
alter table public.dfp_ciencia_tokens enable row level security;
revoke all on public.dfp_ciencia_tokens from anon, authenticated;

-- 5. Carga dos documentos já emitidos (antes desta versão) ------------------------------------------------------
update public.dfp_documentos d set assinatura_meio = 'GOVBR'
 where d.assinatura_meio is null and (d.pdf_assinado_path is not null or coalesce(d.assinado_govbr, false));
update public.dfp_documentos d set ciencia_em = c.ocorrida_em, ciencia_meio = c.meio, ciencia_registro_id = c.id, entrega_situacao = 'CIENTE'
  from (select distinct on (documento_id) id, documento_id, ocorrida_em, meio from public.dfp_ciencias order by documento_id, registrado_em) c
 where c.documento_id = d.id and d.ciencia_em is null;
-- legado: ciência marcada no próprio ato (modelo anterior) — preservada como estava, com a origem identificada
update public.dfp_documentos d set ciencia_em = d.emitido_em::date, ciencia_meio = 'LEGADO_' || (d.payload->>'ciencia'), entrega_situacao = 'CIENTE'
 where d.ciencia_em is null and coalesce(d.payload->>'ciencia', '') in ('ASSINADO', 'PREPOSTO', 'RECUSOU', 'ELETRONICA');
update public.dfp_documentos d set entrega_situacao = 'PRONTO_PARA_ENTREGA'
 where d.entrega_situacao = 'AGUARDANDO_ASSINATURA' and d.assinatura_meio is not null;

-- o vencimento da intimação passa a ser gravado UMA vez, no registro da ciência (antes era fixado na emissão)
create or replace function app.documentos_fase3_imutaveis() returns trigger
language plpgsql set search_path = ''
as $$ begin
  if (new.prazo_dias, new.auto_hipotese, new.intimacao_vinculada_id, new.dispositivo_autuacao_id, new.fundamento_autuacao_direta)
     is distinct from (old.prazo_dias, old.auto_hipotese, old.intimacao_vinculada_id, old.dispositivo_autuacao_id, old.fundamento_autuacao_direta)
     or (old.prazo_vencimento is not null and new.prazo_vencimento is distinct from old.prazo_vencimento) then
    raise exception 'DFP: documento oficial é imutável — emita um ato retificador' using errcode = '42501';
  end if;
  return new;
end $$;

create or replace function app.documentos_ciencia_unica() returns trigger
language plpgsql set search_path = ''
as $$ begin
  if old.ciencia_em is not null and (new.ciencia_em, new.ciencia_meio, new.ciencia_registro_id) is distinct from (old.ciencia_em, old.ciencia_meio, old.ciencia_registro_id) then
    raise exception 'DFP: a ciência é de gravação única' using errcode = '42501';
  end if;
  if old.assinatura_meio is not null and new.assinatura_meio is distinct from old.assinatura_meio then
    raise exception 'DFP: o meio de assinatura é de gravação única' using errcode = '42501';
  end if;
  if old.entrega_situacao = 'CIENTE' and new.entrega_situacao <> 'CIENTE' then
    raise exception 'DFP: documento com ciência não volta a pendente de entrega' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists dfp_documentos_ciencia_unica on public.dfp_documentos;
create trigger dfp_documentos_ciencia_unica before update on public.dfp_documentos
  for each row execute function app.documentos_ciencia_unica();

-- 6. Núcleo: documento do servidor, condição de entrega e registro da ciência ---------------------------------
create or replace function app.doc_para_entrega(p_documento_id text, p_me public.dfp_servidores) returns public.dfp_documentos
language plpgsql stable security definer set search_path = ''
as $$
declare v public.dfp_documentos;
begin
  select * into v from public.dfp_documentos d where d.id = p_documento_id and d.tenant_id = p_me.tenant_id;
  if v.id is null then raise exception 'DFP: documento não encontrado' using errcode = '22023'; end if;
  if v.fiscal_id is distinct from p_me.id and p_me.role not in ('coordenador', 'diretor', 'admin') then
    raise exception 'DFP: sem permissão para este documento' using errcode = '42501';
  end if;
  if v.status_doc in ('CANCELADO', 'RETIFICADO') then raise exception 'DFP: documento cancelado/retificado' using errcode = '22023'; end if;
  if v.ciencia_em is not null then
    raise exception 'DFP: a ciência deste documento já foi registrada em %', to_char(v.ciencia_em, 'DD/MM/YYYY') using errcode = '22023';
  end if;
  if v.assinatura_meio is null then
    raise exception 'DFP: o documento ainda não foi assinado por meio juridicamente válido (gov.br, ICP-Brasil ou SEI) e não pode ser entregue'
      using errcode = '22023';
  end if;
  return v;
end $$;

create or replace function app.registrar_entrega(p_doc public.dfp_documentos, p_meio text, p_evento text, p_det jsonb, p_por text) returns uuid
language plpgsql security definer set search_path = ''
as $$
declare v_id uuid;
begin
  insert into public.dfp_entregas (tenant_id, documento_id, meio, evento, detalhes, registrado_por, hash_sha256)
  values (p_doc.tenant_id, p_doc.id, p_meio, p_evento, coalesce(p_det, '{}'::jsonb), p_por,
          encode(extensions.digest(convert_to(jsonb_build_object('documento', p_doc.numero_doc, 'meio', p_meio, 'evento', p_evento,
            'detalhes', p_det, 'por', p_por, 'em', clock_timestamp())::text, 'UTF8'), 'sha256'), 'hex'))
  returning id into v_id;
  perform app.auditar('ENTREGA_' || p_meio || '_' || p_evento, 'documento', p_doc.numero_doc,
    jsonb_build_object('entrega_id', v_id) || (coalesce(p_det, '{}'::jsonb) - 'cpf' - 'telefone'), p_doc.tenant_id);
  return v_id;
end $$;

create or replace function app.registrar_ciencia(p_doc public.dfp_documentos, p_meio text, p_data date, p_det jsonb, p_por text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_id uuid; v_hash text; v_venc date; v_atual public.dfp_documentos;
begin
  select * into v_atual from public.dfp_documentos d where d.id = p_doc.id for update;
  if v_atual.ciencia_em is not null then
    return jsonb_build_object('ja_registrada', true, 'ciencia_em', v_atual.ciencia_em, 'prazo_vencimento', v_atual.prazo_vencimento);
  end if;
  if p_data is null or p_data < v_atual.emitido_em::date then raise exception 'DFP: data da ciência inválida (anterior à emissão)' using errcode = '22023'; end if;
  v_hash := encode(extensions.digest(convert_to(jsonb_build_object('documento', v_atual.numero_doc, 'meio', p_meio, 'data', p_data,
              'detalhes', p_det, 'por', p_por, 'em', clock_timestamp())::text, 'UTF8'), 'sha256'), 'hex');
  insert into public.dfp_ciencias (tenant_id, documento_id, meio, ocorrida_em, detalhes, registrado_por, hash_sha256)
  values (v_atual.tenant_id, v_atual.id, p_meio, p_data, coalesce(p_det, '{}'::jsonb), p_por, v_hash)
  returning id into v_id;
  -- o prazo da intimação conta da ciência (excluído o dia do começo), pelo motor de prazos do município
  if v_atual.tipo = 'INTIMAÇÃO' and coalesce(v_atual.prazo_dias, 0) > 0 then
    v_venc := app.vencimento(v_atual.tenant_id, p_data, v_atual.prazo_dias);
    insert into public.dfp_revistorias (tenant_id, documento_id, demanda_id, fiscal_id, numero_doc, razao_social, previsto_para)
    values (v_atual.tenant_id, v_atual.id, v_atual.demanda_id, v_atual.fiscal_id, v_atual.numero_doc, coalesce(v_atual.razao_social, ''), v_venc)
    on conflict (documento_id) do update set previsto_para = excluded.previsto_para, atualizado_em = now()
      where public.dfp_revistorias.status = 'PENDENTE';
  end if;
  update public.dfp_documentos set ciencia_em = p_data, ciencia_meio = p_meio, ciencia_registro_id = v_id, entrega_situacao = 'CIENTE',
         prazo_vencimento = coalesce(v_venc, prazo_vencimento),
         status_doc = case when status_doc in ('EMITIDO', 'ASSINADO') then 'ENVIADO' else status_doc end
   where id = v_atual.id;
  perform app.auditar('CIENCIA_REGISTRADA', 'documento', v_atual.numero_doc,
    jsonb_build_object('meio', p_meio, 'data', p_data, 'hash', v_hash, 'prazo_vencimento', v_venc), v_atual.tenant_id);
  return jsonb_build_object('ciencia_em', p_data, 'meio', p_meio, 'hash_sha256', v_hash, 'prazo_vencimento', v_venc, 'revistoria_em', v_venc);
end $$;

create or replace function app.novo_token_ciencia() returns text
language sql volatile set search_path = ''
as $$ select rtrim(translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/', '-_'), '=') $$;

create or replace function app.sha256_texto(p text) returns text
language sql immutable set search_path = ''
as $$ select encode(extensions.digest(convert_to(coalesce(p, ''), 'UTF8'), 'sha256'), 'hex') $$;

-- 7. Assinatura: simulação (só municípios de demonstração) e preparação para o SEI ------------------------------
create or replace function public.dfp_assinatura_demo(p_documento_id text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  if not coalesce((select t.demonstracao from public.dfp_tenants t where t.id = v_me.tenant_id), false) then
    raise exception 'DFP: assinatura simulada só existe no ambiente de demonstração' using errcode = '42501';
  end if;
  select * into v from public.dfp_documentos d where d.id = p_documento_id and d.tenant_id = v_me.tenant_id;
  if v.id is null then raise exception 'DFP: documento não encontrado'; end if;
  if v.fiscal_id is distinct from v_me.id then raise exception 'DFP: só o fiscal que emitiu assina o documento' using errcode = '42501'; end if;
  if v.assinatura_meio is not null then return jsonb_build_object('assinatura_meio', v.assinatura_meio); end if;
  update public.dfp_documentos set assinatura_meio = 'SIMULADA_DEMO', assinatura_status = 'SIMULADA_DEMO',
         assinatura_assinante = v_me.nome, assinatura_data = now(),
         status_doc = case when status_doc = 'EMITIDO' then 'ASSINADO' else status_doc end,
         entrega_situacao = case when entrega_situacao = 'AGUARDANDO_ASSINATURA' then 'PRONTO_PARA_ENTREGA' else entrega_situacao end
   where id = v.id;
  perform app.auditar('ASSINATURA_SIMULADA_DEMO', 'documento', v.numero_doc, '{}'::jsonb, v.tenant_id);
  return jsonb_build_object('assinatura_meio', 'SIMULADA_DEMO');
end $$;

-- SEI: o município configura tenants.settings.sei = {"ativo": true, "url": "...", "unidade": "...", "tipo_documento": "..."}
-- e um conector do tipo "SEI" (middleware do município) que recebe o evento, inclui o PDF no processo e o põe em bloco
-- de assinatura. Quando o agente assina no SEI, o middleware chama a Edge Function sei-retorno (HMAC), que registra aqui.
create or replace function public.dfp_sei_solicitar_assinatura(p_documento_id text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_cfg jsonb; v_n integer;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  select coalesce(t.settings->'sei', '{}'::jsonb) into v_cfg from public.tenants t where t.slug = v_me.tenant_id;
  if not coalesce((v_cfg->>'ativo')::boolean, false) then
    raise exception 'DFP: assinatura pelo SEI não configurada para este município (Administração → Integrações)' using errcode = '22023';
  end if;
  select * into v from public.dfp_documentos d where d.id = p_documento_id and d.tenant_id = v_me.tenant_id;
  if v.id is null then raise exception 'DFP: documento não encontrado'; end if;
  if v.fiscal_id is distinct from v_me.id then raise exception 'DFP: só o fiscal que emitiu envia o documento para assinatura' using errcode = '42501'; end if;
  if v.assinatura_meio is not null then raise exception 'DFP: documento já assinado (%)', v.assinatura_meio; end if;
  if v.status_doc in ('CANCELADO', 'RETIFICADO') then raise exception 'DFP: documento cancelado/retificado'; end if;
  insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload)
  select v.tenant_id, c.id, 'documento.assinatura_sei_solicitada', v.id,
         jsonb_build_object('evento', 'documento.assinatura_sei_solicitada', 'tenant_id', v.tenant_id, 'documento_id', v.id,
           'numero', v.numero_doc, 'tipo', v.tipo, 'processo', v.payload->>'processo', 'pdf_path', v.pdf_path,
           'hash_pdf_sha256', v.hash_pdf_sha256, 'fiscal_matricula', v.fiscal_matricula, 'sei', v_cfg - 'segredo')
    from public.dfp_conectores c
   where c.tenant_id = v.tenant_id and c.ativo and upper(c.tipo) = 'SEI';
  get diagnostics v_n = row_count;
  if v_n = 0 then raise exception 'DFP: cadastre e ative o conector do tipo SEI do município' using errcode = '22023'; end if;
  update public.dfp_documentos set sei_solicitado_em = now() where id = v.id;
  perform app.auditar('ASSINATURA_SEI_SOLICITADA', 'documento', v.numero_doc, '{}'::jsonb, v.tenant_id);
  return jsonb_build_object('solicitado', true);
end $$;

create or replace function public.dfp_srv_sei_assinatura(p_tenant text, p_documento_id text, p_protocolo text, p_assinante text, p_assinado_em timestamptz)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v public.dfp_documentos;
begin
  select * into v from public.dfp_documentos d where d.id = p_documento_id and d.tenant_id = p_tenant;
  if v.id is null then raise exception 'DFP: documento não encontrado'; end if;
  if v.sei_solicitado_em is null then raise exception 'DFP: assinatura pelo SEI não foi solicitada para este documento'; end if;
  if v.assinatura_meio is not null then return jsonb_build_object('assinatura_meio', v.assinatura_meio, 'ja_assinado', true); end if;
  if coalesce(trim(p_protocolo), '') = '' or coalesce(trim(p_assinante), '') = '' then raise exception 'DFP: protocolo e assinante do SEI obrigatórios'; end if;
  update public.dfp_documentos set assinatura_meio = 'SEI', sei_protocolo = left(trim(p_protocolo), 80), assinatura_status = 'VALIDA',
         assinatura_assinante = left(trim(p_assinante), 160), assinatura_data = coalesce(p_assinado_em, now()), assinatura_verificada_em = now(),
         status_doc = case when status_doc = 'EMITIDO' then 'ASSINADO' else status_doc end,
         entrega_situacao = case when entrega_situacao = 'AGUARDANDO_ASSINATURA' then 'PRONTO_PARA_ENTREGA' else entrega_situacao end
   where id = v.id;
  perform app.auditar('ASSINATURA_SEI_REGISTRADA', 'documento', v.numero_doc, jsonb_build_object('protocolo', p_protocolo), v.tenant_id);
  return jsonb_build_object('assinatura_meio', 'SEI');
end $$;

-- 8. Entrega PESSOAL: recebedor identificado (nome, CPF, responsável legal ou colaborador) ------------------------
create or replace function public.dfp_entrega_presencial(p_documento_id text, p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_cfg jsonb;
        v_nome text := trim(coalesce(p->>'nome', '')); v_cpf text := app.so_digitos(p->>'cpf');
        v_qual text := upper(coalesce(p->>'qualidade', '')); v_cargo text := trim(coalesce(p->>'cargo', ''));
        v_forma text := upper(coalesce(p->>'forma', '')); v_det jsonb; v_ent uuid; v_token text; v_owner text; v_min integer;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  v := app.doc_para_entrega(p_documento_id, v_me);
  v_cfg := app.cfg_ciencia(v_me.tenant_id);
  if length(v_nome) < 5 or v_nome !~ '\S+\s+\S+' then raise exception 'DFP: informe o nome completo de quem recebe' using errcode = '22023'; end if;
  if length(v_cpf) <> 11 or not app.cpf_valido(v_cpf) then raise exception 'DFP: CPF do recebedor inválido' using errcode = '22023'; end if;
  if v_qual not in ('RESPONSAVEL', 'COLABORADOR') then raise exception 'DFP: marque se o recebedor é o responsável legal ou colaborador' using errcode = '22023'; end if;
  if v_qual = 'COLABORADOR' and length(v_cargo) < 3 then raise exception 'DFP: informe a função/cargo do colaborador que recebe' using errcode = '22023'; end if;
  if v_forma not in ('CONFIRMACAO_CELULAR', 'GOVBR_ICP', 'VIA_ASSINADA') then raise exception 'DFP: escolha como o recebedor assina a ciência' using errcode = '22023'; end if;
  if v_forma = 'CONFIRMACAO_CELULAR' and v_cfg->>'nivel_minimo_recebedor' = 'avancada' then
    raise exception 'DFP: este município exige assinatura gov.br/ICP-Brasil do recebedor (ou via impressa assinada)' using errcode = '22023';
  end if;
  v_det := jsonb_build_object('nome', left(v_nome, 160), 'cpf', v_cpf, 'qualidade', v_qual, 'cargo', left(v_cargo, 80), 'forma', v_forma,
                              'local', left(coalesce(p->>'local', v.endereco), 300), 'lat', p->'lat', 'lng', p->'lng');
  if v_forma = 'VIA_ASSINADA' then
    if coalesce(p->>'via_path', '') not like v_me.tenant_id || '/ciencia/%' or coalesce(p->>'via_sha256', '') !~ '^[0-9a-f]{64}$' then
      raise exception 'DFP: anexe a foto/digitalização da via assinada pelo recebedor' using errcode = '22023';
    end if;
    select o.owner_id into v_owner from storage.objects o where o.bucket_id = 'dfp-documentos' and o.name = p->>'via_path';
    if v_owner is null or v_owner <> auth.uid()::text then raise exception 'DFP: arquivo da via assinada não encontrado' using errcode = '42501'; end if;
    v_det := v_det || jsonb_build_object('via_path', p->>'via_path', 'via_sha256', p->>'via_sha256');
    v_ent := app.registrar_entrega(v, 'PRESENCIAL', 'RECEBEDOR_IDENTIFICADO', v_det, v_me.id);
    return app.registrar_ciencia(v, 'PRESENCIAL', app.hoje(v_me.tenant_id), (v_det - 'cpf') || jsonb_build_object('cpf_mascarado', app.cpf_mascarado(v_cpf),
             'assinatura', 'MANUSCRITA_EM_VIA_IMPRESSA', 'entrega_id', v_ent), v_me.id) || jsonb_build_object('situacao', 'CIENTE');
  end if;
  v_ent := app.registrar_entrega(v, 'PRESENCIAL', 'RECEBEDOR_IDENTIFICADO', v_det, v_me.id);
  v_token := app.novo_token_ciencia();
  v_min := app.cfg_int(v_cfg, 'confirmacao_presencial_minutos', 30, 5, 1440);
  insert into public.dfp_ciencia_tokens (token_sha256, tenant_id, documento_id, entrega_id, canal, cpf_sha256, expira_em)
  values (app.sha256_texto(v_token), v.tenant_id, v.id, v_ent, case when v_forma = 'GOVBR_ICP' then 'PRESENCIAL_GOVBR' else 'PRESENCIAL' end,
          app.sha256_texto(v_cpf), now() + make_interval(mins => case when v_forma = 'GOVBR_ICP' then 1440 else v_min end));
  return jsonb_build_object('situacao', 'AGUARDANDO_CONFIRMACAO', 'token', v_token, 'forma', v_forma,
                            'expira_minutos', case when v_forma = 'GOVBR_ICP' then 1440 else v_min end);
end $$;

-- 9. RECUSA: não é ciência — obriga AR ou edital ------------------------------------------------------------------
create or replace function public.dfp_entrega_recusa(p_documento_id text, p_subsidiario text, p_circunstancias text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_sub text := upper(coalesce(p_subsidiario, ''));
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  v := app.doc_para_entrega(p_documento_id, v_me);
  if v_sub not in ('AR', 'EDITAL') then raise exception 'DFP: com a recusa, escolha o meio de comunicação: AR (Correios) ou edital no Diário Oficial' using errcode = '22023'; end if;
  if length(trim(coalesce(p_circunstancias, ''))) < 15 then
    raise exception 'DFP: descreva as circunstâncias da recusa (quem recusou, como se identificou, hora) — mínimo 15 caracteres' using errcode = '22023';
  end if;
  perform app.registrar_entrega(v, 'RECUSA', 'RECUSA_REGISTRADA',
    jsonb_build_object('circunstancias', left(trim(p_circunstancias), 600), 'meio_subsidiario', v_sub), v_me.id);
  update public.dfp_documentos set entrega_situacao = 'AGUARDANDO_' || v_sub where id = v.id;
  return jsonb_build_object('situacao', 'AGUARDANDO_' || v_sub);
end $$;

-- 10. AR (Correios): postagem → recebimento (ciência) ou devolução (→ edital) ------------------------------------
create or replace function public.dfp_entrega_ar(p_documento_id text, p_evento text, p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_ev text := upper(coalesce(p_evento, ''));
        v_hoje date; v_post public.dfp_entregas; v_data date; v_owner text; v_ent uuid;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  v := app.doc_para_entrega(p_documento_id, v_me);
  v_hoje := app.hoje(v_me.tenant_id);
  select * into v_post from public.dfp_entregas e where e.documento_id = v.id and e.meio = 'AR' and e.evento = 'POSTADO' order by e.registrado_em desc limit 1;
  if v_ev = 'POSTADO' then
    v_data := app.data_valida(p->>'data_postagem');
    if coalesce(p->>'codigo_ar', '') !~ '^[A-Z]{2}\d{9}[A-Z]{2}$' then raise exception 'DFP: código do AR inválido (ex.: AB123456789BR)' using errcode = '22023'; end if;
    if v_data is null or v_data > v_hoje or v_data < v.emitido_em::date then raise exception 'DFP: data da postagem inválida' using errcode = '22023'; end if;
    perform app.registrar_entrega(v, 'AR', 'POSTADO', jsonb_build_object('codigo_ar', p->>'codigo_ar', 'data_postagem', v_data,
      'endereco', left(coalesce(nullif(p->>'endereco', ''), v.endereco), 300)), v_me.id);
    update public.dfp_documentos set entrega_situacao = 'AGUARDANDO_AR' where id = v.id;
    return jsonb_build_object('situacao', 'AGUARDANDO_AR');
  end if;
  if v_post.id is null then raise exception 'DFP: registre antes a postagem do AR' using errcode = '22023'; end if;
  if v_ev = 'RECEBIDO' then
    v_data := app.data_valida(p->>'data_recebimento');
    if v_data is null or v_data > v_hoje or v_data < (v_post.detalhes->>'data_postagem')::date then
      raise exception 'DFP: data do recebimento do AR inválida (entre a postagem e hoje)' using errcode = '22023';
    end if;
    if length(trim(coalesce(p->>'recebedor', ''))) < 3 then raise exception 'DFP: informe o nome de quem assinou o AR' using errcode = '22023'; end if;
    if coalesce(p->>'comprovante_path', '') not like v_me.tenant_id || '/ciencia/%' or coalesce(p->>'comprovante_sha256', '') !~ '^[0-9a-f]{64}$' then
      raise exception 'DFP: anexe a imagem do AR assinado (comprovante de recebimento)' using errcode = '22023';
    end if;
    select o.owner_id into v_owner from storage.objects o where o.bucket_id = 'dfp-documentos' and o.name = p->>'comprovante_path';
    if v_owner is null then raise exception 'DFP: comprovante do AR não encontrado no armazenamento' using errcode = '22023'; end if;
    v_ent := app.registrar_entrega(v, 'AR', 'RECEBIDO', jsonb_build_object('codigo_ar', v_post.detalhes->>'codigo_ar', 'data_recebimento', v_data,
      'recebedor', left(trim(p->>'recebedor'), 160), 'comprovante_path', p->>'comprovante_path', 'comprovante_sha256', p->>'comprovante_sha256'), v_me.id);
    return app.registrar_ciencia(v, 'AR', v_data, jsonb_build_object('codigo_ar', v_post.detalhes->>'codigo_ar', 'recebedor', left(trim(p->>'recebedor'), 160),
             'comprovante_sha256', p->>'comprovante_sha256', 'entrega_id', v_ent), v_me.id) || jsonb_build_object('situacao', 'CIENTE');
  elsif v_ev = 'DEVOLVIDO' then
    if upper(coalesce(p->>'motivo', '')) not in ('RECUSADO', 'AUSENTE', 'MUDOU_SE', 'DESCONHECIDO', 'ENDERECO_INSUFICIENTE', 'NAO_PROCURADO', 'FALECIDO') then
      raise exception 'DFP: motivo da devolução do AR inválido' using errcode = '22023';
    end if;
    perform app.registrar_entrega(v, 'AR', 'DEVOLVIDO', jsonb_build_object('codigo_ar', v_post.detalhes->>'codigo_ar', 'motivo', upper(p->>'motivo')), v_me.id);
    update public.dfp_documentos set entrega_situacao = 'AGUARDANDO_EDITAL' where id = v.id;
    return jsonb_build_object('situacao', 'AGUARDANDO_EDITAL');
  end if;
  raise exception 'DFP: evento do AR inválido' using errcode = '22023';
end $$;

-- 11. EDITAL no Diário Oficial: só depois de recusa, AR frustrado ou endereço incerto declarado pela chefia ---------
create or replace function public.dfp_entrega_edital(p_documento_id text, p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_pub date; v_dias integer; v_hoje date;
        v_base text; v_ent uuid;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  v := app.doc_para_entrega(p_documento_id, v_me);
  v_hoje := app.hoje(v_me.tenant_id);
  if exists (select 1 from public.dfp_entregas e where e.documento_id = v.id and e.evento = 'RECUSA_REGISTRADA') then v_base := 'RECUSA';
  elsif exists (select 1 from public.dfp_entregas e where e.documento_id = v.id and e.meio = 'AR' and e.evento = 'DEVOLVIDO') then v_base := 'AR_FRUSTRADO';
  elsif upper(coalesce(p->>'motivo', '')) = 'ENDERECO_INCERTO' then
    if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: endereço incerto ou não sabido é declarado pela chefia' using errcode = '42501'; end if;
    if length(trim(coalesce(p->>'justificativa', ''))) < 20 then raise exception 'DFP: justifique o endereço incerto (diligências feitas) — mínimo 20 caracteres' using errcode = '22023'; end if;
    v_base := 'ENDERECO_INCERTO';
  else
    raise exception 'DFP: o edital só cabe depois de recusa registrada, AR devolvido ou endereço incerto declarado pela chefia' using errcode = '22023';
  end if;
  v_pub := app.data_valida(p->>'data_publicacao');
  if v_pub is null or v_pub > v_hoje or v_pub < v.emitido_em::date then raise exception 'DFP: data da publicação inválida' using errcode = '22023'; end if;
  if length(trim(coalesce(p->>'edicao', ''))) < 1 then raise exception 'DFP: informe a edição do Diário Oficial' using errcode = '22023'; end if;
  v_dias := app.cfg_int(app.cfg_ciencia(v_me.tenant_id), 'edital_dias', 15, 1, 60);
  v_ent := app.registrar_entrega(v, 'EDITAL', 'PUBLICADO', jsonb_build_object('edicao', left(trim(p->>'edicao'), 40), 'pagina', left(coalesce(p->>'pagina', ''), 20),
    'data_publicacao', v_pub, 'fundamento', v_base, 'justificativa', left(coalesce(p->>'justificativa', ''), 600), 'dias_presuncao', v_dias), v_me.id);
  return app.registrar_ciencia(v, 'DIARIO_OFICIAL', v_pub + v_dias, jsonb_build_object('edicao', left(trim(p->>'edicao'), 40), 'data_publicacao', v_pub,
           'dias_presuncao', v_dias, 'fundamento', v_base, 'entrega_id', v_ent), v_me.id) || jsonb_build_object('situacao', 'CIENTE');
end $$;

-- 12. WhatsApp informado pelo contribuinte: mensagem com link de confirmação ----------------------------------------
create or replace function public.dfp_entrega_whatsapp(p_documento_id text, p_telefone text, p_autorizado boolean) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_tel text := app.so_digitos(p_telefone);
        v_ent uuid; v_token text; v_cfg jsonb; v_res jsonb := '{}'::jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  v := app.doc_para_entrega(p_documento_id, v_me);
  if length(v_tel) not between 10 and 13 then raise exception 'DFP: número de WhatsApp inválido' using errcode = '22023'; end if;
  v_cfg := app.cfg_ciencia(v_me.tenant_id);
  v_ent := app.registrar_entrega(v, 'WHATSAPP', 'ENVIADO', jsonb_build_object('telefone', v_tel, 'telefone_final', right(v_tel, 4),
    'autorizado_pelo_contribuinte', coalesce(p_autorizado, false)), v_me.id);
  v_token := app.novo_token_ciencia();
  insert into public.dfp_ciencia_tokens (token_sha256, tenant_id, documento_id, entrega_id, canal, expira_em)
  values (app.sha256_texto(v_token), v.tenant_id, v.id, v_ent, 'WHATSAPP', now() + interval '60 days');
  insert into public.dfp_comunicacoes (tenant_id, documento_id, numero_doc, canal, destinatario, status, servidor_id, detalhes)
  values (v.tenant_id, v.id, v.numero_doc, 'WHATSAPP_COMPARTILHAMENTO', '***' || right(v_tel, 4), 'COMPARTILHADO_PELO_FISCAL', v_me.id,
          jsonb_build_object('entrega_id', v_ent, 'autorizado', coalesce(p_autorizado, false)));
  update public.dfp_documentos set entrega_situacao = 'ENVIADO_ELETRONICO' where id = v.id and entrega_situacao <> 'CIENTE';
  if coalesce((v_cfg->>'whatsapp_envio_gera_ciencia')::boolean, false) and coalesce(p_autorizado, false) then
    v_res := app.registrar_ciencia(v, 'WHATSAPP_ENVIO', app.hoje(v_me.tenant_id), jsonb_build_object('entrega_id', v_ent, 'telefone_final', right(v_tel, 4)), v_me.id);
  end if;
  return jsonb_build_object('token', v_token, 'situacao', case when v_res ? 'ciencia_em' then 'CIENTE' else 'ENVIADO_ELETRONICO' end) || v_res;
end $$;

-- 13. Serviço (Edge Functions): e-mail enviado, confirmação por token, ciência tácita --------------------------------
create or replace function public.dfp_srv_entrega_email(p_documento_id text, p_comunicacao_id bigint, p_autorizado boolean, p_por text) returns void
language plpgsql security definer set search_path = ''
as $$
declare v public.dfp_documentos; v_dest text;
begin
  select * into v from public.dfp_documentos d where d.id = p_documento_id;
  if v.id is null then return; end if;
  select c.destinatario into v_dest from public.dfp_comunicacoes c where c.id = p_comunicacao_id and c.documento_id = v.id;
  perform app.registrar_entrega(v, 'EMAIL', 'ENVIADO', jsonb_build_object('comunicacao_id', p_comunicacao_id,
    'destino_final', right(split_part(coalesce(v_dest, ''), '@', 1), 3) || '@' || split_part(coalesce(v_dest, ''), '@', 2),
    'autorizado_pelo_contribuinte', coalesce(p_autorizado, false)), coalesce(p_por, 'SISTEMA'));
  update public.dfp_documentos set entrega_situacao = 'ENVIADO_ELETRONICO' where id = v.id and entrega_situacao not in ('CIENTE');
end $$;

create or replace function public.dfp_srv_ciencia_email(p_documento_id text, p_evento_id bigint) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v public.dfp_documentos; v_em timestamptz;
begin
  select * into v from public.dfp_documentos d where d.id = p_documento_id;
  if v.id is null or v.ciencia_em is not null or v.status_doc in ('CANCELADO', 'RETIFICADO') then return '{}'::jsonb; end if;
  select e.ocorrido_em into v_em from public.dfp_comunicacoes_eventos e where e.id = p_evento_id and e.documento_id = v.id and e.tipo = 'RECEBIMENTO_CONFIRMADO';
  if v_em is null then return '{}'::jsonb; end if;
  return app.registrar_ciencia(v, 'EMAIL_CONFIRMADO', (v_em at time zone coalesce((select t.fuso_horario from public.dfp_tenants t where t.id = v.tenant_id), 'America/Sao_Paulo'))::date,
           jsonb_build_object('evento_id', p_evento_id), 'CONTRIBUINTE');
end $$;

create or replace function public.dfp_srv_ciencia_token(p_token_sha256 text, p_confirmar boolean, p_cpf text, p_evidencias jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare t public.dfp_ciencia_tokens; v public.dfp_documentos; e public.dfp_entregas; v_info jsonb; v_res jsonb; v_meio text;
begin
  select * into t from public.dfp_ciencia_tokens k where k.token_sha256 = lower(p_token_sha256);
  if t.token_sha256 is null or t.expira_em < now() then return jsonb_build_object('status', 'invalido'); end if;
  select * into v from public.dfp_documentos d where d.id = t.documento_id;
  select * into e from public.dfp_entregas x where x.id = t.entrega_id;
  v_info := jsonb_build_object('tipo', v.tipo, 'numero', v.numero_doc, 'contribuinte', v.razao_social, 'codigo', v.codigo_verificacao,
    'municipio', v.tenant_id, 'canal', t.canal, 'recebedor', case when t.canal like 'PRESENCIAL%' then e.detalhes->>'nome' end,
    'qualidade', e.detalhes->>'qualidade', 'orgao', (select coalesce(x.sigla_orgao, '') || ' • ' || coalesce(x.nome_municipio, '') from public.dfp_tenants x where x.id = v.tenant_id));
  if t.usado_em is not null or v.ciencia_em is not null then
    return v_info || jsonb_build_object('status', 'ja_confirmado', 'confirmado_em', coalesce(t.usado_em::text, v.ciencia_em::text));
  end if;
  if v.status_doc in ('CANCELADO', 'RETIFICADO') then return v_info || jsonb_build_object('status', 'cancelado'); end if;
  if not coalesce(p_confirmar, false) then return v_info || jsonb_build_object('status', 'pendente'); end if;
  if t.canal = 'PRESENCIAL_GOVBR' then return v_info || jsonb_build_object('status', 'exige_assinatura_digital'); end if;
  if t.canal = 'PRESENCIAL' and app.sha256_texto(app.so_digitos(p_cpf)) is distinct from t.cpf_sha256 then
    return v_info || jsonb_build_object('status', 'cpf_nao_confere');
  end if;
  update public.dfp_ciencia_tokens set usado_em = now() where token_sha256 = t.token_sha256 and usado_em is null;
  if not found then return v_info || jsonb_build_object('status', 'ja_confirmado'); end if;
  v_meio := case when t.canal = 'WHATSAPP' then 'WHATSAPP_CONFIRMADO' else 'PRESENCIAL' end;
  v_res := app.registrar_ciencia(v, v_meio, app.hoje(v.tenant_id),
    jsonb_build_object('entrega_id', e.id, 'assinatura', case when t.canal = 'PRESENCIAL' then 'ELETRONICA_SIMPLES_CONFIRMACAO_CPF' else 'CONFIRMACAO_LINK' end,
      'recebedor', e.detalhes->>'nome', 'cpf_mascarado', app.cpf_mascarado(e.detalhes->>'cpf'), 'qualidade', e.detalhes->>'qualidade',
      'cargo', e.detalhes->>'cargo', 'evidencias', coalesce(p_evidencias, '{}'::jsonb)), 'CONTRIBUINTE');
  return v_info || jsonb_build_object('status', 'confirmado', 'confirmado_em', now(), 'protocolo', v_res->>'hash_sha256');
end $$;

-- gov.br/ICP-Brasil do recebedor: a Edge Function confere a assinatura e o CPF do certificado e chama esta função
create or replace function public.dfp_srv_ciencia_assinada(p_token_sha256 text, p_path text, p_sha256 text, p_assinante text, p_emissor text, p_status text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare t public.dfp_ciencia_tokens; v public.dfp_documentos; e public.dfp_entregas; v_res jsonb;
begin
  select * into t from public.dfp_ciencia_tokens k where k.token_sha256 = lower(p_token_sha256);
  if t.token_sha256 is null or t.expira_em < now() or t.canal <> 'PRESENCIAL_GOVBR' then raise exception 'DFP: link inválido ou expirado'; end if;
  if t.usado_em is not null then raise exception 'DFP: ciência já registrada'; end if;
  if p_status not in ('VALIDA', 'VALIDA_SEM_CADEIA') then raise exception 'DFP: assinatura não aceita'; end if;
  select * into v from public.dfp_documentos d where d.id = t.documento_id;
  select * into e from public.dfp_entregas x where x.id = t.entrega_id;
  update public.dfp_ciencia_tokens set usado_em = now() where token_sha256 = t.token_sha256 and usado_em is null;
  if not found then raise exception 'DFP: ciência já registrada'; end if;
  v_res := app.registrar_ciencia(v, 'PRESENCIAL', app.hoje(v.tenant_id), jsonb_build_object('entrega_id', e.id,
    'assinatura', case when p_emissor ilike '%gov%br%' or p_emissor ilike '%governo federal%' then 'GOVBR_AVANCADA' else 'ICP_BRASIL_QUALIFICADA' end,
    'assinatura_status', p_status, 'assinante', left(p_assinante, 160), 'emissor', left(p_emissor, 160), 'termo_path', p_path, 'termo_sha256', lower(p_sha256),
    'recebedor', e.detalhes->>'nome', 'cpf_mascarado', app.cpf_mascarado(e.detalhes->>'cpf'), 'qualidade', e.detalhes->>'qualidade',
    'cargo', e.detalhes->>'cargo'), 'CONTRIBUINTE');
  return jsonb_build_object('status', 'confirmado', 'protocolo', v_res->>'hash_sha256', 'numero', v.numero_doc);
end $$;

create or replace function public.dfp_srv_token_ciencia_dados(p_token_sha256 text) returns jsonb
language sql stable security definer set search_path = ''
as $$ select jsonb_build_object('documento_id', k.documento_id, 'tenant_id', k.tenant_id, 'canal', k.canal, 'cpf_sha256', k.cpf_sha256,
    'valido', k.expira_em > now() and k.usado_em is null, 'pdf_path', coalesce(d.pdf_assinado_path, d.pdf_path))
  from public.dfp_ciencia_tokens k join public.dfp_documentos d on d.id = k.documento_id where k.token_sha256 = lower(p_token_sha256) $$;

-- ciência tácita dos envios eletrônicos AUTORIZADOS pelo contribuinte (agendamento diário)
create or replace function public.dfp_srv_ciencias_tacitas(p_data date default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare r record; n integer := 0;
begin
  for r in
    select d.id, d.tenant_id, min(e.registrado_em) as enviado_em, app.cfg_int(app.cfg_ciencia(d.tenant_id), 'eletronica_tacita_dias', 15, 1, 60) as dias
      from public.dfp_documentos d
      join public.dfp_entregas e on e.documento_id = d.id and e.meio in ('EMAIL', 'WHATSAPP') and e.evento = 'ENVIADO'
                                and coalesce((e.detalhes->>'autorizado_pelo_contribuinte')::boolean, false)
     where d.ciencia_em is null and d.status_doc not in ('CANCELADO', 'RETIFICADO') and d.entrega_situacao = 'ENVIADO_ELETRONICO'
     group by d.id, d.tenant_id
  loop
    if (r.enviado_em at time zone 'America/Sao_Paulo')::date + r.dias <= coalesce(p_data, app.hoje(r.tenant_id)) then
      perform app.registrar_ciencia((select x from public.dfp_documentos x where x.id = r.id), 'ELETRONICA_TACITA',
        (r.enviado_em at time zone 'America/Sao_Paulo')::date + r.dias,
        jsonb_build_object('enviado_em', r.enviado_em, 'dias', r.dias, 'fundamento', 'canal eletrônico autorizado pelo contribuinte'), 'SISTEMA');
      n := n + 1;
    end if;
  end loop;
  return jsonb_build_object('registradas', n);
end $$;

-- 14. Situação da entrega para o app (fiscal dono ou chefia) ----------------------------------------------------------
create or replace function public.dfp_entrega_situacao(p_documento_id text) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos;
begin
  select * into v from public.dfp_documentos d where d.id = p_documento_id and d.tenant_id = v_me.tenant_id;
  if v.id is null then raise exception 'DFP: documento não encontrado'; end if;
  if v.fiscal_id is distinct from v_me.id and v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: sem permissão' using errcode = '42501'; end if;
  return jsonb_build_object('id', v.id, 'numero', v.numero_doc, 'tipo', v.tipo, 'status_doc', v.status_doc, 'assinatura_meio', v.assinatura_meio,
    'assinatura_assinante', v.assinatura_assinante, 'entrega_situacao', v.entrega_situacao, 'ciencia_em', v.ciencia_em, 'ciencia_meio', v.ciencia_meio,
    'prazo_dias', v.prazo_dias, 'prazo_vencimento', v.prazo_vencimento, 'sei_solicitado_em', v.sei_solicitado_em,
    'demonstracao', coalesce((select t.demonstracao from public.dfp_tenants t where t.id = v.tenant_id), false),
    'sei_ativo', coalesce((select (t.settings->'sei'->>'ativo')::boolean from public.tenants t where t.slug = v.tenant_id), false),
    'config', app.cfg_ciencia(v.tenant_id),
    'eventos', coalesce((select jsonb_agg(jsonb_build_object('meio', e.meio, 'evento', e.evento, 'em', e.registrado_em,
        'detalhes', e.detalhes - 'cpf' - 'telefone') order by e.registrado_em) from public.dfp_entregas e where e.documento_id = v.id), '[]'::jsonb));
end $$;

-- pendências de entrega do fiscal/chefia (Pós-Campo)
create or replace function public.dfp_entregas_pendentes() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor();
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'numero', d.numero_doc, 'tipo', d.tipo, 'razao', d.razao_social,
      'emitido_em', d.emitido_em::date, 'situacao', d.entrega_situacao, 'assinatura_meio', d.assinatura_meio) order by d.emitido_em)
    from public.dfp_documentos d
   where d.tenant_id = v_me.tenant_id and d.ciencia_em is null and d.status_doc not in ('CANCELADO', 'RETIFICADO', 'RASCUNHO')
     and d.tipo in ('NOTIFICAÇÃO', 'INTIMAÇÃO', 'AUTO DE INFRAÇÃO', 'TERMO DE ORIENTAÇÃO')
     and (v_me.role <> 'fiscal' or d.fiscal_id = v_me.id)), '[]'::jsonb);
end $$;

-- 15. Permissões ------------------------------------------------------------------------------------------------------
do $$
declare f text;
begin
  foreach f in array array['public.dfp_assinatura_demo(text)', 'public.dfp_sei_solicitar_assinatura(text)',
      'public.dfp_entrega_presencial(text, jsonb)', 'public.dfp_entrega_recusa(text, text, text)', 'public.dfp_entrega_ar(text, text, jsonb)',
      'public.dfp_entrega_edital(text, jsonb)', 'public.dfp_entrega_whatsapp(text, text, boolean)', 'public.dfp_entrega_situacao(text)',
      'public.dfp_entregas_pendentes()'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
  foreach f in array array['public.dfp_srv_sei_assinatura(text, text, text, text, timestamptz)',
      'public.dfp_srv_entrega_email(text, bigint, boolean, text)', 'public.dfp_srv_ciencia_email(text, bigint)',
      'public.dfp_srv_ciencia_token(text, boolean, text, jsonb)', 'public.dfp_srv_ciencia_assinada(text, text, text, text, text, text)',
      'public.dfp_srv_token_ciencia_dados(text)', 'public.dfp_srv_ciencias_tacitas(date)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
  foreach f in array array['app.cfg_ciencia(text)', 'app.doc_para_entrega(text, public.dfp_servidores)',
      'app.registrar_entrega(public.dfp_documentos, text, text, jsonb, text)', 'app.registrar_ciencia(public.dfp_documentos, text, date, jsonb, text)',
      'app.novo_token_ciencia()'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $$;
