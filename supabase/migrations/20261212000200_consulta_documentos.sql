-- v2.12 — CONSULTA DE DOCUMENTOS FISCAIS (autos, intimações, notificações e termos de orientação)
-- Busca por número, tipo, período (emissão ou fato, no fuso do MUNICÍPIO), fiscal, sujeito passivo (nome, CPF/CNPJ,
-- inscrição ou endereço, sem diferenciar acentos) e situação. O fiscal vê só os próprios documentos; a chefia (coordenador,
-- diretor, admin) vê todos do município — o mesmo alcance da política de leitura de dfp_documentos. Usuário do ambiente de
-- testes é recusado (app.exigir_servidor). CPF aparece mascarado na lista (a busca pelo número completo continua funcionando).
-- Idempotente (create or replace).

create or replace function app.sem_acento(p text) returns text
language sql immutable set search_path = ''
as $$ select translate(lower(coalesce(p, '')), 'áàâãäåéèêëíìîïóòôõöúùûüçñý', 'aaaaaaeeeeiiiiooooouuuucny') $$;

-- texto do usuário usado em LIKE: % e _ valem como letras, não como curingas
create or replace function app.like_literal(p text) returns text
language sql immutable set search_path = ''
as $$ select replace(replace(replace(coalesce(p, ''), '\', '\\'), '%', '\%'), '_', '\_') $$;

-- CPF em texto livre (nome, endereço) aparece mascarado na lista
create or replace function app.mascarar_cpf_texto(p text) returns text
language sql immutable set search_path = ''
as $$ select regexp_replace(coalesce(p, ''), '(\d{3})\.?(\d{3})\.?(\d{3})-?(\d{2})', '***.\2.\3-**', 'g') $$;

-- número do documento em qualquer formato: "INT-2026-0012", "int 2026 12", "INT/2026/12", "0012", "12"
create or replace function app.numero_confere(p_numero text, p_seq integer, p_ano integer, p_busca text) returns boolean
language sql immutable set search_path = ''
as $$
  with b as (select upper(regexp_replace(coalesce(p_busca, ''), '[^0-9A-Za-z]', '', 'g')) as q,
                    regexp_match(upper(coalesce(p_busca, '')), '^\s*([A-Z]{1,6})?[\s\-/.]*(\d{4})?[\s\-/.]*0*(\d{1,8})\s*$') as m)
  select b.q = ''
      or upper(regexp_replace(coalesce(p_numero, ''), '[^0-9A-Za-z]', '', 'g')) like '%' || b.q || '%'
      or (b.m is not null and p_seq = (b.m[3])::integer
          and (b.m[2] is null or p_ano = (b.m[2])::integer)
          and (b.m[1] is null or upper(coalesce(p_numero, '')) like b.m[1] || '%'))
    from b
$$;

create or replace function public.dfp_documentos_consulta(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_me public.dfp_servidores := app.exigir_servidor();
  v_chefia boolean;
  v_fuso text;
  v_hoje date;
  v_num text := left(btrim(coalesce(p->>'numero', '')), 40);   -- limites: o texto vira regex/LIKE por linha
  -- sujeito passivo: TODAS as palavras precisam aparecer (em qualquer ordem) no nome, endereço, inscrição ou CPF/CNPJ
  v_tokens text[] := (array(select app.like_literal(t) from regexp_split_to_table(app.sem_acento(left(btrim(coalesce(p->>'sujeito', '')), 200)), '\s+') t where length(t) > 0))[1:8];
  v_suj_doc text := upper(regexp_replace(left(coalesce(p->>'sujeito', ''), 200), '[^0-9A-Za-z]', '', 'g'));
  v_tipo text := upper(btrim(coalesce(p->>'tipo', '')));
  v_sit text := upper(btrim(coalesce(p->>'situacao', '')));
  v_origem text := upper(btrim(coalesce(p->>'origem', '')));
  v_campo text := case when p->>'campo_data' = 'fato' then 'fato' else 'emissao' end;
  v_de date := case when coalesce(p->>'de', '') ~ '^\d{4}-\d{2}-\d{2}$' then (p->>'de')::date end;
  v_ate date := case when coalesce(p->>'ate', '') ~ '^\d{4}-\d{2}-\d{2}$' then (p->>'ate')::date end;
  v_fiscal text := nullif(btrim(coalesce(p->>'fiscal_id', '')), '');
  v_lim integer := case when coalesce(p->>'limite', '') ~ '^\d{1,3}$' then least(greatest((p->>'limite')::integer, 1), 100) else 30 end;
  v_off integer := case when coalesce(p->>'offset', '') ~ '^\d{1,6}$' then (p->>'offset')::integer else 0 end;
  v_total integer;
  v_itens jsonb;
  v_fiscais jsonb := '[]'::jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  v_chefia := v_me.role in ('coordenador', 'diretor', 'admin');
  if not v_chefia then v_fiscal := v_me.id; end if;            -- fiscal: só os próprios, qualquer que seja o filtro enviado
  v_fuso := app.fuso(v_me.tenant_id);
  v_hoje := app.hoje(v_me.tenant_id);
  if v_tipo <> '' and v_tipo not in ('AUTO DE INFRAÇÃO', 'INTIMAÇÃO', 'NOTIFICAÇÃO', 'TERMO DE ORIENTAÇÃO') then
    raise exception 'DFP: tipo de documento inválido' using errcode = '22023';
  end if;
  if v_sit <> '' and v_sit not in ('AGUARDANDO_ASSINATURA', 'SEM_CIENCIA', 'CIENTE', 'PRAZO_VENCIDO', 'CANCELADO') then
    raise exception 'DFP: situação inválida' using errcode = '22023';
  end if;
  if v_origem <> '' and v_origem not in ('APP', 'PAPEL') then raise exception 'DFP: origem inválida' using errcode = '22023'; end if;
  if v_de is not null and v_ate is not null and v_de > v_ate then
    raise exception 'DFP: a data inicial é posterior à final' using errcode = '22023';
  end if;
  if length(v_suj_doc) < 3 or v_suj_doc !~ '\d' then v_suj_doc := ''; end if;

  with app_docs as (
    -- documentos emitidos pelo app (colunas necessárias, sem o payload inteiro)
    select d.id, d.numero_doc, d.tipo, d.status_doc, d.emitido_em, (d.emitido_em at time zone v_fuso)::date as dia, d.data_fato,
           d.fiscal_id, d.fiscal_nome, d.razao_social, d.inscricao, d.endereco, d.cnpj, d.sujeito_natureza,
           d.assinatura_meio, d.entrega_situacao, d.ciencia_em, d.prazo_vencimento, d.codigo_verificacao,
           coalesce(d.pdf_assinado_path, d.pdf_path) as pdf_path, d.pdf_assinado_path is not null as pdf_assinado,
           d.status_doc in ('CANCELADO', 'RETIFICADO') as cancelado,
           -- prazo vencido de verdade: ciência VIGENTE, prazo passado e sem cumprimento registrado
           (d.prazo_vencimento is not null and d.prazo_vencimento < v_hoje and d.status_doc not in ('CANCELADO', 'RETIFICADO')
            and d.entrega_situacao = 'CIENTE' and d.ciencia_em is not null
            and not exists (select 1 from public.dfp_revistorias r where r.documento_id = d.id and r.status = 'CUMPRIDA')) as vencido,
           'APP'::text as origem, null::text as demanda_id, d.seq_num, d.ano
      from public.dfp_documentos d
     where d.tenant_id = v_me.tenant_id and d.status_doc <> 'RASCUNHO'
       and d.tipo in ('AUTO DE INFRAÇÃO', 'INTIMAÇÃO', 'NOTIFICAÇÃO', 'TERMO DE ORIENTAÇÃO')
       and (v_fiscal is null or d.fiscal_id = v_fiscal)
  ), papel as (
    -- documentos lavrados em PAPEL (talão manual) registrados na ficha — sem PDF, sem ciência no sistema
    select m.id || ':' || x.tipo as id, x.numero as numero_doc, x.tipo, 'PAPEL'::text as status_doc, m.created_at as emitido_em,
           coalesce(case when coalesce(m.payload->>'data', '') ~ '^\d{4}-\d{2}-\d{2}$' then (m.payload->>'data')::date end,
                    (m.created_at at time zone v_fuso)::date) as dia,
           case when coalesce(m.payload->>'data', '') ~ '^\d{4}-\d{2}-\d{2}$' then (m.payload->>'data')::date end as data_fato,
           m.fiscal_id, s.nome as fiscal_nome, m.razao_social, m.payload->>'inscricaoMunicipal' as inscricao,
           concat_ws(' - ', nullif(m.payload->>'endereco', ''), nullif(m.bairro, '')) as endereco, m.cnpj, null::text as sujeito_natureza,
           null::text as assinatura_meio, null::text as entrega_situacao, null::date as ciencia_em, null::date as prazo_vencimento,
           null::text as codigo_verificacao, null::text as pdf_path, false as pdf_assinado, false as cancelado, false as vencido,
           'PAPEL'::text as origem, m.id as demanda_id, null::integer as seq_num, null::integer as ano
      from public.dfp_demandas m
      left join public.dfp_servidores s on s.id = m.fiscal_id
      cross join lateral (values ('NOTIFICAÇÃO', m.payload->>'notificadoNum', m.payload->>'notificado'),
                                 ('INTIMAÇÃO', m.payload->>'intimadoNum', m.payload->>'intimado'),
                                 ('AUTO DE INFRAÇÃO', m.payload->>'autuadoNum', m.payload->>'autuado')) as x(tipo, numero, marcado)
     where m.tenant_id = v_me.tenant_id
       and (v_fiscal is null or m.fiscal_id = v_fiscal)
       and coalesce(btrim(x.numero), '') <> '' and coalesce(x.marcado, 'false') = 'true'
       -- o nº que o app refletiu na ficha depois de emitir não é papel
       and not exists (select 1 from public.dfp_documentos d where d.tenant_id = m.tenant_id and upper(d.numero_doc) = upper(btrim(x.numero)))
  ), todos as (
    select * from app_docs where v_origem in ('', 'APP')
    union all
    select * from papel where v_origem in ('', 'PAPEL') and v_sit = ''
  ), f as (
    select t.* from todos t
     where (v_num = '' or app.numero_confere(t.numero_doc, t.seq_num, t.ano, v_num))
       and (v_tipo = '' or t.tipo = v_tipo)
       and (cardinality(v_tokens) = 0 or (
             select bool_and(app.sem_acento(t.razao_social) like '%' || tk || '%' escape '\'
                          or app.sem_acento(t.endereco) like '%' || tk || '%' escape '\'
                          or app.sem_acento(t.inscricao) like '%' || tk || '%' escape '\')
               from unnest(v_tokens) tk)
            or (v_suj_doc <> '' and upper(regexp_replace(coalesce(t.cnpj, ''), '[^0-9A-Za-z]', '', 'g')) like '%' || v_suj_doc || '%'))
       and (v_de is null or (case when v_campo = 'fato' then t.data_fato else t.dia end) >= v_de)
       and (v_ate is null or (case when v_campo = 'fato' then t.data_fato else t.dia end) <= v_ate)
       and (v_sit = ''
            or (v_sit = 'CANCELADO' and t.cancelado)
            or (v_sit <> 'CANCELADO' and not t.cancelado and (
                  (v_sit = 'AGUARDANDO_ASSINATURA' and t.assinatura_meio is null)
               or (v_sit = 'SEM_CIENCIA' and t.assinatura_meio is not null and not (t.entrega_situacao = 'CIENTE' and t.ciencia_em is not null))
               or (v_sit = 'CIENTE' and t.entrega_situacao = 'CIENTE' and t.ciencia_em is not null)
               or (v_sit = 'PRAZO_VENCIDO' and t.vencido))))
  )
  select (select count(*) from f),
         (select coalesce(jsonb_agg(x order by o desc, i desc), '[]'::jsonb) from (
            select t.emitido_em as o, t.id as i, jsonb_build_object(
              'id', t.id, 'origem', t.origem, 'demanda_id', t.demanda_id,
              'numero', t.numero_doc, 'tipo', t.tipo, 'status_doc', t.status_doc, 'cancelado', t.cancelado,
              'emitido_em', t.dia, 'data_fato', t.data_fato,
              'fiscal_id', t.fiscal_id, 'fiscal_nome', t.fiscal_nome,
              'razao', app.mascarar_cpf_texto(t.razao_social), 'inscricao', t.inscricao, 'endereco', app.mascarar_cpf_texto(t.endereco),
              'natureza', coalesce(t.sujeito_natureza, app.natureza_documento(t.cnpj)),
              -- CPF mascarado (LGPD: minimização na lista); CNPJ como cadastrado
              'documento', case when length(regexp_replace(coalesce(t.cnpj, ''), '\D', '', 'g')) = 11 and coalesce(t.cnpj, '') !~ '[A-Za-z]'
                                then '***.' || substr(regexp_replace(t.cnpj, '\D', '', 'g'), 4, 3) || '.' || substr(regexp_replace(t.cnpj, '\D', '', 'g'), 7, 3) || '-**'
                                else t.cnpj end,
              'assinatura_meio', t.assinatura_meio, 'entrega_situacao', t.entrega_situacao,
              'ciencia_em', t.ciencia_em, 'prazo_vencimento', t.prazo_vencimento, 'prazo_vencido', t.vencido,
              'codigo', t.codigo_verificacao, 'pdf_path', t.pdf_path, 'pdf_assinado', t.pdf_assinado,
              'recursos', case when t.origem = 'APP' then (select jsonb_agg(jsonb_build_object('tipo', c.tipo, 'status', c.status) order by c.instancia)
                                                            from public.dfp_contencioso c where c.documento_id = t.id) end,
              'cobranca', case when t.origem = 'APP' then (select b.situacao from public.dfp_auto_cobranca b where b.documento_id = t.id) end) as x
              from f t
             order by t.emitido_em desc, t.id desc
             limit v_lim offset v_off) q)
    into v_total, v_itens;

  if v_chefia then
    select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'nome', s.nome) order by s.nome), '[]'::jsonb) into v_fiscais
      from public.dfp_servidores s
     where s.tenant_id = v_me.tenant_id and not coalesce(s.sandbox, false) and s.role = 'fiscal';
  end if;

  return jsonb_build_object('total', v_total, 'limite', v_lim, 'offset', v_off, 'escopo', case when v_chefia then 'municipio' else 'proprios' end,
                            'hoje', v_hoje, 'itens', v_itens, 'fiscais', v_fiscais);
end $$;

revoke all on function public.dfp_documentos_consulta(jsonb) from public, anon;
grant execute on function public.dfp_documentos_consulta(jsonb) to authenticated;
revoke all on function app.sem_acento(text) from public, anon, authenticated;
revoke all on function app.like_literal(text) from public, anon, authenticated;
revoke all on function app.mascarar_cpf_texto(text) from public, anon, authenticated;
revoke all on function app.numero_confere(text, integer, integer, text) from public, anon, authenticated;
create index if not exists dfp_documentos_tenant_emitido_idx on public.dfp_documentos (tenant_id, emitido_em desc);
