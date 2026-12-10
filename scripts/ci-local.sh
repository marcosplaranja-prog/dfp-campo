#!/usr/bin/env bash
# =============================================================================================================================
# scripts/ci-local.sh — roda aqui (ou em qualquer máquina Linux) as MESMAS etapas da integração contínua (.github/workflows/ci.yml).
# O CI chama este mesmo script, uma etapa por job (--so <etapa>): o que passa aqui passa lá, com as mesmas contagens.
#
#   bash scripts/ci-local.sh                        todas as etapas do CI, nesta ordem, uma de cada vez
#   bash scripts/ci-local.sh --so sql,e2e           só as etapas pedidas (sempre na ordem abaixo)
#   bash scripts/ci-local.sh --com-integracao       + a suíte tests/integracao (precisa do cluster com a cópia do e-Cidade)
#   E2E_SUITES="run_sw run_e2e" bash scripts/ci-local.sh --so e2e        só algumas suítes de tela
#
# Etapas:
#   lint        ESLint (falha em ERRO; aviso não falha) + Prettier (só arquivos novos: .prettierignore)
#               + relatório `deno lint` / `deno fmt --check` de supabase/functions, agente, tests e ferramentas (NÃO falha)
#   sql         supabase/tests/rodar_testes.sh num banco DESCARTÁVEL ($DFP_TEST_DB, _novo e _v1; apagados no fim)
#   deno        deno test tests/ (fixtures de assinatura fictícias geradas na hora por tests/assinatura/gerar_fixtures.py)
#   importador  node --test tests/importador/test-*.cjs
#   agente      cd agente && deno task testar
#   novidades   node scripts/conferir-novidades.mjs + node scripts/gerar-icones.mjs --conferir (conferências do preparar-publicacao.sh)
#   e2e         as 17 suítes tests/e2e/run_*.py no Chrome sem interface, incluindo run_sw (PWA offline), as 2 da Fase 0.5
#               (run_correcoes_urgentes, run_correcoes_campo) a da Fase 0.6 (run_assinatura_relatorio) e a da importação de planilhas (run_importacao_planilha); a suíte que falhar é repetida UMA vez e a repetição fica registrada
#               (plano da Fase 0, risco "suíte de tela intermitente"); antes de cada suíte, as portas que ela abre (tests/e2e/portas_e2e.py,
#               com as variáveis DFP_E2E_PORTA_* aplicadas) são conferidas: ocupada por outro processo = suíte não roda
#   integracao  só com --com-integracao: bash tests/integracao/rodar.sh (DFP + Edge Functions + agente + cópia real do e-Cidade +
#               simulador do SEI). Fica FORA do CI: a cópia do e-Cidade (~1 GB) não vai para o repositório.
#
# Variáveis (os padrões são os da máquina de desenvolvimento; o CI define as dele):
#   PGHOST PGPORT PGUSER PGTZ  Postgres 16 LOCAL de teste (padrão /tmp, 5433, postgres, America/Sao_Paulo). Nunca o Supabase real.
#   DENO                       binário do Deno 2 (padrão: deno no PATH)
#   DFP_CHROME                 Chrome/Chromium das suítes de tela (padrão: o Chromium do Playwright)
#   DFP_FIXTURES               pasta com as fixtures de assinatura já geradas (padrão: gera numa pasta temporária)
#   DFP_TEST_DB                banco descartável da suíte SQL (padrão dfp_ci)
#   DFP_CI_LOGS                pasta dos logs (padrão build/ci-logs)
#   E2E_SUITES                 suítes de tela (padrão: as 17)
#   DFP_E2E_DB                 banco das suítes de tela (padrão dfp_e2e; é APAGADO e recriado a cada suíte)
#   DFP_E2E_PORTA_APP/_PONTE   portas do app e da ponte (padrão 8765/8766); DFP_E2E_PORTA_SW (8767), _SW_NOVIDADES (8768),
#                              _SW_IMPORTACAO (8862), _TERCEIRO (8863), _SW_FALHA (8864): duas rodadas na mesma máquina não colidem
#   DFP_E2E_APP                pasta do app servida às suítes (padrão app/; ex.: uma cópia para provar que um teste falha)
#   E2E_REPETIR                quantas vezes repetir uma suíte de tela que falhou (padrão 1; 0 = não repete)
#   E2E_TIMEOUT                tempo máximo de cada suíte de tela, em segundos (padrão 900)
# Saída: uma linha por etapa e um resumo no fim (também em $DFP_CI_LOGS/resumo.txt e, no GitHub, no resumo do job).
# Código de saída: 0 só se todas as etapas pedidas passarem; 1 se alguma falhar; 2 se o uso estiver errado.
# =============================================================================================================================
set -uo pipefail
CHAMADO_DE="$PWD"
RAIZ="$(cd "$(dirname "$0")/.." && pwd)"
cd "$RAIZ" || exit 2

