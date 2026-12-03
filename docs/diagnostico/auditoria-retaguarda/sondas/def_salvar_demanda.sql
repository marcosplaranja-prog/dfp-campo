CREATE OR REPLACE FUNCTION public.dfp_salvar_demanda(p_demanda jsonb, p_versao_esperada integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_me public.dfp_servidores := app.exigir_servidor();
  v_id text := nullif(trim(coalesce(p_demanda->>'id', '')), '');
  v_old public.dfp_demandas;
  v_row public.dfp_demandas;
  v_existe boolean := false;
  v_payload jsonb;
  v_fiscal text; v_status text; v_valid text; v_ficha text; v_coord text; v_fim integer;
begin
  if v_id is null or length(v_id) > 80 or v_id !~ '^[A-Za-z0-9_.:-]+$' then
    raise exception 'DFP: identificador de demanda inválido' using errcode = '22023';
  end if;
  if pg_column_size(p_demanda) > 600000 then
    raise exception 'DFP: ficha excede 600 KB — anexos devem ir para o armazenamento' using errcode = '54000';
  end if;
  if coalesce(p_demanda->>'isTest', 'false') = 'true' then
    raise exception 'DFP: registros do Modo Teste não são gravados na nuvem' using errcode = '22023';
  end if;

  v_payload := p_demanda - '_versao' - '_conflito' - '_pendente';
  v_payload := v_payload || jsonb_build_object(
    'fotos', coalesce((select jsonb_agg(f - 'dataUrl') from jsonb_array_elements(
                        case when jsonb_typeof(v_payload->'fotos') = 'array' then v_payload->'fotos' else '[]'::jsonb end) f), '[]'::jsonb),
    'docsFiscais', coalesce((select jsonb_agg(f - 'dataUrl') from jsonb_array_elements(
                        case when jsonb_typeof(v_payload->'docsFiscais') = 'array' then v_payload->'docsFiscais' else '[]'::jsonb end) f), '[]'::jsonb));

  select * into v_old from public.dfp_demandas d where d.id = v_id for update;
  v_existe := found;

  if v_existe then
    if p_versao_esperada is not null and v_old.versao <> p_versao_esperada then
      return jsonb_build_object('status', 'conflito', 'versao_servidor', v_old.versao,
        'atualizado_por', v_old.atualizado_por, 'updated_at', v_old.updated_at,
        'servidor', v_old.payload || jsonb_build_object('_versao', v_old.versao));
    end if;
    v_fiscal := case when v_me.role = 'fiscal' then v_old.fiscal_id
                     else coalesce(nullif(v_payload->>'fiscalId', ''), v_old.fiscal_id) end;
    v_status := coalesce(nullif(v_payload->>'status', ''), v_old.status);
    if v_me.role = 'fiscal' then
      v_valid := coalesce(v_old.validacao_status, 'Pendente');
      if v_valid = 'Não Validada' and v_status = 'Concluída' then v_valid := 'Pendente'; end if;
      v_payload := v_payload || jsonb_strip_nulls(jsonb_build_object(
        'validacaoParecer', v_old.payload->'validacaoParecer',
        'validacaoData', v_old.payload->'validacaoData',
        'validacaoAutor', v_old.payload->'validacaoAutor'));
    else
      v_valid := coalesce(nullif(v_payload->>'validacaoStatus', ''), v_old.validacao_status, 'Pendente');
    end if;
    v_ficha := coalesce(nullif(v_old.numero_ficha, ''), nullif(v_payload->>'numeroFicha', ''), '');
    if v_ficha like 'PROV-%' and coalesce(v_payload->>'numeroFicha', '') not like 'PROV-%' then
      v_ficha := coalesce(nullif(v_payload->>'numeroFicha', ''), v_ficha);
    end if;
  else
    if v_me.role = 'fiscal' and coalesce(nullif(v_payload->>'fiscalId', ''), v_me.id) <> v_me.id then
      raise exception 'DFP: o fiscal só pode criar demandas próprias (ofício)' using errcode = '42501';
    end if;
    v_fiscal := case when v_me.role = 'fiscal' then v_me.id else nullif(v_payload->>'fiscalId', '') end;
    v_status := coalesce(nullif(v_payload->>'status', ''), 'Cadastrada');
    v_valid := case when v_me.role = 'fiscal' then 'Pendente' else coalesce(nullif(v_payload->>'validacaoStatus', ''), 'Pendente') end;
    v_ficha := coalesce(v_payload->>'numeroFicha', '');
  end if;

  if v_status not in ('Cadastrada', 'Em atendimento', 'Concluída') then raise exception 'DFP: status inválido: %', v_status; end if;
  if v_valid not in ('Pendente', 'Validada', 'Não Validada') then v_valid := 'Pendente'; end if;

  -- Número definitivo da ficha, se concluída sem número (ou com número provisório offline)
  if v_status = 'Concluída' and v_fiscal is not null and (v_ficha = '' or v_ficha like 'PROV-%') then
    select a.fim into v_fim from app.alocar_numeros(v_me.tenant_id, 'FICHA:' || v_fiscal, 0, 1) a;
    v_ficha := app.formatar_numero(v_me.tenant_id, 'FICHA:' || v_fiscal, 0, v_fim);
  end if;

  -- Autoria da validação é definida pelo servidor, não pelo aparelho
  if v_me.role <> 'fiscal' and v_valid is distinct from coalesce(v_old.validacao_status, 'Pendente') then
    v_payload := v_payload || jsonb_build_object('validacaoAutor', v_me.nome,
      'validacaoData', to_char(now() at time zone app.fuso(v_me.tenant_id), 'DD/MM/YYYY HH24:MI'));
  end if;

  select s.coord into v_coord from public.dfp_servidores s where s.id = v_fiscal;
  v_coord := coalesce(nullif(v_payload->>'coord', ''), v_coord, v_old.coordenacao, '');
  v_payload := v_payload || jsonb_build_object('numeroFicha', v_ficha, 'fiscalId', v_fiscal, 'status', v_status,
                                               'validacaoStatus', v_valid, 'coord', v_coord);

  if v_existe then
    update public.dfp_demandas d set
      numero_ficha = v_ficha, status = v_status, fiscal_id = v_fiscal,
      fiscal_email = coalesce((select s.email from public.dfp_servidores s where s.id = v_fiscal), ''),
      coordenacao = v_coord,
      referencia_sei = left(coalesce(v_payload->>'referencia', ''), 120),
      razao_social = left(coalesce(v_payload->>'razaoSocial', ''), 250),
      bairro = left(coalesce(v_payload->>'bairro', ''), 80),
      cnpj = upper(regexp_replace(coalesce(v_payload->>'cnpj', ''), '[^0-9A-Za-z]', '', 'g')),
      prazo_limite = app.data_valida(v_payload->>'prazoLimite'),
      validacao_status = v_valid,
      pdf_path = coalesce(nullif(v_payload->>'pdfPath', ''), d.pdf_path),
      payload = v_payload
    where d.id = v_id
    returning * into v_row;
  else
    insert into public.dfp_demandas (id, tenant_id, numero_ficha, status, fiscal_id, fiscal_email, coordenacao,
      referencia_sei, razao_social, bairro, cnpj, prazo_limite, validacao_status, pdf_path, payload)
    values (v_id, v_me.tenant_id, v_ficha, v_status, v_fiscal,
      coalesce((select s.email from public.dfp_servidores s where s.id = v_fiscal), ''), v_coord,
      left(coalesce(v_payload->>'referencia', ''), 120), left(coalesce(v_payload->>'razaoSocial', ''), 250),
      left(coalesce(v_payload->>'bairro', ''), 80),
      upper(regexp_replace(coalesce(v_payload->>'cnpj', ''), '[^0-9A-Za-z]', '', 'g')),
      app.data_valida(v_payload->>'prazoLimite'), v_valid, nullif(v_payload->>'pdfPath', ''), v_payload)
    returning * into v_row;
  end if;

  return jsonb_build_object('status', 'ok', 'versao', v_row.versao, 'numero_ficha', v_row.numero_ficha,
    'validacao_status', v_row.validacao_status, 'demanda', v_row.payload || jsonb_build_object('_versao', v_row.versao));
end $function$

