-- =====================================================================
-- DFP Campo 2.15.0 — PRODUTIVIDADE FISCAL (Decreto de Niterói nº 10.419/2008) e MÓDULO ESCALAS (retaguarda: banco + RPCs)
-- Contrato: docs/PRODUTIVIDADE-FISCAL-NITEROI.md, seções 1 a 10. Idempotente (aplicar 2x seguidas não muda nada); sem
-- begin/commit (pode ser reaplicada dentro de uma transação de teste); termina com app.instalar_trava_sandbox().
-- Depende das migrações até a 2.13.1; com a 2.14 (contencioso v3, revisões do art. 65) instalada usa também as colunas e a
-- tabela dela — lidas por to_jsonb/SQL dinâmico, então funciona com ou sem a 2.14.
--
-- Módulo de plano: tudo fica sob 'escalas_ferias' ("Escalas, Plantões, Férias e CI"), o módulo de RH que já existe — menor
-- impacto: o catálogo comercial não muda (o teste 06 conta 12 módulos), Niterói e as demonstrações já o têm, e as escalas
-- (fonte dos itens 12 a 19 e 27) são deste módulo. A RPC antiga dfp_produtividade (núcleo) continua sem exigir módulo.
--
--  1. Tabela de pontos VERSIONADA por município e vigência (dfp_prod_tabelas/dfp_prod_itens): itens com chave semântica,
--     número do Anexo, pontos, unidade (POR_ATO/POR_DIA/POR_MES_INTEGRAL), forma (AUTO/AGENDA/DECLARADO) e regra de fonte;
--     cota (600), teto do banco (150), prazo do envio (dia 5) e da remessa (+5) e os parâmetros [decidir] com os padrões do
--     documento (app.prod_parametros_padrao). Cada mês usa a versão vigente no seu último dia. A carga de Niterói (30 itens
--     do Anexo I, arts. 7º/8º e 10) fica em supabase/municipios/niteroi-rj.sql.
--  2. Calendário: feriados nacionais (app.feriado_nacional), settings.prazos.feriados (o que os prazos já usam) e a tabela
--     dfp_prod_calendario (feriados municipais e PONTOS FACULTATIVOS), lidos juntos por app.prod_dia_especial.
--  3. Cadeia e acessos: Diretor e Secretário (opcional) por departamento (dfp_prod_departamentos), chefia imediata por servidor
--     (padrão: coordenador da mesma coordenação e departamento; coordenador e Diretor pulam para o nível seguinte),
--     participação (padrão: fiscal, coordenador e diretor do departamento coberto), substituto (designação do item 22) e
--     nível seguinte quando o validador está de férias/afastado, validador designado pelo admin (AGUARDANDO_VALIDADOR),
--     permissões concedíveis com trilha (GERAR_MAPAS, ESCALA_COORDENACAO, ESCALA_DEPARTAMENTO) por admin e Diretor.
--  4. Módulo Escalas (seção 10): escalas do departamento e da coordenação, turnos (plantão externo/interno, fiscalização
--     dirigida/operação, função interna), classificação automática do art. 6º (item 14/19 prevalece; turno que cruza a
--     meia-noite conta 1 dia), visibilidade, alertas/bloqueios, publicação com aviso no sino, troca de turno (colega aceita,
--     quem cadastrou aprova), realizado (COMPARECEU/FALTOU/PARCIAL), atalhos (repetir, copiar mês, rodízio), mês fechado.
--  5. Lançamentos (livro por servidor): apuração AUTO/AGENDA idempotente e reconciliada (cada lançamento referencia a fonte:
--     chave_fonte), DECLARADO com evidência e validação da chefia imediata, art. 10 só pelo Diretor com relatório, desconto do
--     art. 5º (decisão final, revisão do art. 65, cancelamento com motivo classificado), duas horas (aparelho × servidor) e
--     CONFERIR, ajustes no mês seguinte quando o mês do fato já saiu do rascunho.
--  6. Banco de pontos (dfp_prod_banco, livro-razão gravado no congelamento) e mapa mensal com estados (RASCUNHO → ENVIADO →
--     CHEFIA_IMEDIATA → DIRETOR → SECRETARIO → AGUARDANDO_ASSINATURA_FISCAL → AGUARDANDO_ASSINATURA_DIRETOR → ASSINADO →
--     ENVIADO_DP; AGUARDANDO_VALIDADOR), devolução, contestação, trilha (dfp_prod_mapa_eventos), geração do PDF (número
--     MPF-AAAA-NNNN, código verificador, conteúdo congelado com hash) e as duas assinaturas gov.br registradas pelo serviço.
--  7. Leituras para as telas, painel de etapas, pendências, exportação/remessa ao DP e rotina diária (pg_cron).
--  8. Correção da RPC antiga (dfp_produtividade/dfp_validar_atividade_externa): retificação conta uma vez (no mês do original),
--     mês no fuso do município, coordenadores e diretores incluídos, validação só pela cadeia.
-- Estados do mapa = ÚLTIMA etapa concluída; etapa_atual = onde o mapa está (quem precisa agir). Contrato das RPCs, parâmetros e a
-- conferência que a Edge Function de assinatura deve fazer: relatório PRODUTIVIDADE-BANCO.md da etapa de banco da 2.15.
-- =====================================================================

-- ---------------------------------------------------------------------------------------------- 0. notificações novas
-- acrescenta os tipos à restrição existente SEM perder os que outras migrações já colocaram (lê a restrição atual)
do $$
declare v_def text; v_vals text[]; v_novos text[] := array['ESCALA_PUBLICADA', 'ESCALA_ALTERADA', 'ESCALA_TROCA', 'ESCALA_LEMBRETE',
  'MAPA_VALIDAR', 'MAPA_DEVOLVIDO', 'MAPA_ASSINAR', 'MAPA_PRAZO', 'MAPA_AGUARDANDO_VALIDADOR', 'MAPA_GERAR', 'MAPA_REMESSA_PRAZO',
  'PROD_ITEM_RECUSADO', 'PROD_DECLARACAO'];
begin
  select pg_get_constraintdef(c.oid) into v_def from pg_constraint c
   where c.conrelid = 'public.dfp_notificacoes'::regclass and c.conname = 'dfp_notificacoes_tipo_check';
  -- valores da restrição atual, nas duas formas que o PostgreSQL devolve: ARRAY['X'::text, ...] e '{X,Y}'::text[]
  select coalesce(array_agg(distinct m[1]), '{}') into v_vals from regexp_matches(coalesce(v_def, ''), '\m([A-Z][A-Z0-9_]{2,})\M', 'g') m
   where m[1] not in ('CHECK', 'ANY', 'ARRAY', 'TEXT', 'AND', 'OR', 'NOT', 'NULL', 'IN');
  if v_def is not null and v_vals @> v_novos then return; end if;
  v_vals := array(select distinct x from unnest(v_vals || v_novos) x order by 1);
  alter table public.dfp_notificacoes drop constraint if exists dfp_notificacoes_tipo_check;
  execute format('alter table public.dfp_notificacoes add constraint dfp_notificacoes_tipo_check check (tipo = any (%L::text[]))', v_vals);
end $$;

-- ---------------------------------------------------------------------------------------------- 1. tabela de pontos versionada
create table if not exists public.dfp_prod_tabelas (
  id bigint generated always as identity primary key,
  tenant_id text not null references public.dfp_tenants(id),
  vigencia_inicio date not null,
  norma text not null check (length(norma) between 3 and 300),
  cota integer not null default 600 check (cota between 1 and 100000),
  teto_banco integer not null default 150 check (teto_banco between 0 and 100000),
  prazo_envio_dia smallint not null default 5 check (prazo_envio_dia between 1 and 28),
  prazo_remessa_dias smallint not null default 5 check (prazo_remessa_dias between 1 and 60),
  parametros jsonb not null default '{}'::jsonb check (jsonb_typeof(parametros) = 'object'),
  observacao text check (observacao is null or length(observacao) <= 2000),
  criado_por text,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  unique (tenant_id, vigencia_inicio)
);

create table if not exists public.dfp_prod_itens (
  tabela_id bigint not null references public.dfp_prod_tabelas(id) on delete cascade,
  tenant_id text not null references public.dfp_tenants(id),
  chave text not null check (chave ~ '^[A-Z][A-Z0-9_]{1,40}$'),
  numero smallint check (numero is null or numero between 1 and 999),
  descricao text not null check (length(descricao) between 3 and 400),
  pontos numeric(8,2) check (pontos is null or pontos >= 0),            -- null = variável (art. 10)
  unidade text not null check (unidade in ('POR_ATO', 'POR_DIA', 'POR_MES_INTEGRAL')),
  forma text not null check (forma in ('AUTO', 'AGENDA', 'DECLARADO')),
  regra_fonte text not null check (regra_fonte in ('FICHA', 'FICHA_CANAL', 'DOCUMENTO', 'APREENSAO', 'LACRE_ATO', 'REVISTORIA',
                                                    'ESCALA', 'DESIGNACAO', 'DECLARACAO', 'ART10')),
  fonte_param jsonb not null default '{}'::jsonb check (jsonb_typeof(fonte_param) = 'object'),
  regra_texto text not null default '' check (length(regra_texto) <= 1000),
  ordem smallint not null default 0,
  ativo boolean not null default true,
  primary key (tabela_id, chave)
);

-- ---------------------------------------------------------------------------------------------- 2. calendário
create table if not exists public.dfp_prod_calendario (
  tenant_id text not null references public.dfp_tenants(id),
  data date not null,
  tipo text not null check (tipo in ('FERIADO', 'PONTO_FACULTATIVO')),
  descricao text not null check (length(descricao) between 3 and 200),
  ato text check (ato is null or length(ato) <= 200),
  criado_por text,
  criado_em timestamptz not null default now(),
  primary key (tenant_id, data)
);

-- ---------------------------------------------------------------------------------------------- 3. cadeia e acessos
create table if not exists public.dfp_prod_departamentos (
  tenant_id text not null references public.dfp_tenants(id),
  departamento text not null references public.fiscalizacao_tipos(key),
  diretor_id text references public.dfp_servidores(id),
  secretario_id text references public.dfp_servidores(id),
  ato text check (ato is null or length(ato) <= 200),
  atualizado_por text,
  atualizado_em timestamptz not null default now(),
  primary key (tenant_id, departamento),
  check (secretario_id is null or secretario_id is distinct from diretor_id)
);

create table if not exists public.dfp_prod_servidores (
  servidor_id text primary key references public.dfp_servidores(id),
  tenant_id text not null references public.dfp_tenants(id),
  chefia_imediata_id text references public.dfp_servidores(id),
  participa boolean,                     -- null = padrão (fiscal, coordenador e diretor do departamento coberto)
  motivo text check (motivo is null or length(motivo) <= 500),
  atualizado_por text,
  atualizado_em timestamptz not null default now(),
  check (chefia_imediata_id is distinct from servidor_id)
);

create table if not exists public.dfp_prod_permissoes (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  servidor_id text not null references public.dfp_servidores(id),
  permissao text not null check (permissao in ('GERAR_MAPAS', 'ESCALA_COORDENACAO', 'ESCALA_DEPARTAMENTO')),
  departamento text not null,
  coordenacao text,
  ato text check (ato is null or length(ato) <= 200),
  concedido_por text not null,
  concedido_em timestamptz not null default now(),
  revogado_por text,
  revogado_em timestamptz,
  motivo_revogacao text check (motivo_revogacao is null or length(motivo_revogacao) <= 500),
  check ((permissao = 'ESCALA_COORDENACAO') = (coordenacao is not null))
);
create unique index if not exists dfp_prod_permissoes_ativa_uk on public.dfp_prod_permissoes
  (tenant_id, servidor_id, permissao, departamento, coalesce(coordenacao, '')) where revogado_em is null;

-- designações (itens 22–26 e 29, arts. 7º e 8º): período, ato e, no item 22, quem é substituído
create table if not exists public.dfp_prod_designacoes (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  servidor_id text not null references public.dfp_servidores(id),
  item_chave text not null,
  inicio date not null,
  fim date,
  ato text not null check (length(ato) between 3 and 200),
  orgao text check (orgao is null or length(orgao) <= 120),
  substitui_servidor_id text references public.dfp_servidores(id),
  observacao text check (observacao is null or length(observacao) <= 1000),
  cancelada boolean not null default false,
  motivo text check (motivo is null or length(motivo) <= 500),
  criado_por text not null,
  criado_em timestamptz not null default now(),
  encerrado_por text,
  encerrado_em timestamptz,
  check (fim is null or fim >= inicio)
);
create index if not exists dfp_prod_designacoes_srv_idx on public.dfp_prod_designacoes (tenant_id, servidor_id, inicio);

-- ---------------------------------------------------------------------------------------------- 4. escalas
create table if not exists public.dfp_escalas (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  nivel text not null check (nivel in ('DEPARTAMENTO', 'COORDENACAO')),
  departamento text not null,
  coordenacao text,
  competencia date not null check (extract(day from competencia) = 1),
  titulo text not null check (length(titulo) between 3 and 120),
  situacao text not null default 'RASCUNHO' check (situacao in ('RASCUNHO', 'PUBLICADA')),
  base_cadastro text not null check (base_cadastro ~ '^(PADRAO_COORDENADOR|PADRAO_DIRETOR|SUBSTITUTO_DIRETOR|CONCESSAO:[0-9a-f-]{36})$'),
  criado_por text not null,
  criado_em timestamptz not null default now(),
  publicada_por text,
  publicada_em timestamptz,
  atualizado_em timestamptz not null default now(),
  check ((nivel = 'COORDENACAO') = (coordenacao is not null))
);
create index if not exists dfp_escalas_comp_idx on public.dfp_escalas (tenant_id, competencia, departamento);

create table if not exists public.dfp_escala_turnos (
  id uuid primary key default gen_random_uuid(),
  escala_id uuid not null references public.dfp_escalas(id),
  tenant_id text not null references public.dfp_tenants(id),
  tipo text not null check (tipo in ('PLANTAO_EXTERNO', 'PLANTAO_INTERNO', 'DIRIGIDA', 'FUNCAO_INTERNA')),
  inicio timestamptz not null,
  fim timestamptz not null,
  dia_referencia date not null,
  classe text not null check (classe in ('DIURNO', 'NOTURNO', 'ESPECIAL', 'INTERNA')),
  item_chave text,
  local text not null default '' check (length(local) <= 200),
  observacao text not null default '' check (length(observacao) <= 1000),
  criado_por text not null,
  criado_em timestamptz not null default now(),
  atualizado_por text,
  atualizado_em timestamptz not null default now(),
  cancelado_em timestamptz,
  cancelado_por text,
  motivo_cancelamento text check (motivo_cancelamento is null or length(motivo_cancelamento) <= 500),
  check (fim > inicio)
);
create index if not exists dfp_escala_turnos_escala_idx on public.dfp_escala_turnos (escala_id);
create index if not exists dfp_escala_turnos_dia_idx on public.dfp_escala_turnos (tenant_id, dia_referencia);

create table if not exists public.dfp_escala_alocacoes (
  id uuid primary key default gen_random_uuid(),
  turno_id uuid not null references public.dfp_escala_turnos(id),
  tenant_id text not null references public.dfp_tenants(id),
  servidor_id text not null references public.dfp_servidores(id),
  realizado text not null default 'PENDENTE' check (realizado in ('PENDENTE', 'COMPARECEU', 'FALTOU', 'PARCIAL')),
  realizado_por text,
  realizado_em timestamptz,
  realizado_obs text check (realizado_obs is null or length(realizado_obs) <= 500),
  origem text not null default 'CADASTRO' check (origem in ('CADASTRO', 'TROCA')),
  troca_id uuid,
  removida_em timestamptz,
  removida_por text,
  criado_em timestamptz not null default now()
);
create unique index if not exists dfp_escala_alocacoes_uk on public.dfp_escala_alocacoes (turno_id, servidor_id) where removida_em is null;
create index if not exists dfp_escala_alocacoes_srv_idx on public.dfp_escala_alocacoes (servidor_id) where removida_em is null;

create table if not exists public.dfp_escala_trocas (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  alocacao_id uuid not null references public.dfp_escala_alocacoes(id),
  solicitante_id text not null references public.dfp_servidores(id),
  colega_id text not null references public.dfp_servidores(id),
  motivo text not null check (length(motivo) between 5 and 500),
  situacao text not null default 'PEDIDA' check (situacao in ('PEDIDA', 'ACEITA', 'RECUSADA_COLEGA', 'APROVADA', 'RECUSADA', 'CANCELADA')),
  respondida_em timestamptz,
  decidida_por text,
  decidida_em timestamptz,
  motivo_decisao text check (motivo_decisao is null or length(motivo_decisao) <= 500),
  criado_em timestamptz not null default now(),
  check (colega_id <> solicitante_id)
);
create unique index if not exists dfp_escala_trocas_aberta_uk on public.dfp_escala_trocas (alocacao_id) where situacao in ('PEDIDA', 'ACEITA');

-- histórico diário da disponibilidade (o núcleo guarda só a situação atual): evidência para conferir a função interna
create table if not exists public.dfp_disponibilidade_dias (
  servidor_id text not null references public.dfp_servidores(id),
  data date not null,
  tenant_id text not null references public.dfp_tenants(id),
  status text not null check (status in ('EM_CAMPO', 'ATENDIMENTO', 'INDISPONIVEL')),
  registrado_em timestamptz not null default now(),
  primary key (servidor_id, data)
);

-- ---------------------------------------------------------------------------------------------- 5. produtividade
create table if not exists public.dfp_prod_declaracoes (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  servidor_id text not null references public.dfp_servidores(id),
  item_chave text not null,
  data_inicio date not null,
  data_fim date not null,
  quantidade numeric(10,2) not null default 1 check (quantidade > 0 and quantidade <= 100),
  descricao text not null check (length(descricao) between 10 and 2000),
  evidencia jsonb not null default '{}'::jsonb check (jsonb_typeof(evidencia) = 'object'),
  situacao text not null default 'PENDENTE' check (situacao in ('PENDENTE', 'VALIDADA', 'RECUSADA', 'CANCELADA')),
  decidido_por text,
  decidido_em timestamptz,
  motivo_decisao text check (motivo_decisao is null or length(motivo_decisao) <= 1000),
  decisao_papel text,
  contestacao_motivo text check (contestacao_motivo is null or length(contestacao_motivo) <= 1000),
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  check (data_fim >= data_inicio and data_fim - data_inicio <= 62)
);
create index if not exists dfp_prod_declaracoes_srv_idx on public.dfp_prod_declaracoes (servidor_id, data_inicio);

create table if not exists public.dfp_prod_mapas (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  servidor_id text not null references public.dfp_servidores(id),
  competencia date not null check (extract(day from competencia) = 1),
  departamento text not null,
  coordenacao text not null default '',
  tabela_id bigint references public.dfp_prod_tabelas(id),
  estado text not null default 'RASCUNHO' check (estado in ('RASCUNHO', 'ENVIADO', 'CHEFIA_IMEDIATA', 'DIRETOR', 'SECRETARIO',
    'AGUARDANDO_VALIDADOR', 'AGUARDANDO_ASSINATURA_FISCAL', 'AGUARDANDO_ASSINATURA_DIRETOR', 'ASSINADO', 'ENVIADO_DP')),
  etapas text[] not null default '{}',
  etapa_atual text check (etapa_atual is null or etapa_atual in ('CHEFIA_IMEDIATA', 'DIRETOR', 'SECRETARIO')),
  validador_designado_id text references public.dfp_servidores(id),
  designado_por text,
  designado_em timestamptz,
  enviado_em timestamptz,
  enviado_atrasado boolean,
  devolvido_em timestamptz,
  devolvido_por text,
  devolvido_motivo text,
  contestado_em timestamptz,
  contestacao_motivo text,
  cadeia_completa_em timestamptz,
  numero text,
  codigo_verificacao text check (codigo_verificacao is null or codigo_verificacao ~ '^[A-HJ-NP-Z2-9]{10}$'),
  conteudo jsonb,
  hash_conteudo text,
  preparado_por text,
  preparado_em timestamptz,
  signatario_diretor_id text references public.dfp_servidores(id),
  pdf_path text,
  hash_pdf text check (hash_pdf is null or hash_pdf ~ '^[0-9a-f]{64}$'),
  gerado_por text,
  gerado_em timestamptz,
  fiscal_pdf_path text,
  fiscal_hash text check (fiscal_hash is null or fiscal_hash ~ '^[0-9a-f]{64}$'),
  fiscal_assinante text,
  fiscal_assinado_em timestamptz,
  fiscal_verificado_em timestamptz,
  diretor_pdf_path text,
  diretor_hash text check (diretor_hash is null or diretor_hash ~ '^[0-9a-f]{64}$'),
  diretor_assinante text,
  diretor_assinado_em timestamptz,
  diretor_verificado_em timestamptz,
  diretor_servidor_id text,
  congelado_em timestamptz,
  hash_congelado text,
  enviado_dp_em timestamptz,
  enviado_dp_por text,
  enviado_dp_referencia text,
  apurado_em timestamptz,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  unique (servidor_id, competencia)
);
create unique index if not exists dfp_prod_mapas_numero_uk on public.dfp_prod_mapas (tenant_id, numero) where numero is not null;
create index if not exists dfp_prod_mapas_comp_idx on public.dfp_prod_mapas (tenant_id, competencia, departamento, estado);

-- livro de lançamentos por servidor. chave_fonte identifica o fato (DOCUMENTO:<id>, FICHA:<id>, ESCALA:<item>:<dia>,
-- DESIGNACAO:<id>:<AAAA-MM>, DECLARACAO:<id>:<AAAA-MM>, ART5:<auto>, ART10:<uuid>...); competencia_fato = mês do fato
-- (o de referência quando o lançamento é ajuste num mês posterior)
create table if not exists public.dfp_prod_lancamentos (
  id bigint generated always as identity primary key,
  tenant_id text not null references public.dfp_tenants(id),
  servidor_id text not null references public.dfp_servidores(id),
  competencia date not null check (extract(day from competencia) = 1),
  competencia_fato date not null check (extract(day from competencia_fato) = 1),
  item_chave text not null,
  origem text not null check (origem in ('AUTO', 'AGENDA', 'DECLARADO', 'ART10', 'ART5')),
  chave_fonte text not null check (length(chave_fonte) between 3 and 200),
  fonte_tipo text not null,
  fonte_id text not null,
  ajuste boolean not null default false,
  data_fato date,
  hora_aparelho timestamptz,
  hora_servidor timestamptz,
  quantidade numeric(10,2) not null default 1,
  valor_unitario numeric(8,2),
  pontos numeric(10,2) not null,
  situacao text not null check (situacao in ('CONTA', 'CONFERIR', 'PENDENTE', 'RECUSADO', 'INFORMATIVO')),
  motivo text,
  detalhe jsonb not null default '{}'::jsonb,
  decidido_por text,
  decidido_em timestamptz,
  decisao_motivo text check (decisao_motivo is null or length(decisao_motivo) <= 1000),
  decisao_papel text,
  contestado_em timestamptz,
  contestacao_motivo text check (contestacao_motivo is null or length(contestacao_motivo) <= 1000),
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
create unique index if not exists dfp_prod_lancamentos_uk on public.dfp_prod_lancamentos (servidor_id, chave_fonte, item_chave, competencia, ajuste);
create index if not exists dfp_prod_lancamentos_mes_idx on public.dfp_prod_lancamentos (servidor_id, competencia);
create index if not exists dfp_prod_lancamentos_fato_idx on public.dfp_prod_lancamentos (servidor_id, competencia_fato);

create table if not exists public.dfp_prod_mapa_eventos (
  id bigint generated always as identity primary key,
  tenant_id text not null references public.dfp_tenants(id),
  mapa_id uuid not null references public.dfp_prod_mapas(id),
  acao text not null check (acao ~ '^[A-Z][A-Z0-9_]{2,40}$'),
  etapa text,
  servidor_id text,
  papel text,
  motivo text,
  detalhes jsonb not null default '{}'::jsonb,
  em timestamptz not null default clock_timestamp()
);
create index if not exists dfp_prod_mapa_eventos_idx on public.dfp_prod_mapa_eventos (mapa_id, id);

create table if not exists public.dfp_prod_mapa_assinaturas (
  id bigint generated always as identity primary key,
  tenant_id text not null references public.dfp_tenants(id),
  mapa_id uuid not null references public.dfp_prod_mapas(id),
  papel text not null check (papel in ('FISCAL', 'DIRETOR')),
  servidor_id text,
  arquivo_path text,
  hash_arquivo text not null check (hash_arquivo ~ '^[0-9a-f]{64}$'),
  hash_base text,
  status text not null check (status in ('VALIDA', 'VALIDA_SEM_CADEIA', 'INVALIDA', 'SEM_ASSINATURA')),
  aceito boolean not null,
  motivo text,
  resultado jsonb not null default '{}'::jsonb,
  assinante text,
  assinado_em timestamptz,
  nivel text,
  verificado_em timestamptz not null default now()
);
create index if not exists dfp_prod_mapa_assinaturas_idx on public.dfp_prod_mapa_assinaturas (mapa_id, id);

create table if not exists public.dfp_prod_banco (
  id bigint generated always as identity primary key,
  tenant_id text not null references public.dfp_tenants(id),
  servidor_id text not null references public.dfp_servidores(id),
  competencia date not null check (extract(day from competencia) = 1),
  tipo text not null check (tipo in ('SALDO_INICIAL', 'CREDITO', 'USO', 'DESPREZADO')),
  pontos numeric(10,2) not null check (pontos >= 0),
  saldo_apos numeric(10,2) not null check (saldo_apos >= 0),
  mapa_id uuid references public.dfp_prod_mapas(id),
  motivo text,
  registrado_por text,
  criado_em timestamptz not null default clock_timestamp()
);
create unique index if not exists dfp_prod_banco_mapa_uk on public.dfp_prod_banco (mapa_id, tipo) where mapa_id is not null;
create index if not exists dfp_prod_banco_srv_idx on public.dfp_prod_banco (servidor_id, competencia, id);

-- art. 5º, parágrafo único: motivo classificado da anulação/cancelamento de auto (preenchido pela chefia ou pelas RPCs novas)
create table if not exists public.dfp_prod_auto_motivos (
  documento_id text primary key references public.dfp_documentos(id),
  tenant_id text not null references public.dfp_tenants(id),
  classificacao text not null check (classificacao in ('NULIDADE', 'ALTERACAO_LEGAL_POSTERIOR', 'OUTRA_RAZAO_AUTORIDADE')),
  origem text not null check (origem in ('CANCELAMENTO', 'REVISAO', 'DECISAO', 'CHEFIA')),
  fundamento text not null check (length(fundamento) between 10 and 1000),
  registrado_por text not null,
  registrado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);

-- gravação única: trilha, assinaturas e banco
drop trigger if exists dfp_prod_mapa_eventos_imutavel on public.dfp_prod_mapa_eventos;
create trigger dfp_prod_mapa_eventos_imutavel before update or delete on public.dfp_prod_mapa_eventos
  for each row execute function app.bloquear_alteracao();
drop trigger if exists dfp_prod_mapa_assinaturas_imutavel on public.dfp_prod_mapa_assinaturas;
create trigger dfp_prod_mapa_assinaturas_imutavel before update or delete on public.dfp_prod_mapa_assinaturas
  for each row execute function app.bloquear_alteracao();
drop trigger if exists dfp_prod_banco_imutavel on public.dfp_prod_banco;
create trigger dfp_prod_banco_imutavel before update or delete on public.dfp_prod_banco
  for each row execute function app.bloquear_alteracao();

-- ---------------------------------------------------------------------------------------------- 6. utilitários
-- parâmetros [decidir] (docs §4, §5 e §8) com os valores propostos; o município sobrepõe em dfp_prod_tabelas.parametros
create or replace function app.prod_parametros_padrao() returns jsonb
language sql immutable set search_path = ''
as $$ select '{
  "competencia_inicial": null,
  "departamentos": ["posturas"],
  "retorno_conta_item1": true,
  "canal_conta_com_item1": false,
  "designacao_mes_parcial": "PROPORCIONAL",
  "tarefa_outro_orgao_dias": "UTEIS",
  "desconta_decisao_parcial": false,
  "integral_acumula_banco": false,
  "ordem_por_designado": true,
  "escala_parcial": "CONFERIR",
  "noturno_criterio": "MAIORIA",
  "especial_criterio": "INICIO",
  "dirigida_exige_atividade": false,
  "janela_offline_horas": 24,
  "tolerancia_relogio_minutos": 10,
  "turno_max_horas": 24,
  "declaracao_max_dias_atras": 90,
  "envio_antes_do_fim_do_mes": false,
  "lembrete_envio_dias": [3, 5],
  "janela_ajuste_meses": 12,
  "art10_max_pontos": 600,
  "orgao_proprio": "SMF"
}'::jsonb $$;

create or replace function app.prod_ts(p text) returns timestamptz
language plpgsql immutable set search_path = ''
as $$ begin
  if p is null or p !~ '^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}' then return null; end if;
  return p::timestamptz;
exception when others then return null;
end $$;

create or replace function app.uuid_seguro(p text) returns uuid
language sql immutable set search_path = ''
as $$ select case when p ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then p::uuid end $$;

-- 'AAAA-MM' → 1º dia do mês (null se inválido)
create or replace function app.prod_competencia(p text) returns date
language plpgsql immutable set search_path = ''
as $$ begin
  if p is null or p !~ '^\d{4}-(0[1-9]|1[0-2])$' then return null; end if;
  return (p || '-01')::date;
end $$;

-- mês e dia de um instante NO FUSO DO MUNICÍPIO (nunca no fuso da sessão do banco, que é UTC na nuvem)
create or replace function app.prod_mes(p_tenant text, p_ts timestamptz) returns date
language sql stable security definer set search_path = ''
as $$ select date_trunc('month', p_ts at time zone app.fuso(p_tenant))::date $$;

create or replace function app.prod_dia(p_tenant text, p_ts timestamptz) returns date
language sql stable security definer set search_path = ''
as $$ select (p_ts at time zone app.fuso(p_tenant))::date $$;

create or replace function app.prod_mes_mais(p_comp date, p_n integer) returns date
language sql immutable set search_path = ''
as $$ select (date_trunc('month', p_comp) + make_interval(months => p_n))::date $$;

-- versão da tabela vigente no último dia do mês
create or replace function app.prod_tabela(p_tenant text, p_comp date) returns public.dfp_prod_tabelas
language sql stable security definer set search_path = ''
as $$ select t.* from public.dfp_prod_tabelas t
       where t.tenant_id = p_tenant and t.vigencia_inicio <= (app.prod_mes_mais(p_comp, 1) - 1)
       order by t.vigencia_inicio desc limit 1 $$;

-- configuração efetiva do mês: cota, teto, prazos e parâmetros (padrões + os do município)
create or replace function app.prod_cfg(p_tenant text, p_comp date) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare t public.dfp_prod_tabelas := app.prod_tabela(p_tenant, p_comp);
begin
  if t.id is null then return null; end if;
  return app.prod_parametros_padrao() || t.parametros || jsonb_build_object('tabela_id', t.id, 'norma', t.norma,
    'vigencia_inicio', t.vigencia_inicio, 'cota', t.cota, 'teto_banco', t.teto_banco, 'prazo_envio_dia', t.prazo_envio_dia,
    'prazo_remessa_dias', t.prazo_remessa_dias);
end $$;

-- 1º mês apurado: o maior entre a vigência e competencia_inicial (padrão: o mês em que a tabela foi carregada)
create or replace function app.prod_inicio(p_tenant text) returns date
language sql stable security definer set search_path = ''
as $$ select min(greatest(date_trunc('month', t.vigencia_inicio)::date,
                 coalesce(date_trunc('month', app.data_valida(t.parametros->>'competencia_inicial'))::date, app.prod_mes(p_tenant, t.criado_em))))
        from public.dfp_prod_tabelas t where t.tenant_id = p_tenant $$;

-- fim do prazo de envio do mapa do mês (dia 5 do mês seguinte, inclusive), no fuso do município
create or replace function app.prod_fechamento(p_tenant text, p_comp date) returns timestamptz
language sql stable security definer set search_path = ''
as $$ select ((app.prod_mes_mais(p_comp, 1) + coalesce((app.prod_cfg(p_tenant, p_comp)->>'prazo_envio_dia')::int, 5))::timestamp
               at time zone app.fuso(p_tenant)) $$;

-- art. 6º: sábado, domingo, feriado (nacional, settings.prazos.feriados ou calendário) ou ponto facultativo
create or replace function app.prod_dia_especial(p_tenant text, p_d date) returns text
language sql stable security definer set search_path = ''
as $$ select case
  when exists (select 1 from public.dfp_prod_calendario c where c.tenant_id = p_tenant and c.data = p_d and c.tipo = 'FERIADO') then 'FERIADO'
  when app.feriado_nacional(p_d) then 'FERIADO'
  when coalesce((select (t.settings->'prazos'->'feriados') ? to_char(p_d, 'YYYY-MM-DD') from public.tenants t where t.slug = p_tenant), false) then 'FERIADO'
  when exists (select 1 from public.dfp_prod_calendario c where c.tenant_id = p_tenant and c.data = p_d and c.tipo = 'PONTO_FACULTATIVO') then 'PONTO_FACULTATIVO'
  when extract(isodow from p_d) = 6 then 'SABADO'
  when extract(isodow from p_d) = 7 then 'DOMINGO'
  end $$;

-- participação (defeito 3 da RPC antiga): fiscal, coordenador e diretor; o admin pode incluir/excluir alguém
create or replace function app.prod_participa_basico(p_s public.dfp_servidores) returns boolean
language sql stable security definer set search_path = ''
as $$ select p_s.id is not null and p_s.ativo and not coalesce(p_s.sandbox, false)
  and coalesce((select x.participa from public.dfp_prod_servidores x where x.servidor_id = p_s.id), p_s.role in ('fiscal', 'coordenador', 'diretor')) $$;

create or replace function app.prod_participa(p_s public.dfp_servidores) returns boolean
language plpgsql stable security definer set search_path = ''
as $$
declare v_cfg jsonb;
begin
  if not app.prod_participa_basico(p_s) then return false; end if;
  v_cfg := app.prod_cfg(p_s.tenant_id, app.prod_mes(p_s.tenant_id, now()));
  if v_cfg is null then return false; end if;
  return jsonb_typeof(v_cfg->'departamentos') is distinct from 'array' or (v_cfg->'departamentos') ? p_s.fiscalizacao_tipo_key;
end $$;

-- Diretor e Secretário do departamento: os cadastrados; sem cadastro, o único diretor ativo do departamento (se só houver um)
create or replace function app.prod_diretor(p_tenant text, p_dept text) returns text
language sql stable security definer set search_path = ''
as $$ select coalesce(
  (select d.diretor_id from public.dfp_prod_departamentos d join public.dfp_servidores s on s.id = d.diretor_id and s.ativo
    where d.tenant_id = p_tenant and d.departamento = p_dept),
  (select min(s.id) from public.dfp_servidores s where s.tenant_id = p_tenant and s.ativo and not s.sandbox and s.role = 'diretor'
     and s.fiscalizacao_tipo_key = p_dept having count(*) = 1)) $$;

create or replace function app.prod_secretario(p_tenant text, p_dept text) returns text
language sql stable security definer set search_path = ''
as $$ select d.secretario_id from public.dfp_prod_departamentos d join public.dfp_servidores s on s.id = d.secretario_id and s.ativo
       where d.tenant_id = p_tenant and d.departamento = p_dept $$;

-- chefia imediata: a cadastrada; padrão do FISCAL = coordenador(es) da mesma coordenação e departamento (o do coordenador e o
-- do Diretor "pulam para o nível seguinte")
create or replace function app.prod_chefes(p_servidor text) returns text[]
language sql stable security definer set search_path = ''
as $$ select case
  when x.chefia_imediata_id is not null then array[x.chefia_imediata_id]
  when s.role <> 'fiscal' or coalesce(s.coord, '') = '' then '{}'::text[]
  else coalesce((select array_agg(c.id order by c.id) from public.dfp_servidores c
                  where c.tenant_id = s.tenant_id and c.ativo and not c.sandbox and c.role = 'coordenador' and c.id <> s.id
                    and c.coord = s.coord and c.fiscalizacao_tipo_key = s.fiscalizacao_tipo_key), '{}'::text[]) end
  from public.dfp_servidores s left join public.dfp_prod_servidores x on x.servidor_id = s.id where s.id = p_servidor $$;

-- superiores na cadeia (ninguém valida o mapa de um superior): chefia imediata, Diretor e Secretário do departamento.
-- O Diretor tem acima só o Secretário; o Secretário, ninguém (salvo chefia cadastrada); o admin (papel técnico) só a cadastrada.
create or replace function app.prod_superiores(p_servidor text) returns text[]
language sql stable security definer set search_path = ''
as $$ select coalesce(array(select distinct u from unnest(
  case
    when s.id = app.prod_secretario(s.tenant_id, s.fiscalizacao_tipo_key) then array[x.chefia_imediata_id]
    when s.id = app.prod_diretor(s.tenant_id, s.fiscalizacao_tipo_key) then array[app.prod_secretario(s.tenant_id, s.fiscalizacao_tipo_key), x.chefia_imediata_id]
    when s.role = 'admin' then array[x.chefia_imediata_id]
    else app.prod_chefes(s.id) || array[app.prod_diretor(s.tenant_id, s.fiscalizacao_tipo_key), app.prod_secretario(s.tenant_id, s.fiscalizacao_tipo_key)]
  end) u where u is not null and u <> s.id), '{}'::text[])
  from public.dfp_servidores s left join public.dfp_prod_servidores x on x.servidor_id = s.id where s.id = p_servidor $$;

-- férias aprovadas, afastamento (disponibilidade INDISPONÍVEL vigente) ou cadastro inativo no dia
create or replace function app.prod_ausente(p_servidor text, p_d date) returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.dfp_ferias f where f.servidor_id = p_servidor and f.status = 'APROVADA' and p_d between f.inicio and f.fim)
  or exists (select 1 from public.dfp_disponibilidade d where d.servidor_id = p_servidor and d.status = 'INDISPONIVEL'
              and (d.ate is null or d.ate >= p_d) and app.prod_dia(d.tenant_id, d.atualizado_em) <= p_d)
  or not exists (select 1 from public.dfp_servidores s where s.id = p_servidor and s.ativo and not s.sandbox) $$;

-- substituto designado (designação do item 22, com substitui_servidor_id) no dia
create or replace function app.prod_substitutos(p_titular text, p_d date) returns text[]
language sql stable security definer set search_path = ''
as $$ select coalesce(array_agg(distinct d.servidor_id), '{}'::text[]) from public.dfp_prod_designacoes d
   join public.dfp_servidores s on s.id = d.servidor_id and s.ativo and not s.sandbox
  where d.substitui_servidor_id = p_titular and not d.cancelada and p_d between d.inicio and coalesce(d.fim, p_d) $$;

