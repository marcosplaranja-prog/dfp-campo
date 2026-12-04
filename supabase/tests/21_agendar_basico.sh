#!/usr/bin/env bash
# Teste do "deploy/agendar-webhooks.sh basico" (2.14.1, reconferência de segurança 3 — B1/M1), chamado pelo teste 21.
#   bash supabase/tests/21_agendar_basico.sh [raiz do repositório]
# Roda uma CÓPIA do script num diretório temporário (com deploy/supabase/ criado ali — o diretório real é ignorado pelo git e
# só existe em produção), com crontab e docker SIMULADOS: nada toca o crontab do usuário nem o Docker. Casos A–I da revisão e
# os do marcador/cópia/erro de leitura. Última linha: "ok N/N" ou "FALHOU N/M: <casos>".
set -uo pipefail
RAIZ="$(cd "${1:-$(dirname "$0")/../..}" && pwd)"
ORIG="$RAIZ/deploy/agendar-webhooks.sh"
[ -f "$ORIG" ] || { echo "FALHOU 0/0: não achei $ORIG"; exit 1; }
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
n_ok=0; n_tot=0; falhas=""
confere() {   # $1 = condição (0 = passou), $2 = descrição
  n_tot=$((n_tot + 1))
  if [ "$1" = 0 ]; then n_ok=$((n_ok + 1)); echo "  ok   $2"; else falhas="$falhas [$2]"; echo "  FALHOU $2"; fi
}
# instalação simulada: $1 = nome da pasta (pode ter espaço) → devolve o caminho do script copiado
instalacao() {
  local base="$TMP/inst/$1"
  mkdir -p "$base/deploy/supabase"
  cp "$ORIG" "$base/deploy/agendar-webhooks.sh"
  echo "$base/deploy/agendar-webhooks.sh"
}
# crontab/docker simulados: $1 = modo do "crontab -l" (ok | sem | erro), $2 = saída do docker (jobs no pg_cron: 0 ou 1)
ambiente() {
  local d
  d="$(mktemp -d "$TMP/amb.XXXX")"
  cat > "$d/crontab" <<CR
#!/bin/sh
if [ "\$1" = "-l" ]; then
  case "$1" in
    sem)  [ -f "\$0.tab" ] && { cat "\$0.tab"; exit 0; }; echo "no crontab for \$(id -un)" >&2; exit 1 ;;
    erro) echo "crontab: error reading crontab (I/O error)" >&2; exit 1 ;;
    *)    cat "\$0.tab" 2>/dev/null || { echo "no crontab for \$(id -un)" >&2; exit 1; } ;;
  esac
else cat > "\$0.tab"; echo escreveu >> "\$0.escritas"; fi
CR
  printf '#!/bin/sh\necho %s\n' "$2" > "$d/docker"
  chmod +x "$d/crontab" "$d/docker"
  echo "$d"
}
# roda o "basico" com o ambiente $1 e o script $2 (cópias do crontab em $1/copias); código de saída em $1/rc, saída em $1/saida
rodar() { (cd /; PATH="$1:$PATH" DFP_BACKUP_DIR="$1/copias" bash "$2" basico > "$1/saida" 2>&1); echo $? > "$1/rc"; }
escritas() { if [ -f "$1/crontab.escritas" ]; then wc -l < "$1/crontab.escritas" | tr -d ' '; else echo 0; fi; }
copias() { find "$1/copias" -name 'crontab-*.txt' 2>/dev/null | wc -l | tr -d ' '; }
conta() { grep -cE -- "$2" "$1/crontab.tab" 2>/dev/null || true; }

S="$(instalacao dfp)"
LINHA="$(cd /; bash "$S" | grep -F '# dfp:expurgo-erros')"
confere "$([ "$LINHA" = "17 3 * * * flock -n /tmp/dfp-erros-expurgo.lock bash \"$(dirname "$S")/agendar-webhooks.sh\" expurgo-erros 2>&1 | logger -t dfp-webhooks # dfp:expurgo-erros" ]; echo $?)" \
  "linha impressa: caminho entre aspas e marcador # dfp:expurgo-erros no fim"

