-- Agenda o despacho de webhooks a cada minuto (requer as extensões pg_cron e pg_net habilitadas).
-- 1) Guarde o segredo no Vault (uma vez):
--      select vault.create_secret('<mesmo valor de DFP_CRON_SECRET>', 'dfp_cron_secret');
-- 2) Troque <PROJECT_REF> e execute:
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
