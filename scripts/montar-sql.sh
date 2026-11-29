#!/usr/bin/env bash
# Gera um ÚNICO arquivo .sql para colar no SQL Editor do Supabase (quando não há psql).
#   bash scripts/montar-sql.sh instalar <municipio>   → build/instalar_<municipio>.sql   (banco novo)
#   bash scripts/montar-sql.sh legado   <municipio>   → build/migrar_v1_<municipio>.sql  (banco da v1)
#   bash scripts/montar-sql.sh demo                   → build/demo.sql                   (protótipo, dados fictícios)
#   bash scripts/montar-sql.sh demo-nuvem             → build/3-instalar-v2.1-demo.sql   (demo na nuvem, senhas aleatórias)
set -euo pipefail
cd "$(dirname "$0")/.."
modo="${1:-}"; mun="${2:-}"
mkdir -p build
base_files=(supabase/migrations/*.sql)   # todas as migrações, em ordem de data
case "$modo" in
  instalar|legado)
    [[ -n "$mun" && -f "supabase/municipios/$mun.sql" ]] || { echo "município inválido: '$mun' (veja supabase/municipios/)"; exit 1; }
    if [[ $modo == legado ]]; then out="build/migrar_v1_$mun.sql"; else out="build/instalar_$mun.sql"; fi
    {
      echo "-- Gerado por scripts/montar-sql.sh em $(date -u +%FT%TZ). Não edite: edite os arquivos de origem."
      [[ $modo == legado ]] && echo "select set_config('dfp.tenant_legado', '$mun', false);"
      for m in "${base_files[@]}"; do cat "$m"; echo; done; echo; cat "supabase/municipios/$mun.sql"
    } > "$out" ;;
  demo)
    out=build/demo.sql
    { echo "-- Gerado por scripts/montar-sql.sh — SOMENTE para projeto de demonstração."; for m in "${base_files[@]}"; do cat "$m"; echo; done; echo; cat supabase/seed.sql; } > "$out" ;;
  demo-nuvem)
    out=build/3-instalar-v2.1-demo.sql
    { echo "-- 3) INSTALA A v2.1 + MUNICÍPIO DE DEMONSTRAÇÃO e troca as senhas por aleatórias. Gerado por scripts/montar-sql.sh."
      echo "--    O resultado mostrado no fim = os logins e as senhas novas (aparecem só aqui; guarde em local seguro)."
      for m in "${base_files[@]}"; do cat "$m"; echo; done; echo; cat supabase/seed.sql; echo; cat supabase/nuvem/senhas-aleatorias-demo.sql; } > "$out" ;;
  *) sed -n '2,7p' "$0"; exit 1 ;;
esac
echo "ok: $out"
