#!/usr/bin/env bash
# Bateria de testes do banco (PostgreSQL 15+ LOCAL — nunca no projeto real: cria papéis e esquemas de teste).
#   PGHOST=localhost PGPORT=5432 PGUSER=postgres supabase/tests/rodar_testes.sh
# Cenários:
#   A) instalação nova (prefeitura qualquer): esquema-base + município, duas vezes (idempotência)
#   B) banco v1 SEM informar o município → precisa recusar com mensagem clara
#   C) banco v1 de Niterói migrado (legado/migrar_v1.sql), duas vezes → 02 (segurança) e 03 (v2.1: multi-município etc.)
# 2.14 (integração e-Cidade/SEI, desenvolvida em paralelo): as migrações 20261213000100/0200/0300 e os testes 17/18/19
# entram SE os arquivos existirem (aviso quando faltarem) — a suíte da 2.13.1 roda igual sem eles.
# 2.15 (produtividade fiscal e escalas): a migração 20261214000100 e o teste 20 entram do mesmo jeito (se existirem).
# 2.14.1 (correções urgentes da Fase 0.5): a migração 20261215000100 e o teste 21 entram do mesmo jeito (se existirem).
# 2.14.2 (assinatura do relatório, Fase 0.6): a migração 20261216000100 e o teste 22 entram do mesmo jeito (se existirem).
# 2.14.3 (importação de planilhas pelo gestor): a migração 20261217000100 e o teste 23 entram do mesmo jeito (se existirem).
# 2.14.4 (2ª revisão de segurança da 0.6): a migração 20261218000100 e o teste 24 entram do mesmo jeito (se existirem).
set -euo pipefail
cd "$(dirname "$0")"
DB="${DFP_TEST_DB:-dfp_teste}"
BASE=../migrations/20261128000100_dfp_base.sql
MON=../migrations/20261129000100_dfp_monitor_leis.sql
ASS=../migrations/20261130000100_dfp_assinaturas_email.sql
SAAS=../migrations/20261201000100_saas_fase1.sql
SANDBOX=../migrations/20261202000100_fase2_sandbox.sql
FASE3=../migrations/20261203000100_fase3_documentos.sql
FASE4=../migrations/20261204000100_fase4_painel_gestor.sql
FASE5=../migrations/20261205000100_fase5_modulos.sql
FASE6=../migrations/20261206000100_fase6_ferias.sql
ENT1=../migrations/20261207000100_entrega_ciencia_parte1.sql
ENT2=../migrations/20261207000200_entrega_ciencia_parte2.sql
TAL=../migrations/20261207000300_talao_limite.sql
CIE1=../migrations/20261208000100_ciencia_nivel_minimo_parte1.sql
CIE2=../migrations/20261208000200_ciencia_nivel_minimo_parte2.sql
CIE3=../migrations/20261208000300_ciencia_bucket_imagens.sql
ART=../migrations/20261212000100_artigos_plural.sql
CONS=../migrations/20261212000200_consulta_documentos.sql
CTRL=../migrations/20261212000300_controle_documentos.sql
DEP=../migrations/20261213000040_departamento_fiscal.sql
DEF=../migrations/20261213000050_correcao_definitivo.sql
# 2.14 — opcionais enquanto os lotes da integração não entregam (na ordem: base, cobrança, SEI)
OPC_MIG=()
for m in 20261213000100_integracao_base.sql 20261213000200_integracao_cobranca.sql 20261213000300_integracao_sei.sql 20261214000100_produtividade_escalas.sql 20261215000100_correcoes_urgentes.sql 20261216000100_assinatura_relatorio.sql 20261217000100_importacao_planilhas.sql 20261218000100_evidencias_gravacao.sql; do
  if [[ -f "../migrations/$m" ]]; then OPC_MIG+=(-f "../migrations/$m"); else echo "  ! aviso: migração opcional (2.14/2.15/2.14.1/2.14.2) ausente (não aplicada): supabase/migrations/$m"; fi
done
OPC_TES=()
for t in 17_testes_integracao_base.sql 18_testes_integracao_cobranca.sql 19_testes_integracao_sei.sql 20_testes_produtividade_escalas.sql 21_testes_correcoes_urgentes.sql 22_testes_assinatura_relatorio.sql 23_testes_importacao_planilhas.sql 24_testes_evidencias_gravacao.sql; do
  if [[ -f "$t" ]]; then OPC_TES+=("$t"); else echo "  ! aviso: teste opcional (2.14/2.15/2.14.1/2.14.2) ausente (não executado): supabase/tests/$t"; fi
done
novo_banco() { psql -q -d postgres -c "drop database if exists $1;" -c "create database $1;" >/dev/null; }
rodar() { psql -q -v ON_ERROR_STOP=1 -d "$@" >/dev/null 2>"$DFP_ERR" || { cat "$DFP_ERR" | grep -E 'ERROR|FALHOU' | head -5; exit 1; }; }
DFP_ERR=$(mktemp); trap 'rm -f "$DFP_ERR"' EXIT

