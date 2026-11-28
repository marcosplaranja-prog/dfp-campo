#!/usr/bin/env bash
# Cadastra o 1º administrador do município (depois, os demais servidores são cadastrados pelo próprio app).
#   bash deploy/primeiro-admin.sh "NOME COMPLETO" email@prefeitura.gov.br MATRICULA ["Coordenação"]
# A pessoa então abre o app → "Primeiro acesso" → recebe o código no e-mail → define a senha.
set -euo pipefail
AQUI="$(cd "$(dirname "$0")" && pwd)"
[ $# -ge 3 ] || { sed -n 2,4p "$0"; exit 1; }
NOME="$1"; EMAIL="$(printf '%s' "$2" | tr 'A-Z' 'a-z')"; MAT="$3"; COORD="${4:-Direção Geral}"
cd "$AQUI/supabase"
MUN="$(grep -E '^DFP_MUNICIPIO=' .env | cut -d= -f2-)"
docker compose exec -T db psql -v ON_ERROR_STOP=1 -q -U postgres -d postgres \
  -v nome="$NOME" -v email="$EMAIL" -v mat="$MAT" -v coord="$COORD" -v mun="$MUN" <<'SQL'
insert into public.dfp_coordenacoes (tenant_id, nome) values (:'mun', :'coord') on conflict do nothing;
insert into public.dfp_servidores (id, tenant_id, nome, matricula, coord, role, email)
values ('u_' || substr(md5(:'email'), 1, 12), :'mun', upper(:'nome'), :'mat', :'coord', 'admin', :'email')
on conflict (id) do update set role = 'admin', ativo = true, updated_at = now();
select 'ok: administrador ' || upper(:'nome') || ' <' || :'email' || '> cadastrado no município ' || :'mun' as resultado;
SQL
