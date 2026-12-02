#!/usr/bin/env bash
# (Opcional, só se houver integração com SEI/sistemas) Envia a fila de webhooks a cada minuto via cron do servidor.
#   bash deploy/agendar-webhooks.sh                  → imprime as linhas para o crontab (crontab -e)
#   bash deploy/agendar-webhooks.sh despachar        → chama agora a função despachar-webhooks
#   bash deploy/agendar-webhooks.sh monitorar-leis   → chama agora a função monitorar-leis
# O segredo do agendador (DFP_CRON_SECRET) é lido do .env NA HORA da execução: não fica escrito no crontab nem aparece na
# lista de processos (vai ao curl pela entrada padrão; exige curl 7.55 ou mais novo). Quem instalou com as linhas antigas
# (curl com o segredo no próprio crontab) deve trocá-las pelas impressas aqui.
set -euo pipefail
AQUI="$(cd "$(dirname "$0")" && pwd)"
ENV_FILE="$AQUI/supabase/.env"
chamar() {
  local seg
  seg="$(grep -E '^DFP_CRON_SECRET=' "$ENV_FILE" | cut -d= -f2-)"
  [ -n "$seg" ] || { echo "DFP_CRON_SECRET ausente em $ENV_FILE" >&2; exit 1; }
  printf 'x-dfp-cron-secret: %s\n' "$seg" | curl -fsS -m "$2" -X POST -H @- "http://localhost:8000/functions/v1/$1" >/dev/null
}
case "${1:-}" in
  despachar) chamar despachar-webhooks 110 ;;
  monitorar-leis) chamar monitorar-leis 115 ;;
  "")
    echo "* * * * * bash $AQUI/agendar-webhooks.sh despachar 2>&1 | logger -t dfp-webhooks"
    # Conferência diária das fontes oficiais de legislação (avisa o admin quando a página muda):
    echo "17 6 * * * bash $AQUI/agendar-webhooks.sh monitorar-leis 2>&1 | logger -t dfp-webhooks"
    ;;
  *) echo "uso: bash deploy/agendar-webhooks.sh [despachar|monitorar-leis]" >&2; exit 2 ;;
esac
