-- =====================================================================
-- DFP Campo 2.13.1 — HOTFIX E0 (revisão cética da integração): o auto não pode ir à cobrança antes de ser DEFINITIVO.
--   (a) dfp_contencioso_lancar RECUSA quando nenhum conector do sistema tributário recebe o evento (antes gravava
--       MULTA_LANCADA com 0 conectores e o auto aparecia "Lançado no tributário" sem ter ido a lugar nenhum).
--       A situação LANCADO passa a exigir um lançamento que chegou a pelo menos 1 conector.
--   (b) Decisão desfavorável no contencioso (IMPROCEDENTE ou PARCIAL) só torna o auto definitivo depois da CIÊNCIA DA
--       DECISÃO e do PRAZO RECURSAL vencido (Súmula 467/STJ; Lei 9.784/1999, arts. 26, 28 e 59). Esses registros chegam
--       na 2.14 (dfp_contencioso.ciencia_decisao_em / prazo_recurso_vencimento); até lá a situação é
--       DECIDIDO_AGUARDANDO_CIENCIA e o auto NÃO é lançado. A revelia (ciência vigente + prazo de defesa vencido, sem
--       defesa) continua DEFINITIVO.
--   (c) O evento multa.definitiva (com CNPJ/CPF, razão social e inscrição) NÃO vai a conectores genéricos: só a conectores
--       do sistema tributário — tipo TRIBUTARIO (na tela: "Sistema tributário (multa definitiva)") / ECIDADE, ou o
--       "Cadastro BIC / REGIN / e-Cidade" que assine multa.definitiva (ou multa.*) explicitamente. Eventos já enfileirados
--       para conectores genéricos — PENDENTE ou ENVIANDO (despacho interrompido volta à fila em 5 min) — são retirados da
--       fila (DEAD_LETTER) sem os dados pessoais; o auto "lançado" na 2.13 cujos eventos foram TODOS retirados aqui não
--       chegou a sistema nenhum: recebe MULTA_LANCAMENTO_RETIRADO, volta a DEFINITIVO e pode ser lançado no tributário.
--   (d) Um critério só de "auto lançado" (app.auto_lancado): situação do auto, renovação da ciência e relatório da chefia.
-- Situações de app.situacao_auto (o app deve tratar todas): EM_PRAZO_DE_DEFESA, AGUARDANDO_CIENCIA, CIENCIA_A_RENOVAR,
--   SUSPENSO, DECIDIDO_AGUARDANDO_CIENCIA (nova), ANULADO, DEFINITIVO, LANCADO.
-- Idempotente. A 2.14 (20261213000200_integracao_cobranca.sql) substitui estas funções pelas versões completas (deve manter
--   app.auto_lancado como critério de "lançado" e reconhecer os conectores do tributário criados na 2.13.1).
-- =====================================================================

-- conector que representa o sistema tributário (recebe a multa definitiva com a identificação do autuado)
create or replace function app.conector_tributario(p_tipo text) returns boolean
language sql immutable set search_path = ''
as $$ select upper(btrim(coalesce(p_tipo, ''))) in ('TRIBUTARIO', 'SISTEMA_TRIBUTARIO', 'ECIDADE', 'E_CIDADE') $$;

-- … também o "Cadastro BIC / REGIN / e-Cidade" da tela de Integrações quando assina a multa explicitamente (o e-Cidade é o
-- tributário de muitos municípios); assinatura genérica ("*", documento.*) não conta
create or replace function app.conector_tributario(p_tipo text, p_eventos text[]) returns boolean
language sql immutable set search_path = ''
as $$ select app.conector_tributario(p_tipo)
          or (upper(btrim(coalesce(p_tipo, ''))) = 'CADASTRO_BIC_REGIN'
              and ('multa.definitiva' = any(coalesce(p_eventos, '{}'::text[])) or 'multa.*' = any(coalesce(p_eventos, '{}'::text[])))) $$;