-- pode validar o mapa de p_dono: outro servidor ativo do mesmo município, que não tenha p_dono entre os seus superiores
create or replace function app.prod_elegivel(p_validador text, p_dono text) returns boolean
language sql stable security definer set search_path = ''
as $$ select p_validador is not null and p_dono is not null and p_validador <> p_dono
  and exists (select 1 from public.dfp_servidores v join public.dfp_servidores d on d.id = p_dono and d.tenant_id = v.tenant_id
               where v.id = p_validador and v.ativo and not v.sandbox)
  and not (p_dono = any(app.prod_superiores(p_validador))) $$;

-- etapas da cadeia do mapa (definidas pela chefia em 02/12/2026): [CHEFIA_IMEDIATA] → DIRETOR → [SECRETARIO]; o mapa do
-- Diretor (e o do Secretário) vai ao Secretário — sem Secretário fica AGUARDANDO_VALIDADOR até o admin designar
create or replace function app.prod_etapas(p_servidor text) returns text[]
language plpgsql stable security definer set search_path = ''
as $$
declare s public.dfp_servidores; v_dir text; v_sec text;
begin
  select * into s from public.dfp_servidores x where x.id = p_servidor;
  if s.id is null then return '{}'; end if;
  v_dir := app.prod_diretor(s.tenant_id, s.fiscalizacao_tipo_key);
  v_sec := app.prod_secretario(s.tenant_id, s.fiscalizacao_tipo_key);
  if s.id = v_dir or s.id = v_sec then return array['SECRETARIO']; end if;
  return case when exists (select 1 from unnest(app.prod_chefes(s.id)) c where c is distinct from v_dir) then array['CHEFIA_IMEDIATA'] else '{}'::text[] end
         || array['DIRETOR'] || case when v_sec is not null then array['SECRETARIO'] else '{}'::text[] end;
end $$;

create or replace function app.prod_titulares(p_servidor text, p_etapa text) returns text[]
language sql stable security definer set search_path = ''
as $$ select coalesce(array(select distinct u from unnest(case p_etapa
    when 'CHEFIA_IMEDIATA' then array(select c from unnest(app.prod_chefes(s.id)) c where c is distinct from app.prod_diretor(s.tenant_id, s.fiscalizacao_tipo_key))
    when 'DIRETOR' then array[app.prod_diretor(s.tenant_id, s.fiscalizacao_tipo_key)]
    when 'SECRETARIO' then array[app.prod_secretario(s.tenant_id, s.fiscalizacao_tipo_key)]
    else '{}'::text[] end) u where u is not null and u <> s.id), '{}'::text[])
  from public.dfp_servidores s where s.id = p_servidor $$;

-- quem pode agir AGORA na etapa atual: titular presente; se ausente, o substituto designado (item 22); senão o nível
-- seguinte da cadeia; sem ninguém, o validador designado pelo administrador. Sempre elegível (nem o dono nem subordinado dele).
create or replace function app.prod_candidatos(p_mapa public.dfp_prod_mapas, p_d date) returns table (servidor_id text, papel text)
language plpgsql stable security definer set search_path = ''
as $$
declare v_idx integer; v_et text; v_tit text[]; v_ok text[]; k integer;
begin
  if p_mapa.id is null or p_mapa.etapa_atual is null then return; end if;
  v_idx := coalesce(array_position(p_mapa.etapas, p_mapa.etapa_atual), 1);
  for k in v_idx .. coalesce(array_length(p_mapa.etapas, 1), 0) loop
    v_et := p_mapa.etapas[k];
    v_tit := app.prod_titulares(p_mapa.servidor_id, v_et);
    v_ok := array(select t from unnest(v_tit) t where not app.prod_ausente(t, p_d) and app.prod_elegivel(t, p_mapa.servidor_id));
    if cardinality(v_ok) > 0 then
      return query select t, (case when k = v_idx then 'TITULAR' else 'NIVEL_SEGUINTE' end)::text from unnest(v_ok) t;
      return;
    end if;
    v_ok := array(select distinct x from unnest(v_tit) t cross join lateral unnest(app.prod_substitutos(t, p_d)) x
                   where app.prod_ausente(t, p_d) and not app.prod_ausente(x, p_d) and app.prod_elegivel(x, p_mapa.servidor_id));
    if cardinality(v_ok) > 0 then
      return query select t, 'SUBSTITUTO'::text from unnest(v_ok) t;
      return;
    end if;
  end loop;
  if p_mapa.validador_designado_id is not null and not app.prod_ausente(p_mapa.validador_designado_id, p_d)
     and app.prod_elegivel(p_mapa.validador_designado_id, p_mapa.servidor_id) then
    return query select p_mapa.validador_designado_id, 'DESIGNADO'::text;
  end if;
end $$;

-- quem decide os ITENS (declarados e a conferir): os candidatos da 1ª etapa da cadeia do dono
create or replace function app.prod_decisores(p_mapa public.dfp_prod_mapas, p_d date) returns table (servidor_id text, papel text)
language plpgsql stable security definer set search_path = ''
as $$
declare m public.dfp_prod_mapas := p_mapa;
begin
  if cardinality(m.etapas) = 0 then m.etapas := app.prod_etapas(m.servidor_id); end if;
  m.etapa_atual := m.etapas[1];
  return query select c.servidor_id, c.papel from app.prod_candidatos(m, p_d) c;
end $$;

-- base do acesso de cadastro de escala ou de geração de mapas: PADRAO_DIRETOR, SUBSTITUTO_DIRETOR (designação do item 22
-- enquanto o Diretor está ausente), PADRAO_COORDENADOR, CONCESSAO:<id> ou null
create or replace function app.prod_acesso(p_me public.dfp_servidores, p_permissao text, p_dept text, p_coord text default null) returns text
language sql stable security definer set search_path = ''
as $$ select case
  when p_me.id is null or p_dept is null or not p_me.ativo or coalesce(p_me.sandbox, false) then null
  when p_me.id = app.prod_diretor(p_me.tenant_id, p_dept) then 'PADRAO_DIRETOR'
  when app.prod_diretor(p_me.tenant_id, p_dept) is not null and app.prod_ausente(app.prod_diretor(p_me.tenant_id, p_dept), app.hoje(p_me.tenant_id))
       and p_me.id = any(app.prod_substitutos(app.prod_diretor(p_me.tenant_id, p_dept), app.hoje(p_me.tenant_id))) then 'SUBSTITUTO_DIRETOR'
  when p_permissao = 'ESCALA_COORDENACAO' and p_me.role = 'coordenador' and p_me.coord = p_coord and p_me.fiscalizacao_tipo_key = p_dept then 'PADRAO_COORDENADOR'
  else (select 'CONCESSAO:' || pm.id from public.dfp_prod_permissoes pm
         where pm.tenant_id = p_me.tenant_id and pm.servidor_id = p_me.id and pm.revogado_em is null and pm.departamento = p_dept
           and ((pm.permissao = p_permissao and (p_permissao <> 'ESCALA_COORDENACAO' or pm.coordenacao = p_coord))
                or (p_permissao = 'ESCALA_COORDENACAO' and pm.permissao = 'ESCALA_DEPARTAMENTO'))
         order by (pm.permissao = p_permissao) desc, pm.concedido_em limit 1) end $$;

-- leitura de dados de produtividade de um servidor: ele mesmo, admin, superiores na cadeia, GERAR_MAPAS do departamento,
-- validador designado de algum mapa dele e substituto (item 22) de um superior dele
create or replace function app.prod_pode_ver_por(p_me public.dfp_servidores, p_servidor text) returns boolean
language plpgsql stable security definer set search_path = ''
as $$
declare s public.dfp_servidores;
begin
  if p_me.id is null then return false; end if;
  if p_me.id = p_servidor then return true; end if;
  select * into s from public.dfp_servidores x where x.id = p_servidor;
  if s.id is null or s.tenant_id <> p_me.tenant_id then return false; end if;
  if p_me.role = 'admin' or p_me.id = any(app.prod_superiores(s.id)) then return true; end if;
  if app.prod_acesso(p_me, 'GERAR_MAPAS', s.fiscalizacao_tipo_key) is not null then return true; end if;
  return exists (select 1 from public.dfp_prod_mapas m where m.servidor_id = s.id and m.validador_designado_id = p_me.id)
      or exists (select 1 from public.dfp_prod_designacoes d where d.servidor_id = p_me.id and not d.cancelada
                   and d.substitui_servidor_id = any(app.prod_superiores(s.id)));
end $$;

create or replace function app.prod_pode_ver(p_servidor text) returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce(app.prod_pode_ver_por((select s from public.dfp_servidores s where s.auth_user_id = auth.uid() and s.ativo limit 1), p_servidor), false) $$;

-- escalas: o departamento vê a do departamento; a coordenação só a própria equipe e a chefia (coordenador, Diretor,
-- Secretário); rascunho só quem tem o cadastro; admin vê tudo
create or replace function app.escala_visivel(p_e public.dfp_escalas, p_me public.dfp_servidores) returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce(p_me.id is not null and p_e.id is not null and p_e.tenant_id = p_me.tenant_id and (
  p_me.role = 'admin'
  or app.prod_acesso(p_me, case p_e.nivel when 'DEPARTAMENTO' then 'ESCALA_DEPARTAMENTO' else 'ESCALA_COORDENACAO' end, p_e.departamento, p_e.coordenacao) is not null
  or (p_e.situacao = 'PUBLICADA' and (
        (p_e.nivel = 'DEPARTAMENTO' and p_me.fiscalizacao_tipo_key = p_e.departamento)
     or (p_e.nivel = 'COORDENACAO' and p_me.coord = p_e.coordenacao and p_me.fiscalizacao_tipo_key = p_e.departamento)
     or (p_e.nivel = 'COORDENACAO' and p_me.id = any(array_remove(array[app.prod_diretor(p_e.tenant_id, p_e.departamento),
                                                                      app.prod_secretario(p_e.tenant_id, p_e.departamento)], null)))
     or exists (select 1 from public.dfp_escala_turnos t join public.dfp_escala_alocacoes a on a.turno_id = t.id and a.removida_em is null
                 where t.escala_id = p_e.id and a.servidor_id = p_me.id)))), false) $$;

create or replace function app.escala_pode_ver(p_escala uuid) returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce(app.escala_visivel((select e from public.dfp_escalas e where e.id = p_escala),
                                         (select s from public.dfp_servidores s where s.auth_user_id = auth.uid() and s.ativo limit 1)), false) $$;

-- meses: aberto (sem mapa ou em rascunho), congelado (mapa assinado) e o 1º mês aberto a partir de um mês
create or replace function app.prod_mes_aberto(p_servidor text, p_comp date) returns boolean
language sql stable security definer set search_path = ''
as $$ select not exists (select 1 from public.dfp_prod_mapas m where m.servidor_id = p_servidor and m.competencia = p_comp and m.estado <> 'RASCUNHO') $$;

create or replace function app.prod_mes_congelado(p_servidor text, p_comp date) returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.dfp_prod_mapas m where m.servidor_id = p_servidor and m.competencia = p_comp and m.estado in ('ASSINADO', 'ENVIADO_DP')) $$;

create or replace function app.prod_primeiro_aberto(p_servidor text, p_de date) returns date
language plpgsql stable security definer set search_path = ''
as $$
declare v date := date_trunc('month', p_de)::date; k integer := 0;
begin
  while not app.prod_mes_aberto(p_servidor, v) and k < 240 loop v := app.prod_mes_mais(v, 1); k := k + 1; end loop;
  return v;
end $$;

create or replace function app.prod_mapa_garantir(p_servidor text, p_comp date) returns public.dfp_prod_mapas
language plpgsql security definer set search_path = ''
as $$
declare m public.dfp_prod_mapas; s public.dfp_servidores;
begin
  select * into m from public.dfp_prod_mapas x where x.servidor_id = p_servidor and x.competencia = p_comp;
  if m.id is not null then return m; end if;
  select * into s from public.dfp_servidores x where x.id = p_servidor;
  insert into public.dfp_prod_mapas (tenant_id, servidor_id, competencia, departamento, coordenacao, tabela_id)
  values (s.tenant_id, s.id, p_comp, s.fiscalizacao_tipo_key, coalesce(s.coord, ''), (app.prod_tabela(s.tenant_id, p_comp)).id)
  on conflict (servidor_id, competencia) do nothing;
  select * into m from public.dfp_prod_mapas x where x.servidor_id = p_servidor and x.competencia = p_comp;
  return m;
end $$;

create or replace function app.prod_item(p_tenant text, p_comp date, p_chave text) returns public.dfp_prod_itens
language sql stable security definer set search_path = ''
as $$ select i.* from public.dfp_prod_itens i where i.tabela_id = (app.prod_tabela(p_tenant, p_comp)).id and i.chave = p_chave and i.ativo $$;

-- retificação: o documento-raiz (o original) e o último da cadeia
create or replace function app.prod_doc_raiz(p_id text) returns text
language plpgsql stable security definer set search_path = ''
as $$
declare v text := p_id; v_ant text; k integer := 0;
begin
  loop
    select d.retifica_documento_id into v_ant from public.dfp_documentos d where d.id = v;
    exit when v_ant is null or k > 20;
    v := v_ant; k := k + 1;
  end loop;
  return v;
end $$;

create or replace function app.prod_doc_final(p_id text) returns public.dfp_documentos
language plpgsql stable security definer set search_path = ''
as $$
declare d public.dfp_documentos; k integer := 0;
begin
  select * into d from public.dfp_documentos x where x.id = p_id;
  while d.retificado_por_documento_id is not null and k < 20 loop
    select * into d from public.dfp_documentos x where x.id = d.retificado_por_documento_id;
    k := k + 1;
  end loop;
  return d;
end $$;

create or replace function app.prod_evento(p_mapa public.dfp_prod_mapas, p_acao text, p_etapa text, p_servidor text, p_papel text,
  p_motivo text default null, p_detalhes jsonb default '{}'::jsonb) returns void
language sql security definer set search_path = ''
as $$ insert into public.dfp_prod_mapa_eventos (tenant_id, mapa_id, acao, etapa, servidor_id, papel, motivo, detalhes)
      values (p_mapa.tenant_id, p_mapa.id, p_acao, p_etapa, p_servidor, p_papel, left(p_motivo, 1000), coalesce(p_detalhes, '{}'::jsonb)) $$;

-- aviso no sino (dfp_notificacoes) sem derrubar a operação: se a restrição de tipos for refeita sem os tipos da 2.15, o aviso
-- é descartado com um WARNING e a ação (publicar, validar, assinar...) continua
create or replace function app.prod_notificar(p_tenant text, p_servidor text, p_tipo text, p_ref text, p_dedup text, p_titulo text, p_msg text)
returns boolean language plpgsql security definer set search_path = ''
as $$ begin
  return app.notificar(p_tenant, p_servidor, p_tipo, p_ref, p_dedup, p_titulo, p_msg);
exception when check_violation or foreign_key_violation then
  raise warning 'DFP: aviso % não gravado (%)', p_tipo, sqlerrm;
  return false;
end $$;

create or replace function app.prod_nome(p_servidor text) returns text
language sql stable security definer set search_path = ''
as $$ select s.nome from public.dfp_servidores s where s.id = p_servidor $$;

-- ---------------------------------------------------------------------------------------------- 7. classificação do turno (art. 6º)
-- dia de referência = dia do início (o turno que cruza a meia-noite conta 1 dia); noturno = horas entre 18h e 6h pelo critério
-- (MAIORIA/INTEGRAL/QUALQUER); sábado, domingo, feriado ou ponto facultativo PREVALECE (item 14/19 vale mais). Quem cadastra
-- não escolhe o item: o sistema mostra a pontuação que o turno vai gerar.
create or replace function app.escala_classificar(p_tenant text, p_tipo text, p_inicio timestamptz, p_fim timestamptz)
returns table (dia_referencia date, classe text, item_chave text, especial text, horas numeric, horas_noturnas numeric, pontos numeric)
language plpgsql stable security definer set search_path = ''
as $$
declare v_tz text := app.fuso(p_tenant); li timestamp; lf timestamp; v_cfg jsonb; v_not boolean; v_esp text; v_cls text[]; c text;
        v_item public.dfp_prod_itens; v_tid bigint;
begin
  li := p_inicio at time zone v_tz; lf := p_fim at time zone v_tz;
  dia_referencia := li::date;
  v_cfg := app.prod_cfg(p_tenant, date_trunc('month', li)::date);
  horas := round((extract(epoch from (lf - li)) / 3600.0)::numeric, 2);
  select round((coalesce(sum(extract(epoch from (least(lf, g.d + interval '30 hours') - greatest(li, g.d + interval '18 hours'))))
                  filter (where least(lf, g.d + interval '30 hours') > greatest(li, g.d + interval '18 hours')), 0) / 3600.0)::numeric, 2)
    into horas_noturnas from generate_series((li::date - 1)::timestamp, lf::date::timestamp, interval '1 day') g(d);
  v_not := case coalesce(v_cfg->>'noturno_criterio', 'MAIORIA') when 'INTEGRAL' then horas_noturnas >= horas
                                                                 when 'QUALQUER' then horas_noturnas > 0 else horas_noturnas * 2 > horas end;
  v_esp := app.prod_dia_especial(p_tenant, dia_referencia);
  if v_esp is null and coalesce(v_cfg->>'especial_criterio', 'INICIO') = 'QUALQUER_PARTE' then
    select app.prod_dia_especial(p_tenant, g.d::date) into v_esp
      from generate_series(li::date::timestamp, (lf - interval '1 microsecond')::date::timestamp, interval '1 day') g(d)
     where app.prod_dia_especial(p_tenant, g.d::date) is not null order by g.d limit 1;
  end if;
  especial := v_esp;
  v_tid := (v_cfg->>'tabela_id')::bigint;
  v_cls := case when p_tipo = 'FUNCAO_INTERNA' then array['INTERNA']
                else case when v_esp is not null then array['ESPECIAL'] else '{}'::text[] end
                     || case when v_not then array['NOTURNO'] else '{}'::text[] end || array['DIURNO'] end;
  foreach c in array v_cls loop
    select i.* into v_item from public.dfp_prod_itens i
     where i.tabela_id = v_tid and i.ativo and i.regra_fonte = 'ESCALA' and (i.fonte_param->'tipos') ? p_tipo
       and coalesce(i.fonte_param->>'classe', c) = c
     order by i.ordem, i.chave limit 1;
    if v_item.chave is not null then classe := c; item_chave := v_item.chave; pontos := v_item.pontos; exit; end if;
  end loop;
  classe := coalesce(classe, v_cls[1]);
  return next;
end $$;

-- ---------------------------------------------------------------------------------------------- 8. fatos que pontuam
-- Um fato = (chave_fonte, item). qualifica=false: o fato existe mas não vale (ex.: cancelado) — manter_travado=true: se já
-- contou em mês que saiu do rascunho, NÃO se estorna (o desconto do auto é o do art. 5º; os demais documentos o decreto não
-- desconta). Situações: CONTA, CONFERIR (chefia confere: relógio divergente, chegou depois do fechamento, sem classificação,
-- realizado parcial...), PENDENTE (declarado aguardando a chefia), RECUSADO, INFORMATIVO (não soma).
create or replace function app.prod_fatos(p_s public.dfp_servidores, p_desde date, p_ate date)
returns table (chave_fonte text, fonte_tipo text, fonte_id text, item_chave text, origem text, competencia_fato date, data_fato date,
               hora_aparelho timestamptz, hora_servidor timestamptz, quantidade numeric, valor_unitario numeric, pontos numeric,
               situacao text, motivo text, detalhe jsonb, qualifica boolean, manter_travado boolean)
language plpgsql stable security definer set search_path = ''
as $$
declare t text := p_s.tenant_id; v_tz text := app.fuso(p_s.tenant_id);
        v_ini timestamptz := (p_desde::timestamp at time zone app.fuso(p_s.tenant_id)) - interval '3 days';
        v_fim timestamptz := (app.prod_mes_mais(p_ate, 1)::timestamp at time zone app.fuso(p_s.tenant_id)) + interval '3 days';
        v_hoje date := app.hoje(p_s.tenant_id);
begin
  -- 1. DOCUMENTOS (itens 6–9): só o original da cadeia de retificação conta (uma vez, no mês do original); vale o tipo e a
  --    situação do último da cadeia; cancelado/rascunho não contam (auto cancelado: motivo do art. 5º, parágrafo único);
  --    duas horas: aparelho (emitido_em) e chegada ao servidor (created_at)
  return query
  with recursive cad as (
    select d.id as raiz, d.id as cur, 0 as prof from public.dfp_documentos d
     where d.tenant_id = t and d.fiscal_id = p_s.id and d.retifica_documento_id is null and d.status_doc <> 'RASCUNHO'
       and (d.emitido_em between v_ini and v_fim or d.created_at between v_ini and v_fim)
    union all
    select c.raiz, n.id, c.prof + 1 from cad c join public.dfp_documentos o on o.id = c.cur
      join public.dfp_documentos n on n.id = o.retificado_por_documento_id where c.prof < 20
  ), fin as (select distinct on (c.raiz) c.raiz, c.cur from cad c order by c.raiz, c.prof desc),
  b as (
    select r.id, r.numero_doc, r.data_fato, r.emitido_em, r.created_at, r.demanda_id, f2.id as fin_id, f2.tipo as fin_tipo,
           f2.numero_doc as fin_numero, f2.status_doc = 'CANCELADO' as cancelado, f2.cancelado_em,
           (r.emitido_em <= r.created_at + make_interval(mins => coalesce((k.cfg->>'tolerancia_relogio_minutos')::int, 10))
            and r.created_at - r.emitido_em <= make_interval(hours => coalesce((k.cfg->>'janela_offline_horas')::int, 24))) as coerente,
           k.cfg
      from fin f join public.dfp_documentos r on r.id = f.raiz join public.dfp_documentos f2 on f2.id = f.cur
      cross join lateral (select app.prod_cfg(t, app.prod_mes(t, r.emitido_em)) as cfg) k
  ), c as (
    select b.*, case when b.coerente or b.emitido_em <= b.created_at then app.prod_mes(t, b.emitido_em) else app.prod_mes(t, b.created_at) end as comp
      from b
  ), e as (
    select c.*, i.chave, i.pontos as valor, am.classificacao,
           (c.fin_tipo = 'AUTO DE INFRAÇÃO') as auto, app.prod_fechamento(t, c.comp) as fechamento
      from c cross join lateral (select app.prod_cfg(t, c.comp) as cfg2) k2
      join public.dfp_prod_itens i on i.tabela_id = (k2.cfg2->>'tabela_id')::bigint and i.ativo and i.regra_fonte = 'DOCUMENTO'
                                  and i.fonte_param->>'tipo' = c.fin_tipo
      left join lateral (select x.classificacao from public.dfp_prod_auto_motivos x where x.documento_id in (c.fin_id, c.id)
                          order by (x.documento_id = c.fin_id) desc limit 1) am on true
     where c.comp between p_desde and p_ate
  )
  select 'DOCUMENTO:' || e.id, 'DOCUMENTO'::text, e.id, e.chave, 'AUTO'::text, e.comp, e.data_fato, e.emitido_em, e.created_at,
         1::numeric, e.valor, e.valor,
         case when e.cancelado and e.auto and e.classificacao is null then 'CONFERIR'
              when e.cancelado then 'CONTA'
              when not e.coerente then 'CONFERIR'
              when e.created_at >= e.fechamento then 'CONFERIR' else 'CONTA' end,
         case when e.cancelado and e.auto and e.classificacao is null then 'AUTO_CANCELADO_SEM_CLASSIFICACAO'
              when e.cancelado then 'ART5_PU_' || e.classificacao
              when not e.coerente then 'RELOGIO_DIVERGENTE'
              when e.created_at >= e.fechamento then 'CHEGOU_APOS_FECHAMENTO' end,
         jsonb_strip_nulls(jsonb_build_object('numero', e.numero_doc, 'tipo', e.fin_tipo, 'data_fato', e.data_fato, 'demanda_id', e.demanda_id,
           'hora_aparelho', e.emitido_em, 'hora_servidor', e.created_at, 'retificado_por', case when e.fin_id <> e.id then e.fin_numero end,
           'cancelado_em', case when e.cancelado then e.cancelado_em end, 'classificacao_art5', e.classificacao)),
         (not e.cancelado) or (e.auto and coalesce(e.classificacao, '') <> 'NULIDADE'),
         e.cancelado
    from e;

  -- 2. FICHAS (itens 1, 4 e 5): concluída e validada pela chefia, mês da conclusão (servidor; a hora do aparelho entra quando
  --    o app gravar payload.concluidaEmDispositivo); a mesma ficha validada de novo não conta duas vezes (art. 11); canal
  --    Consulta Prévia / CI-OS pontua o item próprio (no lugar do 1, salvo canal_conta_com_item1); retorno conforme parâmetro
  return query
  with m as (
    select d.id, d.numero_ficha, d.concluida_em, d.validacao_em, d.payload->>'canal' as canal, d.payload->>'tipoAcao' as tipo_acao,
           d.razao_social, app.prod_ts(d.payload->>'concluidaEmDispositivo') as ha
      from public.dfp_demandas d
     where d.tenant_id = t and d.fiscal_id = p_s.id and d.status = 'Concluída' and d.validacao_status = 'Validada' and d.concluida_em is not null
       and d.concluida_em between v_ini and v_fim and coalesce(d.numero_ficha, '') not like 'TESTE-%'
       and coalesce(d.payload->>'isTest', 'false') <> 'true' and d.id not like 'd\_test\_%'
  ), c as (
    select m.*, (m.ha is null or (m.ha <= m.concluida_em + make_interval(mins => coalesce((k.cfg->>'tolerancia_relogio_minutos')::int, 10))
                 and m.concluida_em - m.ha <= make_interval(hours => coalesce((k.cfg->>'janela_offline_horas')::int, 24)))) as coerente
      from m cross join lateral (select app.prod_cfg(t, app.prod_mes(t, m.concluida_em)) as cfg) k
  ), c2 as (
    select c.*, case when c.ha is not null and (c.coerente or c.ha <= c.concluida_em) then app.prod_mes(t, c.ha) else app.prod_mes(t, c.concluida_em) end as comp
      from c
  ), e as (
    select c2.*, i.chave, i.pontos as valor, i.regra_fonte, k.cfg
      from c2 cross join lateral (select app.prod_cfg(t, c2.comp) as cfg) k
      join public.dfp_prod_itens i on i.tabela_id = (k.cfg->>'tabela_id')::bigint and i.ativo
       and ((i.regra_fonte = 'FICHA_CANAL' and exists (select 1 from jsonb_array_elements_text(coalesce(i.fonte_param->'canais', '[]'::jsonb)) x
                                                         where lower(btrim(x)) = lower(btrim(coalesce(c2.canal, '')))))
         or (i.regra_fonte = 'FICHA' and (coalesce((k.cfg->>'canal_conta_com_item1')::boolean, false)
             or not exists (select 1 from public.dfp_prod_itens j where j.tabela_id = i.tabela_id and j.ativo and j.regra_fonte = 'FICHA_CANAL'
                              and exists (select 1 from jsonb_array_elements_text(coalesce(j.fonte_param->'canais', '[]'::jsonb)) x
                                           where lower(btrim(x)) = lower(btrim(coalesce(c2.canal, ''))))))))
     where c2.comp between p_desde and p_ate
       and (coalesce((k.cfg->>'retorno_conta_item1')::boolean, true) or coalesce(c2.tipo_acao, '') !~* '^retorno')
  )
  select 'FICHA:' || e.id, 'DEMANDA'::text, e.id, e.chave, 'AUTO'::text, e.comp, app.prod_dia(t, coalesce(e.ha, e.concluida_em)),
         e.ha, e.concluida_em, 1::numeric, e.valor, e.valor,
         case when e.coerente then 'CONTA' else 'CONFERIR' end, case when not e.coerente then 'RELOGIO_DIVERGENTE' end,
         jsonb_strip_nulls(jsonb_build_object('ficha', nullif(e.numero_ficha, ''), 'demanda_id', e.id, 'canal', e.canal, 'tipo_acao', e.tipo_acao,
           'razao_social', nullif(e.razao_social, ''), 'concluida_em', e.concluida_em, 'validada_em', e.validacao_em)),
         true, false
    from e;

  -- 3. AUTO DE APREENSÃO (item 10): 1 por auto registrado (os itens apreendidos não contam separados)
  return query
  select 'APREENSAO:' || a.id, 'APREENSAO'::text, a.id::text, i.chave, 'AUTO'::text, app.prod_mes(t, a.criado_em), app.prod_dia(t, a.criado_em),
         null::timestamptz, a.criado_em, 1::numeric, i.pontos, i.pontos, 'CONTA'::text, null::text,
         jsonb_strip_nulls(jsonb_build_object('numero', a.numero, 'deposito', a.deposito, 'demanda_id', a.demanda_id, 'documento_id', a.documento_id)),
         true, false
    from public.dfp_apreensoes a
    cross join lateral (select app.prod_cfg(t, app.prod_mes(t, a.criado_em)) as cfg) k
    join public.dfp_prod_itens i on i.tabela_id = (k.cfg->>'tabela_id')::bigint and i.ativo and i.regra_fonte = 'APREENSAO'
   where a.tenant_id = t and a.fiscal_id = p_s.id and a.criado_em between v_ini and v_fim
     and app.prod_mes(t, a.criado_em) between p_desde and p_ate;

  -- 4. EMBARGO OU INTERDIÇÃO (item 11): 1 por ATO — lacres da mesma demanda (ou documento/endereço), mesmo tipo e mesmo dia contam 1
  return query
  with l as (
    select x.*, app.prod_dia(t, x.aplicado_em) as dia,
           coalesce(nullif(x.demanda_id, ''), nullif(x.documento_id, ''), nullif(btrim(x.endereco), ''), x.id::text) as grupo
      from public.dfp_lacres x
     where x.tenant_id = t and x.aplicado_por = p_s.id and x.aplicado_em between v_ini and v_fim
  ), g as (
    select l.tipo, l.grupo, l.dia, min(l.aplicado_em) as em, array_agg(l.numero order by l.numero) as numeros
      from l group by l.tipo, l.grupo, l.dia
  )
  select 'LACRE:' || g.tipo || ':' || md5(g.grupo) || ':' || g.dia, 'LACRE_ATO'::text, g.tipo || ':' || md5(g.grupo) || ':' || g.dia,
         i.chave, 'AUTO'::text, date_trunc('month', g.dia)::date, g.dia, null::timestamptz, g.em, 1::numeric, i.pontos, i.pontos,
         'CONTA'::text, null::text, jsonb_build_object('tipo', g.tipo, 'lacres', to_jsonb(g.numeros), 'referencia', g.grupo), true, false
    from g cross join lateral (select app.prod_cfg(t, date_trunc('month', g.dia)::date) as cfg) k
    join public.dfp_prod_itens i on i.tabela_id = (k.cfg->>'tabela_id')::bigint and i.ativo and i.regra_fonte = 'LACRE_ATO'
                                and coalesce(i.fonte_param->'tipos', '["INTERDICAO", "EMBARGO"]'::jsonb) ? g.tipo
   where date_trunc('month', g.dia)::date between p_desde and p_ate;

  -- 5. DOCUMENTO DE VISTORIA FISCAL (item 21, proposta do doc §8.2): revistoria concluída (cumprida; descumprida = fiscal do auto)
  return query
  select 'REVISTORIA:' || r.id, 'REVISTORIA'::text, r.id::text, i.chave, 'AUTO'::text, app.prod_mes(t, r.atualizado_em),
         app.prod_dia(t, r.atualizado_em), null::timestamptz, r.atualizado_em, 1::numeric, i.pontos, i.pontos, 'CONTA'::text, null::text,
         jsonb_strip_nulls(jsonb_build_object('intimacao', r.numero_doc, 'resultado', r.status, 'razao_social', nullif(r.razao_social, ''))), true, false
    from public.dfp_revistorias r
    left join public.dfp_documentos a on a.id = r.resultado_documento_id
    cross join lateral (select app.prod_cfg(t, app.prod_mes(t, r.atualizado_em)) as cfg) k
    join public.dfp_prod_itens i on i.tabela_id = (k.cfg->>'tabela_id')::bigint and i.ativo and i.regra_fonte = 'REVISTORIA'
   where r.tenant_id = t and r.status in ('CUMPRIDA', 'DESCUMPRIDA') and r.atualizado_em between v_ini and v_fim
     and (case when r.status = 'DESCUMPRIDA' and a.id is not null then a.fiscal_id else r.fiscal_id end) = p_s.id
     and app.prod_mes(t, r.atualizado_em) between p_desde and p_ate;

  -- 6. ESCALAS (itens 12–19 e 27): só o REALIZADO de escala publicada; 1 por dia e item (art. 6º pela classificação)
  return query
  with a as (
    select al.id as aloc, al.realizado, al.realizado_em, tu.id as turno, tu.tipo, tu.inicio, tu.fim, e.base_cadastro, e.titulo, e.nivel,
           x.dia_referencia as dia, x.classe, x.item_chave as item, x.especial, x.horas, x.horas_noturnas
      from public.dfp_escala_alocacoes al
      join public.dfp_escala_turnos tu on tu.id = al.turno_id and tu.cancelado_em is null
      join public.dfp_escalas e on e.id = tu.escala_id and e.situacao = 'PUBLICADA'
      cross join lateral app.escala_classificar(t, tu.tipo, tu.inicio, tu.fim) x
     where al.servidor_id = p_s.id and al.removida_em is null and al.realizado in ('COMPARECEU', 'PARCIAL')
       and tu.dia_referencia between p_desde and app.prod_mes_mais(p_ate, 1) - 1
  ), a2 as (
    select a.*, (select count(*) from public.dfp_documentos d where d.fiscal_id = p_s.id and d.emitido_em between a.inicio and a.fim
                   and d.status_doc <> 'RASCUNHO')
              + (select count(*) from public.dfp_demandas m where m.fiscal_id = p_s.id and m.tenant_id = t and m.concluida_em between a.inicio and a.fim) as atividade
      from a
  ), g as (
    select a2.item, a2.dia, bool_or(a2.realizado = 'COMPARECEU') as compareceu,
           bool_or(a2.tipo = 'DIRIGIDA' and a2.atividade = 0) as sem_atividade,
           bool_or(a2.tipo = 'DIRIGIDA' and a2.base_cadastro like 'CONCESSAO:%') as por_designado,
           max(a2.realizado_em) as em,
           jsonb_agg(jsonb_build_object('alocacao_id', a2.aloc, 'turno_id', a2.turno, 'tipo', a2.tipo, 'inicio', a2.inicio, 'fim', a2.fim,
             'classe', a2.classe, 'especial', a2.especial, 'horas', a2.horas, 'horas_noturnas', a2.horas_noturnas, 'realizado', a2.realizado,
             'escala', a2.titulo, 'atividade_registrada', a2.atividade) order by a2.inicio) as turnos
      from a2 where a2.item is not null group by a2.item, a2.dia
  )
  select 'ESCALA:' || g.item || ':' || g.dia, 'ESCALA'::text, g.item || ':' || g.dia, g.item, 'AGENDA'::text, date_trunc('month', g.dia)::date,
         g.dia, null::timestamptz, g.em, 1::numeric, i.pontos, i.pontos,
         case when not g.compareceu and coalesce(k.cfg->>'escala_parcial', 'CONFERIR') = 'CONFERIR' then 'CONFERIR'
              when g.sem_atividade and coalesce((k.cfg->>'dirigida_exige_atividade')::boolean, false) then 'CONFERIR'
              when g.por_designado and not coalesce((k.cfg->>'ordem_por_designado')::boolean, true) then 'CONFERIR'
              else 'CONTA' end,
         case when not g.compareceu and coalesce(k.cfg->>'escala_parcial', 'CONFERIR') = 'CONFERIR' then 'ESCALA_PARCIAL'
              when g.sem_atividade and coalesce((k.cfg->>'dirigida_exige_atividade')::boolean, false) then 'DIRIGIDA_SEM_ATIVIDADE'
              when g.por_designado and not coalesce((k.cfg->>'ordem_por_designado')::boolean, true) then 'ORDEM_POR_DESIGNADO' end,
         jsonb_build_object('turnos', g.turnos),
         g.compareceu or coalesce(k.cfg->>'escala_parcial', 'CONFERIR') <> 'NAO_CONTA', false
    from g cross join lateral (select app.prod_cfg(t, date_trunc('month', g.dia)::date) as cfg) k
    join public.dfp_prod_itens i on i.tabela_id = (k.cfg->>'tabela_id')::bigint and i.chave = g.item
   where date_trunc('month', g.dia)::date between p_desde and p_ate;

  -- 7. DESIGNAÇÕES (itens 22–26, 29; arts. 7º/8º integral): por mês do período; mês parcial proporcional ou integral
  --    (parâmetro); item 26 por dia (úteis ou corridos)
  return query
  with d as (
    select x.*, g.m::date as m from public.dfp_prod_designacoes x
     cross join lateral generate_series(greatest(date_trunc('month', x.inicio), p_desde::timestamp),
                                        least(date_trunc('month', coalesce(x.fim, v_hoje)), p_ate::timestamp), interval '1 month') g(m)
     where x.servidor_id = p_s.id and x.tenant_id = t and not x.cancelada
  ), q as (
    select d.*, k.cfg, i.chave, i.pontos as valor, i.unidade,
           greatest(d.inicio, d.m) as ini, least(coalesce(d.fim, app.prod_mes_mais(d.m, 1) - 1), app.prod_mes_mais(d.m, 1) - 1) as fim_m,
           (app.prod_mes_mais(d.m, 1) - d.m) as dias_mes
      from d cross join lateral (select app.prod_cfg(t, d.m) as cfg) k
      join public.dfp_prod_itens i on i.tabela_id = (k.cfg->>'tabela_id')::bigint and i.ativo and i.chave = d.item_chave and i.regra_fonte = 'DESIGNACAO'
  ), r as (
    select q.*, (q.fim_m - q.ini + 1) as corridos,
           (select count(*) from generate_series(q.ini::timestamp, q.fim_m::timestamp, interval '1 day') z(dd)
             where app.prod_dia_especial(t, z.dd::date) is null) as uteis
      from q where q.fim_m >= q.ini
  ), s as (
    select r.*, case when r.unidade = 'POR_DIA' then (case when coalesce(r.cfg->>'tarefa_outro_orgao_dias', 'UTEIS') = 'CORRIDOS' then r.corridos else r.uteis end)::numeric
                     when coalesce(r.cfg->>'designacao_mes_parcial', 'PROPORCIONAL') = 'INTEGRAL' then 1::numeric
                     else round(r.corridos::numeric / r.dias_mes, 4) end as qtd
      from r
  )
  select 'DESIGNACAO:' || s.id || ':' || to_char(s.m, 'YYYY-MM'), 'DESIGNACAO'::text, s.id::text || ':' || to_char(s.m, 'YYYY-MM'), s.chave,
         'AGENDA'::text, s.m, s.ini, null::timestamptz, s.criado_em, round(s.qtd, 2), s.valor, round(s.qtd * s.valor),
         'CONTA'::text, null::text,
         jsonb_strip_nulls(jsonb_build_object('designacao_id', s.id, 'ato', s.ato, 'inicio', s.inicio, 'fim', s.fim, 'orgao', s.orgao,
           'substitui', s.substitui_servidor_id, 'dias_no_mes', s.corridos, 'dias_uteis', s.uteis, 'dias_mes', s.dias_mes,
           'regra', case when s.unidade = 'POR_DIA' then coalesce(s.cfg->>'tarefa_outro_orgao_dias', 'UTEIS')
                         else coalesce(s.cfg->>'designacao_mes_parcial', 'PROPORCIONAL') end)),
         s.qtd > 0, false
    from s where s.qtd > 0;

  -- 8. DECLARADOS (itens 2, 3, 20, 28, 30): por mês do período; validação da chefia imediata
  return query
  with d as (
    select x.*, g.m::date as m from public.dfp_prod_declaracoes x
     cross join lateral generate_series(date_trunc('month', x.data_inicio), date_trunc('month', x.data_fim), interval '1 month') g(m)
     where x.servidor_id = p_s.id and x.tenant_id = t and x.situacao <> 'CANCELADA'
  ), q as (
    select d.*, i.chave, i.pontos as valor, i.unidade,
           case when i.unidade = 'POR_DIA' then (least(d.data_fim, app.prod_mes_mais(d.m, 1) - 1) - greatest(d.data_inicio, d.m) + 1)::numeric
                when d.m = date_trunc('month', d.data_inicio)::date then d.quantidade else 0 end as qtd
      from d cross join lateral (select app.prod_cfg(t, d.m) as cfg) k
      join public.dfp_prod_itens i on i.tabela_id = (k.cfg->>'tabela_id')::bigint and i.chave = d.item_chave
     where d.m between p_desde and p_ate
  )
  select 'DECLARACAO:' || q.id || ':' || to_char(q.m, 'YYYY-MM'), 'DECLARACAO'::text, q.id::text, q.chave, 'DECLARADO'::text, q.m,
         greatest(q.data_inicio, q.m), null::timestamptz, q.criado_em, q.qtd, q.valor, round(q.qtd * q.valor),
         case q.situacao when 'VALIDADA' then 'CONTA' when 'RECUSADA' then 'RECUSADO' else 'PENDENTE' end, null::text,
         jsonb_strip_nulls(jsonb_build_object('declaracao_id', q.id, 'descricao', q.descricao, 'evidencia', q.evidencia, 'inicio', q.data_inicio,
           'fim', q.data_fim, 'motivo_decisao', q.motivo_decisao, 'contestacao', q.contestacao_motivo)),
         true, false
    from q where q.qtd > 0;
