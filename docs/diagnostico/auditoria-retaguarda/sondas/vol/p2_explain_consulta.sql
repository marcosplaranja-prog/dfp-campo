load 'auto_explain';
set auto_explain.log_min_duration = 200; set auto_explain.log_analyze = on; set auto_explain.log_nested_statements = on; set auto_explain.log_level = notice; set auto_explain.log_timing = on; set auto_explain.log_buffers = off;
begin; set local role authenticated; select set_config('request.jwt.claim.sub', '77d84c87-9ce3-4ade-8949-dde530bdb76e', true) \gset x_
\o /dev/null
select public.dfp_documentos_consulta('{"numero":"INT-2026-V0000012","limite":50,"offset":0}'::jsonb);
\o
rollback;
