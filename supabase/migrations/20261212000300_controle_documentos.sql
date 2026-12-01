-- v2.13 — CONTROLE DE DOCUMENTOS FISCAIS
--   1. Cobrança do auto (processo de cobrança vinculado: situação, nº do processo/CDA, valor) — registro pela chefia, histórico na auditoria.
--   2. Aviso ao lavrar: documentos já lavrados no município para a MESMA empresa/pessoa (CPF/CNPJ, inscrição, nome) ou o MESMO endereço.
--   3. Detalhe do documento: linha do tempo (emissão, assinatura, entregas, ciência, prazo), defesas/recursos e seus resultados,
--      cobrança, vínculos (intimação ↔ auto da hipótese A, retificações).
--   4. Estatísticas gerenciais dos documentos (chefia): por tipo, mês, situação, meio de ciência, tempos, contencioso, cobrança,
--      RESUMO POR FISCAL e pontos para o MAPA DE CALOR por tipo (coordenadas da ficha ou do alvo).
-- Idempotente (create … if not exists / create or replace).

-- ------------------------------------------------------------------------------------------------ utilitários
create or replace function app.razao_norm(p text) returns text
language sql immutable set search_path = ''
as $$ select nullif(btrim(regexp_replace(regexp_replace(regexp_replace(app.sem_acento(left(p, 200)), '[^a-z0-9 ]', ' ', 'g'),
  '\m(ltda|me|epp|eireli|mei|sa|cia|comercio|comercial|servicos|restaurante|bar|lanchonete)\M', ' ', 'g'), '\s+', ' ', 'g')), '') $$;

-- chave do endereço = logradouro + número (sem complemento nem bairro): "R. do Mapa, nº 20 - Icaraí" e "Rua do Mapa 20, loja 2"
-- dão "rua do mapa 20"; "Rua 7 de Setembro, 100" dá "rua 7 de setembro 100". Sem número (ou "Rua 1, 23"), devolve o endereço
-- normalizado inteiro (e a comparação fica só pelo prefixo).
create or replace function app.endereco_chave(p text) returns text
language sql immutable set search_path = ''
as $$ select coalesce((regexp_match(e, '^(\S+?\s+(?:[^\d\s]|\d+\s+de\s)\S*?.*?\s\d+)(?!\s+de\s)(\s|$)'))[1], e)
        from (select regexp_replace(regexp_replace(regexp_replace(regexp_replace(regexp_replace(regexp_replace(app.endereco_norm(left(p, 200)),
               '^r ', 'rua '), '^av ', 'avenida '), '^trav ', 'travessa '), '^estr ', 'estrada '), '^al ', 'alameda '),
               '\s(n|no|num|numero)\s(?=\d)', ' ', 'g') as e) x $$;

-- CPF/CNPJ/inscrição só com letras e dígitos, em maiúsculas (CNPJ alfanumérico incluído)
create or replace function app.doc_norm(p text) returns text
language sql immutable set search_path = ''
as $$ select upper(regexp_replace(left(coalesce(p, ''), 60), '[^0-9A-Za-z]', '', 'g')) $$;

-- valor da multa a partir do texto livre do auto ("Referência M2 — R$ 457,25", "500,00"): o 1º valor em reais
create or replace function app.valor_multa(p text) returns numeric
language sql immutable set search_path = ''
as $$ select case when m is null then null else replace(replace(m[1], '.', ''), ',', '.')::numeric end
        from (select regexp_match(left(coalesce(p, ''), 500), '(?<![0-9.,])((?:[0-9]{1,3}(?:\.[0-9]{3})+|[0-9]{1,12}),[0-9]{2})(?![0-9])') as m) x $$;

-- documentos que o usuário pode ver (o mesmo alcance da política de leitura de dfp_documentos)
create or replace function app.doc_visivel(p_me public.dfp_servidores, p_doc_id text) returns public.dfp_documentos
language plpgsql stable security definer set search_path = ''
as $$
declare v public.dfp_documentos;
begin
  select * into v from public.dfp_documentos d where d.id = p_doc_id and d.tenant_id = p_me.tenant_id;
  if v.id is null or (p_me.role not in ('coordenador', 'diretor', 'admin') and v.fiscal_id is distinct from p_me.id) then
    raise exception 'DFP: documento não encontrado' using errcode = '42501';
  end if;
  return v;
end $$;

