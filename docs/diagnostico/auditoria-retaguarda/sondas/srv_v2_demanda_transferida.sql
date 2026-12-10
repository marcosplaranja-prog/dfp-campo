\pset pager off
-- V2: fiscal com edição pendente (offline) de demanda que a chefia transferiu para outro fiscal
insert into public.dfp_demandas (id, tenant_id, fiscal_id, fiscal_email, coordenacao, status, payload)
values ('v2_transf_1', 'niteroi-rj', 'u_fa', 'fiscal.a@fazenda.niteroi.rj.gov.br', 'Licenciamento', 'Em atendimento', '{"razaoSocial":"Loja V2","fiscalId":"u_fa","coord":"Licenciamento"}');
begin; set local role authenticated; select set_config('request.jwt.claim.sub','22222222-2222-2222-2222-222222222222',true) \gset x
select public.dfp_rebalancear_demandas(array['v2_transf_1'], 'u_fc', 'transferência de teste V2');
commit;
\echo '-- fiscal A sincroniza a edição feita em campo (versão esperada 1, como o app manda)'
begin; set local role authenticated; select set_config('request.jwt.claim.sub','33333333-3333-3333-3333-333333333333',true) \gset x
\set ON_ERROR_STOP 0
select public.dfp_salvar_demanda('{"id":"v2_transf_1","razaoSocial":"Loja V2","relatorio":"Relatório de campo feito offline pelo fiscal A","status":"Concluída"}'::jsonb, 1);
rollback;