end $$;

-- Desconto do art. 5º (2º passo, depois dos créditos): auto ANULADO (decisão final procedente; parcial só com o parâmetro),
-- anulado em revisão (art. 65, 2.14) ou CANCELADO depois de contar em mês que saiu do rascunho. Desconta, no mês seguinte
-- ao da decisão, o que o auto efetivamente pontuou. Parágrafo único: só a NULIDADE desconta; a decisão de mérito presume
-- nulidade (a chefia pode registrar ALTERACAO_LEGAL_POSTERIOR/OUTRA_RAZAO_AUTORIDADE); revisão e cancelamento sem
-- classificação ficam A CONFERIR (a chefia classifica).
create or replace function app.prod_fatos_art5(p_s public.dfp_servidores, p_desde date, p_ate date)
returns table (chave_fonte text, fonte_tipo text, fonte_id text, item_chave text, origem text, competencia_fato date, data_fato date,
               hora_aparelho timestamptz, hora_servidor timestamptz, quantidade numeric, valor_unitario numeric, pontos numeric,
               situacao text, motivo text, detalhe jsonb, qualifica boolean, manter_travado boolean)
language plpgsql stable security definer set search_path = ''
as $$
declare t text := p_s.tenant_id; r record; v_ev jsonb := '{}'::jsonb; k text; v jsonb; v_raiz text; v_net numeric; v_lnet numeric;
        v_item text; v_cls text; v_cfg jsonb; v_comp date; v_ini timestamptz;
begin
  v_ini := (app.prod_mes_mais(p_desde, -1)::timestamp at time zone app.fuso(t));
  -- (a) decisão vigente do contencioso (maior instância com mérito) PROCEDENTE, sem reexame pendente
  for r in
    select distinct on (c.documento_id) c.documento_id, c.status, c.instancia, to_jsonb(c) as j
      from public.dfp_contencioso c join public.dfp_documentos d on d.id = c.documento_id
     where c.tenant_id = t and d.tipo = 'AUTO DE INFRAÇÃO' and c.status in ('PROCEDENTE', 'IMPROCEDENTE', 'PARCIAL')
       and (d.fiscal_id = p_s.id or d.retifica_documento_id is not null)
     order by c.documento_id, c.instancia desc
  loop
    continue when not (r.status = 'PROCEDENTE' or (r.status = 'PARCIAL' and coalesce((app.prod_cfg(t, p_ate)->>'desconta_decisao_parcial')::boolean, false)));
    continue when coalesce((r.j->>'reexame_pendente')::boolean, false);
    v_raiz := app.prod_doc_raiz(r.documento_id);
    v := jsonb_build_object('em', coalesce(app.prod_ts(r.j->>'reexame_decidido_em'), app.prod_ts(r.j->>'decidido_em')), 'origem', 'DECISAO',
                            'documento_id', r.documento_id, 'instancia', r.instancia, 'resultado', r.status);
    if (v->>'em') is not null and (not (v_ev ? v_raiz) or (v->>'em')::timestamptz < (v_ev->v_raiz->>'em')::timestamptz) then
      v_ev := v_ev || jsonb_build_object(v_raiz, v);
    end if;
  end loop;
  -- (b) revisão de ofício (2.14, art. 65): ANULAR
  if to_regclass('public.dfp_auto_revisoes') is not null then
    for r in execute 'select x.documento_id, x.revisado_em from public.dfp_auto_revisoes x join public.dfp_documentos d on d.id = x.documento_id
                       where x.tenant_id = $1 and x.acao = ''ANULAR'' and (d.fiscal_id = $2 or d.retifica_documento_id is not null)' using t, p_s.id loop
      v_raiz := app.prod_doc_raiz(r.documento_id);
      v := jsonb_build_object('em', r.revisado_em, 'origem', 'REVISAO', 'documento_id', r.documento_id);
      if not (v_ev ? v_raiz) or r.revisado_em < (v_ev->v_raiz->>'em')::timestamptz then v_ev := v_ev || jsonb_build_object(v_raiz, v); end if;
    end loop;
  end if;
  -- (c) cancelamento do auto (o último da cadeia) depois que o crédito ficou em mês fora do rascunho
  for r in
    select d.id, f.id as fin_id, f.cancelado_em from public.dfp_documentos d
     cross join lateral app.prod_doc_final(d.id) f
     where d.tenant_id = t and d.fiscal_id = p_s.id and d.retifica_documento_id is null and f.tipo = 'AUTO DE INFRAÇÃO'
       and f.status_doc = 'CANCELADO' and f.cancelado_em is not null
  loop
    v := jsonb_build_object('em', r.cancelado_em, 'origem', 'CANCELAMENTO', 'documento_id', r.fin_id);
    if not (v_ev ? r.id) or r.cancelado_em < (v_ev->r.id->>'em')::timestamptz then v_ev := v_ev || jsonb_build_object(r.id, v); end if;
  end loop;

  for k, v in select * from jsonb_each(v_ev) loop
    continue when not exists (select 1 from public.dfp_documentos d where d.id = k and d.fiscal_id = p_s.id);
    continue when (v->>'em')::timestamptz < v_ini;
    v_comp := app.prod_mes_mais(app.prod_mes(t, (v->>'em')::timestamptz), 1);
    continue when v_comp < p_desde or v_comp > app.prod_mes_mais(p_ate, 1);
    -- o que o auto pontuou: tudo (decisão/revisão) ou só o que já saiu do rascunho (cancelamento)
    select coalesce(sum(l.pontos) filter (where l.situacao = 'CONTA'), 0),
           coalesce(sum(l.pontos) filter (where l.situacao = 'CONTA' and not app.prod_mes_aberto(l.servidor_id, l.competencia)), 0),
           min(l.item_chave)
      into v_net, v_lnet, v_item
      from public.dfp_prod_lancamentos l where l.servidor_id = p_s.id and l.chave_fonte = 'DOCUMENTO:' || k;
    if v->>'origem' = 'CANCELAMENTO' then v_net := v_lnet; end if;
    continue when coalesce(v_net, 0) = 0 or v_item is null;
    select am.classificacao into v_cls from public.dfp_prod_auto_motivos am
     where am.documento_id in (k, v->>'documento_id') order by (am.documento_id = v->>'documento_id') desc limit 1;
    chave_fonte := 'ART5:' || k; fonte_tipo := case v->>'origem' when 'DECISAO' then 'CONTENCIOSO' when 'REVISAO' then 'REVISAO' else 'CANCELAMENTO' end;
    fonte_id := k; item_chave := v_item; origem := 'ART5'; competencia_fato := v_comp; data_fato := app.prod_dia(t, (v->>'em')::timestamptz);
    hora_aparelho := null; hora_servidor := (v->>'em')::timestamptz; quantidade := 1; valor_unitario := null; pontos := -v_net;
    manter_travado := false; qualifica := true;
    situacao := case when coalesce(v_cls, case when v->>'origem' = 'DECISAO' then 'NULIDADE' end) = 'NULIDADE' then 'CONTA'
                     when v_cls is null then 'CONFERIR' else 'INFORMATIVO' end;
    motivo := case when situacao = 'CONFERIR' then 'ART5_SEM_CLASSIFICACAO' when situacao = 'INFORMATIVO' then 'ART5_PU_' || v_cls
                   when v_cls is null then 'ART5_NULIDADE_PRESUMIDA' else 'ART5_NULIDADE' end;
    if situacao = 'INFORMATIVO' then pontos := 0; end if;
    detalhe := jsonb_strip_nulls(v || jsonb_build_object('auto', (select d.numero_doc from public.dfp_documentos d where d.id = k),
                 'pontos_atribuidos', v_net, 'classificacao', v_cls, 'decisao_em', v->>'em'));
    return next;
  end loop;
end $$;

-- ---------------------------------------------------------------------------------------------- 9. apuração (livro reconciliado)
-- Para cada (chave_fonte, item): sem histórico em mês fora do rascunho, o lançamento fica no mês do fato (ou, se esse mês já
-- saiu do rascunho, no 1º mês aberto seguinte, como AJUSTE); com histórico, a diferença entre o devido e o que já contou vira
-- um AJUSTE no 1º mês aberto depois do último mês travado (nunca reescreve o passado). Idempotente: rodar de novo não muda
-- nada. A decisão da chefia sobre um item A CONFERIR é mantida enquanto o motivo for o mesmo.
create or replace function app.prod_reconciliar(p_s public.dfp_servidores, p_desde date, p_ate date, p_art5 boolean) returns integer
language plpgsql security definer set search_path = ''
as $$
declare k record; f record; v_old public.dfp_prod_lancamentos; v_ref public.dfp_prod_lancamentos; v_trav date[]; v_lnet numeric;
        v_lcnt integer; v_lpend boolean; v_lmax date; v_lfato date; v_alvo date; v_pontos numeric; v_sit text; v_mot text; v_qtd numeric;
        v_aj boolean; v_dec boolean; v_det jsonb; n integer := 0;
begin
  v_trav := array(select m.competencia from public.dfp_prod_mapas m where m.servidor_id = p_s.id and m.estado <> 'RASCUNHO');
  for k in
    select x.chave_fonte, x.item_chave from pg_temp._prod_fatos x
    union
    select l.chave_fonte, l.item_chave from public.dfp_prod_lancamentos l
     where l.servidor_id = p_s.id and l.competencia_fato between p_desde and p_ate and l.origem <> 'ART10' and ((l.origem = 'ART5') = p_art5)
  loop
    select * into f from pg_temp._prod_fatos x where x.chave_fonte = k.chave_fonte and x.item_chave = k.item_chave limit 1;
    select coalesce(sum(l.pontos) filter (where l.situacao = 'CONTA'), 0), count(*), coalesce(bool_or(l.situacao in ('CONFERIR', 'PENDENTE')), false),
           max(l.competencia), min(l.competencia_fato)
      into v_lnet, v_lcnt, v_lpend, v_lmax, v_lfato
      from public.dfp_prod_lancamentos l
     where l.servidor_id = p_s.id and l.chave_fonte = k.chave_fonte and l.item_chave = k.item_chave and l.competencia = any(v_trav);
    continue when v_lpend;   -- há decisão pendente num mapa que já está na cadeia: decide-se lá
    v_old := null;
    select * into v_old from public.dfp_prod_lancamentos l
     where l.servidor_id = p_s.id and l.chave_fonte = k.chave_fonte and l.item_chave = k.item_chave and not (l.competencia = any(v_trav))
     order by (l.decidido_em is not null) desc, l.id limit 1;
    v_ref := null; v_det := null;
    if v_lcnt = 0 then
      if f.chave_fonte is null or not f.qualifica then
        delete from public.dfp_prod_lancamentos l
         where l.servidor_id = p_s.id and l.chave_fonte = k.chave_fonte and l.item_chave = k.item_chave and not (l.competencia = any(v_trav));
        if found then n := n + 1; end if;
        continue;
      end if;
      v_alvo := f.competencia_fato;
      while v_alvo = any(v_trav) loop v_alvo := app.prod_mes_mais(v_alvo, 1); end loop;
      v_pontos := f.pontos; v_sit := f.situacao; v_mot := f.motivo; v_qtd := f.quantidade; v_aj := v_alvo <> f.competencia_fato;
      v_det := f.detalhe;
    else
      if f.chave_fonte is not null and (f.manter_travado   -- documento cancelado depois do mês travado: não se estorna aqui
         or (f.qualifica and f.situacao = 'CONFERIR' and exists (   -- já conferido pela chefia num mês travado, pelo mesmo motivo: vale a decisão
               select 1 from public.dfp_prod_lancamentos l where l.servidor_id = p_s.id and l.chave_fonte = k.chave_fonte and l.item_chave = k.item_chave
                  and l.competencia = any(v_trav) and l.decidido_em is not null and l.motivo is not distinct from f.motivo))) then
        delete from public.dfp_prod_lancamentos l
         where l.servidor_id = p_s.id and l.chave_fonte = k.chave_fonte and l.item_chave = k.item_chave and not (l.competencia = any(v_trav));
        if found then n := n + 1; end if;
        continue;
      end if;
      select * into v_ref from public.dfp_prod_lancamentos l
       where l.servidor_id = p_s.id and l.chave_fonte = k.chave_fonte and l.item_chave = k.item_chave and l.competencia = any(v_trav)
       order by l.competencia desc, l.id desc limit 1;
      if f.chave_fonte is not null and f.qualifica and f.situacao in ('CONFERIR', 'PENDENTE') then
        v_pontos := f.pontos - v_lnet; v_sit := f.situacao; v_mot := f.motivo;
      else
        v_pontos := (case when f.chave_fonte is not null and f.qualifica and f.situacao = 'CONTA' then f.pontos else 0 end) - v_lnet;
        v_sit := 'CONTA'; v_mot := case when f.chave_fonte is null or not f.qualifica then 'ESTORNO' else 'AJUSTE' end;
      end if;
      if v_pontos = 0 and v_sit = 'CONTA' then
        delete from public.dfp_prod_lancamentos l
         where l.servidor_id = p_s.id and l.chave_fonte = k.chave_fonte and l.item_chave = k.item_chave and not (l.competencia = any(v_trav));
        if found then n := n + 1; end if;
        continue;
      end if;
      v_alvo := app.prod_mes_mais(v_lmax, 1);
      while v_alvo = any(v_trav) loop v_alvo := app.prod_mes_mais(v_alvo, 1); end loop;
      v_qtd := sign(v_pontos); v_aj := true;
      v_det := coalesce(f.detalhe, v_ref.detalhe, '{}'::jsonb) || jsonb_build_object('ajuste_de', v_lnet, 'competencia_original',
                 to_char(coalesce(f.competencia_fato, v_lfato), 'YYYY-MM'), 'lancamento_original_id', v_ref.id);
    end if;
    v_dec := v_old.id is not null and v_old.decidido_em is not null and v_sit = 'CONFERIR' and v_old.motivo is not distinct from v_mot;
    if v_dec then v_sit := v_old.situacao; end if;
    perform app.prod_mapa_garantir(p_s.id, v_alvo);
    delete from public.dfp_prod_lancamentos l
     where l.servidor_id = p_s.id and l.chave_fonte = k.chave_fonte and l.item_chave = k.item_chave and not (l.competencia = any(v_trav))
       and l.id <> coalesce(v_old.id, -1);
    if v_old.id is null then
      insert into public.dfp_prod_lancamentos (tenant_id, servidor_id, competencia, competencia_fato, item_chave, origem, chave_fonte, fonte_tipo,
        fonte_id, ajuste, data_fato, hora_aparelho, hora_servidor, quantidade, valor_unitario, pontos, situacao, motivo, detalhe)
      values (p_s.tenant_id, p_s.id, v_alvo, coalesce(f.competencia_fato, v_lfato), k.item_chave, coalesce(f.origem, v_ref.origem), k.chave_fonte,
        coalesce(f.fonte_tipo, v_ref.fonte_tipo), coalesce(f.fonte_id, v_ref.fonte_id), v_aj, coalesce(f.data_fato, v_ref.data_fato),
        coalesce(f.hora_aparelho, v_ref.hora_aparelho), coalesce(f.hora_servidor, v_ref.hora_servidor), v_qtd,
        coalesce(f.valor_unitario, v_ref.valor_unitario), v_pontos, v_sit, v_mot, coalesce(v_det, '{}'::jsonb));
      n := n + 1;
    elsif (v_old.competencia, v_old.ajuste, v_old.pontos, v_old.situacao, v_old.motivo, v_old.quantidade, v_old.detalhe, v_old.competencia_fato,
           v_old.data_fato, v_old.hora_aparelho, v_old.hora_servidor, v_old.valor_unitario)
          is distinct from (v_alvo, v_aj, v_pontos, v_sit, v_mot, v_qtd, coalesce(v_det, '{}'::jsonb), coalesce(f.competencia_fato, v_lfato),
           coalesce(f.data_fato, v_ref.data_fato), coalesce(f.hora_aparelho, v_ref.hora_aparelho), coalesce(f.hora_servidor, v_ref.hora_servidor),
           coalesce(f.valor_unitario, v_ref.valor_unitario)) then
      update public.dfp_prod_lancamentos set competencia = v_alvo, ajuste = v_aj, pontos = v_pontos, situacao = v_sit, motivo = v_mot,
             quantidade = v_qtd, detalhe = coalesce(v_det, '{}'::jsonb), competencia_fato = coalesce(f.competencia_fato, v_lfato),
             data_fato = coalesce(f.data_fato, v_ref.data_fato), hora_aparelho = coalesce(f.hora_aparelho, v_ref.hora_aparelho),
             hora_servidor = coalesce(f.hora_servidor, v_ref.hora_servidor), valor_unitario = coalesce(f.valor_unitario, v_ref.valor_unitario),
             decidido_por = case when v_dec then decidido_por end, decidido_em = case when v_dec then decidido_em end,
             decisao_motivo = case when v_dec then decisao_motivo end, decisao_papel = case when v_dec then decisao_papel end,
             atualizado_em = now()
       where id = v_old.id;
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;

create or replace function app.prod_apurar(p_servidor text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare s public.dfp_servidores; v_ini date; v_ate date; v_desde date; v_cfg jsonb; n1 integer; n2 integer;
begin
  select * into s from public.dfp_servidores x where x.id = p_servidor;
  if s.id is null then raise exception 'DFP: servidor não encontrado' using errcode = '22023'; end if;
  v_ini := app.prod_inicio(s.tenant_id);
  if v_ini is null then return jsonb_build_object('status', 'SEM_TABELA'); end if;
  v_ate := date_trunc('month', app.hoje(s.tenant_id))::date;
  if v_ate < v_ini then return jsonb_build_object('status', 'ANTES_DO_INICIO', 'inicio', to_char(v_ini, 'YYYY-MM')); end if;
  v_cfg := app.prod_cfg(s.tenant_id, v_ate);
  v_desde := greatest(v_ini, app.prod_mes_mais(app.prod_primeiro_aberto(s.id, v_ini), -coalesce((v_cfg->>'janela_ajuste_meses')::int, 12)));
  perform pg_advisory_xact_lock(hashtext('dfp_prod_apurar:' || s.id));
  if to_regclass('pg_temp._prod_fatos') is null then
    create temp table _prod_fatos (chave_fonte text, fonte_tipo text, fonte_id text, item_chave text, origem text,
      competencia_fato date, data_fato date, hora_aparelho timestamptz, hora_servidor timestamptz, quantidade numeric, valor_unitario numeric,
      pontos numeric, situacao text, motivo text, detalhe jsonb, qualifica boolean, manter_travado boolean) on commit drop;
  end if;
  delete from pg_temp._prod_fatos;
  insert into pg_temp._prod_fatos select * from app.prod_fatos(s, v_desde, v_ate);
  n1 := app.prod_reconciliar(s, v_desde, app.prod_mes_mais(v_ate, 1), false);
  delete from pg_temp._prod_fatos;
  insert into pg_temp._prod_fatos select * from app.prod_fatos_art5(s, v_desde, v_ate);
  n2 := app.prod_reconciliar(s, v_desde, app.prod_mes_mais(v_ate, 1), true);
  delete from pg_temp._prod_fatos;
  perform app.prod_mapa_garantir(s.id, v_ate);
  update public.dfp_prod_mapas m set apurado_em = now(), departamento = s.fiscalizacao_tipo_key, coordenacao = coalesce(s.coord, ''),
         tabela_id = (app.prod_tabela(s.tenant_id, m.competencia)).id, atualizado_em = now()
   where m.servidor_id = s.id and m.estado = 'RASCUNHO';
  return jsonb_build_object('status', 'OK', 'desde', to_char(v_desde, 'YYYY-MM'), 'ate', to_char(v_ate, 'YYYY-MM'), 'alterados', n1 + n2);
end $$;

-- ---------------------------------------------------------------------------------------------- 10. cálculo do mês e banco
-- art. 3º cota; art. 4º excedente ao banco até o teto (o resto é desprezado) e uso do saldo para completar a cota, limitado ao
-- saldo; art. 5º descontos somam no mês (podem consumir o banco); arts. 7º/8º integral: o mapa mostra a cota e o excedente
-- não vai ao banco (parâmetro). O saldo anterior é o do último mês congelado.
create or replace function app.prod_mapa_calcular(p_mapa public.dfp_prod_mapas) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_cfg jsonb := app.prod_cfg(p_mapa.tenant_id, p_mapa.competencia); v_tid bigint; v_cota numeric; v_teto numeric; v_total numeric;
        v_integral boolean; v_pend integer; v_ant numeric; v_prov boolean; v_exc numeric := 0; v_cred numeric := 0; v_desp numeric := 0;
        v_uso numeric := 0; v_final numeric; v_neg numeric := 0; v_exc_int numeric := 0; v_itens jsonb; v_aj jsonb; v_desc jsonb;
        v_p_itens numeric; v_p_aj numeric; v_p_desc numeric;
begin
  if v_cfg is null then return null; end if;
  v_tid := (v_cfg->>'tabela_id')::bigint; v_cota := (v_cfg->>'cota')::numeric; v_teto := (v_cfg->>'teto_banco')::numeric;
  select coalesce(sum(l.pontos) filter (where l.situacao = 'CONTA'), 0),
         coalesce(bool_or(l.situacao = 'CONTA' and coalesce(i.fonte_param->>'integral', 'false') = 'true'), false),
         count(*) filter (where l.situacao in ('CONFERIR', 'PENDENTE')),
         coalesce(sum(l.pontos) filter (where l.situacao = 'CONTA' and not l.ajuste and l.origem <> 'ART5'), 0),
         coalesce(sum(l.pontos) filter (where l.situacao = 'CONTA' and l.ajuste and l.origem <> 'ART5'), 0),
         coalesce(sum(l.pontos) filter (where l.situacao = 'CONTA' and l.origem = 'ART5'), 0)
    into v_total, v_integral, v_pend, v_p_itens, v_p_aj, v_p_desc
    from public.dfp_prod_lancamentos l left join public.dfp_prod_itens i on i.tabela_id = v_tid and i.chave = l.item_chave
   where l.servidor_id = p_mapa.servidor_id and l.competencia = p_mapa.competencia;
  select b.saldo_apos into v_ant from public.dfp_prod_banco b where b.servidor_id = p_mapa.servidor_id and b.competencia < p_mapa.competencia
   order by b.competencia desc, b.id desc limit 1;
  v_ant := coalesce(v_ant, 0);
  v_prov := exists (select 1 from public.dfp_prod_mapas m where m.servidor_id = p_mapa.servidor_id and m.competencia < p_mapa.competencia
                     and m.estado not in ('ASSINADO', 'ENVIADO_DP')
                     and exists (select 1 from public.dfp_prod_lancamentos l where l.servidor_id = m.servidor_id and l.competencia = m.competencia));
  if v_integral and not coalesce((v_cfg->>'integral_acumula_banco')::boolean, false) then
    if v_total >= v_cota then v_final := v_cota; v_exc_int := v_total - v_cota;
    else v_uso := least(v_cota - v_total, v_ant); v_final := v_total + v_uso; end if;
  elsif v_total >= v_cota then
    v_exc := v_total - v_cota; v_cred := least(v_exc, greatest(v_teto - v_ant, 0)); v_desp := v_exc - v_cred; v_final := v_cota;
  else
    v_uso := least(v_cota - v_total, v_ant); v_final := v_total + v_uso;
  end if;
  if v_final < 0 then v_neg := -v_final; v_final := 0; end if;
  select jsonb_agg(jsonb_build_object('chave', i.chave, 'numero', i.numero, 'descricao', i.descricao, 'unidade', i.unidade, 'forma', i.forma,
           'valor_unitario', i.pontos, 'quantidade', coalesce(x.qtd, 0), 'valor_total', coalesce(x.tot, 0)) order by i.numero nulls last, i.ordem, i.chave)
    into v_itens
    from public.dfp_prod_itens i
    left join (select l.item_chave, sum(l.quantidade) as qtd, sum(l.pontos) as tot from public.dfp_prod_lancamentos l
                where l.servidor_id = p_mapa.servidor_id and l.competencia = p_mapa.competencia and l.situacao = 'CONTA' and not l.ajuste
                  and l.origem <> 'ART5' group by l.item_chave) x on x.item_chave = i.chave
   where i.tabela_id = v_tid and (i.ativo or x.qtd is not null);
  select jsonb_agg(jsonb_build_object('lancamento_id', l.id, 'item', l.item_chave, 'numero', i.numero, 'competencia_original', to_char(l.competencia_fato, 'YYYY-MM'),
           'pontos', l.pontos, 'motivo', l.motivo, 'fonte', l.chave_fonte) order by l.competencia_fato, l.id)
    into v_aj from public.dfp_prod_lancamentos l left join public.dfp_prod_itens i on i.tabela_id = v_tid and i.chave = l.item_chave
   where l.servidor_id = p_mapa.servidor_id and l.competencia = p_mapa.competencia and l.situacao = 'CONTA' and l.ajuste and l.origem <> 'ART5';
  select jsonb_agg(jsonb_build_object('lancamento_id', l.id, 'auto', l.detalhe->>'auto', 'decisao', l.detalhe->>'origem', 'decisao_em', l.detalhe->>'decisao_em',
           'pontos', l.pontos, 'situacao', l.situacao, 'motivo', l.motivo, 'classificacao', l.detalhe->>'classificacao') order by l.id)
    into v_desc from public.dfp_prod_lancamentos l
   where l.servidor_id = p_mapa.servidor_id and l.competencia = p_mapa.competencia and l.origem = 'ART5';
  return jsonb_build_object('competencia', to_char(p_mapa.competencia, 'YYYY-MM'),
    'tabela', jsonb_build_object('id', v_tid, 'norma', v_cfg->>'norma', 'vigencia_inicio', v_cfg->>'vigencia_inicio'),
    'itens', coalesce(v_itens, '[]'::jsonb), 'ajustes', coalesce(v_aj, '[]'::jsonb), 'descontos_art5', coalesce(v_desc, '[]'::jsonb),
    'totais', jsonb_build_object('pontos_itens', v_p_itens, 'ajustes', v_p_aj, 'descontos_art5', v_p_desc, 'pontos_apurados', v_total,
      'cota', v_cota, 'excedente', v_exc, 'credito_banco', v_cred, 'desprezado', v_desp, 'uso_banco', v_uso, 'pontos_finais', v_final,
      'integral', v_integral, 'excedente_integral_sem_credito', v_exc_int, 'desconto_nao_absorvido', v_neg, 'pendencias', v_pend),
    'banco', jsonb_build_object('teto', v_teto, 'saldo_anterior', v_ant, 'credito', v_cred, 'uso', v_uso, 'desprezado', v_desp,
      'saldo_final', v_ant + v_cred - v_uso, 'saldo_anterior_provisorio', v_prov));
end $$;

-- alertas do mapa (§5.12): dedicação exclusiva com pontos de campo no dia, declaração duplicada, dois plantões no mesmo dia
create or replace function app.prod_alertas_mapa(p_mapa public.dfp_prod_mapas) returns jsonb
language sql stable security definer set search_path = ''
as $$ select coalesce(jsonb_agg(a order by a->>'codigo', a->>'data'), '[]'::jsonb) from (
  select jsonb_build_object('codigo', 'DEDICACAO_EXCLUSIVA', 'data', l.data_fato, 'mensagem',
           'Dedicação exclusiva (grupo de trabalho/curso) no dia com pontos de campo: ' || string_agg(distinct l.item_chave, ', ')) as a
    from public.dfp_prod_declaracoes x
    join public.dfp_prod_itens i on i.tabela_id = (app.prod_tabela(x.tenant_id, p_mapa.competencia)).id and i.chave = x.item_chave
                                 and coalesce(i.fonte_param->>'dedicacao_exclusiva', 'false') = 'true'
    join public.dfp_prod_lancamentos l on l.servidor_id = x.servidor_id and l.origem in ('AUTO', 'AGENDA') and l.situacao in ('CONTA', 'CONFERIR')
                                       and l.data_fato between x.data_inicio and x.data_fim and l.competencia_fato = p_mapa.competencia
   where x.servidor_id = p_mapa.servidor_id and x.situacao in ('PENDENTE', 'VALIDADA')
   group by l.data_fato
  union all
  select jsonb_build_object('codigo', 'DECLARACAO_DUPLICADA', 'data', x.data_inicio, 'mensagem',
           'Declarações do mesmo item com períodos que se sobrepõem (' || x.item_chave || ')')
    from public.dfp_prod_declaracoes x join public.dfp_prod_declaracoes y on y.servidor_id = x.servidor_id and y.item_chave = x.item_chave
     and y.id > x.id and y.situacao in ('PENDENTE', 'VALIDADA') and daterange(y.data_inicio, y.data_fim, '[]') && daterange(x.data_inicio, x.data_fim, '[]')
   where x.servidor_id = p_mapa.servidor_id and x.situacao in ('PENDENTE', 'VALIDADA')
     and date_trunc('month', x.data_inicio)::date <= p_mapa.competencia and x.data_fim >= p_mapa.competencia
  union all
  select jsonb_build_object('codigo', 'DOIS_PLANTOES_DIA', 'data', l.data_fato, 'mensagem', 'Mais de um plantão/turno pontuado no mesmo dia')
    from public.dfp_prod_lancamentos l
   where l.servidor_id = p_mapa.servidor_id and l.competencia = p_mapa.competencia and l.fonte_tipo = 'ESCALA' and l.situacao in ('CONTA', 'CONFERIR')
   group by l.data_fato having count(*) > 1) z $$;

create or replace function app.prod_lancamento_json(l public.dfp_prod_lancamentos) returns jsonb
language sql stable security definer set search_path = ''
as $$ select jsonb_strip_nulls(jsonb_build_object('id', l.id, 'item', l.item_chave, 'numero', i.numero, 'descricao', i.descricao, 'origem', l.origem,
  'fonte_tipo', l.fonte_tipo, 'fonte_id', l.fonte_id, 'chave_fonte', l.chave_fonte, 'competencia', to_char(l.competencia, 'YYYY-MM'),
  'competencia_fato', to_char(l.competencia_fato, 'YYYY-MM'), 'ajuste', l.ajuste, 'data_fato', l.data_fato, 'hora_aparelho', l.hora_aparelho,
  'hora_servidor', l.hora_servidor, 'quantidade', l.quantidade, 'valor_unitario', l.valor_unitario, 'pontos', l.pontos, 'situacao', l.situacao,
  'motivo', l.motivo, 'detalhe', l.detalhe, 'decidido_por', app.prod_nome(l.decidido_por), 'decidido_em', l.decidido_em,
  'decisao_motivo', l.decisao_motivo, 'decisao_papel', l.decisao_papel, 'contestacao_motivo', l.contestacao_motivo))
  from (select 1) z left join public.dfp_prod_itens i on i.tabela_id = (app.prod_tabela(l.tenant_id, l.competencia)).id and i.chave = l.item_chave $$;

create or replace function app.prod_mapa_json(p_mapa public.dfp_prod_mapas, p_me public.dfp_servidores, p_detalhe boolean default true) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare s public.dfp_servidores; v_hoje date := app.hoje(p_mapa.tenant_id); v_cfg jsonb; v_prazo date; v_cand jsonb; v_dec boolean;
        v_cadeia boolean; v_val boolean;
begin
  select * into s from public.dfp_servidores x where x.id = p_mapa.servidor_id;
  v_cfg := app.prod_cfg(p_mapa.tenant_id, p_mapa.competencia);
  v_prazo := app.prod_mes_mais(p_mapa.competencia, 1) + coalesce((v_cfg->>'prazo_envio_dia')::int, 5) - 1;
  select coalesce(jsonb_agg(jsonb_build_object('servidor_id', c.servidor_id, 'nome', app.prod_nome(c.servidor_id), 'papel', c.papel)), '[]'::jsonb)
    into v_cand from app.prod_candidatos(p_mapa, v_hoje) c;
  v_cadeia := p_mapa.estado in ('ENVIADO', 'CHEFIA_IMEDIATA', 'DIRETOR', 'SECRETARIO', 'AGUARDANDO_VALIDADOR') and p_mapa.cadeia_completa_em is null;
  v_val := v_cadeia and exists (select 1 from app.prod_candidatos(p_mapa, v_hoje) c where c.servidor_id = p_me.id);
  v_dec := (p_mapa.estado = 'RASCUNHO' or (p_mapa.estado in ('ENVIADO', 'AGUARDANDO_VALIDADOR') and p_mapa.etapa_atual = p_mapa.etapas[1]))
           and exists (select 1 from app.prod_decisores(p_mapa, v_hoje) c where c.servidor_id = p_me.id);
  return jsonb_build_object(
    'mapa', jsonb_strip_nulls(jsonb_build_object('id', p_mapa.id, 'competencia', to_char(p_mapa.competencia, 'YYYY-MM'), 'estado', p_mapa.estado,
      'etapa_atual', p_mapa.etapa_atual, 'etapas', to_jsonb(case when cardinality(p_mapa.etapas) > 0 then p_mapa.etapas else app.prod_etapas(p_mapa.servidor_id) end),
      'departamento', p_mapa.departamento, 'coordenacao', p_mapa.coordenacao, 'prazo_envio', v_prazo,
      'atrasado', p_mapa.estado = 'RASCUNHO' and v_hoje > v_prazo, 'enviado_em', p_mapa.enviado_em, 'enviado_atrasado', p_mapa.enviado_atrasado,
      'devolvido_em', p_mapa.devolvido_em, 'devolvido_por', app.prod_nome(p_mapa.devolvido_por), 'devolvido_motivo', p_mapa.devolvido_motivo,
      'contestado_em', p_mapa.contestado_em, 'contestacao_motivo', p_mapa.contestacao_motivo, 'cadeia_completa_em', p_mapa.cadeia_completa_em,
      'validador_designado', app.prod_nome(p_mapa.validador_designado_id), 'numero', p_mapa.numero, 'codigo_verificacao', p_mapa.codigo_verificacao,
      'pdf_path', p_mapa.pdf_path, 'hash_pdf', p_mapa.hash_pdf, 'gerado_em', p_mapa.gerado_em, 'signatario_diretor', app.prod_nome(p_mapa.signatario_diretor_id),
      'assinatura_fiscal', case when p_mapa.fiscal_hash is not null then jsonb_build_object('assinante', p_mapa.fiscal_assinante, 'em', p_mapa.fiscal_assinado_em,
        'hash', p_mapa.fiscal_hash, 'pdf_path', p_mapa.fiscal_pdf_path) end,
      'assinatura_diretor', case when p_mapa.diretor_hash is not null then jsonb_build_object('assinante', p_mapa.diretor_assinante, 'em', p_mapa.diretor_assinado_em,
        'hash', p_mapa.diretor_hash, 'pdf_path', p_mapa.diretor_pdf_path) end,
      'congelado_em', p_mapa.congelado_em, 'hash_congelado', p_mapa.hash_congelado, 'enviado_dp_em', p_mapa.enviado_dp_em, 'apurado_em', p_mapa.apurado_em)),
    'servidor', jsonb_build_object('id', s.id, 'nome', s.nome, 'matricula', s.matricula, 'coordenacao', s.coord, 'cargo', s.role),
    'calculo', case when p_mapa.hash_conteudo is not null then p_mapa.conteudo->'calculo' else app.prod_mapa_calcular(p_mapa) end,
    'lancamentos', case when p_detalhe then coalesce((select jsonb_agg(app.prod_lancamento_json(l) order by l.origem = 'ART5', l.item_chave, l.data_fato, l.id)
        from public.dfp_prod_lancamentos l where l.servidor_id = p_mapa.servidor_id and l.competencia = p_mapa.competencia), '[]'::jsonb) end,
    'alertas', app.prod_alertas_mapa(p_mapa),
    'trilha', coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('acao', e.acao, 'etapa', e.etapa, 'servidor', app.prod_nome(e.servidor_id),
        'papel', e.papel, 'motivo', e.motivo, 'em', e.em)) order by e.id) from public.dfp_prod_mapa_eventos e where e.mapa_id = p_mapa.id), '[]'::jsonb),
    'validadores', v_cand,
    'pode', jsonb_build_object(
      'enviar', p_me.id = p_mapa.servidor_id and p_mapa.estado = 'RASCUNHO'
                and (v_hoje >= app.prod_mes_mais(p_mapa.competencia, 1) or coalesce((v_cfg->>'envio_antes_do_fim_do_mes')::boolean, false)),
      'validar', v_val, 'decidir_itens', v_dec,
      'devolver', v_val or (p_mapa.estado in ('AGUARDANDO_ASSINATURA_FISCAL', 'AGUARDANDO_ASSINATURA_DIRETOR') and p_me.id = p_mapa.signatario_diretor_id),
      'contestar', p_me.id = p_mapa.servidor_id and p_mapa.estado in ('CHEFIA_IMEDIATA', 'DIRETOR', 'SECRETARIO', 'AGUARDANDO_VALIDADOR', 'AGUARDANDO_ASSINATURA_FISCAL'),
      'designar_validador', p_me.role = 'admin' and p_me.tenant_id = p_mapa.tenant_id and v_cadeia,
      'gerar', p_mapa.cadeia_completa_em is not null and p_mapa.estado in ('CHEFIA_IMEDIATA', 'DIRETOR', 'SECRETARIO')
               and app.prod_acesso(p_me, 'GERAR_MAPAS', p_mapa.departamento) is not null,
      'assinar', case when p_mapa.estado = 'AGUARDANDO_ASSINATURA_FISCAL' and p_me.id = p_mapa.servidor_id then 'FISCAL'
                      when p_mapa.estado = 'AGUARDANDO_ASSINATURA_DIRETOR' and p_me.id = p_mapa.signatario_diretor_id then 'DIRETOR' end));