-- ------------------------------------------------------------------------------------------------ 1. cobrança do auto
create table if not exists public.dfp_auto_cobranca (
  documento_id text primary key references public.dfp_documentos(id),
  tenant_id text not null references public.dfp_tenants(id),
  situacao text not null check (situacao in ('AGUARDANDO', 'LANCADO', 'COBRANCA_ADMINISTRATIVA', 'DIVIDA_ATIVA', 'EXECUCAO_FISCAL',
                                             'PARCELADO', 'PAGO', 'EXTINTO')),
  processo text check (processo is null or length(processo) <= 80),
  numero_cda text check (numero_cda is null or length(numero_cda) <= 60),
  valor numeric(14, 2) check (valor is null or valor >= 0),
  data_referencia date,
  observacao text check (observacao is null or length(observacao) <= 1000),
  atualizado_por text not null,
  atualizado_em timestamptz not null default now()
);
-- leitura: chefia, ou o fiscal autor do auto; escrita só pela função (revoga tudo — inclusive TRUNCATE/REFERENCES/TRIGGER —,
-- concede só SELECT, e aplica as políticas restritivas de módulo e de ambiente de testes, como nas demais tabelas por módulo)
select app.politicas_modulo('dfp_auto_cobranca', 'campo_core',
  '(select app.eh_chefia()) or exists (select 1 from public.dfp_documentos d where d.id = documento_id and d.fiscal_id = (select app.servidor_id_atual()))');

