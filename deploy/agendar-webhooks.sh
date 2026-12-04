#!/usr/bin/env bash
# Agendamentos do SERVIDOR PRÓPRIO pelo cron do sistema (na nuvem: supabase/sql/agendar_webhooks.sql e supabase/nuvem/agendar-*.sql).
#   bash deploy/agendar-webhooks.sh                  → imprime as linhas para o crontab (crontab -e)
#   bash deploy/agendar-webhooks.sh basico           → instala (ou atualiza) no crontab deste usuário o agendamento BÁSICO, que
#                                                      TODA instalação precisa (o deploy/instalar.sh e o atualizar.sh já chamam):
#                                                      hoje, o expurgo diário da telemetria de erros do app (2.14.1, retenção LGPD
#                                                      de 90 dias). Só mexe na linha do DFP (marcada com "# dfp:expurgo-erros" no
#                                                      fim; também reconhece a linha que a versão anterior instalava); guarda antes
#                                                      uma cópia do crontab em deploy/backups/crontab-<data>.txt (permissão 600);
#                                                      se não conseguir LER o crontab (erro que não seja "no crontab for"), para
#                                                      sem mexer nele (código 3)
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
# a MESMA linha em todo lugar, com o caminho entre aspas (instalação em pasta com espaço) e o MARCADOR do DFP no fim: o "basico" só
# troca/remove linha com o marcador ou linha que este script (ou o agendar-integracao.sh) instalava antes do marcador — reconhecida
# pelo comando "agendar-webhooks.sh expurgo-erros" / "agendar-integracao.sh expurgo-erros"; nunca linha de terceiros que só cite
# "expurgo-erros" (ex.: /home/ops/limpar-expurgo-erros-nginx.sh). Linha comentada (#) nunca é tocada.
MARCA_EXPURGO='# dfp:expurgo-erros'
RE_LINHA_DFP='(# dfp:expurgo-erros[[:space:]]*$)|(agendar-(webhooks|integracao)[.]sh"?[[:space:]]+expurgo-erros([[:space:]]|$))'
LINHA_EXPURGO="17 3 * * * flock -n /tmp/dfp-erros-expurgo.lock bash \"$AQUI/agendar-webhooks.sh\" expurgo-erros 2>&1 | logger -t dfp-webhooks $MARCA_EXPURGO"
chamar() {
  local seg
  seg="$(grep -E '^DFP_CRON_SECRET=' "$ENV_FILE" | cut -d= -f2-)"
  [ -n "$seg" ] || { echo "DFP_CRON_SECRET ausente em $ENV_FILE" >&2; exit 1; }
  printf 'x-dfp-cron-secret: %s\n' "$seg" | curl -fsS -m "$2" -X POST -H @- "http://localhost:8000/functions/v1/$1" >/dev/null
}
sql_db() { (cd "$AQUI/supabase" && docker compose exec -T db psql -v ON_ERROR_STOP=1 -q -tA -U postgres -d postgres -c "$1"); }
# linhas do crontab ($1) que são do DFP (dfp) ou não (resto); comentário nunca é do DFP
linhas_crontab() {
  local l
  [ -n "$1" ] || return 0
  while IFS= read -r l || [ -n "$l" ]; do
    if [[ ! "$l" =~ ^[[:space:]]*# ]] && [[ "$l" =~ $RE_LINHA_DFP ]]; then
      if [ "$2" = dfp ]; then printf '%s\n' "$l"; fi
    elif [ "$2" = resto ]; then
      printf '%s\n' "$l"
    fi
  done <<< "$1"
}
# cópia do crontab anterior (permissão 600) — sem ela, nada é alterado
guardar_crontab() {
  local dir="${DFP_BACKUP_DIR:-$AQUI/backups}" arq n=1
  arq="$dir/crontab-$(date +%Y%m%d-%H%M%S).txt"
  while [ -e "$arq" ]; do n=$((n + 1)); arq="$dir/crontab-$(date +%Y%m%d-%H%M%S)-$n.txt"; done
  if ! ( umask 077 && mkdir -p "$dir" && printf '%s\n' "$1" > "$arq" && chmod 600 "$arq" ); then
    echo "ERRO: não consegui guardar a cópia do crontab atual em $dir — o crontab NÃO foi alterado." >&2
    return 1
  fi
  echo "  cópia do crontab anterior: $arq"
}
gravar_crontab() {   # $1 = crontab atual (para a cópia), $2 = 1 se havia crontab, $3 = conteúdo novo
  if [ "$2" = 1 ]; then guardar_crontab "$1" || return 1; fi
  if [ -n "$3" ]; then printf '%s\n' "$3" | crontab -; else printf '' | crontab -; fi
}
basico() {
  local n_pgcron atual resto dfp erro tinha=1 novo
  case "$AQUI" in
    *'"'* | *'$'* | *'`'* | *'\'* | *'%'* | *$'\n'*)
      echo "ERRO: o caminho da instalação ($AQUI) tem caractere que o cron não aceita na linha (\" \$ \` \\ % ou quebra de linha) — mova a instalação ou agende à mão (crontab -e) a linha:" >&2
      echo "  $LINHA_EXPURGO" >&2
      return 4 ;;
  esac
  # o banco tem pg_cron com o job? (a migração 20261215000100 agenda sozinha onde há pg_cron) → o crontab não repete o job
  n_pgcron="$(sql_db "select case when to_regclass('cron.job') is null then 0 else (select count(*) from cron.job where jobname = 'dfp-erros-cliente-expurgo') end" 2>/dev/null | tr -dc '0-9' || true)"
  if ! command -v crontab >/dev/null 2>&1; then
    if [ "${n_pgcron:-0}" != "0" ]; then echo "ok: expurgo diário já agendado no pg_cron do banco (dfp-erros-cliente-expurgo)"; return 0; fi
    echo "AVISO: comando crontab não encontrado — agende à mão (crontab -e do usuário que roda o Docker) a linha:" >&2
    echo "  $LINHA_EXPURGO" >&2
    return 1
  fi
  # ler o crontab: "no crontab for <usuário>" = ainda não há crontab; QUALQUER outra falha (leitura, permissão, spool) → para sem
  # mexer (gravar por cima apagaria as linhas que já existem, como a do backup)
  erro="$(mktemp)"
  if ! atual="$(crontab -l 2>"$erro")"; then
    if grep -qi 'no crontab for' "$erro"; then
      atual=""; tinha=0
    else
      echo "ERRO: não consegui ler o crontab atual (crontab -l: $(tr '\n' ' ' < "$erro" | cut -c1-200)) — o crontab NÃO foi alterado, para não perder as linhas que já existem. Resolva o problema do cron e rode de novo: bash deploy/agendar-webhooks.sh basico" >&2
      rm -f "$erro"
      return 3
    fi
  fi
  rm -f "$erro"
  dfp="$(linhas_crontab "$atual" dfp)"
  resto="$(linhas_crontab "$atual" resto)"
  if [ "${n_pgcron:-0}" != "0" ]; then
    if [ -n "$dfp" ]; then gravar_crontab "$atual" "$tinha" "$resto" || return 1; fi
    echo "ok: expurgo diário já agendado no pg_cron do banco (dfp-erros-cliente-expurgo) — nada no crontab"
    return 0
  fi
  if [ "$dfp" = "$LINHA_EXPURGO" ]; then
    echo "ok: expurgo diário já está no crontab"
    return 0
  fi
  if [ -n "$resto" ]; then novo="$(printf '%s\n%s' "$resto" "$LINHA_EXPURGO")"; else novo="$LINHA_EXPURGO"; fi
  gravar_crontab "$atual" "$tinha" "$novo" || return 1
  echo "ok: expurgo diário da telemetria agendado no crontab (todo dia às 03:17): $LINHA_EXPURGO"
}
case "${1:-}" in
  despachar) chamar despachar-webhooks 110 ;;
  monitorar-leis) chamar monitorar-leis 115 ;;
  expurgo-erros) sql_db "select public.dfp_srv_erros_cliente_expurgar()" >/dev/null ;;
  basico) basico ;;
  "")
    echo "* * * * * bash \"$AQUI/agendar-webhooks.sh\" despachar 2>&1 | logger -t dfp-webhooks"
    # Conferência diária das fontes oficiais de legislação (avisa o admin quando a página muda):
    echo "17 6 * * * bash \"$AQUI/agendar-webhooks.sh\" monitorar-leis 2>&1 | logger -t dfp-webhooks"
    # Telemetria de erros do app (2.14.1): expurgo diário do que passou de 90 dias (LGPD) — o deploy/instalar.sh já instala esta
    # linha (bash deploy/agendar-webhooks.sh basico); se colar à mão, não repita a linha:
    echo "$LINHA_EXPURGO"
    ;;
  *) echo "uso: bash deploy/agendar-webhooks.sh [basico|despachar|monitorar-leis|expurgo-erros]" >&2; exit 2 ;;
esac
