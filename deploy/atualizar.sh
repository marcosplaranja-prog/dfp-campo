#!/usr/bin/env bash
# Atualiza o DFP Campo depois de trocar os arquivos do pacote (nova versão):
#   1) bash deploy/backup.sh   2) substitua o pacote (git pull ou novo zip)   3) bash deploy/atualizar.sh
# Aplica só as migrações NOVAS (registradas em dfp_migracoes_aplicadas), atualiza funções e o app.
set -euo pipefail
AQUI="$(cd "$(dirname "$0")" && pwd)"; RAIZ="$(dirname "$AQUI")"
cd "$AQUI/supabase"
psql_db() { docker compose exec -T -e PGOPTIONS="-c client_min_messages=warning" db psql -v ON_ERROR_STOP=1 -q -U postgres -d postgres "$@"; }
for f in "$RAIZ"/supabase/migrations/*.sql; do
  nome="$(basename "$f")"
  ja=$(docker compose exec -T db psql -U postgres -d postgres -tAc "select count(*) from public.dfp_migracoes_aplicadas where arquivo = '$nome'")
  if [ "$ja" = "0" ]; then psql_db < "$f"; psql_db -c "insert into public.dfp_migracoes_aplicadas (arquivo) values ('$nome');"; echo "  ✓ aplicada: $nome"; fi
done
# Edge Functions: TODAS as pastas de supabase/functions (corrige o B13 da 2.14 — antes era uma lista fixa e as funções novas,
# como integracao-fila/-retorno/-pdf, sei-retorno e sei-direto, ficavam de fora). As pastas do próprio kit (main, hello) não
# existem em supabase/functions e ficam intactas.
for d in "$RAIZ"/supabase/functions/*/; do
  f="$(basename "$d")"
  case "$f" in main|hello) echo "  ! ignorada: supabase/functions/$f (nome reservado do kit)"; continue ;; esac
  rm -rf "volumes/functions/$f"; cp -a "$RAIZ/supabase/functions/$f" "volumes/functions/$f"
done
echo "  ✓ funções copiadas: $(cd "$RAIZ/supabase/functions" && ls -d */ | tr -d / | tr '\n' ' ')"
docker compose build app && docker compose up -d && docker compose restart functions >/dev/null
psql_db -c "notify pgrst, 'reload schema';"
# 2.14.1: agendamento BÁSICO que toda instalação precisa (expurgo diário da telemetria de erros do app, retenção LGPD de 90 dias).
# Idempotente: só mexe na linha do DFP (marcador "# dfp:expurgo-erros", ou a linha da versão anterior), guarda antes uma cópia
# do crontab em deploy/backups/ (600) e não instala se o banco já tem o job no pg_cron; se não conseguir ler o crontab, não mexe.
# Se ele falhar, a atualização CONTINUA e o AVISO é repetido no fim, a última coisa impressa (reconferência 4, I10).
AVISO_BASICO=""
bash "$AQUI/agendar-webhooks.sh" basico || { AVISO_BASICO="AVISO: o expurgo diário da telemetria de erros (LGPD, 90 dias) NÃO foi agendado — veja o motivo acima e agende à mão: bash deploy/agendar-webhooks.sh (mostra a linha \"expurgo-erros\" para o crontab -e)"; echo "  $AVISO_BASICO"; }
echo "ok: atualizado. Os aparelhos recebem a nova versão do app na próxima abertura com internet."
echo "   Integração e-Cidade/SEI (2.14): agende a rotina — bash deploy/agendar-integracao.sh (mostra as linhas do crontab)."
if [ -n "$AVISO_BASICO" ]; then printf '\n  %s\n' "$AVISO_BASICO"; fi