create or replace function public.dfp_cobranca_registrar(p_documento_id text, p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos;
        v_sit text := upper(btrim(coalesce(p->>'situacao', '')));
        v_valor numeric; v_data date; v_proc text; v_cda text; v_obs text; v_txt text;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then
    raise exception 'DFP: a cobrança do auto é registrada pela chefia (ou pelo setor de cobrança)' using errcode = '42501';
  end if;
  v := app.doc_visivel(v_me, p_documento_id);
  if v.tipo <> 'AUTO DE INFRAÇÃO' then raise exception 'DFP: processo de cobrança vale para auto de infração' using errcode = '22023'; end if;
  if v.status_doc in ('CANCELADO', 'RETIFICADO', 'RASCUNHO') then raise exception 'DFP: auto cancelado, retificado ou não emitido' using errcode = '22023'; end if;
  if v_sit not in ('AGUARDANDO', 'LANCADO', 'COBRANCA_ADMINISTRATIVA', 'DIVIDA_ATIVA', 'EXECUCAO_FISCAL', 'PARCELADO', 'PAGO', 'EXTINTO') then
    raise exception 'DFP: situação da cobrança inválida' using errcode = '22023';
  end if;
  v_proc := nullif(btrim(coalesce(p->>'processo', '')), ''); v_cda := nullif(btrim(coalesce(p->>'numero_cda', '')), '');
  v_obs := nullif(btrim(coalesce(p->>'observacao', '')), '');
  if length(v_proc) > 80 or length(v_cda) > 60 or length(v_obs) > 1000 then
    raise exception 'DFP: texto longo demais (processo até 80, CDA até 60, observação até 1000 caracteres)' using errcode = '22023';
  end if;
  if jsonb_typeof(p->'valor') = 'number' then
    v_valor := (p->>'valor')::numeric;
    if v_valor < 0 or v_valor >= 1e12 or v_valor <> round(v_valor, 2) then raise exception 'DFP: valor inválido' using errcode = '22023'; end if;
  elsif coalesce(btrim(p->>'valor'), '') <> '' then
    v_txt := btrim(p->>'valor');
    if v_txt ~ '^\d{1,3}(\.\d{3})+(,\d{1,2})?$' then v_valor := replace(replace(v_txt, '.', ''), ',', '.')::numeric;     -- 2.286,32 / 2.286
    elsif v_txt ~ '^\d{1,12}(,\d{1,2})?$' then v_valor := replace(v_txt, ',', '.')::numeric;                           -- 2286,32
    elsif v_txt ~ '^\d{1,12}\.\d{1,2}$' then v_valor := v_txt::numeric;                                                -- 2286.32
    else raise exception 'DFP: valor inválido' using errcode = '22023'; end if;
  end if;
  if coalesce(p->>'data_referencia', '') <> '' then
    if p->>'data_referencia' !~ '^\d{4}-\d{2}-\d{2}$' then raise exception 'DFP: data inválida' using errcode = '22023'; end if;
    v_data := (p->>'data_referencia')::date;
    if v_data > app.hoje(v_me.tenant_id) then raise exception 'DFP: data no futuro' using errcode = '22023'; end if;
  end if;
  if v_sit in ('DIVIDA_ATIVA', 'EXECUCAO_FISCAL', 'PARCELADO', 'COBRANCA_ADMINISTRATIVA') and length(coalesce(v_proc, '')) < 3 then
    raise exception 'DFP: informe o número do processo de cobrança' using errcode = '22023';
  end if;
  insert into public.dfp_auto_cobranca (documento_id, tenant_id, situacao, processo, numero_cda, valor, data_referencia, observacao, atualizado_por, atualizado_em)
  values (v.id, v.tenant_id, v_sit, v_proc, v_cda, v_valor, v_data, v_obs, v_me.id, now())
  on conflict (documento_id) do update set situacao = excluded.situacao, processo = excluded.processo, numero_cda = excluded.numero_cda,
     valor = excluded.valor, data_referencia = excluded.data_referencia, observacao = excluded.observacao,
     atualizado_por = excluded.atualizado_por, atualizado_em = excluded.atualizado_em;
  perform app.auditar('COBRANCA_ATUALIZADA', 'documento', v.numero_doc,
    jsonb_build_object('situacao', v_sit, 'processo', v_proc, 'numero_cda', v_cda, 'valor', v_valor, 'data_referencia', v_data, 'observacao', v_obs), v.tenant_id);
  return jsonb_build_object('situacao', v_sit);
end $$;

-- ------------------------------------------------------------------------------------------------ 2. aviso ao lavrar
-- Busca no MUNICÍPIO (todos os fiscais), porque o que importa é não duplicar o ato e enxergar a reincidência; para documentos de
-- outro fiscal, só o mínimo (tipo, número, data, situação, fiscal) — sem PDF nem dados pessoais.
create or replace function public.dfp_documentos_mesmo_alvo(p jsonb) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor();
        v_doc text := app.doc_norm(p->>'documento');
        v_insc text := app.doc_norm(p->>'inscricao');
        v_end text := app.endereco_norm(p->>'endereco');
        v_chave text := app.endereco_chave(p->>'endereco');
        v_raz text := app.razao_norm(p->>'razao');
        v_ignorar text := coalesce(p->>'ignorar_id', '');
        v_fuso text; v_hoje date; v_itens jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  v_fuso := app.fuso(v_me.tenant_id); v_hoje := app.hoje(v_me.tenant_id);
  if length(v_doc) < 11 then v_doc := ''; end if;
  if length(v_insc) < 3 then v_insc := ''; end if;
  if coalesce(length(v_end), 0) < 8 or coalesce(length(v_chave), 0) < 8 then v_end := null; v_chave := null; end if;
  if coalesce(length(v_raz), 0) < 4 then v_raz := null; end if;
  if v_doc = '' and v_insc = '' and v_end is null and v_raz is null then return jsonb_build_object('itens', '[]'::jsonb, 'total', 0); end if;
  -- candidatos por ÍNDICE (cada critério é uma busca própria; nada de calcular as normalizações de todos os documentos do município)
  with cand as (
    select d.id from public.dfp_documentos d where v_doc <> '' and d.tenant_id = v_me.tenant_id and app.doc_norm(d.cnpj) = v_doc
    union
    select d.id from public.dfp_documentos d where v_insc <> '' and d.tenant_id = v_me.tenant_id and app.doc_norm(d.inscricao) = v_insc
    union
    select d.id from public.dfp_documentos d where v_chave is not null and d.tenant_id = v_me.tenant_id and app.endereco_chave(d.endereco) = v_chave

    union
    select d.id from public.dfp_documentos d where v_raz is not null and d.tenant_id = v_me.tenant_id and app.razao_norm(d.razao_social) = v_raz
  ), m as (
    select d.*,
      array_remove(array[
        case when v_doc <> '' and app.doc_norm(d.cnpj) = v_doc then
          case when length(v_doc) = 11 then 'mesmo CPF' else 'mesmo CNPJ' end end,
        case when v_insc <> '' and app.doc_norm(d.inscricao) = v_insc then 'mesma inscrição' end,
        case when v_chave is not null and app.endereco_chave(d.endereco) = v_chave then 'mesmo endereço' end,
        case when v_raz is not null and app.razao_norm(d.razao_social) = v_raz then 'mesmo nome' end], null) as motivos
      from cand c join public.dfp_documentos d on d.id = c.id
     where d.tenant_id = v_me.tenant_id and d.status_doc <> 'RASCUNHO' and d.id <> v_ignorar
       and d.tipo in ('AUTO DE INFRAÇÃO', 'INTIMAÇÃO', 'NOTIFICAÇÃO', 'TERMO DE ORIENTAÇÃO')
       and d.emitido_em >= now() - interval '5 years'
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', case when v_me.role in ('coordenador', 'diretor', 'admin') or m.fiscal_id = v_me.id then m.id end,
      'numero', m.numero_doc, 'tipo', m.tipo, 'emitido_em', (m.emitido_em at time zone v_fuso)::date,
      'fiscal_nome', m.fiscal_nome, 'proprio', m.fiscal_id = v_me.id, 'motivos', to_jsonb(m.motivos),
      'cancelado', m.status_doc in ('CANCELADO', 'RETIFICADO'),
      'situacao', m.entrega_situacao, 'ciente', m.entrega_situacao = 'CIENTE' and m.ciencia_em is not null,
      'prazo_vencimento', m.prazo_vencimento,
      'prazo_vencido', m.prazo_vencimento is not null and m.prazo_vencimento < v_hoje and m.status_doc not in ('CANCELADO', 'RETIFICADO')
                       and m.entrega_situacao = 'CIENTE' and m.ciencia_em is not null
                       and not exists (select 1 from public.dfp_revistorias r where r.documento_id = m.id and r.status = 'CUMPRIDA'),
      'razao', case when v_me.role in ('coordenador', 'diretor', 'admin') or m.fiscal_id = v_me.id then m.razao_social end)
      order by m.emitido_em desc), '[]'::jsonb)
    into v_itens
    from (select * from m where cardinality(m.motivos) > 0 order by m.emitido_em desc limit 20) m;
  return jsonb_build_object('itens', v_itens, 'total', jsonb_array_length(v_itens));
