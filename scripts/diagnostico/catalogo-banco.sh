#!/usr/bin/env bash
# =====================================================================
# Gera docs/diagnostico/BANCO-CATALOGO.md (anexo do docs/DIAGNOSTICO.md) a partir de um banco montado DO ZERO.
# PostgreSQL LOCAL de teste (15+). NUNCA no projeto Supabase real: o script cria um banco, papéis de teste e o apaga no fim.
#
#   PGHOST=/tmp PGPORT=5433 PGUSER=postgres bash scripts/diagnostico/catalogo-banco.sh [saída.md]
#
# Variáveis:
#   DFP_DIAG_DB=<nome>     banco temporário (padrão: dfp_diag_catalogo) — criado do zero e APAGADO no fim
#   DFP_DIAG_MANTER=1      não apaga o banco temporário (para consultas à mão)
#   DFP_DIAG_USAR=<banco>  usa um banco JÁ montado (ex.: <DFP_TEST_DB>_novo deixado pelo supabase/tests/rodar_testes.sh)
#                          e não o apaga
# Montagem (igual ao cenário A de supabase/tests/rodar_testes.sh, uma vez): esboço do Supabase de teste
# (supabase/tests/00_stub_supabase.sql: papéis anon/authenticated/service_role e privilégios padrão do Supabase, o pior
# caso) + todas as migrações em ordem + supabase/municipios/niteroi-rj.sql + base jurídica do pacote do município.
# O catálogo é só leitura (supabase/... nada é alterado). Datas e o commit vão no cabeçalho para comparar versões.
# =====================================================================
set -euo pipefail
RAIZ="$(cd "$(dirname "$0")/../.." && pwd)"
SAIDA="${1:-$RAIZ/docs/diagnostico/BANCO-CATALOGO.md}"
export PGTZ="${PGTZ:-America/Sao_Paulo}"
export PGOPTIONS="${PGOPTIONS:-} -c client_min_messages=warning"   # sem NOTICE do "drop database if exists"
DB="${DFP_DIAG_USAR:-${DFP_DIAG_DB:-dfp_diag_catalogo}}"
TMP="$(mktemp -d)"
limpar() {
  rm -rf "$TMP"
  if [[ -z "${DFP_DIAG_USAR:-}" && "${DFP_DIAG_MANTER:-0}" != "1" ]]; then
    psql -q -X -d postgres -c "drop database if exists $DB;" >/dev/null 2>&1 || true
  fi
}
trap limpar EXIT

rodar() { psql -q -X -v ON_ERROR_STOP=1 -d "$DB" "$@" >/dev/null 2>"$TMP/erro" || { grep -E 'ERROR|FALHOU' "$TMP/erro" | head -5; exit 1; }; }

MIGRACOES=()
while IFS= read -r m; do MIGRACOES+=("$m"); done < <(ls "$RAIZ"/supabase/migrations/*.sql | sort)

if [[ -z "${DFP_DIAG_USAR:-}" ]]; then
  echo "== montando $DB do zero (${#MIGRACOES[@]} migrações)"
  psql -q -X -d postgres -c "drop database if exists $DB;" -c "create database $DB;" >/dev/null
  rodar -f "$RAIZ/supabase/tests/00_stub_supabase.sql"
  args=(); for m in "${MIGRACOES[@]}"; do args+=(-f "$m"); done
  rodar "${args[@]}" -f "$RAIZ/supabase/municipios/niteroi-rj.sql"
  python3 "$RAIZ/scripts/importar-base-juridica.py" --municipio niteroi-rj --saida "$TMP/leis.sql" >/dev/null
  rodar -f "$TMP/leis.sql"
else
  echo "== usando o banco já montado $DB"
fi

# RPCs citadas pelo app (index.html + integracoes.js) e pelo servidor (Edge Functions + agente)
RPCS_APP="$(grep -ohE "rpc\(['\"][a-z_0-9]+" "$RAIZ/app/index.html" "$RAIZ/app/integracoes.js" | sed -E "s/rpc\(['\"]//" | sort -u | paste -sd, -)"
RPCS_SRV="$(grep -rhoE "['\"][a-z][a-z_0-9]+['\"]" "$RAIZ/supabase/functions" "$RAIZ/agente/src" --include=*.ts | tr -d "'\"" | sort -u | paste -sd, -)"

COMMIT="$(git -C "$RAIZ" rev-parse --short HEAD 2>/dev/null || echo 'sem git')"
SUJO="$(git -C "$RAIZ" status --porcelain -- supabase 2>/dev/null | wc -l | tr -d ' ')"
PGVER="$(psql -X -tA -d "$DB" -c 'show server_version')"

mkdir -p "$(dirname "$SAIDA")"
{
  echo "# Anexo do diagnóstico — catálogo do banco (gerado)"
  echo
  echo "> **Arquivo gerado** por \`scripts/diagnostico/catalogo-banco.sh\` (consultas em \`scripts/diagnostico/catalogo-banco.sql\`). Não edite à mão: rode de novo."
  echo "> Gerado em $(date '+%d/%m/%Y %H:%M') · commit \`$COMMIT\`$( [[ "$SUJO" != "0" ]] && echo " (+$SUJO arquivo(s) de \`supabase/\` alterado(s) fora do commit)") · PostgreSQL $PGVER local."
  echo ">"
  echo "> **Banco montado do zero:** esboço do Supabase de teste (\`supabase/tests/00_stub_supabase.sql\`, com os privilégios padrão do Supabase em \`public\` — o pior caso) + as ${#MIGRACOES[@]} migrações abaixo, em ordem + \`supabase/municipios/niteroi-rj.sql\` + base jurídica do pacote do município (\`scripts/importar-base-juridica.py\`). Sem dados de pessoas."
  echo "> Limites: \`auth\` e \`storage\` são o esboço de teste (o Supabase real tem mais tabelas e funções nesses esquemas); \`pg_cron\`, \`pg_net\` e Vault não existem no banco local (os agendamentos ficam em \`supabase/sql/\` e \`supabase/nuvem/\`)."
  echo
  echo "<details><summary>Migrações aplicadas (${#MIGRACOES[@]})</summary>"
  echo
  for m in "${MIGRACOES[@]}"; do echo "- \`supabase/migrations/$(basename "$m")\` ($(wc -l < "$m") linhas)"; done
  echo
  echo "</details>"
  echo
  psql -X -q -v ON_ERROR_STOP=1 -v rpcs_app="$RPCS_APP" -v rpcs_srv="$RPCS_SRV" -d "$DB" -f "$RAIZ/scripts/diagnostico/catalogo-banco.sql"
} > "$SAIDA"
echo "ok: $SAIDA ($(wc -l < "$SAIDA") linhas)"
