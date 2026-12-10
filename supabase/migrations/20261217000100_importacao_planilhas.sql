-- =====================================================================
-- 2.14.3 — IMPORTAÇÃO DE PLANILHAS PELO GESTOR (banco de empresas, fichas/vistorias e documentos fiscais em papel)
-- =====================================================================
-- O gestor (coordenador, diretor ou administrador) sobe uma planilha .xls/.xlsx/.csv no app; o app lê o arquivo NO APARELHO
-- (nada do arquivo vai para terceiros), mapeia as colunas e envia as linhas, em lotes, para public.dfp_importar_lote.
--   tipo "empresas"   → banco de empresas (dfp_alvos): cria o que falta; NUNCA sobrescreve o que já está cadastrado (só completa
--                       campo vazio)
--   tipo "fichas"     → fichas/vistorias já realizadas (histórico): entram como CONCLUÍDAS na data da vistoria, com os números
--                       de intimação/notificação/auto em papel no corpo da ficha (é de lá que o app e a consulta de documentos
--                       leem os documentos fiscais em papel); o banco de empresas é alimentado pelo gatilho da ficha
--   tipo "documentos" → números de intimação/notificação/auto em papel de fichas JÁ existentes (por nº da ficha, ou por
--                       CNPJ/CPF + data)
-- Regras:
--   • só a chefia (coordenador/diretor/admin); o coordenador só mexe em ficha/fiscal da própria coordenação; sandbox não grava
--   • SIMULAÇÃO (padrão): executa o MESMO caminho da gravação (gatilhos e validações inclusos) e desfaz cada linha — o relatório
--     é fiel ao que será gravado; nada fica no banco
--   • idempotente: o id da ficha importada é determinístico (município + chave da linha); subir a mesma planilha de novo não
--     duplica (a linha vem como "ignorada")
--   • linha com erro NÃO derruba o lote: as demais entram; o relatório diz a linha e o motivo
--   • ficha histórica entra com a data REAL da vistoria como conclusão (gatilho abaixo, só durante a importação): não cai no
--     regime da assinatura do relatório nem em "Precisa de você". Data a partir da vigência da assinatura, ou futura, é recusada
--   • CPF/CNPJ têm o dígito verificador conferido (CNPJ alfanumérico incluso); valor inválido nunca vai para o banco de empresas
--   • o fiscal é achado pela matrícula (ou, na falta, pelo nome); NÃO há "fiscal padrão" silencioso
--   • não consome a numeração oficial (série FICHA): a ficha importada leva o número do arquivo (se houver) ou IMP-<código>
--   • a trilha de auditoria guarda só contagens e o nome do arquivo — nunca o conteúdo das linhas
-- Idempotente (reaplicar é seguro). Depende de: esquema-base, SaaS Fase 1, sandbox, Fase 4, Fase 5 (dfp_alvos).
-- A assinatura do relatório (0.6, 20261216000100) é OPCIONAL: sem ela não há vigência a respeitar; aplicada depois, a vigência
-- começa no dia da aplicação e as fichas já importadas (concluídas antes) continuam fora do regime da assinatura.

-- 1. banco de empresas: endereço legível e origem do cadastro ------------------------------------------------------------
alter table public.dfp_alvos add column if not exists endereco text;
alter table public.dfp_alvos add column if not exists bairro text;
alter table public.dfp_alvos add column if not exists origem text;          -- 'importacao' (planilha do gestor) | null (criado pelas fichas)

-- 2. auxiliares ---------------------------------------------------------------------------------------------------------------
-- texto de uma chave do JSON: uma linha só, sem controle, no máximo n caracteres; "N/I", "N/A", "S/N", "-" e afins = vazio (null)
create or replace function app.imp_texto(p jsonb, k text, n integer default 250) returns text
language sql immutable set search_path = ''
as $$ select nullif(case when btrim(t) ~* '^(n/?i|n/?a|s/?n|-+|sem informa[cç][aã]o|n[aã]o informad[oa])$' then '' else left(btrim(t), n) end, '')
        from (select regexp_replace(coalesce(case when jsonb_typeof(p->k) in ('string', 'number') then p->>k end, ''), '[[:space:][:cntrl:]]+', ' ', 'g') as t) x $$;

