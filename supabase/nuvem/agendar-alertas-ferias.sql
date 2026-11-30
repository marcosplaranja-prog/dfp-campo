-- Fase 6 — avisos D-1 de férias (véspera do início e do término), todo dia às 07:07 (Brasília = 10:07 UTC).
-- 1) Notificações no app (sino): roda direto no banco, sem segredo. Idempotente (deduplicado por pedido/destinatário).
create extension if not exists pg_cron;
select cron.unschedule('dfp-ferias-alertas') where exists (select 1 from cron.job where jobname = 'dfp-ferias-alertas');
select cron.schedule('dfp-ferias-alertas', '7 10 * * *', $$ select public.dfp_srv_ferias_alertas(null) $$);

-- 2) E-mails (opcional): a Edge Function "ferias" envia os avisos pendentes. Troque COLE_AQUI_O_DFP_CRON_SECRET pelo
--    valor salvo em Edge Functions → Secrets → DFP_CRON_SECRET (não salve este arquivo com o segredo preenchido).
-- create extension if not exists pg_net;
-- select cron.unschedule('dfp-ferias-emails') where exists (select 1 from cron.job where jobname = 'dfp-ferias-emails');
-- select cron.schedule('dfp-ferias-emails', '12 10 * * *',
--   $$ select net.http_post(url := 'https://SEU-PROJETO.supabase.co/functions/v1/ferias',
--        headers := jsonb_build_object('x-dfp-cron-secret', 'COLE_AQUI_O_DFP_CRON_SECRET', 'Content-Type', 'application/json'),
--        body := '{"action": "alertas"}'::jsonb, timeout_milliseconds := 120000) $$);
