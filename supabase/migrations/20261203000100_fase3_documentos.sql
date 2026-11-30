-- =====================================================================
-- DFP Campo — FASE 3: documentos fiscais com regras jurídicas nativas, motor de prazos, revistoria,
-- produtividade automática e preferências do município. Idempotente.
--   TERMO DE ORIENTAÇÃO (preventivo)  · NOTIFICAÇÃO (informativa: sem obrigação e sem prazo)
--   INTIMAÇÃO (ordem de fazer/deixar de fazer, prazo legal + revistoria automática)
--   AUTO DE INFRAÇÃO só nas hipóteses A (intimação descumprida, vinculada) ou B (norma sem intimação prévia)
-- =====================================================================

-- 1. Séries de numeração dos novos documentos ----------------------------------------------------------
create or replace function app.serie_do_tipo(p_tipo text) returns text
language sql immutable set search_path = ''
as $$ select case
  when upper(coalesce(p_tipo, '')) like 'AUTO%' then 'AI'
  when upper(coalesce(p_tipo, '')) like 'INTIMA%' then 'INT'
  when upper(coalesce(p_tipo, '')) like 'NOTIFICA%' then 'NOT'
  when upper(coalesce(p_tipo, '')) like 'TERMO DE ORIENTA%' then 'TO'
  when upper(coalesce(p_tipo, '')) = 'FICHA' then 'FICHA'
  else null end $$;

create or replace function app.formatar_numero(p_tenant text, p_serie text, p_ano integer, p_seq integer)
returns text language plpgsql stable security definer set search_path = ''
as $$
declare v_mat text;
begin
  if p_serie in ('AI', 'INT', 'NOT', 'TO') then
    return app.prefixo(p_tenant, p_serie) || '-' || p_ano::text || '-' || app.zpad(p_seq, app.digitos(p_tenant));
  elsif p_serie like 'FICHA:%' then
    select regexp_replace(s.matricula, '[^0-9]', '', 'g') into v_mat
      from public.dfp_servidores s where s.id = substr(p_serie, 7);
    return coalesce(nullif(v_mat, ''), 'F') || '-' || app.zpad(p_seq, 3);
  end if;
  raise exception 'DFP: série desconhecida: %', p_serie;
end $$;

-- 2. Motor de prazos do município (tenants.settings.prazos) ---------------------------------------------
--   contagem: "corridos" (padrão) | "uteis";  prorrogar_dia_util: true (padrão) — vencimento em fim de semana
--   ou feriado passa para o próximo dia útil;  feriados: ["AAAA-MM-DD", ...]. Conta a partir do dia seguinte.
create or replace function app.dia_util(p_tenant text, p_d date) returns boolean
language sql stable security definer set search_path = ''
as $$ select extract(isodow from p_d) < 6 and not coalesce((
    select (t.settings->'prazos'->'feriados') ? to_char(p_d, 'YYYY-MM-DD') from public.tenants t where t.slug = p_tenant), false) $$;

create or replace function app.vencimento(p_tenant text, p_inicio date, p_dias integer) returns date
language plpgsql stable security definer set search_path = ''
as $$
declare v_cfg jsonb; v_d date := p_inicio; v_n integer := 0;
begin
  if p_dias is null or p_dias < 1 then return null; end if;
  select coalesce(t.settings->'prazos', '{}'::jsonb) into v_cfg from public.tenants t where t.slug = p_tenant;
  v_cfg := coalesce(v_cfg, '{}'::jsonb);
  if v_cfg->>'contagem' = 'uteis' then
    while v_n < p_dias loop
      v_d := v_d + 1;
      if app.dia_util(p_tenant, v_d) then v_n := v_n + 1; end if;
    end loop;
  else
    v_d := p_inicio + p_dias;
    if coalesce((v_cfg->>'prorrogar_dia_util')::boolean, true) then
      while not app.dia_util(p_tenant, v_d) loop v_d := v_d + 1; end loop;
    end if;
  end if;
  return v_d;
end $$;

