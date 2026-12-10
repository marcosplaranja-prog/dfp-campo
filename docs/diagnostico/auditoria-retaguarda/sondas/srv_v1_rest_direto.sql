\pset pager off
-- V1: o que dfp_salvar_demanda valida e o caminho REST direto (grant INSERT/UPDATE em dfp_demandas) aceita
select id as dem from public.dfp_demandas where fiscal_id = 'u_fa' and validacao_status <> 'Validada' limit 1 \gset
\echo '-- (a) via RPC: ficha de 5 MB é recusada (54000)'
begin; set local role authenticated; select set_config('request.jwt.claim.sub','33333333-3333-3333-3333-333333333333',true) \gset x
\set ON_ERROR_STOP 0
select public.dfp_salvar_demanda(jsonb_build_object('id', :'dem', 'lixo', repeat('x', 5000000)), null);
rollback;
\echo '-- (b) via REST direto (PATCH /dfp_demandas): payload de 5 MB, status inventado, isTest=true, foto com dataUrl de 1 MB'
begin; set local role authenticated; select set_config('request.jwt.claim.sub','33333333-3333-3333-3333-333333333333',true) \gset x
update public.dfp_demandas set payload = payload || jsonb_build_object('lixo', repeat('x', 5000000), 'isTest', true,
   'fotos', jsonb_build_array(jsonb_build_object('name','f.jpg','dataUrl','data:image/jpeg;base64,' || repeat('A', 1000000)))),
   status = 'Qualquer Coisa 🙂', numero_ficha = 'PROV-123'
 where id = :'dem' returning id, status, numero_ficha, pg_column_size(payload) as bytes_payload, versao;
rollback;
\echo '-- (c) via REST direto (POST /dfp_demandas): fiscal cria demanda própria já Concluída, id fora do padrão do app'
begin; set local role authenticated; select set_config('request.jwt.claim.sub','33333333-3333-3333-3333-333333333333',true) \gset x
insert into public.dfp_demandas (id, tenant_id, fiscal_id, status, payload) values (repeat('Z', 5000) || ' espaço/barra', 'niteroi-rj', 'u_fa', 'Concluída', '{}')
returning left(id, 20) || '…(' || length(id) || ' chars)' as id, status, concluida_em is not null as concluida;
rollback;