export PGHOST="${PGHOST:-/tmp}" PGPORT="${PGPORT:-5433}" PGUSER="${PGUSER:-postgres}" PGTZ="${PGTZ:-America/Sao_Paulo}"
export NO_COLOR=1 RUST_BACKTRACE=0
DENO="${DENO:-deno}"
case "$DENO" in /*) ;; */*) DENO="$CHAMADO_DE/$DENO" ;; esac # caminho relativo (DENO=./deno) continua valendo dentro de agente/
DB="${DFP_TEST_DB:-dfp_ci}"
LOGS="${DFP_CI_LOGS:-$RAIZ/build/ci-logs}"
E2E_TODAS="run_e2e run_entrega_ciencia run_documentos run_fase3 run_fase4 run_fase5 run_fase6 run_menu_usuario run_sw run_consulta_campo run_novidades run_integracoes run_importacao run_correcoes_urgentes run_correcoes_campo run_assinatura_relatorio run_importacao_planilha"
E2E_SUITES="${E2E_SUITES:-$E2E_TODAS}"
E2E_REPETIR="${E2E_REPETIR:-1}"
E2E_TIMEOUT="${E2E_TIMEOUT:-900}"
E2E_PORTAS_PADRAO="${DFP_E2E_PORTA_APP:-8765} ${DFP_E2E_PORTA_PONTE:-8766}" # app + ponte; as de cada suíte: tests/e2e/portas_e2e.py
ORDEM="lint sql deno importador agente novidades e2e integracao"

uso() { sed -n '3,36p' "$0" | sed 's/^# \{0,1\}//'; }
PEDIDAS=""
COM_INTEGRACAO=0
while [ $# -gt 0 ]; do
  case "$1" in
    --so) [ $# -ge 2 ] || { uso; exit 2; }; PEDIDAS="$(printf '%s' "$2" | tr ',' ' ')"; shift 2 ;;
    --so=*) PEDIDAS="$(printf '%s' "${1#--so=}" | tr ',' ' ')"; shift ;;
    --com-integracao) COM_INTEGRACAO=1; shift ;;
    -h | --ajuda | --help) uso; exit 0 ;;
    *) echo "opção desconhecida: $1" >&2; uso >&2; exit 2 ;;
  esac
done
for e in $PEDIDAS; do
  case " $ORDEM " in *" $e "*) ;; *) echo "etapa desconhecida: $e (etapas: $ORDEM)" >&2; exit 2 ;; esac
done
[ -z "$PEDIDAS" ] && PEDIDAS="lint sql deno importador agente novidades e2e"
[ "$COM_INTEGRACAO" = 1 ] && PEDIDAS="$PEDIDAS integracao"
quer() { case " $PEDIDAS " in *" $1 "*) return 0 ;; esac; return 1; }

mkdir -p "$LOGS" || exit 2
TMP="$(mktemp -d "${TMPDIR:-/tmp}/dfp-ci.XXXXXX")"
GRUPO=""
limpar() {
  [ -n "$GRUPO" ] && kill -TERM -- "-$GRUPO" 2>/dev/null
  rm -rf "$TMP"
}
trap limpar EXIT
trap 'echo; echo "interrompido"; exit 130' INT TERM