-- o app mostra exatamente a data que o servidor vai gravar
create or replace function public.dfp_calcular_vencimento(p_dias integer, p_inicio date default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.servidor_da_sessao(); v_ini date := coalesce(p_inicio, app.hoje(v_me.tenant_id));
begin
  return jsonb_build_object('vencimento', app.vencimento(v_me.tenant_id, v_ini, p_dias),
    'contagem', coalesce((select t.settings->'prazos'->>'contagem' from public.tenants t where t.slug = v_me.tenant_id), 'corridos'));
end $$;

-- 3. Novas colunas dos documentos (gravação única) -------------------------------------------------------
alter table public.dfp_documentos add column if not exists prazo_dias integer;
alter table public.dfp_documentos add column if not exists prazo_vencimento date;
alter table public.dfp_documentos add column if not exists auto_hipotese text check (auto_hipotese is null or auto_hipotese in ('A', 'B'));
alter table public.dfp_documentos add column if not exists intimacao_vinculada_id text;
alter table public.dfp_documentos add column if not exists dispositivo_autuacao_id uuid;
alter table public.dfp_documentos add column if not exists fundamento_autuacao_direta text;

create or replace function app.documentos_fase3_imutaveis() returns trigger
language plpgsql set search_path = ''
as $$ begin
  if (new.prazo_dias, new.prazo_vencimento, new.auto_hipotese, new.intimacao_vinculada_id, new.dispositivo_autuacao_id, new.fundamento_autuacao_direta)
     is distinct from (old.prazo_dias, old.prazo_vencimento, old.auto_hipotese, old.intimacao_vinculada_id, old.dispositivo_autuacao_id, old.fundamento_autuacao_direta) then
    raise exception 'DFP: documento oficial é imutável — emita um ato retificador' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists dfp_documentos_fase3_imutaveis on public.dfp_documentos;
create trigger dfp_documentos_fase3_imutaveis before update on public.dfp_documentos
  for each row execute function app.documentos_fase3_imutaveis();

-- 4. Revistorias (agendadas pela intimação; fechadas pelo auto da hipótese A ou pela chefia) ----------------
create table if not exists public.dfp_revistorias (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  documento_id text not null unique references public.dfp_documentos(id),
  demanda_id text,
  fiscal_id text not null,
  numero_doc text not null,
  razao_social text not null default '',
  previsto_para date not null,
  status text not null default 'PENDENTE' check (status in ('PENDENTE', 'CUMPRIDA', 'DESCUMPRIDA', 'CANCELADA')),
  resultado_documento_id text,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
create index if not exists dfp_revistorias_agenda_idx on public.dfp_revistorias (tenant_id, status, previsto_para);
alter table public.dfp_revistorias enable row level security;
revoke all on public.dfp_revistorias from anon, authenticated;
grant select on public.dfp_revistorias to authenticated;
drop policy if exists dfp_revistorias_ler on public.dfp_revistorias;
create policy dfp_revistorias_ler on public.dfp_revistorias for select to authenticated using (
  tenant_id = (select app.tenant_atual()) and ((select app.eh_chefia()) or fiscal_id = (select app.servidor_id_atual())));
drop policy if exists dfp_revistorias_modulo on public.dfp_revistorias;
create policy dfp_revistorias_modulo on public.dfp_revistorias as restrictive for all to authenticated
  using ((select public.current_tenant_has_feature('campo_core'))) with check ((select public.current_tenant_has_feature('campo_core')));
drop policy if exists dfp_revistorias_sandbox on public.dfp_revistorias;
create policy dfp_revistorias_sandbox on public.dfp_revistorias as restrictive for select to authenticated using (not (select public.is_sandbox_user()));

-- fiscal registra o resultado da revistoria (cumprida); "descumprida" vem do auto vinculado
create or replace function public.dfp_registrar_revistoria(p_documento_id text, p_status text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_r public.dfp_revistorias;
begin
  if p_status not in ('CUMPRIDA', 'CANCELADA') then raise exception 'DFP: use CUMPRIDA (ou CANCELADA pela chefia); o descumprimento é registrado pelo Auto de Infração (hipótese A)'; end if;
  select * into v_r from public.dfp_revistorias r where r.documento_id = p_documento_id and r.tenant_id = v_me.tenant_id;
  if v_r.id is null then raise exception 'DFP: revistoria não encontrada'; end if;
  if v_r.status <> 'PENDENTE' then raise exception 'DFP: revistoria já encerrada (%)', v_r.status; end if;
  if p_status = 'CANCELADA' and v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: cancelar revistoria é atribuição da chefia' using errcode = '42501'; end if;
  if v_r.fiscal_id <> v_me.id and v_me.role = 'fiscal' then raise exception 'DFP: sem permissão' using errcode = '42501'; end if;
  update public.dfp_revistorias set status = p_status, atualizado_em = now() where id = v_r.id;
  perform app.auditar('REVISTORIA_' || p_status, 'documento', p_documento_id, jsonb_build_object('numero', v_r.numero_doc), v_me.tenant_id);
  return jsonb_build_object('status', p_status);
end $$;

-- 5. Emissão com regras jurídicas nativas ----------------------------------------------------------------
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
  v_hip text := upper(nullif(trim(coalesce(p_doc->>'auto_hipotese', '')), ''));
  v_int_id text := nullif(trim(coalesce(p_doc->>'intimacao_vinculada_id', '')), '');
  v_disp uuid := case when (p_doc->>'dispositivo_autuacao_id') ~* '^[0-9a-f-]{36}$' then (p_doc->>'dispositivo_autuacao_id')::uuid end;
  v_fund text := nullif(trim(coalesce(p_doc->>'fundamento_autuacao_direta', '')), '');
  v_ano integer; v_seq integer; v_reserva uuid; v_erros text[] := '{}'; v_prazo integer; v_venc date;
  v_exist public.dfp_documentos; v_ret public.dfp_documentos; v_int public.dfp_documentos; v_owner text; v_dp record;
begin
  if v_id is null or v_id !~ '^[A-Za-z0-9_-]{8,80}$' then raise exception 'DFP: identificador do documento inválido' using errcode = '22023'; end if;
  if v_tipo not in ('TERMO DE ORIENTAÇÃO', 'NOTIFICAÇÃO', 'INTIMAÇÃO', 'AUTO DE INFRAÇÃO') then raise exception 'DFP: tipo de documento inválido' using errcode = '22023'; end if;

  select * into v_exist from public.dfp_documentos d where d.id = v_id;
  if v_exist.id is not null then
    if v_exist.fiscal_id = v_me.id then
      return jsonb_build_object('status', 'ja_emitido', 'id', v_exist.id, 'numero', v_exist.numero_doc,
                                'codigo_verificacao', v_exist.codigo_verificacao, 'emitido_em', v_exist.emitido_em,
                                'prazo_vencimento', v_exist.prazo_vencimento);
    end if;
    raise exception 'DFP: identificador já utilizado' using errcode = '23505';
  end if;

  -- validação comum
  if v_data_fato is null then v_erros := v_erros || 'data do fato obrigatória'::text;
  elsif v_data_fato > v_hoje then v_erros := v_erros || 'data do fato no futuro'::text;
  elsif v_data_fato < v_hoje - interval '5 years' then v_erros := v_erros || 'data do fato além do prazo quinquenal — verifique'::text;
  end if;
  if coalesce(trim(p_doc->>'razao'), '') = '' then v_erros := v_erros || 'razão social/nome obrigatório'::text; end if;
  if coalesce(trim(p_doc->>'endereco'), '') = '' then v_erros := v_erros || 'endereço obrigatório'::text; end if;
  if not app.documento_fiscal_valido(v_doc_fiscal) then v_erros := v_erros || 'CNPJ/CPF com dígito verificador inválido'::text; end if;
  v_prazo := case when (p_doc->>'prazo') ~ '^\s*\d{1,3}\s*$' then (p_doc->>'prazo')::integer end;

  -- natureza jurídica de cada documento
  if v_tipo = 'NOTIFICAÇÃO' then
    -- informativa: cientifica ato, fato, pendência ou decisão; NÃO cria obrigação nem fixa prazo
    if coalesce(trim(p_doc->>'fato'), '') = '' then v_erros := v_erros || 'descreva o fato, ato ou pendência que está sendo cientificado'::text; end if;
    if coalesce(trim(p_doc->>'prazo'), '') <> '' or coalesce(trim(p_doc->>'exigencia'), '') <> '' then
      v_erros := v_erros || 'notificação é informativa: não fixa prazo nem obrigação (use Intimação)'::text;
    end if;
    v_prazo := null;
  elsif v_tipo = 'TERMO DE ORIENTAÇÃO' then
    if coalesce(trim(p_doc->>'orientacao'), '') = '' then v_erros := v_erros || 'descreva a orientação dada'::text; end if;
    if coalesce(trim(p_doc->>'prazo'), '') <> '' then v_erros := v_erros || 'termo de orientação não fixa prazo sancionatório'::text; end if;
    v_prazo := null;
  elsif v_tipo = 'INTIMAÇÃO' then
    if coalesce(trim(p_doc->>'exigencia'), '') = '' then v_erros := v_erros || 'exigência obrigatória (o que fazer ou deixar de fazer)'::text; end if;
    if coalesce(trim(p_doc->>'baseLegal'), '') = '' then v_erros := v_erros || 'base legal obrigatória'::text; end if;
    if v_prazo is null or v_prazo < 1 or v_prazo > 365 then v_erros := v_erros || 'prazo deve estar entre 1 e 365 dias'::text; end if;
  else -- AUTO DE INFRAÇÃO
    if coalesce(trim(p_doc->>'relato'), '') = '' then v_erros := v_erros || 'relato obrigatório'::text; end if;
    if coalesce(trim(p_doc->>'infringencia'), '') = '' then v_erros := v_erros || 'infringência obrigatória'::text; end if;
    if coalesce(trim(p_doc->>'sancao'), '') = '' then v_erros := v_erros || 'sanção obrigatória'::text; end if;
    if coalesce(trim(p_doc->>'multa'), '') = '' then v_erros := v_erros || 'multa obrigatória'::text; end if;
    v_prazo := null;
    if v_hip is null then
      v_erros := v_erros || 'escolha a hipótese do auto: A (intimação descumprida) ou B (infração que não admite intimação prévia)'::text;
    elsif v_hip = 'A' then
      select * into v_int from public.dfp_documentos d where d.id = v_int_id and d.tenant_id = v_me.tenant_id;
      if v_int.id is null or v_int.tipo <> 'INTIMAÇÃO' then
        v_erros := v_erros || 'hipótese A: vincule a intimação descumprida'::text;
      elsif v_int.status_doc in ('CANCELADO', 'RETIFICADO') then
        v_erros := v_erros || 'hipótese A: a intimação vinculada foi cancelada/retificada'::text;
      elsif v_int.prazo_vencimento is not null and v_data_fato is not null and v_data_fato <= v_int.prazo_vencimento then
        v_erros := v_erros || format('hipótese A: o prazo da intimação %s só vence em %s', v_int.numero_doc, to_char(v_int.prazo_vencimento, 'DD/MM/YYYY'))::text;
      elsif not ((length(regexp_replace(v_doc_fiscal, '[^0-9A-Za-z]', '', 'g')) >= 11 and regexp_replace(v_doc_fiscal, '[^0-9A-Za-z]', '', 'g') = regexp_replace(coalesce(v_int.cnpj, ''), '[^0-9A-Za-z]', '', 'g'))
              or (coalesce(trim(p_doc->>'inscricao'), '') <> '' and trim(p_doc->>'inscricao') = trim(coalesce(v_int.inscricao, '')))
              or lower(trim(p_doc->>'razao')) = lower(trim(coalesce(v_int.razao_social, '')))) then
        v_erros := v_erros || 'hipótese A: a intimação vinculada é de outro contribuinte'::text;
      end if;
    else -- B
      if v_fund is null or length(v_fund) < 8 then v_erros := v_erros || 'hipótese B: informe o dispositivo legal que autoriza a autuação direta'::text; end if;
      if v_disp is not null then
        select d.id, d.admite_intimacao_previa, d.status_validacao into v_dp from public.tenant_lei_dispositivos d
          join public.tenants t on t.id = d.tenant_id and t.slug = v_me.tenant_id where d.id = v_disp;
        if v_dp.id is null or v_dp.status_validacao <> 'ativo' then v_erros := v_erros || 'hipótese B: dispositivo legal não encontrado na legislação aprovada do município'::text;
        elsif v_dp.admite_intimacao_previa is distinct from false then v_erros := v_erros || 'hipótese B: o dispositivo escolhido admite intimação prévia — intime antes de autuar'::text;
        end if;
      end if;
      v_int_id := null;
    end if;
  end if;
  if v_tipo <> 'AUTO DE INFRAÇÃO' then v_hip := null; v_int_id := null; v_disp := null; v_fund := null; end if;
  if coalesce(p_doc->'ia_sugestao', 'null'::jsonb) <> 'null'::jsonb and coalesce(p_doc->>'ia_revisao', '') = '' then
    v_erros := v_erros || 'enquadramento sugerido pela IA sem confirmação do fiscal'::text;
  end if;
  if array_length(v_erros, 1) > 0 then
    raise exception 'DFP: %', array_to_string(v_erros, '; ') using errcode = '22023';
  end if;

  -- número: talão reservado pelo próprio fiscal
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
  if v_path is null or v_path not like v_me.tenant_id || '/%' or position(v_num in v_path) = 0 then
    raise exception 'DFP: caminho do PDF inválido' using errcode = '22023';
  end if;
  select o.owner_id into v_owner from storage.objects o where o.bucket_id = 'dfp-documentos' and o.name = v_path;
  if v_owner is null or v_owner <> auth.uid()::text then
    raise exception 'DFP: PDF não encontrado no armazenamento ou enviado por outro usuário' using errcode = '42501';
  end if;
  if v_hash !~ '^[0-9a-f]{64}$' then raise exception 'DFP: hash SHA-256 do PDF inválido' using errcode = '22023'; end if;

  if nullif(p_doc->>'retifica_documento_id', '') is not null then
    select * into v_ret from public.dfp_documentos d where d.id = p_doc->>'retifica_documento_id' and d.tenant_id = v_me.tenant_id;
    if v_ret.id is null then raise exception 'DFP: documento a retificar não encontrado'; end if;
    if v_ret.fiscal_id is distinct from v_me.id and v_me.role not in ('coordenador', 'diretor', 'admin') then
      raise exception 'DFP: sem permissão para retificar este documento' using errcode = '42501';
    end if;
    if v_ret.status_doc in ('CANCELADO', 'RETIFICADO') then raise exception 'DFP: documento original já cancelado/retificado'; end if;
  end if;

  -- prazo pelo motor do município, contado da ciência (emissão)
  v_venc := case when v_tipo = 'INTIMAÇÃO' then app.vencimento(v_me.tenant_id, v_hoje, v_prazo) end;

  begin
    insert into public.dfp_documentos (
      id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, origem, reserva_id,
      demanda_id, data_fato, norma_versao_id, norma_snapshot, razao_social, cnpj, inscricao, endereco, whatsapp, email,
      fiscal_id, fiscal_nome, fiscal_matricula, hash_conteudo_sha256, hash_pdf_sha256, hash_manifesto_sha256, hashes_anexos,
      pdf_path, retifica_documento_id, ia_sugestao, ia_revisao, payload, emitido_em,
      prazo_dias, prazo_vencimento, auto_hipotese, intimacao_vinculada_id, dispositivo_autuacao_id, fundamento_autuacao_direta)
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
      coalesce(case when (p_doc->>'emitido_em_dispositivo') ~ '^\d{4}-' then (p_doc->>'emitido_em_dispositivo')::timestamptz end, now()),
      v_prazo, v_venc, v_hip, v_int_id, v_disp, left(v_fund, 500));
  exception when unique_violation then
    raise exception 'DFP: o número % já foi utilizado', v_num using errcode = '23505';
  end;

  if v_ret.id is not null then
    update public.dfp_documentos set status_doc = 'RETIFICADO', retificado_por_documento_id = v_id where id = v_ret.id;
  end if;
  -- intimação agenda a revistoria no fim do prazo; auto da hipótese A encerra a da intimação descumprida
  if v_tipo = 'INTIMAÇÃO' then
    insert into public.dfp_revistorias (tenant_id, documento_id, demanda_id, fiscal_id, numero_doc, razao_social, previsto_para)
    values (v_me.tenant_id, v_id, nullif(p_doc->>'demanda_id', ''), v_me.id, v_num, left(trim(p_doc->>'razao'), 250), v_venc)
    on conflict (documento_id) do nothing;
  elsif v_hip = 'A' then
    update public.dfp_revistorias set status = 'DESCUMPRIDA', resultado_documento_id = v_id, atualizado_em = now()
     where documento_id = v_int_id and status = 'PENDENTE';
  end if;

  return jsonb_build_object('status', 'emitido', 'id', v_id, 'numero', v_num, 'codigo_verificacao', v_cod, 'emitido_em', now(),
                            'prazo_vencimento', v_venc, 'revistoria_em', v_venc);
end $$;

-- 6. Intimações do alvo, para o auto da hipótese A (vínculo em 1 toque) ---------------------------------
create or replace function public.dfp_intimacoes_do_alvo(p_cnpj text, p_inscricao text, p_razao text) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor();
  v_cnpj text := regexp_replace(coalesce(p_cnpj, ''), '[^0-9A-Za-z]', '', 'g');
  v_im text := trim(coalesce(p_inscricao, '')); v_razao text := lower(trim(coalesce(p_razao, '')));
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'numero', d.numero_doc, 'emitido_em', d.emitido_em,
      'prazo_vencimento', d.prazo_vencimento, 'vencida', d.prazo_vencimento < app.hoje(v_me.tenant_id),
      'revistoria', r.status, 'exigencia', left(coalesce(d.payload->>'exigencia', ''), 240)) order by d.emitido_em desc)
    from public.dfp_documentos d left join public.dfp_revistorias r on r.documento_id = d.id
   where d.tenant_id = v_me.tenant_id and d.tipo = 'INTIMAÇÃO' and d.status_doc not in ('CANCELADO', 'RETIFICADO')
     and ((length(v_cnpj) >= 11 and regexp_replace(coalesce(d.cnpj, ''), '[^0-9A-Za-z]', '', 'g') = v_cnpj)
       or (v_im <> '' and trim(coalesce(d.inscricao, '')) = v_im)
       or (length(v_razao) >= 4 and lower(trim(d.razao_social)) = v_razao))), '[]'::jsonb);
