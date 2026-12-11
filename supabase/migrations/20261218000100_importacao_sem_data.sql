-- =====================================================================
-- 2.14.5 — IMPORTAÇÃO: FICHA SEM DATA ENTRA COMO "DATA NÃO INFORMADA"
-- =====================================================================
-- Até a 2.14.4 a linha de "fichas" sem data legível era recusada (a menos que o gestor informasse uma data padrão). Agora:
--   • sem data e sem data padrão → a ficha entra, com data vazia e a marca dataNaoInformada no corpo (o app mostra
--     "data não informada"); a data padrão continua valendo para quem quiser usá-la (marcada como estimada)
--   • a ficha sem data entra SEM carimbo de distribuição, de início de campo e de conclusão (distribuida_em, campo_inicio_em,
--     concluida_em nulos): não conta em período nenhum de produtividade/painel e não cai no regime da assinatura do relatório
--     (que só olha fichas concluídas a partir da vigência)
--   • e o nulo PERMANECE nas edições seguintes (validação, sincronização): o gatilho da fase 4 preenche carimbo vazio com
--     "agora" a cada UPDATE, o que daria à ficha histórica a data do dia em que alguém a tocou. O gatilho da importação passa a
--     rodar também no UPDATE e, só para ficha com a marca dataNaoInformada, devolve o nulo de cada carimbo cujo evento já tinha
--     acontecido na importação (concluída → conclusão e campo; mesmo fiscal → distribuição). Evento NOVO (redistribuir para
--     outro fiscal, uma ficha "Cadastrada" ir a campo) carimba normalmente.
--   • sem data, não há como conferir futuro nem vigência: a linha não é recusada por isso
-- Idempotente. Depende de 20261217000100 (importação de planilhas).

-- 1. gatilho: carimbos da importação (INSERT) e preservação do "sem data" (UPDATE) -----------------------------------------
create or replace function app.demandas_importacao() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_raw text; v_em timestamptz;
begin
  if tg_op = 'UPDATE' then
    if coalesce(old.payload->>'dataNaoInformada', '') = 'true' then
      if old.status = 'Concluída' and new.status = 'Concluída' and old.concluida_em is null then new.concluida_em := null; end if;
      if old.status in ('Em atendimento', 'Concluída') and new.status in ('Em atendimento', 'Concluída') and old.campo_inicio_em is null then
        new.campo_inicio_em := null;
      end if;
      if coalesce(old.fiscal_id, '') <> '' and new.fiscal_id is not distinct from old.fiscal_id and old.distribuida_em is null then
        new.distribuida_em := null;
      end if;
    end if;
    return new;
  end if;
  if tg_op <> 'INSERT' or coalesce(current_setting('dfp.importacao', true), '') <> '1' then return new; end if;
  v_raw := coalesce(current_setting('dfp.importacao_em', true), '');
  if v_raw = 'sem-data' then
    new.distribuida_em := null; new.campo_inicio_em := null; new.concluida_em := null;
    return new;
  end if;
  v_em := nullif(v_raw, '')::timestamptz;
  if v_em is null then return new; end if;
  new.distribuida_em := case when coalesce(new.fiscal_id, '') <> '' then v_em end;
  new.campo_inicio_em := case when new.status in ('Em atendimento', 'Concluída') then v_em end;
  new.concluida_em := case when new.status = 'Concluída' then v_em end;
  return new;
end $$;
drop trigger if exists dfp_demandas_zy_importacao on public.dfp_demandas;
create trigger dfp_demandas_zy_importacao before insert or update on public.dfp_demandas
  for each row execute function app.demandas_importacao();