# ------------------------------------------------------------------------------------------------------------------- utilidades
INICIO=$(date +%s)
NOMES=() STATUS=() DETALHES=() TEMPOS=()
FALHAS=0
titulo() { printf '\n== %s\n' "$*"; }
info() { printf '   %s\n' "$*"; }
registrar() { # etapa status(ok|FALHOU) detalhe inicio
  local dur=$(($(date +%s) - $4))
  NOMES+=("$1") STATUS+=("$2") DETALHES+=("$3") TEMPOS+=("${dur}s")
  [ "$2" = ok ] || FALHAS=$((FALHAS + 1))
  printf '   => %s: %s — %s (%ss)\n' "$1" "$2" "$3" "$dur"
}
tem() { command -v "$1" >/dev/null 2>&1; }
deno_ok() { "$DENO" --version >/dev/null 2>&1; }
pg_ok() { psql -X -q -d postgres -c 'select 1' >/dev/null 2>&1; }
porta_ocupada() { (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }
falta() { # etapa inicio programas… → registra falha se faltar algum
  local etapa=$1 t0=$2 f faltando=""
  shift 2
  for f in "$@"; do tem "$f" || faltando="$faltando $f"; done
  [ -z "$faltando" ] && return 1
  registrar "$etapa" FALHOU "falta(m) no PATH:$faltando" "$t0"
  return 0
}
falta_deno() {
  deno_ok && return 1
  registrar "$1" FALHOU "Deno não encontrado (DENO=$DENO) — instale o Deno 2 ou informe DENO=/caminho/do/deno" "$2"
  return 0
}
falta_pg() {
  pg_ok && return 1
  registrar "$1" FALHOU "Postgres inacessível em PGHOST=$PGHOST PGPORT=$PGPORT PGUSER=$PGUSER" "$2"
  return 0
}
# roda um comando no próprio grupo de processos (servidores que ele abrir morrem junto, mesmo em timeout ou falha)
em_grupo() { # log comando…
  local log=$1 rc
  shift
  setsid "$@" >"$log" 2>&1 &
  GRUPO=$!
  wait "$GRUPO"
  rc=$?
  kill -TERM -- "-$GRUPO" 2>/dev/null
  sleep 0.3
  kill -KILL -- "-$GRUPO" 2>/dev/null
  GRUPO=""
  return "$rc"
}

titulo "DFP Campo — etapas do CI ($(date '+%d/%m/%Y %H:%M')) · $(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')@$(git rev-parse --short HEAD 2>/dev/null || echo '?')"
info "etapas: $PEDIDAS"
info "logs: $LOGS"

# ------------------------------------------------------------------------------------------------------------------- lint
etapa_lint() {
  titulo "lint: ESLint + Prettier (+ relatório Deno)"
  local t0 rc det st=ok e w
  t0=$(date +%s)
  falta lint "$t0" node npm && return
  if [ ! -x node_modules/.bin/eslint ] || [ ! -x node_modules/.bin/prettier ]; then
    info "instalando as ferramentas de desenvolvimento (npm ci)"
    npm ci --no-audit --no-fund >"$LOGS/npm-ci.log" 2>&1 || { registrar lint FALHOU "npm ci falhou (log: $LOGS/npm-ci.log)" "$t0"; return; }
  fi
  node_modules/.bin/eslint . >"$LOGS/eslint.log" 2>&1
  rc=$?
  e=$(grep -oE '\(([0-9]+) errors?' "$LOGS/eslint.log" | grep -oE '[0-9]+' | tail -1)
  w=$(grep -oE '([0-9]+) warnings?\)' "$LOGS/eslint.log" | grep -oE '[0-9]+' | tail -1)
  det="ESLint ${e:-0} erro(s), ${w:-0} aviso(s)"
  if [ "$rc" != 0 ]; then
    st=FALHOU
    grep -E '^\s+[0-9]+:[0-9]+\s+error|^/|Error|Oops' "$LOGS/eslint.log" | head -20 | sed 's/^/   /'
  fi
  info "$det (log: $LOGS/eslint.log)"
  node_modules/.bin/prettier --check . >"$LOGS/prettier.log" 2>&1
  rc=$?
  if [ "$rc" = 0 ]; then
    det="$det · Prettier ok"
  else
    st=FALHOU
    det="$det · Prettier: arquivos fora do padrão"
    grep -E '^\[(warn|error)\]' "$LOGS/prettier.log" | head -20 | sed 's/^/   /'
  fi
  info "Prettier: $(tail -1 "$LOGS/prettier.log")"
  # Deno: só RELATÓRIO nesta fase (não falha). A raiz não tem configuração de "fmt" (padrão do Deno: 80 colunas); o agente tem a dele.
  if deno_ok; then
    local l1 l2 f1 f2
    "$DENO" lint supabase/functions ferramentas 'tests/**/*.ts' >"$LOGS/deno-lint.log" 2>&1
    (cd agente && "$DENO" lint) >"$LOGS/deno-lint-agente.log" 2>&1
    "$DENO" fmt --check supabase/functions ferramentas 'tests/**/*.ts' >"$LOGS/deno-fmt.log" 2>&1
    (cd agente && "$DENO" fmt --check) >"$LOGS/deno-fmt-agente.log" 2>&1
    l1=$(grep -oE 'Found [0-9]+ problems?' "$LOGS/deno-lint.log" | grep -oE '[0-9]+' | tail -1)
    l2=$(grep -oE 'Found [0-9]+ problems?' "$LOGS/deno-lint-agente.log" | grep -oE '[0-9]+' | tail -1)
    f1=$(grep -E '^error: Found [0-9]+ not formatted' "$LOGS/deno-fmt.log" | sed -E 's#^error: Found ([0-9]+) not formatted files? in ([0-9]+).*#\1/\2#')
    f2=$(grep -E '^error: Found [0-9]+ not formatted' "$LOGS/deno-fmt-agente.log" | sed -E 's#^error: Found ([0-9]+) not formatted files? in ([0-9]+).*#\1/\2#')
    info "relatório Deno (não falha): deno lint ${l1:-0} problema(s) em supabase/functions+tests+ferramentas, ${l2:-0} no agente;" \
      "deno fmt --check: ${f1:-0} arquivo(s) fora do padrão (raiz), ${f2:-0} (agente)"
    det="$det · relatório Deno: lint ${l1:-0}+${l2:-0} problemas, fmt ${f1:-0}+${f2:-0} arquivos"
  else
    info "relatório Deno pulado: Deno não encontrado (DENO=$DENO)"
  fi
  registrar lint "$st" "$det" "$t0"
}

# ------------------------------------------------------------------------------------------------------------------- sql
etapa_sql() {
  titulo "sql: supabase/tests/rodar_testes.sh (banco descartável $DB)"
  local t0 rc n v
  t0=$(date +%s)
  falta sql "$t0" psql python3 && return
  falta_pg sql "$t0" && return
  v=$(psql -X -tAc 'show server_version' -d postgres 2>/dev/null)
  info "Postgres $v em $PGHOST:$PGPORT"
  case "$v" in 16.*) ;; *) info "aviso: a linha de base é com o Postgres 16 (aqui: $v)" ;; esac
  DFP_TEST_DB="$DB" bash supabase/tests/rodar_testes.sh >"$LOGS/sql.log" 2>&1
  rc=$?
  n=$(grep -c '✓' "$LOGS/sql.log")
  grep -E '^\s+! aviso' "$LOGS/sql.log" | sed 's/^ */   /'
  for x in "$DB" "${DB}_novo" "${DB}_v1"; do psql -X -q -d postgres -c "drop database if exists \"$x\"" >/dev/null 2>&1; done
  info "bancos descartáveis apagados: $DB, ${DB}_novo, ${DB}_v1"
  if [ "$rc" = 0 ]; then
    registrar sql ok "$n verificações, 0 falhas" "$t0"
  else
    tail -8 "$LOGS/sql.log" | sed 's/^/   /'
    registrar sql FALHOU "saída $rc depois de $n verificações ok (log: $LOGS/sql.log)" "$t0"
  fi
}