-- CPF/CNPJ: {doc, tipo, ok, motivo}. Vazio/"N/I"/máscara ("xx") = sem documento (ok). Dígito verificador conferido; CNPJ
-- alfanumérico (valor = código ASCII − 48, como na regra da Receita) também.
create or replace function app.imp_documento(p text) returns jsonb
language plpgsql immutable set search_path = ''
as $$
declare v text := btrim(coalesce(p, '')); d text; i integer; s integer; d1 integer; d2 integer;
        w1 integer[] := array[5,4,3,2,9,8,7,6,5,4,3,2]; w2 integer[] := array[6,5,4,3,2,9,8,7,6,5,4,3,2];
begin
  if v = '' or v ~* '^(n/?i|n/?a|-+|x+[ .x-]*|sem .*|n[aã]o .*)$' then return jsonb_build_object('doc', null, 'tipo', null, 'ok', true); end if;
  if v ~* '^(rg|inscr|insc|ie\b|im\b|matr)' then
    return jsonb_build_object('doc', null, 'tipo', null, 'ok', false, 'motivo', 'o valor não é CPF nem CNPJ');
  end if;
  d := upper(regexp_replace(regexp_replace(v, '^(cnpj|cpf)\s*[:.\-]?\s*', '', 'i'), '[^0-9A-Za-z]', '', 'g'));
  if d ~ '^[0-9]{11}$' then
    if d ~ '^(.)\1{10}$' then return jsonb_build_object('doc', null, 'tipo', 'CPF', 'ok', false, 'motivo', 'CPF inválido (dígitos repetidos)'); end if;
    s := 0; for i in 1..9 loop s := s + substr(d, i, 1)::integer * (11 - i); end loop;
    d1 := case when 11 - s % 11 >= 10 then 0 else 11 - s % 11 end;
    s := 0; for i in 1..10 loop s := s + substr(d, i, 1)::integer * (12 - i); end loop;
    d2 := case when 11 - s % 11 >= 10 then 0 else 11 - s % 11 end;
    if d1 = substr(d, 10, 1)::integer and d2 = substr(d, 11, 1)::integer then
      return jsonb_build_object('doc', d, 'tipo', 'CPF', 'ok', true);
    end if;
    return jsonb_build_object('doc', null, 'tipo', 'CPF', 'ok', false, 'motivo', 'CPF inválido (dígito verificador não confere)');
  elsif d ~ '^[0-9A-Z]{12}[0-9]{2}$' then
    if d ~ '^(.)\1{13}$' then return jsonb_build_object('doc', null, 'tipo', 'CNPJ', 'ok', false, 'motivo', 'CNPJ inválido (dígitos repetidos)'); end if;
    s := 0; for i in 1..12 loop s := s + (ascii(substr(d, i, 1)) - 48) * w1[i]; end loop;
    d1 := case when s % 11 < 2 then 0 else 11 - s % 11 end;
    s := 0; for i in 1..13 loop s := s + (ascii(substr(d, i, 1)) - 48) * w2[i]; end loop;
    d2 := case when s % 11 < 2 then 0 else 11 - s % 11 end;
    if d1 = substr(d, 13, 1)::integer and d2 = substr(d, 14, 1)::integer then
      return jsonb_build_object('doc', d, 'tipo', 'CNPJ', 'ok', true);
    end if;
    return jsonb_build_object('doc', null, 'tipo', 'CNPJ', 'ok', false, 'motivo', 'CNPJ inválido (dígito verificador não confere)');
  end if;
  return jsonb_build_object('doc', null, 'tipo', null, 'ok', false, 'motivo', 'o valor não é CPF (11 dígitos) nem CNPJ (14 caracteres)');
end $$;

-- servidor pela matrícula (só dígitos, sem zeros à esquerda) ou, na falta, pelo nome (sem acento, sem caixa). Prefere o ativo.
-- Nenhum → null; mais de um → erro (a planilha precisa trazer a matrícula).
create or replace function app.imp_servidor(p_tenant text, p_matricula text, p_nome text) returns public.dfp_servidores
language plpgsql stable security definer set search_path = ''
as $$
declare v_mat text := ltrim(regexp_replace(coalesce(p_matricula, ''), '\D', '', 'g'), '0');
        v_nome text := regexp_replace(translate(lower(btrim(coalesce(p_nome, ''))), 'áàâãäéèêëíìîïóòôõöúùûüç', 'aaaaaeeeeiiiiooooouuuuc'), '\s+', ' ', 'g');
        r public.dfp_servidores; v_n integer;