-- 2. uma linha de "fichas": sem data → "data não informada" ------------------------------------------------------------------
create or replace function app.imp_linha_ficha(p_me public.dfp_servidores, p_l jsonb, p_op jsonb, p_vistos text[], p_arquivo text, p_linha integer)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_razao text := app.imp_texto(p_l, 'razao', 250);
  v_end text := app.imp_texto(p_l, 'endereco', 250);
  v_bairro text := app.imp_texto(p_l, 'bairro', 80);
  v_ref text := app.imp_texto(p_l, 'referencia', 120);
  v_dj jsonb := app.imp_documento(p_l->>'documento');
  v_doc text := v_dj->>'doc';
  v_insc text := app.imp_texto(p_l, 'inscricao', 40);
  v_mat text := app.imp_texto(p_l, 'fiscal_matricula', 40);
  v_nome text := app.imp_texto(p_l, 'fiscal_nome', 120);
  v_num text := app.imp_texto(p_l, 'numero_ficha', 60);
  v_int text := app.imp_texto(p_l, 'intimacao_num', 60);
  v_not text := app.imp_texto(p_l, 'notificacao_num', 60);
  v_ai text := app.imp_texto(p_l, 'auto_num', 60);
  v_data date := app.data_valida(p_l->>'data');
  v_hora text := app.imp_texto(p_l, 'hora', 5);
  v_est boolean := false; v_hest boolean := false; v_sd boolean := false;
  v_fus text := app.fuso(p_me.tenant_id); v_vig timestamptz; v_em timestamptz;
  v_f public.dfp_servidores; v_coord text; v_chave text; v_id text; v_ficha text; v_pl jsonb;
  v_status text := coalesce(nullif(p_op->>'status', ''), 'Concluída');
  v_valid text := coalesce(nullif(p_op->>'validacao', ''), 'Pendente');
  v_sem boolean := coalesce((p_op->>'permitir_sem_fiscal')::boolean, false);
  v_antes integer; v_depois integer; v_aviso text[] := '{}'; v_alvo_chave text;
