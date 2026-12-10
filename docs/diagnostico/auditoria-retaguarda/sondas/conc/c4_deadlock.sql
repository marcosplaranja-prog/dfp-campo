\pset pager off
-- C4: chefia redistribui 40 demandas do fiscal A enquanto o fiscal A grava (sincroniza) uma delas (10 rodadas).
-- Trava de linha (demanda) x trava consultiva da cadeia de auditoria do município (dfp_base.sql:339) em ordens opostas.
drop table if exists aud.c4; create table aud.c4 (rodada int, i int, sub text, resultado text, ms numeric);
insert into public.dfp_demandas (id, tenant_id, fiscal_id, fiscal_email, coordenacao, status, payload)
select 'c4_1_' || g, 'niteroi-rj', 'u_fa', 'fiscal.a@fazenda.niteroi.rj.gov.br', 'Licenciamento', 'Em atendimento',
       jsonb_build_object('razaoSocial', 'Loja C4 ' || g, 'coord', 'Licenciamento', 'fiscalId', 'u_fa', 'status', 'Em atendimento')
  from generate_series(1, 40) g;
insert into aud.c4 select 1, p.* from aud.paralelo(jsonb_build_array(
  jsonb_build_object('sub', '22222222-2222-2222-2222-222222222222',
    'sql', format('select public.dfp_rebalancear_demandas(%L::text[], %L, %L)::text', array(select 'c4_1_' || g from generate_series(1, 40) g), 'u_fc', 'redistribuição de teste C4')),
  jsonb_build_object('sub', '33333333-3333-3333-3333-333333333333',
    'sql', format('select public.dfp_salvar_demanda(%L::jsonb, null)::text',
                  jsonb_build_object('id', 'c4_1_38', 'razaoSocial', 'Loja C4 editada no aparelho', 'status', 'Em atendimento', 'relatorio', 'texto do fiscal'))))) p;
insert into public.dfp_demandas (id, tenant_id, fiscal_id, fiscal_email, coordenacao, status, payload)
select 'c4_2_' || g, 'niteroi-rj', 'u_fa', 'fiscal.a@fazenda.niteroi.rj.gov.br', 'Licenciamento', 'Em atendimento',
       jsonb_build_object('razaoSocial', 'Loja C4 ' || g, 'coord', 'Licenciamento', 'fiscalId', 'u_fa', 'status', 'Em atendimento')
  from generate_series(1, 40) g;
insert into aud.c4 select 2, p.* from aud.paralelo(jsonb_build_array(
  jsonb_build_object('sub', '22222222-2222-2222-2222-222222222222',
    'sql', format('select public.dfp_rebalancear_demandas(%L::text[], %L, %L)::text', array(select 'c4_2_' || g from generate_series(1, 40) g), 'u_fc', 'redistribuição de teste C4')),
  jsonb_build_object('sub', '33333333-3333-3333-3333-333333333333',
    'sql', format('select public.dfp_salvar_demanda(%L::jsonb, null)::text',
                  jsonb_build_object('id', 'c4_2_36', 'razaoSocial', 'Loja C4 editada no aparelho', 'status', 'Em atendimento', 'relatorio', 'texto do fiscal'))))) p;
insert into public.dfp_demandas (id, tenant_id, fiscal_id, fiscal_email, coordenacao, status, payload)
select 'c4_3_' || g, 'niteroi-rj', 'u_fa', 'fiscal.a@fazenda.niteroi.rj.gov.br', 'Licenciamento', 'Em atendimento',
       jsonb_build_object('razaoSocial', 'Loja C4 ' || g, 'coord', 'Licenciamento', 'fiscalId', 'u_fa', 'status', 'Em atendimento')
  from generate_series(1, 40) g;
insert into aud.c4 select 3, p.* from aud.paralelo(jsonb_build_array(
  jsonb_build_object('sub', '22222222-2222-2222-2222-222222222222',
    'sql', format('select public.dfp_rebalancear_demandas(%L::text[], %L, %L)::text', array(select 'c4_3_' || g from generate_series(1, 40) g), 'u_fc', 'redistribuição de teste C4')),
  jsonb_build_object('sub', '33333333-3333-3333-3333-333333333333',
    'sql', format('select public.dfp_salvar_demanda(%L::jsonb, null)::text',
                  jsonb_build_object('id', 'c4_3_34', 'razaoSocial', 'Loja C4 editada no aparelho', 'status', 'Em atendimento', 'relatorio', 'texto do fiscal'))))) p;
