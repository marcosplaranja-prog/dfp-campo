#!/usr/bin/env bash
# Ponta a ponta do modo DIRETO com o banco real (migrações A+B+C), a Edge Function sei-direto e o simulador do SEI.
# Base: banco gerado por  DFP_TEST_DB=<base> bash supabase/tests/rodar_testes.sh  (padrão dfp_int_g). O teste usa um
# clone descartável (<base>_sei), apagado no fim.
#   PGHOST=/tmp PGPORT=5433 PGUSER=postgres DENO=<deno> bash tests/sei/rodar_integracao_banco.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
BASE="${DFP_SEI_TEST_BASE:-dfp_int_g}"
DB="${BASE}_sei"
DENO="${DENO:-deno}"
psql -q -d postgres -c "drop database if exists $DB" -c "create database $DB template $BASE" >/dev/null
trap 'psql -q -d postgres -c "drop database if exists $DB" >/dev/null 2>&1 || true' EXIT
DFP_SEI_TEST_DB="$DB" NO_COLOR=1 "$DENO" test --allow-env --allow-read --allow-net --allow-run=psql tests/sei/integracao_banco_test.ts
