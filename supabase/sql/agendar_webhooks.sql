-- Agenda o despacho de webhooks a cada minuto (requer as extensões pg_cron e pg_net habilitadas).
-- 1) Guarde o segredo no Vault (uma vez):
--      select vault.create_secret('<mesmo valor de DFP_CRON_SECRET>', 'dfp_cron_secret');
-- 2) Troque <PROJECT_REF> e execute. Pode ser executado de novo: reagendar substitui o job (mesmo nome), nunca duplica.
-- Também agenda o expurgo diário da telemetria de erros do app (2.14.1, retenção LGPD de 90 dias; SQL puro, sem segredo):
-- job dfp-erros-cliente-expurgo — o MESMO de supabase/nuvem/agendar-eletronico-sem-confirmacao.sql e de
-- supabase/sql/agendar_integracao.sql (e da própria migração 20261215000100, quando há pg_cron): fica um job só.
select cron.schedule(
  'dfp-despachar-webhooks',
  '* * * * *',
  $$
  select net.http_post(
    url := 'https://<PROJECT_REF>.supabase.co/functions/v1/despachar-webhooks',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-dfp-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'dfp_cron_secret')
    ),
    body := '{}'::jsonb
  );
  $$
);

select cron.unschedule(jobid) from cron.job where jobname = 'dfp-erros-cliente-expurgo';
select cron.schedule('dfp-erros-cliente-expurgo', '17 3 * * *', $$select public.dfp_srv_erros_cliente_expurgar()$$);

-- Conferência: select jobname, schedule, active from cron.job where jobname in ('dfp-despachar-webhooks', 'dfp-erros-cliente-expurgo');