begin
  if v_mat <> '' then
    select count(*) into v_n from public.dfp_servidores s
     where s.tenant_id = p_tenant and s.ativo and ltrim(regexp_replace(s.matricula, '\D', '', 'g'), '0') = v_mat;
    if v_n = 0 then
      select count(*) into v_n from public.dfp_servidores s
       where s.tenant_id = p_tenant and ltrim(regexp_replace(s.matricula, '\D', '', 'g'), '0') = v_mat;
      if v_n > 1 then raise exception 'DFP: mais de um servidor com a matrícula informada' using errcode = '22023'; end if;
      select * into r from public.dfp_servidores s where s.tenant_id = p_tenant and ltrim(regexp_replace(s.matricula, '\D', '', 'g'), '0') = v_mat;
    else
      if v_n > 1 then raise exception 'DFP: mais de um servidor ativo com a matrícula informada' using errcode = '22023'; end if;
      select * into r from public.dfp_servidores s where s.tenant_id = p_tenant and s.ativo and ltrim(regexp_replace(s.matricula, '\D', '', 'g'), '0') = v_mat;
    end if;
    if r.id is not null then return r; end if;
  end if;
  if v_nome <> '' then
    select count(*) into v_n from public.dfp_servidores s where s.tenant_id = p_tenant and s.ativo
       and regexp_replace(translate(lower(btrim(s.nome)), 'áàâãäéèêëíìîïóòôõöúùûüç', 'aaaaaeeeeiiiiooooouuuuc'), '\s+', ' ', 'g') = v_nome;
    if v_n > 1 then raise exception 'DFP: mais de um servidor ativo com esse nome — informe a matrícula' using errcode = '22023'; end if;
    select * into r from public.dfp_servidores s where s.tenant_id = p_tenant and s.ativo
       and regexp_replace(translate(lower(btrim(s.nome)), 'áàâãäéèêëíìîïóòôõöúùûüç', 'aaaaaeeeeiiiiooooouuuuc'), '\s+', ' ', 'g') = v_nome;
    if r.id is not null then return r; end if;
  end if;
  return null;
end $$;

-- 3. gatilho: a ficha importada leva a data REAL da vistoria (só dentro da importação) ----------------------------------
-- O gatilho da fase 4 carimba a conclusão com now(). Na importação, a RPC liga dfp.importacao e informa a data; este gatilho
-- (depois do da fase 4 e do alvo, antes dos da assinatura — ordem alfabética) troca o carimbo. Fora da RPC nada muda: o
-- ajuste só vale dentro da transação da RPC (set_config local), que nenhum usuário alcança pela API.
create or replace function app.demandas_importacao() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_em timestamptz;
begin
  if tg_op <> 'INSERT' or coalesce(current_setting('dfp.importacao', true), '') <> '1' then return new; end if;
  v_em := nullif(current_setting('dfp.importacao_em', true), '')::timestamptz;
  if v_em is null then return new; end if;
  new.distribuida_em := case when coalesce(new.fiscal_id, '') <> '' then v_em end;
  new.campo_inicio_em := case when new.status in ('Em atendimento', 'Concluída') then v_em end;
  new.concluida_em := case when new.status = 'Concluída' then v_em end;
  return new;
end $$;
drop trigger if exists dfp_demandas_zy_importacao on public.dfp_demandas;
create trigger dfp_demandas_zy_importacao before insert on public.dfp_demandas
  for each row execute function app.demandas_importacao();

-- 4. uma linha de "empresas" ----------------------------------------------------------------------------------------------
-- devolve {acao: criada|atualizada|ignorada, chave, alvo_chave, aviso}; erro = exceção (a RPC registra a linha)
create or replace function app.imp_linha_empresa(p_me public.dfp_servidores, p_l jsonb, p_vistos text[]) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_razao text := app.imp_texto(p_l, 'razao', 250);
  v_end text := app.imp_texto(p_l, 'endereco', 250);
  v_bairro text := app.imp_texto(p_l, 'bairro', 80);
  v_dj jsonb := app.imp_documento(p_l->>'documento');
  v_doc text := v_dj->>'doc';
  v_insc text := regexp_replace(coalesce(app.imp_texto(p_l, 'inscricao', 40), ''), '[^0-9A-Za-z]', '', 'g');
  v_norm text := app.endereco_norm(v_end);
  v_chave text; v_a public.dfp_alvos; v_mud integer := 0;