# ------------------------------------------------------------------------------------------------------------------- deno
etapa_deno() {
  titulo "deno: deno test tests/"
  local t0 rc fx res
  t0=$(date +%s)
  falta_deno deno "$t0" && return
  falta deno "$t0" python3 openssl pdftotext && return
  fx="${DFP_FIXTURES:-}"
  if [ -z "$fx" ]; then
    fx="$TMP/fixtures"
    python3 tests/assinatura/gerar_fixtures.py "$fx" >"$LOGS/fixtures.log" 2>&1 \
      || { registrar deno FALHOU "gerar_fixtures.py falhou: precisa de openssl e do pacote Python cryptography (log: $LOGS/fixtures.log)" "$t0"; return; }
    info "fixtures de assinatura (fictícias) geradas: $(find "$fx" -type f | wc -l) arquivos"
  else
    info "fixtures de assinatura: $fx"
  fi
  info "$("$DENO" --version | head -1)"
  # o setup-python do GitHub exporta LD_LIBRARY_PATH; o Deno 2 recusa criar subprocesso (pdftotext, openssl) com essa variável
  # sem --allow-run amplo ("NotCapable … LD_LIBRARY_PATH"). Os testes não precisam dela: roda sem (não amplia permissão nenhuma).
  DFP_FIXTURES="$fx" env -u LD_LIBRARY_PATH "$DENO" test --allow-env --allow-read --allow-net --allow-run=pdftotext,openssl --allow-write tests/ >"$LOGS/deno.log" 2>&1
  rc=$?
  res=$(grep -E '^(ok|FAILED) \|' "$LOGS/deno.log" | tail -1)
  if [ "$rc" = 0 ]; then
    registrar deno ok "${res:-sem resumo}" "$t0"
  else
    grep -E '^(error|FAILED|ERRORS)|=> ' "$LOGS/deno.log" | head -20 | sed 's/^/   /'
    registrar deno FALHOU "${res:-saída $rc} (log: $LOGS/deno.log)" "$t0"
  fi
}