end $$;

-- ---------------------------------------------------------------------------------------------- 11. travas (gatilhos)
-- lançamento: só entra/sai/muda em mês aberto (rascunho); com o mapa na cadeia, só a DECISÃO do item muda; cadeia completa,
-- gerado ou assinado: nada muda (acerto = ajuste no mês seguinte)
create or replace function app.prod_lancamentos_guarda() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare r public.dfp_prod_lancamentos := case when tg_op = 'DELETE' then old else new end; m public.dfp_prod_mapas;
begin
  if tg_op = 'UPDATE' and (new.servidor_id, new.competencia) is distinct from (old.servidor_id, old.competencia)
     and not app.prod_mes_aberto(old.servidor_id, old.competencia) then
    raise exception 'DFP: o mês % já saiu do rascunho — acerto vai como ajuste no mês seguinte', to_char(old.competencia, 'MM/YYYY') using errcode = '42501';
  end if;
  select * into m from public.dfp_prod_mapas x where x.servidor_id = r.servidor_id and x.competencia = r.competencia;
  if m.id is null or m.estado = 'RASCUNHO' then return r; end if;
  if tg_op = 'UPDATE' and m.cadeia_completa_em is null and m.estado in ('ENVIADO', 'CHEFIA_IMEDIATA', 'DIRETOR', 'SECRETARIO', 'AGUARDANDO_VALIDADOR')
     and (to_jsonb(new) - array['situacao', 'decidido_por', 'decidido_em', 'decisao_motivo', 'decisao_papel', 'contestado_em', 'contestacao_motivo', 'atualizado_em'])
         = (to_jsonb(old) - array['situacao', 'decidido_por', 'decidido_em', 'decisao_motivo', 'decisao_papel', 'contestado_em', 'contestacao_motivo', 'atualizado_em']) then
    return r;
  end if;
  raise exception 'DFP: o mapa de % de % já saiu do rascunho (%): o lançamento não muda — acerto vai como ajuste no mês seguinte',
    to_char(m.competencia, 'MM/YYYY'), m.servidor_id, m.estado using errcode = '42501';
end $$;
drop trigger if exists dfp_prod_lancamentos_guarda on public.dfp_prod_lancamentos;
create trigger dfp_prod_lancamentos_guarda before insert or update or delete on public.dfp_prod_lancamentos
  for each row execute function app.prod_lancamentos_guarda();

-- mapa congelado (assinado): só a remessa ao DP muda; mapa fora do rascunho não se apaga
create or replace function app.prod_mapas_guarda() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_livres text[] := array['estado', 'enviado_dp_em', 'enviado_dp_por', 'enviado_dp_referencia', 'atualizado_em'];
begin
  if tg_op = 'DELETE' then
    if old.estado <> 'RASCUNHO' or exists (select 1 from public.dfp_prod_lancamentos l where l.servidor_id = old.servidor_id and l.competencia = old.competencia) then
      raise exception 'DFP: mapa com lançamentos ou fora do rascunho não se apaga' using errcode = '42501';
    end if;
    return old;
  end if;
  if old.estado in ('ASSINADO', 'ENVIADO_DP') and ((to_jsonb(new) - v_livres) <> (to_jsonb(old) - v_livres)
       or not (new.estado = old.estado or (old.estado = 'ASSINADO' and new.estado = 'ENVIADO_DP'))) then
    raise exception 'DFP: mapa assinado e congelado (hash %): não muda — acerto vai como ajuste no mês seguinte', left(old.hash_congelado, 12) using errcode = '42501';
  end if;
  new.atualizado_em := now();
  return new;
end $$;
drop trigger if exists dfp_prod_mapas_guarda on public.dfp_prod_mapas;
create trigger dfp_prod_mapas_guarda before update or delete on public.dfp_prod_mapas
  for each row execute function app.prod_mapas_guarda();

-- tabela de pontos: valores e itens de uma versão já usada por mapa fora do rascunho não mudam (decreto novo = nova
-- vigência); os parâmetros [decidir] mudam sem nova versão (valem para os meses abertos; o passado vira ajuste)
create or replace function app.prod_tabela_guarda() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_tid bigint; v_tid_ant bigint;
begin
  if tg_table_name = 'dfp_prod_tabelas' then
    v_tid := old.id;
    if tg_op = 'UPDATE' and (new.tenant_id, new.vigencia_inicio, new.norma, new.cota, new.teto_banco, new.prazo_envio_dia, new.prazo_remessa_dias)
                         is not distinct from (old.tenant_id, old.vigencia_inicio, old.norma, old.cota, old.teto_banco, old.prazo_envio_dia, old.prazo_remessa_dias) then
      new.atualizado_em := now();
      return new;
    end if;
  elsif tg_op = 'INSERT' then
    v_tid := new.tabela_id;
  elsif tg_op = 'DELETE' then
    v_tid := old.tabela_id;
  else
    v_tid := new.tabela_id; v_tid_ant := old.tabela_id;
  end if;
  if exists (select 1 from public.dfp_prod_mapas m where m.tabela_id in (v_tid, v_tid_ant) and m.estado <> 'RASCUNHO') then
    raise exception 'DFP: esta versão da tabela de pontos já foi usada em mapa enviado — crie uma nova versão com nova vigência' using errcode = '42501';
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;
drop trigger if exists dfp_prod_tabelas_guarda on public.dfp_prod_tabelas;
create trigger dfp_prod_tabelas_guarda before update or delete on public.dfp_prod_tabelas for each row execute function app.prod_tabela_guarda();
drop trigger if exists dfp_prod_itens_guarda on public.dfp_prod_itens;
create trigger dfp_prod_itens_guarda before insert or update or delete on public.dfp_prod_itens for each row execute function app.prod_tabela_guarda();

-- escala de mês fechado (mapa assinado de algum escalado) não muda
create or replace function app.escala_guarda() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_comp date; v_srv text;
begin
  if tg_table_name = 'dfp_escala_alocacoes' then
    for v_srv, v_comp in
      select x.servidor_id, date_trunc('month', t.dia_referencia)::date from public.dfp_escala_turnos t
        cross join (select case when tg_op = 'DELETE' then old.servidor_id else new.servidor_id end as servidor_id
                    union select case when tg_op = 'UPDATE' then old.servidor_id end) x
       where t.id = case when tg_op = 'DELETE' then old.turno_id else new.turno_id end and x.servidor_id is not null
    loop
      if app.prod_mes_congelado(v_srv, v_comp) then
        raise exception 'DFP: o mapa de % de % já foi assinado: a escala daquele mês não muda — acerto vai como ajuste no mês seguinte',
          to_char(v_comp, 'MM/YYYY'), v_srv using errcode = '42501';
      end if;
    end loop;
  elsif tg_op <> 'INSERT' then   -- turno alterado/cancelado: confere os escalados no mês antigo e no novo
    for v_srv, v_comp in
      select a.servidor_id, c.m from public.dfp_escala_alocacoes a
        cross join (select date_trunc('month', old.dia_referencia)::date as m
                    union select date_trunc('month', case when tg_op = 'UPDATE' then new.dia_referencia else old.dia_referencia end)::date) c
       where a.turno_id = old.id and a.removida_em is null
    loop
      if app.prod_mes_congelado(v_srv, v_comp) and (tg_op = 'DELETE' or (to_jsonb(new) - 'atualizado_em') <> (to_jsonb(old) - 'atualizado_em')) then
        raise exception 'DFP: o mapa de % de % já foi assinado: a escala daquele mês não muda — acerto vai como ajuste no mês seguinte',
          to_char(v_comp, 'MM/YYYY'), v_srv using errcode = '42501';
      end if;
    end loop;
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;
drop trigger if exists dfp_escala_alocacoes_guarda on public.dfp_escala_alocacoes;
create trigger dfp_escala_alocacoes_guarda before insert or update or delete on public.dfp_escala_alocacoes for each row execute function app.escala_guarda();
drop trigger if exists dfp_escala_turnos_guarda on public.dfp_escala_turnos;
create trigger dfp_escala_turnos_guarda before update or delete on public.dfp_escala_turnos for each row execute function app.escala_guarda();

-- histórico diário da disponibilidade (o núcleo só guarda a situação atual)
create or replace function app.disponibilidade_historico() returns trigger
language plpgsql security definer set search_path = ''
as $$ begin
  insert into public.dfp_disponibilidade_dias (servidor_id, data, tenant_id, status)
  values (new.servidor_id, app.hoje(new.tenant_id), new.tenant_id, new.status)
  on conflict (servidor_id, data) do update set status = excluded.status, registrado_em = now();
  return null;
end $$;
drop trigger if exists dfp_disponibilidade_historico on public.dfp_disponibilidade;
create trigger dfp_disponibilidade_historico after insert or update of status on public.dfp_disponibilidade
  for each row execute function app.disponibilidade_historico();

-- ---------------------------------------------------------------------------------------------- 12. MÓDULO ESCALAS (seção 10)
-- instante do turno: ISO com fuso ("2026-12-24T22:00:00-03:00") ou hora local do município ("2026-12-24 22:00")
create or replace function app.escala_ts(p_tenant text, p text) returns timestamptz
language plpgsql stable security definer set search_path = ''
as $$ begin
  if p is null or p !~ '^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}' then return null; end if;
  if p ~ '(Z|[+-]\d{2}(:?\d{2})?)$' then return p::timestamptz; end if;
  return p::timestamp at time zone app.fuso(p_tenant);
exception when others then return null;
end $$;

create or replace function app.escala_alerta(p_codigo text, p_nivel text, p_servidor text, p_msg text, p_extra jsonb default '{}'::jsonb) returns jsonb
language sql stable security definer set search_path = ''
as $$ select jsonb_strip_nulls(jsonb_build_object('codigo', p_codigo, 'nivel', p_nivel, 'servidor_id', p_servidor, 'nome', app.prod_nome(p_servidor),
         'mensagem', p_msg) || coalesce(p_extra, '{}'::jsonb)) $$;

-- prova de erros (§10.4): BLOQUEIO impede gravar; ALERTA exige confirmação de quem cadastra
create or replace function app.escala_alertas(p_e public.dfp_escalas, p_turno uuid, p_tipo text, p_inicio timestamptz, p_fim timestamptz, p_servidores text[])
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v jsonb := '[]'::jsonb; t text := p_e.tenant_id; v_dia date; v_dia_fim date; v_cfg jsonb; s public.dfp_servidores; x text; r record;
begin
  if coalesce(p_tipo, '') not in ('PLANTAO_EXTERNO', 'PLANTAO_INTERNO', 'DIRIGIDA', 'FUNCAO_INTERNA') then
    v := v || app.escala_alerta('TIPO_INVALIDO', 'BLOQUEIO', null, 'Tipo de turno inválido (PLANTAO_EXTERNO, PLANTAO_INTERNO, DIRIGIDA, FUNCAO_INTERNA)');
  end if;
  if p_inicio is null or p_fim is null then
    return v || app.escala_alerta('HORARIO_INVALIDO', 'BLOQUEIO', null, 'Informe início e fim do turno');
  end if;
  if p_fim <= p_inicio then return v || app.escala_alerta('FIM_ANTES_DO_INICIO', 'BLOQUEIO', null, 'O fim do turno é anterior ao início'); end if;
  v_dia := app.prod_dia(t, p_inicio); v_dia_fim := app.prod_dia(t, p_fim - interval '1 microsecond');
  v_cfg := coalesce(app.prod_cfg(t, date_trunc('month', v_dia)::date), app.prod_parametros_padrao());
  if p_fim - p_inicio > make_interval(hours => coalesce((v_cfg->>'turno_max_horas')::int, 24)) then
    v := v || app.escala_alerta('TURNO_LONGO', 'BLOQUEIO', null, format('Turno maior que o limite de %s horas', coalesce((v_cfg->>'turno_max_horas')::int, 24)));
  end if;
  if date_trunc('month', v_dia)::date <> p_e.competencia then
    v := v || app.escala_alerta('FORA_DA_COMPETENCIA', 'BLOQUEIO', null, format('O turno começa fora do mês da escala (%s)', to_char(p_e.competencia, 'MM/YYYY')));
  end if;
  if coalesce(cardinality(p_servidores), 0) = 0 then v := v || app.escala_alerta('TURNO_SEM_SERVIDOR', 'BLOQUEIO', null, 'Turno sem servidor escalado'); end if;
  foreach x in array coalesce(p_servidores, '{}') loop
    s := null;
    select * into s from public.dfp_servidores y where y.id = x;
    if s.id is null or s.tenant_id <> t or not s.ativo or s.sandbox or s.fiscalizacao_tipo_key <> p_e.departamento
       or (p_e.nivel = 'COORDENACAO' and s.coord is distinct from p_e.coordenacao) then
      v := v || app.escala_alerta('FORA_DO_ALCANCE', 'BLOQUEIO', x, case when p_e.nivel = 'COORDENACAO'
             then 'Servidor fora da equipe desta coordenação' else 'Servidor fora do departamento desta escala' end);
      continue;
    end if;
    if app.prod_mes_congelado(s.id, p_e.competencia) then
      v := v || app.escala_alerta('MES_FECHADO', 'BLOQUEIO', s.id, 'Mapa do mês já assinado: a escala deste servidor não muda');
    end if;
    for r in select e.titulo, tu.inicio, tu.fim from public.dfp_escala_alocacoes a join public.dfp_escala_turnos tu on tu.id = a.turno_id and tu.cancelado_em is null
               join public.dfp_escalas e on e.id = tu.escala_id
              where a.servidor_id = s.id and a.removida_em is null and tu.id is distinct from p_turno
                and tstzrange(tu.inicio, tu.fim) && tstzrange(p_inicio, p_fim) limit 3 loop
      v := v || app.escala_alerta('SOBREPOSICAO', 'BLOQUEIO', s.id, format('Já escalado em turno que se sobrepõe (%s, %s a %s)', r.titulo,
             to_char(r.inicio at time zone app.fuso(t), 'DD/MM HH24:MI'), to_char(r.fim at time zone app.fuso(t), 'DD/MM HH24:MI')));
    end loop;
    if exists (select 1 from public.dfp_ferias f where f.servidor_id = s.id and f.status = 'APROVADA' and f.inicio <= v_dia_fim and f.fim >= v_dia) then
      v := v || app.escala_alerta('FERIAS', 'BLOQUEIO', s.id, 'Servidor de férias aprovadas no dia do turno');
    elsif exists (select 1 from public.dfp_ferias f where f.servidor_id = s.id and f.status = 'PENDENTE_CONFIRMACAO' and f.inicio <= v_dia_fim and f.fim >= v_dia) then
      v := v || app.escala_alerta('FERIAS_PENDENTE', 'ALERTA', s.id, 'Há pedido de férias aguardando confirmação no dia do turno');
    end if;
    if exists (select 1 from public.dfp_disponibilidade d where d.servidor_id = s.id and d.status = 'INDISPONIVEL' and (d.ate is null or d.ate >= v_dia)) then
      v := v || app.escala_alerta('AFASTADO', 'ALERTA', s.id, 'Servidor marcado como indisponível/afastado');
    end if;
    if exists (select 1 from public.dfp_escala_alocacoes a join public.dfp_escala_turnos tu on tu.id = a.turno_id and tu.cancelado_em is null
                where a.servidor_id = s.id and a.removida_em is null and tu.id is distinct from p_turno and tu.dia_referencia = v_dia
                  and not (tstzrange(tu.inicio, tu.fim) && tstzrange(p_inicio, p_fim))) then
      v := v || app.escala_alerta('DOIS_TURNOS_NO_DIA', 'ALERTA', s.id, 'Servidor já tem outro turno neste dia');
    end if;
    if exists (select 1 from public.dfp_prod_declaracoes d
                 join public.dfp_prod_itens i on i.tabela_id = (app.prod_tabela(t, date_trunc('month', v_dia)::date)).id and i.chave = d.item_chave
                                              and coalesce(i.fonte_param->>'dedicacao_exclusiva', 'false') = 'true'
                where d.servidor_id = s.id and d.situacao in ('PENDENTE', 'VALIDADA') and v_dia between d.data_inicio and d.data_fim) then
      v := v || app.escala_alerta('DEDICACAO_EXCLUSIVA', 'ALERTA', s.id, 'Servidor com dedicação exclusiva declarada no dia (item 28)');
    end if;
  end loop;
  return v;
end $$;

create or replace function app.escala_exigir_cadastro(p_me public.dfp_servidores, p_e public.dfp_escalas) returns text
language plpgsql stable security definer set search_path = ''
as $$
declare v text;
begin
  if p_e.id is null or p_e.tenant_id <> p_me.tenant_id then raise exception 'DFP: escala não encontrada' using errcode = '22023'; end if;
  v := app.prod_acesso(p_me, case p_e.nivel when 'DEPARTAMENTO' then 'ESCALA_DEPARTAMENTO' else 'ESCALA_COORDENACAO' end, p_e.departamento, p_e.coordenacao);
  if v is null then
    raise exception 'DFP: sem acesso de cadastro a esta escala (% %)', lower(p_e.nivel), coalesce(p_e.coordenacao, p_e.departamento) using errcode = '42501';
  end if;
  return v;
end $$;

-- grava um turno (criação, alteração ou atalhos) com a prova de erros; simular = só mostra alertas e a pontuação prevista
create or replace function app.escala_turno_gravar(p_me public.dfp_servidores, p_e public.dfp_escalas, p_turno uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_tipo text := upper(btrim(coalesce(p->>'tipo', ''))); v_ini timestamptz; v_fim timestamptz; v_srv text[]; v_al jsonb; v_c record;
        v_prev jsonb; v_t public.dfp_escala_turnos; v_id uuid; v_ant text[]; v_add text[]; v_rem text[]; v_horario boolean; x text;
        v_avisar text[];
begin
  v_ini := app.escala_ts(p_e.tenant_id, p->>'inicio'); v_fim := app.escala_ts(p_e.tenant_id, p->>'fim');
  v_srv := array(select distinct btrim(y) from jsonb_array_elements_text(coalesce(p->'servidores', '[]'::jsonb)) y where btrim(y) <> '');
  if p_turno is not null then
    select * into v_t from public.dfp_escala_turnos y where y.id = p_turno and y.escala_id = p_e.id for update;
    if v_t.id is null or v_t.cancelado_em is not null then raise exception 'DFP: turno não encontrado' using errcode = '22023'; end if;
  end if;
  v_al := app.escala_alertas(p_e, p_turno, v_tipo, v_ini, v_fim, v_srv);
  if v_ini is not null and v_fim is not null and v_fim > v_ini then
    select * into v_c from app.escala_classificar(p_e.tenant_id, v_tipo, v_ini, v_fim);
    v_prev := jsonb_strip_nulls(jsonb_build_object('dia_referencia', v_c.dia_referencia, 'classe', v_c.classe, 'item', v_c.item_chave,
      'numero', (app.prod_item(p_e.tenant_id, p_e.competencia, v_c.item_chave)).numero, 'especial', v_c.especial, 'horas', v_c.horas,
      'horas_noturnas', v_c.horas_noturnas, 'pontos_por_servidor', v_c.pontos));
  end if;
  if coalesce((p->>'simular')::boolean, false) then
    return jsonb_build_object('status', 'SIMULACAO', 'alertas', v_al, 'previsao', v_prev);
  end if;
  if exists (select 1 from jsonb_array_elements(v_al) a where a->>'nivel' = 'BLOQUEIO') then
    raise exception 'DFP: turno não gravado — %', (select string_agg(coalesce(a->>'nome' || ': ', '') || (a->>'mensagem') || ' [' || (a->>'codigo') || ']', '; ')
                                                    from jsonb_array_elements(v_al) a where a->>'nivel' = 'BLOQUEIO') using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_array_elements(v_al) a where a->>'nivel' = 'ALERTA') and not coalesce((p->>'confirmar_alertas')::boolean, false) then
    return jsonb_build_object('status', 'ALERTAS', 'alertas', v_al, 'previsao', v_prev);
  end if;
  if v_t.id is null then
    insert into public.dfp_escala_turnos (escala_id, tenant_id, tipo, inicio, fim, dia_referencia, classe, item_chave, local, observacao, criado_por)
    values (p_e.id, p_e.tenant_id, v_tipo, v_ini, v_fim, v_c.dia_referencia, v_c.classe, v_c.item_chave, left(coalesce(p->>'local', ''), 200),
            left(coalesce(p->>'observacao', ''), 1000), p_me.id)
    returning id into v_id;
    v_horario := true;
  else
    v_id := v_t.id;
    v_horario := (v_t.tipo, v_t.inicio, v_t.fim) is distinct from (v_tipo, v_ini, v_fim);
    update public.dfp_escala_turnos set tipo = v_tipo, inicio = v_ini, fim = v_fim, dia_referencia = v_c.dia_referencia, classe = v_c.classe,
           item_chave = v_c.item_chave, local = left(coalesce(p->>'local', local), 200), observacao = left(coalesce(p->>'observacao', observacao), 1000),
           atualizado_por = p_me.id, atualizado_em = now()
     where id = v_t.id;
  end if;
  v_ant := array(select a.servidor_id from public.dfp_escala_alocacoes a where a.turno_id = v_id and a.removida_em is null);
  v_add := array(select y from unnest(v_srv) y except select y from unnest(v_ant) y);
  v_rem := array(select y from unnest(v_ant) y except select y from unnest(v_srv) y);
  if exists (select 1 from public.dfp_escala_alocacoes a where a.turno_id = v_id and a.removida_em is null and a.servidor_id = any(v_rem) and a.realizado <> 'PENDENTE') then
    raise exception 'DFP: o realizado deste servidor já foi registrado — volte o realizado para pendente antes de tirá-lo do turno' using errcode = '22023';
  end if;
  update public.dfp_escala_alocacoes set removida_em = now(), removida_por = p_me.id where turno_id = v_id and removida_em is null and servidor_id = any(v_rem);
  insert into public.dfp_escala_alocacoes (turno_id, tenant_id, servidor_id) select v_id, p_e.tenant_id, y from unnest(v_add) y;
  if p_e.situacao = 'PUBLICADA' then
    v_avisar := case when v_horario then array(select distinct y from unnest(v_srv || v_rem) y) else array(select distinct y from unnest(v_add || v_rem) y) end;
    foreach x in array v_avisar loop
      perform app.prod_notificar(p_e.tenant_id, x, 'ESCALA_ALTERADA', v_id::text, 'ESCALA_ALTERADA:' || v_id || ':' || x || ':' || extract(epoch from clock_timestamp())::bigint,
        format('Escala alterada: %s', p_e.titulo),
        case when x = any(v_rem) then 'Você foi retirado(a) do turno de ' else 'Seu turno: ' end
          || to_char(v_ini at time zone app.fuso(p_e.tenant_id), 'DD/MM HH24:MI') || ' a ' || to_char(v_fim at time zone app.fuso(p_e.tenant_id), 'DD/MM HH24:MI'));
    end loop;
  end if;
  perform app.auditar(case when v_t.id is null then 'ESCALA_TURNO_CRIADO' else 'ESCALA_TURNO_ALTERADO' end, 'escala_turno', v_id::text,
    jsonb_strip_nulls(jsonb_build_object('escala_id', p_e.id, 'tipo', v_tipo, 'inicio', v_ini, 'fim', v_fim, 'servidores', to_jsonb(v_srv),
      'incluidos', to_jsonb(v_add), 'retirados', to_jsonb(v_rem), 'item', v_c.item_chave, 'base_cadastro', p_e.base_cadastro,
      'alertas_confirmados', case when jsonb_array_length(v_al) > 0 then v_al end, 'justificativa', nullif(p->>'justificativa', ''))), p_e.tenant_id);
  return jsonb_build_object('status', 'OK', 'turno_id', v_id, 'alertas', v_al, 'previsao', v_prev);
end $$;

create or replace function app.escala_json(p_e public.dfp_escalas, p_me public.dfp_servidores) returns jsonb
language sql stable security definer set search_path = ''
as $$ select jsonb_build_object('id', p_e.id, 'nivel', p_e.nivel, 'departamento', p_e.departamento, 'coordenacao', p_e.coordenacao,
  'competencia', to_char(p_e.competencia, 'YYYY-MM'), 'titulo', p_e.titulo, 'situacao', p_e.situacao, 'criado_por', app.prod_nome(p_e.criado_por),
  'base_cadastro', p_e.base_cadastro, 'publicada_em', p_e.publicada_em,
  'pode_cadastrar', app.prod_acesso(p_me, case p_e.nivel when 'DEPARTAMENTO' then 'ESCALA_DEPARTAMENTO' else 'ESCALA_COORDENACAO' end, p_e.departamento, p_e.coordenacao) is not null,
  'turnos', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'tipo', t.tipo, 'inicio', t.inicio, 'fim', t.fim, 'dia_referencia', t.dia_referencia,
      'classe', t.classe, 'item', t.item_chave, 'pontos', (app.prod_item(t.tenant_id, p_e.competencia, t.item_chave)).pontos, 'local', t.local,
      'observacao', t.observacao,
      'servidores', coalesce((select jsonb_agg(jsonb_build_object('alocacao_id', a.id, 'servidor_id', a.servidor_id, 'nome', s.nome,
          'realizado', a.realizado, 'origem', a.origem) order by s.nome)
        from public.dfp_escala_alocacoes a join public.dfp_servidores s on s.id = a.servidor_id where a.turno_id = t.id and a.removida_em is null), '[]'::jsonb))
      order by t.inicio) from public.dfp_escala_turnos t where t.escala_id = p_e.id and t.cancelado_em is null), '[]'::jsonb)) $$;

