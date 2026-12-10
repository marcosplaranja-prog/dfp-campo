\timing on
begin;
create index tmp_doc_demanda_idx on public.dfp_documentos (demanda_id);
analyze public.dfp_documentos;
set local role authenticated; select set_config('request.jwt.claim.sub', '77d84c87-9ce3-4ade-8949-dde530bdb76e', true) \gset x_
\o /dev/null
select public.dfp_painel_indicadores('{}'::jsonb);
select public.dfp_painel_indicadores('{}'::jsonb);
\o
rollback;
