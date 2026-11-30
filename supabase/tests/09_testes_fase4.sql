-- =====================================================================
-- Testes da FASE 4 — "Demandas por Fiscal" e Painel do Gestor: situações (chips), 1ª vistoria x revistoria,
-- aging/semáforo, carga ponderada, status operacional (férias só com o módulo), rebalanceamento em lote,
-- indicadores (lead time, retrabalho, desfechos) e radar de reincidência. Roda depois de 08.
-- =====================================================================
\set ON_ERROR_STOP 1
\set uid_admin '11111111-1111-1111-1111-111111111111'
\set uid_coord '22222222-2222-2222-2222-222222222222'
\set uid_fa    '33333333-3333-3333-3333-333333333333'

reset role;
select set_config('request.jwt.claim.sub', '', false);
-- estado conhecido do município de testes: painel e férias liberados
update public.tenant_feature_overrides o set enabled = true from public.tenants t
 where t.id = o.tenant_id and t.slug = 'niteroi-rj' and o.feature_key in ('painel_gestor', 'escalas_ferias');

-- coordenador (Licenciamento) distribui demandas para o fiscal A num bairro só destes testes
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb; v jsonb := '{"fiscalId": "u_fa", "status": "Cadastrada", "bairro": "Bairro Fase Quatro", "canal": "Processo", "prioridade": "Normal"}';
begin
  r := public.dfp_salvar_demanda(v || '{"id": "d4_1", "razaoSocial": "Bar Quatro Ltda", "endereco": "Rua da Fase, 40", "complexidade": "Alta", "tipoAcao": "1ª Diligência", "cnpj": "91.000.001/0001-91"}', null);
  if r->>'status' <> 'ok' then raise exception 'FALHOU: criar d4_1 %', r; end if;
  perform public.dfp_salvar_demanda(v || '{"id": "d4_2", "razaoSocial": "Loja Quatro", "endereco": "Av. Quatro, 400", "complexidade": "Média", "tipoAcao": "Retorno"}', null);
  perform public.dfp_salvar_demanda(v || '{"id": "d4_3", "razaoSocial": "Café Quatro", "endereco": "Rua Nova, 4", "origemCritica": "MP", "tipoAcao": "1ª Diligência", "prioridade": "Alta"}', null);
  perform public.dfp_salvar_demanda(v || '{"id": "d4_5", "razaoSocial": "Bar Quatro (nova denúncia)", "endereco": "RUA DA FASE, 40", "tipoAcao": "1ª Diligência"}', null);
  perform public.dfp_salvar_demanda(v || '{"id": "d4_4", "razaoSocial": "Mercado Quatro", "endereco": "Praça Quatro, 1", "tipoAcao": "1ª Diligência"}', null);
end $$;
reset role;
-- envelhecimento simulado (antes de hoje) — só para o teste
set session_replication_role = replica;
update public.dfp_demandas set created_at = now() - interval '20 days', distribuida_em = now() - interval '19 days' where id = 'd4_1';
update public.dfp_demandas set created_at = now() - interval '8 days', distribuida_em = now() - interval '8 days' where id = 'd4_2';
update public.dfp_demandas set created_at = now() - interval '1 day' where id = 'd4_3';
set session_replication_role = origin;

-- ciclo da d4_4: campo → concluída → devolvida → reenviada → validada (lead time e retrabalho)
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$
declare v integer;
begin
  select versao into v from public.dfp_demandas where id = 'd4_4';
  perform public.dfp_salvar_demanda('{"id": "d4_4", "fiscalId": "u_fa", "status": "Em atendimento", "razaoSocial": "Mercado Quatro", "bairro": "Bairro Fase Quatro", "endereco": "Praça Quatro, 1", "complexidade": "Alta"}', v);
  select versao into v from public.dfp_demandas where id = 'd4_4';
  perform public.dfp_salvar_demanda('{"id": "d4_4", "fiscalId": "u_fa", "status": "Concluída", "razaoSocial": "Mercado Quatro", "bairro": "Bairro Fase Quatro", "endereco": "Praça Quatro, 1", "desfecho": "Regularizado"}', v);
  if (select complexidade from public.dfp_demandas where id = 'd4_4') <> 'Baixa' then raise exception 'FALHOU: fiscal alterou a complexidade da triagem'; end if;
  if (select campo_inicio_em is null or concluida_em is null from public.dfp_demandas where id = 'd4_4') then raise exception 'FALHOU: marcos de campo/conclusão'; end if;
  raise notice 'ok: fiscal não altera a triagem (complexidade); marcos de campo e conclusão gravados';
end $$;
select teste.deve_falhar($q$select public.dfp_painel_fiscais('{}')$q$, 'restrito à chefia');
select teste.deve_falhar($q$select public.dfp_rebalancear_demandas(array['d4_1'], 'u_fa', 'motivo qualquer')$q$, 'restrito à chefia');