insert into public.dfp_demandas (id, tenant_id, fiscal_id, fiscal_email, coordenacao, status, payload)
select 'c4_4_' || g, 'niteroi-rj', 'u_fa', 'fiscal.a@fazenda.niteroi.rj.gov.br', 'Licenciamento', 'Em atendimento',
       jsonb_build_object('razaoSocial', 'Loja C4 ' || g, 'coord', 'Licenciamento', 'fiscalId', 'u_fa', 'status', 'Em atendimento')
  from generate_series(1, 40) g;
insert into aud.c4 select 4, p.* from aud.paralelo(jsonb_build_array(
  jsonb_build_object('sub', '22222222-2222-2222-2222-222222222222',
    'sql', format('select public.dfp_rebalancear_demandas(%L::text[], %L, %L)::text', array(select 'c4_4_' || g from generate_series(1, 40) g), 'u_fc', 'redistribuição de teste C4')),
  jsonb_build_object('sub', '33333333-3333-3333-3333-333333333333',
    'sql', format('select public.dfp_salvar_demanda(%L::jsonb, null)::text',
                  jsonb_build_object('id', 'c4_4_32', 'razaoSocial', 'Loja C4 editada no aparelho', 'status', 'Em atendimento', 'relatorio', 'texto do fiscal'))))) p;
insert into public.dfp_demandas (id, tenant_id, fiscal_id, fiscal_email, coordenacao, status, payload)
select 'c4_5_' || g, 'niteroi-rj', 'u_fa', 'fiscal.a@fazenda.niteroi.rj.gov.br', 'Licenciamento', 'Em atendimento',
       jsonb_build_object('razaoSocial', 'Loja C4 ' || g, 'coord', 'Licenciamento', 'fiscalId', 'u_fa', 'status', 'Em atendimento')
  from generate_series(1, 40) g;
insert into aud.c4 select 5, p.* from aud.paralelo(jsonb_build_array(
  jsonb_build_object('sub', '22222222-2222-2222-2222-222222222222',
    'sql', format('select public.dfp_rebalancear_demandas(%L::text[], %L, %L)::text', array(select 'c4_5_' || g from generate_series(1, 40) g), 'u_fc', 'redistribuição de teste C4')),
  jsonb_build_object('sub', '33333333-3333-3333-3333-333333333333',
    'sql', format('select public.dfp_salvar_demanda(%L::jsonb, null)::text',
                  jsonb_build_object('id', 'c4_5_30', 'razaoSocial', 'Loja C4 editada no aparelho', 'status', 'Em atendimento', 'relatorio', 'texto do fiscal'))))) p;
insert into public.dfp_demandas (id, tenant_id, fiscal_id, fiscal_email, coordenacao, status, payload)
select 'c4_6_' || g, 'niteroi-rj', 'u_fa', 'fiscal.a@fazenda.niteroi.rj.gov.br', 'Licenciamento', 'Em atendimento',
       jsonb_build_object('razaoSocial', 'Loja C4 ' || g, 'coord', 'Licenciamento', 'fiscalId', 'u_fa', 'status', 'Em atendimento')
  from generate_series(1, 40) g;
insert into aud.c4 select 6, p.* from aud.paralelo(jsonb_build_array(
  jsonb_build_object('sub', '22222222-2222-2222-2222-222222222222',
    'sql', format('select public.dfp_rebalancear_demandas(%L::text[], %L, %L)::text', array(select 'c4_6_' || g from generate_series(1, 40) g), 'u_fc', 'redistribuição de teste C4')),
  jsonb_build_object('sub', '33333333-3333-3333-3333-333333333333',
    'sql', format('select public.dfp_salvar_demanda(%L::jsonb, null)::text',
                  jsonb_build_object('id', 'c4_6_28', 'razaoSocial', 'Loja C4 editada no aparelho', 'status', 'Em atendimento', 'relatorio', 'texto do fiscal'))))) p;
insert into public.dfp_demandas (id, tenant_id, fiscal_id, fiscal_email, coordenacao, status, payload)
select 'c4_7_' || g, 'niteroi-rj', 'u_fa', 'fiscal.a@fazenda.niteroi.rj.gov.br', 'Licenciamento', 'Em atendimento',
       jsonb_build_object('razaoSocial', 'Loja C4 ' || g, 'coord', 'Licenciamento', 'fiscalId', 'u_fa', 'status', 'Em atendimento')
  from generate_series(1, 40) g;