# A. usuário sem crontab → cria só a linha do DFP (nada a copiar)
d="$(ambiente sem 0)"; rodar "$d" "$S"
confere "$([ "$(cat "$d/rc")" = 0 ] && [ "$(cat "$d/crontab.tab")" = "$LINHA" ] && [ "$(copias "$d")" = 0 ]; echo $?)" \
  "A: sem crontab (\"no crontab for\") → cria o crontab só com a linha do DFP"

# B. crontab vazio
d="$(ambiente ok 0)"; : > "$d/crontab.tab"; rodar "$d" "$S"
confere "$([ "$(cat "$d/rc")" = 0 ] && [ "$(cat "$d/crontab.tab")" = "$LINHA" ] && [ "$(copias "$d")" = 1 ]; echo $?)" \
  "B: crontab vazio → só a linha do DFP (com cópia do anterior)"

# C. só comentários e variáveis → preservados, na ordem
d="$(ambiente ok 0)"; printf 'MAILTO=ops@exemplo.invalid\n# comentário do usuário\nSHELL=/bin/bash\n' > "$d/crontab.tab"; rodar "$d" "$S"
confere "$([ "$(cat "$d/rc")" = 0 ] && [ "$(cat "$d/crontab.tab")" = "$(printf 'MAILTO=ops@exemplo.invalid\n# comentário do usuário\nSHELL=/bin/bash\n%s' "$LINHA")" ]; echo $?)" \
  "C: comentários e variáveis do usuário preservados"

# D. linha de TERCEIROS que só contém o texto expurgo-erros → preservada
d="$(ambiente ok 0)"; printf '0 2 * * * bash /opt/dfp/deploy/backup.sh\n30 1 * * * /home/ops/limpar-expurgo-erros-nginx.sh\n15 5 * * * /opt/x/rodar.sh expurgo-erros\n# 17 3 * * * bash /opt/dfp/deploy/agendar-webhooks.sh expurgo-erros\n' > "$d/crontab.tab"; rodar "$d" "$S"
confere "$([ "$(cat "$d/rc")" = 0 ] && [ "$(conta "$d" 'limpar-expurgo-erros-nginx')" = 1 ] && [ "$(conta "$d" '/opt/x/rodar.sh expurgo-erros')" = 1 ] \
  && [ "$(conta "$d" '^# 17 3 .*agendar-webhooks.sh expurgo-erros')" = 1 ] && [ "$(conta "$d" 'backup.sh')" = 1 ] && [ "$(conta "$d" '# dfp:expurgo-erros$')" = 1 ]; echo $?)" \
  "D: linhas de terceiros com \"expurgo-erros\" e linha comentada ficam; a do DFP entra uma vez"

# E. "crontab -l" FALHA por outro motivo → aborta (código 3), não escreve, mensagem clara
d="$(ambiente erro 0)"; printf '0 2 * * * bash /opt/dfp/deploy/backup.sh\n15 4 * * 0 /usr/local/bin/renovar-certificado.sh\n' > "$d/crontab.tab"; cp "$d/crontab.tab" "$d/antes"; rodar "$d" "$S"
confere "$([ "$(cat "$d/rc")" = 3 ] && [ "$(escritas "$d")" = 0 ] && cmp -s "$d/antes" "$d/crontab.tab" && grep -q 'NÃO foi alterado' "$d/saida" && grep -q 'I/O error' "$d/saida"; echo $?)" \
  "E: erro de leitura do crontab (não \"no crontab for\") → aborta com código 3, sem escrever, com a mensagem"
# … e o instalar.sh/atualizar.sh avisam (o "|| echo AVISO" continua lá)
confere "$(grep -q '^bash "\$AQUI/agendar-webhooks.sh" basico || echo "  AVISO' "$RAIZ/deploy/instalar.sh" && grep -q '^bash "\$AQUI/agendar-webhooks.sh" basico || echo "  AVISO' "$RAIZ/deploy/atualizar.sh"; echo $?)" \
  "E: instalar.sh e atualizar.sh avisam quando o basico falha"

