#!/usr/bin/env bash
# Agendamentos do SERVIDOR PRÓPRIO pelo cron do sistema (na nuvem: supabase/sql/agendar_webhooks.sql e supabase/nuvem/agendar-*.sql).
#   bash deploy/agendar-webhooks.sh                  → imprime as linhas para o crontab (crontab -e)
#   bash deploy/agendar-webhooks.sh basico           → instala (ou atualiza) no crontab deste usuário o agendamento BÁSICO, que
#                                                      TODA instalação precisa (o deploy/instalar.sh já chama): hoje, o expurgo
#                                                      diário da telemetria de erros do app (2.14.1, retenção LGPD de 90 dias)
#   bash deploy/agendar-webhooks.sh despachar        → chama agora a função despachar-webhooks
#   bash deploy/agendar-webhooks.sh monitorar-leis   → chama agora a função monitorar-leis
#   bash deploy/agendar-webhooks.sh expurgo-erros    → apaga agora a telemetria de erros do app com mais de 90 dias
# despachar (a cada minuto) só é preciso se houver integração com SEI/sistemas no modo PUSH; monitorar-leis, se a Central de
# Legislação monitora páginas oficiais. O expurgo é para todos.
# O segredo do agendador (DFP_CRON_SECRET) é lido do .env NA HORA da execução: não fica escrito no crontab nem aparece na
# lista de processos (vai ao curl pela entrada padrão; exige curl 7.55 ou mais novo). Quem instalou com as linhas antigas
# (curl com o segredo no próprio crontab) deve trocá-las pelas impressas aqui.
set -euo pipefail
AQUI="$(cd "$(dirname "$0")" && pwd)"
ENV_FILE="$AQUI/supabase/.env"
# a MESMA linha em todo lugar (o "basico" troca qualquer linha "expurgo-erros" anterior por esta: nunca fica duplicada)
LINHA_EXPURGO="17 3 * * * flock -n /tmp/dfp-erros-expurgo.lock bash $AQUI/agendar-webhooks.sh expurgo-erros 2>&1 | logger -t dfp-webhooks"
chamar() {
  local seg
  seg="$(grep -E '^DFP_CRON_SECRET=' "$ENV_FILE" | cut -d= -f2-)"
  [ -n "$seg" ] || { echo "DFP_CRON_SECRET ausente em $ENV_FILE" >&2; exit 1; }
  printf 'x-dfp-cron-secret: %s\n' "$seg" | curl -fsS -m "$2" -X POST -H @- "http://localhost:8000/functions/v1/$1" >/dev/null
}
sql_db() { (cd "$AQUI/supabase" && docker compose exec -T db psql -v ON_ERROR_STOP=1 -q -tA -U postgres -d postgres -c "$1"); }
basico() {
  local n_pgcron atual resto
  # o banco tem pg_cron com o job? (a migração 20261215000100 agenda sozinha onde há pg_cron) → o crontab não repete o job
  n_pgcron="$(sql_db "select case when to_regclass('cron.job') is null then 0 else (select count(*) from cron.job where jobname = 'dfp-erros-cliente-expurgo') end" 2>/dev/null | tr -dc '0-9' || true)"
  if ! command -v crontab >/dev/null 2>&1; then
    if [ "${n_pgcron:-0}" != "0" ]; then echo "ok: expurgo diário já agendado no pg_cron do banco (dfp-erros-cliente-expurgo)"; return 0; fi
    echo "AVISO: comando crontab não encontrado — agende à mão (crontab -e do usuário que roda o Docker) a linha:" >&2
    echo "  $LINHA_EXPURGO" >&2
    return 1
  fi
  atual="$(crontab -l 2>/dev/null || true)"
  resto="$(printf '%s\n' "$atual" | grep -vF 'expurgo-erros' || true)"
  if [ "${n_pgcron:-0}" != "0" ]; then
    [ "$resto" = "$atual" ] || { [ -z "$resto" ] || printf '%s\n' "$resto"; } | crontab -
    echo "ok: expurgo diário já agendado no pg_cron do banco (dfp-erros-cliente-expurgo) — nada no crontab"
    return 0
  fi
  if [ "$resto" != "$atual" ] && [ "$(printf '%s\n' "$atual" | grep -cF 'expurgo-erros')" = "1" ] && printf '%s\n' "$atual" | grep -qxF "$LINHA_EXPURGO"; then
    echo "ok: expurgo diário já está no crontab"
    return 0
  fi
  { [ -z "$resto" ] || printf '%s\n' "$resto"; printf '%s\n' "$LINHA_EXPURGO"; } | crontab -
  echo "ok: expurgo diário da telemetria agendado no crontab (todo dia às 03:17): $LINHA_EXPURGO"
}
case "${1:-}" in
  despachar) chamar despachar-webhooks 110 ;;
  monitorar-leis) chamar monitorar-leis 115 ;;
  expurgo-erros) sql_db "select public.dfp_srv_erros_cliente_expurgar()" >/dev/null ;;
  basico) basico ;;
  "")
    echo "* * * * * bash $AQUI/agendar-webhooks.sh despachar 2>&1 | logger -t dfp-webhooks"
    # Conferência diária das fontes oficiais de legislação (avisa o admin quando a página muda):
    echo "17 6 * * * bash $AQUI/agendar-webhooks.sh monitorar-leis 2>&1 | logger -t dfp-webhooks"
    # Telemetria de erros do app (2.14.1): expurgo diário do que passou de 90 dias (LGPD) — o deploy/instalar.sh já instala esta
    # linha (bash deploy/agendar-webhooks.sh basico); se colar à mão, não repita a linha:
    echo "$LINHA_EXPURGO"
    ;;
  *) echo "uso: bash deploy/agendar-webhooks.sh [basico|despachar|monitorar-leis|expurgo-erros]" >&2; exit 2 ;;
esac
