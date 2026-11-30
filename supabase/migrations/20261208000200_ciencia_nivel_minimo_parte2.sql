-- =====================================================================
-- DFP Campo v2.11 — NÍVEL MÍNIMO DE CIÊNCIA DO RECEBEDOR (parte 2: funções do app e de serviço, redefinições e permissões)
-- =====================================================================

-- 1. Auxiliares ----------------------------------------------------------------------------------------------------
create or replace function app.req_header(p_nome text) returns text
language sql stable set search_path = ''
as $$ select nullif(coalesce(nullif(current_setting('request.headers', true), ''), '{}')::jsonb->>lower(p_nome), '') $$;

create or replace function app.req_ip() returns text
language sql stable set search_path = ''
as $$ select left(trim(split_part(coalesce(app.req_header('cf-connecting-ip'), app.req_header('x-forwarded-for'), app.req_header('x-real-ip'), ''), ',', 1)), 64) $$;

create or replace function app.origem_canal_valida(p jsonb) returns boolean
language sql immutable set search_path = ''
as $$ select upper(coalesce(p->>'origem', '')) in ('INFORMADO_PELO_SUJEITO', 'CADASTRO_MOBILIARIO', 'CNPJ_RECEITA', 'TERMO_ADESAO', 'PETICAO')
         and length(trim(coalesce(p->>'referencia', ''))) >= 3 $$;

create or replace function app.origem_canal_normalizada(p jsonb) returns jsonb
language sql immutable set search_path = ''
as $$ select jsonb_build_object('origem', upper(p->>'origem'), 'referencia', left(trim(p->>'referencia'), 200)) $$;

create or replace function app.declaracao(p_versao text) returns jsonb
language sql stable security definer set search_path = ''
as $$ select jsonb_build_object('versao', d.versao, 'texto', d.texto, 'sha256', d.sha256) from public.dfp_ciencia_declaracoes d where d.versao = p_versao $$;

create or replace function app.fuso(p_tenant text) returns text
language sql stable security definer set search_path = ''
as $$ select coalesce((select t.fuso_horario from public.dfp_tenants t where t.id = p_tenant), 'America/Sao_Paulo') $$;

create or replace function app.iniciais(p text) returns text
language sql immutable set search_path = ''
as $$ select coalesce(string_agg(upper(left(w, 1)) || '.', ' ' order by o), '')
       from unnest(string_to_array(app.normalizar_nome(p), ' ')) with ordinality as x(w, o)
      where w <> '' and w not in ('de', 'da', 'do', 'dos', 'das', 'e') $$;

create or replace function app.meio_do_canal(p_canal text) returns text
language sql immutable set search_path = ''
as $$ select case p_canal when 'EMAIL' then 'EMAIL' when 'WHATSAPP' then 'WHATSAPP' else 'PRESENCIAL' end $$;

create or replace function app.eventos_sem_pii(p_documento_id text) returns jsonb
language sql stable security definer set search_path = ''
as $$ select coalesce(jsonb_agg(jsonb_build_object('meio', e.meio, 'evento', e.evento, 'em', e.registrado_em,
         'detalhes', e.detalhes - array['cpf', 'telefone', 'email', 'doc_hmac', 'ip', 'user_agent', 'geo', 'doc_numero', 'lat', 'lng',
                                        'doc_recebedor', 'recebedor_documento', 'checklist_bruto'],
         'hash', e.hash_sha256, 'hash_anterior', e.hash_anterior) order by e.registrado_em, e.id), '[]'::jsonb)
    from public.dfp_entregas e where e.documento_id = p_documento_id $$;

-- 2. Regra prévia (para o PDF do ato) e situação da entrega ---------------------------------------------------------------
drop function if exists public.dfp_ciencia_regra_previa(text, text, boolean);
create or replace function public.dfp_ciencia_regra_previa(p_tipo text, p_cnpj text, p_informativa boolean default false, p_natureza text default null) returns jsonb
language plpgsql volatile security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_ver text; v_tipo text := upper(trim(coalesce(p_tipo, '')));
        v_nat text := coalesce(app.natureza_documento(p_cnpj), case when upper(coalesce(p_natureza, '')) in ('PF', 'PJ') then upper(p_natureza) end, 'PF');
begin
  if v_tipo not in ('TERMO DE ORIENTAÇÃO', 'NOTIFICAÇÃO', 'INTIMAÇÃO', 'AUTO DE INFRAÇÃO') then raise exception 'DFP: tipo de documento inválido' using errcode = '22023'; end if;
  v_ver := app.ciencia_versao_atual(v_me.tenant_id);
  return app.ciencia_regra(v_me.tenant_id, v_ver, v_tipo, v_nat, coalesce(p_informativa, false))
      || jsonb_build_object('ato_ok', app.ato_nivel_ok(v_me.tenant_id), 'demonstracao', app.demonstracao(v_me.tenant_id),
                            'transicao', app.em_transicao(v_me.tenant_id), 'declaracao_via', app.declaracao('VIA_V1'),
                            'privacidade', app.declaracao('PRIVACIDADE_V1'));
end $$;

create or replace function public.dfp_ciencia_declaracoes_vigentes() returns jsonb
language sql stable security definer set search_path = ''
as $$ select coalesce(jsonb_object_agg(d.versao, jsonb_build_object('texto', d.texto, 'sha256', d.sha256, 'finalidade', d.finalidade)), '{}'::jsonb)
    from public.dfp_ciencia_declaracoes d $$;

create or replace function public.dfp_entrega_situacao(p_documento_id text) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; c public.dfp_ciencias; v_pend text[] := '{}'; v_comp public.dfp_ciencia_comprovantes;
begin
  select * into v from public.dfp_documentos d where d.id = p_documento_id and d.tenant_id = v_me.tenant_id;
  if v.id is null then raise exception 'DFP: documento não encontrado'; end if;
  if v.fiscal_id is distinct from v_me.id and v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: sem permissão' using errcode = '42501'; end if;
  select * into c from public.dfp_ciencias x where x.id = v.ciencia_registro_id;
  select * into v_comp from public.dfp_ciencia_comprovantes x where x.ciencia_id = v.ciencia_registro_id;
  if c.nivel = 'M2' and not exists (select 1 from public.dfp_entregas e where e.documento_id = v.id and e.evento = 'VIA_ARQUIVADA'
                                     and e.registrado_em > c.registrado_em) then v_pend := v_pend || 'VIA_ARQUIVO'::text; end if;
  if v.ciencia_em is not null and v.entrega_situacao <> 'CIENTE' then v_pend := v_pend || 'CIENCIA_A_RENOVAR'::text; end if;
  return jsonb_build_object('id', v.id, 'numero', v.numero_doc, 'codigo', v.codigo_verificacao, 'tipo', v.tipo, 'status_doc', v.status_doc, 'assinatura_meio', v.assinatura_meio,
    'assinatura_assinante', v.assinatura_assinante, 'entrega_situacao', v.entrega_situacao, 'ciencia_em', v.ciencia_em, 'ciencia_meio', v.ciencia_meio,
    'ciencia_vigente', app.ciencia_vigente(v), 'nivel', v.ciencia_nivel, 'prazo_inicio', v.prazo_inicio,
    'prazo_dias', v.prazo_dias, 'prazo_vencimento', v.prazo_vencimento, 'sei_solicitado_em', v.sei_solicitado_em,
    'natureza', coalesce(v.sujeito_natureza, app.natureza_documento(v.cnpj)), 'razao', v.razao_social, 'endereco', v.endereco,
    'demonstracao', app.demonstracao(v.tenant_id),
    'sei_ativo', coalesce((select (t.settings->'sei'->>'ativo')::boolean from public.tenants t where t.slug = v.tenant_id), false),
    'config', app.cfg_ciencia(v.tenant_id), 'regra', app.regra_do_documento(v), 'disponibilidade', app.ciencia_disponibilidade(v),
    'ciencia', case when c.id is not null then jsonb_build_object('id', c.id, 'meio', c.meio, 'nivel', c.nivel, 'nivel_minimo', c.nivel_minimo,
        'qualidade', c.qualidade, 'recebedor', c.recebedor_nome, 'doc_mascarado', c.recebedor_doc_mascarado, 'ocorrida_ts', c.ocorrida_ts,
        'prazo_inicio', c.prazo_inicio, 'renovacao', c.renovacao, 'hash', c.hash_sha256, 'declaracao_versao', c.declaracao_versao,
        'assinatura', c.detalhes->>'assinatura') end,
    'comprovante_disponivel', v_comp.ciencia_id is not null, 'comprovante_sha256', v_comp.sha256,
    'canais', coalesce((select jsonb_agg(jsonb_build_object('canal', k.canal, 'nivel_exigido', k.nivel_exigido, 'criado_em', k.criado_em,
        'expira_em', k.expira_em, 'confirmar_ate', k.confirmar_ate, 'usado_em', k.usado_em, 'pdf_acessado_em', k.pdf_acessado_em,
        'bloqueado', k.bloqueado_em is not null, 'compartilhado', k.canal_compartilhado) order by k.criado_em)
        from public.dfp_ciencia_tokens k where k.documento_id = v.id and k.canal <> 'TEOR'), '[]'::jsonb),
    'pendencias', to_jsonb(v_pend), 'eventos', app.eventos_sem_pii(v.id));
end $$;

create or replace function public.dfp_entregas_pendentes() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor();
begin
  return coalesce((select jsonb_agg(x order by x->>'emitido_em') from (
    select jsonb_build_object('id', d.id, 'numero', d.numero_doc, 'tipo', d.tipo, 'razao', d.razao_social,
      'emitido_em', (d.emitido_em at time zone app.fuso(d.tenant_id))::date, 'situacao', d.entrega_situacao, 'assinatura_meio', d.assinatura_meio,
      'natureza', coalesce(d.sujeito_natureza, app.natureza_documento(d.cnpj)), 'nivel_minimo', app.regra_do_documento(d)->>'minimo',
      'edital_autorizado', exists (select 1 from public.dfp_entregas e where e.documento_id = d.id and e.evento = 'EDITAL_AUTORIZADO'),
      'pendencia', case when d.ciencia_em is not null and d.entrega_situacao <> 'CIENTE' then 'CIENCIA_A_RENOVAR'
                        when d.ciencia_em is not null then 'VIA_ARQUIVO' else 'ENTREGA' end) as x
      from public.dfp_documentos d
     where d.tenant_id = v_me.tenant_id and d.status_doc not in ('CANCELADO', 'RETIFICADO', 'RASCUNHO')
       and d.tipo in ('NOTIFICAÇÃO', 'INTIMAÇÃO', 'AUTO DE INFRAÇÃO', 'TERMO DE ORIENTAÇÃO')
       and (v_me.role <> 'fiscal' or d.fiscal_id = v_me.id)
       and (d.ciencia_em is null or d.entrega_situacao <> 'CIENTE'
            or (d.ciencia_nivel = 'M2' and not exists (select 1 from public.dfp_entregas e where e.documento_id = d.id and e.evento = 'VIA_ARQUIVADA'
                  and e.registrado_em > (select c.registrado_em from public.dfp_ciencias c where c.id = d.ciencia_registro_id))))
     order by d.emitido_em limit 500) q), '[]'::jsonb);
end $$;

