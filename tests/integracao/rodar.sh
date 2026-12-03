#!/usr/bin/env bash
# =============================================================================================================================
# tests/integracao/rodar.sh — teste PONTA A PONTA da 2.14 (lote J): DFP (PostgreSQL + Edge Functions reais) + agente do
# município + cópia REAL do e-Cidade + simulador do SEI + middleware PHP do push, rodando juntos.
#
#   DENO=<deno> bash tests/integracao/rodar.sh
#
# Faz, nesta ordem (um processo pesado por vez):
#   1. confere ferramentas, os dois clusters (sobe o que estiver parado, se for root) e as portas 8831-8839 (livres);
#   2. banco-modelo do DFP: DFP_TEST_DB=dfp_int_j bash supabase/tests/rodar_testes.sh (suíte SQL inteira, ~15 s);
#   3. modelo do e-Cidade: cópia do banco "ecidade" (NUNCA alterado) na variante 2024 (dump + migrações oficiais) com o pacote
#      dfp_integracao, o papel dfp_agente, a seed de homologação e as simulações da Fazenda → dfp_ec_j_modelo;
#   4. deno test tests/integracao/ (cada arquivo clona o modelo do DFP e o do e-Cidade e apaga os clones no fim: no máximo
#      duas cópias do e-Cidade ao mesmo tempo);
#   5. limpeza SEMPRE (trap): processos do teste (grupo próprio), portas 8831-8839, bancos dfp_int_j*, cópias dfp_ec_j*,
#      papéis do cluster do e-Cidade criados por esta rodada (os que já existiam nunca são tocados) e arquivos temporários.
# Saída: os passos de cada cenário, um resumo (contagens e tempo) e o código de saída do deno test (0 = tudo verde).
#
# Variáveis:
#   DENO                      binário do Deno (padrão: deno no PATH)
#   PGHOST/PGPORT/PGUSER      cluster do DFP (padrão /tmp, 5433, postgres)
#   EC_PGHOST/EC_PGPORT/EC_PGUSER  cluster do e-Cidade (padrão /var/lib/postgresql/ecidade_cgm/sock, 55433, ecidade)
#   ECIDADE_ORIGEM            banco com o dump oficial (padrão ecidade; só é lido como modelo)
#   DFP_INT_J_DEFEITOS=1      aceito por compatibilidade: os passos DEFEITO-J-1/2/3 (defeitos corrigidos na retaguarda 2.14) rodam sempre
#   DFP_INT_J_MANTER=1        não apaga os bancos no fim (depuração)
#   DFP_INT_J_FILTRO=<texto>  só os testes cujo nome contém o texto (deno test --filter)
#   DFP_INT_J_LOG=<arquivo>   onde guardar o log completo (padrão: $TMPDIR/dfp-integracao-j.log)
# =============================================================================================================================
set -uo pipefail
INICIO=$(date +%s)
AQUI="$(cd "$(dirname "$0")" && pwd)"
RAIZ="$(cd "$AQUI/../.." && pwd)"
DENO="${DENO:-deno}"
export PGHOST="${PGHOST:-/tmp}" PGPORT="${PGPORT:-5433}" PGUSER="${PGUSER:-postgres}" PGTZ="${PGTZ:-America/Sao_Paulo}"
EC_PGHOST="${EC_PGHOST:-/var/lib/postgresql/ecidade_cgm/sock}"
EC_PGPORT="${EC_PGPORT:-55433}"
EC_PGUSER="${EC_PGUSER:-ecidade}"
ECIDADE_ORIGEM="${ECIDADE_ORIGEM:-ecidade}"
MODELO_DFP=dfp_int_j
MODELO_EC=dfp_ec_j_modelo
PORTAS=$(seq 8831 8839)
MANTER="${DFP_INT_J_MANTER:-0}"
RUN="$(mktemp -d "${TMPDIR:-/tmp}/dfp-int-j.XXXXXX")"
LOG="${DFP_INT_J_LOG:-${TMPDIR:-/tmp}/dfp-integracao-j.log}"
PGID=""
SAIDA=1

