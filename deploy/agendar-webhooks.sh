#!/usr/bin/env bash
# Agendamentos do SERVIDOR PRÓPRIO pelo cron do sistema (na nuvem: supabase/sql/agendar_webhooks.sql e supabase/nuvem/agendar-*.sql).
#   bash deploy/agendar-webhooks.sh                  → imprime as linhas para o crontab (crontab -e)
#   bash deploy/agendar-webhooks.sh basico           → instala (ou atualiza) no crontab deste usuário o agendamento BÁSICO, que
#                                                      TODA instalação precisa (o deploy/instalar.sh e o atualizar.sh já chamam):
#                                                      hoje, o expurgo diário da telemetria de erros do app (2.14.1, retenção LGPD
#                                                      de 90 dias). Só mexe na linha DESTA instalação (marcada no fim com
#                                                      "# dfp:expurgo-erros <pasta da instalação>"; também reconhece a linha que a
#                                                      versão anterior instalava, se o comando aponta para esta pasta); a linha de
#                                                      OUTRA instalação do DFP no mesmo crontab (ex.: homologação e produção no mesmo
#                                                      servidor) fica, com aviso; guarda antes uma cópia do crontab em
#                                                      deploy/backups/crontab-<data>.txt (permissão 600); se não conseguir LER o
#                                                      crontab (erro que não seja "no crontab for"), para sem mexer nele (código 3)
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
INSTALACAO="$(dirname "$AQUI")"   # a pasta da instalação (a do pacote): vai no marcador da linha do expurgo
ENV_FILE="$AQUI/supabase/.env"
# o caminho como ARGUMENTO numa linha do cron (que roda em sh): entre aspas duplas (pasta com espaço funciona); com " $ ` \ (que as
# aspas duplas interpretariam), entre aspas simples. O cron troca % por quebra de linha (o resto vira entrada padrão do comando):
# na linha vai \% (reconferência 4, I10 — a linha impressa funciona colada no crontab; nas aspas simples, o \% fica FORA delas,
# para a barra nunca encostar numa barra do próprio caminho)
arg_cron() {
  local s="$1" pct='%' q="'\\''" p="'\\%'"
  case "$s" in
    *'"'* | *'$'* | *'`'* | *'\'*) s="${s//\'/"$q"}"; printf "'%s'" "${s//"$pct"/"$p"}" ;;
    *) printf '"%s"' "${s//"$pct"/\\%}" ;;
  esac
}
pct_cron() { local s="$1" pct='%'; printf '%s' "${s//"$pct"/\\%}"; }   # texto (comentário) numa linha do cron: % → \%
# a MESMA linha em todo lugar: o caminho como argumento (acima), uma trava SÓ desta instalação (duas instalações no mesmo servidor
# rodam o expurgo no mesmo minuto — com a mesma trava e "flock -n", uma delas ficaria sem expurgo) e o MARCADOR do DFP com a pasta
# da instalação no fim (reconferência 4, B3): o "basico" só troca/remove a linha DESTA instalação — a que tem o marcador com esta
# pasta, ou a que a versão anterior instalava (marcador sem pasta, ou sem marcador: "agendar-webhooks.sh expurgo-erros" /
# "agendar-integracao.sh expurgo-erros") cujo comando aponta para esta pasta. A linha do DFP de OUTRA pasta fica (com aviso); linha de
# terceiros que só cite "expurgo-erros" (ex.: /home/ops/limpar-expurgo-erros-nginx.sh) e linha comentada (#) nunca são tocadas.
MARCA_EXPURGO='# dfp:expurgo-erros'
TRAVA_EXPURGO="/tmp/dfp-erros-expurgo-$(printf '%s' "$INSTALACAO" | cksum | cut -d' ' -f1).lock"
LINHA_EXPURGO="17 3 * * * flock -n $TRAVA_EXPURGO bash $(arg_cron "$AQUI/agendar-webhooks.sh") expurgo-erros 2>&1 | logger -t dfp-webhooks $MARCA_EXPURGO $(pct_cron "$INSTALACAO")"
RE_MARCA='(^|[[:space:]])# dfp:expurgo-erros([[:space:]]+(.*[^[:space:]]))?[[:space:]]*$'
RE_CMD_DFP="agendar-(webhooks|integracao)[.]sh[\"']?[[:space:]]+expurgo-erros([[:space:]]|\$)"
RE_CMD_ASPAS='"([^"]*)/agendar-(webhooks|integracao)[.]sh"[[:space:]]+expurgo-erros([[:space:]]|$)'
RE_CMD_NU="(^|[[:space:]])([^[:space:]\"']+)/agendar-(webhooks|integracao)[.]sh[[:space:]]+expurgo-erros([[:space:]]|\$)"
chamar() {
  local seg
  seg="$(grep -E '^DFP_CRON_SECRET=' "$ENV_FILE" | cut -d= -f2-)"
  [ -n "$seg" ] || { echo "DFP_CRON_SECRET ausente em $ENV_FILE" >&2; exit 1; }
  printf 'x-dfp-cron-secret: %s\n' "$seg" | curl -fsS -m "$2" -X POST -H @- "http://localhost:8000/functions/v1/$1" >/dev/null
}
sql_db() { (cd "$AQUI/supabase" && docker compose exec -T db psql -v ON_ERROR_STOP=1 -q -tA -U postgres -d postgres -c "$1"); }
# $1 e $2 são a mesma pasta? (o mesmo texto ou, se as duas existem, o mesmo lugar no disco — ex.: um link simbólico)
mesmo_lugar() {
  local a="${1%/}" b="${2%/}" fa fb
  [ "$a" = "$b" ] && return 0
  case "$a" in /*) ;; *) return 1 ;; esac   # caminho relativo na linha: não dá para dizer que é esta instalação
  fa="$(cd "$a" 2>/dev/null && pwd -P)" || return 1
  fb="$(cd "$b" 2>/dev/null && pwd -P)" || return 1
  [ -n "$fa" ] && [ "$fa" = "$fb" ]
}
# de quem é a linha do crontab ($1)? DONO = "desta" (desta instalação), "outra" (de outra instalação do DFP — pasta em DONO_CAMINHO)
# ou "" (não é do DFP: de terceiros ou comentada). A linha é desta instalação só se TODO caminho que ela traz (o do marcador e o do
# comando) é esta pasta; linha do DFP sem caminho que se possa conferir fica como "outra" (nunca é apagada por engano)
classificar() {
  local l="${1%$'\r'}" marca="" dir="" eh=0
  DONO=""; DONO_CAMINHO=""
  if [[ "$l" =~ ^[[:space:]]*# ]]; then return 0; fi
  if [[ "$l" =~ $RE_MARCA ]]; then eh=1; marca="${BASH_REMATCH[3]}"; elif [[ "$l" =~ $RE_CMD_DFP ]]; then eh=1; fi
  if [ "$eh" = 0 ]; then return 0; fi
  if [[ "$l" =~ $RE_CMD_ASPAS ]]; then dir="${BASH_REMATCH[1]}"; elif [[ "$l" =~ $RE_CMD_NU ]]; then dir="${BASH_REMATCH[2]}"; fi
  DONO=desta
  if [ -n "$marca" ]; then
    marca="${marca//\\%/%}"
    if ! mesmo_lugar "$marca" "$INSTALACAO"; then DONO=outra; DONO_CAMINHO="$marca"; fi
  fi
  if [ -n "$dir" ] && ! mesmo_lugar "$dir" "$AQUI"; then
    DONO=outra
    if [ -z "$DONO_CAMINHO" ]; then
      case "$dir" in */deploy) DONO_CAMINHO="${dir%/deploy}" ;; *) DONO_CAMINHO="$dir" ;; esac
      DONO_CAMINHO="${DONO_CAMINHO:-/}"
    fi
  fi
  if [ -z "$marca" ] && [ -z "$dir" ]; then DONO=outra; DONO_CAMINHO="(pasta não identificada na linha: $(printf '%s' "$l" | cut -c1-120))"; fi
}
sem_quebras_no_fim() { local s="$1"; while [ "${s%$'\n'}" != "$s" ]; do s="${s%$'\n'}"; done; printf '%s' "$s"; }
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
  local n_pgcron atual resto="" dfp="" outras="" l c erro tinha=1 novo
  case "$AQUI" in
    *$'\n'*)
      echo "ERRO: o caminho da instalação ($AQUI) tem quebra de linha, que uma linha do cron não comporta — mova a instalação para uma pasta sem quebra de linha no nome e rode de novo: bash deploy/agendar-webhooks.sh basico" >&2
      return 4 ;;
    *'"'* | *'$'* | *'`'* | *'\'* | *'%'*)
      echo "ERRO: o caminho da instalação ($AQUI) tem caractere que o cron não aceita na linha (\" \$ \` \\ ou %) — mova a instalação ou agende à mão (crontab -e) a linha abaixo, já preparada para o cron (o % vai como \\%):" >&2
      echo "  $LINHA_EXPURGO" >&2
      return 4 ;;
  esac
  # (reconferência 5, R5-B1) pasta que termina em espaço/TAB: o marcador no fim da linha perde o espaço e a linha desta instalação
  # deixaria de ser reconhecida (cada execução acrescentaria outra) — recusa como os demais caminhos que o cron não comporta
  case "$INSTALACAO" in
    *[[:space:]])
      echo "ERRO: a pasta da instalação ($INSTALACAO) termina em espaço — renomeie a pasta (sem espaço no fim) ou agende à mão (crontab -e) a linha abaixo:" >&2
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
  # separa a linha DESTA instalação (dfp) do resto; a de outra instalação do DFP fica no resto (cada uma cuida da sua) e é avisada
  if [ -n "$atual" ]; then
    while IFS= read -r l || [ -n "$l" ]; do
      classificar "$l"
      case "$DONO" in
        desta) dfp+="$l"$'\n' ;;
        outra)
          resto+="$l"$'\n'
          case $'\n'"$outras" in *$'\n'"$DONO_CAMINHO"$'\n'*) ;; *) outras+="$DONO_CAMINHO"$'\n' ;; esac ;;
        *) resto+="$l"$'\n' ;;
      esac
    done <<< "$atual"
  fi
  dfp="$(sem_quebras_no_fim "$dfp")"
  resto="$(sem_quebras_no_fim "$resto")"
  if [ -n "$outras" ]; then
    while IFS= read -r c; do
      if [ -n "$c" ]; then echo "aviso: há outra instalação do DFP neste crontab: $c — mantida (cada instalação cuida só da própria linha)"; fi
    done <<< "$outras"
  fi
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
    # (caminho entre aspas e % como \% — reconferência 4, I10: as linhas funcionam coladas no crontab, qualquer que seja a pasta)
    echo "* * * * * bash $(arg_cron "$AQUI/agendar-webhooks.sh") despachar 2>&1 | logger -t dfp-webhooks"
    # Conferência diária das fontes oficiais de legislação (avisa o admin quando a página muda):
    echo "17 6 * * * bash $(arg_cron "$AQUI/agendar-webhooks.sh") monitorar-leis 2>&1 | logger -t dfp-webhooks"
    # Telemetria de erros do app (2.14.1): expurgo diário do que passou de 90 dias (LGPD) — o deploy/instalar.sh já instala esta
    # linha (bash deploy/agendar-webhooks.sh basico); se colar à mão, não repita a linha:
    echo "$LINHA_EXPURGO"
    ;;
  *) echo "uso: bash deploy/agendar-webhooks.sh [basico|despachar|monitorar-leis|expurgo-erros]" >&2; exit 2 ;;
esac