# ------------------------------------------------------------------------------------------------------------------- importador
etapa_importador() {
  titulo "importador: node --test tests/importador/test-*.cjs"
  local t0 rc p f
  t0=$(date +%s)
  falta importador "$t0" node && return
  # 2.14.5: os arquivos de teste pelo nome — "node --test tests/importador/" rodava só o test-importador.cjs e deixava de fora o
  # test-planilha.cjs (o teste do modelo falhava na 2.14.3/2.14.4 sem ninguém ver)
  node --test tests/importador/test-*.cjs >"$LOGS/importador.log" 2>&1
  rc=$?
  p=$(grep -E '^# pass ' "$LOGS/importador.log" | grep -oE '[0-9]+' | tail -1)
  f=$(grep -E '^# fail ' "$LOGS/importador.log" | grep -oE '[0-9]+' | tail -1)
  if [ "$rc" = 0 ]; then
    registrar importador ok "${p:-?} passaram, ${f:-?} falharam" "$t0"
  else
    grep -E '^not ok|# fail' "$LOGS/importador.log" | head -10 | sed 's/^/   /'
    registrar importador FALHOU "${p:-?} passaram, ${f:-?} falharam (log: $LOGS/importador.log)" "$t0"
  fi
}

# ------------------------------------------------------------------------------------------------------------------- agente
etapa_agente() {
  titulo "agente: cd agente && deno task testar"
  local t0 rc res
  t0=$(date +%s)
  falta_deno agente "$t0" && return
  (cd agente && "$DENO" task testar) >"$LOGS/agente.log" 2>&1
  rc=$?
  res=$(grep -E '^(ok|FAILED) \|' "$LOGS/agente.log" | tail -1)
  if [ "$rc" = 0 ]; then
    registrar agente ok "${res:-sem resumo}" "$t0"
  else
    grep -E '^(error|FAILED|ERRORS)|=> ' "$LOGS/agente.log" | head -20 | sed 's/^/   /'
    registrar agente FALHOU "${res:-saída $rc} (log: $LOGS/agente.log)" "$t0"
  fi
}

