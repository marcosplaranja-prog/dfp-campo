#!/usr/bin/env bash
# Bateria de testes do banco (PostgreSQL 15+ LOCAL — nunca no projeto real: cria papéis e esquemas de teste).
#   PGHOST=localhost PGPORT=5432 PGUSER=postgres supabase/tests/rodar_testes.sh
# Cenários:
#   A) instalação nova (prefeitura qualquer): esquema-base + município, duas vezes (idempotência)
#   B) banco v1 SEM informar o município → precisa recusar com mensagem clara
#   C) banco v1 de Niterói migrado (legado/migrar_v1.sql), duas vezes → 02 (segurança) e 03 (v2.1: multi-município etc.)
set -euo pipefail
cd "$(dirname "$0")"
DB="${DFP_TEST_DB:-dfp_teste}"
BASE=../migrations/20261128000100_dfp_base.sql
MON=../migrations/20261129000100_dfp_monitor_leis.sql
ASS=../migrations/20261130000100_dfp_assinaturas_email.sql
novo_banco() { psql -q -d postgres -c "drop database if exists $1;" -c "create database $1;" >/dev/null; }
rodar() { psql -q -v ON_ERROR_STOP=1 -d "$@" >/dev/null 2>"$DFP_ERR" || { cat "$DFP_ERR" | grep -E 'ERROR|FALHOU' | head -5; exit 1; }; }
DFP_ERR=$(mktemp); trap 'rm -f "$DFP_ERR"' EXIT

echo "== A) Instalação nova: esquema-base + município (2x)"
novo_banco "${DB}_novo"
rodar "${DB}_novo" -f 00_stub_supabase.sql
for i in 1 2; do rodar "${DB}_novo" -f "$BASE" -f "$MON" -f "$ASS" -f ../municipios/niteroi-rj.sql; done
n=$(psql -tA -d "${DB}_novo" -c "select count(*) from public.dfp_tenants")
[[ "$n" == "1" ]] && echo "  ✓ ok: banco novo sem dados herdados; 1 município cadastrado pelo arquivo do município" || { echo "FALHOU: $n municípios"; exit 1; }

echo "== B) Banco v1 sem informar o município"
novo_banco "${DB}_v1"
rodar "${DB}_v1" -f 00_stub_supabase.sql -f 01_schema_v1_legado.sql
if psql -q -v ON_ERROR_STOP=1 -d "${DB}_v1" -f "$BASE" >/dev/null 2>"$DFP_ERR"; then echo "FALHOU: migrou v1 sem município"; exit 1; fi
grep -q 'legado/migrar_v1.sql' "$DFP_ERR" && echo "  ✓ ok: recusado, com instrução para usar legado/migrar_v1.sql (nada foi gravado)"

echo "== C) Banco v1 de Niterói: legado/migrar_v1.sql (2x)"
novo_banco "$DB"
rodar "$DB" -f 00_stub_supabase.sql -f 01_schema_v1_legado.sql
for i in 1 2; do rodar "$DB" -v municipio=niteroi-rj -f ../legado/migrar_v1.sql; done
echo "== Testes de segurança (02), da v2.1 (03) e do monitoramento de leis (04)"
for f in 02_testes_seguranca.sql 03_testes_v2_1.sql 04_testes_monitor_leis.sql 05_testes_assinatura_email.sql; do
  out=$(psql -q -v ON_ERROR_STOP=1 -d "$DB" -f "$f" 2>&1) || { echo "$out" | grep -E 'ERROR|FALHOU' | head -5; exit 1; }
  echo "$out" | grep -E 'NOTICE:  ok' | sed -E 's/^.*NOTICE:  /  ✓ /'
done
echo "== RESULTADO: todos os testes passaram"
