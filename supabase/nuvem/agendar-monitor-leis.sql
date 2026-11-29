-- Agenda a conferência diária das fontes oficiais de legislação (Supabase hospedado).
-- Cole no SQL Editor DEPOIS de trocar COLE_AQUI_O_DFP_CRON_SECRET pelo mesmo valor salvo em
-- Edge Functions → Secrets → DFP_CRON_SECRET. Não salve este arquivo com o segredo preenchido.
-- Alternativa sem SQL: Integrations → Cron → Create job → "HTTP request" com o mesmo endereço e cabeçalho.
create extension if not exists pg_cron;
create extension if not exists pg_net;
select cron.unschedule('dfp-monitorar-leis') where exists (select 1 from cron.job where jobname = 'dfp-monitorar-leis');
select cron.schedule('dfp-monitorar-leis', '17 9 * * *',  -- todo dia às 06:17 (horário de Brasília = 09:17 UTC)
  $$ select net.http_post(
       url := 'https://uzvcibmiuaocljzdldti.supabase.co/functions/v1/monitorar-leis',
       headers := jsonb_build_object('x-dfp-cron-secret', 'COLE_AQUI_O_DFP_CRON_SECRET'),
       timeout_milliseconds := 120000) $$);