end $$;

-- 7. Produtividade automática a partir de atos válidos --------------------------------------------------
create table if not exists public.dfp_atividades_externas (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  servidor_id text not null references public.dfp_servidores(id),
  data date not null,
  descricao text not null check (length(descricao) between 5 and 500),
  status text not null default 'PENDENTE' check (status in ('PENDENTE', 'VALIDADA', 'RECUSADA')),
  validado_por text, validado_em timestamptz,
  criado_em timestamptz not null default now()
);
alter table public.dfp_atividades_externas enable row level security;
revoke all on public.dfp_atividades_externas from anon, authenticated;
grant select on public.dfp_atividades_externas to authenticated;
drop policy if exists dfp_atividades_externas_ler on public.dfp_atividades_externas;
create policy dfp_atividades_externas_ler on public.dfp_atividades_externas for select to authenticated using (
  tenant_id = (select app.tenant_atual()) and ((select app.eh_chefia()) or servidor_id = (select app.servidor_id_atual())));

create or replace function app.pesos_produtividade(p_tenant text) returns jsonb
language sql stable security definer set search_path = ''
as $$ select '{"FICHA_VALIDADA": 1, "TERMO DE ORIENTAÇÃO": 1, "NOTIFICAÇÃO": 1, "INTIMAÇÃO": 2, "AUTO DE INFRAÇÃO": 3, "REVISTORIA": 1, "ATIVIDADE_EXTERNA": 1}'::jsonb
          || coalesce((select t.settings->'produtividade_pesos' from public.tenants t where t.slug = p_tenant), '{}'::jsonb) $$;

