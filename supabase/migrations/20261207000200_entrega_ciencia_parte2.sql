-- =====================================================================
-- DFP Campo v2.10 — parte 2: emissão sem ciência e sem vencimento (o prazo conta da ciência), requisitos rígidos de
-- validade da intimação e do auto, meio da assinatura (gov.br/ICP), validador público e compatibilidade com a Fase 5.
-- (Gerado a partir das definições anteriores, com as mudanças comentadas.)
-- =====================================================================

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
  v_ident boolean := length(regexp_replace(coalesce(p_doc->>'cnpj', ''), '[^0-9A-Za-z]', '', 'g')) >= 11 or coalesce(trim(p_doc->>'inscricao'), '') <> '';
  v_art text := '(art\.?|artigo)\s*\d';
  v_prazo_min integer;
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
    -- requisitos de validade: sujeito passivo identificado, motivação (fato), objeto certo (exigência), fundamento
    -- (dispositivo infringido), prazo e consequência com o dispositivo da penalidade
    v_prazo_min := coalesce((select case when (t.settings->'prazos'->>'minimo_intimacao_dias') ~ '^\d{1,3}$'
                                     then (t.settings->'prazos'->>'minimo_intimacao_dias')::integer end
                               from public.tenants t where t.slug = v_me.tenant_id), 1);
    if not v_ident then v_erros := v_erros || 'identifique o sujeito passivo por CPF/CNPJ ou inscrição municipal'::text; end if;
    if length(coalesce(trim(p_doc->>'fato'), '')) < 20 then v_erros := v_erros || 'descreva o fato constatado com data e circunstâncias (motivação do ato; mínimo 20 caracteres)'::text; end if;
    if length(coalesce(trim(p_doc->>'exigencia'), '')) < 15 then v_erros := v_erros || 'exigência obrigatória e determinada: o que fazer ou deixar de fazer (mínimo 15 caracteres)'::text; end if;
    if coalesce(p_doc->>'baseLegal', '') !~* v_art then v_erros := v_erros || 'base legal deve indicar o artigo e a norma infringidos'::text; end if;
    if coalesce(p_doc->>'sancaoPrevista', '') !~* v_art then v_erros := v_erros || 'indique o dispositivo da penalidade aplicável se a intimação for descumprida'::text; end if;
    if v_prazo is null or v_prazo < v_prazo_min or v_prazo > 365 then v_erros := v_erros || format('prazo deve estar entre %s e 365 dias', v_prazo_min)::text; end if;
  else -- AUTO DE INFRAÇÃO
    if not v_ident then v_erros := v_erros || 'identifique o autuado por CPF/CNPJ ou inscrição municipal'::text; end if;
    if length(coalesce(trim(p_doc->>'relato'), '')) < 30 then v_erros := v_erros || 'relato obrigatório e circunstanciado (mínimo 30 caracteres)'::text; end if;
    if coalesce(p_doc->>'infringencia', '') !~* v_art then v_erros := v_erros || 'infringência deve indicar o artigo e a norma violados'::text; end if;
    if coalesce(p_doc->>'sancao', '') !~* v_art then v_erros := v_erros || 'sanção deve indicar o artigo que fixa a penalidade'::text; end if;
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
      elsif v_int.ciencia_em is null or v_int.prazo_vencimento is null then
        v_erros := v_erros || format('hipótese A: a intimação %s não tem ciência registrada — sem ciência não há prazo vencido', v_int.numero_doc)::text;
      elsif v_data_fato is not null and v_data_fato <= v_int.prazo_vencimento then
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

  -- o vencimento NÃO é fixado na emissão: o prazo conta da ciência, registrada depois da entrega (app.registrar_ciencia)
  v_venc := null;

  begin
    insert into public.dfp_documentos (
      id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, origem, reserva_id,
      demanda_id, data_fato, norma_versao_id, norma_snapshot, razao_social, cnpj, inscricao, endereco, whatsapp, email,
      fiscal_id, fiscal_nome, fiscal_matricula, hash_conteudo_sha256, hash_pdf_sha256, hash_manifesto_sha256, hashes_anexos,
      pdf_path, retifica_documento_id, ia_sugestao, ia_revisao, payload, emitido_em,
      prazo_dias, prazo_vencimento, auto_hipotese, intimacao_vinculada_id, dispositivo_autuacao_id, fundamento_autuacao_direta)
    values (
      v_id, v_me.tenant_id, v_tipo, v_ano, v_seq, v_num, v_cod,
      'EMITIDO',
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
  if v_hip = 'A' then
    update public.dfp_revistorias set status = 'DESCUMPRIDA', resultado_documento_id = v_id, atualizado_em = now()
     where documento_id = v_int_id and status = 'PENDENTE';
  end if;

  return jsonb_build_object('status', 'emitido', 'id', v_id, 'numero', v_num, 'codigo_verificacao', v_cod, 'emitido_em', now(),
                            'prazo_vencimento', null, 'revistoria_em', null,
                            'entrega_situacao', 'AGUARDANDO_ASSINATURA');
end $$;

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
           status_doc = case when status_doc = 'EMITIDO' then 'ASSINADO' else status_doc end,
           assinatura_meio = coalesce(assinatura_meio, case
             when coalesce(p_resultado->'assinaturas'->-1->'assinante'->>'emissor', '') ~* '(gov\.?br|governo federal)' then 'GOVBR' else 'ICP' end),
           entrega_situacao = case when entrega_situacao = 'AGUARDANDO_ASSINATURA' then 'PRONTO_PARA_ENTREGA' else entrega_situacao end
     where id = v_d.id;
  end if;
  return jsonb_build_object('aceito', v_aceito, 'verificacao_id', v_id,
    'motivo', case when not v_aceito and v_d.pdf_assinado_path is not null then 'ja_existe_versao_assinada' end);
end $$;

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
    'assinatura_meio', v_d.assinatura_meio,
    'entrega_situacao', v_d.entrega_situacao,
    'ciencia_em', v_d.ciencia_em,
    'ciencia_meio', v_d.ciencia_meio,
    'prazo_vencimento', v_d.prazo_vencimento,
    'cancelado_em', v_d.cancelado_em,
    'pdf_disponivel', v_d.pdf_path is not null);