-- cria a escala (do departamento ou da coordenação) — quem tem o cadastro
create or replace function public.dfp_escala_criar(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_e public.dfp_escalas; v_nivel text := upper(btrim(coalesce(p->>'nivel', '')));
        v_comp date := app.prod_competencia(p->>'competencia'); v_base text;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if v_nivel not in ('DEPARTAMENTO', 'COORDENACAO') then raise exception 'DFP: nível da escala inválido (DEPARTAMENTO ou COORDENACAO)' using errcode = '22023'; end if;
  if v_comp is null then raise exception 'DFP: competência inválida (AAAA-MM)' using errcode = '22023'; end if;
  if length(btrim(coalesce(p->>'titulo', ''))) < 3 then raise exception 'DFP: informe o título da escala' using errcode = '22023'; end if;
  v_e.id := gen_random_uuid(); v_e.tenant_id := v_me.tenant_id; v_e.nivel := v_nivel;
  v_e.departamento := coalesce(nullif(btrim(p->>'departamento'), ''), v_me.fiscalizacao_tipo_key);
  v_e.coordenacao := case when v_nivel = 'COORDENACAO' then coalesce(nullif(btrim(p->>'coordenacao'), ''), v_me.coord) end;
  if v_nivel = 'COORDENACAO' and not exists (select 1 from public.dfp_coordenacoes c where c.tenant_id = v_me.tenant_id and c.nome = v_e.coordenacao) then
    raise exception 'DFP: coordenação inexistente' using errcode = '22023';
  end if;
  v_base := app.escala_exigir_cadastro(v_me, v_e);
  insert into public.dfp_escalas (id, tenant_id, nivel, departamento, coordenacao, competencia, titulo, base_cadastro, criado_por)
  values (v_e.id, v_me.tenant_id, v_nivel, v_e.departamento, v_e.coordenacao, v_comp, left(btrim(p->>'titulo'), 120), v_base, v_me.id);
  perform app.auditar('ESCALA_CRIADA', 'escala', v_e.id::text, jsonb_build_object('nivel', v_nivel, 'departamento', v_e.departamento,
    'coordenacao', v_e.coordenacao, 'competencia', to_char(v_comp, 'YYYY-MM'), 'base_cadastro', v_base), v_me.tenant_id);
  return jsonb_build_object('id', v_e.id, 'base_cadastro', v_base, 'situacao', 'RASCUNHO');
end $$;

-- p: {escala_id, turno_id?, tipo, inicio, fim, local, observacao, servidores: [ids], confirmar_alertas, simular, justificativa}
create or replace function public.dfp_escala_turno_salvar(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_e public.dfp_escalas;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into v_e from public.dfp_escalas e where e.id = app.uuid_seguro(p->>'escala_id') and e.tenant_id = v_me.tenant_id for update;
  perform app.escala_exigir_cadastro(v_me, v_e);
  return app.escala_turno_gravar(v_me, v_e, app.uuid_seguro(p->>'turno_id'), p);
end $$;

create or replace function public.dfp_escala_turno_cancelar(p_turno uuid, p_motivo text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_t public.dfp_escala_turnos; v_e public.dfp_escalas; x text;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into v_t from public.dfp_escala_turnos t where t.id = p_turno and t.tenant_id = v_me.tenant_id for update;
  select * into v_e from public.dfp_escalas e where e.id = v_t.escala_id;
  perform app.escala_exigir_cadastro(v_me, v_e);
  if v_t.cancelado_em is not null then raise exception 'DFP: turno já cancelado' using errcode = '22023'; end if;
  if length(btrim(coalesce(p_motivo, ''))) < 5 then raise exception 'DFP: informe o motivo do cancelamento' using errcode = '22023'; end if;
  if exists (select 1 from public.dfp_escala_alocacoes a where a.turno_id = v_t.id and a.removida_em is null and a.realizado <> 'PENDENTE') then
    raise exception 'DFP: turno com realizado registrado não se cancela — corrija o realizado' using errcode = '22023';
  end if;
  update public.dfp_escala_turnos set cancelado_em = now(), cancelado_por = v_me.id, motivo_cancelamento = left(btrim(p_motivo), 500), atualizado_em = now()
   where id = v_t.id;
  if v_e.situacao = 'PUBLICADA' then
    for x in select a.servidor_id from public.dfp_escala_alocacoes a where a.turno_id = v_t.id and a.removida_em is null loop
      perform app.prod_notificar(v_e.tenant_id, x, 'ESCALA_ALTERADA', v_t.id::text, 'ESCALA_CANCELADA:' || v_t.id || ':' || x, format('Turno cancelado: %s', v_e.titulo),
        to_char(v_t.inicio at time zone app.fuso(v_e.tenant_id), 'DD/MM HH24:MI') || ' — ' || btrim(p_motivo));
    end loop;
  end if;
  perform app.auditar('ESCALA_TURNO_CANCELADO', 'escala_turno', v_t.id::text, jsonb_build_object('escala_id', v_e.id, 'motivo', left(btrim(p_motivo), 500)), v_e.tenant_id);
  return jsonb_build_object('status', 'CANCELADO');
end $$;

-- publicar: a escala fica visível e os escalados recebem aviso no sino
create or replace function public.dfp_escala_publicar(p_escala uuid) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_e public.dfp_escalas; x text; n integer := 0;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into v_e from public.dfp_escalas e where e.id = p_escala and e.tenant_id = v_me.tenant_id for update;
  perform app.escala_exigir_cadastro(v_me, v_e);
  if v_e.situacao = 'PUBLICADA' then raise exception 'DFP: escala já publicada' using errcode = '22023'; end if;
  if not exists (select 1 from public.dfp_escala_turnos t where t.escala_id = v_e.id and t.cancelado_em is null) then
    raise exception 'DFP: escala sem turnos' using errcode = '22023';
  end if;
  if exists (select 1 from public.dfp_escala_turnos t where t.escala_id = v_e.id and t.cancelado_em is null
               and not exists (select 1 from public.dfp_escala_alocacoes a where a.turno_id = t.id and a.removida_em is null)) then
    raise exception 'DFP: há turno sem servidor escalado' using errcode = '22023';
  end if;
  update public.dfp_escalas set situacao = 'PUBLICADA', publicada_por = v_me.id, publicada_em = now(), atualizado_em = now() where id = v_e.id;
  for x in select distinct a.servidor_id from public.dfp_escala_turnos t join public.dfp_escala_alocacoes a on a.turno_id = t.id and a.removida_em is null
            where t.escala_id = v_e.id and t.cancelado_em is null loop
    if app.prod_notificar(v_e.tenant_id, x, 'ESCALA_PUBLICADA', v_e.id::text, 'ESCALA_PUBLICADA:' || v_e.id || ':' || x, format('Escala publicada: %s', v_e.titulo),
         format('Veja seus turnos de %s em "Minha escala".', to_char(v_e.competencia, 'MM/YYYY'))) then n := n + 1; end if;
  end loop;
  perform app.auditar('ESCALA_PUBLICADA', 'escala', v_e.id::text, jsonb_build_object('avisados', n), v_e.tenant_id);
  return jsonb_build_object('status', 'PUBLICADA', 'avisados', n);
end $$;

-- atalho: repetir o turno semanalmente até a data (dentro do mês da escala); cada cópia passa pela prova de erros
create or replace function public.dfp_escala_repetir_semanal(p_turno uuid, p_ate date, p_confirmar_alertas boolean default false) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_t public.dfp_escala_turnos; v_e public.dfp_escalas; k integer := 1; v_r jsonb;
        v_res jsonb := '[]'::jsonb; v_srv jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into v_t from public.dfp_escala_turnos t where t.id = p_turno and t.tenant_id = v_me.tenant_id and t.cancelado_em is null;
  select * into v_e from public.dfp_escalas e where e.id = v_t.escala_id for update;
  perform app.escala_exigir_cadastro(v_me, v_e);
  if p_ate is null or p_ate <= v_t.dia_referencia then raise exception 'DFP: informe a data final da repetição' using errcode = '22023'; end if;
  v_srv := (select coalesce(jsonb_agg(a.servidor_id), '[]'::jsonb) from public.dfp_escala_alocacoes a where a.turno_id = v_t.id and a.removida_em is null);
  while v_t.dia_referencia + 7 * k <= least(p_ate, app.prod_mes_mais(v_e.competencia, 1) - 1) loop
    begin
      v_r := app.escala_turno_gravar(v_me, v_e, null, jsonb_build_object('tipo', v_t.tipo, 'inicio', v_t.inicio + make_interval(days => 7 * k),
               'fim', v_t.fim + make_interval(days => 7 * k), 'local', v_t.local, 'observacao', v_t.observacao, 'servidores', v_srv,
               'confirmar_alertas', p_confirmar_alertas));
    exception when others then v_r := jsonb_build_object('status', 'BLOQUEADO', 'erro', sqlerrm);
    end;
    v_res := v_res || jsonb_build_object('dia', v_t.dia_referencia + 7 * k) || v_r;
    k := k + 1;
  end loop;
  return jsonb_build_object('turnos', v_res, 'criados', (select count(*) from jsonb_array_elements(v_res) x where x->>'status' = 'OK'));
end $$;

-- atalho: copiar a escala de outro mês (mantém o dia da semana; cópias com bloqueio ficam de fora e são listadas)
create or replace function public.dfp_escala_copiar(p_escala uuid, p_competencia text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_o public.dfp_escalas; v_e public.dfp_escalas; v_comp date := app.prod_competencia(p_competencia);
        v_desl integer; t record; v_r jsonb; v_res jsonb := '[]'::jsonb; v_id uuid;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into v_o from public.dfp_escalas e where e.id = p_escala and e.tenant_id = v_me.tenant_id;
  perform app.escala_exigir_cadastro(v_me, v_o);
  if v_comp is null or v_comp = v_o.competencia then raise exception 'DFP: competência de destino inválida' using errcode = '22023'; end if;
  v_desl := 7 * round((v_comp - v_o.competencia) / 7.0)::integer;
  v_id := (public.dfp_escala_criar(jsonb_build_object('nivel', v_o.nivel, 'departamento', v_o.departamento, 'coordenacao', v_o.coordenacao,
             'competencia', p_competencia, 'titulo', v_o.titulo))->>'id')::uuid;
  select * into v_e from public.dfp_escalas e where e.id = v_id;
  for t in select x.*, (select coalesce(jsonb_agg(a.servidor_id), '[]'::jsonb) from public.dfp_escala_alocacoes a where a.turno_id = x.id and a.removida_em is null) as srv
             from public.dfp_escala_turnos x where x.escala_id = v_o.id and x.cancelado_em is null order by x.inicio loop
    begin
      v_r := app.escala_turno_gravar(v_me, v_e, null, jsonb_build_object('tipo', t.tipo, 'inicio', t.inicio + make_interval(days => v_desl),
               'fim', t.fim + make_interval(days => v_desl), 'local', t.local, 'observacao', t.observacao, 'servidores', t.srv, 'confirmar_alertas', true));
    exception when others then v_r := jsonb_build_object('status', 'BLOQUEADO', 'erro', sqlerrm);
    end;
    v_res := v_res || jsonb_build_object('origem', t.id, 'dia', t.dia_referencia + v_desl) || v_r;
  end loop;
  return jsonb_build_object('escala_id', v_id, 'turnos', v_res, 'criados', (select count(*) from jsonb_array_elements(v_res) x where x->>'status' = 'OK'));
end $$;

-- atalho: rodízio automático. p: {escala_id, tipo, dias: [AAAA-MM-DD], hora_inicio: 'HH:MI', hora_fim: 'HH:MI' (≤ início = dia
-- seguinte), servidores: [ids na ordem do rodízio], por_turno: 1, local}
create or replace function public.dfp_escala_rodizio(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_e public.dfp_escalas; v_srv text[]; v_n integer; v_dia date; k integer := 0;
        v_esc text[]; v_tent integer; v_ini timestamptz; v_fim timestamptz; v_r jsonb; v_res jsonb := '[]'::jsonb; v_al jsonb; c text;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into v_e from public.dfp_escalas e where e.id = app.uuid_seguro(p->>'escala_id') and e.tenant_id = v_me.tenant_id for update;
  perform app.escala_exigir_cadastro(v_me, v_e);
  v_srv := array(select btrim(y) from jsonb_array_elements_text(coalesce(p->'servidores', '[]'::jsonb)) y where btrim(y) <> '');
  v_n := greatest(1, least(coalesce((p->>'por_turno')::int, 1), 20));
  if cardinality(v_srv) < v_n then raise exception 'DFP: escolha ao menos % servidor(es) para o rodízio', v_n using errcode = '22023'; end if;
  if coalesce(p->>'hora_inicio', '') !~ '^\d{2}:\d{2}$' or coalesce(p->>'hora_fim', '') !~ '^\d{2}:\d{2}$' then
    raise exception 'DFP: informe hora_inicio e hora_fim (HH:MI)' using errcode = '22023';
  end if;
  for v_dia in select y::date from jsonb_array_elements_text(coalesce(p->'dias', '[]'::jsonb)) y where y ~ '^\d{4}-\d{2}-\d{2}$' order by 1 loop
    v_ini := (v_dia::text || ' ' || (p->>'hora_inicio'))::timestamp at time zone app.fuso(v_e.tenant_id);
    v_fim := ((v_dia + case when p->>'hora_fim' <= p->>'hora_inicio' then 1 else 0 end)::text || ' ' || (p->>'hora_fim'))::timestamp at time zone app.fuso(v_e.tenant_id);
    v_esc := '{}'; v_tent := 0;
    while cardinality(v_esc) < v_n and v_tent < cardinality(v_srv) loop
      c := v_srv[1 + (k % cardinality(v_srv))]; k := k + 1; v_tent := v_tent + 1;
      v_al := app.escala_alertas(v_e, null, upper(p->>'tipo'), v_ini, v_fim, array[c]);
      if not exists (select 1 from jsonb_array_elements(v_al) a where a->>'nivel' = 'BLOQUEIO' and a->>'servidor_id' = c) then v_esc := v_esc || c; end if;
    end loop;
    begin
      v_r := app.escala_turno_gravar(v_me, v_e, null, jsonb_build_object('tipo', upper(p->>'tipo'), 'inicio', v_ini, 'fim', v_fim, 'local', p->>'local',
               'servidores', to_jsonb(v_esc), 'confirmar_alertas', true));
    exception when others then v_r := jsonb_build_object('status', 'BLOQUEADO', 'erro', sqlerrm);
    end;
    v_res := v_res || jsonb_build_object('dia', v_dia, 'servidores', to_jsonb(v_esc)) || v_r;
  end loop;
  return jsonb_build_object('turnos', v_res, 'criados', (select count(*) from jsonb_array_elements(v_res) x where x->>'status' = 'OK'));
end $$;

-- troca de turno: o escalado pede indicando um colega; o colega aceita; quem tem o cadastro daquela escala aprova
create or replace function public.dfp_escala_troca_pedir(p_alocacao uuid, p_colega text, p_motivo text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_a public.dfp_escala_alocacoes; v_t public.dfp_escala_turnos; v_e public.dfp_escalas;
        v_al jsonb; v_id uuid;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into v_a from public.dfp_escala_alocacoes a where a.id = p_alocacao and a.tenant_id = v_me.tenant_id and a.removida_em is null;
  if v_a.id is null or v_a.servidor_id <> v_me.id then raise exception 'DFP: turno não encontrado entre os seus' using errcode = '42501'; end if;
  select * into v_t from public.dfp_escala_turnos t where t.id = v_a.turno_id;
  select * into v_e from public.dfp_escalas e where e.id = v_t.escala_id;
  if v_e.situacao <> 'PUBLICADA' or v_t.cancelado_em is not null then raise exception 'DFP: só se troca turno de escala publicada' using errcode = '22023'; end if;
  if v_t.inicio <= now() then raise exception 'DFP: o turno já começou — a troca é pedida antes' using errcode = '22023'; end if;
  if length(btrim(coalesce(p_motivo, ''))) < 5 then raise exception 'DFP: informe o motivo da troca' using errcode = '22023'; end if;
  if p_colega is null or p_colega = v_me.id then raise exception 'DFP: indique um colega' using errcode = '22023'; end if;
  v_al := app.escala_alertas(v_e, v_t.id, v_t.tipo, v_t.inicio, v_t.fim, array[p_colega]);
  if exists (select 1 from jsonb_array_elements(v_al) a where a->>'nivel' = 'BLOQUEIO') then
    raise exception 'DFP: o colega não pode assumir este turno — %', (select string_agg(a->>'mensagem', '; ') from jsonb_array_elements(v_al) a where a->>'nivel' = 'BLOQUEIO')
      using errcode = '22023';
  end if;
  begin
    insert into public.dfp_escala_trocas (tenant_id, alocacao_id, solicitante_id, colega_id, motivo)
    values (v_me.tenant_id, v_a.id, v_me.id, p_colega, left(btrim(p_motivo), 500)) returning id into v_id;
  exception when unique_violation then raise exception 'DFP: já há pedido de troca em aberto para este turno' using errcode = '23505';
  end;
  perform app.prod_notificar(v_me.tenant_id, p_colega, 'ESCALA_TROCA', v_id::text, 'ESCALA_TROCA:' || v_id || ':colega', 'Pedido de troca de turno',
    format('%s pede que você assuma o turno de %s (%s).', v_me.nome, to_char(v_t.inicio at time zone app.fuso(v_me.tenant_id), 'DD/MM HH24:MI'), v_e.titulo));
  perform app.auditar('ESCALA_TROCA_PEDIDA', 'escala_troca', v_id::text, jsonb_build_object('alocacao_id', v_a.id, 'colega', p_colega), v_me.tenant_id);
  return jsonb_build_object('id', v_id, 'situacao', 'PEDIDA', 'alertas', v_al);
end $$;

create or replace function public.dfp_escala_troca_responder(p_troca uuid, p_aceitar boolean) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_x public.dfp_escala_trocas; v_e public.dfp_escalas;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into v_x from public.dfp_escala_trocas x where x.id = p_troca and x.tenant_id = v_me.tenant_id for update;
  if v_x.id is null or v_x.colega_id <> v_me.id then raise exception 'DFP: pedido de troca não encontrado' using errcode = '42501'; end if;
  if v_x.situacao <> 'PEDIDA' then raise exception 'DFP: pedido já respondido (%)', v_x.situacao using errcode = '22023'; end if;
  update public.dfp_escala_trocas set situacao = case when p_aceitar then 'ACEITA' else 'RECUSADA_COLEGA' end, respondida_em = now() where id = v_x.id;
  select e.* into v_e from public.dfp_escalas e join public.dfp_escala_turnos t on t.escala_id = e.id join public.dfp_escala_alocacoes a on a.turno_id = t.id
   where a.id = v_x.alocacao_id;
  perform app.prod_notificar(v_me.tenant_id, v_x.solicitante_id, 'ESCALA_TROCA', v_x.id::text, 'ESCALA_TROCA:' || v_x.id || ':resposta',
    case when p_aceitar then 'Colega aceitou a troca' else 'Colega recusou a troca' end,
    case when p_aceitar then 'Aguarda a aprovação de quem cadastrou a escala.' else 'O turno continua com você.' end);
  if p_aceitar then
    perform app.prod_notificar(v_me.tenant_id, v_e.criado_por, 'ESCALA_TROCA', v_x.id::text, 'ESCALA_TROCA:' || v_x.id || ':aprovar', 'Troca de turno para aprovar',
      format('%s ↔ %s (%s)', app.prod_nome(v_x.solicitante_id), v_me.nome, v_e.titulo));
  end if;
  perform app.auditar(case when p_aceitar then 'ESCALA_TROCA_ACEITA' else 'ESCALA_TROCA_RECUSADA_COLEGA' end, 'escala_troca', v_x.id::text, '{}'::jsonb, v_me.tenant_id);
  return jsonb_build_object('situacao', case when p_aceitar then 'ACEITA' else 'RECUSADA_COLEGA' end);
end $$;

create or replace function public.dfp_escala_troca_decidir(p_troca uuid, p_aprovar boolean, p_motivo text default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_x public.dfp_escala_trocas; v_a public.dfp_escala_alocacoes; v_t public.dfp_escala_turnos;
        v_e public.dfp_escalas; v_al jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into v_x from public.dfp_escala_trocas x where x.id = p_troca and x.tenant_id = v_me.tenant_id for update;
  if v_x.id is null then raise exception 'DFP: pedido de troca não encontrado' using errcode = '22023'; end if;
  select * into v_a from public.dfp_escala_alocacoes a where a.id = v_x.alocacao_id for update;
  select * into v_t from public.dfp_escala_turnos t where t.id = v_a.turno_id;
  select * into v_e from public.dfp_escalas e where e.id = v_t.escala_id;
  perform app.escala_exigir_cadastro(v_me, v_e);
  if v_x.situacao <> 'ACEITA' then raise exception 'DFP: a troca precisa do aceite do colega antes (situação: %)', v_x.situacao using errcode = '22023'; end if;
  if v_me.id in (v_x.solicitante_id, v_x.colega_id) then raise exception 'DFP: quem participa da troca não a aprova' using errcode = '42501'; end if;
  if not p_aprovar then
    if length(btrim(coalesce(p_motivo, ''))) < 5 then raise exception 'DFP: informe o motivo da recusa' using errcode = '22023'; end if;
    update public.dfp_escala_trocas set situacao = 'RECUSADA', decidida_por = v_me.id, decidida_em = now(), motivo_decisao = left(btrim(p_motivo), 500) where id = v_x.id;
  else
    if v_a.removida_em is not null or v_t.cancelado_em is not null or v_t.inicio <= now() then
      raise exception 'DFP: o turno mudou ou já começou — a troca não pode ser aprovada' using errcode = '22023';
    end if;
    v_al := app.escala_alertas(v_e, v_t.id, v_t.tipo, v_t.inicio, v_t.fim, array[v_x.colega_id]);
    if exists (select 1 from jsonb_array_elements(v_al) a where a->>'nivel' = 'BLOQUEIO') then
      raise exception 'DFP: o colega não pode assumir este turno — %', (select string_agg(a->>'mensagem', '; ') from jsonb_array_elements(v_al) a where a->>'nivel' = 'BLOQUEIO')
        using errcode = '22023';
    end if;
    update public.dfp_escala_alocacoes set removida_em = now(), removida_por = v_me.id where id = v_a.id;
    insert into public.dfp_escala_alocacoes (turno_id, tenant_id, servidor_id, origem, troca_id) values (v_t.id, v_t.tenant_id, v_x.colega_id, 'TROCA', v_x.id);
    update public.dfp_escala_trocas set situacao = 'APROVADA', decidida_por = v_me.id, decidida_em = now(), motivo_decisao = nullif(left(btrim(coalesce(p_motivo, '')), 500), '')
     where id = v_x.id;
  end if;
  perform app.prod_notificar(v_me.tenant_id, y, 'ESCALA_TROCA', v_x.id::text, 'ESCALA_TROCA:' || v_x.id || ':decisao:' || y,
    case when p_aprovar then 'Troca de turno aprovada' else 'Troca de turno recusada' end,
    to_char(v_t.inicio at time zone app.fuso(v_me.tenant_id), 'DD/MM HH24:MI') || ' — ' || v_e.titulo) from unnest(array[v_x.solicitante_id, v_x.colega_id]) y;
  perform app.auditar(case when p_aprovar then 'ESCALA_TROCA_APROVADA' else 'ESCALA_TROCA_RECUSADA' end, 'escala_troca', v_x.id::text,
    jsonb_build_object('turno_id', v_t.id, 'de', v_x.solicitante_id, 'para', v_x.colega_id), v_me.tenant_id);
  return jsonb_build_object('situacao', case when p_aprovar then 'APROVADA' else 'RECUSADA' end);
end $$;

-- realizado (fim do turno): quem tem o cadastro confirma COMPARECEU / FALTOU / PARCIAL (ou volta a PENDENTE); só o realizado
-- vai ao mapa. p: [{alocacao_id, realizado, obs}]
create or replace function public.dfp_escala_realizado(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); i jsonb; v_a public.dfp_escala_alocacoes; v_t public.dfp_escala_turnos; v_e public.dfp_escalas;
        v_r text; n integer := 0; v_srv text[] := '{}';
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if jsonb_typeof(p) <> 'array' or jsonb_array_length(p) = 0 then raise exception 'DFP: informe a lista do realizado' using errcode = '22023'; end if;
  for i in select * from jsonb_array_elements(p) loop
    v_r := upper(btrim(coalesce(i->>'realizado', '')));
    select * into v_a from public.dfp_escala_alocacoes a where a.id = app.uuid_seguro(i->>'alocacao_id') and a.tenant_id = v_me.tenant_id and a.removida_em is null for update;
    if v_a.id is null then raise exception 'DFP: escalação não encontrada' using errcode = '22023'; end if;
    select * into v_t from public.dfp_escala_turnos t where t.id = v_a.turno_id;
    select * into v_e from public.dfp_escalas e where e.id = v_t.escala_id;
    perform app.escala_exigir_cadastro(v_me, v_e);
    if v_r not in ('COMPARECEU', 'FALTOU', 'PARCIAL', 'PENDENTE') then raise exception 'DFP: realizado inválido (COMPARECEU, FALTOU, PARCIAL)' using errcode = '22023'; end if;
    if v_e.situacao <> 'PUBLICADA' or v_t.cancelado_em is not null then raise exception 'DFP: só se confirma o realizado de escala publicada' using errcode = '22023'; end if;
    if v_t.fim > now() and v_r <> 'PENDENTE' then raise exception 'DFP: o turno ainda não terminou' using errcode = '22023'; end if;
    if v_a.servidor_id = v_me.id then raise exception 'DFP: ninguém confirma o próprio realizado' using errcode = '42501'; end if;
    update public.dfp_escala_alocacoes set realizado = v_r, realizado_por = case when v_r = 'PENDENTE' then null else v_me.id end,
           realizado_em = case when v_r = 'PENDENTE' then null else now() end, realizado_obs = nullif(left(btrim(coalesce(i->>'obs', '')), 500), '')
     where id = v_a.id;
    perform app.auditar('ESCALA_REALIZADO', 'escala_alocacao', v_a.id::text, jsonb_build_object('turno_id', v_t.id, 'servidor', v_a.servidor_id,
      'realizado', v_r, 'antes', v_a.realizado), v_e.tenant_id);
    v_srv := v_srv || v_a.servidor_id; n := n + 1;
  end loop;
  return jsonb_build_object('registrados', n);
end $$;

-- "Minha escala": meus turnos do mês (escalas publicadas), pontuação prevista, realizado e trocas
create or replace function public.dfp_escala_minha(p_mes text default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_comp date;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  v_comp := coalesce(app.prod_competencia(p_mes), date_trunc('month', app.hoje(v_me.tenant_id))::date);
  return jsonb_build_object('competencia', to_char(v_comp, 'YYYY-MM'),
    'turnos', coalesce((select jsonb_agg(jsonb_build_object('alocacao_id', a.id, 'turno_id', t.id, 'escala', e.titulo, 'nivel', e.nivel, 'tipo', t.tipo,
        'inicio', t.inicio, 'fim', t.fim, 'dia_referencia', t.dia_referencia, 'classe', t.classe, 'item', t.item_chave,
        'pontos_previstos', (app.prod_item(t.tenant_id, v_comp, t.item_chave)).pontos, 'local', t.local, 'realizado', a.realizado,
        'troca', (select jsonb_build_object('id', x.id, 'situacao', x.situacao, 'colega', app.prod_nome(x.colega_id)) from public.dfp_escala_trocas x
                   where x.alocacao_id = a.id order by x.criado_em desc limit 1)) order by t.inicio)
      from public.dfp_escala_alocacoes a join public.dfp_escala_turnos t on t.id = a.turno_id and t.cancelado_em is null
      join public.dfp_escalas e on e.id = t.escala_id and e.situacao = 'PUBLICADA'
     where a.servidor_id = v_me.id and a.removida_em is null and date_trunc('month', t.dia_referencia)::date = v_comp), '[]'::jsonb),
    'proximos', coalesce((select jsonb_agg(jsonb_build_object('turno_id', t.id, 'escala', e.titulo, 'tipo', t.tipo, 'inicio', t.inicio, 'fim', t.fim, 'local', t.local) order by t.inicio)
      from (select t.* from public.dfp_escala_alocacoes a join public.dfp_escala_turnos t on t.id = a.turno_id and t.cancelado_em is null
             join public.dfp_escalas e on e.id = t.escala_id and e.situacao = 'PUBLICADA'
            where a.servidor_id = v_me.id and a.removida_em is null and t.fim > now() order by t.inicio limit 5) t
      join public.dfp_escalas e on e.id = t.escala_id), '[]'::jsonb),
    'trocas_para_responder', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'solicitante', app.prod_nome(x.solicitante_id), 'motivo', x.motivo,
        'inicio', t.inicio, 'fim', t.fim)) from public.dfp_escala_trocas x join public.dfp_escala_alocacoes a on a.id = x.alocacao_id
        join public.dfp_escala_turnos t on t.id = a.turno_id where x.colega_id = v_me.id and x.situacao = 'PEDIDA'), '[]'::jsonb));
end $$;

-- escalas visíveis ao usuário no mês (departamento e própria equipe; rascunhos só de quem tem o cadastro)
create or replace function public.dfp_escala_listar(p_mes text default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_comp date;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  v_comp := coalesce(app.prod_competencia(p_mes), date_trunc('month', app.hoje(v_me.tenant_id))::date);
  return jsonb_build_object('competencia', to_char(v_comp, 'YYYY-MM'),
    'escalas', coalesce((select jsonb_agg(app.escala_json(e, v_me) order by e.nivel, e.coordenacao nulls first, e.titulo)
      from public.dfp_escalas e where e.tenant_id = v_me.tenant_id and e.competencia = v_comp and app.escala_visivel(e, v_me)), '[]'::jsonb),
    'acessos', jsonb_build_object(
      'departamento', app.prod_acesso(v_me, 'ESCALA_DEPARTAMENTO', v_me.fiscalizacao_tipo_key) is not null,
      'coordenacoes', coalesce((select jsonb_agg(c.nome order by c.ordem, c.nome) from public.dfp_coordenacoes c
         where c.tenant_id = v_me.tenant_id and app.prod_acesso(v_me, 'ESCALA_COORDENACAO', v_me.fiscalizacao_tipo_key, c.nome) is not null), '[]'::jsonb)));
end $$;

-- cobertura de turnos do departamento (Diretor, quem tem cadastro do departamento e admin)
create or replace function public.dfp_escala_cobertura(p_mes text default null, p_departamento text default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_comp date; v_dept text;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  v_comp := coalesce(app.prod_competencia(p_mes), date_trunc('month', app.hoje(v_me.tenant_id))::date);
  v_dept := coalesce(nullif(p_departamento, ''), v_me.fiscalizacao_tipo_key);
  if v_me.role <> 'admin' and app.prod_acesso(v_me, 'ESCALA_DEPARTAMENTO', v_dept) is null then
    raise exception 'DFP: cobertura do departamento: Diretor, quem tem o cadastro do departamento ou administrador' using errcode = '42501';
  end if;
  return jsonb_build_object('competencia', to_char(v_comp, 'YYYY-MM'), 'departamento', v_dept,
    'dias', coalesce((select jsonb_agg(jsonb_build_object('dia', g.d::date, 'especial', app.prod_dia_especial(v_me.tenant_id, g.d::date),
        'turnos', (select count(*) from public.dfp_escala_turnos t join public.dfp_escalas e on e.id = t.escala_id
                    where e.tenant_id = v_me.tenant_id and e.departamento = v_dept and t.cancelado_em is null and t.dia_referencia = g.d::date),
        'por_tipo', (select coalesce(jsonb_object_agg(z.tipo, z.n), '{}'::jsonb) from (select t.tipo, count(distinct a.servidor_id) n
                      from public.dfp_escala_turnos t join public.dfp_escalas e on e.id = t.escala_id
                      join public.dfp_escala_alocacoes a on a.turno_id = t.id and a.removida_em is null
                     where e.tenant_id = v_me.tenant_id and e.departamento = v_dept and t.cancelado_em is null and t.dia_referencia = g.d::date
                     group by t.tipo) z)) order by g.d)
      from generate_series(v_comp::timestamp, (app.prod_mes_mais(v_comp, 1) - 1)::timestamp, interval '1 day') g(d)), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------------------------------------- 13. PRODUTIVIDADE: RPCs do app
create or replace function app.prod_exigir_participa(p_me public.dfp_servidores) returns void
language plpgsql stable security definer set search_path = ''
as $$ begin
  perform app.exigir_modulo(p_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if app.prod_inicio(p_me.tenant_id) is null then raise exception 'DFP: tabela de pontos do município não configurada' using errcode = '22023'; end if;
  if not app.prod_participa(p_me) then
    raise exception 'DFP: seu cadastro não participa da produtividade fiscal (procure a administração)' using errcode = '42501';
  end if;
end $$;

create or replace function app.prod_competencia_valida(p_tenant text, p_mes text) returns date
language plpgsql stable security definer set search_path = ''
as $$
declare v date := coalesce(app.prod_competencia(p_mes), date_trunc('month', app.hoje(p_tenant))::date);
begin
  if p_mes is not null and app.prod_competencia(p_mes) is null then raise exception 'DFP: mês inválido (AAAA-MM)' using errcode = '22023'; end if;
  if v < app.prod_inicio(p_tenant) then
    raise exception 'DFP: a apuração no sistema começa em %', to_char(app.prod_inicio(p_tenant), 'MM/YYYY') using errcode = '22023';
  end if;
  if v > date_trunc('month', app.hoje(p_tenant))::date then raise exception 'DFP: mês futuro' using errcode = '22023'; end if;
  return v;
end $$;

-- avisa uma lista de servidores (sino), com deduplicação por chave
create or replace function app.prod_avisar(p_tenant text, p_servidores text[], p_tipo text, p_ref text, p_chave text, p_titulo text, p_msg text) returns integer
language plpgsql security definer set search_path = ''
as $$
declare x text; n integer := 0;
begin
  foreach x in array coalesce(p_servidores, '{}') loop
    if x is not null and app.prod_notificar(p_tenant, x, p_tipo, p_ref, p_chave || ':' || x, p_titulo, p_msg) then n := n + 1; end if;
  end loop;
  return n;
end $$;

create or replace function app.prod_avisar_cadeia(p_mapa public.dfp_prod_mapas, p_chave text) returns integer
language plpgsql security definer set search_path = ''
as $$
declare v_srv text[]; v_nome text := app.prod_nome(p_mapa.servidor_id);
begin
  v_srv := array(select c.servidor_id from app.prod_candidatos(p_mapa, app.hoje(p_mapa.tenant_id)) c);
  if cardinality(v_srv) = 0 then
    return app.prod_avisar(p_mapa.tenant_id, array(select s.id from public.dfp_servidores s where s.tenant_id = p_mapa.tenant_id and s.role = 'admin' and s.ativo and not s.sandbox),
      'MAPA_AGUARDANDO_VALIDADOR', p_mapa.id::text, 'MAPA_AGUARDANDO_VALIDADOR:' || p_mapa.id || ':' || p_chave,
      format('Mapa de %s aguarda validador', to_char(p_mapa.competencia, 'MM/YYYY')),
      format('O mapa de %s não tem quem valide a etapa %s: designe o validador.', v_nome, coalesce(p_mapa.etapa_atual, '-')));
  end if;
  return app.prod_avisar(p_mapa.tenant_id, v_srv, 'MAPA_VALIDAR', p_mapa.id::text, 'MAPA_VALIDAR:' || p_mapa.id || ':' || p_chave,
    format('Mapa de produtividade para validar (%s)', to_char(p_mapa.competencia, 'MM/YYYY')), format('%s — etapa %s.', v_nome, p_mapa.etapa_atual));
end $$;

-- meu mapa do mês (recalcula os meses abertos antes): itens do Anexo II, detalhe por ato, banco, alertas, trilha e ações
create or replace function public.dfp_prod_meu_mapa(p_mes text default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_comp date; m public.dfp_prod_mapas;
begin
  perform app.prod_exigir_participa(v_me);
  v_comp := app.prod_competencia_valida(v_me.tenant_id, p_mes);
  perform app.prod_apurar(v_me.id);
  m := app.prod_mapa_garantir(v_me.id, v_comp);
  return app.prod_mapa_json(m, v_me, true);
end $$;

-- mapa de um servidor (dono, cadeia, quem gera, admin)
create or replace function public.dfp_prod_mapa(p_mapa_id uuid) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); m public.dfp_prod_mapas; s public.dfp_servidores;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into m from public.dfp_prod_mapas x where x.id = p_mapa_id and x.tenant_id = v_me.tenant_id;
  if m.id is null or not app.prod_pode_ver_por(v_me, m.servidor_id) then raise exception 'DFP: mapa não encontrado' using errcode = '42501'; end if;
  select * into s from public.dfp_servidores x where x.id = m.servidor_id;
  if m.estado = 'RASCUNHO' and app.prod_participa(s) then
    perform app.prod_apurar(s.id);
    select * into m from public.dfp_prod_mapas x where x.id = p_mapa_id;
  end if;
  return app.prod_mapa_json(m, v_me, true);
end $$;

-- apura (recalcula os meses abertos) de mim, de um servidor ou ('*') de todo o departamento
create or replace function public.dfp_prod_apurar(p_servidor_id text default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); s public.dfp_servidores; v_res jsonb := '{}'::jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if p_servidor_id is null then
    perform app.prod_exigir_participa(v_me);
    return jsonb_build_object(v_me.id, app.prod_apurar(v_me.id));
  end if;
  if p_servidor_id = '*' then
    if v_me.role <> 'admin' and app.prod_acesso(v_me, 'GERAR_MAPAS', v_me.fiscalizacao_tipo_key) is null then
      raise exception 'DFP: apurar o departamento é do Diretor, de quem gera os mapas ou do administrador' using errcode = '42501';
    end if;
    for s in select x.* from public.dfp_servidores x where x.tenant_id = v_me.tenant_id and (v_me.role = 'admin' or x.fiscalizacao_tipo_key = v_me.fiscalizacao_tipo_key) loop
      if app.prod_participa(s) then v_res := v_res || jsonb_build_object(s.id, app.prod_apurar(s.id)); end if;
    end loop;
    return v_res;
  end if;
  select * into s from public.dfp_servidores x where x.id = p_servidor_id and x.tenant_id = v_me.tenant_id;
  if s.id is null or not app.prod_pode_ver_por(v_me, s.id) then raise exception 'DFP: servidor fora do seu alcance' using errcode = '42501'; end if;
  if not app.prod_participa(s) then raise exception 'DFP: servidor não participa da produtividade' using errcode = '22023'; end if;
  return jsonb_build_object(s.id, app.prod_apurar(s.id));
end $$;

-- DECLARADO (itens 2, 3, 20, 28, 30): com evidência (anexo no armazenamento, processo/documento SEI, nº do documento ou ato).
-- p: {item, data_inicio, data_fim, quantidade, descricao, evidencia: {anexo_path, anexo_sha256, sei_processo, sei_documento,
--     numero_documento, ato}, confirmar_alertas}
create or replace function public.dfp_prod_declarar(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_hoje date; v_ini date := app.data_valida(p->>'data_inicio'); v_fim date;
        v_item public.dfp_prod_itens; v_cfg jsonb; v_ev jsonb := coalesce(p->'evidencia', '{}'::jsonb); v_al jsonb := '[]'::jsonb; v_id uuid;
        v_qtd numeric; v_dec text[]; v_path text;
begin
  perform app.prod_exigir_participa(v_me);
  v_hoje := app.hoje(v_me.tenant_id);
  if v_ini is null then raise exception 'DFP: informe a data (data_inicio)' using errcode = '22023'; end if;
  v_item := app.prod_item(v_me.tenant_id, date_trunc('month', v_ini)::date, upper(btrim(coalesce(p->>'item', ''))));
  if v_item.chave is null or v_item.regra_fonte <> 'DECLARACAO' then raise exception 'DFP: este item não é declarado pelo fiscal' using errcode = '22023'; end if;
  v_cfg := app.prod_cfg(v_me.tenant_id, date_trunc('month', v_ini)::date);
  v_fim := case when v_item.unidade = 'POR_DIA' then coalesce(app.data_valida(p->>'data_fim'), v_ini) else v_ini end;
  if v_fim < v_ini or v_fim > v_hoje then raise exception 'DFP: período inválido (sem datas futuras)' using errcode = '22023'; end if;
  if v_fim - v_ini > 62 then raise exception 'DFP: período longo demais (até 62 dias por declaração)' using errcode = '22023'; end if;
  if v_ini < v_hoje - coalesce((v_cfg->>'declaracao_max_dias_atras')::int, 90) or v_ini < app.prod_inicio(v_me.tenant_id) then
    raise exception 'DFP: data fora do prazo de declaração (até % dias atrás)', coalesce((v_cfg->>'declaracao_max_dias_atras')::int, 90) using errcode = '22023';
  end if;
  v_qtd := case when v_item.unidade = 'POR_DIA' then 1 else coalesce(nullif(p->>'quantidade', '')::numeric, 1) end;
  if v_qtd <= 0 or v_qtd > 100 then raise exception 'DFP: quantidade inválida' using errcode = '22023'; end if;
  if length(btrim(coalesce(p->>'descricao', ''))) < 10 then raise exception 'DFP: descreva a atividade (mínimo 10 caracteres)' using errcode = '22023'; end if;
  if jsonb_typeof(v_ev) <> 'object' or not exists (select 1 from jsonb_each_text(v_ev) e where e.key in ('anexo_path', 'sei_processo', 'sei_documento', 'numero_documento', 'ato')
                                                     and length(btrim(e.value)) >= 3) then
    raise exception 'DFP: informe a evidência (anexo, processo/documento SEI, número do documento ou ato de convocação/autorização)' using errcode = '22023';
  end if;
  if v_item.fonte_param->>'evidencia' = 'sei' and length(btrim(coalesce(v_ev->>'sei_processo', ''))) < 3 then
    raise exception 'DFP: informe o número do processo (e do documento) no SEI' using errcode = '22023';
  end if;
  if v_item.fonte_param->>'evidencia' = 'numero_documento' and length(btrim(coalesce(v_ev->>'numero_documento', ''))) < 3 then
    raise exception 'DFP: informe o número do documento (ex.: nº da CAC)' using errcode = '22023';
  end if;
  v_path := nullif(btrim(coalesce(v_ev->>'anexo_path', '')), '');
  if v_path is not null and (v_path not like v_me.tenant_id || '/%' or v_path like '%..%' or not exists (
       select 1 from storage.objects o where o.bucket_id = 'dfp-documentos' and o.name = v_path and o.owner_id = auth.uid()::text)) then
    raise exception 'DFP: anexo não encontrado no armazenamento (envie o arquivo antes)' using errcode = '22023';
  end if;
  if exists (select 1 from public.dfp_prod_declaracoes d where d.servidor_id = v_me.id and d.item_chave = v_item.chave and d.situacao in ('PENDENTE', 'VALIDADA')
               and d.data_inicio = v_ini and d.data_fim = v_fim and lower(btrim(d.descricao)) = lower(btrim(p->>'descricao'))) then
    raise exception 'DFP: declaração duplicada (mesmo item, período e descrição)' using errcode = '23505';
  end if;
  if exists (select 1 from public.dfp_prod_declaracoes d where d.servidor_id = v_me.id and d.item_chave = v_item.chave and d.situacao in ('PENDENTE', 'VALIDADA')
               and daterange(d.data_inicio, d.data_fim, '[]') && daterange(v_ini, v_fim, '[]')) then
    v_al := v_al || app.escala_alerta('DECLARACAO_SOBREPOSTA', 'ALERTA', v_me.id, 'Já há declaração do mesmo item em período que se sobrepõe');
  end if;
  if coalesce(v_item.fonte_param->>'dedicacao_exclusiva', 'false') = 'true' and (
       exists (select 1 from public.dfp_prod_lancamentos l where l.servidor_id = v_me.id and l.origem in ('AUTO', 'AGENDA') and l.situacao in ('CONTA', 'CONFERIR')
                and l.data_fato between v_ini and v_fim)
       or exists (select 1 from public.dfp_escala_alocacoes a join public.dfp_escala_turnos t on t.id = a.turno_id and t.cancelado_em is null
                   where a.servidor_id = v_me.id and a.removida_em is null and a.realizado <> 'FALTOU' and t.dia_referencia between v_ini and v_fim)) then
    v_al := v_al || app.escala_alerta('PONTOS_DE_CAMPO_NO_DIA', 'ALERTA', v_me.id, 'Dedicação exclusiva (item 28) em dia com pontos de campo ou turno escalado');
  end if;
  if jsonb_array_length(v_al) > 0 and not coalesce((p->>'confirmar_alertas')::boolean, false) then
    return jsonb_build_object('status', 'ALERTAS', 'alertas', v_al);
  end if;
  insert into public.dfp_prod_declaracoes (tenant_id, servidor_id, item_chave, data_inicio, data_fim, quantidade, descricao, evidencia)
  values (v_me.tenant_id, v_me.id, v_item.chave, v_ini, v_fim, v_qtd, left(btrim(p->>'descricao'), 2000), v_ev)
  returning id into v_id;
  perform app.prod_apurar(v_me.id);
  v_dec := array(select c.servidor_id from app.prod_decisores(app.prod_mapa_garantir(v_me.id, app.prod_primeiro_aberto(v_me.id, date_trunc('month', v_ini)::date)),
                                                              v_hoje) c);
  perform app.prod_avisar(v_me.tenant_id, v_dec, 'PROD_DECLARACAO', v_id::text, 'PROD_DECLARACAO:' || v_id, 'Atividade declarada para validar',
    format('%s declarou: %s (%s).', v_me.nome, v_item.descricao, to_char(v_ini, 'DD/MM/YYYY')));
  perform app.auditar('PROD_DECLARACAO_REGISTRADA', 'prod_declaracao', v_id::text, jsonb_build_object('item', v_item.chave, 'inicio', v_ini, 'fim', v_fim,
    'quantidade', v_qtd, 'alertas_confirmados', v_al), v_me.tenant_id);
  return jsonb_build_object('status', 'PENDENTE', 'id', v_id, 'alertas', v_al);
end $$;

create or replace function public.dfp_prod_declaracao_cancelar(p_id uuid) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_d public.dfp_prod_declaracoes;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into v_d from public.dfp_prod_declaracoes d where d.id = p_id and d.servidor_id = v_me.id for update;
  if v_d.id is null then raise exception 'DFP: declaração não encontrada' using errcode = '42501'; end if;
  if v_d.situacao <> 'PENDENTE' then raise exception 'DFP: só se cancela declaração pendente' using errcode = '22023'; end if;
  if exists (select 1 from public.dfp_prod_lancamentos l where l.servidor_id = v_me.id and l.fonte_tipo = 'DECLARACAO' and l.fonte_id = v_d.id::text
               and not app.prod_mes_aberto(l.servidor_id, l.competencia)) then
    raise exception 'DFP: o mapa com esta declaração já foi enviado — peça a devolução' using errcode = '22023';
  end if;
  update public.dfp_prod_declaracoes set situacao = 'CANCELADA', atualizado_em = now() where id = v_d.id;
  perform app.prod_apurar(v_me.id);
  perform app.auditar('PROD_DECLARACAO_CANCELADA', 'prod_declaracao', v_d.id::text, '{}'::jsonb, v_me.tenant_id);
  return jsonb_build_object('status', 'CANCELADA');
end $$;

-- a chefia imediata (1ª etapa da cadeia do dono; substituto/nível seguinte se ausente) aceita ou recusa o item declarado ou a conferir
create or replace function public.dfp_prod_item_decidir(p_lancamento_id bigint, p_aceitar boolean, p_motivo text default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); l public.dfp_prod_lancamentos; m public.dfp_prod_mapas; v_papel text; v_sit text;
        v_mot text := nullif(btrim(coalesce(p_motivo, '')), ''); v_d public.dfp_prod_declaracoes;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into l from public.dfp_prod_lancamentos x where x.id = p_lancamento_id and x.tenant_id = v_me.tenant_id;
  if l.id is null then raise exception 'DFP: item não encontrado' using errcode = '22023'; end if;
  m := app.prod_mapa_garantir(l.servidor_id, l.competencia);
  if not (m.estado = 'RASCUNHO' or (m.estado in ('ENVIADO', 'AGUARDANDO_VALIDADOR') and m.etapa_atual = m.etapas[1])) then
    raise exception 'DFP: os itens deste mapa já foram conferidos pela chefia imediata (estado %)', m.estado using errcode = '22023';
  end if;
  select c.papel into v_papel from app.prod_decisores(m, app.hoje(m.tenant_id)) c where c.servidor_id = v_me.id;
  if v_papel is null then raise exception 'DFP: quem decide os itens é a chefia imediata do servidor (ninguém decide o próprio nem o do superior)' using errcode = '42501'; end if;
  if l.motivo in ('AUTO_CANCELADO_SEM_CLASSIFICACAO', 'ART5_SEM_CLASSIFICACAO') then
    raise exception 'DFP: classifique o motivo do cancelamento/anulação do auto (art. 5º, parágrafo único) — dfp_prod_classificar_auto' using errcode = '22023';
  end if;
  if not (l.situacao in ('PENDENTE', 'CONFERIR') or (l.decidido_em is not null and l.situacao in ('CONTA', 'RECUSADO'))) then
    raise exception 'DFP: este item não depende de decisão da chefia' using errcode = '22023';
  end if;
  if not p_aceitar and length(coalesce(v_mot, '')) < 10 then raise exception 'DFP: a recusa exige motivo (mínimo 10 caracteres)' using errcode = '22023'; end if;
  v_sit := case when p_aceitar then 'CONTA' else 'RECUSADO' end;
  if l.fonte_tipo = 'DECLARACAO' then
    select * into v_d from public.dfp_prod_declaracoes d where d.id = l.fonte_id::uuid for update;
    update public.dfp_prod_declaracoes set situacao = case when p_aceitar then 'VALIDADA' else 'RECUSADA' end, decidido_por = v_me.id, decidido_em = now(),
           motivo_decisao = left(v_mot, 1000), decisao_papel = v_papel, atualizado_em = now() where id = v_d.id;
    update public.dfp_prod_lancamentos x set situacao = v_sit, decidido_por = v_me.id, decidido_em = now(), decisao_motivo = left(v_mot, 1000), decisao_papel = v_papel
     where x.servidor_id = l.servidor_id and x.fonte_tipo = 'DECLARACAO' and x.fonte_id = l.fonte_id and x.situacao in ('PENDENTE', 'CONTA', 'RECUSADO')
       and not app.prod_mes_aberto(x.servidor_id, x.competencia)
       and exists (select 1 from public.dfp_prod_mapas y where y.servidor_id = x.servidor_id and y.competencia = x.competencia and y.cadeia_completa_em is null
                     and y.estado in ('ENVIADO', 'CHEFIA_IMEDIATA', 'DIRETOR', 'SECRETARIO', 'AGUARDANDO_VALIDADOR'));
    perform app.prod_apurar(l.servidor_id);
  else
    update public.dfp_prod_lancamentos set situacao = v_sit, decidido_por = v_me.id, decidido_em = now(), decisao_motivo = left(v_mot, 1000),
           decisao_papel = v_papel, atualizado_em = now() where id = l.id;
  end if;
  perform app.prod_evento(m, case when p_aceitar then 'ITEM_ACEITO' else 'ITEM_RECUSADO' end, m.etapas[1], v_me.id, v_papel, v_mot,
    jsonb_build_object('lancamento_id', l.id, 'item', l.item_chave, 'fonte', l.chave_fonte));
  if not p_aceitar then
    perform app.prod_notificar(l.tenant_id, l.servidor_id, 'PROD_ITEM_RECUSADO', l.id::text, 'PROD_ITEM_RECUSADO:' || l.id || ':' || extract(epoch from clock_timestamp())::bigint,
      'Item do mapa recusado pela chefia', format('%s: %s', l.item_chave, v_mot));
  end if;
  perform app.auditar('PROD_ITEM_DECIDIDO', 'prod_lancamento', l.id::text, jsonb_build_object('servidor', l.servidor_id, 'item', l.item_chave,
    'fonte', l.chave_fonte, 'decisao', v_sit, 'papel', v_papel, 'motivo', v_mot), l.tenant_id);
  return jsonb_build_object('situacao', v_sit, 'papel', v_papel);
end $$;

-- envio do mapa à chefia imediata (até o dia 5 do mês seguinte; depois disso vai marcado como atrasado)
create or replace function public.dfp_prod_mapa_enviar(p_mes text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_comp date; m public.dfp_prod_mapas; v_cfg jsonb; v_hoje date; v_et text[];
begin
  perform app.prod_exigir_participa(v_me);
  v_comp := app.prod_competencia_valida(v_me.tenant_id, p_mes);
  v_hoje := app.hoje(v_me.tenant_id); v_cfg := app.prod_cfg(v_me.tenant_id, v_comp);
  if v_hoje < app.prod_mes_mais(v_comp, 1) and not coalesce((v_cfg->>'envio_antes_do_fim_do_mes')::boolean, false) then
    raise exception 'DFP: o mapa de % só é enviado depois do fim do mês', to_char(v_comp, 'MM/YYYY') using errcode = '22023';
  end if;
  perform app.prod_apurar(v_me.id);
  select * into m from public.dfp_prod_mapas x where x.servidor_id = v_me.id and x.competencia = v_comp for update;
  if m.id is null then m := app.prod_mapa_garantir(v_me.id, v_comp); end if;
  if m.estado <> 'RASCUNHO' then raise exception 'DFP: o mapa de % já foi enviado (%)', to_char(v_comp, 'MM/YYYY'), m.estado using errcode = '22023'; end if;
  v_et := app.prod_etapas(v_me.id);
  update public.dfp_prod_mapas set estado = 'ENVIADO', etapas = v_et, etapa_atual = v_et[1], enviado_em = now(),
         enviado_atrasado = v_hoje > app.prod_mes_mais(v_comp, 1) + coalesce((v_cfg->>'prazo_envio_dia')::int, 5) - 1,
         departamento = v_me.fiscalizacao_tipo_key, coordenacao = coalesce(v_me.coord, ''), tabela_id = (v_cfg->>'tabela_id')::bigint,
         validador_designado_id = null, contestado_em = null, contestacao_motivo = null
   where id = m.id returning * into m;
  perform app.prod_evento(m, 'ENVIADO', null, v_me.id, 'DONO', null, jsonb_build_object('etapas', to_jsonb(v_et), 'atrasado', m.enviado_atrasado));
  if not exists (select 1 from app.prod_candidatos(m, v_hoje)) then
    update public.dfp_prod_mapas set estado = 'AGUARDANDO_VALIDADOR' where id = m.id returning * into m;
  end if;
  perform app.prod_avisar_cadeia(m, 'ENVIO:' || extract(epoch from m.enviado_em)::bigint);
  perform app.auditar('PROD_MAPA_ENVIADO', 'prod_mapa', m.id::text, jsonb_build_object('competencia', to_char(v_comp, 'YYYY-MM'), 'etapas', to_jsonb(v_et),
    'atrasado', m.enviado_atrasado), v_me.tenant_id);
  return app.prod_mapa_json(m, v_me, false);
end $$;

-- validação da etapa atual (chefia imediata → Diretor → Secretário, se houver); a 1ª etapa exige todos os itens decididos
create or replace function public.dfp_prod_mapa_validar(p_mapa_id uuid) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); m public.dfp_prod_mapas; v_papel text; v_idx integer; v_conc text; v_hoje date; n integer;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into m from public.dfp_prod_mapas x where x.id = p_mapa_id and x.tenant_id = v_me.tenant_id for update;
  if m.id is null then raise exception 'DFP: mapa não encontrado' using errcode = '22023'; end if;
  if m.cadeia_completa_em is not null or m.estado not in ('ENVIADO', 'CHEFIA_IMEDIATA', 'DIRETOR', 'SECRETARIO', 'AGUARDANDO_VALIDADOR') then
    raise exception 'DFP: o mapa não está em validação (%)', m.estado using errcode = '22023';
  end if;
  v_hoje := app.hoje(m.tenant_id);
  select c.papel into v_papel from app.prod_candidatos(m, v_hoje) c where c.servidor_id = v_me.id;
  if v_papel is null then
    raise exception 'DFP: você não valida esta etapa (%) — ninguém valida o próprio mapa nem o de seu superior', m.etapa_atual using errcode = '42501';
  end if;
  if m.etapa_atual = m.etapas[1] then
    select count(*) into n from public.dfp_prod_lancamentos l where l.servidor_id = m.servidor_id and l.competencia = m.competencia and l.situacao in ('PENDENTE', 'CONFERIR');
    if n > 0 then raise exception 'DFP: decida os % item(ns) declarado(s) ou a conferir antes de validar', n using errcode = '22023'; end if;
  end if;
  v_idx := array_position(m.etapas, m.etapa_atual); v_conc := m.etapa_atual;
  perform app.prod_evento(m, 'VALIDADO', v_conc, v_me.id, v_papel);
  if v_idx >= cardinality(m.etapas) then
    update public.dfp_prod_mapas set estado = v_conc, etapa_atual = null, cadeia_completa_em = now() where id = m.id returning * into m;
    perform app.prod_avisar(m.tenant_id, array(select s.id from public.dfp_servidores s where s.tenant_id = m.tenant_id and s.ativo and not s.sandbox
                                                and app.prod_acesso(s, 'GERAR_MAPAS', m.departamento) is not null),
      'MAPA_GERAR', m.id::text, 'MAPA_GERAR:' || m.id || ':' || extract(epoch from m.cadeia_completa_em)::bigint,
      format('Mapa validado — gerar o PDF (%s)', to_char(m.competencia, 'MM/YYYY')), app.prod_nome(m.servidor_id));
  else
    update public.dfp_prod_mapas set estado = v_conc, etapa_atual = m.etapas[v_idx + 1] where id = m.id returning * into m;
    if not exists (select 1 from app.prod_candidatos(m, v_hoje)) then
      update public.dfp_prod_mapas set estado = 'AGUARDANDO_VALIDADOR' where id = m.id returning * into m;
    end if;
    perform app.prod_avisar_cadeia(m, 'ETAPA:' || m.etapa_atual || ':' || extract(epoch from now())::bigint);
  end if;
  perform app.auditar('PROD_MAPA_VALIDADO', 'prod_mapa', m.id::text, jsonb_build_object('etapa', v_conc, 'papel', v_papel, 'servidor', m.servidor_id,
    'cadeia_completa', m.cadeia_completa_em is not null), m.tenant_id);
  return app.prod_mapa_json(m, v_me, false);
end $$;

-- devolução com motivo (quem valida a etapa; ou o Diretor/signatário antes das assinaturas): volta ao rascunho do fiscal
create or replace function public.dfp_prod_mapa_devolver(p_mapa_id uuid, p_motivo text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); m public.dfp_prod_mapas; v_papel text; v_hoje date;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into m from public.dfp_prod_mapas x where x.id = p_mapa_id and x.tenant_id = v_me.tenant_id for update;
  if m.id is null then raise exception 'DFP: mapa não encontrado' using errcode = '22023'; end if;
  if length(btrim(coalesce(p_motivo, ''))) < 10 then raise exception 'DFP: a devolução exige motivo (mínimo 10 caracteres)' using errcode = '22023'; end if;
  v_hoje := app.hoje(m.tenant_id);
  if m.cadeia_completa_em is null and m.estado in ('ENVIADO', 'CHEFIA_IMEDIATA', 'DIRETOR', 'SECRETARIO', 'AGUARDANDO_VALIDADOR') then
    select c.papel into v_papel from app.prod_candidatos(m, v_hoje) c where c.servidor_id = v_me.id;
  elsif m.estado in ('CHEFIA_IMEDIATA', 'DIRETOR', 'SECRETARIO', 'AGUARDANDO_ASSINATURA_FISCAL', 'AGUARDANDO_ASSINATURA_DIRETOR')
        and v_me.id <> m.servidor_id and v_me.id in (m.signatario_diretor_id, app.prod_diretor(m.tenant_id, m.departamento)) then
    v_papel := 'DIRETOR';
  end if;
  if v_papel is null then raise exception 'DFP: você não pode devolver este mapa (%)', m.estado using errcode = '42501'; end if;
  perform app.prod_evento(m, 'DEVOLVIDO', m.etapa_atual, v_me.id, v_papel, btrim(p_motivo));
  update public.dfp_prod_mapas set estado = 'RASCUNHO', etapas = '{}', etapa_atual = null, cadeia_completa_em = null, devolvido_em = now(),
         devolvido_por = v_me.id, devolvido_motivo = left(btrim(p_motivo), 1000), codigo_verificacao = null, conteudo = null, hash_conteudo = null,
         preparado_por = null, preparado_em = null, signatario_diretor_id = null, pdf_path = null, hash_pdf = null, gerado_por = null, gerado_em = null,
         fiscal_pdf_path = null, fiscal_hash = null, fiscal_assinante = null, fiscal_assinado_em = null, fiscal_verificado_em = null, validador_designado_id = null
   where id = m.id returning * into m;
  perform app.prod_notificar(m.tenant_id, m.servidor_id, 'MAPA_DEVOLVIDO', m.id::text, 'MAPA_DEVOLVIDO:' || m.id || ':' || extract(epoch from now())::bigint,
    format('Mapa de %s devolvido', to_char(m.competencia, 'MM/YYYY')), btrim(p_motivo));
  perform app.auditar('PROD_MAPA_DEVOLVIDO', 'prod_mapa', m.id::text, jsonb_build_object('papel', v_papel, 'motivo', left(btrim(p_motivo), 500)), m.tenant_id);
  return app.prod_mapa_json(m, v_me, false);
end $$;

-- contestação pelo fiscal (antes de assinar): itens recusados voltam a decidir e o mapa volta ao começo da cadeia
create or replace function public.dfp_prod_mapa_contestar(p_mapa_id uuid, p_motivo text, p_lancamentos bigint[]) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); m public.dfp_prod_mapas; l public.dfp_prod_lancamentos; n integer := 0;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into m from public.dfp_prod_mapas x where x.id = p_mapa_id and x.servidor_id = v_me.id for update;
  if m.id is null then raise exception 'DFP: mapa não encontrado' using errcode = '42501'; end if;
  if m.estado not in ('CHEFIA_IMEDIATA', 'DIRETOR', 'SECRETARIO', 'AGUARDANDO_VALIDADOR', 'AGUARDANDO_ASSINATURA_FISCAL') then
    raise exception 'DFP: contestação só antes da sua assinatura e depois de alguma validação (%)', m.estado using errcode = '22023';
  end if;
  if length(btrim(coalesce(p_motivo, ''))) < 10 then raise exception 'DFP: a contestação exige motivo (mínimo 10 caracteres)' using errcode = '22023'; end if;
  if not exists (select 1 from public.dfp_prod_lancamentos x where x.id = any(coalesce(p_lancamentos, '{}')) and x.servidor_id = m.servidor_id
                   and x.competencia = m.competencia and x.situacao = 'RECUSADO') then
    raise exception 'DFP: indique os itens recusados que você contesta' using errcode = '22023';
  end if;
  update public.dfp_prod_mapas set estado = 'ENVIADO', etapa_atual = etapas[1], cadeia_completa_em = null, contestado_em = now(),
         contestacao_motivo = left(btrim(p_motivo), 1000), codigo_verificacao = null, conteudo = null, hash_conteudo = null, preparado_por = null,
         preparado_em = null, signatario_diretor_id = null, pdf_path = null, hash_pdf = null, gerado_por = null, gerado_em = null
   where id = m.id returning * into m;
  for l in select * from public.dfp_prod_lancamentos x where x.id = any(p_lancamentos) and x.servidor_id = m.servidor_id and x.competencia = m.competencia
             and x.situacao = 'RECUSADO' loop
    if l.fonte_tipo = 'DECLARACAO' then
      update public.dfp_prod_declaracoes set situacao = 'PENDENTE', contestacao_motivo = left(btrim(p_motivo), 1000), atualizado_em = now() where id = l.fonte_id::uuid;
    end if;
    update public.dfp_prod_lancamentos set situacao = case when l.fonte_tipo = 'DECLARACAO' then 'PENDENTE' else 'CONFERIR' end, decidido_por = null,
           decidido_em = null, decisao_motivo = null, decisao_papel = null, contestado_em = now(), contestacao_motivo = left(btrim(p_motivo), 1000)
     where id = l.id;
    n := n + 1;
  end loop;
  perform app.prod_evento(m, 'CONTESTADO', null, v_me.id, 'DONO', btrim(p_motivo), jsonb_build_object('lancamentos', to_jsonb(p_lancamentos)));
  if not exists (select 1 from app.prod_candidatos(m, app.hoje(m.tenant_id))) then
    update public.dfp_prod_mapas set estado = 'AGUARDANDO_VALIDADOR' where id = m.id returning * into m;
  end if;
  perform app.prod_avisar_cadeia(m, 'CONTESTACAO:' || extract(epoch from now())::bigint);
  perform app.auditar('PROD_MAPA_CONTESTADO', 'prod_mapa', m.id::text, jsonb_build_object('itens', n, 'motivo', left(btrim(p_motivo), 500)), m.tenant_id);
  return app.prod_mapa_json(m, v_me, false);
end $$;

-- sem ninguém na cadeia (mapa do Diretor sem Secretário, Diretor não cadastrado...): o administrador designa quem valida
create or replace function public.dfp_prod_designar_validador(p_mapa_id uuid, p_validador text, p_motivo text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); m public.dfp_prod_mapas; v_hoje date;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if v_me.role <> 'admin' then raise exception 'DFP: o validador é designado pelo administrador' using errcode = '42501'; end if;
  select * into m from public.dfp_prod_mapas x where x.id = p_mapa_id and x.tenant_id = v_me.tenant_id for update;
  if m.id is null or m.cadeia_completa_em is not null or m.estado not in ('ENVIADO', 'CHEFIA_IMEDIATA', 'DIRETOR', 'SECRETARIO', 'AGUARDANDO_VALIDADOR') then
    raise exception 'DFP: mapa não encontrado ou fora da validação' using errcode = '22023';
  end if;
  v_hoje := app.hoje(m.tenant_id);
  if exists (select 1 from app.prod_candidatos(m, v_hoje) c where c.papel <> 'DESIGNADO') then
    raise exception 'DFP: a cadeia tem validador disponível para esta etapa' using errcode = '22023';
  end if;
  if length(btrim(coalesce(p_motivo, ''))) < 10 then raise exception 'DFP: informe o motivo/ato da designação (mínimo 10 caracteres)' using errcode = '22023'; end if;
  if not app.prod_elegivel(p_validador, m.servidor_id) or app.prod_ausente(p_validador, v_hoje) then
    raise exception 'DFP: validador inválido — não pode ser o dono do mapa, subordinado dele, nem estar ausente' using errcode = '22023';
  end if;
  update public.dfp_prod_mapas set validador_designado_id = p_validador, designado_por = v_me.id, designado_em = now() where id = m.id returning * into m;
  perform app.prod_evento(m, 'VALIDADOR_DESIGNADO', m.etapa_atual, v_me.id, 'ADMIN', btrim(p_motivo), jsonb_build_object('validador', p_validador));
  perform app.prod_avisar_cadeia(m, 'DESIGNADO:' || p_validador);
  perform app.auditar('PROD_VALIDADOR_DESIGNADO', 'prod_mapa', m.id::text, jsonb_build_object('validador', p_validador, 'motivo', left(btrim(p_motivo), 500)), m.tenant_id);
  return app.prod_mapa_json(m, v_me, false);
end $$;

-- art. 10: fiscalização especial — pontos por determinação expressa do Diretor, com relatório
create or replace function public.dfp_prod_art10_lancar(p_servidor_id text, p_mes text, p_pontos numeric, p_relatorio text, p_evidencia jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); s public.dfp_servidores; v_comp date; v_alvo date; v_item public.dfp_prod_itens; v_cfg jsonb;
        v_uuid uuid := gen_random_uuid(); v_id bigint;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into s from public.dfp_servidores x where x.id = p_servidor_id and x.tenant_id = v_me.tenant_id;
  if s.id is null or not app.prod_participa(s) then raise exception 'DFP: servidor não participa da produtividade' using errcode = '22023'; end if;
  if v_me.id is distinct from app.prod_diretor(s.tenant_id, s.fiscalizacao_tipo_key) or v_me.id = s.id then
    raise exception 'DFP: a fiscalização especial (art. 10) é atribuída só pelo Diretor do departamento, e não ao próprio mapa' using errcode = '42501';
  end if;
  v_comp := app.prod_competencia_valida(s.tenant_id, p_mes);
  v_cfg := app.prod_cfg(s.tenant_id, v_comp);
  select i.* into v_item from public.dfp_prod_itens i where i.tabela_id = (v_cfg->>'tabela_id')::bigint and i.ativo and i.regra_fonte = 'ART10' limit 1;
  if v_item.chave is null then raise exception 'DFP: a tabela do município não tem o item do art. 10' using errcode = '22023'; end if;
  if p_pontos is null or p_pontos <= 0 or p_pontos <> round(p_pontos) or p_pontos > coalesce((v_cfg->>'art10_max_pontos')::numeric, 600) then
    raise exception 'DFP: pontos inválidos (inteiro entre 1 e %)', coalesce((v_cfg->>'art10_max_pontos')::numeric, 600) using errcode = '22023';
  end if;
  if length(btrim(coalesce(p_relatorio, ''))) < 30 then raise exception 'DFP: o art. 10 exige relatório (mínimo 30 caracteres)' using errcode = '22023'; end if;
  v_alvo := app.prod_primeiro_aberto(s.id, v_comp);
  perform app.prod_mapa_garantir(s.id, v_alvo);
  insert into public.dfp_prod_lancamentos (tenant_id, servidor_id, competencia, competencia_fato, item_chave, origem, chave_fonte, fonte_tipo, fonte_id,
    ajuste, data_fato, hora_servidor, quantidade, valor_unitario, pontos, situacao, detalhe, decidido_por, decidido_em, decisao_papel)
  values (s.tenant_id, s.id, v_alvo, v_comp, v_item.chave, 'ART10', 'ART10:' || v_uuid, 'ART10', v_uuid::text, v_alvo <> v_comp, app.hoje(s.tenant_id), now(),
    1, p_pontos, p_pontos, 'CONTA', jsonb_build_object('relatorio', left(btrim(p_relatorio), 4000), 'evidencia', coalesce(p_evidencia, '{}'::jsonb)),
    v_me.id, now(), 'DIRETOR')
  returning id into v_id;
  perform app.auditar('PROD_ART10_LANCADO', 'prod_lancamento', v_id::text, jsonb_build_object('servidor', s.id, 'pontos', p_pontos,
    'competencia', to_char(v_alvo, 'YYYY-MM')), s.tenant_id);
  return jsonb_build_object('lancamento_id', v_id, 'competencia', to_char(v_alvo, 'YYYY-MM'), 'pontos', p_pontos);
end $$;

create or replace function public.dfp_prod_art10_cancelar(p_lancamento_id bigint, p_motivo text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); l public.dfp_prod_lancamentos; s public.dfp_servidores;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into l from public.dfp_prod_lancamentos x where x.id = p_lancamento_id and x.tenant_id = v_me.tenant_id and x.origem = 'ART10';
  select * into s from public.dfp_servidores x where x.id = l.servidor_id;
  if l.id is null or v_me.id is distinct from app.prod_diretor(s.tenant_id, s.fiscalizacao_tipo_key) then raise exception 'DFP: lançamento não encontrado' using errcode = '42501'; end if;
  if length(btrim(coalesce(p_motivo, ''))) < 10 then raise exception 'DFP: informe o motivo' using errcode = '22023'; end if;
  delete from public.dfp_prod_lancamentos where id = l.id;   -- a trava só deixa no mês aberto
  perform app.auditar('PROD_ART10_CANCELADO', 'prod_lancamento', l.id::text, jsonb_build_object('servidor', l.servidor_id, 'pontos', l.pontos, 'motivo', left(btrim(p_motivo), 500)), l.tenant_id);
  return jsonb_build_object('status', 'CANCELADO');
end $$;

-- art. 5º, parágrafo único: a chefia classifica o motivo da anulação/cancelamento do auto (só NULIDADE desconta)
create or replace function public.dfp_prod_classificar_auto(p_documento_id text, p_classificacao text, p_fundamento text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); d public.dfp_documentos; v_cls text := upper(btrim(coalesce(p_classificacao, ''))); r public.dfp_servidores;
begin
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: a classificação do motivo é da chefia' using errcode = '42501'; end if;
  select * into d from public.dfp_documentos x where x.id = p_documento_id and x.tenant_id = v_me.tenant_id;
  if d.id is null or d.tipo <> 'AUTO DE INFRAÇÃO' then raise exception 'DFP: auto de infração não encontrado' using errcode = '22023'; end if;
  if v_cls not in ('NULIDADE', 'ALTERACAO_LEGAL_POSTERIOR', 'OUTRA_RAZAO_AUTORIDADE') then
    raise exception 'DFP: classificação inválida (NULIDADE, ALTERACAO_LEGAL_POSTERIOR ou OUTRA_RAZAO_AUTORIDADE)' using errcode = '22023';
  end if;
  if length(btrim(coalesce(p_fundamento, ''))) < 10 then raise exception 'DFP: informe o fundamento (mínimo 10 caracteres)' using errcode = '22023'; end if;
  perform app.prod_motivo_gravar(d, v_cls, 'CHEFIA', p_fundamento, v_me.id);
  select * into r from public.dfp_servidores x where x.id = (select y.fiscal_id from public.dfp_documentos y where y.id = app.prod_doc_raiz(d.id));
  if r.id is not null and app.prod_participa(r) then perform app.prod_apurar(r.id); end if;
  return jsonb_build_object('documento_id', d.id, 'classificacao', v_cls);
end $$;

create or replace function app.prod_motivo_gravar(p_doc public.dfp_documentos, p_cls text, p_origem text, p_fundamento text, p_por text) returns void
language plpgsql security definer set search_path = ''
as $$ begin
  insert into public.dfp_prod_auto_motivos (documento_id, tenant_id, classificacao, origem, fundamento, registrado_por)
  values (p_doc.id, p_doc.tenant_id, p_cls, p_origem, left(btrim(p_fundamento), 1000), p_por)
  on conflict (documento_id) do update set classificacao = excluded.classificacao, origem = excluded.origem, fundamento = excluded.fundamento,
    registrado_por = excluded.registrado_por, atualizado_em = now();
  perform app.auditar('PROD_AUTO_MOTIVO_CLASSIFICADO', 'documento', p_doc.id, jsonb_build_object('classificacao', p_cls, 'origem', p_origem,
    'fundamento', left(btrim(p_fundamento), 500)), p_doc.tenant_id);
end $$;

-- cancelamento com o motivo classificado (art. 5º, parágrafo único): obrigatório para auto de infração; a RPC antiga de 2
-- argumentos continua igual (o auto cancelado por ela fica A CONFERIR na produtividade até a chefia classificar)
create or replace function public.dfp_cancelar_documento(p_documento_id text, p_motivo text, p_classificacao_art5 text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); d public.dfp_documentos; v_cls text := upper(btrim(coalesce(p_classificacao_art5, ''))); v_r jsonb;
begin
  select * into d from public.dfp_documentos x where x.id = p_documento_id and x.tenant_id = v_me.tenant_id;
  if d.tipo = 'AUTO DE INFRAÇÃO' and v_cls not in ('NULIDADE', 'ALTERACAO_LEGAL_POSTERIOR', 'OUTRA_RAZAO_AUTORIDADE') then
    raise exception 'DFP: classifique o motivo do cancelamento do auto (art. 5º, parágrafo único): NULIDADE, ALTERACAO_LEGAL_POSTERIOR ou OUTRA_RAZAO_AUTORIDADE'
      using errcode = '22023';
  end if;
  v_r := public.dfp_cancelar_documento(p_documento_id, p_motivo);
  if d.tipo = 'AUTO DE INFRAÇÃO' then perform app.prod_motivo_gravar(d, v_cls, 'CANCELAMENTO', p_motivo, v_me.id); end if;
  return v_r || jsonb_strip_nulls(jsonb_build_object('classificacao_art5', nullif(v_cls, '')));
end $$;

-- revisão de ofício (2.14, art. 65) com a classificação: ANULAR exige o motivo classificado. Só existe se a 2.14 estiver instalada.
-- Chamar com os 6 parâmetros (p_documento_sei pode ser null): sem valor padrão, para não ficar ambígua com a de 5 argumentos.
do $do$
begin
  if to_regprocedure('public.dfp_auto_revisar(text, text, numeric, text, text)') is null then return; end if;
  execute $f$
create or replace function public.dfp_auto_revisar(p_documento_id text, p_acao text, p_valor numeric, p_texto text, p_documento_sei text,
  p_classificacao_art5 text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); d public.dfp_documentos; v_cls text := upper(btrim(coalesce(p_classificacao_art5, ''))); v_r jsonb;
begin
  if upper(btrim(coalesce(p_acao, ''))) = 'ANULAR' and v_cls not in ('NULIDADE', 'ALTERACAO_LEGAL_POSTERIOR', 'OUTRA_RAZAO_AUTORIDADE') then
    raise exception 'DFP: classifique o motivo da anulação (art. 5º, parágrafo único): NULIDADE, ALTERACAO_LEGAL_POSTERIOR ou OUTRA_RAZAO_AUTORIDADE'
      using errcode = '22023';
  end if;
  v_r := public.dfp_auto_revisar(p_documento_id, p_acao, p_valor, p_texto, p_documento_sei);
  if upper(btrim(coalesce(p_acao, ''))) = 'ANULAR' then
    select * into d from public.dfp_documentos x where x.id = p_documento_id and x.tenant_id = v_me.tenant_id;
    perform app.prod_motivo_gravar(d, v_cls, 'REVISAO', p_texto, v_me.id);
  end if;
  return v_r || jsonb_strip_nulls(jsonb_build_object('classificacao_art5', nullif(v_cls, '')));
end $$;
  $f$;
end $do$;

-- ---------------------------------------------------------------------------------------------- 14. geração do PDF e assinaturas
-- caminho do PDF no armazenamento (bucket dfp-documentos): <município>/produtividade/<AAAA-MM>/<número>_<id>[_assinado_fiscal|_assinado_diretor].pdf
create or replace function app.prod_caminho(p_mapa public.dfp_prod_mapas, p_sufixo text default '') returns text
language sql stable security definer set search_path = ''
as $$ select p_mapa.tenant_id || '/produtividade/' || to_char(p_mapa.competencia, 'YYYY-MM') || '/' || p_mapa.numero || '_' || p_mapa.id || coalesce(p_sufixo, '') || '.pdf' $$;

create or replace function app.prod_codigo_verificador() returns text
language sql volatile security definer set search_path = ''
as $$ select string_agg(substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789', 1 + (get_byte(x.b, g.i) % 32), 1), '' order by g.i)
        from (select extensions.gen_random_bytes(10) as b) x, generate_series(0, 9) g(i) $$;

-- conteúdo congelado do PDF (Anexo II + banco + descontos do art. 5º + detalhe por ato + trilha da validação)
create or replace function app.prod_conteudo(p_mapa public.dfp_prod_mapas, p_numero text, p_codigo text, p_signatario text) returns jsonb
language sql stable security definer set search_path = ''
as $$ select jsonb_build_object('schema', 'dfp.prod.mapa/1', 'numero', p_numero, 'codigo_verificacao', p_codigo,
  'competencia', to_char(p_mapa.competencia, 'YYYY-MM'), 'gerado_em', now(),
  'municipio', jsonb_build_object('id', t.id, 'nome', t.nome_municipio, 'uf', t.uf, 'orgao', t.sigla_orgao, 'identidade', t.identidade,
    'validacao', t.validation_base_url, 'demonstracao', t.demonstracao),
  'departamento', p_mapa.departamento, 'coordenacao', p_mapa.coordenacao,
  'servidor', jsonb_build_object('id', s.id, 'nome', s.nome, 'matricula', s.matricula, 'cargo', s.role),
  'calculo', app.prod_mapa_calcular(p_mapa),
  'detalhe', coalesce((select jsonb_agg(app.prod_lancamento_json(l) order by l.origem = 'ART5', l.item_chave, l.data_fato, l.id)
      from public.dfp_prod_lancamentos l where l.servidor_id = p_mapa.servidor_id and l.competencia = p_mapa.competencia), '[]'::jsonb),
  'trilha', coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('acao', e.acao, 'etapa', e.etapa, 'servidor', app.prod_nome(e.servidor_id),
      'papel', e.papel, 'motivo', e.motivo, 'em', e.em)) order by e.id) from public.dfp_prod_mapa_eventos e where e.mapa_id = p_mapa.id), '[]'::jsonb),
  'assinaturas_previstas', jsonb_build_object('fiscal', s.nome, 'diretor', app.prod_nome(p_signatario)))
  from public.dfp_servidores s, public.dfp_tenants t where s.id = p_mapa.servidor_id and t.id = p_mapa.tenant_id $$;

-- 1º passo da geração (Diretor ou quem tem GERAR_MAPAS): só com a cadeia completa e o mês anterior assinado. Atribui número
-- (MPF-AAAA-NNNN) e código verificador novos, congela o conteúdo (hash) e devolve os dados para montar o PDF. Por fiscal
-- (p_mapa_ids) ou em lote (todo o mês do departamento); os mapas que faltam vêm listados com a etapa em que estão.
create or replace function public.dfp_prod_mapas_preparar(p_mes text, p_mapa_ids uuid[] default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_comp date := app.prod_competencia(p_mes); m public.dfp_prod_mapas; v_num text; v_cod text;
        v_seq integer; v_ano integer; v_sig text; v_cont jsonb; v_prontos jsonb := '[]'::jsonb; v_faltam jsonb := '[]'::jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if v_comp is null then raise exception 'DFP: mês inválido (AAAA-MM)' using errcode = '22023'; end if;
  if p_mapa_ids is null and app.prod_acesso(v_me, 'GERAR_MAPAS', v_me.fiscalizacao_tipo_key) is null then
    raise exception 'DFP: gerar mapas é do Diretor ou de quem tem a permissão "Gerar mapas de produtividade"' using errcode = '42501';
  end if;
  for m in select * from public.dfp_prod_mapas x where x.tenant_id = v_me.tenant_id and x.competencia = v_comp
             and (case when p_mapa_ids is null then x.departamento = v_me.fiscalizacao_tipo_key else x.id = any(p_mapa_ids) end)
            order by x.servidor_id for update loop
    if app.prod_acesso(v_me, 'GERAR_MAPAS', m.departamento) is null then
      raise exception 'DFP: gerar mapas é do Diretor ou de quem tem a permissão "Gerar mapas de produtividade"' using errcode = '42501';
    end if;
    if m.cadeia_completa_em is null or m.estado not in ('CHEFIA_IMEDIATA', 'DIRETOR', 'SECRETARIO') then
      v_faltam := v_faltam || jsonb_build_object('mapa_id', m.id, 'servidor', app.prod_nome(m.servidor_id), 'estado', m.estado, 'etapa_atual', m.etapa_atual,
        'motivo', case when m.estado in ('AGUARDANDO_ASSINATURA_FISCAL', 'AGUARDANDO_ASSINATURA_DIRETOR', 'ASSINADO', 'ENVIADO_DP') then 'JA_GERADO' else 'CADEIA_INCOMPLETA' end);
      continue;
    end if;
    if exists (select 1 from public.dfp_prod_mapas p where p.servidor_id = m.servidor_id and p.competencia < m.competencia and p.estado not in ('ASSINADO', 'ENVIADO_DP')
                 and exists (select 1 from public.dfp_prod_lancamentos l where l.servidor_id = p.servidor_id and l.competencia = p.competencia)) then
      v_faltam := v_faltam || jsonb_build_object('mapa_id', m.id, 'servidor', app.prod_nome(m.servidor_id), 'estado', m.estado, 'motivo', 'MES_ANTERIOR_NAO_ASSINADO');
      continue;
    end if;
    v_ano := extract(year from app.hoje(m.tenant_id))::integer;
    if m.numero is null then
      select a.inicio into v_seq from app.alocar_numeros(m.tenant_id, 'MPF', v_ano, 1) a;
      v_num := app.prefixo(m.tenant_id, 'MPF') || '-' || v_ano || '-' || app.zpad(v_seq, app.digitos(m.tenant_id));
    else
      v_num := m.numero;
    end if;
    v_cod := app.prod_codigo_verificador();
    v_sig := case when app.prod_diretor(m.tenant_id, m.departamento) is not null and app.prod_diretor(m.tenant_id, m.departamento) <> m.servidor_id
                  then app.prod_diretor(m.tenant_id, m.departamento)
                  else (select e.servidor_id from public.dfp_prod_mapa_eventos e where e.mapa_id = m.id and e.acao = 'VALIDADO' order by e.id desc limit 1) end;
    v_cont := app.prod_conteudo(m, v_num, v_cod, v_sig);
    update public.dfp_prod_mapas set numero = v_num, codigo_verificacao = v_cod, conteudo = v_cont, hash_conteudo = app.sha256_hex(v_cont::text),
           preparado_por = v_me.id, preparado_em = now(), signatario_diretor_id = v_sig, pdf_path = null, hash_pdf = null
     where id = m.id returning * into m;
    v_prontos := v_prontos || jsonb_build_object('mapa_id', m.id, 'numero', m.numero, 'codigo_verificacao', m.codigo_verificacao,
      'pdf_path', app.prod_caminho(m), 'hash_conteudo', m.hash_conteudo, 'conteudo', m.conteudo);
  end loop;
  perform app.auditar('PROD_MAPAS_PREPARADOS', 'prod_mapa', to_char(v_comp, 'YYYY-MM'), jsonb_build_object('prontos', jsonb_array_length(v_prontos),
    'faltam', jsonb_array_length(v_faltam)), v_me.tenant_id);
  return jsonb_build_object('competencia', to_char(v_comp, 'YYYY-MM'), 'prontos', v_prontos, 'faltam', v_faltam);
end $$;

-- 2º passo: registra o PDF gerado (enviado ao armazenamento por quem gerou) e o hash; o mapa passa a aguardar o fiscal.
-- p: [{mapa_id, pdf_path, hash_pdf_sha256}]
create or replace function public.dfp_prod_mapas_registrar_pdf(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); i jsonb; m public.dfp_prod_mapas; v_h text; n integer := 0;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if jsonb_typeof(p) <> 'array' or jsonb_array_length(p) = 0 then raise exception 'DFP: informe os PDFs gerados' using errcode = '22023'; end if;
  for i in select * from jsonb_array_elements(p) loop
    select * into m from public.dfp_prod_mapas x where x.id = app.uuid_seguro(i->>'mapa_id') and x.tenant_id = v_me.tenant_id for update;
    if m.id is null then raise exception 'DFP: mapa não encontrado' using errcode = '22023'; end if;
    if app.prod_acesso(v_me, 'GERAR_MAPAS', m.departamento) is null then raise exception 'DFP: sem permissão para gerar mapas deste departamento' using errcode = '42501'; end if;
    if m.cadeia_completa_em is null or m.hash_conteudo is null or m.estado not in ('CHEFIA_IMEDIATA', 'DIRETOR', 'SECRETARIO') then
      raise exception 'DFP: o mapa de % não está pronto para gerar (prepare antes; cadeia completa)', app.prod_nome(m.servidor_id) using errcode = '22023';
    end if;
    v_h := lower(btrim(coalesce(i->>'hash_pdf_sha256', '')));
    if v_h !~ '^[0-9a-f]{64}$' then raise exception 'DFP: hash SHA-256 do PDF inválido' using errcode = '22023'; end if;
    if i->>'pdf_path' is distinct from app.prod_caminho(m) then raise exception 'DFP: caminho do PDF inválido (esperado %)', app.prod_caminho(m) using errcode = '22023'; end if;
    if not exists (select 1 from storage.objects o where o.bucket_id = 'dfp-documentos' and o.name = i->>'pdf_path' and o.owner_id = auth.uid()::text) then
      raise exception 'DFP: PDF não encontrado no armazenamento ou enviado por outro usuário' using errcode = '42501';
    end if;
    update public.dfp_prod_mapas set pdf_path = i->>'pdf_path', hash_pdf = v_h, gerado_por = v_me.id, gerado_em = now(), estado = 'AGUARDANDO_ASSINATURA_FISCAL'
     where id = m.id returning * into m;
    perform app.prod_evento(m, 'PDF_GERADO', null, v_me.id, case when v_me.id = app.prod_diretor(m.tenant_id, m.departamento) then 'DIRETOR' else 'AUTORIZADO' end,
      null, jsonb_build_object('numero', m.numero, 'hash_pdf', v_h, 'hash_conteudo', m.hash_conteudo));
    perform app.prod_notificar(m.tenant_id, m.servidor_id, 'MAPA_ASSINAR', m.id::text, 'MAPA_ASSINAR:' || m.id || ':' || v_h, format('Assine o seu mapa de %s (gov.br)', to_char(m.competencia, 'MM/YYYY')),
      format('Mapa %s pronto para a sua assinatura.', m.numero));
    perform app.auditar('PROD_MAPA_PDF_GERADO', 'prod_mapa', m.id::text, jsonb_build_object('numero', m.numero, 'hash_pdf', v_h), m.tenant_id);
    n := n + 1;
  end loop;
  return jsonb_build_object('registrados', n);
end $$;

-- banco: grava o livro-razão a partir do conteúdo congelado (crédito, uso, valor desprezado)
create or replace function app.prod_banco_registrar(p_mapa public.dfp_prod_mapas) returns void
language plpgsql security definer set search_path = ''
as $$
declare b jsonb := p_mapa.conteudo->'calculo'->'banco'; v_ant numeric := coalesce((p_mapa.conteudo->'calculo'->'banco'->>'saldo_anterior')::numeric, 0);
begin
  if coalesce((b->>'credito')::numeric, 0) > 0 then
    insert into public.dfp_prod_banco (tenant_id, servidor_id, competencia, tipo, pontos, saldo_apos, mapa_id, motivo)
    values (p_mapa.tenant_id, p_mapa.servidor_id, p_mapa.competencia, 'CREDITO', (b->>'credito')::numeric, v_ant + (b->>'credito')::numeric, p_mapa.id, 'Excedente (art. 4º)');
  end if;
  if coalesce((b->>'uso')::numeric, 0) > 0 then
    insert into public.dfp_prod_banco (tenant_id, servidor_id, competencia, tipo, pontos, saldo_apos, mapa_id, motivo)
    values (p_mapa.tenant_id, p_mapa.servidor_id, p_mapa.competencia, 'USO', (b->>'uso')::numeric, v_ant - (b->>'uso')::numeric, p_mapa.id, 'Uso do saldo (art. 4º, parágrafo único)');
  end if;
  if coalesce((b->>'desprezado')::numeric, 0) > 0 then
    insert into public.dfp_prod_banco (tenant_id, servidor_id, competencia, tipo, pontos, saldo_apos, mapa_id, motivo)
    values (p_mapa.tenant_id, p_mapa.servidor_id, p_mapa.competencia, 'DESPREZADO', (b->>'desprezado')::numeric, (b->>'saldo_final')::numeric, p_mapa.id,
            'Acima do teto do banco (art. 4º)');
  end if;
end $$;

-- SERVIÇO (Edge Function de assinatura, service_role): registra a assinatura gov.br do FISCAL (sobre o PDF gerado) e depois a
-- do DIRETOR (sobre o PDF já assinado pelo fiscal, sem alteração: p_hash_base_sha256 = hash do arquivo do fiscal). A conferência
-- criptográfica é da Edge Function; aqui: quem assina, ordem, caminhos, arquivo no armazenamento e a corrente de hashes.
create or replace function public.dfp_srv_prod_mapa_assinatura(p_auth_uid uuid, p_mapa_id uuid, p_papel text, p_pdf_path text, p_hash_sha256 text,
  p_hash_base_sha256 text, p_status text, p_resultado jsonb, p_assinante text, p_data_assinatura timestamptz, p_nivel text default null)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores; m public.dfp_prod_mapas; v_papel text := upper(btrim(coalesce(p_papel, ''))); v_base text; v_path text; v_aceito boolean;
        v_motivo text; v_hoje date; v_h text := lower(btrim(coalesce(p_hash_sha256, ''))); v_hb text := lower(btrim(coalesce(p_hash_base_sha256, ''))); v_id bigint;
begin
  select * into v_me from public.dfp_servidores s where s.auth_user_id = p_auth_uid and s.ativo and not s.sandbox;
  if v_me.id is null then raise exception 'DFP: servidor não encontrado' using errcode = '42501'; end if;
  select * into m from public.dfp_prod_mapas x where x.id = p_mapa_id and x.tenant_id = v_me.tenant_id for update;
  if m.id is null then raise exception 'DFP: mapa não encontrado' using errcode = '22023'; end if;
  if v_papel not in ('FISCAL', 'DIRETOR') then raise exception 'DFP: papel inválido (FISCAL ou DIRETOR)' using errcode = '22023'; end if;
  if v_h !~ '^[0-9a-f]{64}$' or v_hb !~ '^[0-9a-f]{64}$' then raise exception 'DFP: hash inválido' using errcode = '22023'; end if;
  if p_status not in ('VALIDA', 'VALIDA_SEM_CADEIA', 'INVALIDA', 'SEM_ASSINATURA') then raise exception 'DFP: status inválido' using errcode = '22023'; end if;
  v_hoje := app.hoje(m.tenant_id);
  if v_papel = 'FISCAL' then
    if m.estado <> 'AGUARDANDO_ASSINATURA_FISCAL' then raise exception 'DFP: o mapa não aguarda a assinatura do fiscal (%)', m.estado using errcode = '22023'; end if;
    if v_me.id <> m.servidor_id then raise exception 'DFP: o campo FISCAL é assinado só pelo próprio fiscal' using errcode = '42501'; end if;
    v_base := m.hash_pdf; v_path := app.prod_caminho(m, '_assinado_fiscal');
  else
    if m.estado <> 'AGUARDANDO_ASSINATURA_DIRETOR' then raise exception 'DFP: o mapa não aguarda a assinatura do Diretor (%)', m.estado using errcode = '22023'; end if;
    if not (v_me.id = m.signatario_diretor_id
            or (app.prod_ausente(m.signatario_diretor_id, v_hoje) and v_me.id = any(app.prod_substitutos(m.signatario_diretor_id, v_hoje))))
       or not app.prod_elegivel(v_me.id, m.servidor_id) then
      raise exception 'DFP: o campo DIRETOR é assinado pelo Diretor (ou substituto designado), nunca pelo dono do mapa nem subordinado dele' using errcode = '42501';
    end if;
    v_base := m.fiscal_hash; v_path := app.prod_caminho(m, '_assinado_diretor');
  end if;
  if p_pdf_path is distinct from v_path then raise exception 'DFP: caminho do PDF assinado inválido (esperado %)', v_path using errcode = '22023'; end if;
  if not exists (select 1 from storage.objects o where o.bucket_id = 'dfp-documentos' and o.name = p_pdf_path and o.owner_id = p_auth_uid::text) then
    raise exception 'DFP: PDF assinado não encontrado no armazenamento' using errcode = '42501';
  end if;
  v_aceito := p_status = 'VALIDA' or (p_status = 'VALIDA_SEM_CADEIA' and app.demonstracao(m.tenant_id));
  if not v_aceito then v_motivo := case when p_status = 'VALIDA_SEM_CADEIA' then 'cadeia_nao_conferida' else 'assinatura_invalida' end;
  elsif v_hb <> v_base then v_aceito := false; v_motivo := 'pdf_base_divergente';
  elsif v_h = v_base then v_aceito := false; v_motivo := 'arquivo_sem_nova_assinatura';
  end if;
  insert into public.dfp_prod_mapa_assinaturas (tenant_id, mapa_id, papel, servidor_id, arquivo_path, hash_arquivo, hash_base, status, aceito, motivo, resultado,
    assinante, assinado_em, nivel)
  values (m.tenant_id, m.id, v_papel, v_me.id, p_pdf_path, v_h, v_hb, p_status, v_aceito, v_motivo, coalesce(p_resultado, '{}'::jsonb),
    left(coalesce(p_assinante, ''), 160), p_data_assinatura, upper(nullif(btrim(coalesce(p_nivel, '')), '')))
  returning id into v_id;
  if v_aceito and v_papel = 'FISCAL' then
    update public.dfp_prod_mapas set fiscal_pdf_path = p_pdf_path, fiscal_hash = v_h, fiscal_assinante = left(coalesce(p_assinante, ''), 160),
           fiscal_assinado_em = p_data_assinatura, fiscal_verificado_em = now(), estado = 'AGUARDANDO_ASSINATURA_DIRETOR'
     where id = m.id returning * into m;
    perform app.prod_evento(m, 'ASSINATURA_FISCAL', null, v_me.id, 'FISCAL', null, jsonb_build_object('hash', v_h, 'assinante', p_assinante, 'verificacao_id', v_id));
    perform app.prod_notificar(m.tenant_id, m.signatario_diretor_id, 'MAPA_ASSINAR', m.id::text, 'MAPA_ASSINAR:' || m.id || ':' || v_h,
      format('Mapa %s assinado pelo fiscal — assine como Diretor', m.numero), app.prod_nome(m.servidor_id));
  elsif v_aceito then
    update public.dfp_prod_mapas set diretor_pdf_path = p_pdf_path, diretor_hash = v_h, diretor_assinante = left(coalesce(p_assinante, ''), 160),
           diretor_assinado_em = p_data_assinatura, diretor_verificado_em = now(), diretor_servidor_id = v_me.id, estado = 'ASSINADO', congelado_em = now(),
           hash_congelado = app.sha256_hex(concat_ws('|', m.numero, m.hash_conteudo, m.hash_pdf, m.fiscal_hash, v_h))
     where id = m.id returning * into m;
    perform app.prod_banco_registrar(m);
    perform app.prod_evento(m, 'ASSINATURA_DIRETOR', null, v_me.id, case when v_me.id = m.signatario_diretor_id then 'DIRETOR' else 'SUBSTITUTO' end, null,
      jsonb_build_object('hash', v_h, 'assinante', p_assinante, 'verificacao_id', v_id, 'hash_congelado', m.hash_congelado));
    perform app.prod_notificar(m.tenant_id, m.servidor_id, 'MAPA_ASSINAR', m.id::text, 'MAPA_ASSINADO:' || m.id, format('Mapa %s assinado e congelado', m.numero),
      format('Pontos do mês: %s.', m.conteudo->'calculo'->'totais'->>'pontos_finais'));
  end if;
  perform app.auditar(case when v_aceito then 'PROD_ASSINATURA_ACEITA' else 'PROD_ASSINATURA_RECUSADA' end, 'prod_mapa', m.id::text,
    jsonb_strip_nulls(jsonb_build_object('papel', v_papel, 'hash', v_h, 'hash_base', v_hb, 'status', p_status, 'motivo', v_motivo, 'verificacao_id', v_id)), m.tenant_id);
  return jsonb_strip_nulls(jsonb_build_object('aceito', v_aceito, 'motivo', v_motivo, 'estado', m.estado, 'verificacao_id', v_id));
end $$;

-- SERVIÇO: dados para a Edge Function conferir/assinar (caminhos e hashes esperados, nomes para comparar com o certificado)
create or replace function public.dfp_srv_prod_mapa_dados(p_mapa_id uuid) returns jsonb
language sql stable security definer set search_path = ''
as $$ select jsonb_strip_nulls(jsonb_build_object('mapa_id', m.id, 'tenant_id', m.tenant_id, 'numero', m.numero, 'codigo_verificacao', m.codigo_verificacao,
  'competencia', to_char(m.competencia, 'YYYY-MM'), 'estado', m.estado, 'pdf_path', m.pdf_path, 'hash_pdf', m.hash_pdf, 'hash_conteudo', m.hash_conteudo,
  'fiscal_pdf_path', m.fiscal_pdf_path, 'fiscal_hash', m.fiscal_hash, 'diretor_pdf_path', m.diretor_pdf_path, 'diretor_hash', m.diretor_hash,
  'caminho_assinado_fiscal', case when m.numero is not null then app.prod_caminho(m, '_assinado_fiscal') end,
  'caminho_assinado_diretor', case when m.numero is not null then app.prod_caminho(m, '_assinado_diretor') end,
  'fiscal', jsonb_build_object('id', s.id, 'nome', s.nome, 'matricula', s.matricula, 'auth_user_id', s.auth_user_id),
  'diretor', jsonb_build_object('id', d.id, 'nome', d.nome, 'matricula', d.matricula,
    'substitutos', (select jsonb_agg(jsonb_build_object('id', x.id, 'nome', x.nome)) from public.dfp_servidores x
                     where x.id = any(app.prod_substitutos(m.signatario_diretor_id, app.hoje(m.tenant_id))))),
  'demonstracao', app.demonstracao(m.tenant_id)))
  from public.dfp_prod_mapas m join public.dfp_servidores s on s.id = m.servidor_id left join public.dfp_servidores d on d.id = m.signatario_diretor_id
 where m.id = p_mapa_id $$;

-- SERVIÇO: validador público (QR do mapa): número + código; devolve o mínimo
create or replace function public.dfp_srv_prod_mapa_validar(p_numero text, p_codigo text) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare m public.dfp_prod_mapas; s public.dfp_servidores;
begin
  if coalesce(btrim(p_codigo), '') = '' then return jsonb_build_object('status', 'codigo_obrigatorio'); end if;
  select * into m from public.dfp_prod_mapas x where x.numero = upper(btrim(p_numero)) and x.codigo_verificacao = upper(btrim(p_codigo));
  if m.id is null then return jsonb_build_object('status', 'nao_encontrado'); end if;
  select * into s from public.dfp_servidores x where x.id = m.servidor_id;
  return jsonb_strip_nulls(jsonb_build_object('status', 'encontrado', 'tipo', 'MAPA_MENSAL_PRODUTIVIDADE', 'numero', m.numero, 'competencia', to_char(m.competencia, 'YYYY-MM'),
    'municipio', m.tenant_id, 'servidor', s.nome, 'matricula', regexp_replace(coalesce(s.matricula, ''), '\d(?=\d{2})', '*', 'g'),
    'situacao', m.estado, 'assinado', m.estado in ('ASSINADO', 'ENVIADO_DP'), 'pontos', m.conteudo->'calculo'->'totais'->'pontos_finais',
    'hash_pdf', m.hash_pdf, 'hash_assinado_fiscal', m.fiscal_hash, 'hash_assinado_diretor', m.diretor_hash, 'congelado_em', m.congelado_em,
    'hash_congelado', m.hash_congelado));
end $$;

-- ---------------------------------------------------------------------------------------------- 15. painel, pendências, DP e rotina
drop function if exists app.prod_linha_painel(public.dfp_prod_mapas, public.dfp_servidores, date);
create or replace function app.prod_linha_painel(m public.dfp_prod_mapas, s public.dfp_servidores, p_hoje date, p_comp date) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_calc jsonb; v_prazo date;
begin
  v_prazo := app.prod_mes_mais(p_comp, 1) + coalesce((app.prod_cfg(s.tenant_id, p_comp)->>'prazo_envio_dia')::int, 5) - 1;
  if m.id is not null then v_calc := case when m.hash_conteudo is not null then m.conteudo->'calculo' else app.prod_mapa_calcular(m) end; end if;
  return jsonb_strip_nulls(jsonb_build_object('servidor_id', s.id, 'nome', s.nome, 'matricula', s.matricula, 'coordenacao', s.coord, 'cargo', s.role,
    'mapa_id', m.id, 'estado', coalesce(m.estado, 'SEM_MAPA'), 'etapa_atual', m.etapa_atual,
    'validadores', (select jsonb_agg(app.prod_nome(c.servidor_id)) from app.prod_candidatos(m, p_hoje) c),
    'atrasado', coalesce(m.estado, 'RASCUNHO') = 'RASCUNHO' and p_hoje > v_prazo, 'enviado_atrasado', m.enviado_atrasado, 'numero', m.numero,
    'pontos_apurados', v_calc->'totais'->'pontos_apurados', 'pontos_finais', v_calc->'totais'->'pontos_finais',
    'uso_banco', v_calc->'totais'->'uso_banco', 'credito_banco', v_calc->'totais'->'credito_banco', 'descontos_art5', v_calc->'totais'->'descontos_art5',
    'saldo_banco', v_calc->'banco'->'saldo_final', 'pendencias', v_calc->'totais'->'pendencias', 'integral', v_calc->'totais'->'integral'));
end $$;

-- painel de etapas (chefia/Diretor/Secretário/quem gera/admin): em que etapa está cada mapa, atrasos, totais, banco e art. 5º
create or replace function public.dfp_prod_painel(p_mes text default null, p_departamento text default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_comp date; v_dept text; v_todos boolean; v_hoje date; v_linhas jsonb; v_cfg jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  v_hoje := app.hoje(v_me.tenant_id);
  v_comp := coalesce(app.prod_competencia(p_mes), app.prod_mes_mais(date_trunc('month', v_hoje)::date, -1));
  v_dept := coalesce(nullif(p_departamento, ''), v_me.fiscalizacao_tipo_key);
  v_todos := v_me.role = 'admin' or app.prod_acesso(v_me, 'GERAR_MAPAS', v_dept) is not null or v_me.id = app.prod_secretario(v_me.tenant_id, v_dept);
  if not v_todos and v_me.role <> 'coordenador' and not exists (select 1 from public.dfp_prod_designacoes d where d.servidor_id = v_me.id and not d.cancelada
                                                                   and d.substitui_servidor_id is not null) then
    raise exception 'DFP: painel da produtividade: chefia, Diretor, Secretário, quem gera os mapas ou administrador' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(app.prod_linha_painel(m, s, v_hoje, v_comp) order by s.nome), '[]'::jsonb) into v_linhas
    from public.dfp_servidores s
    left join public.dfp_prod_mapas m on m.servidor_id = s.id and m.competencia = v_comp
   where s.tenant_id = v_me.tenant_id and s.fiscalizacao_tipo_key = v_dept and (app.prod_participa(s) or m.id is not null)
     and (v_todos or v_me.id = any(app.prod_superiores(s.id)) or app.prod_pode_ver_por(v_me, s.id)) and s.id <> case when v_todos then '' else v_me.id end;
  v_cfg := app.prod_cfg(v_me.tenant_id, v_comp);
  return jsonb_build_object('competencia', to_char(v_comp, 'YYYY-MM'), 'departamento', v_dept,
    'prazo_envio', app.prod_mes_mais(v_comp, 1) + coalesce((v_cfg->>'prazo_envio_dia')::int, 5) - 1,
    'prazo_remessa', app.prod_mes_mais(v_comp, 1) + coalesce((v_cfg->>'prazo_envio_dia')::int, 5) - 1 + coalesce((v_cfg->>'prazo_remessa_dias')::int, 5),
    'resumo', coalesce((select jsonb_object_agg(x.e, x.n) from (select l->>'estado' as e, count(*) as n from jsonb_array_elements(v_linhas) l group by 1) x), '{}'::jsonb),
    'atrasados', (select count(*) from jsonb_array_elements(v_linhas) l where (l->>'atrasado')::boolean),
    'mapas', v_linhas);
end $$;

-- pendências do usuário: mapas a validar, itens a decidir, assinaturas, geração, trocas, realizado, validador a designar
create or replace function public.dfp_prod_pendencias() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_hoje date;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  v_hoje := app.hoje(v_me.tenant_id);
  return jsonb_build_object(
    'validar', coalesce((select jsonb_agg(jsonb_build_object('mapa_id', m.id, 'servidor', app.prod_nome(m.servidor_id), 'competencia', to_char(m.competencia, 'YYYY-MM'),
        'etapa', m.etapa_atual, 'papel', c.papel) order by m.competencia, m.servidor_id)
      from public.dfp_prod_mapas m cross join lateral app.prod_candidatos(m, v_hoje) c
     where m.tenant_id = v_me.tenant_id and m.cadeia_completa_em is null and m.estado in ('ENVIADO', 'CHEFIA_IMEDIATA', 'DIRETOR', 'SECRETARIO', 'AGUARDANDO_VALIDADOR')
       and c.servidor_id = v_me.id), '[]'::jsonb),
    'itens', coalesce((select jsonb_agg(app.prod_lancamento_json(l) || jsonb_build_object('servidor', app.prod_nome(l.servidor_id)) order by l.servidor_id, l.id)
      from public.dfp_prod_lancamentos l join public.dfp_prod_mapas m on m.servidor_id = l.servidor_id and m.competencia = l.competencia
     where l.tenant_id = v_me.tenant_id and l.servidor_id <> v_me.id and l.situacao in ('PENDENTE', 'CONFERIR')
       and (m.estado = 'RASCUNHO' or (m.estado in ('ENVIADO', 'AGUARDANDO_VALIDADOR') and m.etapa_atual = m.etapas[1]))
       and (v_me.id = any(app.prod_superiores(l.servidor_id) || coalesce(array[m.validador_designado_id], '{}'))
            or exists (select 1 from public.dfp_prod_designacoes d where d.servidor_id = v_me.id and not d.cancelada and d.substitui_servidor_id is not null))
       and exists (select 1 from app.prod_decisores(m, v_hoje) c where c.servidor_id = v_me.id)), '[]'::jsonb),
    'assinar', coalesce((select jsonb_agg(jsonb_build_object('mapa_id', m.id, 'numero', m.numero, 'competencia', to_char(m.competencia, 'YYYY-MM'),
        'papel', case when m.estado = 'AGUARDANDO_ASSINATURA_FISCAL' then 'FISCAL' else 'DIRETOR' end, 'servidor', app.prod_nome(m.servidor_id)))
      from public.dfp_prod_mapas m where m.tenant_id = v_me.tenant_id and ((m.estado = 'AGUARDANDO_ASSINATURA_FISCAL' and m.servidor_id = v_me.id)
        or (m.estado = 'AGUARDANDO_ASSINATURA_DIRETOR' and m.signatario_diretor_id = v_me.id))), '[]'::jsonb),
    'gerar', coalesce((select jsonb_agg(jsonb_build_object('mapa_id', m.id, 'servidor', app.prod_nome(m.servidor_id), 'competencia', to_char(m.competencia, 'YYYY-MM')))
      from public.dfp_prod_mapas m where m.tenant_id = v_me.tenant_id and m.cadeia_completa_em is not null and m.estado in ('CHEFIA_IMEDIATA', 'DIRETOR', 'SECRETARIO')
       and app.prod_acesso(v_me, 'GERAR_MAPAS', m.departamento) is not null), '[]'::jsonb),
    'designar_validador', case when v_me.role = 'admin' then coalesce((select jsonb_agg(jsonb_build_object('mapa_id', m.id, 'servidor', app.prod_nome(m.servidor_id),
        'competencia', to_char(m.competencia, 'YYYY-MM'), 'etapa', m.etapa_atual)) from public.dfp_prod_mapas m
       where m.tenant_id = v_me.tenant_id and m.estado = 'AGUARDANDO_VALIDADOR'), '[]'::jsonb) else '[]'::jsonb end,
    'trocas_responder', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'solicitante', app.prod_nome(x.solicitante_id), 'motivo', x.motivo))
      from public.dfp_escala_trocas x where x.colega_id = v_me.id and x.situacao = 'PEDIDA'), '[]'::jsonb),
    'trocas_aprovar', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'solicitante', app.prod_nome(x.solicitante_id), 'colega', app.prod_nome(x.colega_id),
        'escala', e.titulo, 'inicio', t.inicio)) from public.dfp_escala_trocas x join public.dfp_escala_alocacoes a on a.id = x.alocacao_id
        join public.dfp_escala_turnos t on t.id = a.turno_id join public.dfp_escalas e on e.id = t.escala_id
       where x.tenant_id = v_me.tenant_id and x.situacao = 'ACEITA' and v_me.id not in (x.solicitante_id, x.colega_id)
         and app.prod_acesso(v_me, case e.nivel when 'DEPARTAMENTO' then 'ESCALA_DEPARTAMENTO' else 'ESCALA_COORDENACAO' end, e.departamento, e.coordenacao) is not null), '[]'::jsonb),
    'realizado', coalesce((select jsonb_agg(jsonb_build_object('alocacao_id', a.id, 'servidor', app.prod_nome(a.servidor_id), 'escala', e.titulo, 'tipo', t.tipo,
        'inicio', t.inicio, 'fim', t.fim) order by t.inicio) from public.dfp_escala_alocacoes a join public.dfp_escala_turnos t on t.id = a.turno_id and t.cancelado_em is null
        join public.dfp_escalas e on e.id = t.escala_id and e.situacao = 'PUBLICADA'
       where a.tenant_id = v_me.tenant_id and a.removida_em is null and a.realizado = 'PENDENTE' and t.fim <= now() and a.servidor_id <> v_me.id
         and app.prod_acesso(v_me, case e.nivel when 'DEPARTAMENTO' then 'ESCALA_DEPARTAMENTO' else 'ESCALA_COORDENACAO' end, e.departamento, e.coordenacao) is not null), '[]'::jsonb));