# ------------------------------------------------------------------------------------------------------------------- novidades
etapa_novidades() {
  titulo "novidades: conferir-novidades.mjs + gerar-icones.mjs --conferir"
  local t0 rc1 rc2
  t0=$(date +%s)
  falta novidades "$t0" node && return
  node scripts/conferir-novidades.mjs >"$LOGS/novidades.log" 2>&1
  rc1=$?
  node scripts/gerar-icones.mjs --conferir >"$LOGS/icones.log" 2>&1
  rc2=$?
  info "$(tail -1 "$LOGS/novidades.log")"
  info "$(tail -1 "$LOGS/icones.log")"
  if [ "$rc1" = 0 ] && [ "$rc2" = 0 ]; then
    registrar novidades ok "$(tail -1 "$LOGS/novidades.log" | cut -c1-90) · ícones ok" "$t0"
  else
    cat "$LOGS/novidades.log" "$LOGS/icones.log" | tail -15 | sed 's/^/   /'
    registrar novidades FALHOU "conferir-novidades saída $rc1, gerar-icones --conferir saída $rc2" "$t0"
  fi
}

# ------------------------------------------------------------------------------------------------------------------- e2e
etapa_e2e() {
  titulo "e2e: $(echo "$E2E_SUITES" | wc -w) suítes de tela (Chrome sem interface)"
  local t0 s n rc tentativa total=0 ruins="" repetidas="" p portas ocupadas="" det
  t0=$(date +%s)
  falta e2e "$t0" python3 psql setsid timeout && return
  falta_pg e2e "$t0" && return
  python3 -c 'import playwright.sync_api' 2>/dev/null \
    || { registrar e2e FALHOU "Python sem Playwright (pip install playwright && python3 -m playwright install chromium)" "$t0"; return; }
  info "Chrome: ${DFP_CHROME:-Chromium do Playwright} · banco ${DFP_E2E_DB:-dfp_e2e} em $PGHOST:$PGPORT · PGTZ=$PGTZ · app ${DFP_E2E_APP:-app/}"
  for s in $E2E_SUITES; do
    [ -f "tests/e2e/$s.py" ] || { info "$s: arquivo tests/e2e/$s.py não existe"; ruins="$ruins $s"; continue; }
    # portas que a suíte abre (lidas do arquivo dela), conferidas antes de CADA tentativa: outro processo da máquina numa
    # delas faria a suíte esperar a página até esgotar o tempo — aqui ela nem começa e o motivo fica claro
    portas=$(python3 tests/e2e/portas_e2e.py "$s" 2>/dev/null || grep -oE '\b8[78][0-9]{2}\b' "tests/e2e/$s.py" | sort -u | tr '\n' ' ')
    portas="${portas:-$E2E_PORTAS_PADRAO }"
    tentativa=0
    while :; do
      ocupadas=""
      for p in $portas; do porta_ocupada "$p" && ocupadas="$ocupadas $p"; done
      if [ -n "$ocupadas" ]; then
        echo "porta(s) ocupada(s) por processo de fora desta rodada:$ocupadas — suíte não executada" >"$LOGS/e2e_$s.log"
        info "$s: NÃO executada — porta(s) ocupada(s) por outro processo:$ocupadas (a suíte usa $portas)"
        rc=98 n=0
        break
      fi
      em_grupo "$LOGS/e2e_$s.log" timeout --kill-after=15 "$E2E_TIMEOUT" python3 "tests/e2e/$s.py"
      rc=$?
      n=$(grep -c '✓' "$LOGS/e2e_$s.log")
      if [ "$rc" = 0 ] || [ "$tentativa" -ge "$E2E_REPETIR" ]; then break; fi
      tentativa=$((tentativa + 1))
      cp "$LOGS/e2e_$s.log" "$LOGS/e2e_$s.falha$tentativa.log"
      info "$s: falhou (saída $rc, $n ok) — repetindo (repetição $tentativa de $E2E_REPETIR; log da falha: e2e_$s.falha$tentativa.log)"
      # onde a tentativa parou fica no log do CI MESMO que a repetição passe (no GitHub o artefato só sobe quando o job falha)
      grep -E '^  File ".*tests/e2e/|^[A-Za-z_.]*(Error|Exception)\b|AssertionError|Error: ' "$LOGS/e2e_$s.log" | tail -6 | sed 's/^/      /'
    done
    if [ "$rc" = 0 ]; then
      total=$((total + n))
      [ "$tentativa" -gt 0 ] && repetidas="$repetidas $s"
      info "$s: ok, $n verificações$([ "$tentativa" -gt 0 ] && echo " (passou na repetição)") | $(tail -1 "$LOGS/e2e_$s.log" | cut -c1-110)"
    else
      ruins="$ruins $s"
      if [ "$rc" != 98 ]; then # 98 = portas ocupadas, já explicado acima
        if [ "$rc" = 124 ]; then info "$s: FALHOU por tempo (${E2E_TIMEOUT}s)"; else info "$s: FALHOU (saída $rc, $n ok)"; fi
        # onde parou: o passo da suíte (arquivo:linha), o erro e o começo do "Call log" do Playwright (a cauda do log só repete as tentativas)
        grep -E '^  File ".*tests/e2e/|^[A-Za-z_.]*(Error|Exception)\b|AssertionError|Error: ' "$LOGS/e2e_$s.log" | tail -8 | sed 's/^/      /'
        grep -m1 -A8 -E '^Call log:' "$LOGS/e2e_$s.log" | sed 's/^/      /'
        grep -vE '^\s+✓' "$LOGS/e2e_$s.log" | tail -4 | sed 's/^/      /'
      fi
    fi
  done
  det="$(echo "$E2E_SUITES" | wc -w) suítes, $total verificações"
  [ -n "$repetidas" ] && det="$det; repetidas (1ª tentativa falhou):$repetidas"
  if [ -z "$ruins" ]; then
    registrar e2e ok "$det" "$t0"
  else
    registrar e2e FALHOU "$det; falharam:$ruins (logs: $LOGS/e2e_<suíte>.log; capturas em build/capturas-*)" "$t0"
  fi
}

