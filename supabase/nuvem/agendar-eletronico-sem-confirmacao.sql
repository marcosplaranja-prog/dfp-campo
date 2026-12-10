-- DFP Campo v2.11 — agendamentos diários/mensais da ciência (substitui agendar-ciencia-tacita.sql, que foi APAGADO).
-- A ciência tácita foi extinta: o Código de Posturas exige ciência pessoal, edital no Diário Oficial, AR ou meio eletrônico
-- COM confirmação. Estes serviços não registram ciência nenhuma:
--   dfp-eletronico-sem-confirmacao  todo dia 12:17 UTC (09:17 em Brasília): e-mail/WhatsApp sem confirmação identificada no prazo
--                                   → situação ELETRONICO_SEM_CONFIRMACAO e aviso ao fiscal (entregar pessoalmente ou por AR);
--   dfp-ancora-diaria               todo dia 03:23 UTC (00:23): âncora (SHA-256) dos registros de entrega e ciência do dia anterior;
--   dfp-config-ciencia-pendente     todo dia 11:41 UTC (08:41): avisa a chefia se faltar o fundamento legal ou o decreto do nível mínimo;
--   dfp-pii-anonimizar              dia 1º de cada mês, 04:07 UTC: anonimiza os dados pessoais cifrados vencidos (LGPD, art. 16);
--   dfp-erros-cliente-expurgo       todo dia 03:17 UTC (2.14.1): apaga a telemetria de erros do app com mais de 90 dias (LGPD).
--                                   É o MESMO job de supabase/sql/agendar_webhooks.sql, supabase/sql/agendar_integracao.sql e da
--                                   migração 20261215000100 (que agenda sozinha quando há pg_cron): reagendar substitui, fica um só.
--                                   Requer a migração 20261215000100_correcoes_urgentes.sql (sem ela, o job falha todo dia até
--                                   a migração ser aplicada — confira em cron.job_run_details).
-- Rode uma vez no SQL Editor do Supabase (precisa da extensão pg_cron). Pode rodar de novo: remove e recria (idempotente).
create extension if not exists pg_cron;

-- v2.10: a tarefa da ciência tácita deixa de existir
select cron.unschedule(jobid) from cron.job where jobname = 'dfp-ciencia-tacita';

select cron.unschedule(jobid) from cron.job where jobname = 'dfp-eletronico-sem-confirmacao';
select cron.schedule('dfp-eletronico-sem-confirmacao', '17 12 * * *', $$select public.dfp_srv_eletronico_sem_confirmacao(null)$$);

select cron.unschedule(jobid) from cron.job where jobname = 'dfp-ancora-diaria';
select cron.schedule('dfp-ancora-diaria', '23 3 * * *', $$select public.dfp_srv_ancora_diaria(current_date - 1)$$);

select cron.unschedule(jobid) from cron.job where jobname = 'dfp-config-ciencia-pendente';
select cron.schedule('dfp-config-ciencia-pendente', '41 11 * * *', $$select public.dfp_srv_config_ciencia_pendente()$$);

select cron.unschedule(jobid) from cron.job where jobname = 'dfp-pii-anonimizar';
select cron.schedule('dfp-pii-anonimizar', '7 4 1 * *', $$select public.dfp_srv_pii_anonimizar()$$);

-- 2.14.1: expurgo diário da telemetria de erros do app (agendamento básico de toda instalação)
select cron.unschedule(jobid) from cron.job where jobname = 'dfp-erros-cliente-expurgo';
select cron.schedule('dfp-erros-cliente-expurgo', '17 3 * * *', $$select public.dfp_srv_erros_cliente_expurgar()$$);

-- conferência: as cinco tarefas devem aparecer ativas e a da ciência tácita não
select jobname, schedule, command, active from cron.job where jobname like 'dfp-%' order by jobname;
