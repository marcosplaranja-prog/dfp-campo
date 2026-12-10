#!/usr/bin/env bash
# Agendamentos da integração 2.14 (e-Cidade + SEI) no SERVIDOR PRÓPRIO (na nuvem: supabase/sql/agendar_integracao.sql).
#   bash deploy/agendar-integracao.sh              → imprime as linhas para o crontab (crontab -e) do usuário que roda o docker
#   bash deploy/agendar-integracao.sh rotina       → roda agora a rotina da integração (a cada 15 min no cron)
#   bash deploy/agendar-integracao.sh sei-direto   → chama agora a função sei-direto (a cada 5 min; só com SEI no modo DIRETO)
#   bash deploy/agendar-integracao.sh expurgo-erros → o mesmo que  bash deploy/agendar-webhooks.sh expurgo-erros  (2.14.1: o expurgo
#                                                      diário da telemetria é do agendamento BÁSICO, para toda instalação — o
#                                                      deploy/instalar.sh o instala com  bash deploy/agendar-webhooks.sh basico)
# A rotina (public.dfp_srv_integracao_rotina) faz: constituição e lançamento automático (ou simulação antes da homologação),
# reconciliação diária com o e-Cidade, polling do SEI, expiração de eventos ENTREGUE sem retorno (E11), reservas presas,
# pendências (DEAD_LETTER, agente sem contato) e expurgo LGPD. O segredo do agendador é lido do .env NA HORA da execução:
# nunca fica escrito no crontab nem aparece na lista de processos (vai ao curl pela entrada padrão, não como argumento —
# "ps"/"/proc/<pid>/cmdline" são legíveis por qualquer usuário do servidor). Exige curl 7.55 ou mais novo (-H @-).
set -euo pipefail
AQUI="$(cd "$(dirname "$0")" && pwd)"
ENV_FILE="$AQUI/supabase/.env"
case "${1:-}" in
  rotina)
    cd "$AQUI/supabase"
    docker compose exec -T db psql -v ON_ERROR_STOP=1 -q -tA -U postgres -d postgres -c "select public.dfp_srv_integracao_rotina()" >/dev/null
    ;;
  expurgo-erros)
    exec bash "$AQUI/agendar-webhooks.sh" expurgo-erros
    ;;
  sei-direto)
    SEG="$(grep -E '^DFP_CRON_SECRET=' "$ENV_FILE" | cut -d= -f2-)"
    [ -n "$SEG" ] || { echo "DFP_CRON_SECRET ausente em $ENV_FILE" >&2; exit 1; }
    printf 'x-dfp-cron-secret: %s\n' "$SEG" | curl -fsS -m 110 -X POST -H @- -H 'Content-Type: application/json' -d '{}' \
      http://localhost:8000/functions/v1/sei-direto >/dev/null
    ;;
  "")
    echo "# DFP Campo — integração e-Cidade/SEI (2.14). Cole no crontab (crontab -e):"
    echo "*/15 * * * * flock -n /tmp/dfp-integracao-rotina.lock bash \"$AQUI/agendar-integracao.sh\" rotina 2>&1 | logger -t dfp-integracao"
    echo "# só se algum município usar o SEI no modo DIRETO:"
    echo "*/5 * * * * flock -n /tmp/dfp-sei-direto.lock bash \"$AQUI/agendar-integracao.sh\" sei-direto 2>&1 | logger -t dfp-integracao"
    echo "# (o expurgo diário da telemetria de erros do app, 2.14.1, NÃO entra aqui: é do agendamento básico de toda instalação,"
    echo "#  instalado pelo deploy/instalar.sh — confira com: crontab -l | grep 'dfp:expurgo-erros'; ou rode: bash \"$AQUI/agendar-webhooks.sh\" basico)"
    ;;
  *)
    echo "uso: bash deploy/agendar-integracao.sh [rotina|sei-direto|expurgo-erros]" >&2; exit 2
    ;;
esac
