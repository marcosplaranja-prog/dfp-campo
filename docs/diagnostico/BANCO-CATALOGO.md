# Anexo do diagnóstico — catálogo do banco (gerado)

> **Arquivo gerado** por `scripts/diagnostico/catalogo-banco.sh` (consultas em `scripts/diagnostico/catalogo-banco.sql`). Não edite à mão: rode de novo.
> Gerado em 03/12/2026 03:54 · commit `ca777a6` · PostgreSQL 16.15 (Ubuntu 16.15-0ubuntu0.24.04.1) local.
>
> **Banco montado do zero:** esboço do Supabase de teste (`supabase/tests/00_stub_supabase.sql`, com os privilégios padrão do Supabase em `public` — o pior caso) + as 24 migrações abaixo, em ordem + `supabase/municipios/niteroi-rj.sql` + base jurídica do pacote do município (`scripts/importar-base-juridica.py`). Sem dados de pessoas.
> Limites: `auth` e `storage` são o esboço de teste (o Supabase real tem mais tabelas e funções nesses esquemas); `pg_cron`, `pg_net` e Vault não existem no banco local (os agendamentos ficam em `supabase/sql/` e `supabase/nuvem/`).

<details><summary>Migrações aplicadas (24)</summary>

- `supabase/migrations/20261128000100_dfp_base.sql` (1813 linhas)
- `supabase/migrations/20261129000100_dfp_monitor_leis.sql` (69 linhas)
- `supabase/migrations/20261130000100_dfp_assinaturas_email.sql` (321 linhas)
- `supabase/migrations/20261201000100_saas_fase1.sql` (769 linhas)
- `supabase/migrations/20261202000100_fase2_sandbox.sql` (159 linhas)
- `supabase/migrations/20261203000100_fase3_documentos.sql` (479 linhas)
- `supabase/migrations/20261204000100_fase4_painel_gestor.sql` (430 linhas)
- `supabase/migrations/20261205000100_fase5_modulos.sql` (803 linhas)
- `supabase/migrations/20261206000100_fase6_ferias.sql` (468 linhas)
- `supabase/migrations/20261207000100_entrega_ciencia_parte1.sql` (632 linhas)
- `supabase/migrations/20261207000200_entrega_ciencia_parte2.sql` (424 linhas)
- `supabase/migrations/20261207000300_talao_limite.sql` (37 linhas)
- `supabase/migrations/20261208000100_ciencia_nivel_minimo_parte1.sql` (1131 linhas)
- `supabase/migrations/20261208000200_ciencia_nivel_minimo_parte2.sql` (1922 linhas)
- `supabase/migrations/20261208000300_ciencia_bucket_imagens.sql` (10 linhas)
- `supabase/migrations/20261212000100_artigos_plural.sql` (223 linhas)
- `supabase/migrations/20261212000200_consulta_documentos.sql` (179 linhas)
- `supabase/migrations/20261212000300_controle_documentos.sql` (394 linhas)
- `supabase/migrations/20261213000040_departamento_fiscal.sql` (473 linhas)
- `supabase/migrations/20261213000050_correcao_definitivo.sql` (221 linhas)
- `supabase/migrations/20261213000100_integracao_base.sql` (2593 linhas)
- `supabase/migrations/20261213000200_integracao_cobranca.sql` (3331 linhas)
- `supabase/migrations/20261213000300_integracao_sei.sql` (2546 linhas)
- `supabase/migrations/20261214000100_produtividade_escalas.sql` (3659 linhas)

</details>

## 1. Resumo

| Item | Quantidade |
|---|---|
| Tabelas no esquema `app` | 1 (RLS ligada em 1; FORCE RLS em 0; com a trava do sandbox em 0) |
| Tabelas no esquema `auth` | 2 (RLS ligada em 0; FORCE RLS em 0; com a trava do sandbox em 0) |
| Tabelas no esquema `public` | 102 (RLS ligada em 102; FORCE RLS em 0; com a trava do sandbox em 102) |
| Tabelas no esquema `storage` | 2 (RLS ligada em 1; FORCE RLS em 0; com a trava do sandbox em 0) |
| Tabelas de `public` com `tenant_id` | 86 (texto: 80, apontando `dfp_tenants.id`; uuid: 6, apontando `tenants.id`); sem `tenant_id`: 16 |
| Tabelas de `public` com algum privilégio para `anon` | 0 |
| Tabelas de `public` com escrita direta (I/U/D) para `authenticated` | 13 (sempre sob RLS) |
| Políticas RLS (`public`) | 217 (permissivas 99; restritivas 118) |
| Políticas RLS (`storage`) | 6 (permissivas 5; restritivas 1) |
| Funções no esquema `app` | 378 (SECURITY DEFINER: 289; de gatilho: 56) |
| Funções no esquema `public` | 238 (SECURITY DEFINER: 237; de gatilho: 0) |
| Funções SECURITY DEFINER sem `search_path` fixo | 0 |
| Funções de `public` executáveis por `anon` | 2 (dfp_portal_consultar, dfp_portal_enviar) |
| Funções de `public` executáveis por `authenticated` | 194 (das quais SECURITY DEFINER: 193) |
| Funções de `public` só do `service_role` | 44 (`dfp_srv_*` e legadas) |
| Funções de `app` executáveis por `authenticated` | 73 (usadas dentro das políticas e das RPCs; o esquema `app` não é exposto pela API) |
| RPCs de `public` chamadas pelo app (`index.html` + `integracoes.js`) | 126 de 126 nomes distintos citados |
| RPCs de `public` para `authenticated` que o app não chama | 65 (inclui as da 2.15 ainda sem telas; ver seção 5) |
| Gatilhos (não internos) | 184 (`zz_trava_sandbox`: 102) |
| Sequências de `public` com privilégio para `anon` | 11 de 27 (privilégio padrão do Supabase; não há caminho pela API) |
| Buckets de armazenamento | 3 (públicos: 0) |
| Extensões | pgcrypto 1.3, plpgsql 1.0 |
| Tabelas e funções com `COMMENT ON` | 0 tabelas; 0 funções |

## 2. Esquemas e privilégios de uso

| Esquema | ACL (`papel=privilégios`) | Exposto pela API (PostgREST)? |
|---|---|---|
| `app` | `postgres=UC/postgres authenticated=U/postgres service_role=U/postgres` | não |
| `auth` | `postgres=UC/postgres anon=U/postgres authenticated=U/postgres service_role=U/postgres` | não |
| `extensions` | `postgres=UC/postgres anon=U/postgres authenticated=U/postgres service_role=U/postgres` | não |
| `public` | `pg_database_owner=UC/pg_database_owner =U/pg_database_owner anon=U/pg_database_owner authenticated=U/pg_database_owner service_role=U/pg_database_owner` | sim (`supabase/config.toml`: `schemas = ["public", "graphql_public"]`) |
| `storage` | `postgres=UC/postgres anon=U/postgres authenticated=U/postgres service_role=U/postgres` | não |

## 3. Tabelas por área

Legenda: **Perm/Restr** = políticas permissivas / restritivas. **anon / authenticated** = privilégios de tabela: S select, I insert, U update, D delete, T truncate (minúscula = só algumas colunas; — = nenhum). **Trava** = gatilho `zz_trava_sandbox` (o usuário de testes não grava nada). **tenant_id** = tipo da coluna do município (vazio = tabela sem município: catálogo ou só do servidor).

| Área | Tabela | RLS | FORCE | Perm | Restr | anon | authenticated | Trava | tenant_id | Gatilhos |
|---|---|---|---|---|---|---|---|---|---|---|
| Esquema app | `app.segredos` | sim | não | 0 | 0 | — | — | não |  | 0 |
| Esquema auth | `auth.identities` | não | não | 0 | 0 | — | — | não |  | 0 |
| Esquema auth | `auth.users` | não | não | 0 | 0 | — | — | não |  | 1 |
| Esquema storage | `storage.buckets` | não | não | 0 | 0 | — | — | não |  | 0 |
| Esquema storage | `storage.objects` | sim | não | 5 | 1 | SIUD | SIUD | não |  | 0 |
| Plataforma e multi-município | `public.dfp_tenants` | sim | não | 1 | 0 | — | S | sim |  | 2 |
| Plataforma e multi-município | `public.feature_audit_log` | sim | não | 1 | 0 | — | S | sim | uuid | 3 |
| Plataforma e multi-município | `public.features` | sim | não | 1 | 0 | — | SIUD | sim |  | 1 |
| Plataforma e multi-município | `public.fiscalizacao_tipos` | sim | não | 2 | 0 | — | SIUD | sim |  | 1 |
| Plataforma e multi-município | `public.plan_features` | sim | não | 1 | 0 | — | SIUD | sim |  | 1 |
| Plataforma e multi-município | `public.plans` | sim | não | 1 | 0 | — | SIUD | sim |  | 1 |
| Plataforma e multi-município | `public.platform_admins` | sim | não | 0 | 0 | — | — | sim |  | 1 |
| Plataforma e multi-município | `public.tenant_feature_overrides` | sim | não | 1 | 0 | — | SIUD | sim | uuid | 3 |
| Plataforma e multi-município | `public.tenant_fiscalizacoes` | sim | não | 2 | 0 | — | SIUD | sim | uuid | 3 |
| Plataforma e multi-município | `public.tenant_users` | sim | não | 2 | 0 | — | SU | sim | uuid | 1 |
| Plataforma e multi-município | `public.tenants` | sim | não | 1 | 0 | — | SIUD | sim |  | 4 |
| Base jurídica | `public.dfp_legislacao` | sim | não | 4 | 1 | — | SIUD | sim | text | 2 |
| Base jurídica | `public.dfp_leis_monitoradas` | sim | não | 4 | 1 | — | SIUD | sim | text | 2 |
| Base jurídica | `public.dfp_tabela_valores` | sim | não | 1 | 0 | — | S | sim | text | 1 |
| Base jurídica | `public.tenant_lei_dispositivos` | sim | não | 4 | 1 | — | SIUD | sim | uuid | 2 |
| Base jurídica | `public.tenant_leis` | sim | não | 4 | 1 | — | SIUD | sim | uuid | 2 |
| Equipe, férias e escalas | `public.dfp_atividades_externas` | sim | não | 1 | 0 | — | S | sim | text | 1 |
| Equipe, férias e escalas | `public.dfp_coordenacoes` | sim | não | 1 | 0 | — | S | sim | text | 1 |
| Equipe, férias e escalas | `public.dfp_disponibilidade` | sim | não | 1 | 1 | — | S | sim | text | 2 |
| Equipe, férias e escalas | `public.dfp_disponibilidade_dias` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Equipe, férias e escalas | `public.dfp_escala_alocacoes` | sim | não | 1 | 2 | — | S | sim | text | 2 |
| Equipe, férias e escalas | `public.dfp_escala_trocas` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Equipe, férias e escalas | `public.dfp_escala_turnos` | sim | não | 1 | 2 | — | S | sim | text | 2 |
| Equipe, férias e escalas | `public.dfp_escalas` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Equipe, férias e escalas | `public.dfp_ferias` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Equipe, férias e escalas | `public.dfp_ferias_bloqueios` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Equipe, férias e escalas | `public.dfp_servidores` | sim | não | 1 | 1 | — | S | sim | text | 5 |
| Campo: demandas, alvos e campanhas | `public.dfp_alvos` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Campo: demandas, alvos e campanhas | `public.dfp_campanhas` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Campo: demandas, alvos e campanhas | `public.dfp_demandas` | sim | não | 4 | 2 | — | SIUD | sim | text | 7 |
| Campo: demandas, alvos e campanhas | `public.dfp_revistorias` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Documentos fiscais, numeração e validação | `public.dfp_documentos` | sim | não | 1 | 2 | — | S | sim | text | 10 |
| Documentos fiscais, numeração e validação | `public.dfp_numeracao` | sim | não | 0 | 0 | — | — | sim | text | 1 |
| Documentos fiscais, numeração e validação | `public.dfp_numeracao_reservas` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Documentos fiscais, numeração e validação | `public.dfp_validacao_tentativas` | sim | não | 0 | 0 | — | — | sim | text | 1 |
| Documentos fiscais, numeração e validação | `public.dfp_verificacoes_assinatura` | sim | não | 1 | 2 | — | S | sim | text | 3 |
| Entrega e ciência | `public.dfp_ciencia_acessos` | sim | não | 0 | 0 | — | — | sim |  | 1 |
| Entrega e ciência | `public.dfp_ciencia_comprovantes` | sim | não | 0 | 0 | — | — | sim | text | 3 |
| Entrega e ciência | `public.dfp_ciencia_declaracoes` | sim | não | 0 | 0 | — | — | sim |  | 2 |
| Entrega e ciência | `public.dfp_ciencia_regras_versoes` | sim | não | 0 | 0 | — | — | sim | text | 2 |
| Entrega e ciência | `public.dfp_ciencia_tokens` | sim | não | 0 | 0 | — | — | sim | text | 1 |
| Entrega e ciência | `public.dfp_ciencias` | sim | não | 1 | 2 | — | — | sim | text | 3 |
| Entrega e ciência | `public.dfp_comunicacoes` | sim | não | 1 | 2 | — | S | sim | text | 3 |
| Entrega e ciência | `public.dfp_comunicacoes_eventos` | sim | não | 1 | 2 | — | S | sim | text | 4 |
| Entrega e ciência | `public.dfp_comunicacoes_tokens` | sim | não | 0 | 0 | — | — | sim | text | 1 |
| Entrega e ciência | `public.dfp_entrega_pii` | sim | não | 0 | 0 | — | — | sim | text | 1 |
| Entrega e ciência | `public.dfp_entregas` | sim | não | 1 | 2 | — | — | sim | text | 2 |
| Entrega e ciência | `public.dfp_qsa_demo` | sim | não | 0 | 0 | — | — | sim |  | 1 |
| Entrega e ciência | `public.dfp_recebedor_provas` | sim | não | 0 | 0 | — | — | sim | text | 2 |
| Auto: valor, sujeito, constituição, cobrança e contencioso | `public.dfp_auto_cobranca` | sim | não | 1 | 2 | — | S | sim | text | 2 |
| Auto: valor, sujeito, constituição, cobrança e contencioso | `public.dfp_auto_constituicao` | sim | não | 1 | 2 | — | S | sim | text | 2 |
| Auto: valor, sujeito, constituição, cobrança e contencioso | `public.dfp_auto_impedimentos` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Auto: valor, sujeito, constituição, cobrança e contencioso | `public.dfp_auto_revelia` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Auto: valor, sujeito, constituição, cobrança e contencioso | `public.dfp_auto_revisoes` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Auto: valor, sujeito, constituição, cobrança e contencioso | `public.dfp_auto_sujeito` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Auto: valor, sujeito, constituição, cobrança e contencioso | `public.dfp_auto_valor` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Auto: valor, sujeito, constituição, cobrança e contencioso | `public.dfp_contencioso` | sim | não | 1 | 2 | — | S | sim | text | 2 |
| Integrações (e-Cidade, SEI, webhooks) | `public.dfp_conectores` | sim | não | 1 | 2 | — | S | sim | text | 3 |
| Integrações (e-Cidade, SEI, webhooks) | `public.dfp_conectores_segredos` | sim | não | 0 | 0 | — | — | sim |  | 2 |
| Integrações (e-Cidade, SEI, webhooks) | `public.dfp_ecidade_contribuinte` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Integrações (e-Cidade, SEI, webhooks) | `public.dfp_ecidade_mapa_infracao` | sim | não | 1 | 2 | — | S | sim | text | 2 |
| Integrações (e-Cidade, SEI, webhooks) | `public.dfp_eventos_entrada` | sim | não | 0 | 0 | — | — | sim | text | 3 |
| Integrações (e-Cidade, SEI, webhooks) | `public.dfp_eventos_saida` | sim | não | 1 | 2 | — | s | sim | text | 2 |
| Integrações (e-Cidade, SEI, webhooks) | `public.dfp_integracao_codigos` | sim | não | 1 | 0 | — | S | sim |  | 1 |
| Integrações (e-Cidade, SEI, webhooks) | `public.dfp_integracao_diagnosticos` | sim | não | 0 | 0 | — | — | sim | text | 2 |
| Integrações (e-Cidade, SEI, webhooks) | `public.dfp_integracao_eventos` | sim | não | 1 | 0 | — | S | sim |  | 1 |
| Integrações (e-Cidade, SEI, webhooks) | `public.dfp_integracao_nonces` | sim | não | 0 | 0 | — | — | sim |  | 1 |
| Integrações (e-Cidade, SEI, webhooks) | `public.dfp_integracao_pendencia_tipos` | sim | não | 1 | 0 | — | S | sim |  | 1 |
| Integrações (e-Cidade, SEI, webhooks) | `public.dfp_integracao_pendencias` | sim | não | 1 | 1 | — | S | sim | text | 2 |
| Integrações (e-Cidade, SEI, webhooks) | `public.dfp_integracao_reconciliacoes` | sim | não | 0 | 0 | — | — | sim | text | 2 |
| Integrações (e-Cidade, SEI, webhooks) | `public.dfp_integracao_vinculos` | sim | não | 1 | 1 | — | S | sim | text | 2 |
| Integrações (e-Cidade, SEI, webhooks) | `public.dfp_sei_comandos` | sim | não | 1 | 2 | — | S | sim | text | 2 |
| Integrações (e-Cidade, SEI, webhooks) | `public.dfp_sei_consultas` | sim | não | 0 | 0 | — | — | sim | text | 2 |
| Integrações (e-Cidade, SEI, webhooks) | `public.dfp_sei_documentos` | sim | não | 1 | 2 | — | S | sim | text | 2 |
| Integrações (e-Cidade, SEI, webhooks) | `public.dfp_sei_presets` | sim | não | 1 | 0 | — | S | sim |  | 1 |
| Integrações (e-Cidade, SEI, webhooks) | `public.dfp_sei_processo_documentos` | sim | não | 1 | 2 | — | S | sim | text | 2 |
| Integrações (e-Cidade, SEI, webhooks) | `public.dfp_sei_processos` | sim | não | 1 | 2 | — | S | sim | text | 2 |
| Produtividade (2.15; banco sem telas) | `public.dfp_prod_auto_motivos` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Produtividade (2.15; banco sem telas) | `public.dfp_prod_banco` | sim | não | 1 | 2 | — | S | sim | text | 2 |
| Produtividade (2.15; banco sem telas) | `public.dfp_prod_calendario` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Produtividade (2.15; banco sem telas) | `public.dfp_prod_declaracoes` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Produtividade (2.15; banco sem telas) | `public.dfp_prod_departamentos` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Produtividade (2.15; banco sem telas) | `public.dfp_prod_designacoes` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Produtividade (2.15; banco sem telas) | `public.dfp_prod_itens` | sim | não | 1 | 2 | — | S | sim | text | 2 |
| Produtividade (2.15; banco sem telas) | `public.dfp_prod_lancamentos` | sim | não | 1 | 2 | — | S | sim | text | 2 |
| Produtividade (2.15; banco sem telas) | `public.dfp_prod_mapa_assinaturas` | sim | não | 1 | 2 | — | S | sim | text | 2 |
| Produtividade (2.15; banco sem telas) | `public.dfp_prod_mapa_eventos` | sim | não | 1 | 2 | — | S | sim | text | 2 |
| Produtividade (2.15; banco sem telas) | `public.dfp_prod_mapas` | sim | não | 1 | 2 | — | S | sim | text | 2 |
| Produtividade (2.15; banco sem telas) | `public.dfp_prod_permissoes` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Produtividade (2.15; banco sem telas) | `public.dfp_prod_servidores` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Produtividade (2.15; banco sem telas) | `public.dfp_prod_tabelas` | sim | não | 1 | 2 | — | S | sim | text | 2 |
| Apreensão, lacres e custódia | `public.dfp_apreensao_itens` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Apreensão, lacres e custódia | `public.dfp_apreensoes` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Apreensão, lacres e custódia | `public.dfp_custodia_eventos` | sim | não | 1 | 2 | — | S | sim | text | 2 |
| Apreensão, lacres e custódia | `public.dfp_lacres` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Portal de autorregularização (público) | `public.dfp_portal_arquivos` | sim | não | 0 | 0 | — | — | sim | text | 1 |
| Portal de autorregularização (público) | `public.dfp_portal_envios` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Portal de autorregularização (público) | `public.dfp_portal_tokens` | sim | não | 1 | 2 | — | S | sim | text | 1 |
| Auditoria, âncora diária, uso de IA e notificações | `public.dfp_ancoras` | sim | não | 0 | 0 | — | — | sim | text | 2 |
| Auditoria, âncora diária, uso de IA e notificações | `public.dfp_auditoria` | sim | não | 1 | 1 | — | S | sim | text | 3 |
| Auditoria, âncora diária, uso de IA e notificações | `public.dfp_ia_uso` | sim | não | 0 | 0 | — | — | sim | text | 1 |
| Auditoria, âncora diária, uso de IA e notificações | `public.dfp_notificacoes` | sim | não | 1 | 1 | — | S | sim | text | 1 |