begin
  if v_razao is null then raise exception 'DFP: linha sem razão social/nome' using errcode = '22023'; end if;
  if not (v_dj->>'ok')::boolean then raise exception 'DFP: %', v_dj->>'motivo' using errcode = '22023'; end if;
  if length(v_insc) < 4 then v_insc := ''; end if;
  if v_doc is null and v_insc = '' and v_norm is null then
    raise exception 'DFP: informe CNPJ/CPF, inscrição municipal ou endereço (sem isso a empresa não pode ser identificada)' using errcode = '22023';
  end if;
  v_chave := 'E:' || coalesce(v_doc, case when v_insc <> '' then 'I' || v_insc else 'A' || v_norm end);
  if v_chave = any (p_vistos) then
    return jsonb_build_object('acao', 'ignorada', 'chave', v_chave, 'aviso', 'repetida no arquivo');
  end if;
  -- mesma precedência do resolvedor das fichas: CNPJ/CPF > inscrição > endereço (este só para quem não tem documento)
  if v_doc is not null then select * into v_a from public.dfp_alvos a where a.tenant_id = p_me.tenant_id and a.documento = v_doc; end if;
  if v_a.id is null and v_insc <> '' then
    select * into v_a from public.dfp_alvos a where a.tenant_id = p_me.tenant_id and a.inscricao = v_insc
      and (v_doc is null or a.documento = '' or a.documento = v_doc) order by a.criado_em limit 1;
  end if;
  if v_a.id is null and v_doc is null and v_norm is not null then
    select * into v_a from public.dfp_alvos a where a.tenant_id = p_me.tenant_id and a.endereco_norm = v_norm and a.documento = '' order by a.criado_em limit 1;
  end if;
  if v_a.id is null then
    insert into public.dfp_alvos (tenant_id, documento, inscricao, razao, endereco_norm, endereco, bairro, origem)
    values (p_me.tenant_id, coalesce(v_doc, ''), v_insc, v_razao, v_norm, v_end, v_bairro, 'importacao');
    return jsonb_build_object('acao', 'criada', 'chave', v_chave, 'alvo_chave', v_chave);
  end if;
  -- já existe: só completa o que está vazio (nunca sobrescreve)
  update public.dfp_alvos a set
    razao = case when a.razao = '' then v_razao else a.razao end,
    documento = case when a.documento = '' and v_doc is not null
                      and not exists (select 1 from public.dfp_alvos o where o.tenant_id = a.tenant_id and o.documento = v_doc) then v_doc else a.documento end,
    inscricao = case when a.inscricao = '' then v_insc else a.inscricao end,
    endereco_norm = coalesce(a.endereco_norm, v_norm), endereco = coalesce(a.endereco, v_end), bairro = coalesce(a.bairro, v_bairro),
    atualizado_em = now()
   where a.id = v_a.id
     and (a.razao = '' or (a.documento = '' and v_doc is not null) or (a.inscricao = '' and v_insc <> '')
          or (a.endereco_norm is null and v_norm is not null) or (a.endereco is null and v_end is not null) or (a.bairro is null and v_bairro is not null));
  get diagnostics v_mud = row_count;
  return jsonb_build_object('acao', case when v_mud > 0 then 'atualizada' else 'ignorada' end, 'chave', v_chave,
                            'aviso', case when v_mud = 0 then 'já cadastrada, sem dado novo' end);
end $$;