-- auto lançado: houve lançamento que chegou a pelo menos 1 conector (registros antigos com 0 conectores não contam) e que
-- não foi retirado depois (MULTA_LANCAMENTO_RETIRADO: a correção desta versão cancelou todos os eventos dele)
create or replace function app.auto_lancado(p_documento_id text, p_tenant text) returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (
  select 1 from public.dfp_auditoria a
   where a.tenant_id = p_tenant and a.entidade_tipo = 'documento' and a.entidade_id = p_documento_id
     and a.acao = 'MULTA_LANCADA' and coalesce(nullif(a.detalhes->>'conectores', ''), '1') <> '0'
     and not exists (select 1 from public.dfp_auditoria r
                      where r.tenant_id = p_tenant and r.entidade_tipo = 'documento' and r.entidade_id = p_documento_id
                        and r.acao = 'MULTA_LANCAMENTO_RETIRADO' and r.id > a.id)) $$;

-- situação do auto: a defesa conta da CIÊNCIA vigente (motor de prazos do município); decisão desfavorável aguarda a ciência
create or replace function app.situacao_auto(p_doc public.dfp_documentos, p_hoje date, p_prazo_defesa int) returns text
language sql stable security definer set search_path = ''
as $$ select case
  when app.auto_lancado(p_doc.id, p_doc.tenant_id) then 'LANCADO'
  when exists (select 1 from public.dfp_contencioso c where c.documento_id = p_doc.id and c.status = 'EM_ANALISE') then 'SUSPENSO'
  when exists (select 1 from public.dfp_contencioso c where c.documento_id = p_doc.id and c.status = 'PROCEDENTE') then 'ANULADO'
  -- hotfix E0 (b): sem a ciência da decisão e o prazo recursal vencido (registros da 2.14), não é definitivo
  when exists (select 1 from public.dfp_contencioso c where c.documento_id = p_doc.id and c.status in ('IMPROCEDENTE', 'PARCIAL')) then 'DECIDIDO_AGUARDANDO_CIENCIA'
  when p_doc.ciencia_em is null then 'AGUARDANDO_CIENCIA'
  when p_doc.entrega_situacao <> 'CIENTE' then 'CIENCIA_A_RENOVAR'
  when coalesce(p_doc.prazo_vencimento, app.vencimento(p_doc.tenant_id, coalesce(p_doc.prazo_inicio, app.prazo_inicio(p_doc.tenant_id, p_doc.ciencia_em)) - 1, p_prazo_defesa)) < p_hoje then 'DEFINITIVO'
  else 'EM_PRAZO_DE_DEFESA' end $$;

-- lançamento no sistema tributário: só auto DEFINITIVO, válido, e só para conector do tributário; sem conector, recusa
create or replace function public.dfp_contencioso_lancar(p_documento_id text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_doc public.dfp_documentos; v_t public.dfp_tenants; v_sit text; n int;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'contencioso', 'Contencioso e Pós-Autuação');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: lançamento restrito à chefia' using errcode = '42501'; end if;
  -- trava o auto: dois cliques simultâneos não lançam duas vezes
  select * into v_doc from public.dfp_documentos o where o.id = p_documento_id and o.tenant_id = v_me.tenant_id for update;
  if v_doc.id is null or v_doc.tipo <> 'AUTO DE INFRAÇÃO' then
    raise exception 'DFP: só auto de infração é lançado (documento não encontrado ou de outro tipo)' using errcode = '22023';
  end if;
  if v_doc.status_doc in ('CANCELADO', 'RETIFICADO', 'RASCUNHO') then
    raise exception 'DFP: auto cancelado, retificado ou não emitido não é lançado' using errcode = '22023';
  end if;
  select * into v_t from public.dfp_tenants where id = v_me.tenant_id;
  v_sit := app.situacao_auto(v_doc, app.hoje(v_me.tenant_id), coalesce(nullif(v_t.canais->>'prazo_defesa_intimacao', '')::int, 30));
  if v_sit <> 'DEFINITIVO' then raise exception 'DFP: só auto definitivo é lançado (situação: %)', v_sit using errcode = '22023'; end if;
  insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload)
  select v_me.tenant_id, c.id, 'multa.definitiva', v_doc.id,
         jsonb_build_object('evento', 'multa.definitiva', 'tenant_id', v_me.tenant_id, 'documento_id', v_doc.id, 'numero', v_doc.numero_doc,
                            'contribuinte', v_doc.razao_social, 'documento_fiscal', v_doc.cnpj, 'inscricao', v_doc.inscricao,
                            'valor', v_doc.payload->>'multa', 'data_fato', v_doc.data_fato, 'emitido_em', v_doc.emitido_em)
    from public.dfp_conectores c
   where c.tenant_id = v_me.tenant_id and c.ativo and app.conector_tributario(c.tipo, c.eventos)
     and ('multa.definitiva' = any(c.eventos) or 'multa.*' = any(c.eventos));
  get diagnostics n = row_count;
  if n = 0 then
    raise exception 'DFP: nenhum conector ativo do sistema tributário recebe a multa — nada foi lançado. O administrador cadastra em Administração → Integrações um conector "Sistema tributário (multa definitiva)"; até lá, lance a multa no sistema tributário e registre no Processo de cobrança do auto (Documentos › detalhe do auto).'
      using errcode = '22023';
  end if;
  perform app.auditar('MULTA_LANCADA', 'documento', v_doc.id, jsonb_build_object('conectores', n), v_me.tenant_id);
  return jsonb_build_object('eventos', n, 'situacao', 'LANCADO');