begin
  if v_razao is null and v_end is null then raise exception 'DFP: linha sem razão social/nome e sem endereço' using errcode = '22023'; end if;
  v_razao := coalesce(v_razao, v_end);
  if v_status not in ('Cadastrada', 'Em atendimento', 'Concluída') then raise exception 'DFP: situação inválida para a importação: %', v_status using errcode = '22023'; end if;
  if v_valid not in ('Pendente', 'Validada') then raise exception 'DFP: validação inválida para a importação: %', v_valid using errcode = '22023'; end if;
  if v_valid = 'Validada' and v_status <> 'Concluída' then
    raise exception 'DFP: só ficha concluída pode entrar como validada' using errcode = '22023';
  end if;
  -- vigência da assinatura do relatório (0.6), se instalada; sem ela, não há regime a respeitar
  if to_regprocedure('app.assinatura_vigencia()') is not null then execute 'select app.assinatura_vigencia()' into v_vig; end if;
  if not (v_dj->>'ok')::boolean then
    v_aviso := v_aviso || ('documento ignorado: ' || (v_dj->>'motivo'))::text;
  end if;
  -- data da vistoria; sem ela, a padrão informada pelo gestor (marcada como estimada); sem nenhuma, a ficha entra com
  -- "data não informada" (2.14.5): sem data no corpo e sem carimbos de distribuição/campo/conclusão
  if v_data is null then
    v_data := app.data_valida(p_op->>'data_padrao');
    if v_data is not null then v_est := true; else v_sd := true; end if;
  end if;
  if v_hora is not null and v_hora ~ '^([01]?[0-9]|2[0-3]):[0-5][0-9]$' then
    v_hora := lpad(split_part(v_hora, ':', 1), 2, '0') || ':' || split_part(v_hora, ':', 2);
  else v_hora := null; v_hest := true; end if;
  if not v_sd then v_em := (to_char(v_data, 'YYYY-MM-DD') || ' ' || coalesce(v_hora, '12:00'))::timestamp at time zone v_fus; end if;
  if v_sd then v_aviso := v_aviso || 'data não informada'::text; end if;
  if v_em > now() then raise exception 'DFP: data da vistoria no futuro (%)', to_char(v_data, 'DD/MM/YYYY') using errcode = '22023'; end if;
  if v_status = 'Concluída' and v_vig is not null and v_em >= v_vig then
    raise exception 'DFP: a data % é de depois que o relatório assinado passou a valer (%): ficha concluída nesse período exige a assinatura do fiscal — não pode ser importada',
      to_char(v_data, 'DD/MM/YYYY'), to_char(v_vig at time zone v_fus, 'DD/MM/YYYY') using errcode = '22023';
  end if;
  -- fiscal
  v_f := app.imp_servidor(p_me.tenant_id, v_mat, v_nome);
  if v_f.id is null and not v_sem then
    raise exception 'DFP: fiscal não encontrado no cadastro do município (matrícula %, nome %) — cadastre o servidor ou marque "importar mesmo sem fiscal"',
      coalesce(v_mat, 'não informada'), coalesce(v_nome, 'não informado') using errcode = '22023';
  end if;
  if v_f.id is null then v_aviso := v_aviso || 'ficha sem fiscal designado'::text; end if;
  if p_me.role = 'coordenador' then
    if v_f.id is not null and lower(btrim(v_f.coord)) is distinct from lower(btrim(p_me.coord)) then
      raise exception 'DFP: o fiscal % é de outra coordenação — o coordenador importa só fichas da própria coordenação', v_f.nome using errcode = '42501';
    end if;
    v_coord := p_me.coord;
    if nullif(btrim(p_op->>'coordenacao'), '') is not null and lower(btrim(p_op->>'coordenacao')) is distinct from lower(btrim(p_me.coord)) then
      raise exception 'DFP: o coordenador só importa para a própria coordenação' using errcode = '42501';
    end if;
  else
    v_coord := coalesce(nullif(btrim(p_op->>'coordenacao'), ''), v_f.coord, '');
  end if;
  -- identidade (idempotência): o número do arquivo, se houver; senão tudo o que identifica a vistoria
  v_chave := 'F:' || coalesce('N' || v_num, md5(concat_ws('|', coalesce(v_f.id, v_mat, v_nome, ''), coalesce(to_char(v_data, 'YYYY-MM-DD'), 'sem-data'), coalesce(v_hora, ''),
                lower(coalesce(v_razao, '')), lower(coalesce(v_end, '')), coalesce(v_doc, ''), lower(coalesce(v_ref, '')))));
  v_alvo_chave := case when v_doc is not null then 'E:' || v_doc
                       when length(regexp_replace(coalesce(v_insc, ''), '[^0-9A-Za-z]', '', 'g')) >= 4 then 'E:I' || regexp_replace(v_insc, '[^0-9A-Za-z]', '', 'g')
                       when app.endereco_norm(v_end) is not null then 'E:A' || app.endereco_norm(v_end) end;
  if v_chave = any (p_vistos) then
    return jsonb_build_object('acao', 'ignorada', 'chave', v_chave, 'aviso', 'repetida no arquivo');
  end if;
  v_id := 'imp_' || left(md5(p_me.tenant_id || '|' || v_chave), 24);
  if exists (select 1 from public.dfp_demandas d where d.id = v_id) then
    return jsonb_build_object('acao', 'ignorada', 'chave', v_chave, 'aviso', 'já importada antes');
  end if;
  v_ficha := coalesce(v_num, 'IMP-' || upper(substr(md5(v_id), 1, 8)));
  v_pl := jsonb_strip_nulls(jsonb_build_object(
    'id', v_id, 'spItemId', null, 'numeroFicha', v_ficha, 'status', v_status, 'prioridade', 'Normal',
    'fiscalId', v_f.id, 'coord', nullif(v_coord, ''), 'dataCriacao', coalesce(to_char(v_data, 'YYYY-MM-DD'), ''), 'data', coalesce(to_char(v_data, 'YYYY-MM-DD'), ''),
    'horario', coalesce(v_hora, case when v_sd then '' else '09:00' end), 'canal', coalesce(app.imp_texto(p_l, 'origem', 60), 'Processo'),
    'tipoAcao', coalesce(app.imp_texto(p_l, 'tipo_acao', 60), '1ª Diligência'), 'referencia', v_ref,
    'razaoSocial', v_razao, 'endereco', v_end, 'bairro', v_bairro, 'inscricaoMunicipal', v_insc, 'cnpj', coalesce(v_doc, ''),
    'alvara', app.imp_texto(p_l, 'alvara', 40), 'irregularidades', app.imp_texto(p_l, 'medida', 400),
    'situacaoImportada', app.imp_texto(p_l, 'situacao', 60), 'relatorio', app.imp_texto(p_l, 'observacoes', 1000),
    'notificado', v_not is not null, 'notificadoNum', coalesce(v_not, ''),
    'intimado', v_int is not null, 'intimadoNum', coalesce(v_int, ''),
    'autuado', v_ai is not null, 'autuadoNum', coalesce(v_ai, ''),
    'geoInfo', 'Importado de planilha', 'docsFiscais', '[]'::jsonb, 'fotos', '[]'::jsonb,
    'fiscalNomeOrigem', case when v_f.id is null then coalesce(v_nome, v_mat) end,
    'documentoInformado', case when not (v_dj->>'ok')::boolean then app.imp_texto(p_l, 'documento', 40) end,
    'dataEstimada', case when v_est then true end, 'horaEstimada', case when v_hest and not v_sd then true end,
    'dataNaoInformada', case when v_sd then true end,
    'validacaoStatus', v_valid, 'validacaoParecer', case when v_valid = 'Validada' then 'Ficha histórica importada de planilha' else '' end,
    'validacaoAutor', case when v_valid = 'Validada' then p_me.nome else '' end,
    'validacaoData', case when v_valid = 'Validada' then to_char(now() at time zone v_fus, 'DD/MM/YYYY HH24:MI') else '' end,
    'importacao', jsonb_build_object('arquivo', p_arquivo, 'linha', p_linha, 'em', now(), 'por', p_me.id)));
  select count(*) into v_antes from public.dfp_alvos a where a.tenant_id = p_me.tenant_id;
  perform set_config('dfp.importacao', '1', true);
  perform set_config('dfp.importacao_em', coalesce(v_em::text, 'sem-data'), true);
  insert into public.dfp_demandas (id, tenant_id, numero_ficha, status, fiscal_id, fiscal_email, coordenacao, referencia_sei, razao_social, bairro,
                                   cnpj, validacao_status, validacao_autor_id, validacao_em, payload)
  values (v_id, p_me.tenant_id, v_ficha, v_status, v_f.id, coalesce(v_f.email, ''), coalesce(v_coord, ''), coalesce(v_ref, ''), left(v_razao, 250),
          coalesce(v_bairro, ''), coalesce(v_doc, ''), v_valid, case when v_valid = 'Validada' then p_me.id end, case when v_valid = 'Validada' then now() end, v_pl);
  perform set_config('dfp.importacao', '', true);
  perform set_config('dfp.importacao_em', '', true);
  select count(*) into v_depois from public.dfp_alvos a where a.tenant_id = p_me.tenant_id;
  return jsonb_build_object('acao', 'criada', 'chave', v_chave, 'alvo_novo', v_depois > v_antes, 'alvo_chave', v_alvo_chave,
                            'aviso', nullif(array_to_string(v_aviso, '; '), ''));
end $$;

do $$
declare f text;
begin
  foreach f in array array['app.demandas_importacao()', 'app.imp_linha_ficha(public.dfp_servidores, jsonb, jsonb, text[], text, integer)'] loop
    execute format('revoke all on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then
      execute format('revoke all on function %s from anon, authenticated, service_role', f);
    end if;
  end loop;
end $$;

notify pgrst, 'reload schema';

select app.instalar_trava_sandbox();
