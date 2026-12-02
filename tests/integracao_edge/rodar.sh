#!/usr/bin/env bash
# Testes das Edge Functions da integração 2.14 (contrato v2): unidade + integração com o BANCO REAL e HTTP local.
#   1) gere o banco-modelo com a suíte SQL:   DFP_TEST_DB=dfp_teste bash supabase/tests/rodar_testes.sh
#   2) rode:                                  DFP_INT_EDGE_MODELO=dfp_teste bash tests/integracao_edge/rodar.sh
# Cria um clone descartável do modelo (DFP_INT_EDGE_DB, padrão <modelo>_edge), aplica cenario.sql, gera um certificado
# autoassinado para o receptor HTTPS dos webhooks e sobe as funções nas portas 8801-8806 (127.0.0.1).
# Variáveis: PGHOST/PGPORT/PGUSER (cluster local de teste), DENO (binário), DFP_INT_EDGE_MANTER=sim (não apaga o clone).
set -euo pipefail
AQUI=$(cd "$(dirname "$0")" && pwd); RAIZ=$(cd "$AQUI/../.." && pwd)
MODELO=${DFP_INT_EDGE_MODELO:-dfp_teste}
BANCO=${DFP_INT_EDGE_DB:-${MODELO}_edge}
DENO=${DENO:-deno}
export PGTZ=${PGTZ:-America/Sao_Paulo}
TMP=$(mktemp -d)
limpar() { rm -rf "$TMP"; [ "${DFP_INT_EDGE_MANTER:-nao}" = "sim" ] || psql -q -d postgres -c "drop database if exists $BANCO" >/dev/null 2>&1 || true; }
trap limpar EXIT
psql -q -d postgres -c "drop database if exists $BANCO" -c "create database $BANCO template $MODELO" >/dev/null
psql -X -q -v ON_ERROR_STOP=1 -d "$BANCO" -f "$AQUI/cenario.sql" >/dev/null
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$TMP/chave.pem" -out "$TMP/cert.pem" -days 1 -subj "/CN=127.0.0.1" \
  -addext "subjectAltName=IP:127.0.0.1" >/dev/null 2>&1
cd "$RAIZ"
DFP_INT_EDGE_DB="$BANCO" DFP_INT_EDGE_CERT="$TMP/cert.pem" DFP_INT_EDGE_KEY="$TMP/chave.pem" NO_COLOR=1 \
  "$DENO" test --unsafely-ignore-certificate-errors=127.0.0.1 --allow-env --allow-read --allow-net --allow-run=psql,openssl,pdftotext --allow-write \
  tests/integracao_edge/