# ------------------------------------------------------------------------------------------------------------------- integração
etapa_integracao() {
  titulo "integracao: tests/integracao/rodar.sh (FORA do CI: precisa do cluster com a cópia do e-Cidade)"
  local t0 rc res passos
  t0=$(date +%s)
  falta_deno integracao "$t0" && return
  DENO="$DENO" DFP_INT_J_LOG="$LOGS/integracao-deno.log" bash tests/integracao/rodar.sh >"$LOGS/integracao.log" 2>&1
  rc=$?
  res=$(grep -E '^\s+deno test: ' "$LOGS/integracao.log" | tail -1 | sed -E 's/^\s+deno test: //')
  passos=$(grep -E '^\s+passos \(t\.step\)' "$LOGS/integracao.log" | tail -1 | sed -E 's/^\s+//; s/; tempo.*//')
  if [ "$rc" = 0 ]; then
    registrar integracao ok "${res:-sem resumo}${passos:+ · $passos}" "$t0"
  else
    grep -E 'ERRO|FAILED|falhar' "$LOGS/integracao.log" | head -10 | sed 's/^/   /'
    registrar integracao FALHOU "${res:-saída $rc} (log: $LOGS/integracao.log)" "$t0"
  fi
}

for e in $ORDEM; do quer "$e" && "etapa_$e"; done

# ------------------------------------------------------------------------------------------------------------------- resumo
DUR=$(($(date +%s) - INICIO))
{
  printf '\n== RESUMO (%s, %dmin%02ds)\n' "$(date '+%d/%m/%Y %H:%M')" $((DUR / 60)) $((DUR % 60))
  for i in "${!NOMES[@]}"; do printf '   %-11s %-7s %6s  %s\n' "${NOMES[$i]}" "${STATUS[$i]}" "${TEMPOS[$i]}" "${DETALHES[$i]}"; done
  if [ "$FALHAS" = 0 ]; then echo "== RESULTADO: todas as etapas passaram"; else echo "== RESULTADO: $FALHAS etapa(s) falharam"; fi
} | tee "$LOGS/resumo.txt"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "| Etapa | Resultado | Tempo | Detalhe |"
    echo "|---|---|---|---|"
    for i in "${!NOMES[@]}"; do echo "| ${NOMES[$i]} | ${STATUS[$i]} | ${TEMPOS[$i]} | ${DETALHES[$i]//|/\\|} |"; done
  } >>"$GITHUB_STEP_SUMMARY"
fi
[ "$FALHAS" = 0 ]