select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
update public.dfp_demandas set validacao_status = 'Não Validada', payload = payload || '{"validacaoStatus": "Não Validada"}' where id = 'd4_4';
reset role;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
update public.dfp_demandas set validacao_status = 'Pendente' where id = 'd4_4';
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
update public.dfp_demandas set validacao_status = 'Validada' where id = 'd4_4';

-- painel do coordenador: situações, semáforo, carga, 1ª vistoria x revistoria, radar
do $$
declare r jsonb; f jsonb; d1 jsonb; d3 jsonb; d5 jsonb; p jsonb := '{"bairro": "Bairro Fase Quatro"}';
begin
  if (select devolucoes from public.dfp_demandas where id = 'd4_4') <> 1 then raise exception 'FALHOU: devolução não contada'; end if;
  r := public.dfp_painel_fiscais(p);
  if r->>'situacao' <> 'pendentes' then raise exception 'FALHOU: o padrão deve ser Pendentes'; end if;
  if (r->'totais'->>'pendentes')::int <> 4 or (r->'totais'->>'resolvidas')::int <> 1 or (r->'totais'->>'todas')::int <> 5 then raise exception 'FALHOU: totais dos chips %', r->'totais'; end if;
  select x into f from jsonb_array_elements(r->'fiscais') x where x->>'servidor_id' = 'u_fa';
  if f is null then raise exception 'FALHOU: fiscal A fora do painel'; end if;
  if exists (select 1 from jsonb_array_elements(r->'fiscais') x where x->>'servidor_id' = 'u_fb') then raise exception 'FALHOU: coordenador vê fiscal de outra coordenação'; end if;
  if (f->>'total')::int <> 4 or (f->>'novas')::int <> 3 or (f->>'revistorias')::int <> 1 then raise exception 'FALHOU: novas x revistorias %', f; end if;
  if (f->>'carga')::int <> 7 then raise exception 'FALHOU: carga ponderada (3+2+1+1) = %', f->>'carga'; end if;
  if (f->>'vermelho')::int <> 2 or (f->>'ambar')::int <> 1 or (f->>'verde')::int <> 1 then raise exception 'FALHOU: semáforo %', f; end if;
  select x into d1 from jsonb_array_elements(r->'demandas') x where x->>'id' = 'd4_1';
  select x into d3 from jsonb_array_elements(r->'demandas') x where x->>'id' = 'd4_3';
  select x into d5 from jsonb_array_elements(r->'demandas') x where x->>'id' = 'd4_5';
  if d1->>'semaforo' <> 'vermelho' or (d1->>'idade_dias')::int <> 20 then raise exception 'FALHOU: aging > 15 dias %', d1; end if;
  if d3->>'semaforo' <> 'vermelho' or d3->>'origem_critica' <> 'MP' then raise exception 'FALHOU: prazo crítico MP fica vermelho %', d3; end if;
  if d5->'radar' is null or d5->'radar'->>'motivo' <> 'endereço' then raise exception 'FALHOU: radar de endereço repetido %', d5; end if;
  if (select count(*) from jsonb_array_elements(r->'demandas')) <> 4 then raise exception 'FALHOU: lista de pendentes'; end if;
  r := public.dfp_painel_fiscais(p || '{"situacao": "resolvidas"}');
  if (select count(*) from jsonb_array_elements(r->'demandas')) <> 1 then raise exception 'FALHOU: chip Resolvidas'; end if;
  r := public.dfp_painel_fiscais(p || '{"situacao": "todas", "prioridade": "Alta"}');
  if (select count(*) from jsonb_array_elements(r->'demandas')) <> 1 then raise exception 'FALHOU: filtro de prioridade'; end if;
  r := public.dfp_painel_fiscais(p || '{"situacao": "todas", "fiscalizacao": "obras"}');
  if (select count(*) from jsonb_array_elements(r->'demandas')) <> 0 then raise exception 'FALHOU: filtro de fiscalização'; end if;
  raise notice 'ok: chips (pendentes padrão, resolvidas, todas), 1ª vistoria x revistoria, carga ponderada 7, semáforo (aging e MP), radar por endereço, filtros';
  -- indicadores
  r := public.dfp_painel_indicadores(p);
  if (r->'retrabalho'->>'devolvidas')::int < 1 or (r->'retrabalho'->>'pct') is null then raise exception 'FALHOU: taxa de devolução %', r->'retrabalho'; end if;
  if (r->'desfechos'->>'Regularizado')::int <> 1 then raise exception 'FALHOU: desfecho Regularizado %', r->'desfechos'; end if;
  if (r->'lead_time'->>'triagem_dias') is null or (r->'lead_time'->>'campo_dias') is null then raise exception 'FALHOU: lead time fatiado %', r->'lead_time'; end if;
  raise notice 'ok: indicadores — lead time fatiado, retrabalho %%, desfechos';
end $$;