end $$;

-- ------------------------------------------------------------------------------------------------ 3. detalhe do documento
create or replace function public.dfp_documento_detalhe(p_id text) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_fuso text; v_hoje date;
        v_chefia boolean;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  v := app.doc_visivel(v_me, p_id);
  v_fuso := app.fuso(v_me.tenant_id); v_hoje := app.hoje(v_me.tenant_id);
  v_chefia := v_me.role in ('coordenador', 'diretor', 'admin');
  return jsonb_build_object(
    'id', v.id, 'numero', v.numero_doc, 'tipo', v.tipo, 'status_doc', v.status_doc, 'cancelado', v.status_doc in ('CANCELADO', 'RETIFICADO'),
    'motivo_cancelamento', v.motivo_cancelamento, 'razao', v.razao_social, 'endereco', v.endereco, 'inscricao', v.inscricao,
    'documento', case when length(regexp_replace(coalesce(v.cnpj, ''), '\D', '', 'g')) = 11 and coalesce(v.cnpj, '') !~ '[A-Za-z]'
                      then '***.' || substr(regexp_replace(v.cnpj, '\D', '', 'g'), 4, 3) || '.' || substr(regexp_replace(v.cnpj, '\D', '', 'g'), 7, 3) || '-**'
                      else v.cnpj end,
    'natureza', coalesce(v.sujeito_natureza, app.natureza_documento(v.cnpj)),
    'fiscal_nome', v.fiscal_nome, 'fiscal_matricula', v.fiscal_matricula, 'codigo', v.codigo_verificacao,
    'emitido_em', v.emitido_em, 'data_fato', v.data_fato, 'prazo_dias', v.prazo_dias,
    'assinatura_meio', v.assinatura_meio, 'assinatura_assinante', v.assinatura_assinante, 'assinatura_data', v.assinatura_data,
    'entrega_situacao', v.entrega_situacao, 'ciencia_em', v.ciencia_em, 'ciencia_meio', v.ciencia_meio, 'ciencia_nivel', v.ciencia_nivel,
    'prazo_inicio', v.prazo_inicio, 'prazo_vencimento', v.prazo_vencimento,
    'prazo_vencido', v.prazo_vencimento is not null and v.prazo_vencimento < v_hoje and v.status_doc not in ('CANCELADO', 'RETIFICADO')
                     and v.entrega_situacao = 'CIENTE' and v.ciencia_em is not null
                     and not exists (select 1 from public.dfp_revistorias r where r.documento_id = v.id and r.status = 'CUMPRIDA'),
    'multa', case when v.tipo = 'AUTO DE INFRAÇÃO' then v.payload->>'multa' end,
    'multa_valor', case when v.tipo = 'AUTO DE INFRAÇÃO' then app.valor_multa(v.payload->>'multa') end,
    'pdf_path', coalesce(v.pdf_assinado_path, v.pdf_path), 'pdf_assinado', v.pdf_assinado_path is not null,
    'pode_registrar', v_chefia,
    'entregas', coalesce((select jsonb_agg(jsonb_build_object('evento', e.evento, 'meio', e.meio, 'em', e.registrado_em) order by e.registrado_em)
                            from public.dfp_entregas e where e.documento_id = v.id), '[]'::jsonb),
    'recursos', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'instancia', c.instancia, 'tipo', c.tipo, 'protocolo', c.protocolo,
                            'protocolado_em', c.protocolado_em, 'status', c.status, 'decisao', c.decisao, 'decidido_em', c.decidido_em,
                            'suspende', c.suspende_exigibilidade) order by c.instancia)
                            from public.dfp_contencioso c where c.documento_id = v.id), '[]'::jsonb),
    'cobranca', (select jsonb_build_object('situacao', b.situacao, 'processo', b.processo, 'numero_cda', b.numero_cda, 'valor', b.valor,
                         'data_referencia', b.data_referencia, 'observacao', b.observacao, 'atualizado_em', b.atualizado_em)
                   from public.dfp_auto_cobranca b where b.documento_id = v.id),
    'vinculos', coalesce((select jsonb_agg(x) from (
        select jsonb_build_object('relacao', 'Intimação descumprida (hipótese A)', 'numero', i.numero_doc, 'tipo', i.tipo) as x
          from public.dfp_documentos i where i.id = v.intimacao_vinculada_id
        union all
        select jsonb_build_object('relacao', 'Auto de infração por descumprimento', 'numero', a.numero_doc, 'tipo', a.tipo)
          from public.dfp_documentos a where a.intimacao_vinculada_id = v.id and a.tenant_id = v.tenant_id
        union all
        select jsonb_build_object('relacao', 'Retifica o documento', 'numero', r.numero_doc, 'tipo', r.tipo)
          from public.dfp_documentos r where r.id = v.retifica_documento_id
        union all
        select jsonb_build_object('relacao', 'Retificado por', 'numero', r.numero_doc, 'tipo', r.tipo)
          from public.dfp_documentos r where r.id = v.retificado_por_documento_id) q), '[]'::jsonb));