end $$;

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
     and o.ciencia_em is null and o.entrega_situacao = 'AGUARDANDO_EDITAL'), '[]'::jsonb);
end $$;

-- preferências do município: assinatura só gov.br/ICP ou SEI; parâmetros da ciência; prazo mínimo da intimação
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
    -- v2.10: a assinatura desenhada na tela foi abolida (sem validade jurídica); só gov.br/ICP-Brasil ou SEI
    if coalesce(p->>'fluxo_assinatura', '') not in ('govbr', 'sei') then raise exception 'DFP: fluxo de assinatura inválido (govbr | sei)'; end if;
    v_novo := v_novo || jsonb_build_object('fluxo_assinatura', p->'fluxo_assinatura');
  end if;
  if p ? 'prazos' then
    if jsonb_typeof(p->'prazos') <> 'object' or coalesce(p->'prazos'->>'contagem', 'corridos') not in ('corridos', 'uteis')
       or (p->'prazos' ? 'feriados' and (jsonb_typeof(p->'prazos'->'feriados') <> 'array' or jsonb_array_length(p->'prazos'->'feriados') > 80
           or exists (select 1 from jsonb_array_elements_text(p->'prazos'->'feriados') f where f !~ '^\d{4}-\d{2}-\d{2}$')))
       or (p->'prazos' ? 'minimo_intimacao_dias' and coalesce(p->'prazos'->>'minimo_intimacao_dias', '') !~ '^([1-9]|[1-5]\d|60)$') then
      raise exception 'DFP: configuração de prazos inválida';
    end if;
    v_novo := v_novo || jsonb_build_object('prazos', p->'prazos');
  end if;
  if p ? 'ciencia' then
    if jsonb_typeof(p->'ciencia') <> 'object'
       or coalesce(p->'ciencia'->>'nivel_minimo_recebedor', 'simples') not in ('simples', 'avancada')
       or coalesce(p->'ciencia'->>'edital_dias', '15') !~ '^([1-9]|[1-5]\d|60)$'
       or coalesce(p->'ciencia'->>'eletronica_tacita_dias', '15') !~ '^([1-9]|[1-5]\d|60)$'
       or coalesce(p->'ciencia'->>'confirmacao_presencial_minutos', '30') !~ '^\d{1,4}$'
       or jsonb_typeof(coalesce(p->'ciencia'->'whatsapp_envio_gera_ciencia', 'false'::jsonb)) <> 'boolean' then
      raise exception 'DFP: configuração de ciência inválida (nível simples|avancada; prazos de 1 a 60 dias)';
    end if;
    v_novo := v_novo || jsonb_build_object('ciencia', (p->'ciencia') - array(select x.chave from jsonb_object_keys(p->'ciencia') as x(chave)
      where x.chave not in ('nivel_minimo_recebedor', 'edital_dias', 'eletronica_tacita_dias', 'confirmacao_presencial_minutos', 'whatsapp_envio_gera_ciencia')));
  end if;
  update public.tenants set settings = settings || v_novo where slug = v_me.tenant_id;
  perform app.auditar('PREFERENCIAS_ALTERADAS', 'tenant', v_me.tenant_id, jsonb_build_object('chaves', (select jsonb_agg(x) from jsonb_object_keys(v_novo) x)), v_me.tenant_id);
  return (select t.settings from public.tenants t where t.slug = v_me.tenant_id);
