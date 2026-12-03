\set QUIET 1
\pset pager off
select e.id as ent_pii, e.documento_id from public.dfp_entregas e join public.dfp_entrega_pii p on p.entrega_id = e.id where e.tenant_id='niteroi-rj' limit 1 \gset
select id as doc_int from public.dfp_documentos where tenant_id='niteroi-rj' and tipo='INTIMAÇÃO' and status_doc in ('EMITIDO','ASSINADO') limit 1 \gset
\echo '--- Manaus admin: dfp_pii_ler(entrega de Niterói COM dados pessoais)'
begin; set local role authenticated; select set_config('request.jwt.claim.sub','66666666-6666-6666-6666-666666666666',true) \gset x
\set ON_ERROR_STOP 0
select public.dfp_pii_ler(:'ent_pii', 'Motivo de teste de isolamento');
rollback;
\echo '--- Manaus fiscal: dfp_registrar_revistoria(intimação de Niterói, CUMPRIDA)'
begin; set local role authenticated; select set_config('request.jwt.claim.sub','77777777-7777-7777-7777-777777777777',true) \gset x
select public.dfp_registrar_revistoria(:'doc_int', 'CUMPRIDA');
rollback;
\echo '--- Manaus fiscal: dfp_registrar_comunicacao(intimação de Niterói, WHATSAPP)'
begin; set local role authenticated; select set_config('request.jwt.claim.sub','77777777-7777-7777-7777-777777777777',true) \gset x
select public.dfp_registrar_comunicacao(:'doc_int', 'WHATSAPP', '21999990000', 'ENVIADO', '{}');
rollback;
\echo '--- Manaus admin: dfp_salvar_demanda com id de demanda de Niterói (oráculo de existência)'
begin; set local role authenticated; select set_config('request.jwt.claim.sub','66666666-6666-6666-6666-666666666666',true) \gset x
select public.dfp_salvar_demanda('{"id":"d4_3","razaoSocial":"x"}'::jsonb, null);
rollback;
begin; set local role authenticated; select set_config('request.jwt.claim.sub','66666666-6666-6666-6666-666666666666',true) \gset x
select public.dfp_salvar_demanda('{"id":"id_que_nao_existe_123","razaoSocial":"x"}'::jsonb, null)->>'status' as status_id_inexistente;
rollback;
\echo '--- Manaus fiscal: tenant_has_feature / is_tenant_active de Niterói'
begin; set local role authenticated; select set_config('request.jwt.claim.sub','77777777-7777-7777-7777-777777777777',true) \gset x
select public.is_tenant_active('22cea5e7-a5cd-4b44-bba8-158d4faf156a') ativo_niteroi, public.tenant_has_feature('22cea5e7-a5cd-4b44-bba8-158d4faf156a','produtividade') prod_niteroi, public.tenant_has_feature('22cea5e7-a5cd-4b44-bba8-158d4faf156a','campo_core') core_niteroi;
rollback;