## 4. Políticas RLS (completas)

Expressões como o PostgreSQL as guarda (espaços compactados). `PERMISSIVE` = basta uma; `RESTRICTIVE` = todas precisam valer (módulo contratado, sandbox).

| Tabela | Política | Tipo | Comando | Papéis | USING | WITH CHECK |
|---|---|---|---|---|---|---|
| `storage.objects` | `dfp_leis_apagar` | permissive | DELETE | authenticated | `((bucket_id = 'dfp-leis'::text) AND is_platform_admin())` |  |
| `storage.objects` | `dfp_leis_enviar` | permissive | INSERT | authenticated |  | `((bucket_id = 'dfp-leis'::text) AND (is_platform_admin() OR (((storage.foldername(name))[1] = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT get_my_role() AS get_my_role) = 'admin_municipio'::text))))` |
| `storage.objects` | `dfp_leis_ler` | permissive | SELECT | authenticated | `((bucket_id = 'dfp-leis'::text) AND (is_platform_admin() OR ((storage.foldername(name))[1] = ( SELECT app.tenant_atual() AS tenant_atual))))` |  |
| `storage.objects` | `dfp_storage_insert` | permissive | INSERT | authenticated |  | `((bucket_id = ANY (ARRAY['dfp-documentos'::text, 'dfp-evidencias'::text])) AND ((storage.foldername(name))[1] = ( SELECT app.tenant_atual() AS tenant_atual)))` |
| `storage.objects` | `dfp_storage_select` | permissive | SELECT | authenticated | `(((bucket_id = ANY (ARRAY['dfp-documentos'::text, 'dfp-evidencias'::text])) AND ((storage.foldername(name))[1] = ( SELECT app.tenant_atual() AS tenant_atual)) AND ((owner_id = (( SELECT auth.uid() AS uid))::text) OR ( SELECT app.eh_chefia() AS eh_chefia) OR ((bucket_id = 'dfp-documentos'::text) AND (EXISTS ( SELECT 1 FROM dfp_documentos d WHERE ((d.pdf_path = objects.name) OR (d.pdf_assinado_path = objects.name))))) OR ((bucket_id = 'dfp-documentos'::text) AND ((storage.foldername(name))[2] = 'despachos'::text) AND (EXISTS ( SELECT 1 FROM dfp_demandas dm WHERE (dm.id = (storage.foldername(objects.name))[3])))) OR ((bucket_id = 'dfp-evidencias'::text) AND (EXISTS ( SELECT 1 FROM dfp_demandas dm WHERE (dm.id = (storage.foldername(objects.name))[2])))))) OR ((bucket_id = 'dfp_despachos'::text) AND ( SELECT app.eh_chefia() AS eh_chefia) AND ( SELECT app.tenant_legado_v1_atual() AS tenant_legado_v1_atual)))` |  |
| `storage.objects` | `dfp_storage_sandbox` | restrictive | ALL | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |
| `public.dfp_tenants` | `dfp_tenants_select` | permissive | SELECT | authenticated | `(id = ( SELECT app.tenant_atual() AS tenant_atual))` |  |
| `public.feature_audit_log` | `feature_audit_plataforma` | permissive | SELECT | authenticated | `( SELECT is_platform_admin() AS is_platform_admin)` |  |
| `public.features` | `features_plataforma` | permissive | ALL | authenticated | `( SELECT is_platform_admin() AS is_platform_admin)` | `( SELECT is_platform_admin() AS is_platform_admin)` |
| `public.fiscalizacao_tipos` | `fiscalizacao_tipos_ler` | permissive | SELECT | authenticated | `true` |  |
| `public.fiscalizacao_tipos` | `fiscalizacao_tipos_plataforma` | permissive | ALL | authenticated | `( SELECT is_platform_admin() AS is_platform_admin)` | `( SELECT is_platform_admin() AS is_platform_admin)` |
| `public.plan_features` | `plan_features_plataforma` | permissive | ALL | authenticated | `( SELECT is_platform_admin() AS is_platform_admin)` | `( SELECT is_platform_admin() AS is_platform_admin)` |
| `public.plans` | `plans_plataforma` | permissive | ALL | authenticated | `( SELECT is_platform_admin() AS is_platform_admin)` | `( SELECT is_platform_admin() AS is_platform_admin)` |
| `public.tenant_feature_overrides` | `overrides_plataforma` | permissive | ALL | authenticated | `( SELECT is_platform_admin() AS is_platform_admin)` | `( SELECT is_platform_admin() AS is_platform_admin)` |
| `public.tenant_fiscalizacoes` | `tenant_fiscalizacoes_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT get_my_tenant_id() AS get_my_tenant_id)) OR ( SELECT is_platform_admin() AS is_platform_admin))` |  |
| `public.tenant_fiscalizacoes` | `tenant_fiscalizacoes_plataforma` | permissive | ALL | authenticated | `( SELECT is_platform_admin() AS is_platform_admin)` | `( SELECT is_platform_admin() AS is_platform_admin)` |
| `public.tenant_users` | `tenant_users_ler` | permissive | SELECT | authenticated | `((user_id = auth.uid()) OR ( SELECT is_platform_admin() AS is_platform_admin) OR ((tenant_id = ( SELECT get_my_tenant_id() AS get_my_tenant_id)) AND (( SELECT get_my_role() AS get_my_role) = ANY (ARRAY['admin_municipio'::text, 'diretor'::text, 'coordenador'::text]))))` |  |
| `public.tenant_users` | `tenant_users_plataforma` | permissive | UPDATE | authenticated | `( SELECT is_platform_admin() AS is_platform_admin)` | `( SELECT is_platform_admin() AS is_platform_admin)` |
| `public.tenants` | `tenants_plataforma` | permissive | ALL | authenticated | `( SELECT is_platform_admin() AS is_platform_admin)` | `( SELECT is_platform_admin() AS is_platform_admin)` |
| `public.dfp_legislacao` | `dfp_legislacao_delete` | permissive | DELETE | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND ( SELECT app.eh_admin() AS eh_admin))` |  |
| `public.dfp_legislacao` | `dfp_legislacao_insert` | permissive | INSERT | authenticated |  | `( SELECT app.eh_admin() AS eh_admin)` |
| `public.dfp_legislacao` | `dfp_legislacao_select` | permissive | SELECT | authenticated | `(tenant_id = ( SELECT app.tenant_atual() AS tenant_atual))` |  |
| `public.dfp_legislacao` | `dfp_legislacao_update` | permissive | UPDATE | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND ( SELECT app.eh_admin() AS eh_admin))` | `( SELECT app.eh_admin() AS eh_admin)` |
| `public.dfp_legislacao` | `dfp_legislacao_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` |
| `public.dfp_leis_monitoradas` | `dfp_leis_monitoradas_delete` | permissive | DELETE | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND ( SELECT app.eh_admin() AS eh_admin))` |  |
| `public.dfp_leis_monitoradas` | `dfp_leis_monitoradas_insert` | permissive | INSERT | authenticated |  | `( SELECT app.eh_admin() AS eh_admin)` |
| `public.dfp_leis_monitoradas` | `dfp_leis_monitoradas_select` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND ( SELECT app.eh_chefia() AS eh_chefia))` |  |
| `public.dfp_leis_monitoradas` | `dfp_leis_monitoradas_update` | permissive | UPDATE | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND ( SELECT app.eh_admin() AS eh_admin))` | `( SELECT app.eh_admin() AS eh_admin)` |
| `public.dfp_leis_monitoradas` | `dfp_leis_monitoradas_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_tabela_valores` | `dfp_tabela_valores_select` | permissive | SELECT | authenticated | `(tenant_id = ( SELECT app.tenant_atual() AS tenant_atual))` |  |
| `public.tenant_lei_dispositivos` | `tenant_lei_dispositivos_alterar` | permissive | UPDATE | authenticated | `app.eh_admin_do_tenant(tenant_id)` | `app.eh_admin_do_tenant(tenant_id)` |
| `public.tenant_lei_dispositivos` | `tenant_lei_dispositivos_apagar` | permissive | DELETE | authenticated | `app.eh_admin_do_tenant(tenant_id)` |  |
| `public.tenant_lei_dispositivos` | `tenant_lei_dispositivos_gravar` | permissive | INSERT | authenticated |  | `app.eh_admin_do_tenant(tenant_id)` |
| `public.tenant_lei_dispositivos` | `tenant_lei_dispositivos_ler` | permissive | SELECT | authenticated | `(( SELECT is_platform_admin() AS is_platform_admin) OR ((tenant_id = ( SELECT get_my_tenant_id() AS get_my_tenant_id)) AND ((status_validacao = 'ativo'::text) OR (( SELECT get_my_role() AS get_my_role) = ANY (ARRAY['admin_municipio'::text, 'diretor'::text, 'coordenador'::text])))))` |  |
| `public.tenant_lei_dispositivos` | `tenant_lei_dispositivos_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.tenant_leis` | `tenant_leis_alterar` | permissive | UPDATE | authenticated | `app.eh_admin_do_tenant(tenant_id)` | `app.eh_admin_do_tenant(tenant_id)` |
| `public.tenant_leis` | `tenant_leis_apagar` | permissive | DELETE | authenticated | `(app.eh_admin_do_tenant(tenant_id) AND (status_validacao <> 'ativa'::text))` |  |
| `public.tenant_leis` | `tenant_leis_gravar` | permissive | INSERT | authenticated |  | `app.eh_admin_do_tenant(tenant_id)` |
| `public.tenant_leis` | `tenant_leis_ler` | permissive | SELECT | authenticated | `(( SELECT is_platform_admin() AS is_platform_admin) OR ((tenant_id = ( SELECT get_my_tenant_id() AS get_my_tenant_id)) AND ((status_validacao = 'ativa'::text) OR (( SELECT get_my_role() AS get_my_role) = ANY (ARRAY['admin_municipio'::text, 'diretor'::text, 'coordenador'::text])))))` |  |
| `public.tenant_leis` | `tenant_leis_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_atividades_externas` | `dfp_atividades_externas_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (servidor_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual))))` |  |
| `public.dfp_coordenacoes` | `dfp_coordenacoes_select` | permissive | SELECT | authenticated | `(tenant_id = ( SELECT app.tenant_atual() AS tenant_atual))` |  |
| `public.dfp_disponibilidade` | `dfp_disponibilidade_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (servidor_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual))))` |  |
| `public.dfp_disponibilidade` | `dfp_disponibilidade_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_disponibilidade_dias` | `dfp_disponibilidade_dias_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (servidor_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual))))` |  |
| `public.dfp_disponibilidade_dias` | `dfp_disponibilidade_dias_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_disponibilidade_dias` | `dfp_disponibilidade_dias_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_escala_alocacoes` | `dfp_escala_alocacoes_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (EXISTS ( SELECT 1 FROM dfp_escala_turnos t WHERE ((t.id = dfp_escala_alocacoes.turno_id) AND app.escala_pode_ver(t.escala_id)))))` |  |
| `public.dfp_escala_alocacoes` | `dfp_escala_alocacoes_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_escala_alocacoes` | `dfp_escala_alocacoes_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_escala_trocas` | `dfp_escala_trocas_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND ((solicitante_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual)) OR (colega_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual)) OR ( SELECT app.eh_chefia() AS eh_chefia)))` |  |
| `public.dfp_escala_trocas` | `dfp_escala_trocas_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_escala_trocas` | `dfp_escala_trocas_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_escala_turnos` | `dfp_escala_turnos_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND app.escala_pode_ver(escala_id))` |  |
| `public.dfp_escala_turnos` | `dfp_escala_turnos_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_escala_turnos` | `dfp_escala_turnos_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_escalas` | `dfp_escalas_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND app.escala_pode_ver(id))` |  |
| `public.dfp_escalas` | `dfp_escalas_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_escalas` | `dfp_escalas_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_ferias` | `dfp_ferias_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (servidor_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual))))` |  |
| `public.dfp_ferias` | `dfp_ferias_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_ferias` | `dfp_ferias_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_ferias_bloqueios` | `dfp_ferias_bloqueios_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND true)` |  |
| `public.dfp_ferias_bloqueios` | `dfp_ferias_bloqueios_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_ferias_bloqueios` | `dfp_ferias_bloqueios_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_servidores` | `dfp_servidores_select` | permissive | SELECT | authenticated | `(tenant_id = ( SELECT app.tenant_atual() AS tenant_atual))` |  |
| `public.dfp_servidores` | `dfp_servidores_sandbox` | restrictive | SELECT | authenticated | `((NOT ( SELECT is_sandbox_user() AS is_sandbox_user)) OR (auth_user_id = auth.uid()))` |  |
| `public.dfp_alvos` | `dfp_alvos_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND true)` |  |
| `public.dfp_alvos` | `dfp_alvos_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('dossie_reincidencia'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('dossie_reincidencia'::text) AS current_tenant_has_feature)` |
| `public.dfp_alvos` | `dfp_alvos_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_campanhas` | `dfp_campanhas_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND ( SELECT app.eh_chefia() AS eh_chefia))` |  |
| `public.dfp_campanhas` | `dfp_campanhas_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('roteirizacao_campanhas'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('roteirizacao_campanhas'::text) AS current_tenant_has_feature)` |
| `public.dfp_campanhas` | `dfp_campanhas_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_demandas` | `dfp_demandas_delete` | permissive | DELETE | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND ( SELECT app.eh_admin() AS eh_admin))` |  |
| `public.dfp_demandas` | `dfp_demandas_insert` | permissive | INSERT | authenticated |  | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (fiscal_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual))))` |
| `public.dfp_demandas` | `dfp_demandas_select` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_gestor_geral() AS eh_gestor_geral) OR ((( SELECT app.papel_atual() AS papel_atual) = 'coordenador'::text) AND ((coordenacao = ( SELECT app.coord_atual() AS coord_atual)) OR (criado_por = ( SELECT app.servidor_id_atual() AS servidor_id_atual)))) OR (fiscal_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual))))` |  |
| `public.dfp_demandas` | `dfp_demandas_update` | permissive | UPDATE | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_gestor_geral() AS eh_gestor_geral) OR ((( SELECT app.papel_atual() AS papel_atual) = 'coordenador'::text) AND ((coordenacao = ( SELECT app.coord_atual() AS coord_atual)) OR (criado_por = ( SELECT app.servidor_id_atual() AS servidor_id_atual)))) OR (fiscal_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual))))` | `(tenant_id = ( SELECT app.tenant_atual() AS tenant_atual))` |
| `public.dfp_demandas` | `dfp_demandas_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` |
| `public.dfp_demandas` | `dfp_demandas_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_revistorias` | `dfp_revistorias_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (fiscal_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual))))` |  |
| `public.dfp_revistorias` | `dfp_revistorias_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` |
| `public.dfp_revistorias` | `dfp_revistorias_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_documentos` | `dfp_documentos_select` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (fiscal_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual))))` |  |
| `public.dfp_documentos` | `dfp_documentos_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` |
| `public.dfp_documentos` | `dfp_documentos_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_numeracao_reservas` | `dfp_reservas_select` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (servidor_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual))))` |  |
| `public.dfp_numeracao_reservas` | `dfp_numeracao_reservas_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` |
| `public.dfp_numeracao_reservas` | `dfp_numeracao_reservas_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_verificacoes_assinatura` | `dfp_verificacoes_assinatura_select` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (EXISTS ( SELECT 1 FROM dfp_documentos d WHERE ((d.id = dfp_verificacoes_assinatura.documento_id) AND (d.fiscal_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual)))))))` |  |
| `public.dfp_verificacoes_assinatura` | `dfp_verificacoes_assinatura_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` |
| `public.dfp_verificacoes_assinatura` | `dfp_verificacoes_assinatura_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_ciencias` | `dfp_ciencias_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (registrado_por = ( SELECT app.servidor_id_atual() AS servidor_id_atual)) OR (EXISTS ( SELECT 1 FROM dfp_documentos o WHERE ((o.id = dfp_ciencias.documento_id) AND (o.fiscal_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual)))))))` |  |
| `public.dfp_ciencias` | `dfp_ciencias_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('ciencia_revistoria'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('ciencia_revistoria'::text) AS current_tenant_has_feature)` |
| `public.dfp_ciencias` | `dfp_ciencias_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_comunicacoes` | `dfp_comunicacoes_select` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (servidor_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual))))` |  |
| `public.dfp_comunicacoes` | `dfp_comunicacoes_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` |
| `public.dfp_comunicacoes` | `dfp_comunicacoes_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_comunicacoes_eventos` | `dfp_comunicacoes_eventos_select` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (EXISTS ( SELECT 1 FROM dfp_comunicacoes c WHERE ((c.id = dfp_comunicacoes_eventos.comunicacao_id) AND (c.servidor_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual)))))))` |  |
| `public.dfp_comunicacoes_eventos` | `dfp_comunicacoes_eventos_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` |
| `public.dfp_comunicacoes_eventos` | `dfp_comunicacoes_eventos_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_entregas` | `dfp_entregas_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (registrado_por = ( SELECT app.servidor_id_atual() AS servidor_id_atual)) OR (EXISTS ( SELECT 1 FROM dfp_documentos o WHERE ((o.id = dfp_entregas.documento_id) AND (o.fiscal_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual)))))))` |  |
| `public.dfp_entregas` | `dfp_entregas_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` |
| `public.dfp_entregas` | `dfp_entregas_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_auto_cobranca` | `dfp_auto_cobranca_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (EXISTS ( SELECT 1 FROM dfp_documentos d WHERE ((d.id = dfp_auto_cobranca.documento_id) AND (d.fiscal_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual)))))))` |  |
| `public.dfp_auto_cobranca` | `dfp_auto_cobranca_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` |
| `public.dfp_auto_cobranca` | `dfp_auto_cobranca_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_auto_constituicao` | `dfp_auto_constituicao_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (EXISTS ( SELECT 1 FROM dfp_documentos d WHERE ((d.id = dfp_auto_constituicao.documento_id) AND (d.fiscal_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual)))))))` |  |
| `public.dfp_auto_constituicao` | `dfp_auto_constituicao_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` |
| `public.dfp_auto_constituicao` | `dfp_auto_constituicao_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_auto_impedimentos` | `dfp_auto_impedimentos_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND ( SELECT app.eh_chefia() AS eh_chefia))` |  |
| `public.dfp_auto_impedimentos` | `dfp_auto_impedimentos_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` |
| `public.dfp_auto_impedimentos` | `dfp_auto_impedimentos_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_auto_revelia` | `dfp_auto_revelia_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (EXISTS ( SELECT 1 FROM dfp_documentos d WHERE ((d.id = dfp_auto_revelia.documento_id) AND (d.fiscal_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual)))))))` |  |
| `public.dfp_auto_revelia` | `dfp_auto_revelia_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('contencioso'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('contencioso'::text) AS current_tenant_has_feature)` |
| `public.dfp_auto_revelia` | `dfp_auto_revelia_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_auto_revisoes` | `dfp_auto_revisoes_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (EXISTS ( SELECT 1 FROM dfp_documentos d WHERE ((d.id = dfp_auto_revisoes.documento_id) AND (d.fiscal_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual)))))))` |  |
| `public.dfp_auto_revisoes` | `dfp_auto_revisoes_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('contencioso'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('contencioso'::text) AS current_tenant_has_feature)` |
| `public.dfp_auto_revisoes` | `dfp_auto_revisoes_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_auto_sujeito` | `dfp_auto_sujeito_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND ( SELECT app.eh_chefia() AS eh_chefia))` |  |
| `public.dfp_auto_sujeito` | `dfp_auto_sujeito_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` |
| `public.dfp_auto_sujeito` | `dfp_auto_sujeito_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_auto_valor` | `dfp_auto_valor_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (EXISTS ( SELECT 1 FROM dfp_documentos d WHERE ((d.id = dfp_auto_valor.documento_id) AND (d.fiscal_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual)))))))` |  |
| `public.dfp_auto_valor` | `dfp_auto_valor_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('campo_core'::text) AS current_tenant_has_feature)` |
| `public.dfp_auto_valor` | `dfp_auto_valor_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_contencioso` | `dfp_contencioso_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (EXISTS ( SELECT 1 FROM dfp_documentos o WHERE ((o.id = dfp_contencioso.documento_id) AND (o.fiscal_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual)))))))` |  |
| `public.dfp_contencioso` | `dfp_contencioso_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('contencioso'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('contencioso'::text) AS current_tenant_has_feature)` |
| `public.dfp_contencioso` | `dfp_contencioso_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_conectores` | `dfp_conectores_select` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND ( SELECT app.eh_admin() AS eh_admin))` |  |
| `public.dfp_conectores` | `dfp_conectores_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('api_webhooks'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('api_webhooks'::text) AS current_tenant_has_feature)` |
| `public.dfp_conectores` | `dfp_conectores_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_ecidade_contribuinte` | `dfp_ecidade_contribuinte_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND ( SELECT app.eh_chefia() AS eh_chefia))` |  |
| `public.dfp_ecidade_contribuinte` | `dfp_ecidade_contribuinte_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('integracao_ecidade'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('integracao_ecidade'::text) AS current_tenant_has_feature)` |
| `public.dfp_ecidade_contribuinte` | `dfp_ecidade_contribuinte_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_ecidade_mapa_infracao` | `dfp_ecidade_mapa_infracao_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND ( SELECT app.eh_chefia() AS eh_chefia))` |  |
| `public.dfp_ecidade_mapa_infracao` | `dfp_ecidade_mapa_infracao_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('integracao_ecidade'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('integracao_ecidade'::text) AS current_tenant_has_feature)` |
| `public.dfp_ecidade_mapa_infracao` | `dfp_ecidade_mapa_infracao_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_eventos_saida` | `dfp_eventos_saida_select` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND ( SELECT app.eh_admin() AS eh_admin))` |  |
| `public.dfp_eventos_saida` | `dfp_eventos_saida_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('api_webhooks'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('api_webhooks'::text) AS current_tenant_has_feature)` |
| `public.dfp_eventos_saida` | `dfp_eventos_saida_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_integracao_codigos` | `dfp_integracao_codigos_ler` | permissive | SELECT | authenticated | `true` |  |
| `public.dfp_integracao_eventos` | `dfp_integracao_eventos_ler` | permissive | SELECT | authenticated | `true` |  |
| `public.dfp_integracao_pendencia_tipos` | `dfp_integracao_pendencia_tipos_ler` | permissive | SELECT | authenticated | `true` |  |
| `public.dfp_integracao_pendencias` | `dfp_integracao_pendencias_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND ( SELECT app.eh_chefia() AS eh_chefia) AND ((sistema IS NULL) OR (sistema = 'GENERICO'::text) OR ((sistema = 'ECIDADE'::text) AND ( SELECT current_tenant_has_feature('integracao_ecidade'::text) AS current_tenant_has_feature)) OR ((sistema = 'SEI'::text) AND ( SELECT current_tenant_has_feature('integracao_sei'::text) AS current_tenant_has_feature))))` |  |
| `public.dfp_integracao_pendencias` | `dfp_integracao_pendencias_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_integracao_vinculos` | `dfp_integracao_vinculos_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND ( SELECT app.eh_chefia() AS eh_chefia) AND (((sistema = 'ECIDADE'::text) AND ( SELECT current_tenant_has_feature('integracao_ecidade'::text) AS current_tenant_has_feature)) OR ((sistema = 'SEI'::text) AND ( SELECT current_tenant_has_feature('integracao_sei'::text) AS current_tenant_has_feature))))` |  |
| `public.dfp_integracao_vinculos` | `dfp_integracao_vinculos_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_sei_comandos` | `dfp_sei_comandos_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND ( SELECT app.eh_chefia() AS eh_chefia))` |  |
| `public.dfp_sei_comandos` | `dfp_sei_comandos_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('integracao_sei'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('integracao_sei'::text) AS current_tenant_has_feature)` |
| `public.dfp_sei_comandos` | `dfp_sei_comandos_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_sei_documentos` | `dfp_sei_documentos_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND ( SELECT app.eh_chefia() AS eh_chefia))` |  |
| `public.dfp_sei_documentos` | `dfp_sei_documentos_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('integracao_sei'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('integracao_sei'::text) AS current_tenant_has_feature)` |
| `public.dfp_sei_documentos` | `dfp_sei_documentos_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_sei_presets` | `dfp_sei_presets_ler` | permissive | SELECT | authenticated | `true` |  |
| `public.dfp_sei_processo_documentos` | `dfp_sei_processo_documentos_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND ( SELECT app.eh_chefia() AS eh_chefia))` |  |
| `public.dfp_sei_processo_documentos` | `dfp_sei_processo_documentos_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('integracao_sei'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('integracao_sei'::text) AS current_tenant_has_feature)` |
| `public.dfp_sei_processo_documentos` | `dfp_sei_processo_documentos_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_sei_processos` | `dfp_sei_processos_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND ( SELECT app.eh_chefia() AS eh_chefia))` |  |
| `public.dfp_sei_processos` | `dfp_sei_processos_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('integracao_sei'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('integracao_sei'::text) AS current_tenant_has_feature)` |
| `public.dfp_sei_processos` | `dfp_sei_processos_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_prod_auto_motivos` | `dfp_prod_auto_motivos_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (EXISTS ( SELECT 1 FROM dfp_documentos d WHERE ((d.id = dfp_prod_auto_motivos.documento_id) AND (d.fiscal_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual)))))))` |  |
| `public.dfp_prod_auto_motivos` | `dfp_prod_auto_motivos_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_prod_auto_motivos` | `dfp_prod_auto_motivos_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_prod_banco` | `dfp_prod_banco_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND app.prod_pode_ver(servidor_id))` |  |
| `public.dfp_prod_banco` | `dfp_prod_banco_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_prod_banco` | `dfp_prod_banco_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_prod_calendario` | `dfp_prod_calendario_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND true)` |  |
| `public.dfp_prod_calendario` | `dfp_prod_calendario_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_prod_calendario` | `dfp_prod_calendario_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_prod_declaracoes` | `dfp_prod_declaracoes_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND app.prod_pode_ver(servidor_id))` |  |
| `public.dfp_prod_declaracoes` | `dfp_prod_declaracoes_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_prod_declaracoes` | `dfp_prod_declaracoes_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_prod_departamentos` | `dfp_prod_departamentos_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND true)` |  |
| `public.dfp_prod_departamentos` | `dfp_prod_departamentos_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_prod_departamentos` | `dfp_prod_departamentos_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_prod_designacoes` | `dfp_prod_designacoes_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (servidor_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual))))` |  |
| `public.dfp_prod_designacoes` | `dfp_prod_designacoes_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_prod_designacoes` | `dfp_prod_designacoes_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_prod_itens` | `dfp_prod_itens_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND true)` |  |
| `public.dfp_prod_itens` | `dfp_prod_itens_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_prod_itens` | `dfp_prod_itens_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_prod_lancamentos` | `dfp_prod_lancamentos_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND app.prod_pode_ver(servidor_id))` |  |
| `public.dfp_prod_lancamentos` | `dfp_prod_lancamentos_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_prod_lancamentos` | `dfp_prod_lancamentos_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_prod_mapa_assinaturas` | `dfp_prod_mapa_assinaturas_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (EXISTS ( SELECT 1 FROM dfp_prod_mapas m WHERE ((m.id = dfp_prod_mapa_assinaturas.mapa_id) AND app.prod_pode_ver(m.servidor_id)))))` |  |
| `public.dfp_prod_mapa_assinaturas` | `dfp_prod_mapa_assinaturas_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_prod_mapa_assinaturas` | `dfp_prod_mapa_assinaturas_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_prod_mapa_eventos` | `dfp_prod_mapa_eventos_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (EXISTS ( SELECT 1 FROM dfp_prod_mapas m WHERE ((m.id = dfp_prod_mapa_eventos.mapa_id) AND app.prod_pode_ver(m.servidor_id)))))` |  |
| `public.dfp_prod_mapa_eventos` | `dfp_prod_mapa_eventos_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_prod_mapa_eventos` | `dfp_prod_mapa_eventos_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_prod_mapas` | `dfp_prod_mapas_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND app.prod_pode_ver(servidor_id))` |  |
| `public.dfp_prod_mapas` | `dfp_prod_mapas_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_prod_mapas` | `dfp_prod_mapas_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_prod_permissoes` | `dfp_prod_permissoes_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (servidor_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual))))` |  |
| `public.dfp_prod_permissoes` | `dfp_prod_permissoes_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_prod_permissoes` | `dfp_prod_permissoes_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_prod_servidores` | `dfp_prod_servidores_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND true)` |  |
| `public.dfp_prod_servidores` | `dfp_prod_servidores_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_prod_servidores` | `dfp_prod_servidores_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_prod_tabelas` | `dfp_prod_tabelas_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND true)` |  |
| `public.dfp_prod_tabelas` | `dfp_prod_tabelas_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('escalas_ferias'::text) AS current_tenant_has_feature)` |
| `public.dfp_prod_tabelas` | `dfp_prod_tabelas_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_apreensao_itens` | `dfp_apreensao_itens_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND true)` |  |
| `public.dfp_apreensao_itens` | `dfp_apreensao_itens_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('apreensao_deposito'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('apreensao_deposito'::text) AS current_tenant_has_feature)` |
| `public.dfp_apreensao_itens` | `dfp_apreensao_itens_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_apreensoes` | `dfp_apreensoes_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND true)` |  |
| `public.dfp_apreensoes` | `dfp_apreensoes_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('apreensao_deposito'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('apreensao_deposito'::text) AS current_tenant_has_feature)` |
| `public.dfp_apreensoes` | `dfp_apreensoes_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_custodia_eventos` | `dfp_custodia_eventos_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND true)` |  |
| `public.dfp_custodia_eventos` | `dfp_custodia_eventos_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('apreensao_deposito'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('apreensao_deposito'::text) AS current_tenant_has_feature)` |
| `public.dfp_custodia_eventos` | `dfp_custodia_eventos_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_lacres` | `dfp_lacres_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND true)` |  |
| `public.dfp_lacres` | `dfp_lacres_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('apreensao_deposito'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('apreensao_deposito'::text) AS current_tenant_has_feature)` |
| `public.dfp_lacres` | `dfp_lacres_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_portal_envios` | `dfp_portal_envios_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (EXISTS ( SELECT 1 FROM dfp_documentos o WHERE ((o.id = dfp_portal_envios.documento_id) AND (o.fiscal_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual)))))))` |  |
| `public.dfp_portal_envios` | `dfp_portal_envios_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('portal_autorregularizacao'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('portal_autorregularizacao'::text) AS current_tenant_has_feature)` |
| `public.dfp_portal_envios` | `dfp_portal_envios_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_portal_tokens` | `dfp_portal_tokens_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_chefia() AS eh_chefia) OR (criado_por = ( SELECT app.servidor_id_atual() AS servidor_id_atual))))` |  |
| `public.dfp_portal_tokens` | `dfp_portal_tokens_modulo` | restrictive | ALL | authenticated | `( SELECT current_tenant_has_feature('portal_autorregularizacao'::text) AS current_tenant_has_feature)` | `( SELECT current_tenant_has_feature('portal_autorregularizacao'::text) AS current_tenant_has_feature)` |
| `public.dfp_portal_tokens` | `dfp_portal_tokens_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_auditoria` | `dfp_auditoria_select` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (( SELECT app.eh_gestor_geral() AS eh_gestor_geral) OR (servidor_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual))))` |  |
| `public.dfp_auditoria` | `dfp_auditoria_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |
| `public.dfp_notificacoes` | `dfp_notificacoes_ler` | permissive | SELECT | authenticated | `((tenant_id = ( SELECT app.tenant_atual() AS tenant_atual)) AND (servidor_id = ( SELECT app.servidor_id_atual() AS servidor_id_atual)))` |  |
| `public.dfp_notificacoes` | `dfp_notificacoes_sandbox` | restrictive | SELECT | authenticated | `(NOT ( SELECT is_sandbox_user() AS is_sandbox_user))` |  |

