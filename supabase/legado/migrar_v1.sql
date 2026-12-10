-- =====================================================================
-- MIGRAÇÃO DE UM BANCO DA v1 (tabelas dfp_usuarios/dfp_demandas/dfp_documentos sem município)
-- Diz a qual município os dados antigos pertencem e aplica o esquema-base + o arquivo do município.
--
--   psql "$DATABASE_URL" -v municipio=niteroi-rj -f supabase/legado/migrar_v1.sql
--
-- Sem psql (SQL Editor do Supabase): gere um arquivo único com
--   bash scripts/montar-sql.sh legado niteroi-rj   →  build/migrar_v1_niteroi-rj.sql
-- FAÇA BACKUP ANTES. Banco novo (sem v1) NÃO precisa deste arquivo.
-- 2.14 (integração e-Cidade/SEI): as migrações 20261213000100/0200/0300 entram se estiverem no pacote (aviso se faltarem).
-- 2.15 (produtividade fiscal e escalas): a migração 20261214000100 entra do mesmo jeito (se estiver no pacote).
-- 2.14.1 (correções urgentes da Fase 0.5): a migração 20261215000100 entra do mesmo jeito (se estiver no pacote).
-- 2.14.2 (assinatura do relatório, Fase 0.6): a migração 20261216000100 entra do mesmo jeito (se estiver no pacote).
-- 2.14.3 (importação de planilhas pelo gestor): a migração 20261217000100 entra do mesmo jeito (se estiver no pacote).
-- 2.14.4 (fotos da ficha só de quem pode gravá-la): a migração 20261218000100 entra do mesmo jeito (se estiver no pacote).
--   Para conferir a presença delas o psql procura a pasta supabase/migrations a partir da pasta atual; rodando de outro
--   lugar, informe-a: -v dfp_migracoes=/caminho/para/supabase/migrations
-- =====================================================================
\set ON_ERROR_STOP on
\if :{?municipio}
\else
  \echo 'Informe o município: -v municipio=<id>  (ex.: niteroi-rj)'
  \quit
\endif
-- pasta das migrações (só para conferir quais arquivos da 2.14 existem; os \ir abaixo são relativos a este arquivo)
\if :{?dfp_migracoes}
\else
  \set dfp_migracoes `for d in supabase/migrations ../migrations migrations ../supabase/migrations ../../supabase/migrations; do if [ -f "$d/20261213000050_correcao_definitivo.sql" ]; then echo "$d"; break; fi; done`
\endif
\set dfp_pasta_ok `[ -n :'dfp_migracoes' ] && [ -f :'dfp_migracoes'/20261213000050_correcao_definitivo.sql ] && echo 1 || echo 0`
\if :dfp_pasta_ok
\else
  \echo 'Não encontrei a pasta supabase/migrations a partir da pasta atual. Rode da raiz do pacote ou informe -v dfp_migracoes=<pasta>'
  do $$ begin raise exception 'DFP: pasta das migrações não encontrada (nada foi aplicado) — rode da raiz do pacote ou use -v dfp_migracoes=<pasta>'; end $$;
