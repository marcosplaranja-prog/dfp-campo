-- DFP Campo v2.10 — agendamento diário da CIÊNCIA TÁCITA dos envios eletrônicos (e-mail/WhatsApp) que o contribuinte
-- AUTORIZOU expressamente. Prazo: tenants.settings.ciencia.eletronica_tacita_dias (padrão 15 dias após o envio).
-- Rode uma vez no SQL Editor do Supabase (precisa da extensão pg_cron).
create extension if not exists pg_cron;
select cron.unschedule(jobid) from cron.job where jobname = 'dfp-ciencia-tacita';
select cron.schedule('dfp-ciencia-tacita', '17 9 * * *', $$select public.dfp_srv_ciencias_tacitas(null)$$);