# F. duas vezes (idempotente) com a linha ANTIGA da integração e a linha antiga deste script (sem marcador, sem aspas)
d="$(ambiente ok 0)"; printf '0 2 * * * bash /opt/dfp/deploy/backup.sh\n17 3 * * * flock -n /tmp/dfp-erros-expurgo.lock bash /opt/dfp/deploy/agendar-integracao.sh expurgo-erros\n17 3 * * * flock -n /tmp/dfp-erros-expurgo.lock bash /opt/dfp/deploy/agendar-webhooks.sh expurgo-erros 2>&1 | logger -t dfp-webhooks\n' > "$d/crontab.tab"
rodar "$d" "$S"; rc1="$(cat "$d/rc")"; rodar "$d" "$S"
confere "$([ "$rc1" = 0 ] && [ "$(cat "$d/rc")" = 0 ] && [ "$(cat "$d/crontab.tab")" = "$(printf '0 2 * * * bash /opt/dfp/deploy/backup.sh\n%s' "$LINHA")" ] \
  && [ "$(escritas "$d")" = 1 ] && [ "$(copias "$d")" = 1 ] && grep -q 'já está no crontab' "$d/saida"; echo $?)" \
  "F: linhas antigas (integração e versão anterior) trocadas pela atual; 2ª vez não escreve nada"

# G. pg_cron já tem o job: sem a linha → não escreve; sem crontab → não cria; com a linha → tira (com cópia)
d="$(ambiente ok 1)"; printf '0 2 * * * bash /opt/dfp/deploy/backup.sh\n' > "$d/crontab.tab"; rodar "$d" "$S"
g1="$([ "$(cat "$d/rc")" = 0 ] && [ "$(escritas "$d")" = 0 ]; echo $?)"
d="$(ambiente sem 1)"; rodar "$d" "$S"
g2="$([ "$(cat "$d/rc")" = 0 ] && [ ! -f "$d/crontab.tab" ]; echo $?)"
d="$(ambiente ok 1)"; printf '0 2 * * * bash /opt/dfp/deploy/backup.sh\n17 3 * * * flock -n /tmp/dfp-erros-expurgo.lock bash /opt/dfp/deploy/agendar-webhooks.sh expurgo-erros 2>&1 | logger -t dfp-webhooks\n30 1 * * * /home/ops/limpar-expurgo-erros-nginx.sh\n' > "$d/crontab.tab"; rodar "$d" "$S"
g3="$([ "$(cat "$d/rc")" = 0 ] && [ "$(cat "$d/crontab.tab")" = "$(printf '0 2 * * * bash /opt/dfp/deploy/backup.sh\n30 1 * * * /home/ops/limpar-expurgo-erros-nginx.sh')" ] && [ "$(copias "$d")" = 1 ]; echo $?)"
confere "$([ "$g1$g2$g3" = 000 ]; echo $?)" \
  "G: com o job no pg_cron, nada no crontab (não escreve à toa; tira só a linha do DFP, com cópia)"

# H. última linha sem quebra de linha e linha com % (cron) → preservadas byte a byte
d="$(ambiente ok 0)"; printf '0 2 * * * bash /opt/dfp/deploy/backup.sh > /var/log/b-$(date +\\%%F).log' > "$d/crontab.tab"; rodar "$d" "$S"
confere "$([ "$(cat "$d/rc")" = 0 ] && [ "$(cat "$d/crontab.tab")" = "$(printf '0 2 * * * bash /opt/dfp/deploy/backup.sh > /var/log/b-$(date +\\%%F).log\n%s' "$LINHA")" ]; echo $?)" \
  "H: última linha sem quebra de linha e linha com % preservadas"