passo() { printf '\n== %s\n' "$*"; }
info() { printf '   %s\n' "$*"; }
falhar() { printf '   ERRO: %s\n' "$*" >&2; exit 1; }
ec() { PGHOST="$EC_PGHOST" PGPORT="$EC_PGPORT" PGUSER="$EC_PGUSER" PGCLIENTENCODING=UTF8 "$@"; }
porta_ocupada() { (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }

# ------------------------------------------------------------------------------------------------------------- limpeza
PAPEIS_ANTES=""
limpar() {
  local rc=$?
  set +e
  printf '\n== limpeza\n'
  if [ -n "$PGID" ]; then kill -TERM -- "-$PGID" 2>/dev/null; sleep 1; kill -KILL -- "-$PGID" 2>/dev/null; fi
  # processos que tenham sobrado nas portas do lote J e que sejam desta rodada (php -S do middleware, deno do teste)
  for p in $PORTAS; do
    for pid in $(lsof -t -iTCP:"$p" -sTCP:LISTEN 2>/dev/null); do
      if tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | grep -q -e "$AQUI" -e "$RUN"; then kill -TERM "$pid" 2>/dev/null && info "processo $pid (porta $p) encerrado"; fi
    done
  done
  local ocupadas=""
  for p in $PORTAS; do porta_ocupada "$p" && ocupadas="$ocupadas $p"; done
  [ -n "$ocupadas" ] && info "aviso: portas ainda ocupadas por processos de fora desta rodada:$ocupadas" || info "portas 8831-8839 livres"
  if [ "$MANTER" != "1" ]; then
    local n=0
    for db in $(psql -X -At -d postgres -c "select datname from pg_database where datname = '$MODELO_DFP' or datname like 'dfp\_int\_j\_%'" 2>/dev/null); do
      psql -X -q -d postgres -c "drop database if exists \"$db\" with (force)" >/dev/null 2>&1 && n=$((n + 1))
    done
    info "bancos do DFP apagados: $n"
    n=0
    for db in $(ec psql -X -At -d postgres -c "select datname from pg_database where datname like 'dfp\_ec\_j\_%'" 2>/dev/null); do
      ec psql -X -q -d postgres -c "drop database if exists \"$db\" with (force)" >/dev/null 2>&1 && n=$((n + 1))
    done
    info "cópias do e-Cidade apagadas: $n"
    for r in dfp_agente dfp_integracao_dono; do
      case "$PAPEIS_ANTES" in *" $r "*) continue;; esac
      if ec psql -X -At -d postgres -c "select 1 from pg_roles where rolname = '$r'" 2>/dev/null | grep -q 1; then
        if ec psql -X -q -d postgres -c "drop role $r" >/dev/null 2>&1; then info "papel $r (criado por esta rodada) removido"
        else info "aviso: papel $r ainda tem dependências em outro banco do cluster (não removido)"; fi
      fi
    done
  else
    info "DFP_INT_J_MANTER=1: bancos mantidos ($MODELO_DFP, dfp_int_j_*, $MODELO_EC, dfp_ec_j_*)"
  fi
  rm -rf "$RUN"
  [ "$rc" = 0 ] || [ "$SAIDA" != 0 ] || SAIDA=$rc
  printf '\n== fim (%s s) — código de saída %s\n' "$(( $(date +%s) - INICIO ))" "$SAIDA"
  exit "$SAIDA"
}
trap limpar EXIT
trap 'SAIDA=130; exit 130' INT TERM

# ------------------------------------------------------------------------------------------------------------- 1. pré-requisitos
passo "1. pré-requisitos"
for f in psql pg_isready php openssl lsof setsid; do command -v "$f" >/dev/null || falhar "falta o programa $f"; done
"$DENO" --version >/dev/null 2>&1 || falhar "Deno não encontrado (defina DENO=<caminho>)"
info "$("$DENO" --version | head -1) · $(php -r 'echo "PHP ", PHP_VERSION;') · $(psql --version)"
subir_cluster() { # $1 rótulo, $2 data dir, $3 porta, $4 socket, $5 log
  if [ "$(id -u)" = 0 ] && [ -d "$2" ]; then
    info "cluster $1 parado: subindo (pg_ctl start)"
    su postgres -c "/usr/lib/postgresql/16/bin/pg_ctl -D $2 -o '-p $3 -k $4 -c listen_addresses=' -l $5 start" >/dev/null 2>&1
    for _ in $(seq 1 30); do pg_isready -q -h "$4" -p "$3" && return 0; sleep 1; done
  fi
  return 1
}
pg_isready -q || subir_cluster DFP /var/lib/postgresql/pgtest "$PGPORT" "$PGHOST" /var/lib/postgresql/pgtest.log || falhar "cluster do DFP fora do ar ($PGHOST:$PGPORT)"
pg_isready -q -h "$EC_PGHOST" -p "$EC_PGPORT" || subir_cluster e-Cidade /var/lib/postgresql/ecidade_cgm/data "$EC_PGPORT" "$EC_PGHOST" /var/lib/postgresql/ecidade_cgm/pg.log \
  || falhar "cluster do e-Cidade fora do ar ($EC_PGHOST:$EC_PGPORT)"