end $$;

-- ------------------------------------------------------------------------------------------------ 4. estatísticas (chefia)
create or replace function public.dfp_documentos_estatisticas(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_fuso text; v_hoje date;
        v_de date; v_ate date; v_tipo text := upper(btrim(coalesce(p->>'tipo', ''))); v_fiscal text := nullif(btrim(coalesce(p->>'fiscal_id', '')), '');
        v_out jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: estatísticas gerenciais são da chefia' using errcode = '42501'; end if;
  v_fuso := app.fuso(v_me.tenant_id); v_hoje := app.hoje(v_me.tenant_id);
  v_ate := case when coalesce(p->>'ate', '') ~ '^\d{4}-\d{2}-\d{2}$' then (p->>'ate')::date else v_hoje end;
  v_de := case when coalesce(p->>'de', '') ~ '^\d{4}-\d{2}-\d{2}$' then (p->>'de')::date else v_ate - 364 end;
  if v_de > v_ate then raise exception 'DFP: a data inicial é posterior à final' using errcode = '22023'; end if;
  if v_ate - v_de > 3660 then raise exception 'DFP: período máximo de 10 anos' using errcode = '22023'; end if;
  if v_tipo <> '' and v_tipo not in ('AUTO DE INFRAÇÃO', 'INTIMAÇÃO', 'NOTIFICAÇÃO', 'TERMO DE ORIENTAÇÃO') then
    raise exception 'DFP: tipo de documento inválido' using errcode = '22023';
  end if;
  with base as (
    select d.*, (d.emitido_em at time zone v_fuso)::date as dia,
           d.status_doc in ('CANCELADO', 'RETIFICADO') as cancelado,
           d.entrega_situacao = 'CIENTE' and d.ciencia_em is not null as ciente,
           (d.prazo_vencimento is not null and d.prazo_vencimento < v_hoje and d.status_doc not in ('CANCELADO', 'RETIFICADO')
            and d.entrega_situacao = 'CIENTE' and d.ciencia_em is not null
            and not exists (select 1 from public.dfp_revistorias r where r.documento_id = d.id and r.status = 'CUMPRIDA')) as vencido,
           case when d.tipo = 'AUTO DE INFRAÇÃO' then app.valor_multa(d.payload->>'multa') end as multa_valor,
           coalesce(dm.lat, al.lat) as lat, coalesce(dm.lng, al.lng) as lng, dm.bairro
      from public.dfp_documentos d
      left join public.dfp_demandas dm on dm.id = d.demanda_id and dm.tenant_id = d.tenant_id
      left join public.dfp_alvos al on al.id = d.alvo_id and al.tenant_id = d.tenant_id
     where d.tenant_id = v_me.tenant_id and d.status_doc <> 'RASCUNHO'
       and d.tipo in ('AUTO DE INFRAÇÃO', 'INTIMAÇÃO', 'NOTIFICAÇÃO', 'TERMO DE ORIENTAÇÃO')
       and d.emitido_em >= (v_de::timestamp at time zone v_fuso) and d.emitido_em < ((v_ate + 1)::timestamp at time zone v_fuso)
       and (v_tipo = '' or d.tipo = v_tipo)
       and (v_fiscal is null or d.fiscal_id = v_fiscal)
  ), ativos as (select * from base where not cancelado)
  select jsonb_build_object(
    'de', v_de, 'ate', v_ate, 'hoje', v_hoje,
    'total', (select count(*) from base),
    'por_tipo', coalesce((select jsonb_object_agg(tipo, n) from (select tipo, count(*) n from base group by tipo) t), '{}'::jsonb),
    'por_mes', coalesce((select jsonb_agg(jsonb_build_object('mes', mes, 'tipo', tipo, 'n', n) order by mes, tipo) from (
        select to_char(dia, 'YYYY-MM') mes, tipo, count(*) n from base group by 1, 2) t), '[]'::jsonb),
    'situacao', jsonb_build_object(
        'falta_assinar', (select count(*) from ativos where assinatura_meio is null),
        'sem_ciencia', (select count(*) from ativos where assinatura_meio is not null and not ciente),
        'ciente', (select count(*) from ativos where ciente),
        'prazo_vencido', (select count(*) from ativos where vencido),
        'cancelado', (select count(*) from base where cancelado)),
    'ciencia_por_meio', coalesce((select jsonb_object_agg(coalesce(ciencia_meio, '—'), n) from (
        select ciencia_meio, count(*) n from ativos where ciente group by 1) t), '{}'::jsonb),
    'tempos', jsonb_build_object(
        'dias_ate_assinatura', (select round(avg(extract(epoch from (assinatura_data - emitido_em)) / 86400.0)::numeric, 1) from ativos where assinatura_data is not null),
        'dias_ate_ciencia', (select round(avg(ciencia_em - dia)::numeric, 1) from ativos where ciente),
        'pct_ciencia_7d', (select round(100.0 * count(*) filter (where ciente and ciencia_em - dia <= 7) / nullif(count(*) filter (where assinatura_meio is not null), 0), 1) from ativos)),
    'autos', jsonb_build_object(
        'quantidade', (select count(*) from ativos where tipo = 'AUTO DE INFRAÇÃO'),
        'valor_total', (select coalesce(sum(multa_valor), 0) from ativos where tipo = 'AUTO DE INFRAÇÃO'),
        'valor_medio', (select round(avg(multa_valor), 2) from ativos where tipo = 'AUTO DE INFRAÇÃO' and multa_valor is not null),
        'recursos', coalesce((select jsonb_object_agg(status, n) from (
            select c.status, count(*) n from public.dfp_contencioso c join ativos a on a.id = c.documento_id group by 1) t), '{}'::jsonb),
        'cobranca', coalesce((select jsonb_object_agg(situacao, jsonb_build_object('n', n, 'valor', valor)) from (
            select b.situacao, count(*) n, coalesce(sum(coalesce(b.valor, a.multa_valor)), 0) valor
              from public.dfp_auto_cobranca b join ativos a on a.id = b.documento_id group by 1) t), '{}'::jsonb)),
    'bairros', coalesce((select jsonb_agg(jsonb_build_object('bairro', bairro, 'n', n) order by n desc) from (
        select bairro, count(*) n from ativos where coalesce(bairro, '') <> '' group by 1 order by 2 desc limit 10) t), '[]'::jsonb),
    'fiscais', coalesce((select jsonb_agg(f order by (f->>'total')::int desc) from (
        select jsonb_build_object('fiscal_id', b.fiscal_id, 'nome', max(b.fiscal_nome), 'coord', max(s.coord),
          'total', count(*),
          'por_tipo', jsonb_build_object('AUTO DE INFRAÇÃO', count(*) filter (where b.tipo = 'AUTO DE INFRAÇÃO'),
                                         'INTIMAÇÃO', count(*) filter (where b.tipo = 'INTIMAÇÃO'),
                                         'NOTIFICAÇÃO', count(*) filter (where b.tipo = 'NOTIFICAÇÃO'),
                                         'TERMO DE ORIENTAÇÃO', count(*) filter (where b.tipo = 'TERMO DE ORIENTAÇÃO')),
          'falta_assinar', count(*) filter (where not b.cancelado and b.assinatura_meio is null),
          'sem_ciencia', count(*) filter (where not b.cancelado and b.assinatura_meio is not null and not b.ciente),
          'cientes', count(*) filter (where b.ciente),
          'prazo_vencido', count(*) filter (where b.vencido),
          'cancelados', count(*) filter (where b.cancelado),
          'dias_ate_ciencia', round(avg(b.ciencia_em - b.dia) filter (where b.ciente)::numeric, 1),
          'multas_valor', coalesce(sum(b.multa_valor) filter (where not b.cancelado), 0),
          'autos_anulados', (select count(*) from public.dfp_contencioso c join base x on x.id = c.documento_id
                              where x.fiscal_id = b.fiscal_id and c.status = 'PROCEDENTE'),
          'ultimo', max(b.dia)) as f
          from base b left join public.dfp_servidores s on s.id = b.fiscal_id
         group by b.fiscal_id) t), '[]'::jsonb),
    'mapa', coalesce((select jsonb_agg(jsonb_build_array(round(lat::numeric, 5), round(lng::numeric, 5), tipo)) from (
        select lat, lng, tipo from ativos where lat is not null and lng is not null and lat between -90 and 90 and lng between -180 and 180
         order by emitido_em desc limit 5000) t), '[]'::jsonb),
    'sem_localizacao', (select count(*) from ativos where lat is null or lng is null)
  ) into v_out;
  return v_out;
end $$;

-- ------------------------------------------------------------------------------------------------ 5. próximas ações (fila puxada)
-- Teoria das Restrições: o gargalo do processo é a CIÊNCIA (o prazo só corre com ela). A fila mostra ao fiscal, em ordem de
-- urgência, a PRÓXIMA AÇÃO de cada documento seu (assinar → entregar → acompanhar a ciência → agir no prazo vencido), com um toque.
create or replace function public.dfp_documentos_proximas_acoes() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_fuso text; v_hoje date; v_itens jsonb; v_cont jsonb; v_total integer;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  v_fuso := app.fuso(v_me.tenant_id); v_hoje := app.hoje(v_me.tenant_id);
  with base as (
    select d.*, (d.emitido_em at time zone v_fuso)::date as dia,
      case
        when d.assinatura_meio is null then 'ASSINAR'
        when d.entrega_situacao in ('PRONTO_PARA_ENTREGA', 'CIENCIA_A_RENOVAR', 'ELETRONICO_SEM_CONFIRMACAO', 'PESQUISA_ENDERECO') then 'ENTREGAR'
        when d.entrega_situacao in ('ENVIADO_ELETRONICO', 'AGUARDANDO_AR', 'AGUARDANDO_EDITAL', 'BLOQUEADO_CHEFIA') then 'ACOMPANHAR'
        when d.tipo = 'INTIMAÇÃO' and d.entrega_situacao = 'CIENTE' and d.ciencia_em is not null and d.prazo_vencimento < v_hoje
             and not exists (select 1 from public.dfp_documentos a where a.intimacao_vinculada_id = d.id and a.status_doc not in ('CANCELADO', 'RETIFICADO'))
             and not exists (select 1 from public.dfp_revistorias r where r.documento_id = d.id and r.status in ('CUMPRIDA', 'DESCUMPRIDA'))
          then 'PRAZO_VENCIDO'
      end as acao
      from public.dfp_documentos d
     where d.tenant_id = v_me.tenant_id and d.fiscal_id = v_me.id
       and d.status_doc not in ('CANCELADO', 'RETIFICADO', 'RASCUNHO')
       and d.tipo in ('AUTO DE INFRAÇÃO', 'INTIMAÇÃO', 'NOTIFICAÇÃO', 'TERMO DE ORIENTAÇÃO')
  )
  , ord as (
    select b.*, case b.acao when 'PRAZO_VENCIDO' then 0 when 'ASSINAR' then 1 when 'ENTREGAR' then 2 else 3 end as urg
      from base b where b.acao is not null
  ), cont as (select acao, count(*) n from ord group by acao)
  select coalesce((select jsonb_agg(jsonb_build_object(
      'id', b.id, 'numero', b.numero_doc, 'tipo', b.tipo, 'razao', b.razao_social, 'endereco', b.endereco, 'codigo', b.codigo_verificacao,
      'natureza', coalesce(b.sujeito_natureza, app.natureza_documento(b.cnpj)), 'acao', b.acao, 'situacao', b.entrega_situacao,
      'emitido_em', b.dia, 'dias', v_hoje - b.dia, 'prazo_vencimento', b.prazo_vencimento,
      'atraso', case when b.acao = 'PRAZO_VENCIDO' then v_hoje - b.prazo_vencimento end,
      'pdf_path', coalesce(b.pdf_assinado_path, b.pdf_path))
      order by b.urg, b.dia)
      from (select * from ord order by urg, dia limit 300) b), '[]'::jsonb),
    jsonb_build_object('ASSINAR', coalesce((select n from cont where acao = 'ASSINAR'), 0),
                       'ENTREGAR', coalesce((select n from cont where acao = 'ENTREGAR'), 0),
                       'ACOMPANHAR', coalesce((select n from cont where acao = 'ACOMPANHAR'), 0),
                       'PRAZO_VENCIDO', coalesce((select n from cont where acao = 'PRAZO_VENCIDO'), 0)),
    (select count(*) from ord)
    into v_itens, v_cont, v_total;
  return jsonb_build_object('hoje', v_hoje, 'itens', v_itens, 'contagem', v_cont, 'total', v_total);
end $$;
revoke all on function public.dfp_documentos_proximas_acoes() from public, anon;
grant execute on function public.dfp_documentos_proximas_acoes() to authenticated;

revoke all on function public.dfp_cobranca_registrar(text, jsonb) from public, anon;
revoke all on function public.dfp_documentos_mesmo_alvo(jsonb) from public, anon;
revoke all on function public.dfp_documento_detalhe(text) from public, anon;
revoke all on function public.dfp_documentos_estatisticas(jsonb) from public, anon;
grant execute on function public.dfp_cobranca_registrar(text, jsonb) to authenticated;
grant execute on function public.dfp_documentos_mesmo_alvo(jsonb) to authenticated;
grant execute on function public.dfp_documento_detalhe(text) to authenticated;
grant execute on function public.dfp_documentos_estatisticas(jsonb) to authenticated;
revoke all on function app.razao_norm(text) from public, anon, authenticated;
revoke all on function app.valor_multa(text) from public, anon, authenticated;
revoke all on function app.endereco_chave(text) from public, anon, authenticated;
revoke all on function app.doc_norm(text) from public, anon, authenticated;

-- índices de expressão do aviso ao lavrar e da fila (medido com 20 mil documentos: o aviso caiu de ~750 ms para poucos ms)
create index if not exists dfp_documentos_doc_norm_idx on public.dfp_documentos (tenant_id, app.doc_norm(cnpj));
create index if not exists dfp_documentos_insc_norm_idx on public.dfp_documentos (tenant_id, app.doc_norm(inscricao));
create index if not exists dfp_documentos_razao_norm_idx on public.dfp_documentos (tenant_id, app.razao_norm(razao_social));
create index if not exists dfp_documentos_end_chave_idx on public.dfp_documentos (tenant_id, app.endereco_chave(endereco));
create index if not exists dfp_documentos_intimacao_vinc_idx on public.dfp_documentos (intimacao_vinculada_id) where intimacao_vinculada_id is not null;
revoke all on function app.doc_visivel(public.dfp_servidores, text) from public, anon, authenticated;