end $$;

-- exportação para o departamento de pessoal (planilha: matrícula, pontos, banco, situação)
create or replace function public.dfp_prod_exportar_dp(p_mes text, p_departamento text default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_comp date := app.prod_competencia(p_mes); v_dept text;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  v_dept := coalesce(nullif(p_departamento, ''), v_me.fiscalizacao_tipo_key);
  if v_comp is null then raise exception 'DFP: mês inválido (AAAA-MM)' using errcode = '22023'; end if;
  if v_me.role <> 'admin' and app.prod_acesso(v_me, 'GERAR_MAPAS', v_dept) is null then
    raise exception 'DFP: exportação ao DP: Diretor, quem gera os mapas ou administrador' using errcode = '42501';
  end if;
  return jsonb_build_object('competencia', to_char(v_comp, 'YYYY-MM'), 'departamento', v_dept,
    'colunas', jsonb_build_array('matricula', 'nome', 'pontos', 'pontos_apurados', 'banco_saldo', 'banco_uso', 'banco_credito', 'descontos_art5', 'integral', 'situacao', 'numero_mapa', 'codigo_verificacao'),
    'linhas', coalesce((select jsonb_agg(jsonb_build_object('matricula', s.matricula, 'nome', s.nome, 'pontos', m.conteudo->'calculo'->'totais'->'pontos_finais',
        'pontos_apurados', m.conteudo->'calculo'->'totais'->'pontos_apurados', 'banco_saldo', m.conteudo->'calculo'->'banco'->'saldo_final',
        'banco_uso', m.conteudo->'calculo'->'banco'->'uso', 'banco_credito', m.conteudo->'calculo'->'banco'->'credito',
        'descontos_art5', m.conteudo->'calculo'->'totais'->'descontos_art5', 'integral', m.conteudo->'calculo'->'totais'->'integral',
        'situacao', m.estado, 'numero_mapa', m.numero, 'codigo_verificacao', m.codigo_verificacao) order by s.nome)
      from public.dfp_prod_mapas m join public.dfp_servidores s on s.id = m.servidor_id
     where m.tenant_id = v_me.tenant_id and m.competencia = v_comp and m.departamento = v_dept and m.estado in ('ASSINADO', 'ENVIADO_DP')), '[]'::jsonb),
    'pendentes', coalesce((select jsonb_agg(jsonb_build_object('nome', s.nome, 'matricula', s.matricula, 'estado', m.estado, 'etapa_atual', m.etapa_atual) order by s.nome)
      from public.dfp_prod_mapas m join public.dfp_servidores s on s.id = m.servidor_id
     where m.tenant_id = v_me.tenant_id and m.competencia = v_comp and m.departamento = v_dept and m.estado not in ('ASSINADO', 'ENVIADO_DP')), '[]'::jsonb));
end $$;

-- remessa ao DP (art. 2º, §2º): mapas ASSINADOS → ENVIADO_DP (Diretor ou autorizado), com a referência do envio
create or replace function public.dfp_prod_remeter_dp(p_mes text, p_referencia text, p_departamento text default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_comp date := app.prod_competencia(p_mes); v_dept text; m public.dfp_prod_mapas; n integer := 0;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  v_dept := coalesce(nullif(p_departamento, ''), v_me.fiscalizacao_tipo_key);
  if v_comp is null then raise exception 'DFP: mês inválido (AAAA-MM)' using errcode = '22023'; end if;
  if app.prod_acesso(v_me, 'GERAR_MAPAS', v_dept) is null then raise exception 'DFP: a remessa ao DP é do Diretor ou de quem gera os mapas' using errcode = '42501'; end if;
  if length(btrim(coalesce(p_referencia, ''))) < 3 then raise exception 'DFP: informe a referência da remessa (ofício, processo SEI...)' using errcode = '22023'; end if;
  for m in select * from public.dfp_prod_mapas x where x.tenant_id = v_me.tenant_id and x.competencia = v_comp and x.departamento = v_dept and x.estado = 'ASSINADO' for update loop
    update public.dfp_prod_mapas set estado = 'ENVIADO_DP', enviado_dp_em = now(), enviado_dp_por = v_me.id, enviado_dp_referencia = left(btrim(p_referencia), 200)
     where id = m.id returning * into m;
    perform app.prod_evento(m, 'ENVIADO_DP', null, v_me.id, null, null, jsonb_build_object('referencia', left(btrim(p_referencia), 200)));
    n := n + 1;
  end loop;
  perform app.auditar('PROD_REMESSA_DP', 'prod_mapa', to_char(v_comp, 'YYYY-MM'), jsonb_build_object('departamento', v_dept, 'mapas', n,
    'referencia', left(btrim(p_referencia), 200)), v_me.tenant_id);
  return jsonb_build_object('remetidos', n, 'pendentes', (select count(*) from public.dfp_prod_mapas x where x.tenant_id = v_me.tenant_id
    and x.competencia = v_comp and x.departamento = v_dept and x.estado not in ('ASSINADO', 'ENVIADO_DP')));
end $$;

-- SERVIÇO (pg_cron diário): rascunho do mês anterior para cada participante, lembretes do envio (dias 3 e 5), remessa vencendo
-- e lembrete da escala na véspera
create or replace function public.dfp_srv_prod_rotina(p_data date default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare t record; s public.dfp_servidores; v_hoje date; v_ant date; v_cfg jsonb; v_res jsonb := '{}'::jsonb; n_map integer; n_lem integer; n_rem integer; n_esc integer;
        m public.dfp_prod_mapas; a record;
begin
  for t in select d.id from public.dfp_tenants d where app.tem_modulo(d.id, 'escalas_ferias') and app.prod_inicio(d.id) is not null loop
    v_hoje := coalesce(p_data, app.hoje(t.id)); v_ant := app.prod_mes_mais(date_trunc('month', v_hoje)::date, -1);
    v_cfg := app.prod_cfg(t.id, v_ant); n_map := 0; n_lem := 0; n_rem := 0; n_esc := 0;
    if v_ant >= app.prod_inicio(t.id) then
      for s in select x.* from public.dfp_servidores x where x.tenant_id = t.id and x.ativo and not x.sandbox loop
        continue when not app.prod_participa(s);
        if not exists (select 1 from public.dfp_prod_mapas x where x.servidor_id = s.id and x.competencia = v_ant) then
          perform app.prod_mapa_garantir(s.id, v_ant); perform app.prod_apurar(s.id); n_map := n_map + 1;
        end if;
      end loop;
      if (v_cfg->'lembrete_envio_dias') @> to_jsonb(extract(day from v_hoje)::int) then
        for m in select * from public.dfp_prod_mapas x where x.tenant_id = t.id and x.competencia = v_ant and x.estado = 'RASCUNHO' loop
          if app.prod_notificar(t.id, m.servidor_id, 'MAPA_PRAZO', m.id::text, 'MAPA_PRAZO:' || m.id || ':' || v_hoje, format('Envie o mapa de %s', to_char(v_ant, 'MM/YYYY')),
               format('O prazo de envio à chefia imediata termina no dia %s.', coalesce((v_cfg->>'prazo_envio_dia')::int, 5))) then n_lem := n_lem + 1; end if;
        end loop;
      end if;
      if v_hoje >= app.prod_mes_mais(v_ant, 1) + coalesce((v_cfg->>'prazo_envio_dia')::int, 5) - 1 + coalesce((v_cfg->>'prazo_remessa_dias')::int, 5) - 1 then
        for m in select * from public.dfp_prod_mapas x where x.tenant_id = t.id and x.competencia = v_ant and x.estado not in ('RASCUNHO', 'ENVIADO_DP') loop
          n_rem := n_rem + app.prod_avisar(t.id, array(select y.id from public.dfp_servidores y where y.tenant_id = t.id and y.ativo and not y.sandbox
                                                        and app.prod_acesso(y, 'GERAR_MAPAS', m.departamento) is not null),
            'MAPA_REMESSA_PRAZO', m.id::text, 'MAPA_REMESSA_PRAZO:' || m.id || ':' || v_hoje, format('Remessa ao DP de %s vencendo', to_char(v_ant, 'MM/YYYY')),
            format('%s — %s', app.prod_nome(m.servidor_id), m.estado));
        end loop;
      end if;
    end if;
    for a in select al.id, al.servidor_id, tu.inicio, e.titulo from public.dfp_escala_alocacoes al join public.dfp_escala_turnos tu on tu.id = al.turno_id and tu.cancelado_em is null
               join public.dfp_escalas e on e.id = tu.escala_id and e.situacao = 'PUBLICADA'
              where al.tenant_id = t.id and al.removida_em is null and tu.dia_referencia = v_hoje + 1 loop
      if app.prod_notificar(t.id, a.servidor_id, 'ESCALA_LEMBRETE', a.id::text, 'ESCALA_LEMBRETE:' || a.id, 'Turno amanhã',
           format('%s — %s', a.titulo, to_char(a.inicio at time zone app.fuso(t.id), 'DD/MM HH24:MI'))) then n_esc := n_esc + 1; end if;
    end loop;
    v_res := v_res || jsonb_build_object(t.id, jsonb_build_object('rascunhos', n_map, 'lembretes_envio', n_lem, 'avisos_remessa', n_rem, 'lembretes_escala', n_esc));
  end loop;
  return v_res;
end $$;

-- ---------------------------------------------------------------------------------------------- 16. configuração (admin / Diretor)
create or replace function app.prod_validar_parametros(p jsonb) returns void
language plpgsql immutable set search_path = ''
as $$
declare k text; v jsonb;
begin
  if jsonb_typeof(p) <> 'object' then raise exception 'DFP: parâmetros devem ser um objeto' using errcode = '22023'; end if;
  for k, v in select * from jsonb_each(p) loop
    if not (app.prod_parametros_padrao() ? k) then raise exception 'DFP: parâmetro desconhecido: %', k using errcode = '22023'; end if;
    if (k = 'designacao_mes_parcial' and v #>> '{}' not in ('PROPORCIONAL', 'INTEGRAL'))
       or (k = 'tarefa_outro_orgao_dias' and v #>> '{}' not in ('UTEIS', 'CORRIDOS'))
       or (k = 'escala_parcial' and v #>> '{}' not in ('CONTA', 'NAO_CONTA', 'CONFERIR'))
       or (k = 'noturno_criterio' and v #>> '{}' not in ('MAIORIA', 'INTEGRAL', 'QUALQUER'))
       or (k = 'especial_criterio' and v #>> '{}' not in ('INICIO', 'QUALQUER_PARTE'))
       or (k in ('retorno_conta_item1', 'canal_conta_com_item1', 'desconta_decisao_parcial', 'integral_acumula_banco', 'ordem_por_designado',
                 'dirigida_exige_atividade', 'envio_antes_do_fim_do_mes') and jsonb_typeof(v) <> 'boolean')
       or (k in ('janela_offline_horas', 'tolerancia_relogio_minutos', 'turno_max_horas', 'declaracao_max_dias_atras', 'janela_ajuste_meses', 'art10_max_pontos')
           and (jsonb_typeof(v) <> 'number' or (v #>> '{}')::numeric < 0 or (v #>> '{}')::numeric > 100000 or (v #>> '{}')::numeric <> round((v #>> '{}')::numeric)))
       or (k = 'turno_max_horas' and (v #>> '{}')::numeric not between 1 and 48)
       or (k = 'competencia_inicial' and jsonb_typeof(v) <> 'null' and app.data_valida(v #>> '{}') is null)
       or (k = 'departamentos' and (jsonb_typeof(v) <> 'array' or exists (select 1 from jsonb_array_elements(v) x where jsonb_typeof(x) <> 'string')))
       or (k = 'lembrete_envio_dias' and (jsonb_typeof(v) <> 'array' or exists (select 1 from jsonb_array_elements(v) x where jsonb_typeof(x) <> 'number' or (x #>> '{}')::numeric not between 1 and 28)))
       or (k = 'orgao_proprio' and (jsonb_typeof(v) <> 'string' or length(v #>> '{}') not between 2 and 60)) then
      raise exception 'DFP: valor inválido para o parâmetro %', k using errcode = '22023';
    end if;
  end loop;
end $$;

-- configuração para as telas: tabela vigente, parâmetros efetivos, cadeia do usuário, departamentos e acessos
create or replace function public.dfp_prod_config(p_mes text default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_comp date; v_cfg jsonb; v_et text[];
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  v_comp := coalesce(app.prod_competencia(p_mes), date_trunc('month', app.hoje(v_me.tenant_id))::date);
  v_cfg := app.prod_cfg(v_me.tenant_id, v_comp);
  v_et := app.prod_etapas(v_me.id);
  return jsonb_build_object('competencia', to_char(v_comp, 'YYYY-MM'), 'configurada', v_cfg is not null,
    'inicio', to_char(app.prod_inicio(v_me.tenant_id), 'YYYY-MM'), 'participa', app.prod_participa(v_me),
    'tabela', case when v_cfg is not null then jsonb_build_object('id', v_cfg->'tabela_id', 'norma', v_cfg->'norma', 'vigencia_inicio', v_cfg->'vigencia_inicio',
      'cota', v_cfg->'cota', 'teto_banco', v_cfg->'teto_banco', 'prazo_envio_dia', v_cfg->'prazo_envio_dia', 'prazo_remessa_dias', v_cfg->'prazo_remessa_dias',
      'itens', (select jsonb_agg(jsonb_build_object('chave', i.chave, 'numero', i.numero, 'descricao', i.descricao, 'pontos', i.pontos, 'unidade', i.unidade,
          'forma', i.forma, 'regra_fonte', i.regra_fonte, 'fonte_param', i.fonte_param, 'regra', i.regra_texto, 'ativo', i.ativo) order by i.numero nulls last, i.ordem)
        from public.dfp_prod_itens i where i.tabela_id = (v_cfg->>'tabela_id')::bigint)) end,
    'parametros', case when v_cfg is not null then (select jsonb_object_agg(k, v_cfg->k) from jsonb_object_keys(app.prod_parametros_padrao()) k) end,
    'minha_cadeia', (select jsonb_agg(jsonb_build_object('etapa', e, 'titulares', (select jsonb_agg(app.prod_nome(x)) from unnest(app.prod_titulares(v_me.id, e)) x)))
                      from unnest(v_et) e),
    'departamentos', coalesce((select jsonb_agg(jsonb_build_object('departamento', f.tipo_key, 'nome', f.nome_exibicao,
        'diretor', app.prod_nome(app.prod_diretor(v_me.tenant_id, f.tipo_key)), 'secretario', app.prod_nome(app.prod_secretario(v_me.tenant_id, f.tipo_key))))
      from public.tenant_fiscalizacoes f join public.tenants t on t.id = f.tenant_id where t.slug = v_me.tenant_id and f.ativo), '[]'::jsonb),
    'acessos', jsonb_build_object('gerar_mapas', app.prod_acesso(v_me, 'GERAR_MAPAS', v_me.fiscalizacao_tipo_key),
      'escala_departamento', app.prod_acesso(v_me, 'ESCALA_DEPARTAMENTO', v_me.fiscalizacao_tipo_key),
      'escala_coordenacao', app.prod_acesso(v_me, 'ESCALA_COORDENACAO', v_me.fiscalizacao_tipo_key, v_me.coord),
      'admin', v_me.role = 'admin'));
end $$;

-- parâmetros [decidir]: mudam sem nova versão da tabela (valem para os meses abertos; o que já foi enviado vira ajuste)
create or replace function public.dfp_admin_prod_parametros(p_parametros jsonb, p_vigencia date default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); t public.dfp_prod_tabelas;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if v_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
  perform app.prod_validar_parametros(p_parametros);
  t := app.prod_tabela(v_me.tenant_id, coalesce(date_trunc('month', p_vigencia)::date, date_trunc('month', app.hoje(v_me.tenant_id))::date));
  if t.id is null then raise exception 'DFP: tabela de pontos não configurada' using errcode = '22023'; end if;
  update public.dfp_prod_tabelas set parametros = parametros || p_parametros where id = t.id;
  perform app.auditar('PROD_PARAMETROS_ALTERADOS', 'prod_tabela', t.id::text, jsonb_build_object('antes', t.parametros, 'alterados', p_parametros), v_me.tenant_id);
  return (select app.prod_parametros_padrao() || x.parametros from public.dfp_prod_tabelas x where x.id = t.id);
end $$;

-- nova versão da tabela (decreto novo, com vigência) ou ajuste de uma versão ainda não usada em mapa enviado.
-- p: {vigencia_inicio, norma, cota, teto_banco, prazo_envio_dia, prazo_remessa_dias, parametros, itens: [{chave, numero, descricao, pontos,
--     unidade, forma, regra_fonte, fonte_param, regra_texto, ativo}]} — sem "itens", copia os da versão anterior
create or replace function public.dfp_admin_prod_tabela_salvar(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_vig date := app.data_valida(p->>'vigencia_inicio'); v_id bigint; v_ant public.dfp_prod_tabelas; i jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if v_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
  if v_vig is null or length(btrim(coalesce(p->>'norma', ''))) < 3 then raise exception 'DFP: informe a vigência e a norma' using errcode = '22023'; end if;
  perform app.prod_validar_parametros(coalesce(p->'parametros', '{}'::jsonb));
  v_ant := app.prod_tabela(v_me.tenant_id, date_trunc('month', v_vig)::date);
  insert into public.dfp_prod_tabelas (tenant_id, vigencia_inicio, norma, cota, teto_banco, prazo_envio_dia, prazo_remessa_dias, parametros, observacao, criado_por)
  values (v_me.tenant_id, v_vig, left(btrim(p->>'norma'), 300), coalesce((p->>'cota')::int, v_ant.cota, 600), coalesce((p->>'teto_banco')::int, v_ant.teto_banco, 150),
          coalesce((p->>'prazo_envio_dia')::int, v_ant.prazo_envio_dia, 5), coalesce((p->>'prazo_remessa_dias')::int, v_ant.prazo_remessa_dias, 5),
          coalesce(v_ant.parametros, '{}'::jsonb) || coalesce(p->'parametros', '{}'::jsonb), nullif(left(coalesce(p->>'observacao', ''), 2000), ''), v_me.id)
  on conflict (tenant_id, vigencia_inicio) do update set norma = excluded.norma, cota = excluded.cota, teto_banco = excluded.teto_banco,
     prazo_envio_dia = excluded.prazo_envio_dia, prazo_remessa_dias = excluded.prazo_remessa_dias,
     parametros = public.dfp_prod_tabelas.parametros || coalesce(p->'parametros', '{}'::jsonb), observacao = excluded.observacao
  returning id into v_id;
  if p ? 'itens' then
    delete from public.dfp_prod_itens where tabela_id = v_id;
    for i in select * from jsonb_array_elements(p->'itens') loop
      insert into public.dfp_prod_itens (tabela_id, tenant_id, chave, numero, descricao, pontos, unidade, forma, regra_fonte, fonte_param, regra_texto, ordem, ativo)
      values (v_id, v_me.tenant_id, upper(i->>'chave'), (i->>'numero')::smallint, i->>'descricao', (i->>'pontos')::numeric, i->>'unidade', i->>'forma', i->>'regra_fonte',
              coalesce(i->'fonte_param', '{}'::jsonb), coalesce(i->>'regra_texto', ''), coalesce((i->>'ordem')::smallint, (i->>'numero')::smallint, 90),
              coalesce((i->>'ativo')::boolean, true));
    end loop;
  elsif v_ant.id is not null and v_ant.id <> v_id and not exists (select 1 from public.dfp_prod_itens x where x.tabela_id = v_id) then
    insert into public.dfp_prod_itens (tabela_id, tenant_id, chave, numero, descricao, pontos, unidade, forma, regra_fonte, fonte_param, regra_texto, ordem, ativo)
    select v_id, x.tenant_id, x.chave, x.numero, x.descricao, x.pontos, x.unidade, x.forma, x.regra_fonte, x.fonte_param, x.regra_texto, x.ordem, x.ativo
      from public.dfp_prod_itens x where x.tabela_id = v_ant.id;
  end if;
  perform app.auditar('PROD_TABELA_SALVA', 'prod_tabela', v_id::text, jsonb_build_object('vigencia_inicio', v_vig, 'norma', p->>'norma',
    'itens', (select count(*) from public.dfp_prod_itens x where x.tabela_id = v_id)), v_me.tenant_id);
  return jsonb_build_object('id', v_id, 'itens', (select count(*) from public.dfp_prod_itens x where x.tabela_id = v_id));
end $$;

-- calendário: feriados municipais e pontos facultativos (os feriados de settings.prazos.feriados e os nacionais também valem)
create or replace function public.dfp_admin_prod_calendario_salvar(p_data date, p_tipo text, p_descricao text, p_ato text default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_tipo text := upper(btrim(coalesce(p_tipo, '')));
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if v_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
  if p_data is null or v_tipo not in ('FERIADO', 'PONTO_FACULTATIVO') or length(btrim(coalesce(p_descricao, ''))) < 3 then
    raise exception 'DFP: informe a data, o tipo (FERIADO ou PONTO_FACULTATIVO) e a descrição' using errcode = '22023';
  end if;
  insert into public.dfp_prod_calendario (tenant_id, data, tipo, descricao, ato, criado_por)
  values (v_me.tenant_id, p_data, v_tipo, left(btrim(p_descricao), 200), nullif(left(btrim(coalesce(p_ato, '')), 200), ''), v_me.id)
  on conflict (tenant_id, data) do update set tipo = excluded.tipo, descricao = excluded.descricao, ato = excluded.ato, criado_por = excluded.criado_por, criado_em = now();
  perform app.auditar('PROD_CALENDARIO_SALVO', 'prod_calendario', p_data::text, jsonb_build_object('tipo', v_tipo, 'descricao', p_descricao, 'ato', p_ato), v_me.tenant_id);
  return jsonb_build_object('data', p_data, 'tipo', v_tipo);
end $$;

create or replace function public.dfp_admin_prod_calendario_remover(p_data date) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor();
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if v_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
  delete from public.dfp_prod_calendario where tenant_id = v_me.tenant_id and data = p_data;
  if not found then raise exception 'DFP: data não cadastrada' using errcode = '22023'; end if;
  perform app.auditar('PROD_CALENDARIO_REMOVIDO', 'prod_calendario', p_data::text, '{}'::jsonb, v_me.tenant_id);
  return jsonb_build_object('removido', p_data);
end $$;

create or replace function public.dfp_prod_calendario(p_ano integer default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_ano integer;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  v_ano := coalesce(p_ano, extract(year from app.hoje(v_me.tenant_id))::int);
  return jsonb_build_object('ano', v_ano, 'dias', coalesce((select jsonb_agg(jsonb_build_object('data', g.d::date, 'tipo', app.prod_dia_especial(v_me.tenant_id, g.d::date),
      'descricao', (select c.descricao from public.dfp_prod_calendario c where c.tenant_id = v_me.tenant_id and c.data = g.d::date),
      'origem', case when exists (select 1 from public.dfp_prod_calendario c where c.tenant_id = v_me.tenant_id and c.data = g.d::date) then 'CALENDARIO'
                     when app.feriado_nacional(g.d::date) then 'NACIONAL' else 'PRAZOS' end) order by g.d)
    from generate_series(make_date(v_ano, 1, 1)::timestamp, make_date(v_ano, 12, 31)::timestamp, interval '1 day') g(d)
   where app.prod_dia_especial(v_me.tenant_id, g.d::date) in ('FERIADO', 'PONTO_FACULTATIVO')), '[]'::jsonb));
end $$;

-- cadeia: Diretor e Secretário (opcional) por departamento
create or replace function public.dfp_admin_prod_departamento(p_departamento text, p_diretor_id text, p_secretario_id text default null, p_ato text default null)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); x text;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if v_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
  if not app.fiscalizacao_ativa(v_me.tenant_id, p_departamento) then raise exception 'DFP: departamento (fiscalização) inexistente ou inativo' using errcode = '22023'; end if;
  foreach x in array array_remove(array[p_diretor_id, p_secretario_id], null) loop
    if not exists (select 1 from public.dfp_servidores s where s.id = x and s.tenant_id = v_me.tenant_id and s.ativo and not s.sandbox) then
      raise exception 'DFP: servidor % não encontrado no município', x using errcode = '22023';
    end if;
  end loop;
  if p_diretor_id is not null and p_diretor_id = p_secretario_id then raise exception 'DFP: Diretor e Secretário devem ser pessoas diferentes' using errcode = '22023'; end if;
  insert into public.dfp_prod_departamentos (tenant_id, departamento, diretor_id, secretario_id, ato, atualizado_por)
  values (v_me.tenant_id, p_departamento, p_diretor_id, p_secretario_id, nullif(left(btrim(coalesce(p_ato, '')), 200), ''), v_me.id)
  on conflict (tenant_id, departamento) do update set diretor_id = excluded.diretor_id, secretario_id = excluded.secretario_id, ato = excluded.ato,
    atualizado_por = excluded.atualizado_por, atualizado_em = now();
  perform app.auditar('PROD_CADEIA_DEPARTAMENTO', 'departamento', p_departamento, jsonb_build_object('diretor', p_diretor_id, 'secretario', p_secretario_id, 'ato', p_ato), v_me.tenant_id);
  return jsonb_build_object('departamento', p_departamento, 'diretor', app.prod_diretor(v_me.tenant_id, p_departamento), 'secretario', app.prod_secretario(v_me.tenant_id, p_departamento));
end $$;

-- por servidor: chefia imediata (null = padrão: coordenador da coordenação) e participação (null = padrão)
create or replace function public.dfp_admin_prod_servidor(p_servidor_id text, p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); s public.dfp_servidores; v_ch text := nullif(btrim(coalesce(p->>'chefia_imediata_id', '')), '');
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if v_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
  select * into s from public.dfp_servidores x where x.id = p_servidor_id and x.tenant_id = v_me.tenant_id;
  if s.id is null then raise exception 'DFP: servidor não encontrado' using errcode = '22023'; end if;
  if v_ch is not null and (v_ch = s.id or not exists (select 1 from public.dfp_servidores x where x.id = v_ch and x.tenant_id = v_me.tenant_id and x.ativo and not x.sandbox)) then
    raise exception 'DFP: chefia imediata inválida' using errcode = '22023';
  end if;
  if p ? 'participa' and jsonb_typeof(p->'participa') not in ('boolean', 'null') then raise exception 'DFP: participa deve ser verdadeiro, falso ou nulo' using errcode = '22023'; end if;
  insert into public.dfp_prod_servidores (servidor_id, tenant_id, chefia_imediata_id, participa, motivo, atualizado_por)
  values (s.id, s.tenant_id, v_ch, case when jsonb_typeof(p->'participa') = 'boolean' then (p->>'participa')::boolean end, nullif(left(coalesce(p->>'motivo', ''), 500), ''), v_me.id)
  on conflict (servidor_id) do update set
    chefia_imediata_id = case when p ? 'chefia_imediata_id' then excluded.chefia_imediata_id else public.dfp_prod_servidores.chefia_imediata_id end,
    participa = case when p ? 'participa' then excluded.participa else public.dfp_prod_servidores.participa end,
    motivo = excluded.motivo, atualizado_por = excluded.atualizado_por, atualizado_em = now();
  perform app.auditar('PROD_CADEIA_SERVIDOR', 'servidor', s.id, p, v_me.tenant_id);
  return jsonb_build_object('servidor_id', s.id, 'chefes', to_jsonb(app.prod_chefes(s.id)), 'etapas', to_jsonb(app.prod_etapas(s.id)), 'participa', app.prod_participa(s));
end $$;

-- permissões concedíveis (admin e Diretor do departamento), com trilha: GERAR_MAPAS, ESCALA_COORDENACAO, ESCALA_DEPARTAMENTO
create or replace function public.dfp_prod_permissao_conceder(p_servidor_id text, p_permissao text, p_coordenacao text default null, p_ato text default null)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); s public.dfp_servidores; v_perm text := upper(btrim(coalesce(p_permissao, ''))); v_coord text; v_id uuid;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into s from public.dfp_servidores x where x.id = p_servidor_id and x.tenant_id = v_me.tenant_id and x.ativo and not x.sandbox;
  if s.id is null then raise exception 'DFP: servidor não encontrado' using errcode = '22023'; end if;
  if v_me.role <> 'admin' and v_me.id is distinct from app.prod_diretor(v_me.tenant_id, s.fiscalizacao_tipo_key) then
    raise exception 'DFP: acessos são concedidos pelo administrador ou pelo Diretor do departamento' using errcode = '42501';
  end if;
  if v_perm not in ('GERAR_MAPAS', 'ESCALA_COORDENACAO', 'ESCALA_DEPARTAMENTO') then raise exception 'DFP: permissão inválida' using errcode = '22023'; end if;
  v_coord := case when v_perm = 'ESCALA_COORDENACAO' then coalesce(nullif(btrim(p_coordenacao), ''), s.coord) end;
  if v_perm = 'ESCALA_COORDENACAO' and v_coord is distinct from s.coord then
    raise exception 'DFP: o cadastro da coordenação é concedido a servidor da própria coordenação' using errcode = '22023';
  end if;
  begin
    insert into public.dfp_prod_permissoes (tenant_id, servidor_id, permissao, departamento, coordenacao, ato, concedido_por)
    values (v_me.tenant_id, s.id, v_perm, s.fiscalizacao_tipo_key, v_coord, nullif(left(btrim(coalesce(p_ato, '')), 200), ''), v_me.id) returning id into v_id;
  exception when unique_violation then raise exception 'DFP: o servidor já tem esta permissão' using errcode = '23505';
  end;
  perform app.auditar('PROD_PERMISSAO_CONCEDIDA', 'servidor', s.id, jsonb_build_object('permissao', v_perm, 'departamento', s.fiscalizacao_tipo_key,
    'coordenacao', v_coord, 'ato', p_ato, 'permissao_id', v_id), v_me.tenant_id);
  return jsonb_build_object('id', v_id, 'permissao', v_perm, 'departamento', s.fiscalizacao_tipo_key, 'coordenacao', v_coord);
end $$;

create or replace function public.dfp_prod_permissao_revogar(p_id uuid, p_motivo text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_p public.dfp_prod_permissoes;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into v_p from public.dfp_prod_permissoes x where x.id = p_id and x.tenant_id = v_me.tenant_id for update;
  if v_p.id is null or v_p.revogado_em is not null then raise exception 'DFP: permissão não encontrada ou já revogada' using errcode = '22023'; end if;
  if v_me.role <> 'admin' and v_me.id is distinct from app.prod_diretor(v_me.tenant_id, v_p.departamento) then
    raise exception 'DFP: acessos são retirados pelo administrador ou pelo Diretor do departamento' using errcode = '42501';
  end if;
  if length(btrim(coalesce(p_motivo, ''))) < 5 then raise exception 'DFP: informe o motivo' using errcode = '22023'; end if;
  update public.dfp_prod_permissoes set revogado_por = v_me.id, revogado_em = now(), motivo_revogacao = left(btrim(p_motivo), 500) where id = v_p.id;
  perform app.auditar('PROD_PERMISSAO_REVOGADA', 'servidor', v_p.servidor_id, jsonb_build_object('permissao', v_p.permissao, 'permissao_id', v_p.id,
    'motivo', left(btrim(p_motivo), 500)), v_me.tenant_id);
  return jsonb_build_object('revogada', v_p.id);
end $$;

create or replace function public.dfp_prod_acessos(p_departamento text default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_dept text := coalesce(nullif(p_departamento, ''), v_me.fiscalizacao_tipo_key);
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if v_me.role <> 'admin' and v_me.id is distinct from app.prod_diretor(v_me.tenant_id, v_dept) then
    raise exception 'DFP: lista de acessos: administrador ou Diretor do departamento' using errcode = '42501';
  end if;
  return jsonb_build_object('departamento', v_dept, 'diretor', app.prod_nome(app.prod_diretor(v_me.tenant_id, v_dept)),
    'secretario', app.prod_nome(app.prod_secretario(v_me.tenant_id, v_dept)),
    'padrao_coordenadores', coalesce((select jsonb_agg(jsonb_build_object('servidor', s.nome, 'coordenacao', s.coord) order by s.coord) from public.dfp_servidores s
       where s.tenant_id = v_me.tenant_id and s.ativo and not s.sandbox and s.role = 'coordenador' and s.fiscalizacao_tipo_key = v_dept), '[]'::jsonb),
    'concessoes', coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', p.id, 'servidor_id', p.servidor_id, 'servidor', app.prod_nome(p.servidor_id),
        'permissao', p.permissao, 'coordenacao', p.coordenacao, 'ato', p.ato, 'concedido_por', app.prod_nome(p.concedido_por), 'concedido_em', p.concedido_em,
        'revogado_por', app.prod_nome(p.revogado_por), 'revogado_em', p.revogado_em, 'motivo_revogacao', p.motivo_revogacao)) order by p.concedido_em desc)
      from public.dfp_prod_permissoes p where p.tenant_id = v_me.tenant_id and p.departamento = v_dept), '[]'::jsonb));
end $$;

-- designações (itens 22–26, 29; art. 7º cargo em comissão; art. 8º Conselho): admin ou Diretor do departamento.
-- p: {id?, servidor_id, item, inicio, fim, ato, orgao, substitui_servidor_id, observacao}
create or replace function public.dfp_prod_designacao_salvar(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); s public.dfp_servidores; v_ini date := app.data_valida(p->>'inicio'); v_fim date := app.data_valida(p->>'fim');
        v_item public.dfp_prod_itens; v_cfg jsonb; v_orgao text := nullif(btrim(coalesce(p->>'orgao', '')), ''); v_sub text := nullif(btrim(coalesce(p->>'substitui_servidor_id', '')), '');
        v_id uuid := app.uuid_seguro(p->>'id');
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into s from public.dfp_servidores x where x.id = p->>'servidor_id' and x.tenant_id = v_me.tenant_id;
  if s.id is null then raise exception 'DFP: servidor não encontrado' using errcode = '22023'; end if;
  if v_me.role <> 'admin' and v_me.id is distinct from app.prod_diretor(v_me.tenant_id, s.fiscalizacao_tipo_key) then
    raise exception 'DFP: designações são registradas pelo administrador ou pelo Diretor do departamento' using errcode = '42501';
  end if;
  if v_ini is null or (v_fim is not null and v_fim < v_ini) then raise exception 'DFP: período inválido' using errcode = '22023'; end if;
  v_item := app.prod_item(v_me.tenant_id, date_trunc('month', v_ini)::date, upper(btrim(coalesce(p->>'item', ''))));
  if v_item.chave is null or v_item.regra_fonte <> 'DESIGNACAO' then raise exception 'DFP: item de designação inválido' using errcode = '22023'; end if;
  if length(btrim(coalesce(p->>'ato', ''))) < 3 then raise exception 'DFP: informe o ato da designação (portaria)' using errcode = '22023'; end if;
  v_cfg := app.prod_cfg(v_me.tenant_id, date_trunc('month', v_ini)::date);
  if v_item.fonte_param->>'orgao' = 'PROPRIO' then
    if v_orgao is not null and upper(v_orgao) <> upper(v_cfg->>'orgao_proprio') then
      raise exception 'DFP: o item % vale só dentro da % (tarefa em outro órgão: item da tarefa eventual)', v_item.numero, v_cfg->>'orgao_proprio' using errcode = '22023';
    end if;
    v_orgao := v_cfg->>'orgao_proprio';
  elsif v_item.fonte_param->>'orgao' = 'OUTRO' and (v_orgao is null or upper(v_orgao) = upper(v_cfg->>'orgao_proprio')) then
    raise exception 'DFP: informe o outro órgão da Administração (tarefa dentro da % usa o item da assessoria)', v_cfg->>'orgao_proprio' using errcode = '22023';
  end if;
  if coalesce(v_item.fonte_param->>'substituicao', 'false') = 'true' then
    if v_sub is null or v_sub = s.id or not exists (select 1 from public.dfp_servidores x where x.id = v_sub and x.tenant_id = v_me.tenant_id) then
      raise exception 'DFP: informe quem é substituído (substituição eventual de direção)' using errcode = '22023';
    end if;
  else v_sub := null;
  end if;
  if exists (select 1 from public.dfp_prod_designacoes d where d.servidor_id = s.id and d.item_chave = v_item.chave and not d.cancelada and d.id is distinct from v_id
               and daterange(d.inicio, d.fim, '[]') && daterange(v_ini, v_fim, '[]')) then
    raise exception 'DFP: já há designação deste item para o servidor no período' using errcode = '23505';
  end if;
  if v_id is null then
    insert into public.dfp_prod_designacoes (tenant_id, servidor_id, item_chave, inicio, fim, ato, orgao, substitui_servidor_id, observacao, criado_por)
    values (v_me.tenant_id, s.id, v_item.chave, v_ini, v_fim, left(btrim(p->>'ato'), 200), left(v_orgao, 120), v_sub, nullif(left(coalesce(p->>'observacao', ''), 1000), ''), v_me.id)
    returning id into v_id;
  else
    update public.dfp_prod_designacoes set item_chave = v_item.chave, inicio = v_ini, fim = v_fim, ato = left(btrim(p->>'ato'), 200), orgao = left(v_orgao, 120),
           substitui_servidor_id = v_sub, observacao = nullif(left(coalesce(p->>'observacao', ''), 1000), '')
     where id = v_id and tenant_id = v_me.tenant_id and servidor_id = s.id and not cancelada;
    if not found then raise exception 'DFP: designação não encontrada' using errcode = '22023'; end if;
  end if;
  perform app.auditar('PROD_DESIGNACAO_SALVA', 'prod_designacao', v_id::text, jsonb_build_object('servidor', s.id, 'item', v_item.chave, 'inicio', v_ini, 'fim', v_fim,
    'ato', p->>'ato', 'orgao', v_orgao, 'substitui', v_sub), v_me.tenant_id);
  if app.prod_participa(s) then perform app.prod_apurar(s.id); end if;
  return jsonb_build_object('id', v_id, 'item', v_item.chave, 'orgao', v_orgao);
end $$;

-- encerra (data final) ou cancela (p_fim null) uma designação
create or replace function public.dfp_prod_designacao_encerrar(p_id uuid, p_fim date, p_motivo text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); d public.dfp_prod_designacoes; s public.dfp_servidores;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  select * into d from public.dfp_prod_designacoes x where x.id = p_id and x.tenant_id = v_me.tenant_id and not x.cancelada for update;
  select * into s from public.dfp_servidores x where x.id = d.servidor_id;
  if d.id is null or (v_me.role <> 'admin' and v_me.id is distinct from app.prod_diretor(v_me.tenant_id, s.fiscalizacao_tipo_key)) then
    raise exception 'DFP: designação não encontrada' using errcode = '42501';
  end if;
  if length(btrim(coalesce(p_motivo, ''))) < 5 then raise exception 'DFP: informe o motivo' using errcode = '22023'; end if;
  if p_fim is not null and p_fim < d.inicio then raise exception 'DFP: data final antes do início' using errcode = '22023'; end if;
  update public.dfp_prod_designacoes set fim = coalesce(p_fim, fim), cancelada = p_fim is null, motivo = left(btrim(p_motivo), 500),
         encerrado_por = v_me.id, encerrado_em = now() where id = d.id;
  perform app.auditar(case when p_fim is null then 'PROD_DESIGNACAO_CANCELADA' else 'PROD_DESIGNACAO_ENCERRADA' end, 'prod_designacao', d.id::text,
    jsonb_build_object('fim', p_fim, 'motivo', left(btrim(p_motivo), 500)), v_me.tenant_id);
  if app.prod_participa(s) then perform app.prod_apurar(s.id); end if;
  return jsonb_build_object('id', d.id, 'fim', p_fim, 'cancelada', p_fim is null);
end $$;

create or replace function public.dfp_prod_designacoes(p_servidor_id text default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor();
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  return coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', d.id, 'servidor_id', d.servidor_id, 'servidor', app.prod_nome(d.servidor_id), 'item', d.item_chave,
      'inicio', d.inicio, 'fim', d.fim, 'ato', d.ato, 'orgao', d.orgao, 'substitui', app.prod_nome(d.substitui_servidor_id), 'cancelada', d.cancelada,
      'criado_por', app.prod_nome(d.criado_por), 'criado_em', d.criado_em, 'motivo', d.motivo)) order by d.inicio desc)
    from public.dfp_prod_designacoes d where d.tenant_id = v_me.tenant_id and (p_servidor_id is null or d.servidor_id = p_servidor_id)
     and app.prod_pode_ver_por(v_me, d.servidor_id)), '[]'::jsonb);
end $$;

-- banco: saldo inicial (transição do papel; só antes do 1º mapa gerado) e extrato
create or replace function public.dfp_admin_prod_banco_saldo_inicial(p_servidor_id text, p_saldo numeric, p_motivo text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); s public.dfp_servidores; v_ini date;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if v_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
  select * into s from public.dfp_servidores x where x.id = p_servidor_id and x.tenant_id = v_me.tenant_id;
  v_ini := app.prod_inicio(v_me.tenant_id);
  if s.id is null or v_ini is null then raise exception 'DFP: servidor não encontrado ou tabela não configurada' using errcode = '22023'; end if;
  if p_saldo is null or p_saldo < 0 or p_saldo > (app.prod_cfg(v_me.tenant_id, v_ini)->>'teto_banco')::numeric or p_saldo <> round(p_saldo) then
    raise exception 'DFP: saldo inválido (inteiro entre 0 e o teto do banco)' using errcode = '22023';
  end if;
  if length(btrim(coalesce(p_motivo, ''))) < 10 then raise exception 'DFP: informe a origem do saldo (mínimo 10 caracteres)' using errcode = '22023'; end if;
  if exists (select 1 from public.dfp_prod_banco b where b.servidor_id = s.id)
     or exists (select 1 from public.dfp_prod_mapas m where m.servidor_id = s.id and m.hash_conteudo is not null) then
    raise exception 'DFP: o saldo inicial só é lançado antes de qualquer movimento ou mapa gerado' using errcode = '22023';
  end if;
  insert into public.dfp_prod_banco (tenant_id, servidor_id, competencia, tipo, pontos, saldo_apos, motivo, registrado_por)
  values (s.tenant_id, s.id, app.prod_mes_mais(v_ini, -1), 'SALDO_INICIAL', p_saldo, p_saldo, left(btrim(p_motivo), 500), v_me.id);
  perform app.auditar('PROD_BANCO_SALDO_INICIAL', 'servidor', s.id, jsonb_build_object('saldo', p_saldo, 'motivo', left(btrim(p_motivo), 500)), v_me.tenant_id);
  return jsonb_build_object('servidor_id', s.id, 'saldo', p_saldo);
end $$;

create or replace function public.dfp_prod_banco(p_servidor_id text default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_s text := coalesce(p_servidor_id, v_me.id);
begin
  perform app.exigir_modulo(v_me.tenant_id, 'escalas_ferias', 'Escalas, Plantões, Férias e CI');
  if not app.prod_pode_ver_por(v_me, v_s) then raise exception 'DFP: servidor fora do seu alcance' using errcode = '42501'; end if;
  return jsonb_build_object('servidor_id', v_s, 'saldo', coalesce((select b.saldo_apos from public.dfp_prod_banco b where b.servidor_id = v_s order by b.competencia desc, b.id desc limit 1), 0),
    'movimentos', coalesce((select jsonb_agg(jsonb_build_object('competencia', to_char(b.competencia, 'YYYY-MM'), 'tipo', b.tipo, 'pontos', b.pontos,
        'saldo_apos', b.saldo_apos, 'motivo', b.motivo, 'mapa_id', b.mapa_id, 'em', b.criado_em) order by b.competencia, b.id)
      from public.dfp_prod_banco b where b.servidor_id = v_s), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------------------------------------- 17. RPC antiga corrigida (app atual)
-- mesma resposta; (1) retificação conta uma vez, no mês do original; (2) mês no fuso do município; (3) fiscal, coordenador e
-- diretor; (4) atividade externa validada só pela cadeia do servidor (chefia imediata ou nível seguinte), nunca por ele mesmo
create or replace function public.dfp_produtividade(p_mes text default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_pesos jsonb := app.pesos_produtividade(v_me.tenant_id);
  v_ini date; v_fim date; v_tz text := app.fuso(v_me.tenant_id); v_i timestamptz; v_f timestamptz;
begin
  v_ini := coalesce(case when p_mes ~ '^\d{4}-\d{2}$' then (p_mes || '-01')::date end, date_trunc('month', app.hoje(v_me.tenant_id))::date);
  v_fim := (v_ini + interval '1 month')::date;
  v_i := v_ini::timestamp at time zone v_tz; v_f := v_fim::timestamp at time zone v_tz;
  return jsonb_build_object('mes', to_char(v_ini, 'YYYY-MM'), 'pesos', v_pesos, 'servidores', coalesce((
    select jsonb_agg(x order by (x->>'pontos')::numeric desc) from (
      select jsonb_build_object('servidor_id', s.id, 'nome', s.nome, 'coord', s.coord,
        'atos', (select coalesce(jsonb_object_agg(q.tipo, q.n), '{}'::jsonb) from (
                   select f.tipo, count(*) n from public.dfp_documentos d cross join lateral app.prod_doc_final(d.id) f
                    where d.fiscal_id = s.id and d.tenant_id = s.tenant_id and d.retifica_documento_id is null and d.status_doc <> 'RASCUNHO'
                      and f.status_doc <> 'CANCELADO' and d.emitido_em >= v_i and d.emitido_em < v_f group by f.tipo) q),
        'fichas_validadas', (select count(*) from public.dfp_demandas m where m.fiscal_id = s.id and m.tenant_id = s.tenant_id
                                and m.validacao_status = 'Validada' and m.validacao_em >= v_i and m.validacao_em < v_f),
        'revistorias', (select count(*) from public.dfp_revistorias r where r.fiscal_id = s.id and r.status in ('CUMPRIDA', 'DESCUMPRIDA')
                           and r.atualizado_em >= v_i and r.atualizado_em < v_f),
        'atividades_externas', (select count(*) from public.dfp_atividades_externas a where a.servidor_id = s.id and a.status = 'VALIDADA'
                                   and a.data >= v_ini and a.data < v_fim),
        'pontos', (select coalesce(sum(coalesce((v_pesos->>f.tipo)::numeric, 0)), 0) from public.dfp_documentos d cross join lateral app.prod_doc_final(d.id) f
                    where d.fiscal_id = s.id and d.tenant_id = s.tenant_id and d.retifica_documento_id is null and d.status_doc <> 'RASCUNHO'
                      and f.status_doc <> 'CANCELADO' and d.emitido_em >= v_i and d.emitido_em < v_f)
                  + coalesce((v_pesos->>'FICHA_VALIDADA')::numeric, 0) * (select count(*) from public.dfp_demandas m where m.fiscal_id = s.id
                      and m.tenant_id = s.tenant_id and m.validacao_status = 'Validada' and m.validacao_em >= v_i and m.validacao_em < v_f)
                  + coalesce((v_pesos->>'REVISTORIA')::numeric, 0) * (select count(*) from public.dfp_revistorias r where r.fiscal_id = s.id
                      and r.status in ('CUMPRIDA', 'DESCUMPRIDA') and r.atualizado_em >= v_i and r.atualizado_em < v_f)
                  + coalesce((v_pesos->>'ATIVIDADE_EXTERNA')::numeric, 0) * (select count(*) from public.dfp_atividades_externas a
                      where a.servidor_id = s.id and a.status = 'VALIDADA' and a.data >= v_ini and a.data < v_fim)) x
        from public.dfp_servidores s
       where s.tenant_id = v_me.tenant_id and app.prod_participa_basico(s)
         and (v_me.role in ('coordenador', 'diretor', 'admin') or s.id = v_me.id)) y), '[]'::jsonb));
end $$;

create or replace function public.dfp_validar_atividade_externa(p_id uuid, p_aprovar boolean) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_a public.dfp_atividades_externas; v_hoje date;
begin
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: validação restrita à chefia' using errcode = '42501'; end if;
  select * into v_a from public.dfp_atividades_externas a where a.id = p_id and a.tenant_id = v_me.tenant_id and a.status = 'PENDENTE' and a.servidor_id <> v_me.id for update;
  if v_a.id is null then raise exception 'DFP: atividade não encontrada, já validada ou sua'; end if;
  v_hoje := app.hoje(v_me.tenant_id);
  if not (v_me.id = any(app.prod_superiores(v_a.servidor_id))
          or exists (select 1 from unnest(app.prod_superiores(v_a.servidor_id)) t where app.prod_ausente(t, v_hoje) and v_me.id = any(app.prod_substitutos(t, v_hoje))))
     or not app.prod_elegivel(v_me.id, v_a.servidor_id) then
    raise exception 'DFP: só a chefia imediata do servidor (ou o nível seguinte da cadeia) valida a atividade' using errcode = '42501';
  end if;
  update public.dfp_atividades_externas set status = case when p_aprovar then 'VALIDADA' else 'RECUSADA' end, validado_por = v_me.id, validado_em = now()
   where id = v_a.id;
  return jsonb_build_object('status', case when p_aprovar then 'VALIDADA' else 'RECUSADA' end);
end $$;

-- ---------------------------------------------------------------------------------------------- 18. RLS, privilégios e travas
do $$ begin
  perform app.politicas_modulo('dfp_prod_tabelas', 'escalas_ferias', 'true');
  perform app.politicas_modulo('dfp_prod_itens', 'escalas_ferias', 'true');
  perform app.politicas_modulo('dfp_prod_calendario', 'escalas_ferias', 'true');
  perform app.politicas_modulo('dfp_prod_departamentos', 'escalas_ferias', 'true');
  perform app.politicas_modulo('dfp_prod_servidores', 'escalas_ferias', 'true');
  perform app.politicas_modulo('dfp_prod_permissoes', 'escalas_ferias', '(select app.eh_chefia()) or servidor_id = (select app.servidor_id_atual())');
  perform app.politicas_modulo('dfp_prod_designacoes', 'escalas_ferias', '(select app.eh_chefia()) or servidor_id = (select app.servidor_id_atual())');
  perform app.politicas_modulo('dfp_prod_declaracoes', 'escalas_ferias', 'app.prod_pode_ver(servidor_id)');
  perform app.politicas_modulo('dfp_prod_mapas', 'escalas_ferias', 'app.prod_pode_ver(servidor_id)');
  perform app.politicas_modulo('dfp_prod_lancamentos', 'escalas_ferias', 'app.prod_pode_ver(servidor_id)');
  perform app.politicas_modulo('dfp_prod_banco', 'escalas_ferias', 'app.prod_pode_ver(servidor_id)');
  perform app.politicas_modulo('dfp_prod_mapa_eventos', 'escalas_ferias', 'exists (select 1 from public.dfp_prod_mapas m where m.id = mapa_id and app.prod_pode_ver(m.servidor_id))');
  perform app.politicas_modulo('dfp_prod_mapa_assinaturas', 'escalas_ferias', 'exists (select 1 from public.dfp_prod_mapas m where m.id = mapa_id and app.prod_pode_ver(m.servidor_id))');
  perform app.politicas_modulo('dfp_prod_auto_motivos', 'escalas_ferias', '(select app.eh_chefia()) or exists (select 1 from public.dfp_documentos d where d.id = documento_id and d.fiscal_id = (select app.servidor_id_atual()))');
  perform app.politicas_modulo('dfp_escalas', 'escalas_ferias', 'app.escala_pode_ver(id)');
  perform app.politicas_modulo('dfp_escala_turnos', 'escalas_ferias', 'app.escala_pode_ver(escala_id)');
  perform app.politicas_modulo('dfp_escala_alocacoes', 'escalas_ferias', 'exists (select 1 from public.dfp_escala_turnos t where t.id = turno_id and app.escala_pode_ver(t.escala_id))');
  perform app.politicas_modulo('dfp_escala_trocas', 'escalas_ferias', 'solicitante_id = (select app.servidor_id_atual()) or colega_id = (select app.servidor_id_atual()) or (select app.eh_chefia())');
  perform app.politicas_modulo('dfp_disponibilidade_dias', 'escalas_ferias', '(select app.eh_chefia()) or servidor_id = (select app.servidor_id_atual())');
end $$;

do $$
declare r record; q text; t text;
begin
  for r in select p.oid::regprocedure::text as f, n.nspname, p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where (n.nspname = 'app' and (p.proname like 'prod\_%' or p.proname like 'escala\_%' or p.proname in ('uuid_seguro', 'disponibilidade_historico')))
               or (n.nspname = 'public' and (p.proname like 'dfp\_prod\_%' or p.proname like 'dfp\_escala\_%' or p.proname like 'dfp\_srv\_prod\_%'
                                             or p.proname like 'dfp\_admin\_prod\_%'))
               or (n.nspname = 'public' and p.oid::regprocedure::text in ('dfp_cancelar_documento(text,text,text)', 'dfp_auto_revisar(text,text,numeric,text,text,text)'))
  loop
    execute format('revoke all on function %s from public, anon, authenticated', r.f);
    if r.nspname = 'public' and r.proname like 'dfp\_srv\_%' then
      execute format('grant execute on function %s to service_role', r.f);
    elsif r.nspname = 'public' then
      execute format('grant execute on function %s to authenticated, service_role', r.f);
    end if;
  end loop;
  -- usadas pelas políticas de leitura (RLS)
  grant execute on function app.prod_pode_ver(text) to authenticated, service_role;
  grant execute on function app.escala_pode_ver(uuid) to authenticated, service_role;
  foreach t in array array['dfp_prod_tabelas', 'dfp_prod_mapa_eventos', 'dfp_prod_mapa_assinaturas', 'dfp_prod_banco', 'dfp_prod_lancamentos'] loop
    q := pg_get_serial_sequence('public.' || t, 'id');
    if q is not null then execute format('revoke all on sequence %s from anon, authenticated', q); end if;
  end loop;
end $$;
-- as RPCs antigas redefinidas aqui mantêm os privilégios da Fase 3
revoke all on function public.dfp_produtividade(text) from public, anon;
grant execute on function public.dfp_produtividade(text) to authenticated, service_role;
revoke all on function public.dfp_validar_atividade_externa(uuid, boolean) from public, anon;
grant execute on function public.dfp_validar_atividade_externa(uuid, boolean) to authenticated, service_role;

select app.instalar_trava_sandbox();

notify pgrst, 'reload schema';