info "clusters no ar: DFP $PGHOST:$PGPORT · e-Cidade $EC_PGHOST:$EC_PGPORT"
ec psql -X -At -d "$ECIDADE_ORIGEM" -c "select 1" >/dev/null 2>&1 || falhar "banco de origem do e-Cidade ($ECIDADE_ORIGEM) inacessível"
for p in $PORTAS; do porta_ocupada "$p" && falhar "porta $p ocupada (o lote J usa 8831-8839)"; done
info "portas 8831-8839 livres"
PAPEIS_ANTES=" $(ec psql -X -At -d postgres -c "select string_agg(rolname, ' ') from pg_roles where rolname in ('dfp_agente', 'dfp_integracao_dono')" 2>/dev/null) "
for db in $(ec psql -X -At -d postgres -c "select datname from pg_database where datname like 'dfp\_ec\_j\_%'"); do
  ec psql -X -q -d postgres -c "drop database if exists \"$db\" with (force)" >/dev/null 2>&1 && info "cópia antiga $db apagada"
done

# ------------------------------------------------------------------------------------------------------------- 2. modelo do DFP
passo "2. banco-modelo do DFP ($MODELO_DFP): migrações 2.14 + suíte SQL"
T0=$(date +%s)
( cd "$RAIZ" && DFP_TEST_DB="$MODELO_DFP" bash supabase/tests/rodar_testes.sh ) > "$RUN/modelo_dfp.log" 2>&1 \
  || { tail -20 "$RUN/modelo_dfp.log" >&2; falhar "suíte SQL (modelo do DFP) falhou"; }
info "$(grep -c '✓' "$RUN/modelo_dfp.log") verificações SQL ok · $(tail -1 "$RUN/modelo_dfp.log" | sed 's/^== //') ($(( $(date +%s) - T0 )) s)"
for x in "${MODELO_DFP}_novo" "${MODELO_DFP}_v1"; do psql -X -q -d postgres -c "drop database if exists $x" >/dev/null 2>&1; done

# ------------------------------------------------------------------------------------------------------------- 3. modelo do e-Cidade
passo "3. modelo do e-Cidade ($MODELO_EC): cópia do dump (variante 2024) + pacote dfp_integracao + papéis + seed"
T0=$(date +%s)
ec env ECIDADE_ORIGEM="$ECIDADE_ORIGEM" bash "$RAIZ/agente/testes/ecidade/preparar_banco.sh" dfp_ec_j_tmp22 "$MODELO_EC" > "$RUN/modelo_ec.log" 2>&1 \
  || { tail -20 "$RUN/modelo_ec.log" >&2; falhar "preparar_banco.sh falhou"; }
ec psql -X -q -d postgres -c "drop database if exists dfp_ec_j_tmp22" >/dev/null 2>&1   # a 2022 só serve de passo para a 2024
ec psql -X -q -v ON_ERROR_STOP=1 -d "$MODELO_EC" -f "$RAIZ/agente/sql/dfp_integracao_ecidade.sql" >> "$RUN/modelo_ec.log" 2>&1 || falhar "pacote dfp_integracao"
ec psql -X -q -v ON_ERROR_STOP=1 -v senha_agente="senha-ficticia-agente-teste-0001" -d "$MODELO_EC" -f "$RAIZ/agente/sql/papeis.sql" >> "$RUN/modelo_ec.log" 2>&1 \
  || falhar "papeis.sql"