end $$;
update public.tenants set settings = jsonb_set(settings, '{fluxo_assinatura}', '"govbr"') where settings->>'fluxo_assinatura' = 'tela';
revoke all on function public.dfp_admin_salvar_preferencias(jsonb) from public, anon;
grant execute on function public.dfp_admin_salvar_preferencias(jsonb) to authenticated, service_role;

-- Fase 5 (Pós-Campo): o registro avulso de ciência passa a aceitar só o Domicílio Eletrônico; os demais meios seguem
-- a trilha da entrega (pessoal com recebedor identificado, recusa → AR/edital, e-mail/WhatsApp com confirmação).
create or replace function public.dfp_registrar_ciencia(p_documento_id text, p_meio text, p_data date, p_detalhes jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_det jsonb := coalesce(p_detalhes, '{}'::jsonb);
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  if p_meio <> 'DOMICILIO_ELETRONICO' then
    raise exception 'DFP: registre a ciência pela entrega do documento (pessoal, AR, edital, e-mail ou WhatsApp)' using errcode = '22023';
  end if;
  v := app.doc_para_entrega(p_documento_id, v_me);
  if length(coalesce(v_det->>'protocolo', '')) < 4 then raise exception 'DFP: informe o protocolo do Domicílio Eletrônico'; end if;
  if p_data is null or p_data > app.hoje(v_me.tenant_id) then raise exception 'DFP: data da ciência inválida' using errcode = '22023'; end if;
  return app.registrar_ciencia(v, 'DOMICILIO_ELETRONICO', p_data, jsonb_build_object('protocolo', left(v_det->>'protocolo', 80)), v_me.id);
end $$;

-- prazo de defesa do auto conta da CIÊNCIA do auto (sem ciência, não corre)
create or replace function app.situacao_auto(p_doc public.dfp_documentos, p_hoje date, p_prazo_defesa int) returns text
language sql stable security definer set search_path = ''
as $$ select case
  when exists (select 1 from public.dfp_auditoria a where a.entidade_id = p_doc.id and a.acao = 'MULTA_LANCADA') then 'LANCADO'
  when exists (select 1 from public.dfp_contencioso c where c.documento_id = p_doc.id and c.status = 'EM_ANALISE') then 'SUSPENSO'
  when exists (select 1 from public.dfp_contencioso c where c.documento_id = p_doc.id and c.status = 'PROCEDENTE') then 'ANULADO'
  when exists (select 1 from public.dfp_contencioso c where c.documento_id = p_doc.id) then 'DEFINITIVO'
  when p_doc.ciencia_em is null then 'AGUARDANDO_CIENCIA'
  when p_doc.ciencia_em + p_prazo_defesa < p_hoje then 'DEFINITIVO'
  else 'EM_PRAZO_DE_DEFESA' end $$;
revoke all on function app.situacao_auto(public.dfp_documentos, date, int) from public, anon, authenticated;

revoke execute on function public.dfp_validar_documento(text, text, text, text) from public, anon, authenticated;
grant execute on function public.dfp_validar_documento(text, text, text, text) to service_role;
revoke execute on function public.dfp_srv_registrar_assinatura(uuid, text, text, text, text, jsonb, text, timestamptz) from public, anon, authenticated;
grant execute on function public.dfp_srv_registrar_assinatura(uuid, text, text, text, text, jsonb, text, timestamptz) to service_role;
revoke all on function public.dfp_emitir_documento(jsonb) from public, anon;
grant execute on function public.dfp_emitir_documento(jsonb) to authenticated, service_role;
revoke all on function public.dfp_registrar_ciencia(text, text, date, jsonb) from public, anon;
grant execute on function public.dfp_registrar_ciencia(text, text, date, jsonb) to authenticated, service_role;

select app.instalar_trava_sandbox();
