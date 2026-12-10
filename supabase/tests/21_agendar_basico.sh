#!/usr/bin/env bash
# Teste do "deploy/agendar-webhooks.sh basico" (2.14.1, reconferência de segurança 3 — B1/M1; reconferência 4 — B3/I10), chamado
# pelo teste 21.
#   bash supabase/tests/21_agendar_basico.sh [raiz do repositório]
# Roda uma CÓPIA do script num diretório temporário (com deploy/supabase/ criado ali — o diretório real é ignorado pelo git e
# só existe em produção), com crontab e docker SIMULADOS: nada toca o crontab do usuário nem o Docker. Casos A–I da 3ª revisão, os
# do marcador/cópia/erro de leitura e os da 4ª (M: duas instalações no mesmo crontab; N: o instalar.sh/atualizar.sh continuam e
# repetem o AVISO no fim; O: a linha para colar à mão funciona no cron com % e outros caracteres no caminho).
# Última linha: "ok N/N" ou "FALHOU N/M: <casos>".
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
conta_f() { grep -cF -- "$2" "$1/crontab.tab" 2>/dev/null || true; }
# o que o cron (cronie/vixie) faz com o comando da linha antes do sh: "\%" vira "%"; "%" sem barra termina o comando (o resto iria
# para a entrada padrão)
cron_cmd() {
  local s="$1" out="" i c esc=0
  for ((i = 0; i < ${#s}; i++)); do
    c="${s:i:1}"
    if [ "$esc" = 1 ]; then esc=0; if [ "$c" = "%" ]; then out="${out%?}%"; else out+="$c"; fi; continue; fi
    if [ "$c" = '\' ]; then esc=1; out+="$c"; continue; fi
    if [ "$c" = "%" ]; then break; fi
    out+="$c"
  done
  printf '%s' "$out"
}
# roda uma linha do crontab ($1) como o cron rodaria, com "bash" SIMULADO que só anota o script chamado ($2 = arquivo da anotação);
# flock e logger também simulados
rodar_linha_cron() {
  local d cmd
  d="$(mktemp -d "$TMP/cron.XXXX")"
  printf '#!/bin/sh\nprintf "%%s\\n" "$1" >> "%s"\n' "$2" > "$d/bash"
  printf '#!/bin/sh\nshift 2; exec "$@"\n' > "$d/flock"; printf '#!/bin/sh\ncat >/dev/null\n' > "$d/logger"
  chmod +x "$d/bash" "$d/flock" "$d/logger"
  cmd="$(cron_cmd "$(printf '%s' "$1" | cut -d' ' -f6-)")"
  (cd /; PATH="$d:$PATH" sh -c "$cmd") >/dev/null 2>&1
}

S="$(instalacao dfp)"
LINHA="$(cd /; bash "$S" | grep -F '# dfp:expurgo-erros')"
INST="$(dirname "$(dirname "$S")")"   # a pasta da instalação simulada
TRAVA="/tmp/dfp-erros-expurgo-$(printf '%s' "$INST" | cksum | cut -d' ' -f1).lock"
confere "$([ "$LINHA" = "17 3 * * * flock -n $TRAVA bash \"$(dirname "$S")/agendar-webhooks.sh\" expurgo-erros 2>&1 | logger -t dfp-webhooks # dfp:expurgo-erros $INST" ]; echo $?)" \
  "linha impressa: caminho entre aspas, trava só desta instalação e marcador # dfp:expurgo-erros <pasta da instalação> no fim"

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
  && [ "$(conta "$d" '^# 17 3 .*agendar-webhooks.sh expurgo-erros')" = 1 ] && [ "$(conta "$d" 'backup.sh')" = 1 ] && [ "$(conta_f "$d" "# dfp:expurgo-erros $INST")" = 1 ] \
  && ! grep -q 'outra instalação' "$d/saida"; echo $?)" \
  "D: linhas de terceiros com \"expurgo-erros\" e linha comentada ficam; a do DFP entra uma vez"

# E. "crontab -l" FALHA por outro motivo → aborta (código 3), não escreve, mensagem clara
d="$(ambiente erro 0)"; printf '0 2 * * * bash /opt/dfp/deploy/backup.sh\n15 4 * * 0 /usr/local/bin/renovar-certificado.sh\n' > "$d/crontab.tab"; cp "$d/crontab.tab" "$d/antes"; rodar "$d" "$S"
confere "$([ "$(cat "$d/rc")" = 3 ] && [ "$(escritas "$d")" = 0 ] && cmp -s "$d/antes" "$d/crontab.tab" && grep -q 'NÃO foi alterado' "$d/saida" && grep -q 'I/O error' "$d/saida"; echo $?)" \
  "E: erro de leitura do crontab (não \"no crontab for\") → aborta com código 3, sem escrever, com a mensagem"
# … e o instalar.sh/atualizar.sh avisam (o "|| echo AVISO" continua lá)
confere "$(grep -q '^bash "\$AQUI/agendar-webhooks.sh" basico || { AVISO_BASICO=' "$RAIZ/deploy/instalar.sh" && grep -q '^bash "\$AQUI/agendar-webhooks.sh" basico || { AVISO_BASICO=' "$RAIZ/deploy/atualizar.sh"; echo $?)" \
  "E: instalar.sh e atualizar.sh avisam quando o basico falha"

# F. duas vezes (idempotente) com as linhas ANTIGAS desta instalação: a da integração e a deste script de antes do marcador (7fcb96f:
# sem marcador, sem aspas) e a de 8deb8bb (aspas, marcador sem a pasta) — todas apontam para ESTA pasta e são trocadas pela atual
DS="$(dirname "$S")"
d="$(ambiente ok 0)"; printf '0 2 * * * bash /opt/dfp/deploy/backup.sh\n17 3 * * * flock -n /tmp/dfp-erros-expurgo.lock bash %s/agendar-integracao.sh expurgo-erros\n17 3 * * * flock -n /tmp/dfp-erros-expurgo.lock bash %s/agendar-webhooks.sh expurgo-erros 2>&1 | logger -t dfp-webhooks\n17 3 * * * flock -n /tmp/dfp-erros-expurgo.lock bash "%s/agendar-webhooks.sh" expurgo-erros 2>&1 | logger -t dfp-webhooks # dfp:expurgo-erros\n' "$DS" "$DS" "$DS" > "$d/crontab.tab"
rodar "$d" "$S"; rc1="$(cat "$d/rc")"; rodar "$d" "$S"
confere "$([ "$rc1" = 0 ] && [ "$(cat "$d/rc")" = 0 ] && [ "$(cat "$d/crontab.tab")" = "$(printf '0 2 * * * bash /opt/dfp/deploy/backup.sh\n%s' "$LINHA")" ] \
  && [ "$(escritas "$d")" = 1 ] && [ "$(copias "$d")" = 1 ] && grep -q 'já está no crontab' "$d/saida"; echo $?)" \
  "F: linhas antigas DESTA instalação (integração, 7fcb96f sem marcador, 8deb8bb com marcador sem pasta) trocadas pela atual; 2ª vez não escreve nada"
# F2. as mesmas linhas antigas, mas de OUTRA pasta (/opt/dfp): ficam, com aviso; a desta instalação entra
d="$(ambiente ok 0)"; printf '0 2 * * * bash /opt/dfp/deploy/backup.sh\n17 3 * * * flock -n /tmp/dfp-erros-expurgo.lock bash /opt/dfp/deploy/agendar-integracao.sh expurgo-erros\n17 3 * * * flock -n /tmp/dfp-erros-expurgo.lock bash /opt/dfp/deploy/agendar-webhooks.sh expurgo-erros 2>&1 | logger -t dfp-webhooks\n17 3 * * * flock -n /tmp/dfp-erros-expurgo.lock bash "/opt/dfp/deploy/agendar-webhooks.sh" expurgo-erros 2>&1 | logger -t dfp-webhooks # dfp:expurgo-erros\n' > "$d/crontab.tab"
cp "$d/crontab.tab" "$d/antes"; rodar "$d" "$S"
confere "$([ "$(cat "$d/rc")" = 0 ] && [ "$(cat "$d/crontab.tab")" = "$(printf '%s\n%s' "$(cat "$d/antes")" "$LINHA")" ] \
  && [ "$(grep -c 'há outra instalação do DFP neste crontab: /opt/dfp — mantida' "$d/saida")" = 1 ]; echo $?)" \
  "F2: linhas antigas do DFP de OUTRA pasta (/opt/dfp) ficam intactas, com o aviso \"há outra instalação do DFP neste crontab: /opt/dfp — mantida\""

# G. pg_cron já tem o job: sem a linha → não escreve; sem crontab → não cria; com a linha → tira (com cópia)
d="$(ambiente ok 1)"; printf '0 2 * * * bash /opt/dfp/deploy/backup.sh\n' > "$d/crontab.tab"; rodar "$d" "$S"
g1="$([ "$(cat "$d/rc")" = 0 ] && [ "$(escritas "$d")" = 0 ]; echo $?)"
d="$(ambiente sem 1)"; rodar "$d" "$S"
g2="$([ "$(cat "$d/rc")" = 0 ] && [ ! -f "$d/crontab.tab" ]; echo $?)"
d="$(ambiente ok 1)"; printf '0 2 * * * bash /opt/dfp/deploy/backup.sh\n17 3 * * * flock -n /tmp/dfp-erros-expurgo.lock bash "%s/agendar-webhooks.sh" expurgo-erros 2>&1 | logger -t dfp-webhooks # dfp:expurgo-erros\n30 1 * * * /home/ops/limpar-expurgo-erros-nginx.sh\n' "$DS" > "$d/crontab.tab"; rodar "$d" "$S"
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


# ------------------------------------------------------------------------------------------------ reconferência 4
# M. (B3) DUAS instalações do DFP no mesmo usuário (homologação e produção no mesmo servidor): cada uma mantém a sua linha, com e sem
# pg_cron, e cada linha tem a própria trava (no mesmo minuto, com a mesma trava e "flock -n", uma ficaria sem expurgo)
SA="$(instalacao 'dfp-homolog')"; SB="$(instalacao 'dfp-producao')"
LA="$(cd /; bash "$SA" | grep -F '# dfp:expurgo-erros')"; LB="$(cd /; bash "$SB" | grep -F '# dfp:expurgo-erros')"
IA="$(dirname "$(dirname "$SA")")"; IB="$(dirname "$(dirname "$SB")")"
d="$(ambiente ok 0)"; printf '0 2 * * * bash /opt/x/backup.sh\n' > "$d/crontab.tab"
rodar "$d" "$SA"; rodar "$d" "$SB"; rc_b="$(cat "$d/rc")"; saida_b="$(cat "$d/saida")"; rodar "$d" "$SA"; rodar "$d" "$SB"
confere "$([ "$rc_b" = 0 ] && [ "$(cat "$d/crontab.tab")" = "$(printf '0 2 * * * bash /opt/x/backup.sh\n%s\n%s' "$LA" "$LB")" ] \
  && printf '%s' "$saida_b" | grep -qF "há outra instalação do DFP neste crontab: $IA — mantida" && [ "$(escritas "$d")" = 2 ] \
  && [ "$(printf '%s\n%s' "$LA" "$LB" | grep -oE 'flock -n [^ ]+' | sort -u | wc -l)" = 2 ]; echo $?)" \
  "M: duas instalações no mesmo crontab — a produção mantém a linha da homologação (com aviso) e vice-versa; idempotentes; travas diferentes"
# … com pg_cron numa delas: ela tira só a SUA linha (a da outra fica); e a outra, sem pg_cron, continua com a dela
d2="$(ambiente ok 1)"; cp "$d/crontab.tab" "$d2/crontab.tab"; rodar "$d2" "$SA"; rc_a="$(cat "$d2/rc")"
d3="$(ambiente ok 0)"; cp "$d2/crontab.tab" "$d3/crontab.tab"; rodar "$d3" "$SB"
confere "$([ "$rc_a" = 0 ] && [ "$(cat "$d2/crontab.tab")" = "$(printf '0 2 * * * bash /opt/x/backup.sh\n%s' "$LB")" ] \
  && grep -qF "há outra instalação do DFP neste crontab: $IB — mantida" "$d2/saida" \
  && [ "$(cat "$d3/rc")" = 0 ] && [ "$(escritas "$d3")" = 0 ] && grep -q 'já está no crontab' "$d3/saida"; echo $?)" \
  "M: com pg_cron, a homologação tira só a PRÓPRIA linha (a da produção fica, com aviso); a produção continua com a dela"
# … e a homologação com pg_cron num crontab que só tem a linha da PRODUÇÃO: não escreve nada
d4="$(ambiente ok 1)"; printf '0 2 * * * bash /opt/x/backup.sh\n%s\n' "$LB" > "$d4/crontab.tab"; rodar "$d4" "$SA"
confere "$([ "$(cat "$d4/rc")" = 0 ] && [ "$(escritas "$d4")" = 0 ] && [ "$(conta_f "$d4" "# dfp:expurgo-erros $IB")" = 1 ]; echo $?)" \
  "M: com pg_cron e só a linha da OUTRA instalação no crontab, nada é alterado"
# M2. a mesma instalação por outro caminho (link simbólico): a linha antiga com o caminho físico é desta instalação (trocada, não duplicada)
ln -s "$INST" "$TMP/inst/dfp-atalho"
d="$(ambiente ok 0)"; printf '17 3 * * * flock -n /tmp/dfp-erros-expurgo.lock bash %s/agendar-webhooks.sh expurgo-erros 2>&1 | logger -t dfp-webhooks\n' "$DS" > "$d/crontab.tab"
rodar "$d" "$TMP/inst/dfp-atalho/deploy/agendar-webhooks.sh"
confere "$([ "$(cat "$d/rc")" = 0 ] && [ "$(conta "$d" 'expurgo-erros')" = 1 ] && [ "$(conta_f "$d" "# dfp:expurgo-erros $TMP/inst/dfp-atalho")" = 1 ] \
  && ! grep -q 'outra instalação' "$d/saida"; echo $?)" \
  "M2: a mesma instalação chamada por um link simbólico reconhece a própria linha antiga (troca, não duplica nem avisa)"

# N. (I10) o basico falha dentro do instalar.sh / atualizar.sh REAIS (cópias, com docker e crontab simulados): a instalação continua
# (código 0) e o AVISO é repetido no fim — a última linha impressa; sem falha, nenhum aviso
pacote() {   # $1 = nome da pasta → raiz de uma instalação simulada completa (deploy/, deploy/supabase/, supabase/)
  local base="$TMP/inst/$1"
  mkdir -p "$base/deploy/supabase/volumes/functions" "$base/supabase/migrations" "$base/supabase/functions/f1"
  cp "$ORIG" "$RAIZ/deploy/instalar.sh" "$RAIZ/deploy/atualizar.sh" "$base/deploy/"
  printf 'DFP_MUNICIPIO=demo\nDFP_DEMO=sim\nDFP_AMBIENTE=homologacao\nDFP_URL_APP=https://app.exemplo.invalid\nDFP_URL_API=https://api.exemplo.invalid\n' > "$base/deploy/.env"
  : > "$base/deploy/supabase/docker-compose.yml"
  printf 'DASHBOARD_PASSWORD=ficticia\nDFP_CRON_SECRET=ficticio\n' > "$base/deploy/supabase/.env"
  echo 'select 1;' > "$base/supabase/migrations/00000000000000_ficticia.sql"; echo 'select 1;' > "$base/supabase/seed.sql"
  echo '// fictícia' > "$base/supabase/functions/f1/index.ts"
  echo "$base"
}
docker_simulado() {   # o docker que o instalar/atualizar/basico chamam: banco pronto, auth pronto, 1 admin, sem pg_cron
  printf '#!/bin/sh\ncase "$*" in\n  *cron.job*) echo 0 ;;\n  *auth.users*) echo 1 ;;\n  *"count(*)"*) echo 1 ;;\nesac\nexit 0\n' > "$1/docker"
  chmod +x "$1/docker"
}
ultima_linha() { grep -v '^[[:space:]]*$' "$1" | tail -1; }
n_ok_n=0
for caso in "instalar 3" "atualizar 3" "atualizar 4" "instalar 0"; do
  set -- $caso
  antes_n=$n_ok_n
  if [ "$2" = 4 ]; then P="$(pacote "pac $1 100%")"; else P="$(pacote "pac-$1-$2")"; fi
  if [ "$2" = 3 ]; then d="$(ambiente erro 0)"; else d="$(ambiente sem 0)"; fi
  docker_simulado "$d"
  (cd /; PATH="$d:$PATH" DFP_BACKUP_DIR="$d/copias" bash "$P/deploy/$1.sh" > "$d/saida" 2>&1); rc=$?
  ult="$(ultima_linha "$d/saida")"
  if [ "$2" = 0 ]; then
    [ "$rc" = 0 ] && ! grep -q 'NÃO foi agendado' "$d/saida" && grep -q 'agendado no crontab' "$d/saida" && n_ok_n=$((n_ok_n + 1))
  else
    [ "$rc" = 0 ] && [ "$(grep -c 'NÃO foi agendado' "$d/saida")" = 2 ] \
      && [ "$ult" = "  AVISO: o expurgo diário da telemetria de erros (LGPD, 90 dias) NÃO foi agendado — veja o motivo acima e agende à mão: bash deploy/agendar-webhooks.sh (mostra a linha \"expurgo-erros\" para o crontab -e)" ] \
      && grep -qE 'Instalação concluída|ok: atualizado' "$d/saida" && n_ok_n=$((n_ok_n + 1))
  fi
  [ "$n_ok_n" -gt "$antes_n" ] || { echo "    (N: $1 com o basico saindo com $2 — rc=$rc, última linha: $ult)"; sed 's/^/      | /' "$d/saida" | tail -8; }
done
confere "$([ "$n_ok_n" = 4 ]; echo $?)" \
  "N: basico falhando (código 3 e 4) no instalar.sh/atualizar.sh — continuam (código 0) e o AVISO é repetido como ÚLTIMA linha; sem falha, sem aviso ($n_ok_n/4)"

# O. (I10) caminho que o basico recusa (código 4): a linha "para agendar à mão" e as linhas do modo sem argumento funcionam COLADAS no
# crontab — o cron troca % por quebra de linha (agora vai \%), e aspas, $, crase e barra invertida não quebram o caminho
n_ok_o=0
for nome in 'dfp 100%' 'dfp 50% "aspas" $HOME `id` '"'"'simples'"'"' \barra'; do
  SP="$(instalacao "$nome")"; d="$(ambiente ok 0)"; printf '0 2 * * * x\n' > "$d/crontab.tab"; rodar "$d" "$SP"
  linha="$(grep -E '^  17 3 \* \* \* ' "$d/saida" | sed 's/^  //')"
  : > "$d/chamados"
  rodar_linha_cron "$linha" "$d/chamados"
  (cd /; bash "$SP") | grep -E '^(\*|17) ' > "$d/linhas_sem_arg"
  while IFS= read -r l; do rodar_linha_cron "$l" "$d/chamados"; done < "$d/linhas_sem_arg"
  [ "$(cat "$d/rc")" = 4 ] && [ "$(escritas "$d")" = 0 ] && [ "$(wc -l < "$d/linhas_sem_arg")" = 3 ] \
    && [ "$(sort -u "$d/chamados")" = "$SP" ] && [ "$(wc -l < "$d/chamados")" = 4 ] && n_ok_o=$((n_ok_o + 1)) \
    || { echo "    (O: $nome — rc=$(cat "$d/rc") chamados:"; sed 's/^/      | /' "$d/chamados"; echo "      linha: $linha)"; }
done
confere "$([ "$n_ok_o" = 2 ]; echo $?)" \
  "O: caminho com %, aspas, \$, crase, aspas simples e barra — código 4 sem mexer no crontab; a linha para colar à mão e as 3 do modo sem argumento chamam o script certo no cron ($n_ok_o/2)"

# Q. (reconferência 5, R5-B1) pasta da instalação que termina em espaço ou TAB: o marcador perderia o espaço e cada execução
# acrescentaria uma linha — o basico recusa (código 4) sem mexer no crontab, em duas execuções seguidas
n_ok_q=0
for nome in 'dfp-fim ' "dfp-tab$(printf '\t')"; do
  SP="$(instalacao "$nome")"; d="$(ambiente ok 0)"; printf '0 2 * * * x\n' > "$d/crontab.tab"
  rodar "$d" "$SP"; rc1="$(cat "$d/rc")"; rodar "$d" "$SP"; rc2="$(cat "$d/rc")"
  [ "$rc1" = 4 ] && [ "$rc2" = 4 ] && [ "$(escritas "$d")" = 0 ] && [ "$(conta "$d" 'expurgo-erros')" = 0 ] && n_ok_q=$((n_ok_q + 1)) \
    || echo "    (Q: '$nome' — rc=$rc1/$rc2 escritas=$(escritas "$d") linhas=$(conta "$d" 'expurgo-erros'))"
done
confere "$([ "$n_ok_q" = 2 ]; echo $?)" \
  "Q: pasta que termina em espaço ou TAB — código 4 nas duas execuções, crontab intocado (nada acumula) ($n_ok_q/2)"

if [ "$n_ok" = "$n_tot" ]; then echo "ok $n_ok/$n_tot"; else echo "FALHOU $n_ok/$n_tot:$falhas"; exit 1; fi
