#!/usr/bin/env bash
# =============================================================================
# rodar.sh - bateria do pacote dfp_integracao contra o e-Cidade REAL (dump
# oficial) nas duas variantes (2022 = dump; 2024 = dump + migrações oficiais).
#
#   agente/testes/ecidade/rodar.sh
#
# Variáveis:
#   PGHOST/PGPORT/PGUSER   cluster com o dump carregado (usuário que cria bancos;
#                          padrão: o cluster de teste local do e-Cidade)
#   ECIDADE_ORIGEM         banco modelo com o dump (padrão: ecidade; NUNCA é alterado)
#   DFP_EC_PREFIXO         prefixo das cópias descartáveis (padrão: dfp_ec_teste)
#   VARIANTES              "2022 2024" (padrão) | "2022" | "2024"
#   MANTER_BANCOS=1        não apaga as cópias no fim (depuração)
#
# Casos (SINTESE §8.2 + CRITICA §D): E01-E37, E26b, F12, desinstalação.
# Cada arquivo casos_*.sql roda em transação com ROLLBACK, exceto os que precisam
# de COMMIT (E03 concorrência, casos_10 sessão, casos_99 desinstalação), que
# rodam na cópia descartável. Saída: "ok - ..." por verificação; qualquer
# "FALHA" ou erro do psql reprova a variante.
# =============================================================================
set -uo pipefail

AQUI="$(cd "$(dirname "$0")" && pwd)"
SQLDIR="$(cd "$AQUI/../../sql" && pwd)"
export PGHOST="${PGHOST:-/var/lib/postgresql/ecidade_cgm/sock}"
export PGPORT="${PGPORT:-55433}"
export PGUSER="${PGUSER:-ecidade}"
export PGCLIENTENCODING=UTF8
PREFIXO="${DFP_EC_PREFIXO:-dfp_ec_teste}"
VARIANTES="${VARIANTES:-2022 2024}"
MANTER="${MANTER_BANCOS:-0}"
TMP="$(mktemp -d)"
FALHAS=0
declare -A OKS

# papéis do pacote são do CLUSTER (não do banco): os que já existiam antes da bateria (instalação de produção/homologação
# no mesmo cluster) nunca são tocados; os criados por ela saem no fim. Com duas variantes, o desinstalar.sql da primeira
# mantém dfp_integracao_dono (ainda tem privilégios na cópia da segunda) e o papel ficava órfão depois de apagadas as cópias.
PAPEIS_ANTES=" $(psql -X -At -d postgres -c "select string_agg(rolname, ' ') from pg_roles where rolname in ('dfp_agente', 'dfp_integracao_dono')" 2>/dev/null) "
limpar() {
  if [ "$MANTER" != "1" ]; then
    for v in $VARIANTES; do
      psql -X -q -d postgres -c "drop database if exists ${PREFIXO}_${v}" >/dev/null 2>&1 || true
    done
    for r in dfp_agente dfp_integracao_dono; do
      case "$PAPEIS_ANTES" in *" $r "*) continue ;; esac
      # só sai se não sobrou dependência em nenhum banco do cluster (o "drop role" falha sozinho nesse caso)
      psql -X -q -d postgres -c "drop role if exists $r" >/dev/null 2>&1 || echo "aviso: papel $r mantido (ainda tem objetos/privilégios no cluster)" >&2
    done
  fi
  rm -rf "$TMP"
}
trap limpar EXIT

# espaço em disco: cada cópia do dump ocupa ~1 GB
livre_kb=$(df -Pk / | awk 'NR==2 {print $4}')
if [ "${livre_kb:-0}" -lt 4000000 ]; then
  echo "ERRO: menos de 4 GB livres em /; abortando" >&2
  exit 2
fi

senha_ficticia() { python3 -I -c 'import secrets; print("teste-" + secrets.token_urlsafe(24))'; }

