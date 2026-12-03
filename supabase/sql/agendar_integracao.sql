-- Agendamentos da integração 2.14 (e-Cidade + SEI) — projeto na NUVEM (Supabase), com as extensões pg_cron e pg_net.
-- (Servidor próprio: use deploy/agendar-integracao.sh, que faz o mesmo pelo cron do sistema.)
--
-- 1) dfp-integracao-rotina, a cada 15 min — SQL puro (sem pg_net), public.dfp_srv_integracao_rotina():
--      • cobrança (app.cobranca_rotina): constitui os autos definitivos e enfileira o lançamento (auto.definitivo, ou só
--        auto.simular enquanto o conector não estiver homologado — CRITICA E3), dentro da janela de lançamento do conector;
--        RECONCILIAÇÃO DIÁRIA (síntese §5.7): ecidade.reconciliacao_solicitada em lotes de 500 vínculos, a partir de
--        config.reconciliacao_hora (padrão 02:30, hora do município), uma vez por dia;
--      • SEI (app.sei_rotina): POLLING do §7.8 — verificação dos processos em contencioso (config.polling_processo_min, padrão
--        24 h), dos blocos de assinatura (config.polling_min, padrão 15 min), petições perto do fim do prazo (J1), lembretes;
--      • fila: reservas do pull sem ack (10 min) e envios do push interrompidos (5 min) voltam à fila; EXPIRAÇÃO DE ENTREGUE
--        (CRITICA E11): sem retorno em config.entregue_max_horas (padrão 26 h), o e-Cidade é reentregue (idempotente pela
--        chave) e o SEI vira INCERTO + pendência SEI_INCERTO;
--      • pendências de DEAD_LETTER e de agente sem contato (config.sem_contato_horas, padrão 2 h); expurgo LGPD dos payloads.
--    A função se protege de execuções sobrepostas (devolve {"ocupado": true}).
-- 2) dfp-sei-direto, a cada 5 min — só se algum município usar o SEI no modo DIRETO: chama a Edge Function sei-direto com o
--    segredo do agendador guardado no Vault (o mesmo do despachar-webhooks: supabase/sql/agendar_webhooks.sql).
-- 3) dfp-erros-cliente-expurgo, uma vez por dia (03:17 UTC) — SQL puro, public.dfp_srv_erros_cliente_expurgar() (2.14.1):
--    apaga a telemetria de erros do app com mais de 90 dias (retenção LGPD), mesmo que nenhum erro novo chegue. É do
--    agendamento BÁSICO de toda instalação (supabase/nuvem/agendar-eletronico-sem-confirmacao.sql, supabase/sql/agendar_webhooks.sql
--    e a própria migração 20261215000100 quando há pg_cron); fica aqui também — o mesmo nome: reagendar substitui, nunca duplica.
--
-- Antes (uma vez): o segredo do agendador no Vault — select vault.create_secret('<mesmo valor de DFP_CRON_SECRET>', 'dfp_cron_secret');
-- Depois troque <PROJECT_REF> e execute este arquivo inteiro. Pode ser executado de novo: reagendar substitui o job.
do $$
begin
  if exists (select 1 from cron.job where jobname = 'dfp-integracao-rotina') then perform cron.unschedule('dfp-integracao-rotina'); end if;
  if exists (select 1 from cron.job where jobname = 'dfp-sei-direto') then perform cron.unschedule('dfp-sei-direto'); end if;
  if exists (select 1 from cron.job where jobname = 'dfp-erros-cliente-expurgo') then perform cron.unschedule('dfp-erros-cliente-expurgo'); end if;
end $$;

select cron.schedule('dfp-integracao-rotina', '*/15 * * * *', $$select public.dfp_srv_integracao_rotina()$$);

select cron.schedule('dfp-erros-cliente-expurgo', '17 3 * * *', $$select public.dfp_srv_erros_cliente_expurgar()$$);

select cron.schedule(
  'dfp-sei-direto',
  '*/5 * * * *',
  $$
  select net.http_post(
    url := 'https://<PROJECT_REF>.supabase.co/functions/v1/sei-direto',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-dfp-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'dfp_cron_secret')
    ),
    body := '{}'::jsonb,
    timeout_milliseconds := 110000
  );
  $$
);

-- Conferência: select jobname, schedule, active from cron.job where jobname like 'dfp-%';
--              select * from cron.job_run_details where jobid in (select jobid from cron.job where jobname like 'dfp-integracao%') order by start_time desc limit 5;
--              select * from cron.job_run_details where jobid in (select jobid from cron.job where jobname = 'dfp-erros-cliente-expurgo') order by start_time desc limit 5;
-- Para desligar o SEI DIRETO: select cron.unschedule('dfp-sei-direto');