# cópia do crontab anterior: conteúdo igual ao anterior, permissão 600; sem como copiar → não altera
d="$(ambiente ok 0)"; printf '0 2 * * * bash /opt/dfp/deploy/backup.sh\n' > "$d/crontab.tab"; cp "$d/crontab.tab" "$d/antes"; rodar "$d" "$S"
c="$(find "$d/copias" -name 'crontab-*.txt' 2>/dev/null | head -1)"
confere "$([ -n "$c" ] && cmp -s "$c" "$d/antes" && [ "$(stat -c %a "$c")" = 600 ] && grep -qF "$c" "$d/saida"; echo $?)" \
  "cópia do crontab anterior em <dir>/crontab-<data>.txt, idêntica, permissão 600, informada na saída"
d="$(ambiente ok 0)"; printf '0 2 * * * bash /opt/dfp/deploy/backup.sh\n' > "$d/crontab.tab"; cp "$d/crontab.tab" "$d/antes"; : > "$d/copias"
(cd /; PATH="$d:$PATH" DFP_BACKUP_DIR="$d/copias/sub" bash "$S" basico > "$d/saida" 2>&1); rc=$?
confere "$([ "$rc" != 0 ] && [ "$(escritas "$d")" = 0 ] && cmp -s "$d/antes" "$d/crontab.tab"; echo $?)" \
  "sem conseguir guardar a cópia → não altera o crontab (código ≠ 0)"
# sem DFP_BACKUP_DIR → deploy/backups/ da instalação (ignorado pelo git)
d="$(ambiente ok 0)"; printf '0 2 * * * bash /opt/dfp/deploy/backup.sh\n' > "$d/crontab.tab"
(cd /; PATH="$d:$PATH" bash "$S" basico > "$d/saida" 2>&1)
confere "$([ "$(find "$(dirname "$S")/backups" -name 'crontab-*.txt' -perm 600 2>/dev/null | wc -l)" = 1 ]; echo $?)" \
  "sem DFP_BACKUP_DIR, a cópia vai para deploy/backups/ da instalação"

# I. instalação em caminho com espaço → a linha instalada roda o script certo (flock/logger simulados)
SI="$(instalacao 'dfp prefeitura')"
d="$(ambiente sem 0)"; rodar "$d" "$SI"
printf '#!/bin/sh\nshift 2; exec "$@"\n' > "$d/flock"; printf '#!/bin/sh\ncat\n' > "$d/logger"; chmod +x "$d/flock" "$d/logger"
printf '#!/bin/sh\necho "docker $*" >> "%s/docker.log"; echo 0\n' "$d" > "$d/docker"
cmd="$(cut -d' ' -f6- "$d/crontab.tab")"
(cd /; PATH="$d:$PATH" sh -c "$cmd") > "$d/exec" 2>&1
confere "$([ "$(cat "$d/rc")" = 0 ] && grep -qF 'bash "'"$TMP"'/inst/dfp prefeitura/deploy/agendar-webhooks.sh" expurgo-erros' "$d/crontab.tab" \
  && grep -q 'dfp_srv_erros_cliente_expurgar' "$d/docker.log" && [ ! -s "$d/exec" ]; echo $?)" \
  "I: instalação em pasta com espaço → caminho entre aspas; a linha do cron executa o expurgo"
# caminho que o cron não aceita na linha (%, aspas…) → recusa sem mexer
SP="$(instalacao 'dfp 100%')"
d="$(ambiente ok 0)"; printf '0 2 * * * bash /opt/dfp/deploy/backup.sh\n' > "$d/crontab.tab"; rodar "$d" "$SP"
confere "$([ "$(cat "$d/rc")" = 4 ] && [ "$(escritas "$d")" = 0 ]; echo $?)" \
  "caminho com % (o cron trocaria por quebra de linha) → recusa (código 4) sem mexer no crontab"

if [ "$n_ok" = "$n_tot" ]; then echo "ok $n_ok/$n_tot"; else echo "FALHOU $n_ok/$n_tot:$falhas"; exit 1; fi
