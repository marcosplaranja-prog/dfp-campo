\pset pager off
-- C5: a cadeia de auditoria serializa TODAS as gravações auditadas do município (pg_advisory_xact_lock por tenant, dfp_base.sql:339).
-- (a) uma transação longa que já auditou algo (aqui: pg_sleep(3) depois de gravar uma demanda) segura as gravações de todos os outros;
insert into public.dfp_demandas (id, tenant_id, fiscal_id, fiscal_email, coordenacao, status, payload)
select 'c5_' || g, 'niteroi-rj', 'u_fa', 'fiscal.a@fazenda.niteroi.rj.gov.br', 'Licenciamento', 'Em atendimento', jsonb_build_object('razaoSocial', 'Loja C5 ' || g, 'fiscalId', 'u_fa', 'coord', 'Licenciamento')
  from generate_series(1, 3) g on conflict do nothing;
insert into public.dfp_demandas (id, tenant_id, fiscal_id, fiscal_email, coordenacao, status, payload)
values ('c5_b', 'niteroi-rj', 'u_fb', 'fiscal.b@fazenda.niteroi.rj.gov.br', 'Publicidade', 'Em atendimento', '{"razaoSocial":"Loja C5 B","fiscalId":"u_fb","coord":"Publicidade"}') on conflict do nothing;
select i, left(resultado, 60) as resultado, ms from aud.paralelo(jsonb_build_array(
  jsonb_build_object('sub', '22222222-2222-2222-2222-222222222222', 'sql',
    'select (public.dfp_salvar_demanda(''{"id":"c5_1","razaoSocial":"Loja C5 1 (chefia)"}''::jsonb, null)->>''status'') || '' + pg_sleep(3) '' || pg_sleep(3)::text'),
  jsonb_build_object('sub', '44444444-4444-4444-4444-444444444444', 'sql',
    'select pg_sleep(0.2)::text || (public.dfp_salvar_demanda(''{"id":"c5_b","razaoSocial":"Loja C5 B (outro fiscal, outra coordenação)"}''::jsonb, null)->>''status'')')));
\echo '(b) 20 gravações simultâneas de 20 fichas diferentes (fiscais diferentes): tempo total x 1 gravação'
insert into public.dfp_demandas (id, tenant_id, fiscal_id, fiscal_email, coordenacao, status, payload)
select 'c5p_' || g, 'niteroi-rj', 'u_fa', 'fiscal.a@fazenda.niteroi.rj.gov.br', 'Licenciamento', 'Em atendimento', jsonb_build_object('razaoSocial', 'Loja C5P ' || g)
  from generate_series(1, 20) g on conflict do nothing;
select max(ms) as ms_1_gravacao from aud.paralelo(jsonb_build_array(jsonb_build_object('sub', '33333333-3333-3333-3333-333333333333',
  'sql', 'select public.dfp_salvar_demanda(''{"id":"c5p_1","razaoSocial":"x1"}''::jsonb, null)::text')));
select count(*) filter (where resultado like 'OK%') as ok, max(ms) as ms_ultima_de_20 from aud.paralelo((select jsonb_agg(jsonb_build_object('sub', '33333333-3333-3333-3333-333333333333',
  'sql', format('select public.dfp_salvar_demanda(%L::jsonb, null)::text', jsonb_build_object('id', 'c5p_' || g, 'razaoSocial', 'x' || g)))) from generate_series(1, 20) g));