-- rebalanceamento em lote
select teste.deve_falhar($q$select public.dfp_rebalancear_demandas(array['d4_1'], 'u_fb', 'fiscal sobrecarregado')$q$, 'própria coordenação');
select teste.deve_falhar($q$select public.dfp_rebalancear_demandas(array['d4_1'], '', 'x')$q$, 'motivo');
do $$
declare r jsonb;
begin
  r := public.dfp_rebalancear_demandas(array['d4_1', 'd4_2', 'd4_4'], '', 'Fiscal saindo de férias');
  if (r->>'movidas')::int <> 2 or (r->>'ignoradas')::int <> 1 then raise exception 'FALHOU: lote para a fila geral (concluída fica) %', r; end if;
  if (select count(*) from public.dfp_demandas where id in ('d4_1', 'd4_2') and fiscal_id = '') <> 2 then raise exception 'FALHOU: demandas na fila geral'; end if;
  r := public.dfp_painel_fiscais('{"bairro": "Bairro Fase Quatro"}');
  if (r->'fila_geral'->>'total')::int <> 2 then raise exception 'FALHOU: fila geral no painel %', r->'fila_geral'; end if;
  raise notice 'ok: rebalanceamento em lote para a fila geral (concluída não se move)';
end $$;
reset role;
do $$ begin
  if not exists (select 1 from public.dfp_auditoria a where a.acao = 'DEMANDAS_REBALANCEADAS' and a.detalhes->>'motivo' = 'Fiscal saindo de férias'
                  and (a.detalhes->>'quantidade')::int = 2) then raise exception 'FALHOU: motivo do rebalanceamento não auditado'; end if;
  raise notice 'ok: rebalanceamento auditado com motivo, origem e destino';
end $$;

-- status operacional e férias (módulo escalas_ferias)
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select public.dfp_definir_disponibilidade('u_fa', 'INDISPONIVEL', null, 'Curso de capacitação')->>'status' = 'Indisponível';
select teste.deve_falhar($q$select public.dfp_ferias_registrar('u_fb', app.hoje('niteroi-rj'), app.hoje('niteroi-rj') + 10)$q$, 'fora da sua equipe');
reset role;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$
declare r jsonb; h date := app.hoje('niteroi-rj');
begin
  perform public.dfp_ferias_registrar('u_fb', h, h + 10);
  perform public.dfp_ferias_registrar('u_fa', h + 3, h + 12);
  r := public.dfp_painel_fiscais('{}');
  if (select x->>'status_operacional' from jsonb_array_elements(r->'fiscais') x where x->>'servidor_id' = 'u_fb') <> 'Em Férias' then raise exception 'FALHOU: Em Férias'; end if;
  if (select x->>'status_operacional' from jsonb_array_elements(r->'fiscais') x where x->>'servidor_id' = 'u_fa') <> 'Férias a Iniciar' then raise exception 'FALHOU: Férias a Iniciar'; end if;
  r := public.dfp_rebalancear_demandas(array['d4_1'], 'u_fb', 'Redistribuição pela direção');
  if (r->>'movidas')::int <> 1 then raise exception 'FALHOU: admin transfere entre coordenações'; end if;
  raise notice 'ok: status operacional sincronizado com férias (Em Férias, Férias a Iniciar); direção transfere entre coordenações';
end $$;
reset role;
update public.tenant_feature_overrides o set enabled = false from public.tenants t
 where t.id = o.tenant_id and t.slug = 'niteroi-rj' and o.feature_key = 'escalas_ferias';
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$
declare r jsonb := public.dfp_painel_fiscais('{}');
begin
  if (select x->>'status_operacional' from jsonb_array_elements(r->'fiscais') x where x->>'servidor_id' = 'u_fa') <> 'Indisponível' then raise exception 'FALHOU: sem o módulo, férias não aparecem'; end if;
  raise notice 'ok: sem o módulo escalas_ferias o núcleo ignora férias (fica o status manual)';
end $$;
select teste.deve_falhar($q$select public.dfp_ferias_registrar('u_fa', app.hoje('niteroi-rj'), app.hoje('niteroi-rj') + 1)$q$, 'não incluído');
do $$ begin
  if (select count(*) from public.dfp_ferias) <> 0 then raise exception 'FALHOU: tabela de férias visível sem o módulo'; end if;
  raise notice 'ok: tabela de férias fechada sem o módulo';
end $$;
reset role;
update public.tenant_feature_overrides o set enabled = false from public.tenants t
 where t.id = o.tenant_id and t.slug = 'niteroi-rj' and o.feature_key = 'painel_gestor';
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_painel_fiscais('{}')$q$, 'não incluído no plano');
reset role;
update public.tenant_feature_overrides o set enabled = true from public.tenants t
 where t.id = o.tenant_id and t.slug = 'niteroi-rj' and o.feature_key in ('painel_gestor', 'escalas_ferias');
select set_config('request.jwt.claim.sub', '', false);
\echo 'ok: FASE 4 — painel por fiscal, aging, carga, rebalanceamento, indicadores, status operacional e férias'