-- 3. ENTREGA PESSOAL -------------------------------------------------------------------------------------------------------
create or replace function public.dfp_entrega_presencial(p_documento_id text, p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_cfg jsonb; v_regra jsonb; v_disp jsonb;
        v_forma text := upper(coalesce(p->>'forma', '')); v_det jsonb; v_ent uuid; v_token text; v_min integer; v_nivel text;
        v_recibo timestamptz; v_teor text; v_chk jsonb; v_k text; v_res jsonb; v_ok boolean;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  v := app.doc_para_entrega(p_documento_id, v_me);
  v_cfg := app.cfg_ciencia(v_me.tenant_id);
  v_regra := app.regra_do_documento(v);
  v_disp := app.ciencia_disponibilidade(v);
  v_ok := (v_disp->>'ato_ok')::boolean;
  if v_forma not in ('CONFIRMACAO_CELULAR', 'GOVBR_ICP', 'VIA_ASSINADA') then raise exception 'DFP: escolha como o recebedor assina a ciência' using errcode = '22023'; end if;
  if not ((v_regra->'meios') ? 'PESSOAL') then raise exception 'DFP: entrega pessoal não prevista no Código de Posturas do município' using errcode = '22023'; end if;
  if v_forma = 'CONFIRMACAO_CELULAR' and v_regra->>'minimo' <> 'S1' then
    raise exception 'DFP: nível abaixo do mínimo deste ato (exigido %: %)', v_regra->>'minimo',
      case v_regra->>'minimo' when 'Q3' then 'assinatura qualificada ICP-Brasil' else 'via assinada à mão, gov.br ou ICP-Brasil' end using errcode = '22023';
  end if;
  if v_forma = 'CONFIRMACAO_CELULAR' and not v_ok then
    raise exception 'DFP: S1 e gov.br indisponíveis — falta o decreto do nível mínimo (Lei 14.063/2020, art. 5º). Use via assinada, ICP-Brasil ou AR' using errcode = '22023';
  end if;
  if v_forma = 'VIA_ASSINADA' and v_regra->>'minimo' = 'Q3' then
    raise exception 'DFP: este ato exige assinatura qualificada ICP-Brasil do recebedor (nível Q3)' using errcode = '22023';
  end if;
  v_det := app.validar_recebedor(v, v_regra, p, v_forma);

  if v_forma = 'VIA_ASSINADA' then
    select jsonb_object_agg(x.k, case when jsonb_typeof(p->'checklist'->x.k) = 'boolean' then (p->'checklist'->>x.k)::boolean else false end)
      into v_chk from unnest(array['numero_codigo', 'data_hora', 'nome_legivel', 'documento', 'qualidade', 'declaracao', 'assinatura']) as x(k);
    foreach v_k in array array['numero_codigo', 'data_hora', 'nome_legivel', 'documento', 'qualidade', 'declaracao', 'assinatura'] loop
      if not (v_chk->>v_k)::boolean then
        raise exception 'DFP: confira todos os itens da via assinada antes de registrar (falta: %)', replace(v_k, '_', ' ') using errcode = '22023';
      end if;
    end loop;
    v_teor := upper(coalesce(p->>'teor', ''));
    if v_teor not in ('VIA_IMPRESSA', 'QR_DOWNLOAD') then raise exception 'DFP: informe como o recebedor recebeu o inteiro teor (via impressa ou QR)' using errcode = '22023'; end if;
    if v_teor = 'QR_DOWNLOAD' and not exists (select 1 from public.dfp_ciencia_tokens k where k.documento_id = v.id and k.canal = 'TEOR'
                                                 and k.pdf_acessado_em > now() - interval '6 hours') then
      raise exception 'DFP: o recebedor ainda não baixou o documento pelo QR — aguarde o acesso ou entregue a via impressa' using errcode = '22023';
    end if;
    v_recibo := case when coalesce(p->>'recibo_em', '') ~ '^\d{4}-\d{2}-\d{2}' then (p->>'recibo_em')::timestamptz else now() end;
    if v_recibo > now() + interval '5 minutes' or v_recibo < now() - interval '72 hours' or v_recibo < v.emitido_em - interval '5 minutes' then
      raise exception 'DFP: data e hora do recibo fora do limite (entre a emissão e as últimas 72 h) — se passou do prazo, entregue de novo ou use AR' using errcode = '22023';
    end if;
    if v_recibo < now() - interval '24 hours' and length(trim(coalesce(p->>'recibo_justificativa', ''))) < 15 then
      raise exception 'DFP: recibo com mais de 24 h: justifique o registro tardio (mínimo 15 caracteres)' using errcode = '22023';
    end if;
    if not app.arquivo_ciencia_ok(v_me.tenant_id, p->>'via_path', p->>'via_sha256', auth.uid()::text, v.id) then
      raise exception 'DFP: anexe a foto/digitalização da via assinada pelo recebedor' using errcode = '22023';
    end if;
    v_det := v_det || jsonb_build_object('forma', v_forma, 'teor', v_teor, 'recibo_em', v_recibo, 'checklist', v_chk,
      'recibo_justificativa', nullif(left(trim(coalesce(p->>'recibo_justificativa', '')), 300), ''),
      'via_path', p->>'via_path', 'via_sha256', p->>'via_sha256', 'arquivo_lote', nullif(left(coalesce(p->>'arquivo_lote', ''), 60), ''));
    v_ent := app.registrar_entrega(v, 'PRESENCIAL', 'RECEBEDOR_IDENTIFICADO', v_det, v_me.id);
    perform app.registrar_provas(v, v_ent, v_det->'provas', coalesce(nullif(v_det->>'cpf', ''), v_det->>'doc_numero'), v_me.id);
    v_res := app.registrar_ciencia(v, 'PRESENCIAL', (v_recibo at time zone app.fuso(v.tenant_id))::date, v_recibo, 'M2', v_det->>'qualidade',
      jsonb_build_object('entrega_id', v_ent, 'assinatura', 'MANUSCRITA_EM_VIA_IMPRESSA', 'recebedor', v_det->>'nome',
        'doc_hmac', app.doc_hmac(v.tenant_id, coalesce(nullif(v_det->>'cpf', ''), v_det->>'doc_numero')),
        'doc_mascarado', case when v_det->>'doc_tipo' = 'CPF' then app.cpf_mascarado(v_det->>'cpf') else '***' || right(v_det->>'doc_numero', 3) end,
        'qualidade', v_det->>'qualidade', 'cargo', v_det->>'cargo', 'via_sha256', p->>'via_sha256', 'teor', v_teor,
        'declaracao_versao', 'VIA_V1'), v_me.id);
    return v_res || jsonb_build_object('situacao', 'CIENTE', 'pendencias', case when coalesce(p->>'arquivo_lote', '') = '' then '["VIA_ARQUIVO"]'::jsonb else '[]'::jsonb end);
  end if;

  -- S1 (QR no celular do recebedor) ou gov.br/ICP (Termo de Ciência assinado)
  v_nivel := case when v_forma = 'CONFIRMACAO_CELULAR' then 'S1' else app.nivel_eletronico(v_regra, v_ok, 'GOVBR') end;
  v_ent := app.registrar_entrega(v, 'PRESENCIAL', 'RECEBEDOR_IDENTIFICADO', v_det || jsonb_build_object('forma', v_forma, 'nivel_exigido', v_nivel), v_me.id);
  perform app.registrar_provas(v, v_ent, v_det->'provas', v_det->>'cpf', v_me.id);
  v_token := app.novo_token_ciencia();
  v_min := case when v_forma = 'GOVBR_ICP' then 60 * app.cfg_int(v_cfg, 'govbr_prazo_horas', 24, 1, 72)
                else app.cfg_int(v_cfg, 'confirmacao_presencial_minutos', 30, 5, 240) end;
  insert into public.dfp_ciencia_tokens (token_sha256, tenant_id, documento_id, entrega_id, canal, expira_em, nivel_exigido, natureza, cpf_hmac,
         fiscal_dispositivo_sha256, fiscal_ip, fiscal_ua, identificacao)
  values (app.sha256_texto(v_token), v.tenant_id, v.id, v_ent, case when v_forma = 'GOVBR_ICP' then 'PRESENCIAL_GOVBR' else 'PRESENCIAL' end,
          now() + make_interval(mins => v_min), v_nivel, v_regra->>'natureza', app.doc_hmac(v.tenant_id, v_det->>'cpf'),
          case when coalesce(p->>'dispositivo_id', '') <> '' then app.sha256_texto(p->>'dispositivo_id') end,
          app.req_ip(), left(app.req_header('user-agent'), 300),
          jsonb_build_object('nome', v_det->>'nome', 'qualidade', v_det->>'qualidade', 'cargo', v_det->>'cargo',
                             'doc_mascarado', app.cpf_mascarado(v_det->>'cpf'), 'maior_idade', true));
  return jsonb_build_object('situacao', 'AGUARDANDO_CONFIRMACAO', 'token', v_token, 'forma', v_forma, 'nivel_exigido', v_nivel,
                            'expira_minutos', v_min, 'somente_icp', v_nivel = 'Q3');
end $$;

-- QR com o inteiro teor (para a via física sem impressora): o recebedor baixa o PDF no celular dele
create or replace function public.dfp_entrega_teor_qr(p_documento_id text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_ent uuid; v_token text;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  v := app.doc_para_entrega(p_documento_id, v_me);
  v_ent := app.registrar_entrega(v, 'PRESENCIAL', 'TEOR_DISPONIBILIZADO', jsonb_build_object('canal', 'QR'), v_me.id);
  v_token := app.novo_token_ciencia();
  insert into public.dfp_ciencia_tokens (token_sha256, tenant_id, documento_id, entrega_id, canal, expira_em, nivel_exigido, natureza)
  values (app.sha256_texto(v_token), v.tenant_id, v.id, v_ent, 'TEOR', now() + interval '30 minutes', null, coalesce(v.sujeito_natureza, app.natureza_documento(v.cnpj)));
  return jsonb_build_object('token', v_token, 'expira_minutos', 30);
end $$;

-- depois de tentativa ou diligência: se os pressupostos do edital ficaram completos, o ato vai para "edital a autorizar" (chefia)
create or replace function app.apos_diligencia(p_documento_id text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v public.dfp_documentos; v_ed jsonb;
begin
  select * into v from public.dfp_documentos d where d.id = p_documento_id;
  v_ed := app.edital_pressupostos(v);
  if (v_ed->>'ok')::boolean and v.entrega_situacao in ('PRONTO_PARA_ENTREGA', 'PESQUISA_ENDERECO') then
    update public.dfp_documentos set entrega_situacao = 'AGUARDANDO_EDITAL' where id = v.id;
    perform app.notificar_chefia(v.tenant_id, 'EDITAL_PENDENTE', v.id, 'Edital a autorizar: ' || v.numero_doc,
      'Pressupostos do edital atendidos (' || coalesce(v_ed->>'base', '') || '). Autorize e publique.');
  elsif not (v_ed->>'ok')::boolean and v.entrega_situacao = 'AGUARDANDO_EDITAL'
        and not exists (select 1 from public.dfp_entregas e where e.documento_id = v.id and e.evento = 'RECUSA_REGISTRADA' and e.detalhes->>'meio_subsidiario' = 'EDITAL') then
    update public.dfp_documentos set entrega_situacao = 'PRONTO_PARA_ENTREGA' where id = v.id;
  end if;
  return jsonb_build_object('situacao', (select d.entrega_situacao from public.dfp_documentos d where d.id = v.id), 'edital', v_ed);
end $$;

-- tentativa pessoal frustrada (ninguém atendeu / estabelecimento fechado): com foto e localização
create or replace function public.dfp_entrega_tentativa(p_documento_id text, p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_geo jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  v := app.doc_para_entrega(p_documento_id, v_me);
  if length(trim(coalesce(p->>'descricao', ''))) < 15 then raise exception 'DFP: descreva a tentativa (quem foi procurado, o que encontrou) — mínimo 15 caracteres' using errcode = '22023'; end if;
  if not app.arquivo_ciencia_ok(v_me.tenant_id, p->>'foto_path', p->>'foto_sha256', auth.uid()::text, v.id) then
    raise exception 'DFP: anexe a foto do local (fachada/porta) da tentativa' using errcode = '22023';
  end if;
  if (p->>'lat') ~ '^-?\d+(\.\d+)?$' and (p->>'lng') ~ '^-?\d+(\.\d+)?$' then
    v_geo := jsonb_build_object('lat', (p->>'lat')::numeric, 'lng', (p->>'lng')::numeric,
                                'precisao', case when (p->>'precisao') ~ '^\d+(\.\d+)?$' then round((p->>'precisao')::numeric) end);
  elsif length(trim(coalesce(p->>'geo_justificativa', ''))) < 15 then
    raise exception 'DFP: sem a localização do aparelho, justifique (mínimo 15 caracteres)' using errcode = '22023';
  end if;
  perform app.registrar_entrega(v, 'PRESENCIAL', 'TENTATIVA_FRUSTRADA', jsonb_strip_nulls(jsonb_build_object('descricao', left(trim(p->>'descricao'), 600),
    'endereco', left(coalesce(nullif(p->>'endereco', ''), v.endereco), 300), 'foto_path', p->>'foto_path', 'foto_sha256', p->>'foto_sha256',
    'geo', v_geo, 'geo_justificativa', nullif(left(trim(coalesce(p->>'geo_justificativa', '')), 300), ''), 'em', now())), v_me.id);
  return app.apos_diligencia(v.id);
end $$;

-- diligência cadastral (endereço incerto): consulta a cadastro, CNPJ, concessionária ou vizinhança
create or replace function public.dfp_entrega_diligencia(p_documento_id text, p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_tipo text := upper(coalesce(p->>'tipo', ''));
        v_novo text := trim(coalesce(p->>'novo_endereco', '')); v_loc text := upper(coalesce(p->>'endereco_localizado', ''));
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  v := app.doc_para_entrega(p_documento_id, v_me);
  if v_tipo not in ('CADASTRO_MOBILIARIO', 'CADASTRO_IMOBILIARIO', 'CNPJ_RECEITA', 'CONCESSIONARIA', 'VIZINHANCA', 'OUTRA') then
    raise exception 'DFP: tipo de diligência inválido' using errcode = '22023';
  end if;
  if length(trim(coalesce(p->>'fonte', ''))) < 3 or length(trim(coalesce(p->>'resultado', ''))) < 10 then
    raise exception 'DFP: informe a fonte consultada e o resultado da diligência (mínimo 10 caracteres)' using errcode = '22023';
  end if;
  if v_loc not in ('SIM', 'NAO') then raise exception 'DFP: informe se a diligência localizou o endereço do sujeito (sim ou não)' using errcode = '22023'; end if;
  if v_loc = 'SIM' and length(v_novo) < 8 then raise exception 'DFP: informe o endereço localizado (ainda que seja o mesmo do ato)' using errcode = '22023'; end if;
  if v_loc = 'NAO' then v_novo := ''; end if;
  if coalesce(p->>'arquivo_path', '') <> '' and not app.arquivo_ciencia_ok(v_me.tenant_id, p->>'arquivo_path', p->>'arquivo_sha256', auth.uid()::text, v.id) then
    raise exception 'DFP: arquivo da diligência não encontrado' using errcode = '22023';
  end if;
  perform app.registrar_entrega(v, 'DILIGENCIA', 'DILIGENCIA_CADASTRAL', jsonb_strip_nulls(jsonb_build_object('tipo', v_tipo, 'endereco_localizado', v_loc,
    'fonte', left(trim(p->>'fonte'), 200), 'resultado', left(trim(p->>'resultado'), 600), 'novo_endereco', nullif(left(v_novo, 300), ''),
    'arquivo_path', nullif(p->>'arquivo_path', ''), 'arquivo_sha256', nullif(p->>'arquivo_sha256', ''))), v_me.id);
  if v_loc = 'SIM' then
    update public.dfp_documentos set entrega_situacao = 'PRONTO_PARA_ENTREGA' where id = v.id and entrega_situacao in ('PESQUISA_ENDERECO', 'AGUARDANDO_AR', 'AGUARDANDO_EDITAL');
  end if;
  return app.apos_diligencia(v.id);
end $$;

-- 4. RECUSA: não é ciência ------------------------------------------------------------------------------------------------
drop function if exists public.dfp_entrega_recusa(text, text, text);
create or replace function public.dfp_entrega_recusa(p_documento_id text, p_subsidiario text, p_circunstancias text, p_tipo text default 'RECEBER') returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_sub text := upper(coalesce(p_subsidiario, ''));
        v_tipo text := upper(coalesce(nullif(p_tipo, ''), 'RECEBER')); v_regra jsonb; v_sit text;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  v := app.doc_para_entrega(p_documento_id, v_me);
  v_regra := app.regra_do_documento(v);
  if v_tipo not in ('RECEBER', 'INFORMAR_CPF', 'ASSINAR') then raise exception 'DFP: tipo de recusa inválido' using errcode = '22023'; end if;
  if v_sub not in ('AR', 'ELETRONICO', 'EDITAL') then
    raise exception 'DFP: com a recusa, escolha como o documento seguirá: AR (Correios), meio eletrônico com confirmação ou edital (se a lei local autorizar)' using errcode = '22023';
  end if;
  if length(trim(coalesce(p_circunstancias, ''))) < 15 then
    raise exception 'DFP: descreva as circunstâncias da recusa (quem recusou, como se identificou, hora) — mínimo 15 caracteres' using errcode = '22023';
  end if;
  if v_sub = 'EDITAL' and not coalesce((v_regra->>'edital_pos_recusa')::boolean, false) then
    raise exception 'DFP: depois da recusa, o edital só cabe frustrado também o AR (Súmula 414 do STJ, por analogia) — envie por AR' using errcode = '22023';
  end if;
  if v_sub = 'ELETRONICO' and not ((v_regra->'meios') ? 'ELETRONICO_CONFIRMADO') then
    raise exception 'DFP: meio eletrônico não previsto no Código de Posturas do município' using errcode = '22023';
  end if;
  perform app.registrar_entrega(v, 'RECUSA', 'RECUSA_REGISTRADA',
    jsonb_build_object('circunstancias', left(trim(p_circunstancias), 600), 'tipo_recusa', v_tipo, 'meio_subsidiario', v_sub), v_me.id);
  v_sit := case v_sub when 'AR' then 'AGUARDANDO_AR' when 'EDITAL' then 'AGUARDANDO_EDITAL' else 'PRONTO_PARA_ENTREGA' end;
  update public.dfp_documentos set entrega_situacao = v_sit where id = v.id;
  if v_sub = 'EDITAL' then
    perform app.notificar_chefia(v.tenant_id, 'EDITAL_PENDENTE', v.id, 'Edital a autorizar: ' || v.numero_doc,
      'Recusa registrada no ' || v.tipo || ' ' || v.numero_doc || '. A lei local autoriza o edital: autorize e publique.');
  end if;
  return jsonb_build_object('situacao', v_sit);
end $$;

-- 5. AR (Correios) ----------------------------------------------------------------------------------------------------------
create or replace function public.dfp_entrega_ar(p_documento_id text, p_evento text, p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_ev text := upper(coalesce(p_evento, ''));
        v_hoje date; v_post public.dfp_entregas; v_data date; v_data_ar date; v_data_rast date; v_ent uuid; v_regra jsonb; v_serv text;
        v_motivo text; v_sit text; v_titular boolean; v_ed jsonb; v_cfg_orig text; v_dono text := auth.uid()::text; v_pf boolean; v_cpf_ato text;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  v := app.doc_para_entrega(p_documento_id, v_me);
  v_regra := app.regra_do_documento(v);
  v_hoje := app.hoje(v_me.tenant_id);
  if not ((v_regra->'meios') ? 'AR') then raise exception 'DFP: AR não previsto no Código de Posturas do município' using errcode = '22023'; end if;
  select * into v_post from public.dfp_entregas e where e.documento_id = v.id and e.meio = 'AR' and e.evento = 'POSTADO' order by e.registrado_em desc limit 1;
  if v_ev = 'POSTADO' then
    v_data := app.data_valida(p->>'data_postagem');
    v_serv := upper(coalesce(nullif(p->>'servico', ''), 'AR'));
    v_cfg_orig := upper(coalesce(p->>'endereco_origem', ''));
    if coalesce(p->>'codigo_ar', '') !~ '^[A-Z]{2}\d{9}[A-Z]{2}$' then raise exception 'DFP: código do AR inválido (ex.: AB123456789BR)' using errcode = '22023'; end if;
    if v_data is null or v_data > v_hoje or v_data < (v.emitido_em at time zone app.fuso(v.tenant_id))::date then raise exception 'DFP: data da postagem inválida' using errcode = '22023'; end if;
    if v_serv not in ('AR', 'AR_MAO_PROPRIA') then raise exception 'DFP: serviço do AR inválido (AR ou AR Mão Própria)' using errcode = '22023'; end if;
    if coalesce((v_regra->>'ar_mao_propria')::boolean, false) and v_serv <> 'AR_MAO_PROPRIA' then
      raise exception 'DFP: neste ato de pessoa física o AR deve ser com Mão Própria (entregue só ao destinatário)' using errcode = '22023';
    end if;
    if v_cfg_orig not in ('ATO', 'CADASTRO_MOBILIARIO', 'CADASTRO_IMOBILIARIO', 'CNPJ_RECEITA', 'INFORMADO_PELO_SUJEITO', 'DILIGENCIA') then
      raise exception 'DFP: informe a origem do endereço do AR (do próprio ato, cadastro, CNPJ, informado pelo sujeito ou diligência)' using errcode = '22023';
    end if;
    if coalesce(p->>'comprovante_postagem_path', '') <> '' and not app.arquivo_ciencia_ok(v_me.tenant_id, p->>'comprovante_postagem_path', p->>'comprovante_postagem_sha256', v_dono, v.id) then
      raise exception 'DFP: comprovante de postagem não encontrado' using errcode = '22023';
    end if;
    perform app.registrar_entrega(v, 'AR', 'POSTADO', jsonb_strip_nulls(jsonb_build_object('codigo_ar', p->>'codigo_ar', 'data_postagem', v_data,
      'servico', v_serv, 'endereco', left(coalesce(nullif(p->>'endereco', ''), v.endereco), 300), 'endereco_origem', v_cfg_orig,
      'comprovante_postagem_path', nullif(p->>'comprovante_postagem_path', ''), 'comprovante_postagem_sha256', nullif(p->>'comprovante_postagem_sha256', ''))), v_me.id);
    update public.dfp_documentos set entrega_situacao = 'AGUARDANDO_AR' where id = v.id;
    return jsonb_build_object('situacao', 'AGUARDANDO_AR');
  end if;
  if v_post.id is null then raise exception 'DFP: registre antes a postagem do AR' using errcode = '22023'; end if;
  if v_ev in ('RECEBIDO', 'DEVOLVIDO') and exists (select 1 from public.dfp_entregas e where e.documento_id = v.id and e.meio = 'AR'
       and e.evento in ('RECEBIDO', 'DEVOLVIDO', 'AR_RECEBIDO_POR_TERCEIRO') and e.registrado_em > v_post.registrado_em) then
    raise exception 'DFP: este AR já teve o resultado registrado — para outro envio, registre nova postagem' using errcode = '22023';
  end if;
  v_pf := coalesce(v.sujeito_natureza, app.natureza_documento(v.cnpj), 'PF') = 'PF';
  v_cpf_ato := app.cpf_do_ato(v.cnpj);
  if v_ev = 'RECEBIDO' then
    v_data_ar := app.data_valida(p->>'data_ar');
    v_data_rast := app.data_valida(p->>'data_rastreamento');
    if v_data_ar is null and v_data_rast is null then
      raise exception 'DFP: informe a data escrita no AR e/ou a data do rastreamento (sem data não se presume a entrega)' using errcode = '22023';
    end if;
    v_data := greatest(v_data_ar, v_data_rast);
    if v_data > v_hoje or v_data < (v_post.detalhes->>'data_postagem')::date
       or least(coalesce(v_data_ar, v_data), coalesce(v_data_rast, v_data)) < (v_post.detalhes->>'data_postagem')::date then
      raise exception 'DFP: datas do AR inválidas (entre a postagem e hoje)' using errcode = '22023';
    end if;
    if length(trim(coalesce(p->>'recebedor', ''))) < 3 then raise exception 'DFP: informe o nome de quem assinou o AR' using errcode = '22023'; end if;
    if p->>'eh_titular' is null then raise exception 'DFP: informe se quem assinou o AR é o próprio destinatário' using errcode = '22023'; end if;
    -- pessoa física: "titular" só se o nome de quem assinou for o do titular (e o documento, se informado, for o CPF do ato)
    v_titular := v_pf and (p->>'eh_titular')::boolean;
    if v_titular and (not app.nomes_conferem(p->>'recebedor', v.razao_social)
                      or (v_cpf_ato is not null and coalesce(p->>'recebedor_documento', '') <> '' and app.so_digitos(p->>'recebedor_documento') <> v_cpf_ato)) then
      raise exception 'DFP: o nome (ou documento) de quem assinou o AR não é o do destinatário — marque que não é o titular' using errcode = '22023';
    end if;
    if not app.arquivo_ciencia_ok(v_me.tenant_id, p->>'comprovante_path', p->>'comprovante_sha256', v_dono, v.id) then
      raise exception 'DFP: anexe a imagem do AR assinado (frente)' using errcode = '22023';
    end if;
    if coalesce(p->>'verso_path', '') <> '' and not app.arquivo_ciencia_ok(v_me.tenant_id, p->>'verso_path', p->>'verso_sha256', v_dono, v.id) then
      raise exception 'DFP: imagem do verso do AR não encontrada' using errcode = '22023';
    end if;
    if coalesce(p->>'rastreamento_path', '') <> '' and not app.arquivo_ciencia_ok(v_me.tenant_id, p->>'rastreamento_path', p->>'rastreamento_sha256', v_dono, v.id) then
      raise exception 'DFP: imagem do rastreamento não encontrada' using errcode = '22023';
    end if;
    if coalesce((v_regra->>'ar_mao_propria')::boolean, false) and not v_titular then
      perform app.registrar_entrega(v, 'AR', 'AR_RECEBIDO_POR_TERCEIRO', jsonb_strip_nulls(jsonb_build_object('codigo_ar', v_post.detalhes->>'codigo_ar',
        'data_ar', v_data_ar, 'data_rastreamento', v_data_rast, 'recebedor', left(trim(p->>'recebedor'), 160),
        'comprovante_path', p->>'comprovante_path', 'comprovante_sha256', p->>'comprovante_sha256',
        'explicacao', 'AR com Mão Própria recebido por terceiro: não gera ciência')), v_me.id);
      update public.dfp_documentos set entrega_situacao = 'PRONTO_PARA_ENTREGA' where id = v.id;
      return jsonb_build_object('situacao', 'PRONTO_PARA_ENTREGA', 'ciencia', false,
        'motivo', 'AR com Mão Própria recebido por terceiro não gera ciência: faça nova entrega pessoal ou novo AR');
    end if;
    v_ent := app.registrar_entrega(v, 'AR', 'RECEBIDO', jsonb_strip_nulls(jsonb_build_object('codigo_ar', v_post.detalhes->>'codigo_ar',
      'servico', v_post.detalhes->>'servico', 'data_ar', v_data_ar, 'data_rastreamento', v_data_rast, 'data_considerada', v_data,
      'recebedor', left(trim(p->>'recebedor'), 160), 'doc_numero', nullif(left(coalesce(p->>'recebedor_documento', ''), 40), ''),
      'doc_tipo', case when coalesce(p->>'recebedor_documento', '') <> '' then 'OUTRO' end,
      'eh_titular', v_titular, 'comprovante_path', p->>'comprovante_path', 'comprovante_sha256', p->>'comprovante_sha256',
      'verso_path', nullif(p->>'verso_path', ''), 'verso_sha256', nullif(p->>'verso_sha256', ''),
      'rastreamento_path', nullif(p->>'rastreamento_path', ''), 'rastreamento_sha256', nullif(p->>'rastreamento_sha256', ''))), v_me.id);
    return app.registrar_ciencia(v, 'AR', v_data, null, 'AR', case when v_titular then 'TITULAR' else 'TERCEIRO_NO_DOMICILIO' end,
      jsonb_build_object('codigo_ar', v_post.detalhes->>'codigo_ar', 'servico', v_post.detalhes->>'servico', 'recebedor', left(trim(p->>'recebedor'), 160),
        'data_ar', v_data_ar, 'data_rastreamento', v_data_rast, 'regra_data', 'vale a data mais tardia entre o AR e o rastreamento',
        'comprovante_sha256', p->>'comprovante_sha256', 'entrega_id', v_ent,
        'fundamento', case when v_titular then 'recebido pelo destinatário' else 'recebido no domicílio do destinatário (Súmula 9 do CARF, por analogia)' end),
      v_me.id) || jsonb_build_object('situacao', 'CIENTE');
  elsif v_ev = 'DEVOLVIDO' then
    v_motivo := upper(coalesce(p->>'motivo', ''));
    if v_motivo not in ('RECUSADO', 'AUSENTE', 'MUDOU_SE', 'DESCONHECIDO', 'ENDERECO_INSUFICIENTE', 'NAO_EXISTE_NUMERO', 'NAO_PROCURADO', 'FALECIDO') then
      raise exception 'DFP: motivo da devolução do AR inválido' using errcode = '22023';
    end if;
    if not app.arquivo_ciencia_ok(v_me.tenant_id, p->>'comprovante_path', p->>'comprovante_sha256', v_dono, v.id) then
      raise exception 'DFP: anexe a imagem do AR devolvido (com o motivo marcado pelos Correios)' using errcode = '22023';
    end if;
    perform app.registrar_entrega(v, 'AR', 'DEVOLVIDO', jsonb_build_object('codigo_ar', v_post.detalhes->>'codigo_ar', 'motivo', v_motivo,
      'comprovante_path', p->>'comprovante_path', 'comprovante_sha256', p->>'comprovante_sha256'), v_me.id);
    v := (select d from public.dfp_documentos d where d.id = v.id);
    v_ed := app.edital_pressupostos(v);
    v_sit := case when v_motivo = 'FALECIDO' then 'BLOQUEADO_CHEFIA'
                  when (v_ed->>'ok')::boolean then 'AGUARDANDO_EDITAL'
                  when v_motivo in ('MUDOU_SE', 'DESCONHECIDO', 'ENDERECO_INSUFICIENTE', 'NAO_EXISTE_NUMERO') then 'PESQUISA_ENDERECO'
                  else 'PRONTO_PARA_ENTREGA' end;
    update public.dfp_documentos set entrega_situacao = v_sit where id = v.id;
    if v_sit = 'BLOQUEADO_CHEFIA' then
      perform app.registrar_entrega(v, 'CHEFIA', 'BLOQUEIO_CHEFIA', jsonb_build_object('motivo', 'AR_DEVOLVIDO_FALECIDO'), 'SISTEMA');
      perform app.notificar_chefia(v.tenant_id, 'ENTREGA_BLOQUEADA', v.id, 'Decisão da chefia: ' || v.numero_doc,
        'AR devolvido com o motivo "falecido". Decida: arquivar (CF, art. 5º, XLV) ou nova entrega ao sucessor/responsável.');
    elsif v_sit = 'AGUARDANDO_EDITAL' then
      perform app.notificar_chefia(v.tenant_id, 'EDITAL_PENDENTE', v.id, 'Edital a autorizar: ' || v.numero_doc,
        'Pressupostos do edital atendidos (' || coalesce(v_ed->>'base', '') || '). Autorize e publique.');
    end if;
    return jsonb_build_object('situacao', v_sit, 'edital', v_ed,
      'proximo_passo', case v_sit when 'BLOQUEADO_CHEFIA' then 'a chefia decide o destino do documento'
                                  when 'AGUARDANDO_EDITAL' then 'a chefia autoriza e publica o edital'
                                  when 'PESQUISA_ENDERECO' then 'faça diligências de endereço (cadastros) e nova entrega ou edital'
                                  else 'tente a entrega pessoal (com foto) antes do edital' end);
  end if;
  raise exception 'DFP: evento do AR inválido' using errcode = '22023';
end $$;

-- 6. EDITAL: autorização e publicação pela chefia -----------------------------------------------------------------------
create or replace function public.dfp_entrega_edital_autorizar(p_documento_id text, p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_ed jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: o edital é autorizado pela chefia' using errcode = '42501'; end if;
  v := app.doc_para_entrega(p_documento_id, v_me);
  v_ed := app.edital_pressupostos(v);
  if not (v_ed->>'ok')::boolean then
    raise exception 'DFP: pressupostos do edital não atendidos: %', (select string_agg(x, '; ') from jsonb_array_elements_text(v_ed->'faltam') x) using errcode = '22023';
  end if;
  if length(trim(coalesce(p->>'fundamentacao', ''))) < 30 then
    raise exception 'DFP: fundamente a autorização do edital (diligências feitas e por que os demais meios falharam) — mínimo 30 caracteres' using errcode = '22023';
  end if;
  if coalesce(p->>'despacho_path', '') = '' and length(trim(coalesce(p->>'sei_protocolo', ''))) < 5 then
    raise exception 'DFP: anexe o despacho assinado que autoriza o edital ou informe o protocolo do processo no SEI' using errcode = '22023';
  end if;
  if coalesce(p->>'despacho_path', '') <> '' and not app.arquivo_ciencia_ok(v_me.tenant_id, p->>'despacho_path', p->>'despacho_sha256', auth.uid()::text, v.id) then
    raise exception 'DFP: despacho não encontrado' using errcode = '22023';
  end if;
  perform app.registrar_entrega(v, 'EDITAL', 'EDITAL_AUTORIZADO', jsonb_strip_nulls(jsonb_build_object('base', v_ed->>'base',
    'fundamentacao', left(trim(p->>'fundamentacao'), 1000), 'autorizado_por', v_me.nome, 'cargo', v_me.role,
    'sei_protocolo', nullif(left(coalesce(p->>'sei_protocolo', ''), 60), ''),
    'despacho_path', nullif(p->>'despacho_path', ''), 'despacho_sha256', nullif(p->>'despacho_sha256', ''))), v_me.id);
  update public.dfp_documentos set entrega_situacao = 'AGUARDANDO_EDITAL' where id = v.id;
  return jsonb_build_object('situacao', 'AGUARDANDO_EDITAL', 'base', v_ed->>'base');
end $$;

create or replace function public.dfp_entrega_edital(p_documento_id text, p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_pub date; v_dias integer; v_hoje date;
        v_aut public.dfp_entregas; v_ent uuid; v_regra jsonb; v_ed jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: o edital é registrado pela chefia' using errcode = '42501'; end if;
  v := app.doc_para_entrega(p_documento_id, v_me);
  v_regra := app.regra_do_documento(v);
  select * into v_aut from public.dfp_entregas e where e.documento_id = v.id and e.evento = 'EDITAL_AUTORIZADO' order by e.registrado_em desc limit 1;
  if v_aut.id is null then raise exception 'DFP: o edital precisa ser autorizado antes (pressupostos e fundamentação)' using errcode = '22023'; end if;
  -- a autorização tem de ser a última palavra: nada de novo na entrega depois dela, e os pressupostos continuam de pé
  if v.entrega_situacao <> 'AGUARDANDO_EDITAL' or exists (select 1 from public.dfp_entregas e where e.documento_id = v.id and e.registrado_em > v_aut.registrado_em
       and e.evento in ('DILIGENCIA_CADASTRAL', 'POSTADO', 'RECEBIDO', 'DEVOLVIDO', 'TENTATIVA_FRUSTRADA', 'CIENCIA_RENOVACAO_ABERTA', 'RECUSA_REGISTRADA',
                        'ENVIADO', 'RECEBEDOR_IDENTIFICADO', 'DECISAO_CHEFIA')) then
    raise exception 'DFP: houve fatos novos na entrega depois da autorização do edital — reavalie e autorize de novo' using errcode = '22023';
  end if;
  v_ed := app.edital_pressupostos(v);
  if not (v_ed->>'ok')::boolean then
    raise exception 'DFP: pressupostos do edital não atendidos: %', (select string_agg(x, '; ') from jsonb_array_elements_text(v_ed->'faltam') x) using errcode = '22023';
  end if;
  v_hoje := app.hoje(v_me.tenant_id);
  v_pub := app.data_valida(p->>'data_publicacao');
  if v_pub is null or v_pub > v_hoje or v_pub < (v_aut.registrado_em at time zone app.fuso(v.tenant_id))::date then
    raise exception 'DFP: data da publicação inválida (entre a autorização e hoje)' using errcode = '22023';
  end if;
  if length(trim(coalesce(p->>'edicao', ''))) < 1 then raise exception 'DFP: informe a edição do Diário Oficial' using errcode = '22023'; end if;
  if length(trim(coalesce(p->>'pagina', ''))) < 1 then raise exception 'DFP: informe a página do Diário Oficial' using errcode = '22023'; end if;
  if not app.arquivo_ciencia_ok(v_me.tenant_id, p->>'arquivo_path', p->>'arquivo_sha256', auth.uid()::text, v.id) then
    raise exception 'DFP: anexe a página do Diário Oficial (PDF ou imagem) com a publicação' using errcode = '22023';
  end if;
  v_dias := (v_regra->>'edital_dias')::integer;
  v_ent := app.registrar_entrega(v, 'EDITAL', 'PUBLICADO', jsonb_strip_nulls(jsonb_build_object('edicao', left(trim(p->>'edicao'), 40),
    'pagina', left(trim(p->>'pagina'), 20), 'data_publicacao', v_pub, 'url', nullif(left(coalesce(p->>'url', ''), 300), ''),
    'arquivo_path', p->>'arquivo_path', 'arquivo_sha256', p->>'arquivo_sha256', 'fundamento', v_aut.detalhes->>'base',
    'autorizacao_hash', v_aut.hash_sha256, 'dias_presuncao', v_dias)), v_me.id);
  return app.registrar_ciencia(v, 'DIARIO_OFICIAL', v_pub + v_dias, null, 'EDITAL', 'NAO_SE_APLICA',
    jsonb_build_object('edicao', left(trim(p->>'edicao'), 40), 'pagina', left(trim(p->>'pagina'), 20), 'data_publicacao', v_pub,
      'dias_presuncao', v_dias, 'fundamento', v_aut.detalhes->>'base', 'entrega_id', v_ent, 'arquivo_sha256', p->>'arquivo_sha256',
      'regra_data', format('publicação em %s + %s dias', to_char(v_pub, 'DD/MM/YYYY'), v_dias)), v_me.id) || jsonb_build_object('situacao', 'CIENTE');
end $$;

-- 7. WhatsApp e e-mail: o envio NUNCA é ciência; vale a confirmação identificada ---------------------------------------------
drop function if exists public.dfp_entrega_whatsapp(text, text, boolean);
create or replace function public.dfp_entrega_whatsapp(p_documento_id text, p_telefone text, p_origem jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_tel text := app.so_digitos(p_telefone);
        v_ent uuid; v_token text; v_cfg jsonb; v_regra jsonb; v_nivel text; v_hmac text; v_comp boolean; v_ate date;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  v := app.doc_para_entrega(p_documento_id, v_me);
  v_regra := app.regra_do_documento(v);
  if not ((v_regra->'meios') ? 'ELETRONICO_CONFIRMADO') then raise exception 'DFP: meio eletrônico não previsto no Código de Posturas do município' using errcode = '22023'; end if;
  if length(v_tel) not between 10 and 13 then raise exception 'DFP: número de WhatsApp inválido' using errcode = '22023'; end if;
  if not app.origem_canal_valida(p_origem) then
    raise exception 'DFP: informe a origem do número (informado pelo sujeito, cadastro mobiliário, CNPJ/Receita, termo de adesão ou petição) e a referência' using errcode = '22023';
  end if;
  v_cfg := app.cfg_ciencia(v_me.tenant_id);
  v_nivel := app.nivel_eletronico(v_regra, app.ato_nivel_ok(v.tenant_id), 'WHATSAPP');
  v_hmac := app.doc_hmac(v.tenant_id, 'tel:' || right(v_tel, 11));
  v_comp := exists (select 1 from public.dfp_ciencia_tokens k join public.dfp_documentos o on o.id = k.documento_id
                     where k.canal_hmac = v_hmac and upper(regexp_replace(coalesce(o.cnpj, ''), '[^0-9A-Za-z]', '', 'g'))
                           is distinct from upper(regexp_replace(coalesce(v.cnpj, ''), '[^0-9A-Za-z]', '', 'g')));
  v_ate := app.mais_dias_uteis(v.tenant_id, app.hoje(v.tenant_id), app.cfg_int(v_cfg, 'eletronico_prazo_confirmacao_dias_uteis', 5, 3, 10));
  v_ent := app.registrar_entrega(v, 'WHATSAPP', 'ENVIADO', jsonb_build_object('telefone', v_tel, 'telefone_final', right(v_tel, 4),
    'origem', app.origem_canal_normalizada(p_origem), 'nivel_exigido', v_nivel, 'compartilhado', v_comp, 'confirmar_ate', v_ate,
    'aviso', 'o envio não é ciência: vale a confirmação identificada com assinatura gov.br ou ICP-Brasil'), v_me.id);
  v_token := app.novo_token_ciencia();
  insert into public.dfp_ciencia_tokens (token_sha256, tenant_id, documento_id, entrega_id, canal, expira_em, nivel_exigido, natureza,
         confirmar_ate, origem_canal, canal_hmac, canal_compartilhado)
  values (app.sha256_texto(v_token), v.tenant_id, v.id, v_ent, 'WHATSAPP',
          now() + make_interval(days => app.cfg_int(v_cfg, 'eletronico_link_validade_dias', 30, 5, 90)), v_nivel,
          coalesce(v.sujeito_natureza, app.natureza_documento(v.cnpj)), (v_ate + 1)::timestamp at time zone app.fuso(v.tenant_id),
          app.origem_canal_normalizada(p_origem), v_hmac, v_comp);
  insert into public.dfp_comunicacoes (tenant_id, documento_id, numero_doc, canal, destinatario, status, servidor_id, detalhes)
  values (v.tenant_id, v.id, v.numero_doc, 'WHATSAPP_COMPARTILHAMENTO', '***' || right(v_tel, 4), 'COMPARTILHADO_PELO_FISCAL', v_me.id,
          jsonb_build_object('entrega_id', v_ent, 'origem', app.origem_canal_normalizada(p_origem)));
  update public.dfp_documentos set entrega_situacao = 'ENVIADO_ELETRONICO' where id = v.id;
  if v_comp then
    perform app.notificar_chefia(v.tenant_id, 'CANAL_COMPARTILHADO', v.id, 'Canal compartilhado: ' || v.numero_doc,
      'O número de WhatsApp usado no ' || v.numero_doc || ' já foi usado para outro contribuinte. Confira a origem do canal.');
  end if;
  return jsonb_build_object('token', v_token, 'situacao', 'ENVIADO_ELETRONICO', 'nivel_exigido', v_nivel, 'confirmar_ate', v_ate,
                            'compartilhado', v_comp);
end $$;

create or replace function app.email_destino_checar(p_documento_id text, p_destino text, p_origem jsonb, p_por text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v public.dfp_documentos; v_regra jsonb; v_dest text := lower(trim(coalesce(p_destino, ''))); v_dom text; v_hmac text; v_comp boolean; v_nivel text;
        v_me public.dfp_servidores;
begin
  -- as mesmas condições da entrega (assinatura, ciência, bloqueio, fundamento legal) ANTES de qualquer envio
  select * into v_me from public.dfp_servidores s where s.id = p_por and s.ativo;
  if v_me.id is null then raise exception 'DFP: servidor não encontrado' using errcode = '42501'; end if;
  v := app.doc_para_entrega(p_documento_id, v_me);
  v_regra := app.regra_do_documento(v);
  if not ((v_regra->'meios') ? 'ELETRONICO_CONFIRMADO') then raise exception 'DFP: meio eletrônico não previsto no Código de Posturas do município' using errcode = '22023'; end if;
  if v_dest !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'DFP: e-mail do destinatário inválido' using errcode = '22023'; end if;
  select lower(nullif(trim(t.dominio_email), '')) into v_dom from public.dfp_tenants t where t.id = v.tenant_id;
  if v_dom is not null and (split_part(v_dest, '@', 2) = v_dom or split_part(v_dest, '@', 2) like '%.' || v_dom) then
    raise exception 'DFP: e-mail do próprio município não serve como canal do contribuinte' using errcode = '22023';
  end if;
  if exists (select 1 from public.dfp_servidores s where s.tenant_id = v.tenant_id and lower(coalesce(s.email, '')) = v_dest) then
    raise exception 'DFP: e-mail de servidor não serve como canal do contribuinte' using errcode = '22023';
  end if;
  if not app.origem_canal_valida(p_origem) then
    raise exception 'DFP: informe a origem do e-mail (informado pelo sujeito, cadastro mobiliário, CNPJ/Receita, termo de adesão ou petição) e a referência' using errcode = '22023';
  end if;
  v_hmac := app.doc_hmac(v.tenant_id, 'mail:' || v_dest);
  v_comp := exists (select 1 from public.dfp_ciencia_tokens k join public.dfp_documentos o on o.id = k.documento_id
                     where k.canal_hmac = v_hmac and upper(regexp_replace(coalesce(o.cnpj, ''), '[^0-9A-Za-z]', '', 'g'))
                           is distinct from upper(regexp_replace(coalesce(v.cnpj, ''), '[^0-9A-Za-z]', '', 'g')));
  v_nivel := app.nivel_eletronico(v_regra, app.ato_nivel_ok(v.tenant_id), 'EMAIL');
  if v_comp and v_nivel = 'S1' then v_nivel := 'N2'; end if;
  return jsonb_build_object('ok', true, 'nivel_exigido', v_nivel, 'compartilhado', v_comp, 'canal_hmac', v_hmac);
end $$;

drop function if exists public.dfp_srv_email_destino_checar(text, text, jsonb);
create or replace function public.dfp_srv_email_destino_checar(p_documento_id text, p_destino text, p_origem jsonb, p_por text) returns jsonb
language sql security definer set search_path = ''
as $$ select app.email_destino_checar(p_documento_id, p_destino, p_origem, p_por) - 'canal_hmac' $$;

drop function if exists public.dfp_srv_entrega_email(text, bigint, boolean, text);
create or replace function public.dfp_srv_entrega_email(p_documento_id text, p_comunicacao_id bigint, p_token_sha256 text, p_destino text,
  p_origem jsonb, p_por text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v public.dfp_documentos; v_me public.dfp_servidores; v_chk jsonb; v_cfg jsonb; v_ent uuid; v_ate date; v_dest text := lower(trim(coalesce(p_destino, '')));
begin
  select * into v_me from public.dfp_servidores s where s.id = p_por and s.ativo;
  if v_me.id is null then raise exception 'DFP: servidor não encontrado' using errcode = '42501'; end if;
  v := app.doc_para_entrega(p_documento_id, v_me);
  v_chk := app.email_destino_checar(p_documento_id, v_dest, p_origem, p_por);
  if lower(coalesce(p_token_sha256, '')) !~ '^[0-9a-f]{64}$' then raise exception 'DFP: token de confirmação inválido' using errcode = '22023'; end if;
  v_cfg := app.cfg_ciencia(v.tenant_id);
  v_ate := app.mais_dias_uteis(v.tenant_id, app.hoje(v.tenant_id), app.cfg_int(v_cfg, 'eletronico_prazo_confirmacao_dias_uteis', 5, 3, 10));
  v_ent := app.registrar_entrega(v, 'EMAIL', 'ENVIADO', jsonb_build_object('comunicacao_id', p_comunicacao_id, 'email', v_dest,
    'destino_final', right(split_part(v_dest, '@', 1), 3) || '@' || split_part(v_dest, '@', 2), 'origem', app.origem_canal_normalizada(p_origem),
    'nivel_exigido', v_chk->>'nivel_exigido', 'compartilhado', (v_chk->>'compartilhado')::boolean, 'confirmar_ate', v_ate,
    'aviso', 'o envio não é ciência: vale a confirmação identificada'), p_por);
  insert into public.dfp_ciencia_tokens (token_sha256, tenant_id, documento_id, entrega_id, canal, expira_em, nivel_exigido, natureza,
         confirmar_ate, origem_canal, canal_hmac, canal_compartilhado, comunicacao_id)
  values (lower(p_token_sha256), v.tenant_id, v.id, v_ent, 'EMAIL',
          now() + make_interval(days => app.cfg_int(v_cfg, 'eletronico_link_validade_dias', 30, 5, 90)), v_chk->>'nivel_exigido',
          coalesce(v.sujeito_natureza, app.natureza_documento(v.cnpj)), (v_ate + 1)::timestamp at time zone app.fuso(v.tenant_id),
          app.origem_canal_normalizada(p_origem), v_chk->>'canal_hmac', (v_chk->>'compartilhado')::boolean, p_comunicacao_id);
  update public.dfp_documentos set entrega_situacao = 'ENVIADO_ELETRONICO' where id = v.id;
  if (v_chk->>'compartilhado')::boolean then
    perform app.notificar_chefia(v.tenant_id, 'CANAL_COMPARTILHADO', v.id, 'Canal compartilhado: ' || v.numero_doc,
      'O e-mail usado no ' || v.numero_doc || ' já foi usado para outro contribuinte. A confirmação exige assinatura gov.br/ICP.');
  end if;
  return jsonb_build_object('situacao', 'ENVIADO_ELETRONICO', 'nivel_exigido', v_chk->>'nivel_exigido', 'confirmar_ate', v_ate,
                            'compartilhado', (v_chk->>'compartilhado')::boolean);
end $$;

create or replace function public.dfp_srv_ciencia_email(p_documento_id text, p_evento_id bigint) returns jsonb
language sql security definer set search_path = ''
as $$ select jsonb_build_object('desativada', true, 'motivo', 'v2.11: o clique no link não é ciência; a confirmação é identificada (dfp_srv_ciencia_eletronica)') $$;

drop function if exists public.dfp_srv_ciencia_token(text, boolean, text, jsonb);

create or replace function public.dfp_srv_ciencias_tacitas(p_data date default null) returns jsonb
language sql security definer set search_path = ''
as $$ select jsonb_build_object('desativada', true, 'registradas', 0,
  'motivo', 'o Código de Posturas exige confirmação: a ciência tácita foi extinta na v2.11') $$;

-- 8. Página pública de confirmação (Edge Function confirmar-recebimento → service_role) ------------------------------------
create or replace function app.token_info(t public.dfp_ciencia_tokens, v public.dfp_documentos, e public.dfp_entregas) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_regra jsonb := app.regra_do_documento(v); v_pres boolean := t.canal in ('PRESENCIAL', 'PRESENCIAL_GOVBR');
begin
  return jsonb_build_object('tipo', v.tipo, 'numero', v.numero_doc, 'contribuinte', v.razao_social, 'codigo', v.codigo_verificacao,
    'municipio', v.tenant_id, 'canal', t.canal, 'natureza', coalesce(t.natureza, v_regra->>'natureza'),
    'nivel_exigido', t.nivel_exigido, 'exige_assinatura_digital', coalesce(t.nivel_exigido, 'S1') <> 'S1' and t.canal <> 'TEOR',
    'somente_icp', t.nivel_exigido = 'Q3',
    'recebedor', case when v_pres then t.identificacao->>'nome' end, 'qualidade', case when v_pres then t.identificacao->>'qualidade' end,
    'qualidades', case when v_pres then jsonb_build_array(t.identificacao->>'qualidade') else v_regra->'qualidades_remoto' end,
    'pdf_acessado', t.pdf_acessado_em is not null, 'termo_gerado', t.termo_path is not null,
    'tentativas_restantes', greatest(0, 5 - t.tentativas_cpf),
    'declaracao', app.declaracao(case when coalesce(t.nivel_exigido, 'S1') = 'S1' then 'S1_V1' else 'TERMO_V1' end),
    'privacidade', app.declaracao('PRIVACIDADE_V1'), 'demonstracao', app.demonstracao(v.tenant_id), 'fuso', app.fuso(v.tenant_id),
    'orgao', (select coalesce(x.sigla_orgao, '') || ' • ' || coalesce(x.nome_municipio, '') from public.dfp_tenants x where x.id = v.tenant_id));
end $$;

create or replace function app.token_recusa(t public.dfp_ciencia_tokens, v public.dfp_documentos, p_motivo text, p_det jsonb) returns void
language plpgsql security definer set search_path = ''
as $$ begin
  perform app.registrar_entrega(v, app.meio_do_canal(t.canal), 'CONFIRMACAO_RECUSADA',
    jsonb_build_object('motivo', p_motivo, 'canal', t.canal) || coalesce(p_det, '{}'::jsonb), 'CONTRIBUINTE');
end $$;

-- confere o CPF informado no token (até 5 tentativas; depois o link é bloqueado)
create or replace function app.token_conferir_cpf(t public.dfp_ciencia_tokens, v public.dfp_documentos, p_cpf text) returns text
language plpgsql security definer set search_path = ''
as $$
declare v_n integer;
begin
  if t.cpf_hmac is not null and app.doc_hmac(v.tenant_id, app.so_digitos(p_cpf)) = t.cpf_hmac then return 'ok'; end if;
  update public.dfp_ciencia_tokens set tentativas_cpf = tentativas_cpf + 1,
         bloqueado_em = case when tentativas_cpf + 1 >= 5 then now() else bloqueado_em end
   where token_sha256 = t.token_sha256 returning tentativas_cpf into v_n;
  if v_n >= 5 then
    perform app.registrar_entrega(v, app.meio_do_canal(t.canal), 'TOKEN_BLOQUEADO', jsonb_build_object('motivo', 'CPF_NAO_CONFERE_5X', 'canal', t.canal), 'SISTEMA');
    return 'token_bloqueado';
  end if;
  return 'cpf_nao_confere';
end $$;

create or replace function public.dfp_srv_ciencia_eletronica(p_token_sha256 text, p_acao text, p_dados jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare t public.dfp_ciencia_tokens; v public.dfp_documentos; e public.dfp_entregas; v_info jsonb; v_regra jsonb; d jsonb := coalesce(p_dados, '{}'::jsonb);
        v_acao text := lower(coalesce(p_acao, 'consultar')); v_pres boolean; v_cpf text := app.so_digitos(d->>'cpf'); v_nome text := trim(coalesce(d->>'nome', ''));
        v_qual text; v_cargo text; v_r text; v_risco jsonb := '[]'::jsonb; v_ent uuid; v_res jsonb; v_meio text; v_cpf_ato text; v_ident jsonb;
begin
  select * into t from public.dfp_ciencia_tokens k where k.token_sha256 = lower(coalesce(p_token_sha256, '')) for update;
  if t.token_sha256 is null then return jsonb_build_object('status', 'invalido'); end if;
  select * into v from public.dfp_documentos x where x.id = t.documento_id for update;   -- serializa confirmações do mesmo ato
  select * into e from public.dfp_entregas x where x.id = t.entrega_id;
  v_regra := app.regra_do_documento(v);
  v_pres := t.canal in ('PRESENCIAL', 'PRESENCIAL_GOVBR');
  v_info := app.token_info(t, v, e);
  if v.status_doc in ('CANCELADO', 'RETIFICADO') then return v_info || jsonb_build_object('status', 'cancelado'); end if;
  if t.usado_em is not null then return v_info || jsonb_build_object('status', 'ja_confirmado', 'confirmado_em', t.usado_em); end if;
  if app.ciencia_vigente(v) and t.canal <> 'TEOR' then return v_info || jsonb_build_object('status', 'ciencia_por_outro_meio'); end if;
  if t.bloqueado_em is not null then return v_info || jsonb_build_object('status', 'token_bloqueado'); end if;
  if t.expira_em < now() then return v_info || jsonb_build_object('status', 'expirado'); end if;
  if t.canal = 'TEOR' and v_acao not in ('consultar', 'acessar_pdf') then return v_info || jsonb_build_object('status', 'acao_invalida'); end if;

  if v_acao = 'consultar' then
    return v_info || jsonb_build_object('status', 'pendente');
  elsif v_acao = 'acessar_pdf' then
    if lower(coalesce(d->>'nonce_sha256', '')) !~ '^[0-9a-f]{64}$' then return v_info || jsonb_build_object('status', 'nonce_invalido'); end if;
    if t.pdf_acessado_em is null then
      perform app.registrar_entrega(v, app.meio_do_canal(t.canal), 'PDF_ACESSADO', jsonb_strip_nulls(jsonb_build_object('canal', t.canal,
        'ip', nullif(d->>'ip', ''), 'user_agent', nullif(d->>'user_agent', ''), 'pdf_sha256', nullif(d->>'pdf_sha256', ''))), 'CONTRIBUINTE');
    end if;
    update public.dfp_ciencia_tokens set pdf_acessado_em = coalesce(pdf_acessado_em, now()), navegador_nonce_sha256 = lower(d->>'nonce_sha256'),
           pdf_sha256_servido = coalesce(nullif(lower(d->>'pdf_sha256'), ''), pdf_sha256_servido)
     where token_sha256 = t.token_sha256;
    return v_info || jsonb_build_object('status', 'ok', 'pdf_acessado', true, 'pdf_path', coalesce(v.pdf_assinado_path, v.pdf_path),
      'pdf_sha256', coalesce(v.hash_pdf_assinado_sha256, v.hash_pdf_sha256));
  elsif v_acao in ('confirmar', 'preparar_termo') then
    -- o recebedor confirma no aparelho DELE: sessão de servidor ou o identificador do app do fiscal recusam
    if coalesce((d->>'sessao_servidor')::boolean, false)
       or (t.fiscal_dispositivo_sha256 is not null and lower(coalesce(d->>'install_sha256', '')) = t.fiscal_dispositivo_sha256) then
      perform app.token_recusa(t, v, 'APARELHO_DO_FISCAL', '{}'::jsonb);
      return v_info || jsonb_build_object('status', 'aparelho_do_fiscal');
    end if;
    if t.pdf_acessado_em is null or t.navegador_nonce_sha256 is distinct from lower(coalesce(d->>'nonce_sha256', '')) then
      return v_info || jsonb_build_object('status', 'pdf_nao_acessado');
    end if;
    if v_acao = 'confirmar' and coalesce(t.nivel_exigido, 'S1') <> 'S1' then return v_info || jsonb_build_object('status', 'exige_assinatura_digital'); end if;
    if not coalesce((d->>'maior_idade')::boolean, false) then return v_info || jsonb_build_object('status', 'maioridade_obrigatoria'); end if;
    if not coalesce((d->>'declaracao_aceita')::boolean, false)
       or coalesce(d->>'declaracao_versao', '') <> (case when v_acao = 'confirmar' then 'S1_V1' else 'TERMO_V1' end) then
      return v_info || jsonb_build_object('status', 'declaracao_obrigatoria');
    end if;
    if length(v_cpf) <> 11 or not app.cpf_valido(v_cpf) then return v_info || jsonb_build_object('status', 'cpf_invalido'); end if;
    if v_pres then
      v_qual := t.identificacao->>'qualidade'; v_nome := t.identificacao->>'nome'; v_cargo := t.identificacao->>'cargo';
      v_r := app.token_conferir_cpf(t, v, v_cpf);
      if v_r <> 'ok' then return v_info || jsonb_build_object('status', v_r, 'tentativas_restantes',
                                   (select greatest(0, 5 - k.tentativas_cpf) from public.dfp_ciencia_tokens k where k.token_sha256 = t.token_sha256)); end if;
    else
      v_qual := upper(coalesce(d->>'qualidade', '')); v_cargo := trim(coalesce(d->>'cargo', ''));
      if length(v_nome) < 5 or v_nome !~ '\S+\s+\S+' then return v_info || jsonb_build_object('status', 'nome_obrigatorio'); end if;
      if not ((v_regra->'qualidades_remoto') ? v_qual) then return v_info || jsonb_build_object('status', 'qualidade_nao_aceita'); end if;
      if v_qual in ('PREPOSTO_GERENTE', 'COLABORADOR') and length(v_cargo) < 3 then return v_info || jsonb_build_object('status', 'cargo_obrigatorio'); end if;
      if v_qual in ('PREPOSTO_GERENTE', 'COLABORADOR') and coalesce(t.origem_canal->>'origem', '') not in ('CADASTRO_MOBILIARIO', 'CNPJ_RECEITA', 'TERMO_ADESAO', 'PETICAO') then
        return v_info || jsonb_build_object('status', 'qualidade_nao_aceita', 'motivo', 'por este canal, só o representante legal confirma (o canal não é o cadastrado oficialmente pela empresa)');
      end if;
      if v_qual = 'TITULAR' then
        v_cpf_ato := app.cpf_do_ato(v.cnpj);
        if v_cpf_ato is null and v_acao = 'confirmar' then
          -- ato sem CPF: a confirmação simples não identifica o titular; só o Termo assinado (gov.br/ICP) com o nome completo igual
          return v_info || jsonb_build_object('status', 'exige_assinatura_digital');
        end if;
        if v_cpf_ato is not null and v_cpf <> v_cpf_ato then
          update public.dfp_ciencia_tokens set cpf_hmac = app.doc_hmac(v.tenant_id, v_cpf_ato) where token_sha256 = t.token_sha256 and cpf_hmac is null;
          select * into t from public.dfp_ciencia_tokens k where k.token_sha256 = t.token_sha256;
          v_r := app.token_conferir_cpf(t, v, v_cpf);
          return v_info || jsonb_build_object('status', v_r, 'tentativas_restantes',
                   (select greatest(0, 5 - k.tentativas_cpf) from public.dfp_ciencia_tokens k where k.token_sha256 = t.token_sha256));
        elsif v_cpf_ato is null and not app.nomes_iguais(v_nome, v.razao_social) then
          return v_info || jsonb_build_object('status', 'identificacao_nao_confere');
        end if;
      elsif v_qual = 'REPRESENTANTE_LEGAL' and v_acao = 'confirmar' and not exists (select 1 from public.dfp_recebedor_provas r
              where r.id = case when (d->>'qsa_prova_id') ~* '^[0-9a-f-]{36}$' then (d->>'qsa_prova_id')::uuid end and r.documento_id = v.id
                and r.tipo = 'QSA_DADOS_ABERTOS' and r.resultado->>'resultado' = 'CONFERE' and r.conferido_em > now() - interval '24 hours'
                and r.resultado->>'qualificacao' ~* '(administrador|diretor|presidente|titular|empres[aá]rio|s[oó]cio[- ]gerente|representante)'
                and r.doc_hmac = app.doc_hmac(v.tenant_id, v_cpf)) then
        return v_info || jsonb_build_object('status', 'representacao_nao_conferida');
      end if;
    end if;
    v_ident := jsonb_strip_nulls(jsonb_build_object('nome', left(v_nome, 160), 'qualidade', v_qual, 'cargo', nullif(left(coalesce(v_cargo, ''), 80), ''),
                 'doc_mascarado', app.cpf_mascarado(v_cpf), 'maior_idade', true,
                 'declaracao_versao', case when v_acao = 'confirmar' then 'S1_V1' else 'TERMO_V1' end));
    if v_acao = 'preparar_termo' then
      -- no remoto, o CPF declarado não é guardado como referência: quem decide é o certificado (CPF do ato ou prova do QSA)
      update public.dfp_ciencia_tokens set identificacao = case when v_pres then coalesce(identificacao, '{}'::jsonb) || v_ident else v_ident end
       where token_sha256 = t.token_sha256;
      return v_info || jsonb_build_object('status', 'ok', 'termo', jsonb_build_object(
        'tipo', v.tipo, 'numero', v.numero_doc, 'codigo', v.codigo_verificacao, 'emitido_em', v.emitido_em,
        'pdf_sha256', coalesce(v.hash_pdf_assinado_sha256, v.hash_pdf_sha256), 'contribuinte', v.razao_social,
        'documento_contribuinte', case when app.natureza_documento(v.cnpj) = 'PJ' then v.cnpj else app.cpf_mascarado(v.cnpj) end,
        'natureza', v_regra->>'natureza', 'recebedor', v_nome, 'cpf_mascarado', app.cpf_mascarado(v_cpf), 'qualidade', v_qual, 'cargo', v_cargo,
        'canal', t.canal, 'nivel_exigido', t.nivel_exigido, 'declaracao', app.declaracao('TERMO_V1'), 'privacidade', app.declaracao('PRIVACIDADE_V1'),
        'fundamento', v_regra->'fundamento', 'gerado_em', now(), 'demonstracao', app.demonstracao(v.tenant_id),
        'orgao', v_info->>'orgao', 'fuso', app.fuso(v.tenant_id)));
    end if;
    -- confirmação S1
    if t.fiscal_ip is not null and t.fiscal_ip = coalesce(d->>'ip', '') and t.fiscal_ua is not null and t.fiscal_ua = coalesce(d->>'user_agent', '') then
      v_risco := v_risco || '["IP_E_NAVEGADOR_IGUAIS_AOS_DO_FISCAL"]'::jsonb;
    end if;
    update public.dfp_ciencia_tokens set usado_em = now(), sinais_risco = case when jsonb_array_length(v_risco) > 0 then v_risco end,
           identificacao = coalesce(identificacao, '{}'::jsonb) || v_ident
     where token_sha256 = t.token_sha256 and usado_em is null;
    if not found then return v_info || jsonb_build_object('status', 'ja_confirmado'); end if;
    v_ent := app.registrar_entrega(v, app.meio_do_canal(t.canal), 'CONFIRMADO', jsonb_strip_nulls(jsonb_build_object('canal', t.canal,
      'nome', v_nome, 'cpf', v_cpf, 'qualidade', v_qual, 'cargo', nullif(v_cargo, ''), 'ip', nullif(d->>'ip', ''), 'user_agent', nullif(d->>'user_agent', ''),
      'declaracao_versao', 'S1_V1', 'sinais_risco', case when jsonb_array_length(v_risco) > 0 then v_risco end,
      'qsa_prova_id', nullif(d->>'qsa_prova_id', ''))), 'CONTRIBUINTE');
    v_meio := case t.canal when 'EMAIL' then 'EMAIL_CONFIRMADO' when 'WHATSAPP' then 'WHATSAPP_CONFIRMADO' else 'PRESENCIAL' end;
    v_res := app.registrar_ciencia(v, v_meio, app.hoje(v.tenant_id), now(), 'S1', v_qual, jsonb_strip_nulls(jsonb_build_object('entrega_id', v_ent,
      'assinatura', 'ELETRONICA_SIMPLES_IDENTIFICADA', 'recebedor', v_nome, 'doc_hmac', app.doc_hmac(v.tenant_id, v_cpf),
      'doc_mascarado', app.cpf_mascarado(v_cpf), 'qualidade', v_qual, 'cargo', nullif(v_cargo, ''), 'declaracao_versao', 'S1_V1',
      'ip_truncado', app.ip_truncado(d->>'ip'), 'navegador', app.navegador_familia(d->>'user_agent'), 'pdf_acessado_em', t.pdf_acessado_em,
      'aparelho', 'sem sessão de servidor; identificador do app diferente do aparelho do fiscal',
      'sinais_risco', case when jsonb_array_length(v_risco) > 0 then v_risco end)), 'CONTRIBUINTE');
    if jsonb_array_length(v_risco) > 0 then
      perform app.notificar_chefia(v.tenant_id, 'CIENCIA_SINAL_RISCO', v.id, 'Sinal de risco na ciência: ' || v.numero_doc,
        'A confirmação do ' || v.numero_doc || ' partiu do mesmo IP e navegador do fiscal. Confira a entrega.');
    end if;
    return v_info || jsonb_build_object('status', 'confirmado', 'confirmado_em', now(), 'protocolo', v_res->>'hash_sha256',
      'nivel', 'S1', 'prazo_inicio', v_res->'prazo_inicio', 'prazo_vencimento', v_res->'prazo_vencimento');
  elsif v_acao = 'termo_gerado' then
    if t.identificacao is null or t.pdf_acessado_em is null or t.navegador_nonce_sha256 is distinct from lower(coalesce(d->>'nonce_sha256', ''))
       or not app.arquivo_ciencia_ok(v.tenant_id, d->>'path', lower(d->>'sha256'), null, v.id) then
      return v_info || jsonb_build_object('status', 'acao_invalida');
    end if;
    update public.dfp_ciencia_tokens set termo_path = d->>'path', termo_sha256 = lower(d->>'sha256'), termo_gerado_em = now()
     where token_sha256 = t.token_sha256;
    perform app.registrar_entrega(v, app.meio_do_canal(t.canal), 'TERMO_GERADO', jsonb_build_object('canal', t.canal, 'termo_sha256', lower(d->>'sha256')), 'CONTRIBUINTE');
    return v_info || jsonb_build_object('status', 'ok', 'termo_gerado', true);
  end if;
  return v_info || jsonb_build_object('status', 'acao_invalida');
end $$;

-- Termo de Ciência assinado (A2 gov.br ou Q3 ICP-Brasil): a Edge confere a assinatura e o prefixo; o banco confere quem assinou
drop function if exists public.dfp_srv_ciencia_assinada(text, text, text, text, text, text);
create or replace function public.dfp_srv_ciencia_assinada(p_token_sha256 text, p_dados jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare t public.dfp_ciencia_tokens; v public.dfp_documentos; v_info jsonb; d jsonb := coalesce(p_dados, '{}'::jsonb); v_regra jsonb;
        v_nivel text := upper(coalesce(d->>'nivel', '')); v_status text := upper(coalesce(d->>'status', '')); v_pres boolean;
        v_cpf_cert text := app.so_digitos(d->>'cpf_certificado'); v_cnpj_cert text := upper(regexp_replace(coalesce(d->>'cnpj_certificado', ''), '[^0-9A-Za-z]', '', 'g'));
        v_qual text; v_cpf_ato text; v_ent uuid; v_res jsonb; v_meio text; v_nome text;
begin
  select * into t from public.dfp_ciencia_tokens k where k.token_sha256 = lower(coalesce(p_token_sha256, '')) for update;
  if t.token_sha256 is null or t.canal = 'TEOR' then return jsonb_build_object('status', 'invalido'); end if;
  select * into v from public.dfp_documentos x where x.id = t.documento_id for update;
  v_info := app.token_info(t, v, null);
  if v.status_doc in ('CANCELADO', 'RETIFICADO') then return v_info || jsonb_build_object('status', 'cancelado'); end if;
  if t.usado_em is not null then return v_info || jsonb_build_object('status', 'ja_confirmado'); end if;
  if app.ciencia_vigente(v) then return v_info || jsonb_build_object('status', 'ciencia_por_outro_meio'); end if;
  if t.expira_em < now() then return v_info || jsonb_build_object('status', 'expirado'); end if;
  if t.bloqueado_em is not null then return v_info || jsonb_build_object('status', 'token_bloqueado'); end if;
  if t.termo_path is null or t.identificacao is null or t.pdf_acessado_em is null then return v_info || jsonb_build_object('status', 'termo_nao_gerado'); end if;
  -- o arquivo assinado tem de derivar do Termo gerado para este link e estar guardado na pasta do documento
  if lower(coalesce(d->>'termo_original_sha256', '')) is distinct from t.termo_sha256
     or not app.arquivo_ciencia_ok(v.tenant_id, d->>'path', lower(d->>'sha256'), null, v.id) then
    return v_info || jsonb_build_object('status', 'assinatura_recusada', 'motivos', jsonb_build_array('o arquivo assinado não corresponde ao Termo de Ciência gerado para este link'));
  end if;
  v_regra := app.regra_do_documento(v);
  v_pres := t.canal in ('PRESENCIAL', 'PRESENCIAL_GOVBR');
  if not (v_status = 'VALIDA' or (v_status = 'VALIDA_SEM_CADEIA' and app.demonstracao(v.tenant_id))) then
    return v_info || jsonb_build_object('status', 'assinatura_recusada', 'motivos', jsonb_build_array('a cadeia do certificado não foi conferida até uma raiz confiável'));
  end if;
  if v_nivel not in ('A2', 'Q3') then return v_info || jsonb_build_object('status', 'assinatura_recusada', 'motivos', jsonb_build_array('assinatura sem nível reconhecido (gov.br ou ICP-Brasil)')); end if;
  if app.nivel_rank(v_nivel) < app.nivel_rank(coalesce(t.nivel_exigido, 'N2'))
     or (v_nivel = 'A2' and not app.ato_nivel_ok(v.tenant_id)) then
    return v_info || jsonb_build_object('status', 'nivel_insuficiente', 'exigido', t.nivel_exigido);
  end if;
  v_qual := t.identificacao->>'qualidade';
  if v_pres then
    if length(v_cpf_cert) <> 11 or app.doc_hmac(v.tenant_id, v_cpf_cert) is distinct from t.cpf_hmac then
      return v_info || jsonb_build_object('status', 'assinatura_recusada', 'motivos', jsonb_build_array('o CPF de quem assinou não é o do recebedor identificado pelo fiscal'));
    end if;
  elsif coalesce(t.natureza, v_regra->>'natureza') = 'PF' then
    v_cpf_ato := app.cpf_do_ato(v.cnpj);
    if v_cpf_ato is not null and v_cpf_cert <> v_cpf_ato then
      return v_info || jsonb_build_object('status', 'assinatura_recusada', 'motivos', jsonb_build_array('o CPF do certificado não é o do titular do ato'));
    end if;
    if v_cpf_ato is null and (length(v_cpf_cert) <> 11 or not app.nomes_iguais(coalesce(d->>'assinante', ''), v.razao_social)) then
      return v_info || jsonb_build_object('status', 'assinatura_recusada', 'motivos', jsonb_build_array('o certificado não identifica o titular do ato (nome completo diferente)'));
    end if;
    v_qual := 'TITULAR';
  else
    if v_cnpj_cert <> '' and v_cnpj_cert = upper(regexp_replace(coalesce(v.cnpj, ''), '[^0-9A-Za-z]', '', 'g')) then
      v_qual := 'REPRESENTANTE_LEGAL'; v_nivel := 'Q3';
    elsif length(v_cpf_cert) = 11 and exists (select 1 from public.dfp_recebedor_provas r
            where r.id = case when (d->>'qsa_prova_id') ~* '^[0-9a-f-]{36}$' then (d->>'qsa_prova_id')::uuid end and r.documento_id = v.id
              and r.tipo = 'QSA_DADOS_ABERTOS' and r.resultado->>'resultado' = 'CONFERE' and r.conferido_em > now() - interval '24 hours'
              and r.resultado->>'qualificacao' ~* '(administrador|diretor|presidente|titular|empres[aá]rio|s[oó]cio[- ]gerente|representante)'
              and r.doc_hmac = app.doc_hmac(v.tenant_id, v_cpf_cert)) then
      v_qual := 'REPRESENTANTE_LEGAL';
    elsif v_cnpj_cert <> '' then
      return v_info || jsonb_build_object('status', 'assinatura_recusada', 'motivos', jsonb_build_array('o e-CNPJ é de outra empresa'));
    else
      return v_info || jsonb_build_object('status', 'representacao_nao_conferida',
        'motivos', jsonb_build_array('o CPF de quem assinou não consta como representante no QSA do CNPJ — assine com e-CNPJ ou receba pessoalmente'));
    end if;
  end if;
  update public.dfp_ciencia_tokens set usado_em = now() where token_sha256 = t.token_sha256 and usado_em is null;
  if not found then return v_info || jsonb_build_object('status', 'ja_confirmado'); end if;
  v_nome := coalesce(nullif(t.identificacao->>'nome', ''), left(d->>'assinante', 160));
  v_ent := app.registrar_entrega(v, app.meio_do_canal(t.canal), 'CONFIRMADO', jsonb_strip_nulls(jsonb_build_object('canal', t.canal,
    'nome', v_nome, 'cpf', nullif(v_cpf_cert, ''), 'qualidade', v_qual, 'assinatura_nivel', v_nivel, 'assinante', left(d->>'assinante', 160),
    'emissor', left(d->>'emissor', 200), 'serie', left(d->>'serie', 80), 'validade', left(d->>'validade', 40),
    'termo_path', d->>'path', 'termo_sha256', lower(d->>'sha256'), 'ip', nullif(d->>'ip', ''), 'user_agent', nullif(d->>'user_agent', ''),
    'qsa_prova_id', nullif(d->>'qsa_prova_id', ''))), 'CONTRIBUINTE');
  v_meio := case t.canal when 'EMAIL' then 'EMAIL_CONFIRMADO' when 'WHATSAPP' then 'WHATSAPP_CONFIRMADO' else 'PRESENCIAL' end;
  v_res := app.registrar_ciencia(v, v_meio, app.hoje(v.tenant_id), now(), v_nivel, v_qual, jsonb_strip_nulls(jsonb_build_object('entrega_id', v_ent,
    'assinatura', case when v_nivel = 'A2' then 'GOVBR_AVANCADA' else 'ICP_BRASIL_QUALIFICADA' end, 'assinatura_status', v_status,
    'assinante', left(d->>'assinante', 160), 'emissor', left(d->>'emissor', 200), 'serie', left(d->>'serie', 80), 'validade', left(d->>'validade', 40),
    'revogacao_consultada', false, 'termo_path', d->>'path', 'termo_sha256', lower(d->>'sha256'),
    'recebedor', v_nome, 'doc_hmac', app.doc_hmac(v.tenant_id, v_cpf_cert), 'doc_mascarado', app.cpf_mascarado(v_cpf_cert),
    'qualidade', v_qual, 'cargo', t.identificacao->>'cargo', 'declaracao_versao', 'TERMO_V1',
    'ip_truncado', app.ip_truncado(d->>'ip'), 'navegador', app.navegador_familia(d->>'user_agent'))), 'CONTRIBUINTE');
  return v_info || jsonb_build_object('status', 'confirmado', 'protocolo', v_res->>'hash_sha256', 'numero', v.numero_doc, 'nivel', v_nivel,
    'qualidade', v_qual, 'prazo_inicio', v_res->'prazo_inicio', 'prazo_vencimento', v_res->'prazo_vencimento');
end $$;

create or replace function public.dfp_srv_token_ciencia_dados(p_token_sha256 text) returns jsonb
language sql stable security definer set search_path = ''
as $$ select jsonb_build_object('documento_id', k.documento_id, 'tenant_id', k.tenant_id, 'canal', k.canal, 'numero', d.numero_doc, 'tipo', d.tipo,
    'valido', k.expira_em > now() and k.usado_em is null and k.bloqueado_em is null and not app.ciencia_vigente(d)
              and d.status_doc not in ('CANCELADO', 'RETIFICADO'),
    'pdf_path', coalesce(d.pdf_assinado_path, d.pdf_path), 'pdf_sha256', coalesce(d.hash_pdf_assinado_sha256, d.hash_pdf_sha256),
    'termo_path', k.termo_path, 'termo_sha256', k.termo_sha256, 'natureza', coalesce(k.natureza, app.natureza_documento(d.cnpj)),
    'cnpj', case when app.natureza_documento(d.cnpj) = 'PJ' then upper(regexp_replace(d.cnpj, '[^0-9A-Za-z]', '', 'g')) end,
    'nivel_exigido', k.nivel_exigido, 'demonstracao', app.demonstracao(d.tenant_id), 'pdf_acessado', k.pdf_acessado_em is not null,
    'nonce_sha256', k.navegador_nonce_sha256, 'identificacao', k.identificacao - 'qsa')
  from public.dfp_ciencia_tokens k join public.dfp_documentos d on d.id = k.documento_id where k.token_sha256 = lower(p_token_sha256) $$;

-- limite de requisições da página pública (por token e por IP)
create or replace function public.dfp_srv_ciencia_acesso(p_token_prefixo text, p_ip text, p_acao text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare n_tok integer; n_ip integer;
begin
  select count(*) into n_tok from public.dfp_ciencia_acessos a where a.token_prefixo = left(coalesce(p_token_prefixo, ''), 16) and a.em > now() - interval '1 hour';
  select count(*) into n_ip from public.dfp_ciencia_acessos a where a.ip = left(coalesce(p_ip, ''), 64) and coalesce(p_ip, '') <> '' and a.em > now() - interval '1 hour';
  if n_tok >= 30 or n_ip >= 60 then return jsonb_build_object('permitido', false); end if;
  insert into public.dfp_ciencia_acessos (token_prefixo, ip, acao) values (left(coalesce(p_token_prefixo, ''), 16), nullif(left(coalesce(p_ip, ''), 64), ''), left(coalesce(p_acao, ''), 30));
  if random() < 0.02 then delete from public.dfp_ciencia_acessos where em < now() - interval '3 days'; end if;
  return jsonb_build_object('permitido', true);
end $$;

-- 9. Provas da representação (QSA por dados abertos) ------------------------------------------------------------------------
create or replace function public.dfp_srv_recebedor_prova(p_auth_uid uuid, p_documento_id text, p_tipo text, p_cpf text, p_resultado jsonb) returns uuid
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores; v public.dfp_documentos; v_id uuid;
begin
  select * into v_me from public.dfp_servidores s where s.auth_user_id = p_auth_uid and s.ativo;
  if v_me.id is null then raise exception 'DFP: servidor não encontrado' using errcode = '42501'; end if;
  select * into v from public.dfp_documentos d where d.id = p_documento_id and d.tenant_id = v_me.tenant_id;
  if v.id is null then raise exception 'DFP: documento não encontrado' using errcode = '22023'; end if;
  if v.fiscal_id is distinct from v_me.id and v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: sem permissão' using errcode = '42501'; end if;
  if upper(coalesce(p_tipo, '')) <> 'QSA_DADOS_ABERTOS' then raise exception 'DFP: tipo de prova inválido' using errcode = '22023'; end if;
  if app.natureza_documento(v.cnpj) is distinct from 'PJ' then raise exception 'DFP: conferência de QSA vale só para ato de pessoa jurídica com CNPJ' using errcode = '22023'; end if;
  if length(app.so_digitos(p_cpf)) <> 11 or not app.cpf_valido(app.so_digitos(p_cpf)) then raise exception 'DFP: CPF inválido' using errcode = '22023'; end if;
  if coalesce(p_resultado->>'resultado', '') not in ('CONFERE', 'NAO_CONFERE', 'NAO_CONFERIDO') then raise exception 'DFP: resultado inválido' using errcode = '22023'; end if;
  insert into public.dfp_recebedor_provas (tenant_id, documento_id, tipo, resultado, doc_hmac, conferido_por, hash_sha256)
  values (v.tenant_id, v.id, 'QSA_DADOS_ABERTOS', jsonb_strip_nulls(jsonb_build_object('resultado', p_resultado->>'resultado',
            'fonte', left(p_resultado->>'fonte', 200), 'consultado_em', p_resultado->>'consultado_em', 'sha256_resposta', p_resultado->>'sha256_resposta',
            'nome_informado', left(p_resultado->>'nome_informado', 160), 'qualificacao', left(p_resultado->>'qualificacao', 120),
            'demonstracao', app.demonstracao(v.tenant_id))),
          app.doc_hmac(v.tenant_id, app.so_digitos(p_cpf)), v_me.id,
          app.sha256_texto(jsonb_build_object('documento', v.numero_doc, 'resultado', p_resultado, 'em', clock_timestamp())::text))
  returning id into v_id;
  return v_id;
end $$;

-- QSA conferido pela página pública (remoto): a prova fica ligada ao documento do link; o banco calcula o HMAC do CPF
create or replace function public.dfp_srv_recebedor_prova_token(p_token_sha256 text, p_cpf text, p_resultado jsonb) returns uuid
language plpgsql security definer set search_path = ''
as $$
declare t public.dfp_ciencia_tokens; v public.dfp_documentos; v_id uuid;
begin
  select * into t from public.dfp_ciencia_tokens k where k.token_sha256 = lower(coalesce(p_token_sha256, ''));
  if t.token_sha256 is null or t.usado_em is not null or t.expira_em < now() or t.bloqueado_em is not null or t.canal not in ('EMAIL', 'WHATSAPP') then
    raise exception 'DFP: link inválido' using errcode = '22023';
  end if;
  select * into v from public.dfp_documentos d where d.id = t.documento_id;
  if app.natureza_documento(v.cnpj) is distinct from 'PJ' then raise exception 'DFP: conferência de QSA vale só para ato de pessoa jurídica com CNPJ' using errcode = '22023'; end if;
  if length(app.so_digitos(p_cpf)) <> 11 or not app.cpf_valido(app.so_digitos(p_cpf)) then raise exception 'DFP: CPF inválido' using errcode = '22023'; end if;
  if coalesce(p_resultado->>'resultado', '') not in ('CONFERE', 'NAO_CONFERE', 'NAO_CONFERIDO') then raise exception 'DFP: resultado inválido' using errcode = '22023'; end if;
  insert into public.dfp_recebedor_provas (tenant_id, documento_id, tipo, resultado, doc_hmac, conferido_por, hash_sha256)
  values (v.tenant_id, v.id, 'QSA_DADOS_ABERTOS', jsonb_strip_nulls(jsonb_build_object('resultado', p_resultado->>'resultado',
            'fonte', left(p_resultado->>'fonte', 200), 'consultado_em', p_resultado->>'consultado_em', 'sha256_resposta', p_resultado->>'sha256_resposta',
            'nome_informado', left(p_resultado->>'nome_informado', 160), 'qualificacao', left(p_resultado->>'qualificacao', 120),
            'canal', t.canal, 'demonstracao', app.demonstracao(v.tenant_id))),
          app.doc_hmac(v.tenant_id, app.so_digitos(p_cpf)), 'CONTRIBUINTE',
          app.sha256_texto(jsonb_build_object('documento', v.numero_doc, 'resultado', p_resultado, 'em', clock_timestamp())::text))
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.dfp_srv_qsa_demo(p_tenant text, p_cnpj text) returns jsonb
language sql stable security definer set search_path = ''
as $$ select case when not app.demonstracao(p_tenant) then jsonb_build_object('demonstracao', false, 'socios', '[]'::jsonb)
  else jsonb_build_object('demonstracao', true, 'socios', coalesce((select jsonb_agg(jsonb_build_object('nome', q.nome, 'cpf_mascarado', q.cpf_mascarado,
       'qualificacao', q.qualificacao)) from public.dfp_qsa_demo q where q.cnpj = upper(regexp_replace(coalesce(p_cnpj, ''), '[^0-9A-Za-z]', '', 'g'))), '[]'::jsonb)) end $$;

-- 10. Via física arquivada, comparecimento, decisão da chefia, renovação e relatório -------------------------------------------
create or replace function public.dfp_entrega_via_arquivada(p_documento_id text, p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  select * into v from public.dfp_documentos d where d.id = p_documento_id and d.tenant_id = v_me.tenant_id;
  if v.id is null then raise exception 'DFP: documento não encontrado' using errcode = '22023'; end if;
  if v.fiscal_id is distinct from v_me.id and v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: sem permissão' using errcode = '42501'; end if;
  if coalesce(v.ciencia_nivel, '') <> 'M2' then raise exception 'DFP: só a ciência por via assinada à mão tem via física a arquivar' using errcode = '22023'; end if;
  if length(trim(coalesce(p->>'lote', ''))) < 1 or length(trim(coalesce(p->>'caixa', ''))) < 1 then
    raise exception 'DFP: informe o lote e a caixa do arquivo da via física' using errcode = '22023';
  end if;
  perform app.registrar_entrega(v, 'PRESENCIAL', 'VIA_ARQUIVADA', jsonb_build_object('lote', left(trim(p->>'lote'), 60), 'caixa', left(trim(p->>'caixa'), 60),
    'local', nullif(left(coalesce(p->>'local', ''), 120), ''), 'arquivado_por', v_me.nome), v_me.id);
  return jsonb_build_object('arquivada', true);
end $$;

create or replace function public.dfp_ciencia_comparecimento(p_documento_id text, p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_data date := app.data_valida(p->>'data'); v_ent uuid;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: o comparecimento espontâneo é registrado pela chefia' using errcode = '42501'; end if;
  select * into v from public.dfp_documentos d where d.id = p_documento_id and d.tenant_id = v_me.tenant_id;
  if v.id is null then raise exception 'DFP: documento não encontrado' using errcode = '22023'; end if;
  if app.ciencia_vigente(v) then raise exception 'DFP: a ciência deste documento já foi registrada' using errcode = '22023'; end if;
  if length(trim(coalesce(p->>'protocolo', ''))) < 3 then raise exception 'DFP: informe o protocolo da manifestação' using errcode = '22023'; end if;
  if not coalesce((p->>'cita_ato')::boolean, false) or length(trim(coalesce(p->>'descricao', ''))) < 15 then
    raise exception 'DFP: o comparecimento só supre a intimação se a manifestação citar o ato — descreva (mínimo 15 caracteres)' using errcode = '22023';
  end if;
  if v.assinatura_meio is null or v.status_doc in ('CANCELADO', 'RETIFICADO') then
    raise exception 'DFP: documento sem assinatura válida ou cancelado — não recebe ciência' using errcode = '22023';
  end if;
  if coalesce(p->>'manifestacao_path', '') <> '' and not app.arquivo_ciencia_ok(v_me.tenant_id, p->>'manifestacao_path', p->>'manifestacao_sha256', auth.uid()::text, v.id) then
    raise exception 'DFP: arquivo da manifestação não encontrado' using errcode = '22023';
  end if;
  v_ent := app.registrar_entrega(v, 'COMPARECIMENTO', 'COMPARECEU', jsonb_strip_nulls(jsonb_build_object('protocolo', left(trim(p->>'protocolo'), 60),
    'data', v_data, 'descricao', left(trim(p->>'descricao'), 600), 'manifestacao_path', nullif(p->>'manifestacao_path', ''),
    'manifestacao_sha256', nullif(p->>'manifestacao_sha256', ''))), v_me.id);
  return app.registrar_ciencia(v, 'COMPARECIMENTO', v_data, null, 'COMPARECIMENTO', 'NAO_SE_APLICA', jsonb_build_object('entrega_id', v_ent,
    'protocolo', left(trim(p->>'protocolo'), 60), 'fundamento', 'Lei 9.784/1999, art. 26, §5º (comparecimento supre a intimação)'), v_me.id);
end $$;

create or replace function public.dfp_entrega_decisao_chefia(p_documento_id text, p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_dec text := upper(coalesce(p->>'decisao', ''));
        v_fund text := trim(coalesce(p->>'fundamentacao', ''));
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: decisão da chefia' using errcode = '42501'; end if;
  v := app.doc_para_entrega(p_documento_id, v_me);
  if v_dec not in ('ARQUIVAR', 'NOVA_ENTREGA') then raise exception 'DFP: decisão inválida (ARQUIVAR ou NOVA_ENTREGA)' using errcode = '22023'; end if;
  if length(v_fund) < 30 then raise exception 'DFP: fundamente a decisão (mínimo 30 caracteres)' using errcode = '22023'; end if;
  perform app.registrar_entrega(v, 'CHEFIA', 'DECISAO_CHEFIA', jsonb_build_object('decisao', v_dec, 'fundamentacao', left(v_fund, 1000),
    'decidido_por', v_me.nome), v_me.id);
  if v_dec = 'ARQUIVAR' then
    update public.dfp_documentos set status_doc = 'CANCELADO', cancelado_em = now(), cancelado_por = v_me.id,
           motivo_cancelamento = left('Arquivado por decisão da chefia na entrega: ' || v_fund, 1000)
     where id = v.id;
    update public.dfp_ciencia_tokens set expira_em = now() where documento_id = v.id and usado_em is null and expira_em > now();
    return jsonb_build_object('situacao', 'ARQUIVADO');
  end if;
  update public.dfp_documentos set entrega_situacao = 'PRONTO_PARA_ENTREGA' where id = v.id;
  return jsonb_build_object('situacao', 'PRONTO_PARA_ENTREGA');
end $$;

create or replace function public.dfp_ciencia_abrir_renovacao(p_documento_id text, p_motivo text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: a renovação da ciência é aberta pela chefia' using errcode = '42501'; end if;
  select * into v from public.dfp_documentos d where d.id = p_documento_id and d.tenant_id = v_me.tenant_id for update;
  if v.id is null then raise exception 'DFP: documento não encontrado' using errcode = '22023'; end if;
  if not app.ciencia_vigente(v) then raise exception 'DFP: o documento não tem ciência vigente a renovar' using errcode = '22023'; end if;
  if exists (select 1 from public.dfp_auditoria a where a.entidade_id = v.id and a.acao = 'MULTA_LANCADA') then
    raise exception 'DFP: auto já lançado — a renovação depende de decisão no processo (procuradoria)' using errcode = '22023';
  end if;
  if length(trim(coalesce(p_motivo, ''))) < 30 then raise exception 'DFP: descreva o vício formal da ciência (mínimo 30 caracteres)' using errcode = '22023'; end if;
  if v.tipo = 'INTIMAÇÃO' and exists (select 1 from public.dfp_documentos a where a.intimacao_vinculada_id = v.id and a.auto_hipotese = 'A'
                                         and a.status_doc not in ('CANCELADO', 'RETIFICADO')) then
    raise exception 'DFP: já há Auto de Infração (hipótese A) lavrado com base nesta intimação (%) — cancele ou retifique o auto, ou leve o caso à procuradoria, antes de renovar a ciência',
      (select string_agg(a.numero_doc, ', ') from public.dfp_documentos a where a.intimacao_vinculada_id = v.id and a.auto_hipotese = 'A'
         and a.status_doc not in ('CANCELADO', 'RETIFICADO')) using errcode = '22023';
  end if;
  perform app.registrar_entrega(v, 'CHEFIA', 'CIENCIA_RENOVACAO_ABERTA', jsonb_build_object('motivo', left(trim(p_motivo), 1000),
    'meio_anterior', v.ciencia_meio, 'ciencia_registro_id', v.ciencia_registro_id, 'aberta_por', v_me.nome), v_me.id);
  update public.dfp_documentos set entrega_situacao = 'CIENCIA_A_RENOVAR' where id = v.id;
  perform app.notificar(v.tenant_id, v.fiscal_id, 'CIENCIA_A_RENOVAR', v.id, 'CIENCIA_A_RENOVAR:' || v.id || ':' || v.ciencia_registro_id,
    'Ciência a renovar: ' || v.numero_doc, 'A chefia abriu a renovação da ciência. Faça nova entrega.');
  return jsonb_build_object('situacao', 'CIENCIA_A_RENOVAR');
end $$;

create or replace function public.dfp_ciencia_relatorio_nao_vigentes() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor();
begin
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: relatório da chefia' using errcode = '42501'; end if;
  return jsonb_build_object(
    'a_renovar', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'numero', d.numero_doc, 'tipo', d.tipo, 'razao', d.razao_social,
        'meio_anterior', d.ciencia_meio, 'ciencia_em', d.ciencia_em, 'situacao', d.entrega_situacao, 'fiscal', d.fiscal_nome) order by d.emitido_em)
      from public.dfp_documentos d where d.tenant_id = v_me.tenant_id and d.ciencia_em is not null and d.entrega_situacao <> 'CIENTE'
        and d.status_doc not in ('CANCELADO', 'RETIFICADO')), '[]'::jsonb),
    'lancados_com_ciencia_nao_vigente', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'numero', d.numero_doc, 'razao', d.razao_social,
        'meio', d.ciencia_meio, 'ciencia_em', d.ciencia_em) order by d.emitido_em)
      from public.dfp_documentos d left join public.dfp_ciencias c on c.id = d.ciencia_registro_id
     where d.tenant_id = v_me.tenant_id and d.tipo = 'AUTO DE INFRAÇÃO' and c.nivel is null and d.ciencia_em is not null
       and exists (select 1 from public.dfp_auditoria a where a.entidade_id = d.id and a.acao = 'MULTA_LANCADA')), '[]'::jsonb),
    'autos_derivados', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'numero', a.numero_doc, 'intimacao', i.numero_doc,
        'situacao_intimacao', i.entrega_situacao) order by a.emitido_em)
      from public.dfp_documentos a join public.dfp_documentos i on i.id = a.intimacao_vinculada_id
     where a.tenant_id = v_me.tenant_id and a.auto_hipotese = 'A' and a.status_doc not in ('CANCELADO', 'RETIFICADO')
       and (i.entrega_situacao <> 'CIENTE' or (select c.nivel from public.dfp_ciencias c where c.id = i.ciencia_registro_id) is null
            or exists (select 1 from public.dfp_ciencias c where c.documento_id = i.id and c.renovacao and c.registrado_em > a.emitido_em))), '[]'::jsonb));
end $$;

-- leitura dos dados pessoais completos (chefia/administrador, com motivo, auditada)
create or replace function public.dfp_pii_ler(p_entrega_id uuid, p_motivo text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); x public.dfp_entrega_pii; e public.dfp_entregas;
begin
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: dados pessoais completos só para a chefia ou administração' using errcode = '42501'; end if;
  if length(trim(coalesce(p_motivo, ''))) < 15 then raise exception 'DFP: informe o motivo do acesso (mínimo 15 caracteres)' using errcode = '22023'; end if;
  select * into e from public.dfp_entregas k where k.id = p_entrega_id and k.tenant_id = v_me.tenant_id;
  select * into x from public.dfp_entrega_pii k where k.entrega_id = p_entrega_id and k.tenant_id = v_me.tenant_id;
  if x.entrega_id is null then raise exception 'DFP: sem dados pessoais para esta entrega' using errcode = '22023'; end if;
  perform app.auditar('PII_LIDA', 'entrega', p_entrega_id::text, jsonb_build_object('motivo', left(trim(p_motivo), 300), 'documento_id', e.documento_id), v_me.tenant_id);
  return jsonb_build_object('documento', app.pii_decifrar(x.doc_cifrado), 'telefone', app.pii_decifrar(x.telefone_cifrado),
    'email', app.pii_decifrar(x.email_cifrado), 'ip', x.ip, 'user_agent', x.user_agent, 'geo', x.geo, 'anonimizado_em', x.anonimizado_em);
end $$;

-- 11. Serviços agendados ---------------------------------------------------------------------------------------------------------
create or replace function public.dfp_srv_eletronico_sem_confirmacao(p_data date default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare r public.dfp_documentos; n integer := 0; v_ref timestamptz := coalesce(p_data::timestamptz, now());
begin
  for r in
    select d.* from public.dfp_documentos d
     where d.entrega_situacao = 'ENVIADO_ELETRONICO' and d.status_doc not in ('CANCELADO', 'RETIFICADO')
       and exists (select 1 from public.dfp_ciencia_tokens k where k.documento_id = d.id and k.canal in ('EMAIL', 'WHATSAPP'))
       and not exists (select 1 from public.dfp_ciencia_tokens k where k.documento_id = d.id and k.canal in ('EMAIL', 'WHATSAPP')
                         and (k.usado_em is not null or k.confirmar_ate > v_ref))
  loop
    perform app.registrar_entrega(r, 'SISTEMA', 'CONFIRMACAO_EXPIRADA', jsonb_build_object('motivo', 'SEM_CONFIRMACAO_NO_PRAZO',
      'explicacao', 'sem confirmação identificada no prazo: entregue pessoalmente ou por AR (o link continua válido até expirar)'), 'SISTEMA');
    update public.dfp_documentos set entrega_situacao = 'ELETRONICO_SEM_CONFIRMACAO' where id = r.id;
    perform app.notificar(r.tenant_id, r.fiscal_id, 'ENTREGA_SEM_CONFIRMACAO', r.id, 'ENTREGA_SEM_CONFIRMACAO:' || r.id,
      'Sem confirmação: ' || r.numero_doc, 'O ' || r.tipo || ' ' || r.numero_doc || ' não foi confirmado no prazo. Entregue pessoalmente ou por AR.');
    n := n + 1;
  end loop;
  return jsonb_build_object('documentos', n);
end $$;

create or replace function public.dfp_srv_ancora_diaria(p_dia date) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare r record; n integer := 0;
begin
  for r in
    select x.tenant_id, count(*) as qtd, app.sha256_texto(string_agg(x.hash, '|' order by x.em, x.hash)) as raiz
      from (select e.tenant_id, e.hash_sha256 as hash, e.registrado_em as em from public.dfp_entregas e
             where (e.registrado_em at time zone app.fuso(e.tenant_id))::date = p_dia
            union all
            select c.tenant_id, c.hash_sha256, c.registrado_em from public.dfp_ciencias c
             where (c.registrado_em at time zone app.fuso(c.tenant_id))::date = p_dia) x
     group by x.tenant_id
  loop
    insert into public.dfp_ancoras (tenant_id, dia, qtd, hash_raiz) values (r.tenant_id, p_dia, r.qtd, r.raiz) on conflict do nothing;
    if found then n := n + 1; end if;
  end loop;
  return jsonb_build_object('municipios', n);
end $$;

create or replace function public.dfp_srv_pii_anonimizar() returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare n integer;
begin
  update public.dfp_entrega_pii set doc_cifrado = null, telefone_cifrado = null, email_cifrado = null, ip = null, user_agent = null, geo = null,
         anonimizado_em = now()
   where anonimizar_apos < current_date and not retencao_suspensa and anonimizado_em is null;
  get diagnostics n = row_count;
  return jsonb_build_object('anonimizados', n);
end $$;

create or replace function public.dfp_srv_config_ciencia_pendente() returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare r record; n integer := 0;
begin
  -- via física (M2) sem lote/caixa depois do prazo de arquivo: aviso ao fiscal e à chefia
  for r in select d.id, d.tenant_id, d.fiscal_id, d.numero_doc from public.dfp_documentos d join public.dfp_ciencias c on c.id = d.ciencia_registro_id
            where d.ciencia_nivel = 'M2' and d.entrega_situacao = 'CIENTE'
              and coalesce(c.ocorrida_ts, c.registrado_em) < now() - make_interval(days => app.cfg_int(app.cfg_ciencia(d.tenant_id), 'via_fisica_prazo_arquivo_dias', 5, 1, 30))
              and not exists (select 1 from public.dfp_entregas e where e.documento_id = d.id and e.evento = 'VIA_ARQUIVADA' and e.registrado_em > c.registrado_em) loop
    perform app.notificar(r.tenant_id, r.fiscal_id, 'VIA_FISICA_PENDENTE', r.id, 'VIA_FISICA_PENDENTE:' || r.id || ':' || to_char(app.hoje(r.tenant_id), 'YYYYMMDD'),
      'Via física a arquivar: ' || r.numero_doc, 'A via assinada do ' || r.numero_doc || ' ainda não foi arquivada (lote e caixa).');
    n := n + app.notificar_chefia(r.tenant_id, 'VIA_FISICA_PENDENTE', r.id, 'Via física a arquivar: ' || r.numero_doc,
      'A via assinada do ' || r.numero_doc || ' ainda não foi arquivada (lote e caixa).');
  end loop;
  for r in select d.id from public.dfp_tenants d where not d.demonstracao loop
    if not app.fundamento_ciencia_ok(r.id) or not app.ato_nivel_ok(r.id) then
      n := n + app.notificar_chefia(r.id, 'CONFIG_CIENCIA_PENDENTE', 'fundamento', 'Fundamento legal da ciência pendente',
        'Cadastre em Administração → Preferências a lei e o artigo do Código de Posturas sobre a ciência e o decreto do nível mínimo de assinatura (Lei 14.063/2020, art. 5º).');
    end if;
  end loop;
  return jsonb_build_object('notificacoes', n);
end $$;

-- 12. Comprovante de ciência (dados para o PDF gerado no servidor; gravado uma única vez) ---------------------------------------
create or replace function public.dfp_srv_comprovante_dados(p_numero text, p_codigo text, p_municipio text default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v public.dfp_documentos; c public.dfp_ciencias; v_t public.dfp_tenants; v_regra jsonb; v_comp public.dfp_ciencia_comprovantes; v_anc public.dfp_ancoras;
begin
  select * into v from public.dfp_documentos d where d.numero_doc = upper(trim(coalesce(p_numero, '')))
     and d.codigo_verificacao = upper(regexp_replace(coalesce(p_codigo, ''), '[^A-Za-z0-9]', '', 'g'))
     and (nullif(lower(trim(coalesce(p_municipio, ''))), '') is null or d.tenant_id = lower(trim(p_municipio))) limit 1;
  if v.id is null then return jsonb_build_object('status', 'nao_confere'); end if;
  select * into c from public.dfp_ciencias x where x.id = v.ciencia_registro_id;
  if c.id is null or c.nivel is null then return jsonb_build_object('status', 'sem_ciencia', 'entrega_situacao', v.entrega_situacao); end if;
  select * into v_t from public.dfp_tenants t where t.id = v.tenant_id;
  select * into v_comp from public.dfp_ciencia_comprovantes x where x.ciencia_id = c.id;
  select * into v_anc from public.dfp_ancoras a where a.tenant_id = v.tenant_id and a.dia = (c.registrado_em at time zone app.fuso(v.tenant_id))::date;
  v_regra := app.regra_do_documento(v);
  return jsonb_build_object('status', 'ok', 'ciencia_id', c.id, 'documento_id', v.id, 'tenant_id', v.tenant_id,
    'numero_comprovante', v.numero_doc || '/CC', 'demonstracao', coalesce(v_t.demonstracao, false), 'fuso', app.fuso(v.tenant_id),
    'existente', case when v_comp.ciencia_id is not null then jsonb_build_object('path', v_comp.path, 'sha256', v_comp.sha256, 'gerado_em', v_comp.gerado_em) end,
    'orgao', coalesce(v_t.sigla_orgao, ''), 'municipio', coalesce(v_t.nome_municipio, ''), 'fundamento', v_regra->'fundamento',
    'regra_versao', c.regra_versao,
    'ato', jsonb_build_object('tipo', v.tipo, 'numero', v.numero_doc, 'codigo', v.codigo_verificacao, 'emitido_em', v.emitido_em,
      'hash_pdf', v.hash_pdf_sha256, 'hash_pdf_assinado', v.hash_pdf_assinado_sha256, 'assinatura_meio', v.assinatura_meio,
      'assinatura_assinante', v.assinatura_assinante, 'assinatura_data', v.assinatura_data, 'assinatura_status', v.assinatura_status),
    'sujeito', jsonb_build_object('nome', v.razao_social, 'natureza', coalesce(v.sujeito_natureza, v_regra->>'natureza'),
      'documento', case when app.natureza_documento(v.cnpj) = 'PJ' then v.cnpj else app.cpf_mascarado(v.cnpj) end),
    'ciencia', jsonb_build_object('meio', c.meio, 'nivel', c.nivel, 'nivel_minimo', c.nivel_minimo,
      'atende', c.nivel_minimo is null or app.nivel_rank(c.nivel) >= app.nivel_rank(c.nivel_minimo),
      'data', c.ocorrida_em, 'hora', c.ocorrida_ts, 'prazo_inicio', c.prazo_inicio, 'prazo_dias', v.prazo_dias, 'prazo_vencimento', v.prazo_vencimento,
      'regra_data', c.detalhes->>'regra_data', 'renovacao', c.renovacao, 'hash', c.hash_sha256, 'hash_anterior', c.hash_anterior,
      'evidencias', c.detalhes - 'doc_hmac' - 'entrega_id'),
    'recebedor', jsonb_build_object('nome', c.recebedor_nome, 'documento', c.recebedor_doc_mascarado, 'qualidade', c.qualidade,
      'cargo', c.detalhes->>'cargo', 'declaracao', app.declaracao(c.declaracao_versao)),
    'provas', coalesce((select jsonb_agg(jsonb_build_object('tipo', r.tipo, 'sha256', r.sha256, 'resultado', r.resultado->>'resultado',
        'conferido_em', r.conferido_em) order by r.conferido_em) from public.dfp_recebedor_provas r where r.documento_id = v.id), '[]'::jsonb),
    'cronologia', app.eventos_sem_pii(v.id),
    'ancora', case when v_anc.tenant_id is not null then jsonb_build_object('dia', v_anc.dia, 'hash_raiz', v_anc.hash_raiz) end,
    'validacao_url', v_t.validation_base_url);
end $$;

create or replace function public.dfp_srv_comprovante_registrar(p_ciencia_id uuid, p_path text, p_sha256 text, p_modelo text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare c public.dfp_ciencias; v public.dfp_documentos; x public.dfp_ciencia_comprovantes;
begin
  select * into c from public.dfp_ciencias k where k.id = p_ciencia_id;
  if c.id is null then raise exception 'DFP: ciência não encontrada' using errcode = '22023'; end if;
  select * into v from public.dfp_documentos d where d.id = c.documento_id;
  if not app.arquivo_ciencia_ok(v.tenant_id, p_path, lower(coalesce(p_sha256, '')), null, v.id) then
    raise exception 'DFP: arquivo do comprovante inválido' using errcode = '22023';
  end if;
  insert into public.dfp_ciencia_comprovantes (ciencia_id, tenant_id, documento_id, numero, path, sha256, modelo_versao)
  values (c.id, v.tenant_id, v.id, v.numero_doc || '/CC', p_path, lower(p_sha256), left(coalesce(p_modelo, 'CC_V1'), 20))
  on conflict (ciencia_id) do nothing;
  select * into x from public.dfp_ciencia_comprovantes k where k.ciencia_id = c.id;
  return jsonb_build_object('path', x.path, 'sha256', x.sha256, 'gerado_em', x.gerado_em, 'numero', x.numero);
end $$;

-- =====================================================================
-- 13. Redefinições geradas a partir das versões anteriores (mudanças comentadas)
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
  -- v2.11: regra de ciência congelada no ato (natureza do sujeito, mínimo por tipo e versão da regra do município)
  v_nat text := coalesce(app.natureza_documento(coalesce(p_doc->>'cnpj', '')),
                         case when upper(coalesce(p_doc->>'sujeito_natureza', '')) in ('PF', 'PJ') then upper(p_doc->>'sujeito_natureza') end);
  v_inf boolean := upper(trim(coalesce(p_doc->>'tipo', ''))) = 'NOTIFICAÇÃO' and coalesce((p_doc->>'notificacao_informativa')::boolean, false);
  v_ver_cli text := nullif(trim(coalesce(p_doc->>'ciencia_regra_versao', '')), ''); v_ver text; v_regra jsonb; v_vr public.dfp_ciencia_regras_versoes;
  v_em_disp timestamptz;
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
      elsif v_int.ciencia_em is not null and v_int.entrega_situacao <> 'CIENTE' then
        v_erros := v_erros || format('hipótese A: a ciência da intimação %s foi registrada por meio não vigente — renove a ciência antes de autuar', v_int.numero_doc)::text;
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
  if v_nat is null then v_erros := v_erros || 'sem CPF/CNPJ: informe se o sujeito passivo é pessoa física ou jurídica'::text; end if;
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
  -- v2.11: a versão da regra impressa no PDF tem de ser a vigente quando o ato foi gerado no aparelho (talão offline: até 72 h)
  v_ver := app.ciencia_versao_atual(v_me.tenant_id);
  v_em_disp := coalesce(case when (p_doc->>'emitido_em_dispositivo') ~ '^\d{4}-' then (p_doc->>'emitido_em_dispositivo')::timestamptz end, now());
  if v_ver_cli is not null and v_ver_cli <> v_ver then
    select * into v_vr from public.dfp_ciencia_regras_versoes r where r.tenant_id = v_me.tenant_id and r.versao = v_ver_cli;
    if v_vr.versao is null or v_em_disp < v_vr.vigente_de - interval '5 minutes' or v_em_disp > coalesce(v_vr.vigente_ate, now())
       or coalesce(v_vr.vigente_ate, now()) < now() - interval '72 hours' then
      raise exception 'DFP: a regra de ciência do município mudou; gere o PDF novamente' using errcode = '22023';
    end if;
    v_ver := v_ver_cli;
  end if;
  v_regra := app.ciencia_regra(v_me.tenant_id, v_ver, v_tipo, v_nat, v_inf);

  begin
    insert into public.dfp_documentos (
      id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, origem, reserva_id,
      demanda_id, data_fato, norma_versao_id, norma_snapshot, razao_social, cnpj, inscricao, endereco, whatsapp, email,
      fiscal_id, fiscal_nome, fiscal_matricula, hash_conteudo_sha256, hash_pdf_sha256, hash_manifesto_sha256, hashes_anexos,
      pdf_path, retifica_documento_id, ia_sugestao, ia_revisao, payload, emitido_em,
      prazo_dias, prazo_vencimento, auto_hipotese, intimacao_vinculada_id, dispositivo_autuacao_id, fundamento_autuacao_direta,
      sujeito_natureza, ciencia_regra, ciencia_regra_versao)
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
      v_prazo, v_venc, v_hip, v_int_id, v_disp, left(v_fund, 500),
      v_nat, v_regra, v_ver);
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
                            'entrega_situacao', 'AGUARDANDO_ASSINATURA', 'ciencia_regra', v_regra, 'ciencia_regra_versao', v_ver);
end $$;

drop function if exists public.dfp_srv_registrar_assinatura(uuid, text, text, text, text, jsonb, text, timestamptz);
create or replace function public.dfp_srv_registrar_assinatura(
  p_auth_uid uuid, p_documento_id text, p_pdf_path text, p_hash_sha256 text, p_status text, p_resultado jsonb,
  p_assinante text, p_data_assinatura timestamptz, p_nivel text default null)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores; v_d public.dfp_documentos; v_owner text; v_aceito boolean; v_id bigint; v_motivo text; v_govbr boolean;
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
  if not v_aceito and v_d.pdf_assinado_path is not null then v_motivo := 'ja_existe_versao_assinada'; end if;
  -- v2.11: em produção a cadeia até a raiz é obrigatória; gov.br do agente só com o decreto do nível mínimo (ou na transição)
  v_govbr := upper(coalesce(p_nivel, '')) = 'A2' or coalesce(p_resultado->'assinaturas'->-1->'assinante'->>'emissor', '') ~* '(gov\.?br|governo federal)';
  if v_aceito and p_status = 'VALIDA_SEM_CADEIA' and not app.demonstracao(v_d.tenant_id) then v_aceito := false; v_motivo := 'cadeia_nao_conferida'; end if;
  if v_aceito and v_govbr and not app.ato_nivel_ok(v_d.tenant_id) and not app.em_transicao(v_d.tenant_id) then
    v_aceito := false; v_motivo := 'govbr_sem_decreto_nivel_minimo';
  end if;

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
    'motivo', v_motivo);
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
  -- v2.11: a assinatura eletrônica do SEI depende do decreto do nível mínimo (Lei 14.063/2020, art. 5º), salvo na transição
  if not app.ato_nivel_ok(v.tenant_id) and not app.em_transicao(v.tenant_id) then
    raise exception 'DFP: assinatura pelo SEI sem o decreto do nível mínimo (Lei 14.063/2020, art. 5º) — assine com ICP-Brasil' using errcode = '22023';
  end if;
  update public.dfp_documentos set assinatura_meio = 'SEI', sei_protocolo = left(trim(p_protocolo), 80), assinatura_status = 'VALIDA',
         assinatura_assinante = left(trim(p_assinante), 160), assinatura_data = coalesce(p_assinado_em, now()), assinatura_verificada_em = now(),
         status_doc = case when status_doc = 'EMITIDO' then 'ASSINADO' else status_doc end,
         entrega_situacao = case when entrega_situacao = 'AGUARDANDO_ASSINATURA' then 'PRONTO_PARA_ENTREGA' else entrega_situacao end
   where id = v.id;
  perform app.auditar('ASSINATURA_SEI_REGISTRADA', 'documento', v.numero_doc, jsonb_build_object('protocolo', p_protocolo), v.tenant_id);
  return jsonb_build_object('assinatura_meio', 'SEI');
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
  v_ciencia timestamptz; v_entregue timestamptz; c public.dfp_ciencias; v_comp public.dfp_ciencia_comprovantes;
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
  select * into c from public.dfp_ciencias x where x.id = v_d.ciencia_registro_id;
  select * into v_comp from public.dfp_ciencia_comprovantes x where x.ciencia_id = v_d.ciencia_registro_id;
  return jsonb_build_object(
    'status', 'autentico',
    -- v2.11: nível da ciência × mínimo do ato, qualidade e iniciais do recebedor (sem nome por extenso e sem CPF), prazo e comprovante
    'ciencia_nivel', c.nivel, 'ciencia_nivel_minimo', c.nivel_minimo,
    'ciencia_atende', case when c.id is null or c.nivel is null then null else c.nivel_minimo is null or app.nivel_rank(c.nivel) >= app.nivel_rank(c.nivel_minimo) end,
    'ciencia_ocorrida_em', c.ocorrida_ts, 'prazo_inicio', v_d.prazo_inicio, 'recebedor_qualidade', c.qualidade,
    'recebedor_iniciais', case when c.recebedor_nome is not null then app.iniciais(c.recebedor_nome) end,
    'ciencia_vigente', app.ciencia_vigente(v_d), 'comprovante_disponivel', c.nivel is not null, 'comprovante_sha256', v_comp.sha256,
    'sujeito_natureza', v_d.sujeito_natureza,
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
    'email_entregue_em', v_entregue,
    'link_acessado_em', v_ciencia,
    'retificado_por', v_novo,
    'assinatura_meio', v_d.assinatura_meio,
    'entrega_situacao', v_d.entrega_situacao,
    'ciencia_em', v_d.ciencia_em,
    'ciencia_meio', v_d.ciencia_meio,
    'prazo_vencimento', v_d.prazo_vencimento,
    'cancelado_em', v_d.cancelado_em,
    'pdf_disponivel', v_d.pdf_path is not null);
end $$;

create or replace function public.dfp_admin_salvar_preferencias(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_novo jsonb := '{}'::jsonb; k text; v jsonb; n text; c jsonb; v_cfg jsonb; v_antes jsonb;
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
       or (p->'prazos' ? 'minimo_intimacao_dias' and coalesce(p->'prazos'->>'minimo_intimacao_dias', '') !~ '^([1-9]|[1-5]\d|60)$')
       or (p->'prazos' ? 'inicio_dia_util' and jsonb_typeof(p->'prazos'->'inicio_dia_util') <> 'boolean')
       or exists (select 1 from jsonb_object_keys(p->'prazos') x where x not in ('contagem', 'feriados', 'minimo_intimacao_dias', 'inicio_dia_util', 'prorrogar_dia_util'))
       or (p->'prazos' ? 'prorrogar_dia_util' and coalesce(p->'prazos'->>'prorrogar_dia_util', '') <> 'true') then
      raise exception 'DFP: configuração de prazos inválida';
    end if;
    v_novo := v_novo || jsonb_build_object('prazos', coalesce((select case when jsonb_typeof(t.settings->'prazos') = 'object' then t.settings->'prazos' end
                                                                  from public.tenants t where t.slug = v_me.tenant_id), '{}'::jsonb) || (p->'prazos'));
  end if;
  if p ? 'ciencia' then
    -- v2.11: Código de Posturas — pessoal, edital no DO, AR e eletrônico COM confirmação; nada de tácita
    c := p->'ciencia';
    if jsonb_typeof(c) <> 'object' then raise exception 'DFP: configuração de ciência inválida'; end if;
    if c ?| array['eletronica_tacita_dias', 'whatsapp_envio_gera_ciencia', 'nivel_minimo_recebedor', 'otp'] then
      raise exception 'DFP: ciência tácita, WhatsApp enviado como ciência, OTP e "nível mínimo do recebedor" foram extintos — o Código de Posturas exige confirmação';
    end if;
    v_antes := app.cfg_ciencia(v_me.tenant_id);
    v_cfg := coalesce((select case when jsonb_typeof(t.settings->'ciencia') = 'object' then t.settings->'ciencia' end from public.tenants t where t.slug = v_me.tenant_id), '{}'::jsonb);
    if c ? 'fundamento' then
      if jsonb_typeof(c->'fundamento') <> 'object' then raise exception 'DFP: fundamento legal inválido'; end if;
      for k, v in select * from jsonb_each(c->'fundamento') loop
        if k in ('lei_posturas', 'artigo_ciencia', 'ato_nivel_minimo', 'lei_processo_local', 'lei_dte') then
          if jsonb_typeof(v) <> 'string' or length(v #>> '{}') > 300 then raise exception 'DFP: fundamento legal inválido (%; até 300 caracteres)', k; end if;
        elsif k = 'edital_pos_recusa' then
          if jsonb_typeof(v) <> 'boolean' then raise exception 'DFP: edital após recusa deve ser sim/não'; end if;
        else raise exception 'DFP: campo de fundamento desconhecido (%)', k;
        end if;
      end loop;
      v_cfg := v_cfg || jsonb_build_object('fundamento', coalesce(case when jsonb_typeof(v_cfg->'fundamento') = 'object' then v_cfg->'fundamento' end, '{}'::jsonb) || (c->'fundamento'));
    end if;
    if c ? 'meios' then
      if jsonb_typeof(c->'meios') <> 'array' or exists (select 1 from jsonb_array_elements_text(c->'meios') m
           where m not in ('PESSOAL', 'AR', 'EDITAL', 'ELETRONICO_CONFIRMADO', 'DOMICILIO_ELETRONICO')) then
        raise exception 'DFP: meios de ciência inválidos (PESSOAL, AR, EDITAL, ELETRONICO_CONFIRMADO, DOMICILIO_ELETRONICO)';
      end if;
      if not (c->'meios' ?& array['PESSOAL', 'AR', 'EDITAL']) then
        raise exception 'DFP: pessoal, AR e edital são meios do Código de Posturas e não podem ser retirados';
      end if;
      v_cfg := v_cfg || jsonb_build_object('meios', c->'meios');
    end if;
    if (v_cfg->'meios') ? 'DOMICILIO_ELETRONICO' and coalesce(v_cfg->'fundamento'->>'lei_dte', '') = '' then
      raise exception 'DFP: o domicílio eletrônico só existe com lei (informe a lei do DTE no fundamento)';
    end if;
    if c ? 'nivel_minimo' then
      if jsonb_typeof(c->'nivel_minimo') <> 'object' then raise exception 'DFP: nível mínimo inválido'; end if;
      for k, v in select * from jsonb_each(c->'nivel_minimo') loop
        if k not in ('TERMO DE ORIENTAÇÃO', 'NOTIFICAÇÃO INFORMATIVA', 'NOTIFICAÇÃO', 'INTIMAÇÃO', 'AUTO DE INFRAÇÃO') or jsonb_typeof(v) <> 'object' then
          raise exception 'DFP: nível mínimo inválido para %', k;
        end if;
        for n in select * from jsonb_object_keys(v) loop
          if n not in ('PF', 'PJ') or coalesce(v->>n, '') not in ('S1', 'N2', 'Q3') then raise exception 'DFP: nível mínimo inválido para % (%)', k, n; end if;
          if app.nivel_rank(v->>n) < (case when k in ('TERMO DE ORIENTAÇÃO', 'NOTIFICAÇÃO INFORMATIVA') then 1 else 2 end) then
            raise exception 'DFP: nível mínimo abaixo do piso legal para % (%): S1 só no Termo de Orientação e na Notificação meramente informativa', k, n;
          end if;
        end loop;
      end loop;
      v_cfg := v_cfg || jsonb_build_object('nivel_minimo', coalesce(case when jsonb_typeof(v_cfg->'nivel_minimo') = 'object' then v_cfg->'nivel_minimo' end, '{}'::jsonb) || (c->'nivel_minimo'));
    end if;
    if c ? 'pj_colaborador_auto' then
      if coalesce(c->>'pj_colaborador_auto', '') not in ('exige_gerente_ausente', 'nao_aceita') then raise exception 'DFP: colaborador no Auto de PJ: exige_gerente_ausente | nao_aceita'; end if;
      v_cfg := v_cfg || jsonb_build_object('pj_colaborador_auto', c->'pj_colaborador_auto');
    end if;
    foreach n in array array['procurador_poderes_especificos', 'ar_mao_propria_pf'] loop
      if c ? n then
        if jsonb_typeof(c->n) <> 'array' or exists (select 1 from jsonb_array_elements_text(c->n) x
             where x not in ('TERMO DE ORIENTAÇÃO', 'NOTIFICAÇÃO', 'INTIMAÇÃO', 'AUTO DE INFRAÇÃO')) then
          raise exception 'DFP: lista de tipos inválida (%)', n;
        end if;
        if not ((c->n) ? 'AUTO DE INFRAÇÃO') then raise exception 'DFP: o Auto de Infração não pode sair de % (rigor mínimo)', n; end if;
        v_cfg := v_cfg || jsonb_build_object(n, c->n);
      end if;
    end loop;
    for k, v in select x.k, x.v from (values ('edital_dias', '"15-60"'::jsonb), ('edital_diligencias_minimas', '"2-5"'::jsonb),
        ('eletronico_prazo_confirmacao_dias_uteis', '"3-10"'::jsonb), ('eletronico_link_validade_dias', '"5-90"'::jsonb), ('confirmacao_presencial_minutos', '"5-240"'::jsonb),
        ('govbr_prazo_horas', '"1-72"'::jsonb), ('via_fisica_prazo_arquivo_dias', '"1-30"'::jsonb), ('pii_retencao_anos', '"5-30"'::jsonb)) as x(k, v) loop
      if c ? k then
        if coalesce(c->>k, '') !~ '^\d{1,4}$' or (c->>k)::integer < split_part(v #>> '{}', '-', 1)::integer or (c->>k)::integer > split_part(v #>> '{}', '-', 2)::integer then
          raise exception 'DFP: % deve estar entre % e %', k, split_part(v #>> '{}', '-', 1), split_part(v #>> '{}', '-', 2);
        end if;
        v_cfg := v_cfg || jsonb_build_object(k, (c->>k)::integer);
      end if;
    end loop;
    if coalesce((v_cfg->>'eletronico_link_validade_dias')::integer, 30) < 2 * coalesce((v_cfg->>'eletronico_prazo_confirmacao_dias_uteis')::integer, 5) then
      raise exception 'DFP: a validade do link (dias) deve ser pelo menos o dobro do prazo de confirmação (dias úteis)';
    end if;
    v_cfg := v_cfg - 'eletronica_tacita_dias' - 'whatsapp_envio_gera_ciencia' - 'nivel_minimo_recebedor' - 'otp';
    v_novo := v_novo || jsonb_build_object('ciencia', v_cfg);
  end if;
  update public.tenants set settings = settings || v_novo where slug = v_me.tenant_id;
  perform app.auditar('PREFERENCIAS_ALTERADAS', 'tenant', v_me.tenant_id, jsonb_build_object('chaves', (select jsonb_agg(x) from jsonb_object_keys(v_novo) x)), v_me.tenant_id);
  if v_novo ? 'ciencia' then
    perform app.auditar('PREFERENCIAS_CIENCIA_ALTERADAS', 'tenant', v_me.tenant_id, jsonb_build_object('antes', v_antes, 'depois', app.cfg_ciencia(v_me.tenant_id)), v_me.tenant_id);
    perform app.ciencia_versao_atual(v_me.tenant_id);
  end if;
  return (select t.settings from public.tenants t where t.slug = v_me.tenant_id);
end $$;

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
  -- v2.11: defesa protocolada sem ciência vigente = comparecimento espontâneo (Lei 9.784/1999, art. 26, §5º)
  if not app.ciencia_vigente(v_doc) and v_doc.assinatura_meio is not null and v_doc.status_doc not in ('CANCELADO', 'RETIFICADO', 'RASCUNHO') then
    perform app.registrar_entrega(v_doc, 'COMPARECIMENTO', 'COMPARECEU', jsonb_build_object('protocolo', left(trim(p_protocolo), 60), 'data', p_data,
      'origem', 'DEFESA_PROTOCOLADA'), v_me.id);
    perform app.registrar_ciencia(v_doc, 'COMPARECIMENTO', p_data, null, 'COMPARECIMENTO', 'NAO_SE_APLICA', jsonb_build_object('protocolo',
      left(trim(p_protocolo), 60), 'fundamento', 'Lei 9.784/1999, art. 26, §5º (comparecimento supre a intimação)'), v_me.id);
  end if;
  update public.dfp_entrega_pii set retencao_suspensa = true where entrega_id in (select e.id from public.dfp_entregas e where e.documento_id = v_doc.id);
  insert into public.dfp_contencioso (tenant_id, documento_id, instancia, tipo, protocolo, protocolado_em, criado_por)
  values (v_me.tenant_id, v_doc.id, v_inst, case v_inst when 1 then 'DEFESA' else 'RECURSO' end, left(trim(p_protocolo), 60), p_data, v_me.id)
  returning id into v_id;
  perform app.auditar('CONTENCIOSO_PROTOCOLADO', 'documento', v_doc.id, jsonb_build_object('instancia', v_inst, 'protocolo', p_protocolo), v_me.tenant_id);
  return jsonb_build_object('id', v_id, 'instancia', v_inst, 'tipo', case v_inst when 1 then 'DEFESA' else 'RECURSO' end, 'exigibilidade_suspensa', true);
end $$;

-- situação do auto: a defesa conta da CIÊNCIA vigente, a partir do 1º dia útil seguinte, pelo motor de prazos do município
create or replace function app.situacao_auto(p_doc public.dfp_documentos, p_hoje date, p_prazo_defesa int) returns text
language sql stable security definer set search_path = ''
as $$ select case
  when exists (select 1 from public.dfp_auditoria a where a.entidade_id = p_doc.id and a.acao = 'MULTA_LANCADA') then 'LANCADO'
  when exists (select 1 from public.dfp_contencioso c where c.documento_id = p_doc.id and c.status = 'EM_ANALISE') then 'SUSPENSO'
  when exists (select 1 from public.dfp_contencioso c where c.documento_id = p_doc.id and c.status = 'PROCEDENTE') then 'ANULADO'
  when exists (select 1 from public.dfp_contencioso c where c.documento_id = p_doc.id) then 'DEFINITIVO'
  when p_doc.ciencia_em is null then 'AGUARDANDO_CIENCIA'
  when p_doc.entrega_situacao <> 'CIENTE' then 'CIENCIA_A_RENOVAR'
  when coalesce(p_doc.prazo_vencimento, app.vencimento(p_doc.tenant_id, coalesce(p_doc.prazo_inicio, app.prazo_inicio(p_doc.tenant_id, p_doc.ciencia_em)) - 1, p_prazo_defesa)) < p_hoje then 'DEFINITIVO'
  else 'EM_PRAZO_DE_DEFESA' end $$;

-- extrato do edital: conteúdo mínimo do art. 26, §1º, da Lei 9.784/1999 (sem o inteiro teor; LAI, art. 31)
create or replace function public.dfp_edital_extrato(p_tipo text default null, p_desde date default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_cfg jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'ciencia_revistoria', 'Ciência, Prazos e Revistoria');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: extrato de edital é atribuição da chefia' using errcode = '42501'; end if;
  v_cfg := app.cfg_ciencia(v_me.tenant_id);
  return coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'tipo', o.tipo, 'numero', o.numero_doc, 'emitido_em', (o.emitido_em at time zone app.fuso(o.tenant_id))::date,
      'razao', o.razao_social, 'natureza', coalesce(o.sujeito_natureza, app.natureza_documento(o.cnpj)),
      'documento', case when app.natureza_documento(o.cnpj) = 'PJ' then o.cnpj else app.cpf_mascarado(o.cnpj) end,
      'inscricao', o.inscricao, 'endereco', o.endereco, 'prazo_dias', o.prazo_dias,
      'finalidade', case o.tipo when 'INTIMAÇÃO' then 'cumprir a exigência no prazo, contado da ciência' when 'AUTO DE INFRAÇÃO' then 'ciência da autuação e prazo de defesa'
                                else 'ciência do ato' end,
      'fundamento', trim(coalesce(v_cfg->'fundamento'->>'lei_posturas', '') || ', ' || coalesce(v_cfg->'fundamento'->>'artigo_ciencia', ''), ', '),
      'edital_dias', coalesce((app.regra_do_documento(o)->>'edital_dias')::integer, app.cfg_int(v_cfg, 'edital_dias', 15, 15, 60)),
      'inicio_dia_util', coalesce((select (t.settings->'prazos'->>'inicio_dia_util')::boolean from public.tenants t where t.slug = o.tenant_id), true),
      'autorizado_em', (select max(e.registrado_em) from public.dfp_entregas e where e.documento_id = o.id and e.evento = 'EDITAL_AUTORIZADO'),
      'base', (select e.detalhes->>'base' from public.dfp_entregas e where e.documento_id = o.id and e.evento = 'EDITAL_AUTORIZADO' order by e.registrado_em desc limit 1))
      order by o.emitido_em)
    from public.dfp_documentos o
   where o.tenant_id = v_me.tenant_id and o.status_doc not in ('CANCELADO', 'RETIFICADO', 'RASCUNHO')
     and o.tipo in ('NOTIFICAÇÃO', 'INTIMAÇÃO', 'AUTO DE INFRAÇÃO')
     and (p_tipo is null or o.tipo = p_tipo) and (p_desde is null or o.emitido_em >= p_desde)
     and (o.ciencia_em is null or o.entrega_situacao <> 'CIENTE') and o.entrega_situacao = 'AGUARDANDO_EDITAL'
     and exists (select 1 from public.dfp_entregas e where e.documento_id = o.id and e.evento = 'EDITAL_AUTORIZADO')), '[]'::jsonb);
end $$;

-- registro avulso (Pós-Campo): só o Domicílio Eletrônico, e só com lei; os demais meios seguem a trilha da entrega
create or replace function public.dfp_registrar_ciencia(p_documento_id text, p_meio text, p_data date, p_detalhes jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_det jsonb := coalesce(p_detalhes, '{}'::jsonb); v_cfg jsonb; v_ent uuid;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  if p_meio <> 'DOMICILIO_ELETRONICO' then
    raise exception 'DFP: registre a ciência pela entrega do documento (pessoal, AR, edital ou eletrônico com confirmação)' using errcode = '22023';
  end if;
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: a ciência pelo domicílio eletrônico é registrada pela chefia' using errcode = '42501'; end if;
  v_cfg := app.cfg_ciencia(v_me.tenant_id);
  if not coalesce((v_cfg->'meios') ? 'DOMICILIO_ELETRONICO', false) or coalesce(v_cfg->'fundamento'->>'lei_dte', '') = '' then
    raise exception 'DFP: domicílio eletrônico não instituído por lei neste município' using errcode = '22023';
  end if;
  v := app.doc_para_entrega(p_documento_id, v_me);
  if length(coalesce(v_det->>'protocolo', '')) < 4 then raise exception 'DFP: informe o protocolo do Domicílio Eletrônico'; end if;
  if not app.arquivo_ciencia_ok(v_me.tenant_id, v_det->>'comprovante_path', v_det->>'comprovante_sha256', auth.uid()::text, v.id) then
    raise exception 'DFP: anexe o comprovante de leitura do Domicílio Eletrônico' using errcode = '22023';
  end if;
  if p_data is null or p_data > app.hoje(v_me.tenant_id) then raise exception 'DFP: data da ciência inválida' using errcode = '22023'; end if;
  v_ent := app.registrar_entrega(v, 'DOMICILIO', 'CONFIRMADO', jsonb_build_object('protocolo', left(v_det->>'protocolo', 80),
    'comprovante_path', v_det->>'comprovante_path', 'comprovante_sha256', v_det->>'comprovante_sha256'), v_me.id);
  return app.registrar_ciencia(v, 'DOMICILIO_ELETRONICO', p_data, null, 'DOMICILIO', 'NAO_SE_APLICA',
    jsonb_build_object('protocolo', left(v_det->>'protocolo', 80), 'entrega_id', v_ent, 'fundamento', v_cfg->'fundamento'->>'lei_dte'), v_me.id);
end $$;

-- 14. Permissões --------------------------------------------------------------------------------------------------------
do $$
declare f text;
begin
  foreach f in array array['public.dfp_ciencia_regra_previa(text, text, boolean, text)', 'public.dfp_ciencia_declaracoes_vigentes()',
      'public.dfp_entrega_situacao(text)', 'public.dfp_entregas_pendentes()', 'public.dfp_entrega_presencial(text, jsonb)',
      'public.dfp_entrega_teor_qr(text)', 'public.dfp_entrega_tentativa(text, jsonb)', 'public.dfp_entrega_diligencia(text, jsonb)',
      'public.dfp_entrega_recusa(text, text, text, text)', 'public.dfp_entrega_ar(text, text, jsonb)',
      'public.dfp_entrega_edital_autorizar(text, jsonb)', 'public.dfp_entrega_edital(text, jsonb)', 'public.dfp_entrega_whatsapp(text, text, jsonb)',
      'public.dfp_entrega_via_arquivada(text, jsonb)', 'public.dfp_ciencia_comparecimento(text, jsonb)', 'public.dfp_entrega_decisao_chefia(text, jsonb)',
      'public.dfp_ciencia_abrir_renovacao(text, text)', 'public.dfp_ciencia_relatorio_nao_vigentes()', 'public.dfp_pii_ler(uuid, text)',
      'public.dfp_emitir_documento(jsonb)', 'public.dfp_admin_salvar_preferencias(jsonb)', 'public.dfp_registrar_ciencia(text, text, date, jsonb)',
      'public.dfp_edital_extrato(text, date)', 'public.dfp_contencioso_registrar(text, text, date)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
  foreach f in array array['public.dfp_srv_email_destino_checar(text, text, jsonb, text)',
      'public.dfp_srv_entrega_email(text, bigint, text, text, jsonb, text)', 'public.dfp_srv_ciencia_email(text, bigint)',
      'public.dfp_srv_ciencias_tacitas(date)', 'public.dfp_srv_ciencia_eletronica(text, text, jsonb)', 'public.dfp_srv_ciencia_assinada(text, jsonb)',
      'public.dfp_srv_token_ciencia_dados(text)', 'public.dfp_srv_ciencia_acesso(text, text, text)',
      'public.dfp_srv_recebedor_prova(uuid, text, text, text, jsonb)', 'public.dfp_srv_recebedor_prova_token(text, text, jsonb)', 'public.dfp_srv_qsa_demo(text, text)',
      'public.dfp_srv_eletronico_sem_confirmacao(date)', 'public.dfp_srv_ancora_diaria(date)', 'public.dfp_srv_pii_anonimizar()',
      'public.dfp_srv_config_ciencia_pendente()', 'public.dfp_srv_comprovante_dados(text, text, text)',
      'public.dfp_srv_comprovante_registrar(uuid, text, text, text)', 'public.dfp_validar_documento(text, text, text, text)',
      'public.dfp_srv_registrar_assinatura(uuid, text, text, text, text, jsonb, text, timestamptz, text)',
      'public.dfp_srv_sei_assinatura(text, text, text, text, timestamptz)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
  foreach f in array array['app.req_header(text)', 'app.req_ip()', 'app.declaracao(text)', 'app.token_info(public.dfp_ciencia_tokens, public.dfp_documentos, public.dfp_entregas)',
      'app.token_recusa(public.dfp_ciencia_tokens, public.dfp_documentos, text, jsonb)', 'app.token_conferir_cpf(public.dfp_ciencia_tokens, public.dfp_documentos, text)',
      'app.eventos_sem_pii(text)', 'app.situacao_auto(public.dfp_documentos, date, int)', 'app.email_destino_checar(text, text, jsonb, text)',
      'app.apos_diligencia(text)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $$;

select app.instalar_trava_sandbox();