for f in seed_homologacao.sql simulacoes.sql; do
  ec psql -X -q -v ON_ERROR_STOP=1 -d "$MODELO_EC" -f "$RAIZ/agente/testes/ecidade/$f" >> "$RUN/modelo_ec.log" 2>&1 || falhar "$f"
done
info "$(grep 'ultima migração' "$RUN/modelo_ec.log" | tail -1 | sed 's/^ *//') · pacote $(ec psql -X -At -d "$MODELO_EC" -c 'select dfp_integracao.fc_versao()') ($(( $(date +%s) - T0 )) s)"
info "cópias do e-Cidade agora: $(ec psql -X -At -d postgres -c "select string_agg(datname, ', ') from pg_database where datname like 'dfp\_ec\_j\_%'")"

# ------------------------------------------------------------------------------------------------------------- 4. deno test
passo "4. cenários ponta a ponta (deno test tests/integracao/)"
[ "${DFP_INT_J_DEFEITOS:-0}" = "1" ] && info "DFP_INT_J_DEFEITOS=1: os passos DEFEITO-J-n (corrigidos) já rodam sempre"
mkdir -p "$RUN/tmp"
FILTRO=()
[ -n "${DFP_INT_J_FILTRO:-}" ] && FILTRO=(--filter "$DFP_INT_J_FILTRO")
T0=$(date +%s)
( cd "$RAIZ" && exec setsid env TMPDIR="$RUN/tmp" NO_COLOR=1 \
    DFP_AGENTE_TESTE_DFP_MODELO="$MODELO_DFP" DFP_INT_J_EC_MODELO="$MODELO_EC" DFP_INT_EDGE_DB=dfp_int_j_push \
    DFP_AGENTE_TESTE_EC_HOST="$EC_PGHOST" DFP_AGENTE_TESTE_EC_PORTA="$EC_PGPORT" DFP_AGENTE_TESTE_EC_USUARIO="$EC_PGUSER" \
    DFP_INT_J_DEFEITOS="${DFP_INT_J_DEFEITOS:-0}" DFP_INT_J_MANTER="$MANTER" \
    "$DENO" test --config tests/integracao/deno.json --unsafely-ignore-certificate-errors=127.0.0.1 \
      --allow-env --allow-read --allow-write --allow-net --allow-run --allow-sys "${FILTRO[@]}" tests/integracao/ ) > "$RUN/deno.log" 2>&1 &
DPID=$!
PGID=$(ps -o pgid= "$DPID" 2>/dev/null | tr -d ' ')
# saída legível ao vivo: passos, linhas "·" e resultados (sem o ruído do runtime)
tail -n +1 -f "$RUN/deno.log" --pid="$DPID" 2>/dev/null | grep --line-buffered -v -e 'output -------' -e 'output end -----' -e 'Deno.serve: request.signal' \
  -e 'DANGER' -e '^Check ' -e '^\s*at ' -e ' \.\.\.$' &
TAILPID=$!
wait "$DPID"
RC=$?
sleep 0.5
kill "$TAILPID" 2>/dev/null
PGID=""
cp "$RUN/deno.log" "$LOG" 2>/dev/null
DUR=$(( $(date +%s) - T0 ))

# ------------------------------------------------------------------------------------------------------------- 5. resumo
passo "5. resumo"
RES=$(grep -E '^(ok|FAILED) \|' "$RUN/deno.log" | tail -1)
PASSOS_OK=$(grep -cE '^\s+.+ \.\.\. ok \(' "$RUN/deno.log")
PASSOS_FALHA=$(grep -cE '^\s+.+ \.\.\. FAILED' "$RUN/deno.log")
IGN=$(grep -cE ' \.\.\. ignored' "$RUN/deno.log")
info "deno test: ${RES:-sem resumo (veja o log)}"
info "passos (t.step): $PASSOS_OK ok, $PASSOS_FALHA com falha, $IGN ignorados (DEFEITO-J-n e afins); tempo dos cenários: ${DUR} s"
grep -E '^\s+DEFEITO-J-[0-9]+ .* \.\.\. ' "$RUN/deno.log" | sed -E 's/^\s+(DEFEITO-J-[0-9]+ \(P[0-9][^)]*\))(.{0,90}).* \.\.\. (.*)$/   \1\2… → \3/'
info "log completo: $LOG"
SAIDA=$RC
exit "$RC"