echo "== A) Instalação nova: esquema-base + município (2x)"
novo_banco "${DB}_novo"
rodar "${DB}_novo" -f 00_stub_supabase.sql
for i in 1 2; do rodar "${DB}_novo" -f "$BASE" -f "$MON" -f "$ASS" -f "$SAAS" -f "$SANDBOX" -f "$FASE3" -f "$FASE4" -f "$FASE5" -f "$FASE6" -f "$ENT1" -f "$ENT2" -f "$TAL" -f "$CIE1" -f "$CIE2" -f "$CIE3" -f "$ART" -f "$CONS" -f "$CTRL" -f "$DEP" -f "$DEF" "${OPC_MIG[@]}" -f ../municipios/niteroi-rj.sql; done
n=$(psql -tA -d "${DB}_novo" -c "select count(*) from public.dfp_tenants")
[[ "$n" == "1" ]] && echo "  ✓ ok: banco novo sem dados herdados; 1 município cadastrado pelo arquivo do município" || { echo "FALHOU: $n municípios"; exit 1; }
LEIS_SQL=$(mktemp --suffix=.sql); python3 ../../scripts/importar-base-juridica.py --municipio niteroi-rj --saida "$LEIS_SQL" >/dev/null
for i in 1 2; do rodar "${DB}_novo" -f "$LEIS_SQL"; done; rm -f "$LEIS_SQL"
n=$(psql -tA -d "${DB}_novo" -c "select count(distinct l.id) || '/' || count(d.*) || '/' || count(*) filter (where d.status_validacao = 'ativo') from public.tenant_leis l join public.tenant_lei_dispositivos d on d.lei_id = l.id")
[[ "$n" == "5/1034/1034" ]] && echo "  ✓ ok: base jurídica do pacote do município importada para as tabelas normativas (5 normas, 1034 dispositivos; 2x sem duplicar)" || { echo "FALHOU: importação das leis ($n)"; exit 1; }

echo "== B) Banco v1 sem informar o município"
novo_banco "${DB}_v1"
rodar "${DB}_v1" -f 00_stub_supabase.sql -f 01_schema_v1_legado.sql
if psql -q -v ON_ERROR_STOP=1 -d "${DB}_v1" -f "$BASE" >/dev/null 2>"$DFP_ERR"; then echo "FALHOU: migrou v1 sem município"; exit 1; fi
grep -q 'legado/migrar_v1.sql' "$DFP_ERR" && echo "  ✓ ok: recusado, com instrução para usar legado/migrar_v1.sql (nada foi gravado)"

echo "== C) Banco v1 de Niterói: legado/migrar_v1.sql (2x)"
novo_banco "$DB"
rodar "$DB" -f 00_stub_supabase.sql -f 01_schema_v1_legado.sql
for i in 1 2; do rodar "$DB" -v municipio=niteroi-rj -f ../legado/migrar_v1.sql; done
# 2.14.2: as suítes anteriores (02–21) testam a validação da chefia do jeito de sempre — o regime de ANTES da assinatura do
# relatório. Para isso a vigência da assinatura vai para o futuro enquanto elas rodam; o teste 22 a traz de volta para "agora"
# no início e cobre o regime novo (validação só depois da assinatura; ficha concluída antes da vigência continua validável).
psql -q -v ON_ERROR_STOP=1 -d "$DB" -c "do \$\$ begin if to_regclass('app.assinatura_parametros') is not null then update app.assinatura_parametros set valor = to_jsonb('infinity'::text) where chave = 'vigencia_desde'; end if; end \$\$;" >/dev/null
echo "== Testes de segurança (02), v2.1 (03), monitor de leis (04), assinaturas/e-mail (05) SaaS Fase 1 (06) e sandbox Fase 2 (07), documentos Fase 3 (08) painel Fase 4 (09) módulos Fase 5 (10) férias Fase 6 (11) e entrega/ciência v2.10 (12) e nível mínimo de ciência v2.11 (13) e consulta de documentos v2.12 (14) e controle de documentos v2.13 (15) e departamento do fiscal + correção do definitivo v2.13.1 (16)${OPC_TES[*]:+ e integração v2.14 / produtividade e escalas v2.15 / correções urgentes v2.14.1 / assinatura do relatório v2.14.2 (${OPC_TES[*]})}"
for f in 02_testes_seguranca.sql 03_testes_v2_1.sql 04_testes_monitor_leis.sql 05_testes_assinatura_email.sql 06_testes_saas_fase1.sql ../nuvem/usuario-sandbox.sql 07_testes_sandbox.sql 08_testes_fase3.sql 09_testes_fase4.sql 10_testes_fase5.sql 11_testes_fase6.sql 12_testes_entrega.sql 13_testes_nivel_ciencia.sql 14_testes_consulta_documentos.sql 15_testes_controle_documentos.sql 16_testes_departamento_definitivo.sql "${OPC_TES[@]}"; do
  out=$(psql -q -v ON_ERROR_STOP=1 -d "$DB" -f "$f" 2>&1) || { echo "$out" | grep -E 'ERROR|FALHOU' | head -5; exit 1; }
  echo "$out" | grep -E 'NOTICE:  ok' | sed -E 's/^.*NOTICE:  /  ✓ /'
done
echo "== RESULTADO: todos os testes passaram"
