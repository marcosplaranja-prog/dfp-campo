#!/bin/bash
# roda as medições de desempenho em série (um processo pesado por vez)
export PGHOST=/tmp PGPORT=5433 PGUSER=postgres
cd "$(dirname "$0")"
for parte in "carga" "login 0" "login 2000" "volume 6000" "emissao" "memoria"; do
  timeout 1500 python3 perf.py $parte > ../logs/perf_$(echo $parte | tr ' ' '_').log 2>&1
done
echo FIM > ../logs/perf_fim.txt