\endif
\set dfp_tem_0100 `[ -f :'dfp_migracoes'/20261213000100_integracao_base.sql ] && echo 1 || echo 0`
\set dfp_tem_0200 `[ -f :'dfp_migracoes'/20261213000200_integracao_cobranca.sql ] && echo 1 || echo 0`
\set dfp_tem_0300 `[ -f :'dfp_migracoes'/20261213000300_integracao_sei.sql ] && echo 1 || echo 0`
\set dfp_tem_0400 `[ -f :'dfp_migracoes'/20261214000100_produtividade_escalas.sql ] && echo 1 || echo 0`
\set dfp_tem_0500 `[ -f :'dfp_migracoes'/20261215000100_correcoes_urgentes.sql ] && echo 1 || echo 0`
\set dfp_tem_0600 `[ -f :'dfp_migracoes'/20261216000100_assinatura_relatorio.sql ] && echo 1 || echo 0`
\set dfp_tem_0700 `[ -f :'dfp_migracoes'/20261217000100_importacao_planilhas.sql ] && echo 1 || echo 0`
\set dfp_tem_0800 `[ -f :'dfp_migracoes'/20261218000100_evidencias_gravacao.sql ] && echo 1 || echo 0`
select set_config('dfp.tenant_legado', :'municipio', false);
\ir ../migrations/20261128000100_dfp_base.sql
\ir ../migrations/20261129000100_dfp_monitor_leis.sql
\ir ../migrations/20261130000100_dfp_assinaturas_email.sql
\ir ../migrations/20261201000100_saas_fase1.sql
\ir ../migrations/20261202000100_fase2_sandbox.sql
\ir ../migrations/20261203000100_fase3_documentos.sql
\ir ../migrations/20261204000100_fase4_painel_gestor.sql
\ir ../migrations/20261205000100_fase5_modulos.sql
\ir ../migrations/20261206000100_fase6_ferias.sql
\ir ../migrations/20261207000100_entrega_ciencia_parte1.sql
\ir ../migrations/20261207000200_entrega_ciencia_parte2.sql
\ir ../migrations/20261207000300_talao_limite.sql
\ir ../migrations/20261208000100_ciencia_nivel_minimo_parte1.sql
\ir ../migrations/20261208000200_ciencia_nivel_minimo_parte2.sql
\ir ../migrations/20261208000300_ciencia_bucket_imagens.sql
\ir ../migrations/20261212000100_artigos_plural.sql
\ir ../migrations/20261212000200_consulta_documentos.sql
\ir ../migrations/20261212000300_controle_documentos.sql
\ir ../migrations/20261213000040_departamento_fiscal.sql
\ir ../migrations/20261213000050_correcao_definitivo.sql
\if :dfp_tem_0100
\ir ../migrations/20261213000100_integracao_base.sql
\else
\echo 'AVISO: migração da 2.14 ausente (não aplicada): 20261213000100_integracao_base.sql'
\endif
\if :dfp_tem_0200
\ir ../migrations/20261213000200_integracao_cobranca.sql
\else
\echo 'AVISO: migração da 2.14 ausente (não aplicada): 20261213000200_integracao_cobranca.sql'
\endif
\if :dfp_tem_0300
\ir ../migrations/20261213000300_integracao_sei.sql
\else
\echo 'AVISO: migração da 2.14 ausente (não aplicada): 20261213000300_integracao_sei.sql'
\endif
\if :dfp_tem_0400
\ir ../migrations/20261214000100_produtividade_escalas.sql
\else
\echo 'AVISO: migração da 2.15 ausente (não aplicada): 20261214000100_produtividade_escalas.sql'
\endif
\if :dfp_tem_0500
\ir ../migrations/20261215000100_correcoes_urgentes.sql
\else
\echo 'AVISO: migração da 2.14.1 ausente (não aplicada): 20261215000100_correcoes_urgentes.sql'
\endif
\if :dfp_tem_0600
\ir ../migrations/20261216000100_assinatura_relatorio.sql
\else
\echo 'AVISO: migração da 2.14.2 ausente (não aplicada): 20261216000100_assinatura_relatorio.sql'
\endif
\if :dfp_tem_0700
\ir ../migrations/20261217000100_importacao_planilhas.sql
\else
\echo 'AVISO: migração da 2.14.3 ausente (não aplicada): 20261217000100_importacao_planilhas.sql'
\endif
\if :dfp_tem_0800
\ir ../migrations/20261218000100_evidencias_gravacao.sql
\else
\echo 'AVISO: migração da 2.14.4 ausente (não aplicada): 20261218000100_evidencias_gravacao.sql'
\endif
\ir ../municipios/:municipio.sql
