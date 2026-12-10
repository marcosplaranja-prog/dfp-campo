#!/bin/bash
# depois das medições de desempenho: refaz a carga (cache HTTP corrigido), teto de 5.000 e axe detalhado (um por vez)
export PGHOST=/tmp PGPORT=5433 PGUSER=postgres
cd "$(dirname "$0")"
until [ -f ../logs/perf_fim.txt ]; do sleep 5; done
timeout 900 python3 perf.py carga > ../logs/perf_carga2.log 2>&1
timeout 900 python3 teto5000.py > ../logs/teto5000.log 2>&1
timeout 900 python3 axe_detalhe.py > ../logs/axe_detalhe.log 2>&1
echo FIM > ../logs/resto_fim.txt
