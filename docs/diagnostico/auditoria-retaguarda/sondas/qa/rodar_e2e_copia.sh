#!/usr/bin/env bash
# Roda as suítes e2e na CÓPIA do repositório (portas 8871-8874, banco dfp_f0_qa_e2e), registrando as chamadas por suíte.
# Uso: rodar_e2e_copia.sh <rotulo> [suites...]
F=/tmp/claude-0/-home-user/7dd4fe6b-aed5-5d96-ac70-e25a9d849518/scratchpad/fase0/auditoria-retaguarda
cd $F/qa/repo
export PGHOST=/tmp PGPORT=5433 PGUSER=postgres DFP_CHROME=/opt/pw-browsers/chromium PGTZ=America/Sao_Paulo
ROT=$1; shift
SUITES=${*:-"run_e2e run_entrega_ciencia run_documentos run_consulta_campo run_fase3 run_fase4 run_fase5 run_fase6 run_importacao run_integracoes run_menu_usuario run_novidades run_sw"}
mkdir -p $F/qa/logs/$ROT $F/qa/cov/$ROT
for t in $SUITES; do
  ini=$(date +%s)
  DFP_QA_CHAMADAS=$F/qa/cov/$ROT/$t.jsonl timeout 900 python3 tests/e2e/$t.py > $F/qa/logs/$ROT/$t.log 2>&1
  st=$?
  fim=$(date +%s)
  echo "$t: exit=$st ok=$(grep -c '✓' $F/qa/logs/$ROT/$t.log) tempo=$((fim-ini))s | $(tail -1 $F/qa/logs/$ROT/$t.log | cut -c1-140)"
done
