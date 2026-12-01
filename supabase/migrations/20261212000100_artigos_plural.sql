-- v2.12 — dispositivo infringido e penalidade: aceitar a forma plural ("Arts. 191, 196, II e 201", "artigos 113 e 121").
-- Antes só "Art. N" passava, e o banco recusava até o texto que o próprio app sugeria a partir das regras do município
-- (ex.: "Lei nº 2.602/2008, Arts. 191, 196, II e 201"). Mesma função de 20261208000200, só muda a expressão v_art.
-- v2.13: ficha (demanda_id) de OUTRO município nunca é vinculada (a do próprio pode chegar depois, pelo talão offline).
-- Idempotente (create or replace).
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
  v_art text := '\m(arts?\.?|artigos?)\s*\d';   -- v2.12: aceita "Arts. 191, 196" e "artigos" (antes só "Art. N")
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
      case when exists (select 1 from public.dfp_demandas dm where dm.id = p_doc->>'demanda_id' and dm.tenant_id <> v_me.tenant_id) then null
           else nullif(p_doc->>'demanda_id', '') end, v_data_fato, left(p_doc->>'norma_versao_id', 80),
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