end $$;

-- (c) eventos multa.definitiva ainda na fila para conectores genéricos — à espera (PENDENTE) ou em envio (ENVIANDO: o
--     despacho interrompido voltaria à fila em 5 minutos) — não saem e perdem os dados do autuado
update public.dfp_eventos_saida e
   set status = 'DEAD_LETTER', atualizado_em = now(), reservado_em = null,
       ultimo_erro = 'cancelado pela correção 2.13.1: dados do autuado não vão a conector genérico',
       payload = e.payload - 'contribuinte' - 'documento_fiscal' - 'inscricao'
  from public.dfp_conectores c
 where c.id = e.conector_id and e.evento_tipo = 'multa.definitiva' and e.status in ('PENDENTE', 'ENVIANDO')
   and not app.conector_tributario(c.tipo, c.eventos);

-- o auto "lançado" cujos eventos foram TODOS cancelados por esta correção (nenhum à espera, em envio ou entregue) não chegou
-- a sistema nenhum: o lançamento é retirado (auditado) e o auto volta a DEFINITIVO — a chefia lança quando houver conector do
-- tributário. Reaplicar não duplica (depois da retirada o auto já não conta como lançado).
do $$
declare r record; v_lista text := ''; v_n integer := 0;
begin
  for r in
    select o.id, o.tenant_id, o.numero_doc
      from (select distinct e.entidade_id, e.tenant_id from public.dfp_eventos_saida e
             where e.evento_tipo = 'multa.definitiva' and e.status = 'DEAD_LETTER' and e.ultimo_erro like 'cancelado pela correção 2.13.1%') x
      join public.dfp_documentos o on o.id = x.entidade_id and o.tenant_id = x.tenant_id
     where o.tipo = 'AUTO DE INFRAÇÃO' and app.auto_lancado(o.id, o.tenant_id)
       and not exists (select 1 from public.dfp_eventos_saida e where e.entidade_id = o.id and e.tenant_id = o.tenant_id and e.evento_tipo = 'multa.definitiva'
                        and e.status <> 'DEAD_LETTER')
     order by o.tenant_id, o.numero_doc
  loop
    perform app.auditar('MULTA_LANCAMENTO_RETIRADO', 'documento', r.id,
      jsonb_build_object('motivo', 'correção 2.13.1: a multa só tinha ido a conector genérico (eventos cancelados) — nada chegou ao tributário',
                         'numero', r.numero_doc), r.tenant_id);
    v_n := v_n + 1;
    if v_n <= 50 then v_lista := v_lista || case when v_n > 1 then ', ' else '' end || r.tenant_id || ':' || r.numero_doc; end if;
  end loop;
  if v_n > 0 then
    raise notice 'DFP 2.13.1: % auto(s) "lançados" só para conector genérico voltam a DEFINITIVO (lançamento retirado; lance no tributário): %',
      v_n, v_lista || case when v_n > 50 then ' …' else '' end;
  end if;