insert into aud.c4 select 7, p.* from aud.paralelo(jsonb_build_array(
  jsonb_build_object('sub', '22222222-2222-2222-2222-222222222222',
    'sql', format('select public.dfp_rebalancear_demandas(%L::text[], %L, %L)::text', array(select 'c4_7_' || g from generate_series(1, 40) g), 'u_fc', 'redistribuição de teste C4')),
  jsonb_build_object('sub', '33333333-3333-3333-3333-333333333333',
    'sql', format('select public.dfp_salvar_demanda(%L::jsonb, null)::text',
                  jsonb_build_object('id', 'c4_7_26', 'razaoSocial', 'Loja C4 editada no aparelho', 'status', 'Em atendimento', 'relatorio', 'texto do fiscal'))))) p;
insert into public.dfp_demandas (id, tenant_id, fiscal_id, fiscal_email, coordenacao, status, payload)
select 'c4_8_' || g, 'niteroi-rj', 'u_fa', 'fiscal.a@fazenda.niteroi.rj.gov.br', 'Licenciamento', 'Em atendimento',
       jsonb_build_object('razaoSocial', 'Loja C4 ' || g, 'coord', 'Licenciamento', 'fiscalId', 'u_fa', 'status', 'Em atendimento')
  from generate_series(1, 40) g;
insert into aud.c4 select 8, p.* from aud.paralelo(jsonb_build_array(
  jsonb_build_object('sub', '22222222-2222-2222-2222-222222222222',
    'sql', format('select public.dfp_rebalancear_demandas(%L::text[], %L, %L)::text', array(select 'c4_8_' || g from generate_series(1, 40) g), 'u_fc', 'redistribuição de teste C4')),
  jsonb_build_object('sub', '33333333-3333-3333-3333-333333333333',
    'sql', format('select public.dfp_salvar_demanda(%L::jsonb, null)::text',
                  jsonb_build_object('id', 'c4_8_24', 'razaoSocial', 'Loja C4 editada no aparelho', 'status', 'Em atendimento', 'relatorio', 'texto do fiscal'))))) p;
insert into public.dfp_demandas (id, tenant_id, fiscal_id, fiscal_email, coordenacao, status, payload)
select 'c4_9_' || g, 'niteroi-rj', 'u_fa', 'fiscal.a@fazenda.niteroi.rj.gov.br', 'Licenciamento', 'Em atendimento',
       jsonb_build_object('razaoSocial', 'Loja C4 ' || g, 'coord', 'Licenciamento', 'fiscalId', 'u_fa', 'status', 'Em atendimento')
  from generate_series(1, 40) g;
insert into aud.c4 select 9, p.* from aud.paralelo(jsonb_build_array(
  jsonb_build_object('sub', '22222222-2222-2222-2222-222222222222',
    'sql', format('select public.dfp_rebalancear_demandas(%L::text[], %L, %L)::text', array(select 'c4_9_' || g from generate_series(1, 40) g), 'u_fc', 'redistribuição de teste C4')),
  jsonb_build_object('sub', '33333333-3333-3333-3333-333333333333',
    'sql', format('select public.dfp_salvar_demanda(%L::jsonb, null)::text',
                  jsonb_build_object('id', 'c4_9_22', 'razaoSocial', 'Loja C4 editada no aparelho', 'status', 'Em atendimento', 'relatorio', 'texto do fiscal'))))) p;
insert into public.dfp_demandas (id, tenant_id, fiscal_id, fiscal_email, coordenacao, status, payload)
select 'c4_10_' || g, 'niteroi-rj', 'u_fa', 'fiscal.a@fazenda.niteroi.rj.gov.br', 'Licenciamento', 'Em atendimento',
       jsonb_build_object('razaoSocial', 'Loja C4 ' || g, 'coord', 'Licenciamento', 'fiscalId', 'u_fa', 'status', 'Em atendimento')
  from generate_series(1, 40) g;
insert into aud.c4 select 10, p.* from aud.paralelo(jsonb_build_array(
  jsonb_build_object('sub', '22222222-2222-2222-2222-222222222222',
    'sql', format('select public.dfp_rebalancear_demandas(%L::text[], %L, %L)::text', array(select 'c4_10_' || g from generate_series(1, 40) g), 'u_fc', 'redistribuição de teste C4')),
  jsonb_build_object('sub', '33333333-3333-3333-3333-333333333333',
    'sql', format('select public.dfp_salvar_demanda(%L::jsonb, null)::text',
                  jsonb_build_object('id', 'c4_10_20', 'razaoSocial', 'Loja C4 editada no aparelho', 'status', 'Em atendimento', 'relatorio', 'texto do fiscal'))))) p;
select rodada, i, left(resultado, 110) as resultado, ms from aud.c4 order by rodada, i;
select case when resultado like 'ERRO 40P01%' then 'DEADLOCK (40P01)' when resultado like 'ERRO%' then 'outro erro' else 'ok' end as desfecho, count(*) from aud.c4 group by 1;