# roda um arquivo; conta "ok - "; reprova se o psql falhar ou houver "FALHA"
rodar_arquivo() {
  local db="$1" arq="$2" rotulo="$3"
  local out="$TMP/$(basename "$arq").$db.out"
  if timeout 900 psql -X -q -v ON_ERROR_STOP=1 -v sqldir="$SQLDIR" -d "$db" -f "$arq" >"$out" 2>&1 && ! grep -q "FALHA" "$out"; then
    local n; n=$(grep -c "^ok - " "$out")
    OKS[$rotulo]=$(( ${OKS[$rotulo]:-0} + n ))
    printf '  %-34s %4d ok\n' "$(basename "$arq")" "$n"
  else
    FALHAS=$((FALHAS + 1))
    printf '  %-34s FALHOU\n' "$(basename "$arq")"
    grep -v "^ok - " "$out" | grep -v "^\s*$" | head -20 | sed 's/^/      /'
  fi
}

# E03: duas sessões, mesma chave de idempotência, ao mesmo tempo
caso_e03() {
  local db="$1" rotulo="$2"
  local pre="select set_config('search_path', 'dfp_integracao_teste, ' || current_setting('search_path'), false) \\g /dev/null"
  printf '%s\nbegin;\nselect %s || (implantar(envelope(%s))::text);\nselect pg_sleep(3);\nselect %s || clock_timestamp();\ncommit;\n' \
    "$pre" "'A|'" "'doc_e03'" "'A_COMMIT|'" > "$TMP/e03a.sql"
  printf '%s\nselect %s || (implantar(envelope(%s))::text);\nselect %s || clock_timestamp();\n' \
    "$pre" "'B|'" "'doc_e03'" "'B_FIM|'" > "$TMP/e03b.sql"
  timeout 60 psql -X -At -v ON_ERROR_STOP=1 -d "$db" -f "$TMP/e03a.sql" > "$TMP/e03a.out" 2>&1 &
  local pa=$!
  sleep 1
  timeout 60 psql -X -At -v ON_ERROR_STOP=1 -d "$db" -f "$TMP/e03b.sql" > "$TMP/e03b.out" 2>&1
  wait "$pa"
  local ra rb ca fb
  ra=$(grep '^A|' "$TMP/e03a.out" | cut -d'|' -f2-)
  rb=$(grep '^B|' "$TMP/e03b.out" | cut -d'|' -f2-)
  ca=$(grep '^A_COMMIT|' "$TMP/e03a.out" | cut -d'|' -f2-)
  fb=$(grep '^B_FIM|' "$TMP/e03b.out" | cut -d'|' -f2-)
  cat > "$TMP/e03c.sql" <<'SQL'
\pset tuples_only on
\pset format unaligned
select case when (:'ra'::jsonb ->> 'ok') = 'true' and not (:'ra'::jsonb #>> '{dados,ja_existia}')::boolean
            then 'ok - E03 sessão A lança (segura o advisory lock até o commit)' else 'FALHA - E03 sessão A: ' || :'ra' end;
select case when (:'rb'::jsonb #>> '{dados,ja_existia}')::boolean
             and (:'rb'::jsonb #>> '{dados,numpre}') = (:'ra'::jsonb #>> '{dados,numpre}')
            then 'ok - E03 sessão B esperou o lock e devolveu o MESMO numpre com ja_existia=true' else 'FALHA - E03 sessão B: ' || :'rb' end;
select case when :'fb'::timestamptz >= :'ca'::timestamptz
            then 'ok - E03 sessão B só terminou depois do commit de A' else 'FALHA - E03 B terminou antes do commit de A' end;
select case when (select count(*) from diversos.diversos where strpos(dv05_obs, '[DFP:doc_e03]') > 0) = 1
             and (select count(*) from dfp_integracao.vinculo where documento_id = 'doc_e03') = 1
            then 'ok - E03 um único diverso e um único vínculo' else 'FALHA - E03 duplicidade' end;
SQL
  local out="$TMP/e03c.$db.out"
  if [ -n "$ra" ] && [ -n "$rb" ] && [ -n "$ca" ] && [ -n "$fb" ] \
     && psql -X -q -v ON_ERROR_STOP=1 -v ra="$ra" -v rb="$rb" -v ca="$ca" -v fb="$fb" -d "$db" -f "$TMP/e03c.sql" > "$out" 2>&1 \
     && ! grep -q "FALHA" "$out"; then
    local n; n=$(grep -c "^ok - " "$out")
    OKS[$rotulo]=$(( ${OKS[$rotulo]:-0} + n ))
    printf '  %-34s %4d ok\n' "E03 (concorrência)" "$n"
  else
    FALHAS=$((FALHAS + 1))
    printf '  %-34s FALHOU\n' "E03 (concorrência)"
    cat "$TMP/e03a.out" "$TMP/e03b.out" "$out" 2>/dev/null | head -20 | sed 's/^/      /'
  fi
}

echo "== preparando as cópias (${VARIANTES})"
D22="${PREFIXO}_2022"; D24=""
case " $VARIANTES " in *" 2024 "*) D24="${PREFIXO}_2024";; esac
if ! "$AQUI/preparar_banco.sh" "$D22" $D24 > "$TMP/preparar.out" 2>&1; then
  cat "$TMP/preparar.out" >&2
  exit 1
fi
sed 's/^/  /' "$TMP/preparar.out"

for v in $VARIANTES; do
  db="${PREFIXO}_${v}"
  echo "== variante ${v} (${db})"
  # instalação (2x: idempotente) e papéis (2x)
  ok_inst=1
  for i in 1 2; do
    if ! timeout 300 psql -X -q -v ON_ERROR_STOP=1 -d "$db" -f "$SQLDIR/dfp_integracao_ecidade.sql" > "$TMP/inst$i.out" 2>&1; then ok_inst=0; fi
    if ! timeout 120 psql -X -q -v ON_ERROR_STOP=1 -v senha_agente="$(senha_ficticia)" -d "$db" -f "$SQLDIR/papeis.sql" > "$TMP/pap$i.out" 2>&1; then ok_inst=0; fi
    # função de uma "versão anterior" do pacote: a reinstalação precisa removê-la
    [ "$i" = 1 ] && psql -X -q -d "$db" -c "create function dfp_integracao.fc_obsoleta_v0() returns int language sql as 'select 1'" >/dev/null 2>&1
  done
  obsoleta=$(psql -X -At -d "$db" -c "select to_regprocedure('dfp_integracao.fc_obsoleta_v0()') is null" 2>/dev/null)
  if [ "$ok_inst" = 1 ] && grep -q "instalado" "$TMP/inst2.out" && grep -q "pronto" "$TMP/pap2.out" && [ "$obsoleta" = "t" ]; then
    OKS[$v]=$(( ${OKS[$v]:-0} + 3 ))
    printf '  %-34s %4d ok\n' "instalação + papéis (2x), obsoletas" 3
  else
    FALHAS=$((FALHAS + 1)); echo "  instalação FALHOU"; cat "$TMP"/inst*.out "$TMP"/pap*.out | head -20 | sed 's/^/      /'
    continue
  fi
  # a senha não aparece na saída do psql
  if grep -q "teste-" "$TMP"/pap*.out; then FALHAS=$((FALHAS + 1)); echo "  FALHA - senha do agente exposta na saída"; fi
  for f in seed_homologacao.sql simulacoes.sql; do
    if ! timeout 300 psql -X -q -v ON_ERROR_STOP=1 -d "$db" -f "$AQUI/$f" > "$TMP/$f.out" 2>&1; then
      FALHAS=$((FALHAS + 1)); echo "  $f FALHOU"; head -20 "$TMP/$f.out" | sed 's/^/      /'; continue 2
    fi
  done
  for f in "$AQUI"/casos_0[1-9]_*.sql; do
    rodar_arquivo "$db" "$f" "$v"
  done
  caso_e03 "$db" "$v"
  rodar_arquivo "$db" "$AQUI/casos_10_sessao.sql" "$v"
  rodar_arquivo "$db" "$AQUI/casos_11_desempenho.sql" "$v"
  rodar_arquivo "$db" "$AQUI/casos_99_desinstalar.sql" "$v"
done

echo "== resumo"
for v in $VARIANTES; do
  printf '  variante %s: %d verificações ok\n' "$v" "${OKS[$v]:-0}"
done
if [ "$FALHAS" -gt 0 ]; then
  echo "  REPROVADO: $FALHAS arquivo(s) com falha"
  exit 1
fi
echo "  APROVADO (as cópias $( [ "$MANTER" = 1 ] && echo 'foram mantidas' || echo 'serão apagadas'))"