end $$;

-- aviso ao operador: autos já "lançados" que precisam de revisão (lançados com 0 conectores voltam a DEFINITIVO;
-- lançados depois de decisão desfavorável sem ciência registrada devem ser conferidos com a Procuradoria)
do $$
declare v_zero integer; v_decididos integer;
begin
  select count(distinct a.entidade_id) into v_zero from public.dfp_auditoria a
   where a.acao = 'MULTA_LANCADA' and a.entidade_tipo = 'documento' and coalesce(nullif(a.detalhes->>'conectores', ''), '1') = '0'
     and not app.auto_lancado(a.entidade_id, a.tenant_id);
  select count(distinct a.entidade_id) into v_decididos from public.dfp_auditoria a
   where a.acao = 'MULTA_LANCADA' and a.entidade_tipo = 'documento' and app.auto_lancado(a.entidade_id, a.tenant_id)
     and exists (select 1 from public.dfp_contencioso c where c.documento_id = a.entidade_id and c.status in ('IMPROCEDENTE', 'PARCIAL'));
  if v_zero > 0 or v_decididos > 0 then
    raise notice 'DFP 2.13.1: % auto(s) marcados como lançados sem nenhum conector voltam à situação real; % auto(s) lançados após decisão no contencioso sem ciência registrada — confira com a Procuradoria',
      v_zero, v_decididos;
  end if;
end $$;

-- (d) renovação da ciência e relatório da chefia: o mesmo critério de "lançado" da situação do auto (antes, qualquer
--     MULTA_LANCADA — inclusive com 0 conectores — recusava a renovação de um auto que o painel mostrava DEFINITIVO)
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
  if app.auto_lancado(v.id, v.tenant_id) then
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
  -- (registro legado sem ciencia_registro_id: a chave do aviso não pode ficar nula)
  perform app.notificar(v.tenant_id, v.fiscal_id, 'CIENCIA_A_RENOVAR', v.id, 'CIENCIA_A_RENOVAR:' || v.id || ':' || coalesce(v.ciencia_registro_id::text, 'legado'),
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
       and app.auto_lancado(d.id, d.tenant_id)), '[]'::jsonb),
    'autos_derivados', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'numero', a.numero_doc, 'intimacao', i.numero_doc,
        'situacao_intimacao', i.entrega_situacao) order by a.emitido_em)
      from public.dfp_documentos a join public.dfp_documentos i on i.id = a.intimacao_vinculada_id
     where a.tenant_id = v_me.tenant_id and a.auto_hipotese = 'A' and a.status_doc not in ('CANCELADO', 'RETIFICADO')
       and (i.entrega_situacao <> 'CIENTE' or (select c.nivel from public.dfp_ciencias c where c.id = i.ciencia_registro_id) is null
            or exists (select 1 from public.dfp_ciencias c where c.documento_id = i.id and c.renovacao and c.registrado_em > a.emitido_em))), '[]'::jsonb));
end $$;

-- (a busca do lançamento usa o índice existente dfp_auditoria_entidade_idx: município + tipo + entidade)
revoke all on function app.conector_tributario(text) from public, anon, authenticated;
revoke all on function app.conector_tributario(text, text[]) from public, anon, authenticated;
revoke all on function app.auto_lancado(text, text) from public, anon, authenticated;
revoke all on function public.dfp_ciencia_abrir_renovacao(text, text) from public, anon;
revoke all on function public.dfp_ciencia_relatorio_nao_vigentes() from public, anon;
grant execute on function public.dfp_ciencia_abrir_renovacao(text, text) to authenticated, service_role;
grant execute on function public.dfp_ciencia_relatorio_nao_vigentes() to authenticated, service_role;
revoke all on function app.situacao_auto(public.dfp_documentos, date, int) from public, anon, authenticated;
revoke all on function public.dfp_contencioso_lancar(text) from public, anon;
grant execute on function public.dfp_contencioso_lancar(text) to authenticated, service_role;

notify pgrst, 'reload schema';
