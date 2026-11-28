#!/usr/bin/env bash
# Roda a migração v2 sobre um banco v1 legado e executa a bateria de testes de segurança.
# Requer PostgreSQL 15+ local. Uso: PGHOST=/tmp PGPORT=5433 PGUSER=postgres ./rodar_testes.sh
set -euo pipefail
cd "$(dirname "$0")"
DB="${DFP_TEST_DB:-dfp_teste}"
psql -q -d postgres -c "drop database if exists ${DB};" -c "create database ${DB};" >/dev/null
run() { psql -q -v ON_ERROR_STOP=1 -d "$DB" -f "$1" 2>&1 | grep -E 'ERROR|FALHOU|ok|PASSARAM|WARNING' || true; }
echo "== 1/4 Ambiente Supabase simulado + esquema v1 legado"
psql -q -v ON_ERROR_STOP=1 -d "$DB" -f 00_stub_supabase.sql -f 01_schema_v1_legado.sql >/dev/null 2>&1
echo "== 2/4 Migração v2"
psql -q -v ON_ERROR_STOP=1 -d "$DB" -f ../migrations/20261128000100_dfp_v2_seguranca.sql >/dev/null 2>&1
echo "== 3/4 Migração v2 novamente (idempotência)"
psql -q -v ON_ERROR_STOP=1 -d "$DB" -f ../migrations/20261128000100_dfp_v2_seguranca.sql >/dev/null 2>&1
echo "== 4/4 Testes de segurança"
out=$(psql -q -v ON_ERROR_STOP=1 -d "$DB" -f 02_testes_seguranca.sql 2>&1) || { echo "$out" | grep -E 'ERROR|FALHOU' ; exit 1; }
echo "$out" | grep -E 'NOTICE:  ok' | sed -E 's/^.*NOTICE:  /  ✓ /'
echo "$out" | grep -q 'TODOS OS TESTES DE SEGURANÇA PASSARAM' && echo "== RESULTADO: todos os testes passaram"