## 5. Funções do esquema `public` (RPCs expostas pela API)

Colunas: **SD** = SECURITY DEFINER; **search_path** = configuração fixa da função; **anon / auth / srv** = quem pode executar (`anon`, `authenticated`, `service_role`); **app** = chamada por `app/index.html` ou `app/integracoes.js`; **servidor** = citada pelas Edge Functions ou pelo agente.

| Área | Função (argumentos) | SD | Volatilidade | search_path | anon | auth | srv | app | servidor |
|---|---|---|---|---|---|---|---|---|---|
| SEI | `dfp_sei_capacidades()` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| SEI | `dfp_sei_consulta_resultado(p_consulta_id uuid)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| SEI | `dfp_sei_consultar_processo(p_numero text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| SEI | `dfp_sei_documento(p_documento_id text)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| SEI | `dfp_sei_informar_processo(p_documento_id text, p_protocolo text, p_extra jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| SEI | `dfp_sei_manual_concluir(p_comando_id bigint, p_observacao text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| SEI | `dfp_sei_pacote(p_documento_id text)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| SEI | `dfp_sei_pendentes(p_limite integer)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| SEI | `dfp_sei_solicitar_assinatura(p_documento_id text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| SEI | `dfp_sei_validar_numero(p_numero text)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_aprovar_fingerprints(p_conector text, p_justificativa text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_definir_ativo(p_id text, p_ativo boolean)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_descartar_evento(p_id bigint, p_motivo text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_ecidade_mapa_listar(p_conector text)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_ecidade_mapa_remover(p_id bigint, p_motivo text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_ecidade_mapa_salvar(p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_homologar_conector(p_conector text, p_ata jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_integracao_painel(p_conector text)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_prod_banco_saldo_inicial(p_servidor_id text, p_saldo numeric, p_motivo text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| administração | `dfp_admin_prod_calendario_remover(p_data date)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| administração | `dfp_admin_prod_calendario_salvar(p_data date, p_tipo text, p_descricao text, p_ato text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| administração | `dfp_admin_prod_departamento(p_departamento text, p_diretor_id text, p_secretario_id text, p_ato text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| administração | `dfp_admin_prod_parametros(p_parametros jsonb, p_vigencia date)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| administração | `dfp_admin_prod_servidor(p_servidor_id text, p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| administração | `dfp_admin_prod_tabela_salvar(p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| administração | `dfp_admin_reaplicar_retorno(p_entrada_id bigint)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_regerar_evento(p_id bigint)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_remover_coordenacao(p_nome text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_reprocessar_evento(p_id bigint)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_resolver_pendencia(p_id bigint, p_acao text, p_dados jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_retomar_conector(p_conector text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_rotacionar_segredo(p_conector text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_salvar_chave_sei(p_conector text, p_chave text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_salvar_cobranca(p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_salvar_conector(p jsonb, p_segredo text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_salvar_coordenacao(p_nome text, p_nome_antigo text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_salvar_preferencias(p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_salvar_servidor(p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_salvar_tenant(p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_sei_descoberta(p_conector text)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_sei_importar_feriados(p_conector text, p_datas text[])` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_servidor_sei(p_servidor text, p_sigla text, p_id_usuario text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `dfp_admin_solicitar_diagnostico(p_conector text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| administração | `plataforma_modulos(p_tenant uuid)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| administração | `plataforma_municipios()` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| apoio às políticas / comercial | `current_tenant_has_feature(p_feature text)` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| apoio às políticas / comercial | `get_my_entitlements()` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| apoio às políticas / comercial | `get_my_role()` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| apoio às políticas / comercial | `get_my_tenant_id()` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| apoio às políticas / comercial | `is_platform_admin()` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| apoio às políticas / comercial | `is_sandbox_user()` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| apoio às políticas / comercial | `is_tenant_active(p_tenant uuid)` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| apoio às políticas / comercial | `tenant_has_feature(p_tenant uuid, p_feature text)` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| auto e cobrança | `dfp_auto_impedimento(p_documento_id text, p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| auto e cobrança | `dfp_auto_registrar_revelia(p_documento_id text, p_data date, p_referencia text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| auto e cobrança | `dfp_auto_revisar(p_documento_id text, p_acao text, p_valor numeric, p_texto text, p_documento_sei text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| auto e cobrança | `dfp_auto_revisar(p_documento_id text, p_acao text, p_valor numeric, p_texto text, p_documento_sei text, p_classificacao_art5 text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| auto e cobrança | `dfp_auto_situacao(p_documento_id text)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| auto e cobrança | `dfp_auto_sujeito_confirmar(p_documento_id text, p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| auto e cobrança | `dfp_auto_valor_confirmar(p_documento_id text, p_valor numeric, p_memoria jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| auto e cobrança | `dfp_cobranca_atualizar(p_documento_id text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| auto e cobrança | `dfp_cobranca_parametros()` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| auto e cobrança | `dfp_cobranca_registrar(p_documento_id text, p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| auto e cobrança | `dfp_contencioso_ciencia_decisao(p_id uuid, p_data date, p_meio text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| auto e cobrança | `dfp_contencioso_cientificar_agravamento(p_id uuid, p_data date, p_referencia text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| auto e cobrança | `dfp_contencioso_conhecimento(p_id uuid, p_conhecida boolean, p_texto text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| auto e cobrança | `dfp_contencioso_decidir(p_id uuid, p_resultado text, p_texto text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| auto e cobrança | `dfp_contencioso_decidir(p_id uuid, p_resultado text, p_texto text, p_valor_resultante numeric, p_documento_sei text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| auto e cobrança | `dfp_contencioso_lancar(p_documento_id text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| auto e cobrança | `dfp_contencioso_painel()` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| auto e cobrança | `dfp_contencioso_reexame(p_id uuid, p_confirma boolean, p_texto text, p_valor numeric)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| auto e cobrança | `dfp_contencioso_registrar(p_documento_id text, p_protocolo text, p_data date, p_protocolado_em_origem date)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| auto e cobrança | `dfp_contencioso_valor_resultante(p_id uuid, p_valor numeric, p_texto text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| entrega e ciência | `dfp_ciencia_abrir_renovacao(p_documento_id text, p_motivo text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| entrega e ciência | `dfp_ciencia_comparecimento(p_documento_id text, p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| entrega e ciência | `dfp_ciencia_declaracoes_vigentes()` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| entrega e ciência | `dfp_ciencia_regra_previa(p_tipo text, p_cnpj text, p_informativa boolean, p_natureza text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| entrega e ciência | `dfp_ciencia_relatorio_nao_vigentes()` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| entrega e ciência | `dfp_entrega_ar(p_documento_id text, p_evento text, p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| entrega e ciência | `dfp_entrega_decisao_chefia(p_documento_id text, p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| entrega e ciência | `dfp_entrega_diligencia(p_documento_id text, p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| entrega e ciência | `dfp_entrega_edital(p_documento_id text, p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| entrega e ciência | `dfp_entrega_edital_autorizar(p_documento_id text, p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| entrega e ciência | `dfp_entrega_presencial(p_documento_id text, p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| entrega e ciência | `dfp_entrega_recusa(p_documento_id text, p_subsidiario text, p_circunstancias text, p_tipo text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| entrega e ciência | `dfp_entrega_situacao(p_documento_id text)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| entrega e ciência | `dfp_entrega_tentativa(p_documento_id text, p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| entrega e ciência | `dfp_entrega_teor_qr(p_documento_id text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| entrega e ciência | `dfp_entrega_via_arquivada(p_documento_id text, p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| entrega e ciência | `dfp_entrega_whatsapp(p_documento_id text, p_telefone text, p_origem jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| entrega e ciência | `dfp_entregas_pendentes()` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| escalas (2.15) | `dfp_escala_cobertura(p_mes text, p_departamento text)` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| escalas (2.15) | `dfp_escala_copiar(p_escala uuid, p_competencia text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| escalas (2.15) | `dfp_escala_criar(p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| escalas (2.15) | `dfp_escala_listar(p_mes text)` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| escalas (2.15) | `dfp_escala_minha(p_mes text)` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| escalas (2.15) | `dfp_escala_publicar(p_escala uuid)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| escalas (2.15) | `dfp_escala_realizado(p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| escalas (2.15) | `dfp_escala_repetir_semanal(p_turno uuid, p_ate date, p_confirmar_alertas boolean)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| escalas (2.15) | `dfp_escala_rodizio(p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| escalas (2.15) | `dfp_escala_troca_decidir(p_troca uuid, p_aprovar boolean, p_motivo text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| escalas (2.15) | `dfp_escala_troca_pedir(p_alocacao uuid, p_colega text, p_motivo text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| escalas (2.15) | `dfp_escala_troca_responder(p_troca uuid, p_aceitar boolean)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| escalas (2.15) | `dfp_escala_turno_cancelar(p_turno uuid, p_motivo text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| escalas (2.15) | `dfp_escala_turno_salvar(p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| férias | `dfp_ferias_alertas_simular(p_data date)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| férias | `dfp_ferias_bloquear(p_inicio date, p_fim date, p_motivo text, p_coord text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| férias | `dfp_ferias_calendario(p_de date, p_ate date, p_coord text)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| férias | `dfp_ferias_cancelar(p_id uuid)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| férias | `dfp_ferias_decidir(p_id uuid, p_aprovar boolean, p_justificativa text, p_quebra text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| férias | `dfp_ferias_definir_limite(p_coord text, p_max integer, p_pct integer)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| férias | `dfp_ferias_desbloquear(p_id uuid)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| férias | `dfp_ferias_registrar(p_servidor text, p_inicio date, p_fim date)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| férias | `dfp_ferias_solicitar(p_inicio date, p_fim date)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| integrações | `dfp_ecidade_guia_implantacao(p_ate date)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| integrações | `dfp_fila_reservar_eventos(p_lote integer)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| núcleo do app | `dfp_anexar_pdf_assinado(p_documento_id text, p_pdf_path text, p_hash_sha256 text)` | sim | volátil | `search_path=""` | não | não | sim |  |  |
| núcleo do app | `dfp_apreensao_registrar(p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_assinatura_demo(p_documento_id text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_calcular_vencimento(p_dias integer, p_inicio date)` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| núcleo do app | `dfp_campanha_criar(p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_cancelar_documento(p_documento_id text, p_motivo text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| núcleo do app | `dfp_cancelar_documento(p_documento_id text, p_motivo text, p_classificacao_art5 text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| núcleo do app | `dfp_custodia_painel()` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_custodia_registrar(p_apreensao uuid, p_tipo text, p_termo text, p_recebedor text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_definir_disponibilidade(p_servidor text, p_status text, p_ate date, p_obs text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_documento_detalhe(p_id text)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_documento_integracoes(p_documento_id text)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_documentos_consulta(p jsonb)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_documentos_estatisticas(p jsonb)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_documentos_mesmo_alvo(p jsonb)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_documentos_proximas_acoes()` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_dossie(p_alvo uuid, p_cnpj text, p_inscricao text, p_endereco text)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_edital_extrato(p_tipo text, p_desde date)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_emitir_documento(p_doc jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_historico_contribuinte(p_cnpj text, p_inscricao text, p_razao text)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_intimacoes_do_alvo(p_cnpj text, p_inscricao text, p_razao text)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_inutilizar_faixas_vencidas(p_dias integer)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| núcleo do app | `dfp_inutilizar_reserva(p_reserva_id uuid, p_motivo text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| núcleo do app | `dfp_lacre_atualizar(p_id uuid, p_status text, p_motivo text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_lacre_registrar(p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_meu_perfil()` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_notificacoes_marcar_lidas()` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_notificacoes_minhas()` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_painel_fiscais(p jsonb)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_painel_indicadores(p jsonb)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_pii_ler(p_entrega_id uuid, p_motivo text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| núcleo do app | `dfp_produtividade(p_mes text)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_rebalancear_demandas(p_ids text[], p_destino text, p_motivo text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_registrar_atividade_externa(p_data date, p_descricao text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_registrar_auditoria(p_acao text, p_entidade_tipo text, p_entidade_id text, p_detalhes jsonb, p_contexto jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_registrar_ciencia(p_documento_id text, p_meio text, p_data date, p_detalhes jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_registrar_comunicacao(p_documento_id text, p_canal text, p_destinatario text, p_status text, p_detalhes jsonb)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_registrar_revistoria(p_documento_id text, p_status text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_relatorio_talao(p_ano integer)` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| núcleo do app | `dfp_reservar_talao(p_tipo text, p_qtd integer, p_dispositivo_id text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_salvar_demanda(p_demanda jsonb, p_versao_esperada integer)` | não | volátil | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_servidor_definir_departamento(p_servidor_id text, p_fiscalizacao text, p_motivo text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_validar_atividade_externa(p_id uuid, p_aprovar boolean)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| núcleo do app | `dfp_validar_documento(p_numero text, p_codigo text, p_ip text, p_municipio text)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| núcleo do app | `dfp_valor_vigente(p_codigo text, p_data date)` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| núcleo do app | `dfp_verificar_cadeia_auditoria(p_limite integer)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| portal público | `dfp_portal_arquivo(p_id uuid)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| portal público | `dfp_portal_ativar(p_documento_id text, p_token text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| portal público | `dfp_portal_consultar(p_token text)` | sim | estável | `search_path=""` | sim | sim | sim | sim |  |
| portal público | `dfp_portal_decidir(p_envio uuid, p_deferir boolean, p_parecer text)` | sim | volátil | `search_path=""` | não | sim | sim | sim |  |
| portal público | `dfp_portal_enviar(p_token text, p_tipo text, p_mensagem text, p_contato text, p_dias integer, p_arquivos jsonb)` | sim | volátil | `search_path=""` | sim | sim | sim | sim |  |
| portal público | `dfp_portal_fila(p_status text)` | sim | estável | `search_path=""` | não | sim | sim | sim |  |
| produtividade (2.15) | `dfp_prod_acessos(p_departamento text)` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_apurar(p_servidor_id text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_art10_cancelar(p_lancamento_id bigint, p_motivo text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_art10_lancar(p_servidor_id text, p_mes text, p_pontos numeric, p_relatorio text, p_evidencia jsonb)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_banco(p_servidor_id text)` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_calendario(p_ano integer)` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_classificar_auto(p_documento_id text, p_classificacao text, p_fundamento text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_config(p_mes text)` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_declaracao_cancelar(p_id uuid)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_declarar(p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_designacao_encerrar(p_id uuid, p_fim date, p_motivo text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_designacao_salvar(p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_designacoes(p_servidor_id text)` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_designar_validador(p_mapa_id uuid, p_validador text, p_motivo text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_exportar_dp(p_mes text, p_departamento text)` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_item_decidir(p_lancamento_id bigint, p_aceitar boolean, p_motivo text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_mapa(p_mapa_id uuid)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_mapa_contestar(p_mapa_id uuid, p_motivo text, p_lancamentos bigint[])` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_mapa_devolver(p_mapa_id uuid, p_motivo text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_mapa_enviar(p_mes text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_mapa_validar(p_mapa_id uuid)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_mapas_preparar(p_mes text, p_mapa_ids uuid[])` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_mapas_registrar_pdf(p jsonb)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_meu_mapa(p_mes text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_painel(p_mes text, p_departamento text)` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_pendencias()` | sim | estável | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_permissao_conceder(p_servidor_id text, p_permissao text, p_coordenacao text, p_ato text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_permissao_revogar(p_id uuid, p_motivo text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| produtividade (2.15) | `dfp_prod_remeter_dp(p_mes text, p_referencia text, p_departamento text)` | sim | volátil | `search_path=""` | não | sim | sim |  |  |
| serviço (Edge Functions / agendador) | `dfp_srv_ancora_diaria(p_dia date)` | sim | volátil | `search_path=""` | não | não | sim |  |  |
| serviço (Edge Functions / agendador) | `dfp_srv_ciencia_acesso(p_token_prefixo text, p_ip text, p_acao text)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_ciencia_assinada(p_token_sha256 text, p_dados jsonb)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_ciencia_eletronica(p_token_sha256 text, p_acao text, p_dados jsonb)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_ciencia_email(p_documento_id text, p_evento_id bigint)` | sim | volátil | `search_path=""` | não | não | sim |  |  |
| serviço (Edge Functions / agendador) | `dfp_srv_ciencias_tacitas(p_data date)` | sim | volátil | `search_path=""` | não | não | sim |  |  |
| serviço (Edge Functions / agendador) | `dfp_srv_comprovante_dados(p_numero text, p_codigo text, p_municipio text)` | sim | estável | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_comprovante_registrar(p_ciencia_id uuid, p_path text, p_sha256 text, p_modelo text)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_conector_pausar(p_conector text, p_motivo text)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_config_ciencia_pendente()` | sim | volátil | `search_path=""` | não | não | sim |  |  |
| serviço (Edge Functions / agendador) | `dfp_srv_eletronico_sem_confirmacao(p_data date)` | sim | volátil | `search_path=""` | não | não | sim |  |  |
| serviço (Edge Functions / agendador) | `dfp_srv_email_destino_checar(p_documento_id text, p_destino text, p_origem jsonb, p_por text)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_entrega_email(p_documento_id text, p_comunicacao_id bigint, p_token_sha256 text, p_destino text, p_origem jsonb, p_por text)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_ferias_alertas(p_data date)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_ferias_ci(p_id uuid)` | sim | estável | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_ferias_ci_pdf(p_id uuid, p_path text, p_sha256 text)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_fila_ack(p_conector text, p_itens jsonb)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_fila_pull(p_conector text, p_limite integer)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_integracao_autenticar(p_conector text)` | sim | estável | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_integracao_diagnostico(p_conector text, p_resultado jsonb)` | sim | volátil | `search_path=""` | não | não | sim |  |  |
| serviço (Edge Functions / agendador) | `dfp_srv_integracao_envelope(p_evento_id bigint)` | sim | estável | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_integracao_pdf(p_conector text, p_documento_id text, p_papel text)` | sim | estável | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_integracao_relogio(p_conector text, p_desvio_s integer)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_integracao_retorno(p_conector text, p_envelope jsonb)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_integracao_rotina()` | sim | volátil | `search_path=""` | não | não | sim |  |  |
| serviço (Edge Functions / agendador) | `dfp_srv_nonce_registrar(p_conector text, p_nonce text)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_notificacao_email(p_id uuid, p_status text)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_pii_anonimizar()` | sim | volátil | `search_path=""` | não | não | sim |  |  |
| serviço (Edge Functions / agendador) | `dfp_srv_prod_mapa_assinatura(p_auth_uid uuid, p_mapa_id uuid, p_papel text, p_pdf_path text, p_hash_sha256 text, p_hash_base_sha256 text, p_status text, p_resultado jsonb, p_assinante text, p_data_assinatura timestamp with time zone, p_nivel text)` | sim | volátil | `search_path=""` | não | não | sim |  |  |
| serviço (Edge Functions / agendador) | `dfp_srv_prod_mapa_dados(p_mapa_id uuid)` | sim | estável | `search_path=""` | não | não | sim |  |  |
| serviço (Edge Functions / agendador) | `dfp_srv_prod_mapa_validar(p_numero text, p_codigo text)` | sim | estável | `search_path=""` | não | não | sim |  |  |
| serviço (Edge Functions / agendador) | `dfp_srv_prod_rotina(p_data date)` | sim | volátil | `search_path=""` | não | não | sim |  |  |
| serviço (Edge Functions / agendador) | `dfp_srv_qsa_demo(p_tenant text, p_cnpj text)` | sim | estável | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_recebedor_prova(p_auth_uid uuid, p_documento_id text, p_tipo text, p_cpf text, p_resultado jsonb)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_recebedor_prova_token(p_token_sha256 text, p_cpf text, p_resultado jsonb)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_registrar_assinatura(p_auth_uid uuid, p_documento_id text, p_pdf_path text, p_hash_sha256 text, p_status text, p_resultado jsonb, p_assinante text, p_data_assinatura timestamp with time zone, p_nivel text)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_sei_assinatura(p_conector text, p jsonb)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_sei_assinatura(p_tenant text, p_documento_id text, p_protocolo text, p_assinante text, p_assinado_em timestamp with time zone)` | sim | volátil | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_sei_chave(p_conector text)` | sim | estável | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_tem_modulo(p_slug text, p_feature text)` | sim | estável | `search_path=""` | não | não | sim |  | sim |
| serviço (Edge Functions / agendador) | `dfp_srv_token_ciencia_dados(p_token_sha256 text)` | sim | estável | `search_path=""` | não | não | sim |  | sim |

## 6. Funções do esquema `app` (internas: não expostas pela API)

O esquema `app` guarda as regras chamadas pelas RPCs e pelas políticas (`app.tenant_atual()`, `app.exigir_servidor()`, `app.tem_modulo()`…). `authenticated` só tem `USAGE` no esquema e `EXECUTE` nas funções que as políticas precisam.

| Função (argumentos) | SD | Volatilidade | De gatilho | auth executa |
|---|---|---|---|---|
| `app.alocar_numeros(p_tenant text, p_serie text, p_ano integer, p_qtd integer)` | sim | volátil | não | sim |
| `app.alvo_resolver(p_tenant text, p_doc text, p_insc text, p_razao text, p_end text, p_lat double precision, p_lng double precision)` | sim | volátil | não | não |
| `app.apos_diligencia(p_documento_id text)` | sim | volátil | não | não |
| `app.arquivo_ciencia_ok(p_tenant text, p_path text, p_sha text, p_dono text, p_documento text)` | sim | estável | não | não |
| `app.ato_nivel_ok(p_tenant text)` | sim | estável | não | sim |
| `app.auditar(p_acao text, p_entidade_tipo text, p_entidade_id text, p_detalhes jsonb, p_tenant text, p_origem text, p_contexto jsonb)` | sim | volátil | não | sim |
| `app.auditoria_encadear()` | sim | volátil | sim | sim |
| `app.auditoria_hash(a dfp_auditoria)` | não | imutável | não | sim |
| `app.auto_constituicao_anular(p_documento_id text, p_motivo text, p_por text)` | sim | volátil | não | não |
| `app.auto_constituicao_imutavel()` | sim | volátil | sim | não |
| `app.auto_constituicao_substituir(p_documento_id text, p_novo_valor numeric, p_motivo text, p_por text)` | sim | volátil | não | não |
| `app.auto_fundamento(p_doc dfp_documentos)` | sim | estável | não | não |
| `app.auto_lancado(p_documento_id text, p_tenant text)` | sim | estável | não | não |
| `app.auto_processo(p_doc dfp_documentos, p_hoje date, p_prazo_defesa integer)` | sim | estável | não | não |
| `app.auto_sujeito_garantir(p_doc dfp_documentos)` | sim | volátil | não | não |
| `app.auto_valor_atual(p_doc dfp_documentos)` | sim | estável | não | não |
| `app.auto_valor_garantir(p_doc dfp_documentos)` | sim | volátil | não | não |
| `app.auto_vencimento_pagamento(p_tenant text, p_proc jsonb, p_data_constituicao date, p_hoje date)` | sim | estável | não | não |
| `app.bloquear_alteracao()` | não | volátil | sim | sim |
| `app.bloquear_sandbox()` | sim | volátil | sim | não |
| `app.cfg_ciencia(p_tenant text)` | sim | estável | não | não |
| `app.cfg_cobranca(p_tenant text)` | sim | estável | não | não |
| `app.cfg_int(p_cfg jsonb, p_chave text, p_padrao integer, p_min integer, p_max integer)` | não | imutável | não | sim |
| `app.ciencia_disponibilidade(p_doc dfp_documentos)` | sim | estável | não | não |
| `app.ciencia_meio_vigente()` | não | volátil | sim | sim |
| `app.ciencia_regra(p_tenant text, p_versao text, p_tipo text, p_natureza text, p_informativa boolean)` | sim | estável | não | não |
| `app.ciencia_versao_atual(p_tenant text)` | sim | volátil | não | não |
| `app.ciencia_vigente(p_doc dfp_documentos)` | não | estável | não | sim |
| `app.cnpj_valido(p text)` | não | imutável | não | sim |
| `app.cobranca_alcancavel(p_de text, p_para text, p_anterior text)` | não | imutável | não | não |
| `app.cobranca_cancelar(p_doc dfp_documentos, p_motivo text, p_novo_valor numeric, p_texto text, p_documento_sei text, p_por text)` | sim | volátil | não | não |
| `app.cobranca_codigo_erro(p_msg text)` | não | imutável | não | não |
| `app.cobranca_concluir_sem_debito(p_doc dfp_documentos, p_canc jsonb, p_por text)` | sim | volátil | não | não |
| `app.cobranca_conector_ecidade(p_tenant text)` | sim | estável | não | não |
| `app.cobranca_desconstituir(p_doc dfp_documentos, p_motivo text, p_por text)` | sim | volátil | não | não |
| `app.cobranca_documento_alterado()` | sim | volátil | sim | não |
| `app.cobranca_documento_inserido()` | sim | volátil | sim | não |
| `app.cobranca_enviar(p_doc dfp_documentos, p_por text, p_manual boolean)` | sim | volátil | não | não |
| `app.cobranca_mudar(p_documento_id text, p_tenant text, p_para text, p_campos jsonb, p_origem text, p_por text)` | sim | volátil | não | não |
| `app.cobranca_na_janela(p_c dfp_conectores)` | sim | estável | não | não |
| `app.cobranca_pedir_cancelamento(p_doc dfp_documentos, p_canc jsonb, p_por text)` | sim | volátil | não | não |
| `app.cobranca_retencao(p_documento_id text, p_tenant text, p_situacao text)` | sim | volátil | não | não |
| `app.cobranca_rotina(p_tenant text)` | sim | volátil | não | não |
| `app.cobranca_sei(p_documento_id text, p_acao text, p_extra jsonb)` | sim | volátil | não | não |
| `app.comunicacao_evento_auditar()` | sim | volátil | sim | não |
| `app.comunicacao_evento_hash()` | não | volátil | sim | não |
| `app.comunicacao_hash()` | não | volátil | sim | sim |
| `app.conector_tributario(p_tipo text)` | não | imutável | não | não |
| `app.conector_tributario(p_tipo text, p_eventos text[])` | não | imutável | não | não |
| `app.conectores_normalizar()` | sim | volátil | sim | não |
| `app.conectores_segredos_sei_chave()` | sim | volátil | sim | não |
| `app.conectores_sei_isolamento()` | sim | volátil | sim | não |
| `app.constituir_definitivo(p_doc dfp_documentos, p_por text)` | sim | volátil | não | não |
| `app.constituir_definitivo_det(p_doc dfp_documentos, p_por text, p_pendencias boolean)` | sim | volátil | não | não |
| `app.contencioso_autoridade(p_me dfp_servidores, p_instancia integer)` | sim | estável | não | não |
| `app.contencioso_decidir(p_me dfp_servidores, p_id uuid, p_resultado text, p_texto text, p_valor numeric, p_documento_sei text, p_tolerante boolean)` | sim | volátil | não | não |
| `app.contencioso_prazo_recurso(p_tenant text, p_ciencia date)` | sim | estável | não | não |
| `app.coord_atual()` | sim | estável | não | sim |
| `app.cpf_do_ato(p_doc text)` | não | imutável | não | sim |
| `app.cpf_mascarado(p text)` | não | imutável | não | sim |
| `app.cpf_valido(p text)` | não | imutável | não | sim |
| `app.custodia_evento(p_tenant text, p_apreensao uuid, p_tipo text, p_termo text, p_recebedor text, p_servidor text)` | sim | volátil | não | não |
| `app.data_valida(p text)` | não | imutável | não | sim |
| `app.declaracao(p_versao text)` | sim | estável | não | não |
| `app.demandas_alvo()` | sim | volátil | sim | não |
| `app.demandas_antes_gravar()` | sim | volátil | sim | sim |
| `app.demandas_auditar()` | sim | volátil | sim | sim |
| `app.demandas_departamento()` | sim | volátil | sim | não |
| `app.demandas_departamento_auditar()` | sim | volátil | sim | não |
| `app.demandas_fase4()` | sim | volátil | sim | não |
| `app.demonstracao(p_tenant text)` | sim | estável | não | sim |
| `app.departamento_alinhar(p_tenant text)` | sim | volátil | não | não |
| `app.departamento_atual()` | sim | estável | não | sim |
| `app.departamento_carga_inicial()` | sim | volátil | não | não |
| `app.departamento_restrito(p_tenant text)` | sim | estável | não | não |
| `app.desfecho_demanda(p_id text, p_payload jsonb)` | sim | estável | não | não |
| `app.dfp_tenants_ponte()` | sim | volátil | sim | não |
| `app.dia_util(p_tenant text, p_d date)` | sim | estável | não | não |
| `app.dias_uteis_apos(p_tenant text, p_data date, p_n integer)` | sim | estável | não | não |
| `app.digitos(p_tenant text)` | sim | estável | não | sim |
| `app.disponibilidade_historico()` | sim | volátil | sim | não |
| `app.dispositivos_antes_gravar()` | sim | volátil | sim | não |
| `app.distancia_m(lat1 double precision, lng1 double precision, lat2 double precision, lng2 double precision)` | não | imutável | não | sim |
| `app.doc_hmac(p_tenant text, p_doc text)` | sim | volátil | não | não |
| `app.doc_norm(p text)` | não | imutável | não | não |
| `app.doc_para_entrega(p_documento_id text, p_me dfp_servidores)` | sim | volátil | não | não |
| `app.doc_visivel(p_me dfp_servidores, p_doc_id text)` | sim | estável | não | não |
| `app.documento_fiscal_valido(p text)` | não | imutável | não | sim |
| `app.documentos_alvo()` | sim | volátil | sim | não |
| `app.documentos_auditar()` | sim | volátil | sim | sim |
| `app.documentos_ciencia_unica()` | não | volátil | sim | sim |
| `app.documentos_enfileirar_eventos()` | sim | volátil | sim | não |
| `app.documentos_fase3_imutaveis()` | não | volátil | sim | não |
| `app.documentos_imutaveis()` | não | volátil | sim | sim |
| `app.documentos_sei()` | sim | volátil | sim | não |
| `app.ecidade_conferir_mapa(p_c dfp_conectores, p_diag jsonb)` | sim | volátil | não | não |
| `app.ecidade_latin1(p text)` | não | imutável | não | não |
| `app.ecidade_mapa_coerencia()` | sim | volátil | sim | não |
| `app.ecidade_nome(p text, p_max integer)` | não | imutável | não | não |
| `app.ecidade_pendencias_situacao(p_c dfp_conectores, p_doc text, p_dados jsonb)` | sim | volátil | não | não |
| `app.ecidade_resolver_mapa(p_conector text, p_chave_infracao text, p_data date)` | sim | estável | não | não |
| `app.ecidade_texto(p text, p_max integer)` | não | imutável | não | não |
| `app.ecidade_vinculo_manual_superar_recusa(p_c dfp_conectores, p_doc dfp_documentos, p_versao smallint, p_numpre integer, p_por text)` | sim | volátil | não | não |
| `app.edital_pressupostos(p_doc dfp_documentos)` | sim | estável | não | não |
| `app.eh_admin()` | sim | estável | não | sim |
| `app.eh_admin_do_tenant(p_tenant uuid)` | sim | estável | não | sim |
| `app.eh_chefia()` | sim | estável | não | sim |
| `app.eh_gestor_geral()` | sim | estável | não | sim |
| `app.em_transicao(p_tenant text)` | sim | estável | não | sim |
| `app.email_destino_checar(p_documento_id text, p_destino text, p_origem jsonb, p_por text)` | sim | volátil | não | não |
| `app.endereco_chave(p text)` | não | imutável | não | não |
| `app.endereco_norm(p text)` | não | imutável | não | sim |
| `app.escala_alerta(p_codigo text, p_nivel text, p_servidor text, p_msg text, p_extra jsonb)` | sim | estável | não | não |
| `app.escala_alertas(p_e dfp_escalas, p_turno uuid, p_tipo text, p_inicio timestamp with time zone, p_fim timestamp with time zone, p_servidores text[])` | sim | estável | não | não |
| `app.escala_classificar(p_tenant text, p_tipo text, p_inicio timestamp with time zone, p_fim timestamp with time zone)` | sim | estável | não | não |
| `app.escala_exigir_cadastro(p_me dfp_servidores, p_e dfp_escalas)` | sim | estável | não | não |
| `app.escala_guarda()` | sim | volátil | sim | não |
| `app.escala_json(p_e dfp_escalas, p_me dfp_servidores)` | sim | estável | não | não |
| `app.escala_pode_ver(p_escala uuid)` | sim | estável | não | sim |
| `app.escala_ts(p_tenant text, p text)` | sim | estável | não | não |
| `app.escala_turno_gravar(p_me dfp_servidores, p_e dfp_escalas, p_turno uuid, p jsonb)` | sim | volátil | não | não |
| `app.escala_visivel(p_e dfp_escalas, p_me dfp_servidores)` | sim | estável | não | não |
| `app.eventos_entrada_imutavel()` | sim | volátil | sim | não |
| `app.eventos_saida_v2()` | sim | volátil | sim | não |
| `app.eventos_sem_pii(p_documento_id text)` | sim | estável | não | não |
| `app.exigir_modulo(p_tenant text, p_modulo text, p_nome text)` | sim | estável | não | não |
| `app.exigir_servidor()` | sim | estável | não | sim |
| `app.feature_audit_hash()` | não | volátil | sim | não |
| `app.feature_auditar()` | sim | volátil | sim | não |
| `app.feriado_nacional(p_d date)` | não | imutável | não | sim |
| `app.ferias_alertas_previstos(p_tenant text, p_data date)` | sim | estável | não | não |
| `app.ferias_aprovador_papel(p_role text)` | não | imutável | não | sim |
| `app.ferias_aprovadores(p_tenant text, p_solicitante text)` | sim | estável | não | não |
| `app.ferias_bloqueio(p_tenant text, p_coord text, p_inicio date, p_fim date)` | sim | estável | não | não |
| `app.ferias_limite(p_tenant text, p_coord text)` | sim | estável | não | não |
| `app.ferias_ocupacao(p_tenant text, p_coord text, p_inicio date, p_fim date, p_excluir uuid)` | sim | estável | não | não |
| `app.fiscal_restrito_departamento()` | sim | estável | não | sim |
| `app.fiscalizacao_ativa(p_tenant text, p_key text)` | sim | estável | não | não |
| `app.fiscalizacao_padrao(p_tenant text)` | sim | estável | não | não |
| `app.fiscalizacoes_regras()` | sim | volátil | sim | não |
| `app.formatar_numero(p_tenant text, p_serie text, p_ano integer, p_seq integer)` | sim | estável | não | sim |
| `app.fundamento_ciencia_ok(p_tenant text)` | sim | estável | não | sim |
| `app.fuso(p_tenant text)` | sim | estável | não | sim |
| `app.fuso_valido(p text)` | não | estável | não | sim |
| `app.gravacao_unica()` | não | volátil | sim | sim |
| `app.hoje(p_tenant text)` | sim | estável | não | sim |
| `app.iniciais(p text)` | não | imutável | não | sim |
| `app.instalar_trava_sandbox()` | sim | volátil | não | não |
| `app.integracao_acoes_evento(p_e dfp_eventos_saida)` | sim | estável | não | não |
| `app.integracao_aplicar_ecidade(p_conector text, p_tipo text, p_entidade text, p_payload jsonb)` | sim | volátil | não | não |
| `app.integracao_aplicar_sei(p_conector text, p_tipo text, p_entidade text, p_payload jsonb)` | sim | volátil | não | não |
| `app.integracao_bloqueios_ativacao(p_c dfp_conectores)` | sim | estável | não | não |
| `app.integracao_bloqueios_operacao(p_conector text)` | sim | estável | não | não |
| `app.integracao_bool(p jsonb, p_nome text)` | não | imutável | não | não |
| `app.integracao_chaves_proibidas(p jsonb, p_caminho text)` | não | imutável | não | não |
| `app.integracao_codigo(p_codigo text)` | sim | estável | não | não |
| `app.integracao_coerencia()` | sim | volátil | sim | não |
| `app.integracao_conector_do_admin(p_me dfp_servidores, p_conector text, p_chefia boolean)` | sim | estável | não | não |
| `app.integracao_dry_run(p_c dfp_conectores)` | não | estável | não | não |
| `app.integracao_enfileirar(p_tenant text, p_sistema text, p_evento text, p_documento_id text, p_chave text, p_dados jsonb)` | sim | volátil | não | não |
| `app.integracao_enfileirar_conector(p_conector text, p_evento text, p_documento_id text, p_chave text, p_dados jsonb)` | sim | volátil | não | não |
| `app.integracao_envelope(p_e dfp_eventos_saida)` | sim | estável | não | não |
| `app.integracao_evento_descartado_ecidade(p_evento dfp_eventos_saida, p_motivo text)` | sim | volátil | não | não |
| `app.integracao_evento_descartado_sei(p_e dfp_eventos_saida, p_motivo text)` | sim | volátil | não | não |
| `app.integracao_evento_rotulo(p_evento text)` | não | imutável | não | não |
| `app.integracao_json_inteiro(p jsonb, p_min bigint, p_max bigint)` | não | imutável | não | não |
| `app.integracao_liberado_escrita(p_conector text)` | sim | estável | não | não |
| `app.integracao_modulo(p_sistema text)` | não | imutável | não | não |
| `app.integracao_modulo_nome(p_sistema text)` | não | imutável | não | não |
| `app.integracao_pausar(p_conector text, p_motivo text, p_por text, p_abrir_pendencia boolean)` | sim | volátil | não | não |
| `app.integracao_pendencia_abrir(p_tenant text, p_tipo text, p_mensagem text, p_conector text, p_documento text, p_evento_saida_id bigint, p_codigo text, p_detalhe jsonb)` | sim | volátil | não | não |
| `app.integracao_pendencia_do_codigo(p_codigo text, p_sistema text)` | sim | estável | não | não |
| `app.integracao_pendencia_resolver(p_tenant text, p_tipo text, p_conector text, p_documento text, p_por text, p_resolucao jsonb)` | sim | volátil | não | não |
| `app.integracao_pendencia_sei_incerta(p_e dfp_eventos_saida, p_origem text, p_extra jsonb)` | sim | volátil | não | não |
| `app.integracao_pendencias_evento_fechar(p_evento_id bigint, p_status text, p_por text, p_resolucao jsonb)` | sim | volátil | não | não |
| `app.integracao_problema_mensagem(p_e dfp_eventos_saida, p_sistema text)` | sim | estável | não | não |
| `app.integracao_processar_entrada(p_entrada_id bigint, p_por text)` | sim | volátil | não | não |
| `app.integracao_reenviar_pendencia_ecidade(p dfp_integracao_pendencias)` | sim | volátil | não | não |
| `app.integracao_regerar_payload_ecidade(p_evento dfp_eventos_saida)` | sim | volátil | não | não |
| `app.integracao_regerar_payload_sei(p_e dfp_eventos_saida)` | sim | volátil | não | não |
| `app.integracao_registrar_diagnostico(p_c dfp_conectores, p_res jsonb, p_entrada bigint)` | sim | volátil | não | não |
| `app.integracao_registrar_reconciliacao(p_c dfp_conectores, p_dados jsonb, p_entrada bigint)` | sim | volátil | não | não |
| `app.integracao_resolver_pendencia_ecidade(p dfp_integracao_pendencias, p_acao text, p_dados jsonb)` | sim | volátil | não | não |
| `app.integracao_resolver_pendencia_sei(p_p dfp_integracao_pendencias, p_acao text, p_dados jsonb)` | sim | volátil | não | não |
| `app.integracao_tem_modulo(p_tenant text, p_sistema text)` | sim | estável | não | não |
| `app.integracao_texto_usuario(p_erro text)` | não | imutável | não | não |
| `app.ip_truncado(p text)` | não | imutável | não | sim |
| `app.iso_tz(p_ts timestamp with time zone, p_tenant text)` | sim | estável | não | não |
| `app.legislacao_antes_gravar()` | sim | volátil | sim | sim |
| `app.leis_antes_gravar()` | sim | volátil | sim | não |
| `app.leis_monitoradas_antes_gravar()` | sim | volátil | sim | não |
| `app.like_literal(p text)` | não | imutável | não | não |
| `app.mais_dias_uteis(p_tenant text, p_data date, p_n integer)` | sim | estável | não | não |
| `app.mascarar_cpf_texto(p text)` | não | imutável | não | não |
| `app.meio_do_canal(p_canal text)` | não | imutável | não | sim |
| `app.modulo_efetivo(p_tenant uuid, p_feature text)` | sim | estável | não | não |
| `app.natureza_documento(p_doc text)` | não | imutável | não | sim |
| `app.navegador_familia(p text)` | não | imutável | não | sim |
| `app.nivel_eletronico(p_regra jsonb, p_ato_ok boolean, p_canal text)` | não | imutável | não | sim |
| `app.nivel_rank(p text)` | não | imutável | não | sim |
| `app.nomes_conferem(a text, b text)` | não | imutável | não | sim |
| `app.nomes_iguais(a text, b text)` | não | imutável | não | sim |
| `app.normalizar_nome(p text)` | não | imutável | não | sim |
| `app.notificar(p_tenant text, p_servidor text, p_tipo text, p_ref text, p_dedup text, p_titulo text, p_msg text)` | sim | volátil | não | não |
| `app.notificar_chefia(p_tenant text, p_tipo text, p_ref text, p_titulo text, p_msg text)` | sim | volátil | não | não |
| `app.novo_token_ciencia()` | não | volátil | não | não |
| `app.num_seguro(p text)` | não | imutável | não | sim |
| `app.numero_confere(p_numero text, p_seq integer, p_ano integer, p_busca text)` | não | imutável | não | não |
| `app.origem_canal_normalizada(p jsonb)` | não | imutável | não | sim |
| `app.origem_canal_valida(p jsonb)` | não | imutável | não | sim |
| `app.overrides_antes_gravar()` | sim | volátil | sim | não |
| `app.painel_demandas(p_me dfp_servidores, p jsonb)` | sim | estável | não | não |
| `app.painel_exigir()` | sim | estável | não | não |
| `app.papel_atual()` | sim | estável | não | sim |
| `app.papel_comercial(p_role text)` | não | imutável | não | não |
| `app.pascoa(p_ano integer)` | não | imutável | não | sim |
| `app.payload_auto_cancelamento(p_doc dfp_documentos, p_versao smallint, p_motivo text, p_texto text, p_documento_sei text, p_numpre integer)` | sim | estável | não | não |
| `app.payload_auto_definitivo(p_doc dfp_documentos, p_versao smallint)` | sim | estável | não | não |
| `app.payload_contribuinte_verificar(p_doc dfp_documentos)` | sim | estável | não | não |
| `app.pesos_produtividade(p_tenant text)` | sim | estável | não | não |
| `app.pii_cifrar(p text)` | sim | volátil | não | não |
| `app.pii_decifrar(p bytea)` | sim | volátil | não | não |
| `app.politicas_modulo(p_tabela text, p_modulo text, p_ler text)` | sim | volátil | não | não |
| `app.portal_doc(p_token text)` | sim | estável | não | não |
| `app.prazo_inicio(p_tenant text, p_data date)` | sim | estável | não | não |
| `app.prefixo(p_tenant text, p_serie text)` | sim | estável | não | sim |
| `app.prod_acesso(p_me dfp_servidores, p_permissao text, p_dept text, p_coord text)` | sim | estável | não | não |
| `app.prod_alertas_mapa(p_mapa dfp_prod_mapas)` | sim | estável | não | não |
| `app.prod_apurar(p_servidor text)` | sim | volátil | não | não |
| `app.prod_ausente(p_servidor text, p_d date)` | sim | estável | não | não |
| `app.prod_avisar(p_tenant text, p_servidores text[], p_tipo text, p_ref text, p_chave text, p_titulo text, p_msg text)` | sim | volátil | não | não |
| `app.prod_avisar_cadeia(p_mapa dfp_prod_mapas, p_chave text)` | sim | volátil | não | não |
| `app.prod_banco_registrar(p_mapa dfp_prod_mapas)` | sim | volátil | não | não |
| `app.prod_caminho(p_mapa dfp_prod_mapas, p_sufixo text)` | sim | estável | não | não |
| `app.prod_candidatos(p_mapa dfp_prod_mapas, p_d date)` | sim | estável | não | não |
| `app.prod_cfg(p_tenant text, p_comp date)` | sim | estável | não | não |
| `app.prod_chefes(p_servidor text)` | sim | estável | não | não |
| `app.prod_codigo_verificador()` | sim | volátil | não | não |
| `app.prod_competencia(p text)` | não | imutável | não | não |
| `app.prod_competencia_valida(p_tenant text, p_mes text)` | sim | estável | não | não |
| `app.prod_conteudo(p_mapa dfp_prod_mapas, p_numero text, p_codigo text, p_signatario text)` | sim | estável | não | não |
| `app.prod_decisores(p_mapa dfp_prod_mapas, p_d date)` | sim | estável | não | não |
| `app.prod_dia(p_tenant text, p_ts timestamp with time zone)` | sim | estável | não | não |
| `app.prod_dia_especial(p_tenant text, p_d date)` | sim | estável | não | não |
| `app.prod_diretor(p_tenant text, p_dept text)` | sim | estável | não | não |
| `app.prod_doc_final(p_id text)` | sim | estável | não | não |
| `app.prod_doc_raiz(p_id text)` | sim | estável | não | não |
| `app.prod_elegivel(p_validador text, p_dono text)` | sim | estável | não | não |
| `app.prod_etapas(p_servidor text)` | sim | estável | não | não |
| `app.prod_evento(p_mapa dfp_prod_mapas, p_acao text, p_etapa text, p_servidor text, p_papel text, p_motivo text, p_detalhes jsonb)` | sim | volátil | não | não |
| `app.prod_exigir_participa(p_me dfp_servidores)` | sim | estável | não | não |
| `app.prod_fatos(p_s dfp_servidores, p_desde date, p_ate date)` | sim | estável | não | não |
| `app.prod_fatos_art5(p_s dfp_servidores, p_desde date, p_ate date)` | sim | estável | não | não |
| `app.prod_fechamento(p_tenant text, p_comp date)` | sim | estável | não | não |
| `app.prod_inicio(p_tenant text)` | sim | estável | não | não |
| `app.prod_item(p_tenant text, p_comp date, p_chave text)` | sim | estável | não | não |
| `app.prod_lancamento_json(l dfp_prod_lancamentos)` | sim | estável | não | não |
| `app.prod_lancamentos_guarda()` | sim | volátil | sim | não |
| `app.prod_linha_painel(m dfp_prod_mapas, s dfp_servidores, p_hoje date, p_comp date)` | sim | estável | não | não |
| `app.prod_mapa_calcular(p_mapa dfp_prod_mapas)` | sim | estável | não | não |
| `app.prod_mapa_garantir(p_servidor text, p_comp date)` | sim | volátil | não | não |
| `app.prod_mapa_json(p_mapa dfp_prod_mapas, p_me dfp_servidores, p_detalhe boolean)` | sim | estável | não | não |
| `app.prod_mapas_guarda()` | sim | volátil | sim | não |
| `app.prod_mes(p_tenant text, p_ts timestamp with time zone)` | sim | estável | não | não |
| `app.prod_mes_aberto(p_servidor text, p_comp date)` | sim | estável | não | não |
| `app.prod_mes_congelado(p_servidor text, p_comp date)` | sim | estável | não | não |
| `app.prod_mes_mais(p_comp date, p_n integer)` | não | imutável | não | não |
| `app.prod_motivo_gravar(p_doc dfp_documentos, p_cls text, p_origem text, p_fundamento text, p_por text)` | sim | volátil | não | não |
| `app.prod_nome(p_servidor text)` | sim | estável | não | não |
| `app.prod_notificar(p_tenant text, p_servidor text, p_tipo text, p_ref text, p_dedup text, p_titulo text, p_msg text)` | sim | volátil | não | não |
| `app.prod_parametros_padrao()` | não | imutável | não | não |
| `app.prod_participa(p_s dfp_servidores)` | sim | estável | não | não |
| `app.prod_participa_basico(p_s dfp_servidores)` | sim | estável | não | não |
| `app.prod_pode_ver(p_servidor text)` | sim | estável | não | sim |
| `app.prod_pode_ver_por(p_me dfp_servidores, p_servidor text)` | sim | estável | não | não |
| `app.prod_primeiro_aberto(p_servidor text, p_de date)` | sim | estável | não | não |
| `app.prod_reconciliar(p_s dfp_servidores, p_desde date, p_ate date, p_art5 boolean)` | sim | volátil | não | não |
| `app.prod_secretario(p_tenant text, p_dept text)` | sim | estável | não | não |
| `app.prod_substitutos(p_titular text, p_d date)` | sim | estável | não | não |
| `app.prod_superiores(p_servidor text)` | sim | estável | não | não |
| `app.prod_tabela(p_tenant text, p_comp date)` | sim | estável | não | não |
| `app.prod_tabela_guarda()` | sim | volátil | sim | não |
| `app.prod_titulares(p_servidor text, p_etapa text)` | sim | estável | não | não |
| `app.prod_ts(p text)` | não | imutável | não | não |
| `app.prod_validar_parametros(p jsonb)` | não | imutável | não | não |
| `app.razao_norm(p text)` | não | imutável | não | não |
| `app.registrar_ciencia(p_doc dfp_documentos, p_meio text, p_data date, p_det jsonb, p_por text)` | sim | volátil | não | não |
| `app.registrar_ciencia(p_doc dfp_documentos, p_meio text, p_data date, p_ocorrida_em timestamp with time zone, p_nivel text, p_qualidade text, p_det jsonb, p_por text)` | sim | volátil | não | não |
| `app.registrar_entrega(p_doc dfp_documentos, p_meio text, p_evento text, p_det jsonb, p_por text)` | sim | volátil | não | não |
| `app.registrar_pii(p_entrega uuid, p_tenant text, p jsonb)` | sim | volátil | não | não |
| `app.registrar_provas(p_doc dfp_documentos, p_entrega uuid, p_provas jsonb, p_cpf text, p_por text)` | sim | volátil | não | não |
| `app.regra_do_documento(p_doc dfp_documentos)` | sim | estável | não | não |
| `app.regras_versoes_unica()` | não | volátil | sim | sim |
| `app.req_header(p_nome text)` | não | estável | não | não |
| `app.req_ip()` | não | estável | não | não |
| `app.segredo(p_nome text)` | sim | volátil | não | não |
| `app.sei_acesso(p_cfg jsonb, p_doc dfp_documentos, p_papel text)` | sim | estável | não | não |
| `app.sei_andamento(p_c dfp_conectores, p_doc dfp_documentos, p_tipo text, p_ref text, p_texto text)` | sim | volátil | não | não |
| `app.sei_aplicar_descoberta(p_c dfp_conectores, p jsonb)` | sim | volátil | não | não |
| `app.sei_assinatura_aplicar(p_c dfp_conectores, p_documento_id text, p jsonb, p_por text)` | sim | volátil | não | não |
| `app.sei_cfg(p_c dfp_conectores)` | não | estável | não | não |
| `app.sei_cfg_id(p jsonb)` | não | imutável | não | não |
| `app.sei_cfg_rotulo(p jsonb)` | não | imutável | não | não |
| `app.sei_chave(p_conector text)` | sim | estável | não | não |
| `app.sei_coerencia()` | sim | volátil | sim | não |
| `app.sei_comando(p_c dfp_conectores, p_doc dfp_documentos, p_acao text, p_tipo text, p_ref text, p_dados jsonb)` | sim | volátil | não | não |
| `app.sei_comando_despachar(p_id bigint)` | sim | volátil | não | não |
| `app.sei_conector(p_tenant text)` | sim | estável | não | não |
| `app.sei_conferir_config(p_c dfp_conectores)` | sim | estável | não | não |
| `app.sei_criacao_em_andamento(p_documento_id text)` | sim | estável | não | não |
| `app.sei_documento_despachar(p_id bigint)` | sim | volátil | não | não |
| `app.sei_documento_registrar(p_c dfp_conectores, p_doc dfp_documentos, p_papel text, p_tipo_sei text, p_hash text, p_path text)` | sim | volátil | não | não |
| `app.sei_dt(p text, p_tenant text)` | sim | estável | não | não |
| `app.sei_enfileirar(p_doc dfp_documentos, p_acao text, p_extra jsonb)` | sim | volátil | não | não |
| `app.sei_enviar_desde(p_c dfp_conectores)` | sim | estável | não | não |
| `app.sei_escrita_liberada(p_c dfp_conectores)` | sim | estável | não | não |
| `app.sei_extrair_numero(p_tenant text, p_texto text)` | sim | estável | não | não |
| `app.sei_gatilho_documento()` | sim | volátil | sim | não |
| `app.sei_granularidade(p_cfg jsonb, p_tipo text)` | não | imutável | não | não |
| `app.sei_informar(p_c dfp_conectores, p_documento_id text, p_protocolo text, p_extra jsonb, p_por text)` | sim | volátil | não | não |
| `app.sei_leitura_liberada(p_c dfp_conectores)` | sim | estável | não | não |
| `app.sei_liberar(p_tenant text, p_limite integer)` | sim | volátil | não | não |
| `app.sei_mascarar(p text)` | não | imutável | não | não |
| `app.sei_meio_rotulo(p_meio text)` | não | imutável | não | não |
| `app.sei_minimizar_consulta(p jsonb)` | não | imutável | não | não |
| `app.sei_montar_documento(p_c dfp_conectores, p_doc dfp_documentos, p_papel text, p_tipo_sei text, p_hash text, p_path text, p_resol jsonb, p_manual boolean)` | sim | estável | não | não |
| `app.sei_normalizar(p text)` | não | imutável | não | não |
| `app.sei_numeracao(p_tenant text)` | sim | estável | não | não |
| `app.sei_numero_valido(p_tenant text, p_numero text)` | sim | estável | não | não |
| `app.sei_peticao_pendente(p_doc dfp_documentos)` | sim | estável | não | não |
| `app.sei_processo_do_documento(p_documento_id text)` | sim | estável | não | não |
| `app.sei_protocolo_do_documento(p_documento_id text)` | sim | estável | não | não |
| `app.sei_resolver_processo(p_c dfp_conectores, p_doc dfp_documentos)` | sim | estável | não | não |
| `app.sei_rotina(p_tenant text)` | sim | volátil | não | não |
| `app.sei_sincronizar(p_documento_id text)` | sim | volátil | não | não |
| `app.sei_sincronizar_seguro(p_documento_id text)` | sim | volátil | não | não |
| `app.sei_tipo_rotulo(p_tipo text)` | não | imutável | não | não |
| `app.sei_unidades_do_orgao(p_c dfp_conectores)` | sim | estável | não | não |
| `app.sei_verificar(p_c dfp_conectores, p_documento_id text, p_protocolo text, p_motivo text, p_extra jsonb, p_ref text)` | sim | volátil | não | não |
| `app.sei_vincular_processo(p_tenant text, p_conector text, p_documento_id text, p_protocolo text, p_origem text, p_extra jsonb, p_forcar boolean, p_por text)` | sim | volátil | não | não |
| `app.sem_acento(p text)` | não | imutável | não | não |
| `app.serie_do_tipo(p_tipo text)` | não | imutável | não | sim |
| `app.servidor_da_sessao()` | sim | estável | não | sim |
| `app.servidor_id_atual()` | sim | estável | não | sim |
| `app.servidores_auditar()` | sim | volátil | sim | sim |
| `app.servidores_departamento_antes()` | sim | volátil | sim | não |
| `app.servidores_departamento_depois()` | sim | volátil | sim | não |
| `app.servidores_sincronizar_usuarios()` | sim | volátil | sim | não |
| `app.sha256_hex(p text)` | não | imutável | não | sim |
| `app.sha256_texto(p text)` | não | imutável | não | sim |
| `app.situacao_auto(p_doc dfp_documentos, p_hoje date, p_prazo_defesa integer)` | sim | estável | não | não |
| `app.situacao_processual_auto(p_doc dfp_documentos, p_hoje date)` | sim | estável | não | não |
| `app.so_digitos(p text)` | não | imutável | não | sim |
| `app.status_operacional(p_servidor text, p_tenant text, p_hoje date, p_ferias boolean)` | sim | estável | não | não |
| `app.sugestoes_validas(p jsonb)` | não | imutável | não | não |
| `app.tem_fiscalizacoes(p_tenant text)` | sim | estável | não | não |
| `app.tem_modulo(p_tenant text, p_modulo text)` | sim | estável | não | não |
| `app.tenant_atual()` | sim | estável | não | sim |
| `app.tenant_comercial_de(p_slug text)` | sim | estável | não | não |
| `app.tenant_fiscalizacao_padrao()` | sim | volátil | sim | não |
| `app.tenant_legado()` | não | volátil | não | não |
| `app.tenant_legado_v1_atual()` | sim | estável | não | sim |
| `app.tenants_antes_gravar()` | não | volátil | sim | não |
| `app.token_conferir_cpf(t dfp_ciencia_tokens, v dfp_documentos, p_cpf text)` | sim | volátil | não | não |
| `app.token_info(t dfp_ciencia_tokens, v dfp_documentos, e dfp_entregas)` | sim | estável | não | não |
| `app.token_recusa(t dfp_ciencia_tokens, v dfp_documentos, p_motivo text, p_det jsonb)` | sim | volátil | não | não |
| `app.uuid_seguro(p text)` | não | imutável | não | não |
| `app.validar_config_conector(p_sistema text, p_config jsonb, p_modo text)` | sim | estável | não | não |
| `app.validar_config_ecidade_extra(p_config jsonb)` | sim | estável | não | não |
| `app.validar_config_sei_extra(p jsonb)` | sim | estável | não | não |
| `app.validar_recebedor(p_doc dfp_documentos, p_regra jsonb, p jsonb, p_forma text)` | sim | volátil | não | não |
| `app.valor_multa(p text)` | não | imutável | não | não |
| `app.vault_disponivel()` | sim | estável | não | não |
| `app.vencimento(p_tenant text, p_inicio date, p_dias integer)` | sim | estável | não | não |
| `app.vencimento_da_ciencia(p_tenant text, p_data date, p_dias integer)` | sim | estável | não | não |
| `app.verificacao_assinatura_hash()` | não | volátil | sim | não |
| `app.vincular_usuario_auth()` | sim | volátil | sim | sim |
| `app.zpad(p_n integer, p_len integer)` | não | imutável | não | sim |

## 7. Gatilhos

`zz_trava_sandbox` (BEFORE INSERT/UPDATE/DELETE, por comando → `app.bloquear_sandbox()`) está em 102 tabelas. Tabelas de `public` **sem** a trava: nenhuma.

Demais gatilhos:

| Tabela | Gatilho | Quando | Eventos | Nível | Função |
|---|---|---|---|---|---|
| `auth.users` | `dfp_vincular_usuario_auth` | AFTER | INSERT | linha | `app.vincular_usuario_auth` |
| `public.dfp_ancoras` | `dfp_ancoras_unica` | BEFORE | UPDATE DELETE | linha | `app.gravacao_unica` |
| `public.dfp_auditoria` | `dfp_auditoria_encadear` | BEFORE | INSERT | linha | `app.auditoria_encadear` |
| `public.dfp_auditoria` | `dfp_auditoria_imutavel` | BEFORE | UPDATE DELETE | linha | `app.bloquear_alteracao` |
| `public.dfp_auto_cobranca` | `dfp_auto_cobranca_sei` | AFTER | INSERT UPDATE | linha | `app.sei_gatilho_documento` |
| `public.dfp_auto_constituicao` | `dfp_auto_constituicao_imutavel` | BEFORE | UPDATE DELETE | linha | `app.auto_constituicao_imutavel` |
| `public.dfp_ciencia_comprovantes` | `dfp_ciencia_comprovantes_sei` | AFTER | INSERT | linha | `app.sei_gatilho_documento` |
| `public.dfp_ciencia_comprovantes` | `dfp_ciencia_comprovantes_unica` | BEFORE | UPDATE DELETE | linha | `app.gravacao_unica` |
| `public.dfp_ciencia_declaracoes` | `dfp_ciencia_declaracoes_unica` | BEFORE | UPDATE DELETE | linha | `app.gravacao_unica` |
| `public.dfp_ciencia_regras_versoes` | `dfp_ciencia_regras_versoes_unica` | BEFORE | UPDATE DELETE | linha | `app.regras_versoes_unica` |
| `public.dfp_ciencias` | `dfp_ciencias_meio_vigente` | BEFORE | INSERT | linha | `app.ciencia_meio_vigente` |
| `public.dfp_ciencias` | `dfp_ciencias_unica` | BEFORE | UPDATE DELETE | linha | `app.gravacao_unica` |
| `public.dfp_comunicacoes` | `dfp_comunicacoes_hash` | BEFORE | INSERT | linha | `app.comunicacao_hash` |
| `public.dfp_comunicacoes` | `dfp_comunicacoes_imutavel` | BEFORE | UPDATE DELETE | linha | `app.bloquear_alteracao` |
| `public.dfp_comunicacoes_eventos` | `dfp_comunicacoes_eventos_auditar` | AFTER | INSERT | linha | `app.comunicacao_evento_auditar` |
| `public.dfp_comunicacoes_eventos` | `dfp_comunicacoes_eventos_hash` | BEFORE | INSERT | linha | `app.comunicacao_evento_hash` |
| `public.dfp_comunicacoes_eventos` | `dfp_comunicacoes_eventos_imutavel` | BEFORE | UPDATE DELETE | linha | `app.bloquear_alteracao` |
| `public.dfp_conectores` | `dfp_conectores_normalizar` | BEFORE | INSERT UPDATE | linha | `app.conectores_normalizar` |
| `public.dfp_conectores` | `dfp_conectores_sei_isolamento` | BEFORE | INSERT UPDATE | linha | `app.conectores_sei_isolamento` |
| `public.dfp_conectores_segredos` | `dfp_conectores_segredos_sei_chave` | BEFORE | INSERT UPDATE | linha | `app.conectores_segredos_sei_chave` |
| `public.dfp_contencioso` | `dfp_contencioso_sei` | AFTER | INSERT UPDATE | linha | `app.sei_gatilho_documento` |
| `public.dfp_custodia_eventos` | `dfp_custodia_unica` | BEFORE | UPDATE DELETE | linha | `app.gravacao_unica` |
| `public.dfp_demandas` | `dfp_demandas_antes_gravar` | BEFORE | INSERT UPDATE | linha | `app.demandas_antes_gravar` |
| `public.dfp_demandas` | `dfp_demandas_auditar` | AFTER | INSERT UPDATE | linha | `app.demandas_auditar` |
| `public.dfp_demandas` | `dfp_demandas_departamento_auditar` | AFTER | UPDATE | linha | `app.demandas_departamento_auditar` |
| `public.dfp_demandas` | `dfp_demandas_fase4` | BEFORE | INSERT UPDATE | linha | `app.demandas_fase4` |
| `public.dfp_demandas` | `dfp_demandas_fiscalizacao` | BEFORE | INSERT UPDATE | linha | `app.demandas_departamento` |
| `public.dfp_demandas` | `dfp_demandas_zalvo` | BEFORE | INSERT UPDATE | linha | `app.demandas_alvo` |
| `public.dfp_disponibilidade` | `dfp_disponibilidade_historico` | AFTER | INSERT UPDATE | linha | `app.disponibilidade_historico` |
| `public.dfp_documentos` | `dfp_documentos_alvo` | BEFORE | INSERT | linha | `app.documentos_alvo` |
| `public.dfp_documentos` | `dfp_documentos_auditar` | AFTER | INSERT UPDATE | linha | `app.documentos_auditar` |
| `public.dfp_documentos` | `dfp_documentos_ciencia_unica` | BEFORE | UPDATE | linha | `app.documentos_ciencia_unica` |
| `public.dfp_documentos` | `dfp_documentos_cobranca_ins` | AFTER | INSERT | linha | `app.cobranca_documento_inserido` |
| `public.dfp_documentos` | `dfp_documentos_cobranca_upd` | AFTER | UPDATE | linha | `app.cobranca_documento_alterado` |
| `public.dfp_documentos` | `dfp_documentos_eventos` | AFTER | INSERT UPDATE | linha | `app.documentos_enfileirar_eventos` |
| `public.dfp_documentos` | `dfp_documentos_fase3_imutaveis` | BEFORE | UPDATE | linha | `app.documentos_fase3_imutaveis` |
| `public.dfp_documentos` | `dfp_documentos_imutaveis` | BEFORE | UPDATE DELETE | linha | `app.documentos_imutaveis` |
| `public.dfp_documentos` | `dfp_documentos_sei` | AFTER | UPDATE | linha | `app.documentos_sei` |
| `public.dfp_ecidade_mapa_infracao` | `dfp_ecidade_mapa_coerencia` | BEFORE | INSERT UPDATE | linha | `app.ecidade_mapa_coerencia` |
| `public.dfp_entregas` | `dfp_entregas_unica` | BEFORE | UPDATE DELETE | linha | `app.gravacao_unica` |
| `public.dfp_escala_alocacoes` | `dfp_escala_alocacoes_guarda` | BEFORE | INSERT UPDATE DELETE | linha | `app.escala_guarda` |
| `public.dfp_escala_turnos` | `dfp_escala_turnos_guarda` | BEFORE | UPDATE DELETE | linha | `app.escala_guarda` |
| `public.dfp_eventos_entrada` | `dfp_eventos_entrada_coerencia` | BEFORE | INSERT | linha | `app.integracao_coerencia` |
| `public.dfp_eventos_entrada` | `dfp_eventos_entrada_imutavel` | BEFORE | UPDATE DELETE | linha | `app.eventos_entrada_imutavel` |
| `public.dfp_eventos_saida` | `dfp_eventos_saida_v2` | BEFORE | INSERT UPDATE | linha | `app.eventos_saida_v2` |
| `public.dfp_integracao_diagnosticos` | `dfp_integracao_diagnosticos_coerencia` | BEFORE | INSERT | linha | `app.integracao_coerencia` |
| `public.dfp_integracao_pendencias` | `dfp_integracao_pendencias_coerencia` | BEFORE | INSERT UPDATE | linha | `app.integracao_coerencia` |
| `public.dfp_integracao_reconciliacoes` | `dfp_integracao_reconciliacoes_coerencia` | BEFORE | INSERT | linha | `app.integracao_coerencia` |
| `public.dfp_integracao_vinculos` | `dfp_integracao_vinculos_coerencia` | BEFORE | INSERT UPDATE | linha | `app.integracao_coerencia` |
| `public.dfp_legislacao` | `dfp_legislacao_antes_gravar` | BEFORE | INSERT UPDATE | linha | `app.legislacao_antes_gravar` |
| `public.dfp_leis_monitoradas` | `dfp_leis_monitoradas_antes_gravar` | BEFORE | INSERT UPDATE | linha | `app.leis_monitoradas_antes_gravar` |
| `public.dfp_prod_banco` | `dfp_prod_banco_imutavel` | BEFORE | UPDATE DELETE | linha | `app.bloquear_alteracao` |
| `public.dfp_prod_itens` | `dfp_prod_itens_guarda` | BEFORE | INSERT UPDATE DELETE | linha | `app.prod_tabela_guarda` |
| `public.dfp_prod_lancamentos` | `dfp_prod_lancamentos_guarda` | BEFORE | INSERT UPDATE DELETE | linha | `app.prod_lancamentos_guarda` |
| `public.dfp_prod_mapa_assinaturas` | `dfp_prod_mapa_assinaturas_imutavel` | BEFORE | UPDATE DELETE | linha | `app.bloquear_alteracao` |
| `public.dfp_prod_mapa_eventos` | `dfp_prod_mapa_eventos_imutavel` | BEFORE | UPDATE DELETE | linha | `app.bloquear_alteracao` |
| `public.dfp_prod_mapas` | `dfp_prod_mapas_guarda` | BEFORE | UPDATE DELETE | linha | `app.prod_mapas_guarda` |
| `public.dfp_prod_tabelas` | `dfp_prod_tabelas_guarda` | BEFORE | UPDATE DELETE | linha | `app.prod_tabela_guarda` |
| `public.dfp_recebedor_provas` | `dfp_recebedor_provas_unica` | BEFORE | UPDATE DELETE | linha | `app.gravacao_unica` |
| `public.dfp_sei_comandos` | `dfp_sei_comandos_coerencia` | BEFORE | INSERT UPDATE | linha | `app.sei_coerencia` |
| `public.dfp_sei_consultas` | `dfp_sei_consultas_coerencia` | BEFORE | INSERT UPDATE | linha | `app.sei_coerencia` |
| `public.dfp_sei_documentos` | `dfp_sei_documentos_coerencia` | BEFORE | INSERT UPDATE | linha | `app.sei_coerencia` |
| `public.dfp_sei_processo_documentos` | `dfp_sei_processo_documentos_coerencia` | BEFORE | INSERT UPDATE | linha | `app.sei_coerencia` |
| `public.dfp_sei_processos` | `dfp_sei_processos_coerencia` | BEFORE | INSERT UPDATE | linha | `app.sei_coerencia` |
| `public.dfp_servidores` | `dfp_servidores_auditar` | AFTER | INSERT UPDATE | linha | `app.servidores_auditar` |
| `public.dfp_servidores` | `dfp_servidores_departamento_antes` | BEFORE | INSERT UPDATE | linha | `app.servidores_departamento_antes` |
| `public.dfp_servidores` | `dfp_servidores_departamento_depois` | AFTER | UPDATE | linha | `app.servidores_departamento_depois` |
| `public.dfp_servidores` | `dfp_servidores_sincronizar_usuarios` | AFTER | INSERT UPDATE | linha | `app.servidores_sincronizar_usuarios` |
| `public.dfp_tenants` | `dfp_tenants_ponte` | AFTER | INSERT UPDATE | linha | `app.dfp_tenants_ponte` |
| `public.dfp_verificacoes_assinatura` | `dfp_verificacoes_assinatura_hash` | BEFORE | INSERT | linha | `app.verificacao_assinatura_hash` |
| `public.dfp_verificacoes_assinatura` | `dfp_verificacoes_assinatura_imutavel` | BEFORE | UPDATE DELETE | linha | `app.bloquear_alteracao` |
| `public.feature_audit_log` | `feature_audit_log_hash` | BEFORE | INSERT | linha | `app.feature_audit_hash` |
| `public.feature_audit_log` | `feature_audit_log_imutavel` | BEFORE | UPDATE DELETE | linha | `app.bloquear_alteracao` |
| `public.tenant_feature_overrides` | `tenant_feature_overrides_antes` | BEFORE | INSERT UPDATE | linha | `app.overrides_antes_gravar` |
| `public.tenant_feature_overrides` | `tenant_feature_overrides_auditar` | AFTER | INSERT UPDATE DELETE | linha | `app.feature_auditar` |
| `public.tenant_fiscalizacoes` | `tenant_fiscalizacoes_auditar` | AFTER | INSERT UPDATE DELETE | linha | `app.feature_auditar` |
| `public.tenant_fiscalizacoes` | `tenant_fiscalizacoes_regras` | BEFORE | INSERT UPDATE DELETE | linha | `app.fiscalizacoes_regras` |
| `public.tenant_lei_dispositivos` | `tenant_lei_dispositivos_antes_gravar` | BEFORE | INSERT UPDATE | linha | `app.dispositivos_antes_gravar` |
| `public.tenant_leis` | `tenant_leis_antes_gravar` | BEFORE | INSERT UPDATE | linha | `app.leis_antes_gravar` |
| `public.tenants` | `tenants_antes_gravar` | BEFORE | INSERT UPDATE | linha | `app.tenants_antes_gravar` |
| `public.tenants` | `tenants_auditar` | AFTER | INSERT UPDATE | linha | `app.feature_auditar` |
| `public.tenants` | `tenants_fiscalizacao_padrao` | AFTER | INSERT | linha | `app.tenant_fiscalizacao_padrao` |

## 8. Armazenamento (buckets e políticas de `storage.objects`)

| Bucket | Público | Tamanho máximo | Tipos aceitos |
|---|---|---|---|
| `dfp-documentos` | não | 20 MB | application/pdf, image/jpeg, image/png, image/webp |
| `dfp-evidencias` | não | 15 MB | image/jpeg, image/png, image/webp, application/pdf |
| `dfp-leis` | não | 50 MB | application/pdf, text/plain |

As políticas de `storage.objects` estão na seção 4 (a 1ª pasta do caminho é o município: `(storage.foldername(name))[1] = app.tenant_atual()`).

## 9. Catálogo comercial (planos e módulos)

| Módulo (`features.key`) | Nome | Categoria | Add-on | Planos que incluem |
|---|---|---|---|---|
| `apreensao_deposito` | Apreensão, Lacres e Depósito | addon | sim | — |
| `escalas_ferias` | Escalas, Plantões, Férias e CI | addon | sim | — |
| `campo_core` | Campo (núcleo) | core | não | enterprise, essencial, gestao |
| `api_webhooks` | API e Webhooks | enterprise | não | enterprise |
| `contencioso` | Contencioso e Pós-Autuação | enterprise | não | enterprise |
| `integracao_ecidade` | Integração e-Cidade | enterprise | sim | enterprise |
| `integracao_sei` | Integração SEI | enterprise | sim | enterprise |
| `multi_fiscalizacoes` | Multi-Fiscalizações | enterprise | não | enterprise |
| `portal_autorregularizacao` | Portal de Autorregularização | enterprise | não | enterprise |
| `roteirizacao_campanhas` | Roteirização e Campanhas | enterprise | não | enterprise |
| `ciencia_revistoria` | Ciência, Prazos e Revistoria | gestao | não | enterprise, gestao |
| `dossie_reincidencia` | Dossiê do Alvo e Reincidência | gestao | não | enterprise, gestao |
| `ia_enquadramento` | IA de Enquadramento | gestao | não | enterprise, gestao |
| `painel_gestor` | Painel do Gestor | gestao | não | enterprise, gestao |

| Plano | Nome | Ativo | Máx. usuários ativos | Módulos |
|---|---|---|---|---|
| `enterprise` | Enterprise (Governo Digital) | sim | 500 | 12 |
| `essencial` | Essencial (Campo) | sim | 10 | 1 |
| `gestao` | Gestão (Profissional) | sim | 40 | 5 |
| `personalizado_cortesia` | Personalizado (Sem Cobrança) | sim | sem limite | 0 |

## 10. Sequências com privilégio para `anon` ou `authenticated`

Herdado do privilégio padrão do Supabase (`alter default privileges … grant all on sequences`, reproduzido em `supabase/tests/00_stub_supabase.sql`). A API (PostgREST) não expõe sequências; fica como item de higiene.

| Sequência | anon | authenticated |
|---|---|---|
| `dfp_auditoria_cadeia_seq` | USW | USW |
| `dfp_auditoria_id_seq` | USW | USW |
| `dfp_ciencia_acessos_id_seq` | USW | USW |
| `dfp_comunicacoes_eventos_id_seq` | USW | USW |
| `dfp_comunicacoes_id_seq` | USW | USW |
| `dfp_custodia_eventos_id_seq` | USW | USW |
| `dfp_eventos_saida_id_seq` | USW | USW |
| `dfp_ia_uso_id_seq` | USW | USW |
| `dfp_validacao_tentativas_id_seq` | USW | USW |
| `dfp_verificacoes_assinatura_id_seq` | USW | USW |
| `feature_audit_log_id_seq` | USW | USW |
