#!/usr/bin/env bash
# Tempo NO BANCO de cada chamada da abertura e das listas, com RLS real, como o usuário (3 execuções; ms).
# Uso: medir.sh <banco> <email>
export PGHOST=/tmp PGPORT=5433 PGUSER=postgres PGTZ=America/Sao_Paulo
DB=$1; EMAIL=$2
SUB=$(psql -At -d $DB -c "select id from auth.users where email = '$EMAIL'")
roda() {
  local t=""
  for i in $(seq 1 ${REPS:-3}); do
    ms=$(psql -At -q -X -d $DB <<SQL 2>&1 | grep -a -E '^Time:|ERROR' | tail -1 | sed -E 's/Time: ([0-9.]*) ms.*/\1/; s/^.*ERROR: +/ERRO:/'
begin; set local statement_timeout = '60s'; set local role authenticated; select set_config('request.jwt.claim.sub', '$SUB', true) \gset x_
\o /dev/null
\timing on
$2;
\timing off
rollback;
SQL
)
    t="$t ${ms:0:40}"
  done
  printf '%-62s %s\n' "$1" "$t"
}
echo "== $DB como $EMAIL =="
roda "dfp_meu_perfil()" "select public.dfp_meu_perfil()"
roda "get_my_entitlements()" "select public.get_my_entitlements()"
roda "dfp_servidores (diretório)" "select id, nome, matricula, coord, role, email, ativo, auth_user_id, fiscalizacao_tipo_key, sei_sigla from public.dfp_servidores order by nome"
roda "dfp_demandas pág.1 (500, order by updated_at desc)" "select id, payload, versao, numero_ficha, validacao_status, pdf_path, updated_at, fiscalizacao_tipo_key from public.dfp_demandas order by updated_at desc limit 500 offset 0"
roda "dfp_demandas pág.10 (offset 4500)" "select id, payload, versao, numero_ficha, validacao_status, pdf_path, updated_at, fiscalizacao_tipo_key from public.dfp_demandas order by updated_at desc limit 500 offset 4500"
roda "dfp_notificacoes_minhas()" "select public.dfp_notificacoes_minhas()"
roda "dfp_documentos_consulta(limite 100) [abertura]" "select public.dfp_documentos_consulta('{\"limite\":100,\"offset\":0}'::jsonb)"
roda "dfp_documentos_consulta(sujeito)" "select public.dfp_documentos_consulta('{\"sujeito\":\"padaria sao jorge\",\"limite\":50,\"offset\":0}'::jsonb)"
roda "dfp_documentos_consulta(numero)" "select public.dfp_documentos_consulta('{\"numero\":\"INT-2026-V0000012\",\"limite\":50,\"offset\":0}'::jsonb)"
roda "dfp_documentos_proximas_acoes()" "select public.dfp_documentos_proximas_acoes()"
roda "dfp_entregas_pendentes()" "select public.dfp_entregas_pendentes()"
roda "dfp_produtividade(null)" "select public.dfp_produtividade(null)"
roda "dfp_ferias_calendario(hoje)" "select public.dfp_ferias_calendario(current_date, current_date, null)"
roda "dfp_custodia_painel()" "select public.dfp_custodia_painel()"
roda "dfp_prod_pendencias() [2.15]" "select public.dfp_prod_pendencias()"
roda "dfp_escala_minha(mês) [2.15]" "select public.dfp_escala_minha(to_char(current_date,'YYYY-MM'))"
roda "dfp_painel_fiscais(pendentes) [chefia]" "select public.dfp_painel_fiscais('{\"situacao\":\"pendentes\"}'::jsonb)"
roda "dfp_painel_indicadores [chefia]" "select public.dfp_painel_indicadores('{}'::jsonb)"
roda "dfp_documentos_estatisticas [chefia]" "select public.dfp_documentos_estatisticas('{}'::jsonb)"
roda "dfp_contencioso_painel() [chefia]" "select public.dfp_contencioso_painel()"
roda "dfp_prod_painel(mês) [chefia 2.15]" "select public.dfp_prod_painel(to_char(current_date,'YYYY-MM'), null)"
roda "dfp_admin_integracao_painel [admin 2.14]" "select public.dfp_admin_integracao_painel(null)"
roda "dfp_auditoria últimos 30 [admin]" "select id, ocorrido_em, acao, entidade_tipo, entidade_id, servidor_id, papel, origem, hash from public.dfp_auditoria order by seq_cadeia desc limit 30"
