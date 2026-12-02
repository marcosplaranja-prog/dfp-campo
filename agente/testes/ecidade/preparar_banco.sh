#!/usr/bin/env bash
# =============================================================================
# preparar_banco.sh - monta as duas variantes de teste do e-Cidade a partir do
# banco carregado com o dump oficial (ecidade/docker/ecidade_base.sql.gz).
#
#   variante 2022: cópia fiel do dump (migrações até 2022_12_29), com as mesmas
#                  configurações de banco do original (standard_conforming_strings
#                  = off, search_path dos módulos etc.).
#   variante 2024: a anterior + o SQL do up() das migrações oficiais posteriores
#                  que alteram objetos usados pelo pacote (migracoes_2024/*.sql,
#                  gerados por extrair_migracoes.py - DDL copiado das fontes, sem
#                  inventar). Traz dv05_login/dv05_depto, k03_tipoinscricao,
#                  caixa.vinculoreceitaprocedencia e as PLs novas de arrecad,
#                  fc_calcula, cgmendereco e fc_issbase_numcgm_alt.
#
# O banco de ORIGEM nunca é alterado: só é lido como modelo (CREATE DATABASE
# ... TEMPLATE). O aceite final do pacote continua sendo a homologação numa
# cópia do banco de produção do município (CRITICA E10; DECISOES D3).
#
# Uso:
#   preparar_banco.sh <destino_2022> [destino_2024]
# Variáveis:
#   PGHOST/PGPORT/PGUSER   cluster de teste (o usuário precisa criar bancos)
#   ECIDADE_ORIGEM         banco modelo (padrão: ecidade)
# =============================================================================
set -euo pipefail

DEST22="${1:?informe o nome do banco de destino da variante 2022}"
DEST24="${2:-}"
ORIGEM="${ECIDADE_ORIGEM:-ecidade}"
AQUI="$(cd "$(dirname "$0")" && pwd)"
export PGCLIENTENCODING=UTF8

for d in "$DEST22" "$DEST24"; do
  [ -z "$d" ] && continue
  if [ "$d" = "$ORIGEM" ] || [ "$d" = "ecidade" ] || [ "$d" = "postgres" ] || [ "$d" = "template1" ]; then
    echo "ERRO: destino '$d' não permitido (o original nunca é alterado)" >&2
    exit 2
  fi
  case "$d" in *[!a-z0-9_]*) echo "ERRO: nome de banco inválido: $d" >&2; exit 2;; esac
done

ERRTMP="$(mktemp)"
trap 'rm -f "$ERRTMP"' EXIT

psql_adm() { psql -X -q -v ON_ERROR_STOP=1 -d postgres "$@"; }

# Cria <destino> como cópia de <modelo>. CREATE DATABASE ... TEMPLATE exige que
# ninguém esteja conectado ao modelo: tenta de novo por até ~2 minutos.
copiar_banco() {
  local modelo="$1" destino="$2" t
  psql_adm -c "drop database if exists ${destino}"
  for t in $(seq 1 24); do
    if psql_adm -c "create database ${destino} template ${modelo}" 2>"$ERRTMP"; then
      return 0
    fi
    if grep -q "being accessed by other users" "$ERRTMP"; then
      sleep 5
      continue
    fi
    cat "$ERRTMP" >&2
    return 1
  done
  echo "ERRO: o banco modelo ${modelo} ficou ocupado por outras sessões" >&2
  return 1
}

# CREATE DATABASE ... TEMPLATE não copia o ALTER DATABASE ... SET do modelo
# (pg_db_role_setting). Reaplica as mesmas configurações no destino.
copiar_configuracoes() {
  local modelo="$1" destino="$2"
  psql -X -At -d postgres -v ON_ERROR_STOP=1 -v modelo="$modelo" -v destino="$destino" <<'SQL' | psql_adm
select case when split_part(c, '=', 1) = 'search_path'
            then format('alter database %I set search_path = %s;', :'destino', substr(c, strpos(c, '=') + 1))
            else format('alter database %I set %s = %L;', :'destino', split_part(c, '=', 1), substr(c, strpos(c, '=') + 1))
       end
  from pg_db_role_setting s
  join pg_database d on d.oid = s.setdatabase
 cross join unnest(s.setconfig) c
 where d.datname = :'modelo' and s.setrole = 0;
SQL
  # o e-Cidade de produção roda assim (CRITICA §A, cgm.md §2.6)
  psql_adm -c "alter database ${destino} set standard_conforming_strings = off" \
           -c "alter database ${destino} set escape_string_warning = off"
}

echo "== variante 2022: ${DEST22} (modelo ${ORIGEM})"
copiar_banco "$ORIGEM" "$DEST22"
copiar_configuracoes "$ORIGEM" "$DEST22"
psql -X -At -d "$DEST22" -c "select 'ultima migração: ' || max(migration) from public.migrations"

if [ -n "$DEST24" ]; then
  echo "== variante 2024: ${DEST24} (modelo ${DEST22} + migracoes_2024)"
  copiar_banco "$DEST22" "$DEST24"
  copiar_configuracoes "$ORIGEM" "$DEST24"
  for f in "$AQUI"/migracoes_2024/*.sql; do
    # Cada migração numa transação, como o artisan faz em PostgreSQL. Linhas do
    # DICIONÁRIO DE DADOS (db_sys*, db_itensmenu, db_menu: metadados de tela)
    # que citam códigos ausentes do dump são puladas (savepoint por comando);
    # qualquer outro erro (estrutura, função, gatilho) aborta a preparação.
    rc=0
    psql -X -q -v ON_ERROR_STOP=0 -v ON_ERROR_ROLLBACK=on -v ECHO=errors \
         -d "$DEST24" --single-transaction -f "$f" >/dev/null 2>"$ERRTMP" || rc=$?
    if [ "$rc" != 0 ] || grep -q "FATAL:" "$ERRTMP"; then
      echo "ERRO ao aplicar $(basename "$f") (psql saiu com $rc):" >&2
      cat "$ERRTMP" >&2
      exit 1
    fi
    if grep -q "ERROR:" "$ERRTMP"; then
      # com ECHO=errors o psql imprime o comando que falhou logo após o erro
      if python3 -I - "$ERRTMP" <<'PY'
import re, sys
txt = open(sys.argv[1], encoding="utf-8", errors="replace").read()
erros = len(re.findall(r"(?m)^psql:[^\n]*ERROR:", txt))
cmds = re.findall(r"(?m)^psql:[^\n]*STATEMENT:\s+(.*)$", txt)
dic = re.compile(r"^(insert\s+into|delete\s+from|update)\s+(configuracoes\.)?(db_sys\w*|db_itensmenu|db_menu|db_permissao)\b", re.I)
ruins = [c for c in cmds if not dic.match(c.strip())]
if erros != len(cmds) or ruins:
    print("erros=%d comandos=%d fora do dicionario=%r" % (erros, len(cmds), ruins[:5]))
    sys.exit(1)
PY
      then
        echo "   aplicada $(basename "$f") (linhas do dicionário de dados puladas: $(grep -c 'ERROR:' "$ERRTMP"))"
      else
        echo "ERRO ao aplicar $(basename "$f"):" >&2
        cat "$ERRTMP" >&2
        exit 1
      fi
    else
      echo "   aplicada $(basename "$f")"
    fi
  done
  psql -X -At -d "$DEST24" -c "select 'ultima migração: ' || max(migration) from public.migrations"
fi
echo "== pronto"
