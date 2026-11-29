#!/usr/bin/env bash
# (Opcional, só se houver integração com SEI/sistemas) Envia a fila de webhooks a cada minuto via cron do servidor.
#   bash deploy/agendar-webhooks.sh   → imprime a linha para o crontab
set -euo pipefail
AQUI="$(cd "$(dirname "$0")" && pwd)"
SEG="$(grep -E '^DFP_CRON_SECRET=' "$AQUI/supabase/.env" | cut -d= -f2-)"
echo "* * * * * curl -fsS -m 110 -X POST -H 'x-dfp-cron-secret: $SEG' http://localhost:8000/functions/v1/despachar-webhooks >/dev/null"
# Conferência diária das fontes oficiais de legislação (avisa o admin quando a página muda):
echo "17 6 * * * curl -fsS -m 115 -X POST -H 'x-dfp-cron-secret: $SEG' http://localhost:8000/functions/v1/monitorar-leis >/dev/null"
