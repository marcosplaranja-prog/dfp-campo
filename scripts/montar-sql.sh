#!/usr/bin/env bash
# Gera um ÚNICO arquivo .sql para colar no SQL Editor do Supabase (quando não há psql).
#   bash scripts/montar-sql.sh instalar <municipio>   → build/instalar_<municipio>.sql   (banco novo)
#   bash scripts/montar-sql.sh legado   <municipio>   → build/migrar_v1_<municipio>.sql  (banco da v1)
#   bash scripts/montar-sql.sh demo                   → build/demo.sql                   (protótipo, dados fictícios)
set -euo pipefail
cd "$(dirname "$0")/.."
modo="${1:-}"; mun="${2:-}"
mkdir -p build
base=supabase/migrations/20261128000100_dfp_base.sql
case "$modo" in
  instalar|legado)
    [[ -n "$mun" && -f "supabase/municipios/$mun.sql" ]] || { echo "município inválido: '$mun' (veja supabase/municipios/)"; exit 1; }
    if [[ $modo == legado ]]; then out="build/migrar_v1_$mun.sql"; else out="build/instalar_$mun.sql"; fi
    {
      echo "-- Gerado por scripts/montar-sql.sh em $(date -u +%FT%TZ). Não edite: edite os arquivos de origem."
      [[ $modo == legado ]] && echo "select set_config('dfp.tenant_legado', '$mun', false);"
      cat "$base"; echo; cat "supabase/municipios/$mun.sql"
    } > "$out" ;;
  demo)
    out=build/demo.sql
    { echo "-- Gerado por scripts/montar-sql.sh — SOMENTE para projeto de demonstração."; cat "$base"; echo; cat supabase/seed.sql; } > "$out" ;;
  *) sed -n '2,6p' "$0"; exit 1 ;;
esac
echo "ok: $out"