-- lançamento manual: SÓ atividade externa sem documento (o resto é automático)
create or replace function public.dfp_registrar_atividade_externa(p_data date, p_descricao text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_id uuid;
begin
  if p_data is null or p_data > app.hoje(v_me.tenant_id) or p_data < app.hoje(v_me.tenant_id) - 60 then raise exception 'DFP: data inválida (até 60 dias atrás)'; end if;
  insert into public.dfp_atividades_externas (tenant_id, servidor_id, data, descricao) values (v_me.tenant_id, v_me.id, p_data, left(trim(p_descricao), 500)) returning id into v_id;
  return jsonb_build_object('id', v_id, 'status', 'PENDENTE');
end $$;

create or replace function public.dfp_validar_atividade_externa(p_id uuid, p_aprovar boolean) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor();
begin
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: validação restrita à chefia' using errcode = '42501'; end if;
  update public.dfp_atividades_externas set status = case when p_aprovar then 'VALIDADA' else 'RECUSADA' end, validado_por = v_me.id, validado_em = now()
   where id = p_id and tenant_id = v_me.tenant_id and status = 'PENDENTE' and servidor_id <> v_me.id;
  if not found then raise exception 'DFP: atividade não encontrada, já validada ou sua'; end if;
  return jsonb_build_object('status', case when p_aprovar then 'VALIDADA' else 'RECUSADA' end);
end $$;

create or replace function public.dfp_produtividade(p_mes text default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_pesos jsonb := app.pesos_produtividade(v_me.tenant_id);
  v_ini date; v_fim date;
begin
  v_ini := coalesce(case when p_mes ~ '^\d{4}-\d{2}$' then (p_mes || '-01')::date end, date_trunc('month', app.hoje(v_me.tenant_id))::date);
  v_fim := (v_ini + interval '1 month')::date;
  return jsonb_build_object('mes', to_char(v_ini, 'YYYY-MM'), 'pesos', v_pesos, 'servidores', coalesce((
    select jsonb_agg(x order by (x->>'pontos')::numeric desc) from (
      select jsonb_build_object('servidor_id', s.id, 'nome', s.nome, 'coord', s.coord,
        'atos', (select coalesce(jsonb_object_agg(q.tipo, q.n), '{}'::jsonb) from (
                   select d.tipo, count(*) n from public.dfp_documentos d where d.fiscal_id = s.id and d.tenant_id = s.tenant_id
                      and d.status_doc not in ('CANCELADO', 'RASCUNHO') and d.emitido_em >= v_ini and d.emitido_em < v_fim group by d.tipo) q),
        'fichas_validadas', (select count(*) from public.dfp_demandas m where m.fiscal_id = s.id and m.tenant_id = s.tenant_id
                                and m.validacao_status = 'Validada' and m.validacao_em >= v_ini and m.validacao_em < v_fim),
        'revistorias', (select count(*) from public.dfp_revistorias r where r.fiscal_id = s.id and r.status in ('CUMPRIDA', 'DESCUMPRIDA')
                           and r.atualizado_em >= v_ini and r.atualizado_em < v_fim),
        'atividades_externas', (select count(*) from public.dfp_atividades_externas a where a.servidor_id = s.id and a.status = 'VALIDADA'
                                   and a.data >= v_ini and a.data < v_fim),
        'pontos', (select coalesce(sum(coalesce((v_pesos->>d.tipo)::numeric, 0)), 0) from public.dfp_documentos d where d.fiscal_id = s.id
                      and d.tenant_id = s.tenant_id and d.status_doc not in ('CANCELADO', 'RASCUNHO') and d.emitido_em >= v_ini and d.emitido_em < v_fim)
                  + coalesce((v_pesos->>'FICHA_VALIDADA')::numeric, 0) * (select count(*) from public.dfp_demandas m where m.fiscal_id = s.id
                      and m.tenant_id = s.tenant_id and m.validacao_status = 'Validada' and m.validacao_em >= v_ini and m.validacao_em < v_fim)
                  + coalesce((v_pesos->>'REVISTORIA')::numeric, 0) * (select count(*) from public.dfp_revistorias r where r.fiscal_id = s.id
                      and r.status in ('CUMPRIDA', 'DESCUMPRIDA') and r.atualizado_em >= v_ini and r.atualizado_em < v_fim)
                  + coalesce((v_pesos->>'ATIVIDADE_EXTERNA')::numeric, 0) * (select count(*) from public.dfp_atividades_externas a
                      where a.servidor_id = s.id and a.status = 'VALIDADA' and a.data >= v_ini and a.data < v_fim)) x
        from public.dfp_servidores s
       where s.tenant_id = v_me.tenant_id and s.ativo and not s.sandbox and s.role = 'fiscal'
         and (v_me.role in ('coordenador', 'diretor', 'admin') or s.id = v_me.id)) y), '[]'::jsonb));
end $$;

-- 8. Preferências do município (tenants.settings), editadas pelo admin municipal -------------------------
create or replace function public.dfp_admin_salvar_preferencias(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_novo jsonb := '{}'::jsonb; k text; v jsonb;
begin
  if v_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
  if p ? 'produtividade_pesos' then
    if jsonb_typeof(p->'produtividade_pesos') <> 'object' then raise exception 'DFP: pesos inválidos'; end if;
    for k, v in select * from jsonb_each(p->'produtividade_pesos') loop
      if k not in ('FICHA_VALIDADA', 'TERMO DE ORIENTAÇÃO', 'NOTIFICAÇÃO', 'INTIMAÇÃO', 'AUTO DE INFRAÇÃO', 'REVISTORIA', 'ATIVIDADE_EXTERNA')
         or jsonb_typeof(v) <> 'number' or (v::text)::numeric < 0 or (v::text)::numeric > 100 then
        raise exception 'DFP: peso inválido para %', k;
      end if;
    end loop;
    v_novo := v_novo || jsonb_build_object('produtividade_pesos', p->'produtividade_pesos');
  end if;
  if p ? 'despacho_template' then
    if jsonb_typeof(p->'despacho_template') <> 'string' or length(p->>'despacho_template') > 4000 then raise exception 'DFP: modelo de despacho inválido (até 4.000 caracteres)'; end if;
    v_novo := v_novo || jsonb_build_object('despacho_template', p->'despacho_template');
  end if;
  if p ? 'fluxo_assinatura' then
    if coalesce(p->>'fluxo_assinatura', '') not in ('tela', 'govbr') then raise exception 'DFP: fluxo de assinatura inválido (tela | govbr)'; end if;
    v_novo := v_novo || jsonb_build_object('fluxo_assinatura', p->'fluxo_assinatura');
  end if;
  if p ? 'prazos' then
    if jsonb_typeof(p->'prazos') <> 'object' or coalesce(p->'prazos'->>'contagem', 'corridos') not in ('corridos', 'uteis')
       or (p->'prazos' ? 'feriados' and (jsonb_typeof(p->'prazos'->'feriados') <> 'array' or jsonb_array_length(p->'prazos'->'feriados') > 80
           or exists (select 1 from jsonb_array_elements_text(p->'prazos'->'feriados') f where f !~ '^\d{4}-\d{2}-\d{2}$'))) then
      raise exception 'DFP: configuração de prazos inválida';
    end if;
    v_novo := v_novo || jsonb_build_object('prazos', p->'prazos');
  end if;
  update public.tenants set settings = settings || v_novo where slug = v_me.tenant_id;
  perform app.auditar('PREFERENCIAS_ALTERADAS', 'tenant', v_me.tenant_id, jsonb_build_object('chaves', (select jsonb_agg(x) from jsonb_object_keys(v_novo) x)), v_me.tenant_id);
  return (select t.settings from public.tenants t where t.slug = v_me.tenant_id);
end $$;

-- 9. Permissões e travas --------------------------------------------------------------------------------
revoke all on function app.dia_util(text, date) from public, anon, authenticated;
revoke all on function app.vencimento(text, date, integer) from public, anon, authenticated;
revoke all on function app.documentos_fase3_imutaveis() from public, anon, authenticated;
revoke all on function app.pesos_produtividade(text) from public, anon, authenticated;
do $$
declare f text;
begin
  foreach f in array array['public.dfp_calcular_vencimento(integer, date)', 'public.dfp_registrar_revistoria(text, text)',
                           'public.dfp_emitir_documento(jsonb)', 'public.dfp_intimacoes_do_alvo(text, text, text)',
                           'public.dfp_registrar_atividade_externa(date, text)', 'public.dfp_validar_atividade_externa(uuid, boolean)',
                           'public.dfp_produtividade(text)', 'public.dfp_admin_salvar_preferencias(jsonb)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
end $$;
select app.instalar_trava_sandbox();

notify pgrst, 'reload schema';