-- 5. uma linha de "fichas" --------------------------------------------------------------------------------------------------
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
  v_est boolean := false; v_hest boolean := false;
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
  -- data da vistoria (ou a padrão informada pelo gestor, marcada como estimada)
  if v_data is null then
    v_data := app.data_valida(p_op->>'data_padrao');
    v_est := true;
    if v_data is null then raise exception 'DFP: linha sem data da vistoria (informe uma "data para linhas sem data" ou corrija a planilha)' using errcode = '22023'; end if;
  end if;
  if v_hora is not null and v_hora ~ '^([01]?[0-9]|2[0-3]):[0-5][0-9]$' then
    v_hora := lpad(split_part(v_hora, ':', 1), 2, '0') || ':' || split_part(v_hora, ':', 2);
  else v_hora := null; v_hest := true; end if;
  v_em := (to_char(v_data, 'YYYY-MM-DD') || ' ' || coalesce(v_hora, '12:00'))::timestamp at time zone v_fus;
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
  v_chave := 'F:' || coalesce('N' || v_num, md5(concat_ws('|', coalesce(v_f.id, v_mat, v_nome, ''), to_char(v_data, 'YYYY-MM-DD'), coalesce(v_hora, ''),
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
    'fiscalId', v_f.id, 'coord', nullif(v_coord, ''), 'dataCriacao', to_char(v_data, 'YYYY-MM-DD'), 'data', to_char(v_data, 'YYYY-MM-DD'),
    'horario', coalesce(v_hora, '09:00'), 'canal', coalesce(app.imp_texto(p_l, 'origem', 60), 'Processo'),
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
    'dataEstimada', case when v_est then true end, 'horaEstimada', case when v_hest then true end,
    'validacaoStatus', v_valid, 'validacaoParecer', case when v_valid = 'Validada' then 'Ficha histórica importada de planilha' else '' end,
    'validacaoAutor', case when v_valid = 'Validada' then p_me.nome else '' end,
    'validacaoData', case when v_valid = 'Validada' then to_char(now() at time zone v_fus, 'DD/MM/YYYY HH24:MI') else '' end,
    'importacao', jsonb_build_object('arquivo', p_arquivo, 'linha', p_linha, 'em', now(), 'por', p_me.id)));
  select count(*) into v_antes from public.dfp_alvos a where a.tenant_id = p_me.tenant_id;
  perform set_config('dfp.importacao', '1', true);
  perform set_config('dfp.importacao_em', v_em::text, true);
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

-- 6. uma linha de "documentos" (intimação / notificação / auto de infração em papel) ----------------------------------------
create or replace function app.imp_linha_documento(p_me public.dfp_servidores, p_l jsonb, p_vistos text[]) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_tipo text := lower(translate(coalesce(app.imp_texto(p_l, 'tipo', 40), ''), 'çãáâéêíóôú', 'caaaeeioou'));
  v_campo text; v_numero text := app.imp_texto(p_l, 'numero', 60);
  v_ficha text := app.imp_texto(p_l, 'ficha', 60);
  v_dj jsonb := app.imp_documento(p_l->>'documento');
  v_data date := app.data_valida(p_l->>'data');
  v_d public.dfp_demandas; v_n integer; v_outro text; v_chave text; v_atual text; v_mud integer;
begin
  v_campo := case when v_tipo like 'intim%' then 'intimado' when v_tipo like 'notif%' then 'notificado'
                  when v_tipo like 'auto%' or v_tipo like 'ai' then 'autuado' end;
  if v_campo is null then raise exception 'DFP: tipo do documento não reconhecido (use Intimação, Notificação ou Auto de Infração)' using errcode = '22023'; end if;
  if v_numero is null then raise exception 'DFP: linha sem o número do documento' using errcode = '22023'; end if;
  if not (v_dj->>'ok')::boolean then raise exception 'DFP: %', v_dj->>'motivo' using errcode = '22023'; end if;
  v_chave := 'D:' || v_campo || ':' || lower(v_numero);
  if v_chave = any (p_vistos) then return jsonb_build_object('acao', 'ignorada', 'chave', v_chave, 'aviso', 'repetido no arquivo'); end if;
  if v_ficha is not null then
    select count(*) into v_n from public.dfp_demandas d where d.tenant_id = p_me.tenant_id and d.numero_ficha = v_ficha;
    if v_n = 0 then raise exception 'DFP: ficha % não encontrada', v_ficha using errcode = '22023'; end if;
    if v_n > 1 then raise exception 'DFP: mais de uma ficha com o nº % — corrija o número no sistema antes', v_ficha using errcode = '22023'; end if;
    select * into v_d from public.dfp_demandas d where d.tenant_id = p_me.tenant_id and d.numero_ficha = v_ficha;
  elsif v_dj->>'doc' is not null and v_data is not null then
    select count(*) into v_n from public.dfp_demandas d where d.tenant_id = p_me.tenant_id and d.cnpj = v_dj->>'doc' and d.payload->>'data' = to_char(v_data, 'YYYY-MM-DD');
    if v_n = 0 then raise exception 'DFP: nenhuma ficha deste CNPJ/CPF na data % — informe o nº da ficha', to_char(v_data, 'DD/MM/YYYY') using errcode = '22023'; end if;
    if v_n > 1 then raise exception 'DFP: mais de uma ficha deste CNPJ/CPF na data % — informe o nº da ficha', to_char(v_data, 'DD/MM/YYYY') using errcode = '22023'; end if;
    select * into v_d from public.dfp_demandas d where d.tenant_id = p_me.tenant_id and d.cnpj = v_dj->>'doc' and d.payload->>'data' = to_char(v_data, 'YYYY-MM-DD');
  else
    raise exception 'DFP: informe o nº da ficha, ou o CNPJ/CPF e a data, para achar a ficha do documento' using errcode = '22023';
  end if;
  if p_me.role = 'coordenador' and lower(btrim(coalesce(v_d.coordenacao, ''))) is distinct from lower(btrim(p_me.coord)) then
    raise exception 'DFP: a ficha é de outra coordenação' using errcode = '42501';
  end if;
  v_atual := coalesce(v_d.payload->>(v_campo || 'Num'), '');
  if v_atual <> '' then
    if lower(v_atual) = lower(v_numero) then return jsonb_build_object('acao', 'ignorada', 'chave', v_chave, 'aviso', 'a ficha já tem este número'); end if;
    raise exception 'DFP: a ficha já tem outro número de % (%)', case v_campo when 'intimado' then 'intimação' when 'notificado' then 'notificação' else 'auto de infração' end, v_atual using errcode = '22023';
  end if;
  select d.numero_ficha into v_outro from public.dfp_demandas d
   where d.tenant_id = p_me.tenant_id and d.id <> v_d.id and lower(coalesce(d.payload->>(v_campo || 'Num'), '')) = lower(v_numero) limit 1;
  if v_outro is not null then raise exception 'DFP: o número % já está em outra ficha (%)', v_numero, v_outro using errcode = '22023'; end if;
  update public.dfp_demandas d set payload = d.payload || jsonb_build_object(v_campo, true, v_campo || 'Num', v_numero) where d.id = v_d.id;
  get diagnostics v_mud = row_count;
  return jsonb_build_object('acao', case when v_mud > 0 then 'atualizada' else 'ignorada' end, 'chave', v_chave);
end $$;

-- 7. a RPC do app -----------------------------------------------------------------------------------------------------------
create or replace function public.dfp_importar_lote(p_tipo text, p_linhas jsonb, p_simular boolean default true, p_opcoes jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_me public.dfp_servidores := app.exigir_servidor();
  v_tipo text := lower(btrim(coalesce(p_tipo, '')));
  v_op jsonb := case when jsonb_typeof(p_opcoes) = 'object' then p_opcoes else '{}'::jsonb end;
  v_arq text := left(regexp_replace(coalesce(v_op->>'arquivo', ''), '[[:space:][:cntrl:]]+', ' ', 'g'), 120);
  v_sim boolean := coalesce(p_simular, true);
  v_l jsonb; v_i integer := 0; v_linha integer; v_r jsonb; v_msg text;
  v_cria integer := 0; v_atu integer := 0; v_ign integer := 0; v_alvos integer := 0; v_nerr integer := 0;
  v_erros jsonb := '[]'::jsonb; v_avisos jsonb := '[]'::jsonb;
  v_vistos text[] := '{}'; v_alvos_vistos text[] := '{}';
begin
  if v_me.role not in ('coordenador', 'diretor', 'admin') then
    raise exception 'DFP: a importação de planilhas é da chefia (coordenação, direção ou administração)' using errcode = '42501', hint = 'DFP_SEM_PERMISSAO';
  end if;
  if v_tipo not in ('empresas', 'fichas', 'documentos') then
    raise exception 'DFP: tipo de importação inválido (use empresas, fichas ou documentos)' using errcode = '22023', hint = 'DFP_ENTRADA_INVALIDA';
  end if;
  if p_linhas is null or jsonb_typeof(p_linhas) <> 'array' then
    raise exception 'DFP: envie as linhas da planilha em uma lista' using errcode = '22023', hint = 'DFP_ENTRADA_INVALIDA';
  end if;
  if jsonb_array_length(p_linhas) > 500 then
    raise exception 'DFP: no máximo 500 linhas por envio (o app divide a planilha em lotes)' using errcode = '54000', hint = 'DFP_LOTE_GRANDE';
  end if;
  if pg_column_size(p_linhas) > 3000000 then
    raise exception 'DFP: lote grande demais (3 MB)' using errcode = '54000', hint = 'DFP_LOTE_GRANDE';
  end if;
  perform pg_advisory_xact_lock(hashtext('dfp_importacao:' || v_me.tenant_id));
  for v_l in select e from jsonb_array_elements(p_linhas) e loop
    v_i := v_i + 1;
    v_linha := case when jsonb_typeof(v_l->'linha') = 'number' then (v_l->>'linha')::integer else v_i end;
    v_r := null;
    begin
      if jsonb_typeof(v_l) <> 'object' then raise exception 'DFP: linha inválida' using errcode = '22023'; end if;
      v_r := case v_tipo
        when 'empresas' then app.imp_linha_empresa(v_me, v_l, v_vistos)
        when 'fichas' then app.imp_linha_ficha(v_me, v_l, v_op, v_vistos, v_arq, v_linha)
        else app.imp_linha_documento(v_me, v_l, v_vistos) end;
      -- simulação: o mesmo caminho da gravação, desfeito linha a linha (a exceção abaixo reverte só esta linha)
      if v_sim then raise exception 'simulacao' using errcode = 'DFPS1'; end if;
    exception
      when sqlstate 'DFPS1' then null;
      when others then
        v_r := null;
        v_msg := left(regexp_replace(regexp_replace(sqlerrm, '^DFP:\s*', ''), '[[:space:][:cntrl:]]+', ' ', 'g'), 300);
        v_nerr := v_nerr + 1;
        if jsonb_array_length(v_erros) < 200 then v_erros := v_erros || jsonb_build_array(jsonb_build_object('linha', v_linha, 'mensagem', v_msg)); end if;
    end;
    if v_r is not null then
      v_vistos := v_vistos || (v_r->>'chave');
      case v_r->>'acao' when 'criada' then v_cria := v_cria + 1; when 'atualizada' then v_atu := v_atu + 1; else v_ign := v_ign + 1; end case;
      if coalesce((v_r->>'alvo_novo')::boolean, false) and v_r->>'alvo_chave' is not null and not (v_r->>'alvo_chave' = any (v_alvos_vistos)) then
        v_alvos := v_alvos + 1;
      end if;
      if v_r->>'alvo_chave' is not null then v_alvos_vistos := v_alvos_vistos || (v_r->>'alvo_chave'); end if;
      if nullif(v_r->>'aviso', '') is not null and jsonb_array_length(v_avisos) < 100 then
        v_avisos := v_avisos || jsonb_build_array(jsonb_build_object('linha', v_linha, 'mensagem', v_r->>'aviso'));
      end if;
    end if;
  end loop;
  if not v_sim and v_i > 0 then
    perform app.auditar('IMPORTACAO_PLANILHA', 'importacao', v_tipo,
      jsonb_build_object('tipo', v_tipo, 'arquivo', v_arq, 'linhas', v_i, 'criadas', v_cria, 'atualizadas', v_atu, 'ignoradas', v_ign, 'erros', v_nerr,
                         'empresas_novas', v_alvos, 'validacao', case when v_tipo = 'fichas' then coalesce(nullif(v_op->>'validacao', ''), 'Pendente') end),
      v_me.tenant_id);
  end if;
  return jsonb_build_object('status', 'ok', 'simulacao', v_sim, 'tipo', v_tipo, 'total', v_i, 'criadas', v_cria, 'atualizadas', v_atu, 'ignoradas', v_ign,
                            'empresas_novas', v_alvos, 'erros_total', v_nerr, 'erros', v_erros, 'avisos', v_avisos);
end $$;

-- 8. privilégios --------------------------------------------------------------------------------------------------------------
do $$
declare f text;
begin
  foreach f in array array['app.imp_texto(jsonb, text, integer)', 'app.imp_documento(text)', 'app.imp_servidor(text, text, text)',
      'app.demandas_importacao()', 'app.imp_linha_empresa(public.dfp_servidores, jsonb, text[])',
      'app.imp_linha_ficha(public.dfp_servidores, jsonb, jsonb, text[], text, integer)',
      'app.imp_linha_documento(public.dfp_servidores, jsonb, text[])'] loop
    execute format('revoke all on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then
      execute format('revoke all on function %s from anon, authenticated, service_role', f);
    end if;
  end loop;
  execute 'revoke all on function public.dfp_importar_lote(text, jsonb, boolean, jsonb) from public';
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on function public.dfp_importar_lote(text, jsonb, boolean, jsonb) from anon, service_role';
    execute 'grant execute on function public.dfp_importar_lote(text, jsonb, boolean, jsonb) to authenticated';
  end if;
end $$;

notify pgrst, 'reload schema';

select app.instalar_trava_sandbox();
