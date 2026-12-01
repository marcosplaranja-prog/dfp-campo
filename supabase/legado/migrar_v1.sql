-- =====================================================================
-- MIGRAÇÃO DE UM BANCO DA v1 (tabelas dfp_usuarios/dfp_demandas/dfp_documentos sem município)
-- Diz a qual município os dados antigos pertencem e aplica o esquema-base + o arquivo do município.
--
--   psql "$DATABASE_URL" -v municipio=niteroi-rj -f supabase/legado/migrar_v1.sql
--
-- Sem psql (SQL Editor do Supabase): gere um arquivo único com
--   bash scripts/montar-sql.sh legado niteroi-rj   →  build/migrar_v1_niteroi-rj.sql
-- FAÇA BACKUP ANTES. Banco novo (sem v1) NÃO precisa deste arquivo.
-- =====================================================================
\set ON_ERROR_STOP on
\if :{?municipio}
\else
  \echo 'Informe o município: -v municipio=<id>  (ex.: niteroi-rj)'
  \quit
\endif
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
\ir ../municipios/:municipio.sql
