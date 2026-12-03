-- =====================================================================
-- DFP Campo 2.14.0 — Migração B: COBRANÇA DO AUTO (jurídico + e-Cidade/DBSeller)
-- Depende de 20261213000100_integracao_base.sql (fila v2, pendências, catálogos, aplicadores). Idempotente (aplicar 2x seguidas
-- não muda nada); sem begin/commit. Termina com app.instalar_trava_sandbox().
--
--  1. Situação processual do auto (app.situacao_processual_auto / app.auto_processo): ciência, defesa (tempestividade e juízo
--     de conhecimento), decisões por instância, CIÊNCIA DA DECISÃO e prazo recursal, reexame necessário, termo de revelia,
--     impedimentos (suspensão judicial, óbito) e a CARÊNCIA de protocolo em trânsito (J1: 10 dias úteis). app.situacao_auto vira
--     invólucro compatível com a 2.13.1 (mesmo vocabulário: SUSPENSO, DECIDIDO_AGUARDANDO_CIENCIA, DEFINITIVO, LANCADO...).
--  2. Constituição definitiva gravada UMA vez por versão (dfp_auto_constituicao): REVELIA, SEM_RECURSO ou DECISAO_FINAL; valor
--     definitivo (decisão > revisão > originário confirmado), vencimento (J2: sem prazo mínimo inventado), data-base, exercício.
--  3. Valor numérico (dfp_auto_valor) e sujeito passivo estruturado (dfp_auto_sujeito) preenchidos na emissão; o que vem do
--     texto livre do auto exige confirmação da chefia (VALOR_A_CONFIRMAR).
--  4. Lançamento: automático pela rotina (lancamento_automatico + janela) ou pela chefia ("Lançar no tributário"); real SÓ com o
--     conector homologado e fora da simulação (E3) — antes disso só auto.simular (chave própria, nunca consome a do real).
--     Conectores do tributário da 2.13.1 (TRIBUTARIO / CADASTRO_BIC_REGIN que assina multa.*) continuam reconhecidos
--     (multa.definitiva v1); o critério de "lançado" (app.auto_lancado) considera o legado e a cobrança v2.
--  5. Máquina de estados da cobrança (AGUARDANDO → ENVIADO → LANCADO → PAGO/PARCELADO/COBRANCA_ADMINISTRATIVA/DIVIDA_ATIVA/
--     PROTESTADO/EXECUCAO_FISCAL/EXTINTO ↔ SUSPENSO_JUDICIAL) aplicada aos retornos do e-Cidade e ao registro manual; dívida
--     ativa só com inscrição (B-09), execução e protesto só com CDA (B-11); parcelamento rompido volta à situação anterior (E8).
--  6. Cancelamento, retificação, recurso procedente, decisão parcial e revisão (art. 65) depois da constituição (§3.6): descarta
--     o que não saiu, pede o cancelamento ao e-Cidade (tipo 1, texto curto saneado — E12) ou abre pendência para a Procuradoria;
--     redução = cancelamento + nova versão.
--  7. De-para por infração (dfp_ecidade_mapa_infracao), cache do contribuinte (dfp_ecidade_contribuinte), regra de CGM/origem
--     (E4/J3: padrão CGM; domicílio do ato nunca cria CGM), parâmetros jurídicos (tenants.settings.cobranca) e o aplicador dos
--     retornos do e-Cidade (app.integracao_aplicar_ecidade) com os ganchos da migração A (regerar, descartar, resolver, validar).
--  8. Painel do contencioso v3 (A8: "PRESCRITO" só com lei municipal de prescrição intercorrente; sem lei, alerta de razoável
--     duração) e retenção LGPD vinculada à cobrança (L-09: suspensa até PAGO/EXTINTO, depois 5 anos).
--  9. Com a migração do SEI (C) instalada, e só então: andamento dos fatos da cobrança por app.sei_enfileirar e a verificação de
--     petição em curso (app.sei_peticao_pendente) segura a constituição (J1). Sem a C, nada muda.
-- Auditorias novas sempre com entidade_id = documento.id (B16); COBRANCA_ATUALIZADA mantém o número do documento (2.13).
-- =====================================================================

-- ---------------------------------------------------------------------------------------------- 1. catálogos (acréscimos)
insert into public.dfp_integracao_eventos (evento, sentido, sistema, descricao, status_origem, escrita, regeravel) values
  ('ecidade.vinculo_manual_solicitado', 'SAIDA', 'ECIDADE', 'Vincula ao auto o débito lançado à mão pela guia de implantação e lê a situação.', null, false, false),
  ('ecidade.vinculo_manual_rejeitado', 'ENTRADA', 'ECIDADE', 'O e-Cidade não aceitou vincular o débito informado à mão.', 'REJEITADO', false, false),
  ('ecidade.situacao_rejeitada', 'ENTRADA', 'ECIDADE', 'O e-Cidade não encontrou o débito pedido (Atualizar situação).', 'REJEITADO', false, false),
  ('ecidade.contribuinte_rejeitado', 'ENTRADA', 'ECIDADE', 'A verificação do contribuinte foi recusada (limite ou configuração).', 'REJEITADO', false, false),
  ('ecidade.reconciliacao_rejeitada', 'ENTRADA', 'ECIDADE', 'A reconciliação diária foi recusada pelo e-Cidade.', 'REJEITADO', false, false)
on conflict (evento) do nothing;

insert into public.dfp_integracao_pendencia_tipos (tipo, sistema, titulo, orientacao, acoes) values
  ('CANCELAR_NO_TRIBUTARIO', null, 'Cancelar o débito no sistema tributário', 'O auto foi anulado ou reduzido depois do envio e o sistema tributário não recebe o cancelamento pelo DFP: cancele lá e registre a situação na cobrança do auto.', array['MARCAR_RESOLVIDA']),
  ('AUTO_NAO_CONSTITUIVEL', null, 'Auto definitivo, mas a constituição está impedida', 'Veja o motivo (assinatura não validada, óbito, suspensão judicial, decisão parcial sem valor) e resolva antes do lançamento.', array['MARCAR_RESOLVIDA']),
  ('CGM_NAO_ENCONTRADO', 'ECIDADE', 'Contribuinte sem cadastro (CGM) no e-Cidade', 'O DFP não cria CGM sozinho: peça à Fazenda o cadastro (ou informe o número do CGM) e reenvie.', array['INFORMAR_NUMCGM', 'REENVIAR', 'MARCAR_RESOLVIDA', 'DESCARTAR']),
  ('CGM_DIVERGENTE', 'ECIDADE', 'CGM informado não confere com o CPF/CNPJ do autuado', 'Confira o número do CGM com a Fazenda (o autuado é quem consta no auto) e informe de novo.', array['INFORMAR_NUMCGM', 'REENVIAR', 'MARCAR_RESOLVIDA', 'DESCARTAR']),
  ('MAPA_INCOMPATIVEL', 'ECIDADE', 'De-para aponta procedência inválida no e-Cidade', 'O diagnóstico mostrou procedência (procdiver) fora do autorizado, tributária, de cobrança, vencida ou com receita compartilhada: corrija o de-para com a Fazenda.', array['MARCAR_RESOLVIDA'])
on conflict (tipo) do nothing;

insert into public.dfp_integracao_codigos (codigo, sistema, descricao, pendencia_tipo, definitivo, prefixo) values
  ('LANCAMENTO_REAL_DESABILITADO', 'ECIDADE', 'O DBA ainda não habilitou lançamentos reais no banco do e-Cidade (só simulação).', 'CONFIG_INVALIDA', false, false),
  ('DATA_LANCAMENTO_DIVERGENTE', 'ECIDADE', 'Data do lançamento à frente da data local do município (relógio ou fuso).', 'CONFIG_INVALIDA', false, false),
  ('VERSAO_ANTERIOR_ATIVA', 'ECIDADE', 'Há débito ativo de outra versão do auto: cancele-o antes de lançar a nova.', 'LANCAMENTO_REJEITADO', true, false),
  ('CONFIG_AUSENTE', 'ECIDADE', 'O pacote dfp_integracao ainda não foi configurado pelo DBA.', 'CONFIG_INVALIDA', false, false),
  ('ERRO_ECIDADE', 'ECIDADE', 'Uma regra ou gatilho do e-Cidade recusou a operação.', 'LANCAMENTO_REJEITADO', true, false),
  ('PRIVILEGIO_INSUFICIENTE', 'ECIDADE', 'O papel dono do pacote não tem um privilégio exigido pelo e-Cidade.', 'CONFIG_INVALIDA', false, false),
  ('CGM_NAO_ENCONTRADO', 'ECIDADE', 'Contribuinte sem CGM e criação automática desligada.', 'CGM_NAO_ENCONTRADO', true, false),
  ('CGM_DIVERGENTE', 'ECIDADE', 'O CGM informado não corresponde ao CPF/CNPJ do autuado.', 'CGM_DIVERGENTE', true, false),
  ('LIMITE_CONSULTAS', 'ECIDADE', 'Limite de consultas por hora do e-Cidade atingido.', null, false, false),
  ('ASSINATURA_NAO_VALIDA', null, 'O auto não tem assinatura validada (ICP-Brasil, gov.br ou SEI).', 'AUTO_NAO_CONSTITUIVEL', true, false),
  ('DECISAO_PARCIAL_SEM_VALOR', null, 'Decisão parcialmente procedente sem o valor resultante.', 'VALOR_A_CONFIRMAR', true, false),
  ('IMPEDIMENTO_REGISTRADO', null, 'Suspensão judicial ou óbito registrado impede a constituição.', 'AUTO_NAO_CONSTITUIVEL', true, false),
  ('NOME_LONGO', 'ECIDADE', 'Nome do autuado com mais de 100 caracteres (z01_nomecomple).', 'DADOS_INCOMPLETOS', true, false),
  ('ECIDADE_INDISPONIVEL', 'ECIDADE', 'O agente do município não conseguiu falar com o banco do e-Cidade durante a janela de novas tentativas (24 h): rede, senha, pg_hba ou limite de 3 conexões do papel dfp_agente. Corrija e use Reenviar.', null, false, false)
on conflict (codigo) do nothing;

-- ---------------------------------------------------------------------------------------------- 2. utilitários
-- parâmetros jurídicos efetivos do município (juridico.md §13 + DECISOES D2.6): padrões seguros fundidos com tenants.settings.cobranca
create or replace function app.cfg_cobranca(p_tenant text) returns jsonb
language sql stable security definer set search_path = ''
as $$
  with pad as (select jsonb_build_object(
      'fundamento', jsonb_build_object('lei_posturas', '', 'artigo_defesa', '', 'artigo_recurso', '', 'artigo_pagamento', '',
        'lei_processo_administrativo', '', 'lei_encargos', '', 'lei_prescricao_intercorrente', '', 'lei_valor_minimo_inscricao', '',
        'ato_orgao_inscricao', '', 'ato_autoriza_rotina_inscricao', '', 'parecer_procuradoria', ''),
      'prazos', jsonb_build_object('recurso_dias', 10, 'recurso_uteis', false, 'instancias', 2, 'recurso_oficio', false,
        'recurso_oficio_valor_minimo', null, 'termo_revelia', false, 'pagamento_modo', 'A', 'pagamento_dias', 30,
        'pagamento_minimo_dias', null,               -- J2: sem padrão (só com a resposta da Procuradoria, P-03)
        'carencia_protocolo_dias_uteis', 10,          -- J1: defesa postada/protocolada no prazo e ainda não registrada
        'tempestividade_pela_postagem', false, 'decadencia_punitiva_anos', 5, 'alerta_parado_dias', 365,
        'prescricao_intercorrente_dias', null),       -- A8: só com lei municipal (Tema 1.294/STJ)
      'autoridades', jsonb_build_object('instancia_1', jsonb_build_array('coordenador', 'diretor', 'admin'),
                                        'instancia_2', jsonb_build_array('diretor', 'admin')),
      'valores_minimos', jsonb_build_object('inscricao', null, 'protesto', null, 'ajuizamento', null),
      'data_base_valor', 'CONSTITUICAO', 'notificar_pagamento', false,
      'lgpd', jsonb_build_object('compartilhamento_registrado', false, 'aviso_privacidade_versao', 'PRIVACIDADE_V1',
                                 'outbox_retencao_dias', 30)) as j),
  cfg as (select coalesce((select case when jsonb_typeof(t.settings->'cobranca') = 'object' then t.settings->'cobranca' end
                             from public.tenants t where t.slug = p_tenant), '{}'::jsonb) as c,
                 (select t.settings->>'prescricao_intercorrente_dias' from public.tenants t where t.slug = p_tenant) as legado)
  select (pad.j || (cfg.c - 'fundamento' - 'prazos' - 'autoridades' - 'valores_minimos' - 'lgpd'))
      || jsonb_build_object(
           'fundamento', (pad.j->'fundamento') || coalesce(case when jsonb_typeof(cfg.c->'fundamento') = 'object' then cfg.c->'fundamento' end, '{}'::jsonb)
                         || jsonb_build_object('lei_encargos', coalesce(nullif(btrim(cfg.c->'fundamento'->>'lei_encargos'), ''),
                                                                        nullif(btrim(cfg.c->'fundamento'->>'lei_encargos_nao_tributarios'), ''), '')),
           'prazos', (pad.j->'prazos') || coalesce(case when jsonb_typeof(cfg.c->'prazos') = 'object' then cfg.c->'prazos' end, '{}'::jsonb)
                     || case when coalesce(cfg.c->'prazos'->>'prescricao_intercorrente_dias', '') = '' and coalesce(cfg.legado, '') ~ '^[0-9]{2,4}$'
                             then jsonb_build_object('prescricao_intercorrente_dias', cfg.legado::integer) else '{}'::jsonb end,
           'autoridades', (pad.j->'autoridades') || coalesce(case when jsonb_typeof(cfg.c->'autoridades') = 'object' then cfg.c->'autoridades' end, '{}'::jsonb),
           'valores_minimos', (pad.j->'valores_minimos') || coalesce(case when jsonb_typeof(cfg.c->'valores_minimos') = 'object' then cfg.c->'valores_minimos' end, '{}'::jsonb),
           'lgpd', (pad.j->'lgpd') || coalesce(case when jsonb_typeof(cfg.c->'lgpd') = 'object' then cfg.c->'lgpd' end, '{}'::jsonb))
    from pad, cfg
$$;

-- n-ésimo dia útil depois de p_data (feriados nacionais e do município); n = 0 devolve a própria data
create or replace function app.dias_uteis_apos(p_tenant text, p_data date, p_n integer) returns date
language plpgsql stable security definer set search_path = ''
as $$
declare v date := p_data; k integer := 0;
begin
  if p_data is null then return null; end if;
  while k < greatest(coalesce(p_n, 0), 0) loop
    v := v + 1;
    if app.dia_util(p_tenant, v) then k := k + 1; end if;
  end loop;
  return v;
end $$;

-- texto que vai ao e-Cidade (LATIN1, SQL interpolado no PHP com standard_conforming_strings=off — CRITICA E7/A-02):
-- pontuação tipográfica vira ASCII; o que não existe no Latin-1 (emoji etc.) e caracteres de controle saem
create or replace function app.ecidade_latin1(p text) returns text
language sql immutable set search_path = ''
as $$ select btrim(regexp_replace(regexp_replace(
           translate(coalesce(p, ''), '‐‑‒–—―‘’‚‛“”„‟′″…•', '------''''''''""""''".*'),
           '[^ -~ -ÿ]', ' ', 'g'), '[[:space:]]+', ' ', 'g')) $$;

-- texto livre (observação, histórico, motivo): LISTA FECHADA — letras Latin-1, dígitos, espaço e . , ; : / ( ) # º ª ° · _ -
create or replace function app.ecidade_texto(p text, p_max integer default null) returns text
language sql immutable set search_path = ''
as $$ select rtrim(left(btrim(regexp_replace(regexp_replace(app.ecidade_latin1(p),
           '[^A-Za-z0-9ÀÁÂÃÄÅÆÇÈÉÊËÌÍÎÏÐÑÒÓÔÕÖØÙÚÛÜÝÞßàáâãäåæçèéêëìíîïðñòóôõöøùúûüýþÿ .,;:/()#ºª°·_-]', ' ', 'g'),
           '[[:space:]]+', ' ', 'g')), coalesce(p_max, 100000))) $$;

-- nome/endereço: a mesma lista + "&" e o apóstrofo entre letras (D'ÁVILA); barra invertida e aspas nunca
create or replace function app.ecidade_nome(p text, p_max integer default null) returns text
language sql immutable set search_path = ''
as $$ select rtrim(left(btrim(regexp_replace(regexp_replace(regexp_replace(app.ecidade_latin1(p),
           '[^A-Za-z0-9ÀÁÂÃÄÅÆÇÈÉÊËÌÍÎÏÐÑÒÓÔÕÖØÙÚÛÜÝÞßàáâãäåæçèéêëìíîïðñòóôõöøùúûüýþÿ .,;:/()#ºª°·&''-]', ' ', 'g'),
           '(?<![A-Za-zÀ-ÖØ-öø-ÿ])''|''(?![A-Za-zÀ-ÖØ-öø-ÿ])', ' ', 'g'), '[[:space:]]+', ' ', 'g')), coalesce(p_max, 100000))) $$;

-- ---------------------------------------------------------------------------------------------- 3. esquema
-- 3.1 contencioso: tempestividade, conhecimento, valor resultante, ciência da decisão, prazo recursal, reexame (juridico A3/A4,
--     C-07, C-08, G-02, B-02, B-03, B-04)
alter table public.dfp_contencioso
  add column if not exists tempestiva boolean,
  add column if not exists conhecida boolean,                       -- null = aguardando juízo de conhecimento (B-02)
  add column if not exists protocolado_em_origem date,              -- J1: data da postagem/protocolo na origem (se a lei adotar)
  add column if not exists valor_resultante numeric(14,2),
  add column if not exists autoridade_papel text,
  add column if not exists documento_sei_decisao text,
  add column if not exists ciencia_decisao_em date,
  add column if not exists ciencia_decisao_meio text,
  add column if not exists prazo_recurso_vencimento date,
  add column if not exists reexame_pendente boolean not null default false,
  add column if not exists reexame_decidido_em timestamptz,
  add column if not exists reexame_resultado text,
  add column if not exists decisao_final boolean not null default false,   -- última instância (reexame que reforma)
  add column if not exists agravamento_cientificado_em date,
  add column if not exists agravamento_referencia text,
  add column if not exists conhecimento_texto text,
  add column if not exists conhecimento_em timestamptz,
  add column if not exists conhecimento_por text;
alter table public.dfp_contencioso drop constraint if exists dfp_contencioso_status_check;
alter table public.dfp_contencioso drop constraint if exists dfp_contencioso_status_ck;
alter table public.dfp_contencioso add constraint dfp_contencioso_status_ck
  check (status in ('EM_ANALISE', 'PROCEDENTE', 'IMPROCEDENTE', 'PARCIAL', 'NAO_CONHECIDO'));
alter table public.dfp_contencioso drop constraint if exists dfp_contencioso_v3_ck;
alter table public.dfp_contencioso add constraint dfp_contencioso_v3_ck check (
  (valor_resultante is null or valor_resultante >= 0)
  and (ciencia_decisao_meio is null or ciencia_decisao_meio in ('PESSOAL', 'AR', 'EDITAL', 'ELETRONICO', 'COMPARECIMENTO', 'DOMICILIO_ELETRONICO'))
  and (reexame_resultado is null or reexame_resultado in ('CONFIRMADA', 'REFORMADA'))
  and (documento_sei_decisao is null or length(documento_sei_decisao) <= 80)
  and (agravamento_referencia is null or length(agravamento_referencia) <= 300)
  and (conhecimento_texto is null or length(conhecimento_texto) <= 4000)) not valid;

-- 3.2 valor numérico do auto (C-05): EMISSAO (payload.multa_valor numérico), EXTRAIDO_TEXTO (exige confirmação), CONFIRMADO_CHEFIA
create table if not exists public.dfp_auto_valor (
  documento_id text primary key references public.dfp_documentos(id),
  tenant_id text not null references public.dfp_tenants(id),
  valor_originario numeric(14,2) not null check (valor_originario > 0 and valor_originario < 1000000000),
  memoria jsonb not null default '{}'::jsonb check (jsonb_typeof(memoria) = 'object' and octet_length(memoria::text) <= 8192),
  origem text not null check (origem in ('EMISSAO', 'EXTRAIDO_TEXTO', 'CONFIRMADO_CHEFIA')),
  confirmado_por text, confirmado_em timestamptz,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);

-- 3.3 sujeito passivo estruturado (C-01, C-02): domicílio com município IBGE e a ORIGEM do endereço (J3)
create table if not exists public.dfp_auto_sujeito (
  documento_id text primary key references public.dfp_documentos(id),
  tenant_id text not null references public.dfp_tenants(id),
  natureza text not null check (natureza in ('PF', 'PJ')),
  nome text not null check (length(nome) between 3 and 150),
  cpf_cnpj text not null check (cpf_cnpj ~ '^[0-9A-Z]{11,14}$'),
  inscricao_municipal text check (inscricao_municipal is null or length(inscricao_municipal) <= 30),
  matricula_imovel text check (matricula_imovel is null or length(matricula_imovel) <= 30),
  domicilio jsonb not null check (jsonb_typeof(domicilio) = 'object' and octet_length(domicilio::text) <= 4096),
  origem text not null check (origem in ('EMISSAO', 'CHEFIA', 'BRASILAPI', 'ECIDADE')),
  confirmado_por text,
  atualizado_em timestamptz not null default now()
);

-- 3.4 constituição definitiva (C-09): gravação única por versão; só o hash do payload e a anulação são gravados depois
create table if not exists public.dfp_auto_constituicao (
  documento_id text not null references public.dfp_documentos(id),
  versao smallint not null default 1 check (versao between 1 and 999),
  tenant_id text not null references public.dfp_tenants(id),
  data_constituicao date not null,
  fundamento text not null check (fundamento in ('REVELIA', 'SEM_RECURSO', 'DECISAO_FINAL')),
  valor_definitivo numeric(14,2) not null check (valor_definitivo > 0),
  vencimento_pagamento date not null,
  data_base_valor date not null,
  exercicio integer not null check (exercicio between 1990 and 2200),
  payload_sha256 text check (payload_sha256 is null or payload_sha256 ~ '^[0-9a-f]{64}$'),
  substitui_versao smallint,
  detalhe jsonb not null default '{}'::jsonb check (jsonb_typeof(detalhe) = 'object'),
  criado_em timestamptz not null default now(),
  criado_por text not null,
  anulada_em timestamptz,
  anulada_motivo text check (anulada_motivo is null or length(anulada_motivo) between 3 and 500),
  anulada_por text,
  primary key (documento_id, versao)
);
create unique index if not exists dfp_auto_constituicao_vigente_uq on public.dfp_auto_constituicao (documento_id) where anulada_em is null;
create index if not exists dfp_auto_constituicao_tenant_idx on public.dfp_auto_constituicao (tenant_id, data_constituicao);

create or replace function app.auto_constituicao_imutavel() returns trigger
language plpgsql security definer set search_path = ''
as $$ begin
  if tg_op = 'DELETE' then raise exception 'DFP: a constituição definitiva é gravação única (não se apaga)' using errcode = '42501'; end if;
  if (new.documento_id, new.versao, new.tenant_id, new.data_constituicao, new.fundamento, new.valor_definitivo, new.vencimento_pagamento,
      new.data_base_valor, new.exercicio, new.substitui_versao, new.detalhe, new.criado_em, new.criado_por)
     is distinct from (old.documento_id, old.versao, old.tenant_id, old.data_constituicao, old.fundamento, old.valor_definitivo, old.vencimento_pagamento,
      old.data_base_valor, old.exercicio, old.substitui_versao, old.detalhe, old.criado_em, old.criado_por) then
    raise exception 'DFP: a constituição definitiva é gravação única (anule e constitua nova versão)' using errcode = '42501';
  end if;
  if old.anulada_em is not null and (new.anulada_em, new.anulada_motivo, new.anulada_por) is distinct from (old.anulada_em, old.anulada_motivo, old.anulada_por) then
    raise exception 'DFP: constituição já anulada' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists dfp_auto_constituicao_imutavel on public.dfp_auto_constituicao;
create trigger dfp_auto_constituicao_imutavel before update or delete on public.dfp_auto_constituicao
  for each row execute function app.auto_constituicao_imutavel();

-- 3.5 termo de revelia (quando a lei exige: cobranca.prazos.termo_revelia), impedimentos (B-05) e revisões (art. 65)
create table if not exists public.dfp_auto_revelia (
  documento_id text primary key references public.dfp_documentos(id),
  tenant_id text not null references public.dfp_tenants(id),
  data date not null,
  referencia text not null check (length(referencia) between 3 and 300),
  registrado_por text not null,
  registrado_em timestamptz not null default now()
);
create table if not exists public.dfp_auto_impedimentos (
  id bigint generated always as identity primary key,
  documento_id text not null references public.dfp_documentos(id),
  tenant_id text not null references public.dfp_tenants(id),
  tipo text not null check (tipo in ('SUSPENSAO_JUDICIAL', 'OBITO')),
  referencia text not null check (length(referencia) between 3 and 300),
  desde date not null,
  encerrado_em date,
  encerramento text check (encerramento is null or length(encerramento) <= 500),
  registrado_por text not null,
  registrado_em timestamptz not null default now()
);
create index if not exists dfp_auto_impedimentos_doc_idx on public.dfp_auto_impedimentos (documento_id) where encerrado_em is null;
create table if not exists public.dfp_auto_revisoes (
  id bigint generated always as identity primary key,
  documento_id text not null references public.dfp_documentos(id),
  tenant_id text not null references public.dfp_tenants(id),
  acao text not null check (acao in ('ANULAR', 'REDUZIR')),
  valor_anterior numeric(14,2),
  valor_novo numeric(14,2) check (valor_novo is null or valor_novo > 0),
  texto text not null check (length(texto) between 10 and 4000),
  documento_sei text check (documento_sei is null or length(documento_sei) <= 80),
  revisado_por text not null,
  revisado_em timestamptz not null default now()
);
create index if not exists dfp_auto_revisoes_doc_idx on public.dfp_auto_revisoes (documento_id, revisado_em);

-- 3.6 de-para por infração (§4.2)
create table if not exists public.dfp_ecidade_mapa_infracao (
  id bigint generated always as identity primary key,
  tenant_id text not null references public.dfp_tenants(id),
  conector_id text not null references public.dfp_conectores(id),
  chave_infracao text not null check (chave_infracao = '*' or chave_infracao ~ '^[A-Za-z0-9_.:-]{1,80}$'),
  descricao text check (descricao is null or length(descricao) <= 200),
  modo_lancamento text check (modo_lancamento in ('DIVERSOS', 'AUTO_FISCAL_LEGADO')),
  procdiver integer check (procdiver is null or procdiver > 0),
  fiscalproc bigint check (fiscalproc is null or fiscalproc > 0),
  receita_esperada integer, tipo_debito_esperado integer, historico_esperado integer, proced_divida_esperada integer,
  vigencia_inicio date not null default '2000-01-01',
  vigencia_fim date,
  ativo boolean not null default true,
  atualizado_por text,
  atualizado_em timestamptz not null default now(),
  unique (conector_id, chave_infracao, vigencia_inicio),
  check (procdiver is not null or fiscalproc is not null),
  check (vigencia_fim is null or vigencia_fim >= vigencia_inicio)
);

-- 3.7 cache do contribuinte no e-Cidade (cgm.md §11)
create table if not exists public.dfp_ecidade_contribuinte (
  tenant_id text not null references public.dfp_tenants(id),
  documento text not null check (documento ~ '^[0-9A-Z]{11,14}$'),
  numcgm integer check (numcgm is null or numcgm > 0),
  situacao text not null default 'PENDENTE' check (situacao in ('PENDENTE', 'VINCULADO', 'NAO_ENCONTRADO', 'CRIADO', 'AMBIGUO',
                                                              'INCOMPLETO', 'ERRO', 'SEM_SUPORTE')),
  origem text not null default 'ECIDADE' check (origem in ('ECIDADE', 'CHEFIA')),
  candidatos jsonb not null default '[]'::jsonb check (jsonb_typeof(candidatos) = 'array'),
  inscricoes_ativas jsonb not null default '[]'::jsonb check (jsonb_typeof(inscricoes_ativas) = 'array'),
  verificado_em timestamptz,
  atualizado_por text,
  primary key (tenant_id, documento)
);

-- 3.8 cobrança do auto: máquina de estados completa (amplia 20261212000300_controle_documentos.sql)
alter table public.dfp_auto_cobranca drop constraint if exists dfp_auto_cobranca_situacao_check;
alter table public.dfp_auto_cobranca drop constraint if exists dfp_auto_cobranca_situacao_ck;
alter table public.dfp_auto_cobranca add constraint dfp_auto_cobranca_situacao_ck check (situacao in ('AGUARDANDO', 'ENVIADO', 'LANCADO',
  'COBRANCA_ADMINISTRATIVA', 'PARCELADO', 'DIVIDA_ATIVA', 'PROTESTADO', 'EXECUCAO_FISCAL', 'SUSPENSO_JUDICIAL', 'PAGO', 'EXTINTO'));
alter table public.dfp_auto_cobranca
  add column if not exists versao_constituicao smallint,
  add column if not exists conector_id text,
  add column if not exists numpre integer,
  add column if not exists vencimento date,
  add column if not exists valor_lancado numeric(14,2),
  add column if not exists valor_atualizado numeric(14,2),
  add column if not exists valor_atualizado_em date,
  add column if not exists divida jsonb,
  add column if not exists data_cda date,
  add column if not exists execucao jsonb,
  add column if not exists parcelamento jsonb,
  add column if not exists pagamento jsonb,
  add column if not exists cobranca_adm jsonb,
  add column if not exists protesto jsonb,
  add column if not exists bloqueado boolean not null default false,
  add column if not exists extinto_motivo text,
  add column if not exists situacao_anterior text,
  add column if not exists suspensao_origem text,
  add column if not exists versao_externa bigint not null default 0,
  add column if not exists origem_atualizacao text not null default 'MANUAL',
  add column if not exists simulacao jsonb,
  add column if not exists cancelamento jsonb,
  add column if not exists ultimo_erro text;
alter table public.dfp_auto_cobranca drop constraint if exists dfp_auto_cobranca_v3_ck;
alter table public.dfp_auto_cobranca add constraint dfp_auto_cobranca_v3_ck check (
  (extinto_motivo is null or extinto_motivo in ('PAGAMENTO', 'CANCELADO', 'PRESCRICAO', 'REMISSAO', 'DECISAO_JUDICIAL', 'ANULACAO_ADMINISTRATIVA'))
  and origem_atualizacao in ('MANUAL', 'INTEGRACAO')
  and (suspensao_origem is null or suspensao_origem in ('MANUAL', 'INTEGRACAO'))
  and (situacao_anterior is null or situacao_anterior in ('LANCADO', 'COBRANCA_ADMINISTRATIVA', 'PARCELADO', 'DIVIDA_ATIVA', 'PROTESTADO', 'EXECUCAO_FISCAL'))
  and (valor_lancado is null or valor_lancado >= 0) and (valor_atualizado is null or valor_atualizado >= 0)
  and versao_externa >= 0 and (ultimo_erro is null or length(ultimo_erro) <= 1000)) not valid;
create index if not exists dfp_auto_cobranca_situacao_idx on public.dfp_auto_cobranca (tenant_id, situacao);

-- ---------------------------------------------------------------------------------------------- 4. situação processual
-- Detalhe da situação processual do auto (§3.1; juridico §2, §12.4 G-03/B-05). Estados:
--   RASCUNHO | CANCELADO | ANULADO | AGUARDANDO_CIENCIA | CIENCIA_A_RENOVAR | EM_PRAZO_DE_DEFESA | CARENCIA_PROTOCOLO (J1)
--   | SUSPENSO | PENDENTE_CONHECIMENTO (B-02) | DECIDIDO_1A | DECIDIDO_2A (aguardam a ciência da decisão) | EM_PRAZO_DE_RECURSO
--   | AGUARDANDO_REEXAME (B-03) | AGUARDANDO_TERMO_REVELIA | DEFINITIVO (com fundamento REVELIA | SEM_RECURSO | DECISAO_FINAL)
-- bloqueios[]: o que impede GRAVAR a constituição mesmo DEFINITIVO (B-05): assinatura não validada, suspensão judicial, óbito,
-- decisão parcial sem valor, petição no SEI a conferir.
create or replace function app.auto_processo(p_doc public.dfp_documentos, p_hoje date, p_prazo_defesa integer default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_cfg jsonb; c1 public.dfp_contencioso; c2 public.dfp_contencioso; r public.dfp_contencioso; v_dec public.dfp_contencioso;
        v_sit text; v_fund text; v_data date; v_prazo date; v_car date; v_carencia integer; v_inst integer; v_def integer;
        v_bloq text[] := '{}'; v_final boolean; v_rev public.dfp_auto_revelia; v_ret jsonb; v_pet boolean;
begin
  if p_doc.id is null then return null; end if;
  if p_doc.status_doc = 'RASCUNHO' then return jsonb_build_object('situacao', 'RASCUNHO', 'bloqueios', '[]'::jsonb); end if;
  if p_doc.status_doc in ('CANCELADO', 'RETIFICADO') then return jsonb_build_object('situacao', 'CANCELADO', 'bloqueios', '[]'::jsonb); end if;
  if exists (select 1 from public.dfp_auto_revisoes x where x.documento_id = p_doc.id and x.acao = 'ANULAR') then
    return jsonb_build_object('situacao', 'ANULADO', 'fundamento', 'REVISAO_ART65', 'bloqueios', '[]'::jsonb);
  end if;
  v_cfg := app.cfg_cobranca(p_doc.tenant_id);
  v_carencia := app.cfg_int(v_cfg->'prazos', 'carencia_protocolo_dias_uteis', 10, 0, 30);
  v_inst := app.cfg_int(v_cfg->'prazos', 'instancias', 2, 1, 2);
  select * into c1 from public.dfp_contencioso c where c.documento_id = p_doc.id and c.instancia = 1;
  select * into c2 from public.dfp_contencioso c where c.documento_id = p_doc.id and c.instancia = 2;
  -- B-05: impedimentos para GRAVAR a constituição
  if not (p_doc.assinatura_status = 'VALIDA' or (p_doc.assinatura_status = 'VALIDA_SEM_CADEIA' and app.demonstracao(p_doc.tenant_id))) then
    v_bloq := v_bloq || 'ASSINATURA_NAO_VALIDA'::text;
  end if;
  if exists (select 1 from public.dfp_auto_impedimentos i where i.documento_id = p_doc.id and i.encerrado_em is null and i.tipo = 'SUSPENSAO_JUDICIAL') then
    v_bloq := v_bloq || 'SUSPENSAO_JUDICIAL'::text;
  end if;
  if exists (select 1 from public.dfp_auto_impedimentos i where i.documento_id = p_doc.id and i.encerrado_em is null and i.tipo = 'OBITO') then
    v_bloq := v_bloq || 'OBITO'::text;
  end if;
  -- J1: petição no SEI a conferir (pendência aberta) ou, com a migração do SEI, a verificação de petição ainda em curso
  if exists (select 1 from public.dfp_integracao_pendencias p where p.documento_id = p_doc.id and p.tenant_id = p_doc.tenant_id
                and p.tipo = 'VERIFICAR_PETICAO' and p.status = 'ABERTA') then
    v_bloq := v_bloq || 'VERIFICAR_PETICAO'::text;
  elsif to_regprocedure('app.sei_peticao_pendente(public.dfp_documentos)') is not null then
    execute 'select app.sei_peticao_pendente($1)' into v_pet using p_doc;
    if v_pet then v_bloq := v_bloq || 'VERIFICAR_PETICAO'::text; end if;
  end if;
  -- contencioso em análise (defesa ou recurso): suspenso; intempestivo sem juízo de conhecimento = PENDENTE_CONHECIMENTO
  if c2.id is not null and c2.status = 'EM_ANALISE' then r := c2; elsif c1.id is not null and c1.status = 'EM_ANALISE' then r := c1; end if;
  if r.id is not null then
    v_sit := case when r.conhecida is null and r.tempestiva is false then 'PENDENTE_CONHECIMENTO' else 'SUSPENSO' end;
    return jsonb_build_object('situacao', v_sit, 'contencioso_id', r.id, 'instancia', r.instancia, 'bloqueios', to_jsonb(v_bloq),
      'prazo_defesa_vencimento', p_doc.prazo_vencimento);
  end if;
  -- decisão de mérito vigente (recurso não conhecido não substitui a decisão de 1ª instância)
  if c2.id is not null and c2.status in ('PROCEDENTE', 'IMPROCEDENTE', 'PARCIAL') then v_dec := c2;
  elsif c1.id is not null and c1.status in ('PROCEDENTE', 'IMPROCEDENTE', 'PARCIAL') then v_dec := c1; end if;
  if v_dec.id is not null then
    v_ret := jsonb_build_object('contencioso_id', v_dec.id, 'instancia', v_dec.instancia, 'decisao', v_dec.status,
               'ciencia_decisao_em', v_dec.ciencia_decisao_em, 'prazo_recurso_vencimento', v_dec.prazo_recurso_vencimento,
               'prazo_defesa_vencimento', p_doc.prazo_vencimento);
    if v_dec.reexame_pendente then
      return v_ret || jsonb_build_object('situacao', 'AGUARDANDO_REEXAME', 'bloqueios', to_jsonb(v_bloq));
    end if;
    if v_dec.status = 'PROCEDENTE' then return v_ret || jsonb_build_object('situacao', 'ANULADO', 'bloqueios', '[]'::jsonb); end if;
    if v_dec.status = 'PARCIAL' and v_dec.valor_resultante is null then v_bloq := v_bloq || 'DECISAO_PARCIAL_SEM_VALOR'::text; end if;
    v_final := v_dec.instancia >= v_inst or v_dec.decisao_final;
    if v_dec.ciencia_decisao_em is null then
      return v_ret || jsonb_build_object('situacao', case v_dec.instancia when 1 then 'DECIDIDO_1A' else 'DECIDIDO_2A' end, 'bloqueios', to_jsonb(v_bloq));
    end if;
    if v_final then
      return v_ret || jsonb_build_object('situacao', 'DEFINITIVO', 'fundamento', 'DECISAO_FINAL', 'data_constituicao', v_dec.ciencia_decisao_em,
                                         'bloqueios', to_jsonb(v_bloq));
    end if;
    v_prazo := v_dec.prazo_recurso_vencimento;
    if v_prazo is null then   -- ciência registrada antes da 2.14 sem o prazo: calcula pelo motor de prazos
      v_prazo := app.vencimento(p_doc.tenant_id, app.prazo_inicio(p_doc.tenant_id, v_dec.ciencia_decisao_em) - 1,
                                app.cfg_int(v_cfg->'prazos', 'recurso_dias', 10, 1, 90));
    end if;
    v_ret := v_ret || jsonb_build_object('prazo_recurso_vencimento', v_prazo);
    if p_hoje <= v_prazo then return v_ret || jsonb_build_object('situacao', 'EM_PRAZO_DE_RECURSO', 'bloqueios', to_jsonb(v_bloq)); end if;
    v_car := app.dias_uteis_apos(p_doc.tenant_id, v_prazo, v_carencia);
    if c2.id is null and p_hoje <= v_car then
      return v_ret || jsonb_build_object('situacao', 'CARENCIA_PROTOCOLO', 'carencia_ate', v_car, 'bloqueios', to_jsonb(v_bloq));
    end if;
    return v_ret || jsonb_build_object('situacao', 'DEFINITIVO', 'fundamento', 'SEM_RECURSO', 'data_constituicao', v_prazo + 1,
                                       'carencia_ate', v_car, 'bloqueios', to_jsonb(v_bloq));
  end if;
  -- sem decisão de mérito (defesa não conhecida = como se não houvesse defesa): ciência e prazo de defesa
  if p_doc.ciencia_em is null then return jsonb_build_object('situacao', 'AGUARDANDO_CIENCIA', 'bloqueios', to_jsonb(v_bloq)); end if;
  if p_doc.entrega_situacao <> 'CIENTE' then return jsonb_build_object('situacao', 'CIENCIA_A_RENOVAR', 'bloqueios', to_jsonb(v_bloq)); end if;
  v_def := coalesce(p_prazo_defesa, case when (app.regra_do_documento(p_doc)->>'defesa_dias') ~ '^[0-9]{1,3}$' then (app.regra_do_documento(p_doc)->>'defesa_dias')::integer end,
                    case when (select t.canais->>'prazo_defesa_intimacao' from public.dfp_tenants t where t.id = p_doc.tenant_id) ~ '^[0-9]{1,3}$'
                         then (select (t.canais->>'prazo_defesa_intimacao')::integer from public.dfp_tenants t where t.id = p_doc.tenant_id) end, 30);
  v_prazo := coalesce(p_doc.prazo_vencimento,
                      app.vencimento(p_doc.tenant_id, coalesce(p_doc.prazo_inicio, app.prazo_inicio(p_doc.tenant_id, p_doc.ciencia_em)) - 1, v_def));
  v_ret := jsonb_build_object('prazo_defesa_vencimento', v_prazo, 'ciencia_em', p_doc.ciencia_em,
                              'contencioso_id', c1.id, 'defesa', case when c1.id is not null then c1.status end);
  if p_hoje <= v_prazo then return v_ret || jsonb_build_object('situacao', 'EM_PRAZO_DE_DEFESA', 'bloqueios', to_jsonb(v_bloq)); end if;
  v_car := app.dias_uteis_apos(p_doc.tenant_id, v_prazo, v_carencia);
  if c1.id is null and p_hoje <= v_car then
    return v_ret || jsonb_build_object('situacao', 'CARENCIA_PROTOCOLO', 'carencia_ate', v_car, 'bloqueios', to_jsonb(v_bloq));
  end if;
  v_data := v_prazo + 1;
  if coalesce(app.integracao_bool(v_cfg->'prazos'->'termo_revelia', 'termo_revelia'), false) then
    select * into v_rev from public.dfp_auto_revelia x where x.documento_id = p_doc.id;
    if v_rev.documento_id is null then
      return v_ret || jsonb_build_object('situacao', 'AGUARDANDO_TERMO_REVELIA', 'carencia_ate', v_car, 'bloqueios', to_jsonb(v_bloq));
    end if;
    v_data := greatest(v_data, v_rev.data);
  end if;
  return v_ret || jsonb_build_object('situacao', 'DEFINITIVO', 'fundamento', 'REVELIA', 'data_constituicao', v_data, 'carencia_ate', v_car,
                                     'bloqueios', to_jsonb(v_bloq));
end $$;

create or replace function app.situacao_processual_auto(p_doc public.dfp_documentos, p_hoje date) returns text
language sql stable security definer set search_path = ''
as $$ select app.auto_processo(p_doc, p_hoje, null)->>'situacao' $$;

-- "lançado" (critério único, 2.13.1 + 2.14): lançamento legado que chegou a um conector do tributário e não foi retirado
-- (MULTA_LANCADA com conectores <> 0, sem MULTA_LANCAMENTO_RETIRADO posterior) OU cobrança enviada/registrada no tributário.
-- Usado pela situação do auto, pela renovação da ciência e pelo relatório da chefia.
create or replace function app.auto_lancado(p_documento_id text, p_tenant text) returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (
  select 1 from public.dfp_auditoria a
   where a.tenant_id = p_tenant and a.entidade_tipo = 'documento' and a.entidade_id = p_documento_id
     and a.acao = 'MULTA_LANCADA' and coalesce(nullif(a.detalhes->>'conectores', ''), '1') <> '0'
     and not exists (select 1 from public.dfp_auditoria r
                      where r.tenant_id = p_tenant and r.entidade_tipo = 'documento' and r.entidade_id = p_documento_id
                        and r.acao = 'MULTA_LANCAMENTO_RETIRADO' and r.id > a.id))
  or exists (
  select 1 from public.dfp_auto_cobranca b
   where b.documento_id = p_documento_id and b.tenant_id = p_tenant
     and (b.situacao in ('ENVIADO', 'LANCADO', 'COBRANCA_ADMINISTRATIVA', 'PARCELADO', 'DIVIDA_ATIVA', 'PROTESTADO', 'EXECUCAO_FISCAL',
                         'SUSPENSO_JUDICIAL', 'PAGO')
          or (b.situacao = 'EXTINTO' and (b.numpre is not null or b.valor_lancado is not null
                                          or exists (select 1 from public.dfp_integracao_vinculos v
                                                      where v.documento_id = p_documento_id and v.tenant_id = p_tenant and v.sistema = 'ECIDADE'))))) $$;

-- situação do auto (painel, lançamento, app da 2.13.1): a cobrança quando já saiu de AGUARDANDO (B3/A2: não lê só a auditoria);
-- o lançamento legado; senão a situação processual no vocabulário da 2.13.1 (estados novos com nome próprio)
create or replace function app.situacao_auto(p_doc public.dfp_documentos, p_hoje date, p_prazo_defesa int) returns text
language plpgsql stable security definer set search_path = ''
as $$
declare v_cob text; v_sit text;
begin
  if p_doc.id is null then return null; end if;
  select b.situacao into v_cob from public.dfp_auto_cobranca b where b.documento_id = p_doc.id and b.tenant_id = p_doc.tenant_id;
  if v_cob is not null and v_cob <> 'AGUARDANDO' then return v_cob; end if;
  if app.auto_lancado(p_doc.id, p_doc.tenant_id) then return 'LANCADO'; end if;
  v_sit := app.auto_processo(p_doc, p_hoje, p_prazo_defesa)->>'situacao';
  return case v_sit when 'PENDENTE_CONHECIMENTO' then 'SUSPENSO'
                    when 'DECIDIDO_1A' then 'DECIDIDO_AGUARDANDO_CIENCIA'
                    when 'DECIDIDO_2A' then 'DECIDIDO_AGUARDANDO_CIENCIA'
                    when 'CARENCIA_PROTOCOLO' then 'DEFINITIVO'   -- prazo vencido; o lançamento espera a carência (J1)
                    else v_sit end;
end $$;

-- ---------------------------------------------------------------------------------------------- 5. valor e sujeito do auto
-- valor originário: número da emissão (payload.multa_valor) > texto da multa (1º valor em reais) > código da tabela de valores
create or replace function app.auto_valor_garantir(p_doc public.dfp_documentos) returns public.dfp_auto_valor
language plpgsql security definer set search_path = ''
as $$
declare v public.dfp_auto_valor; v_num numeric; v_orig text; v_mem jsonb := '{}'::jsonb; v_cod text; v_tab record;
begin
  select * into v from public.dfp_auto_valor x where x.documento_id = p_doc.id;
  if v.documento_id is not null or p_doc.id is null or p_doc.tipo <> 'AUTO DE INFRAÇÃO' then return v; end if;
  if jsonb_typeof(p_doc.payload->'multa_valor') = 'number' then v_num := (p_doc.payload->>'multa_valor')::numeric;
  elsif coalesce(p_doc.payload->>'multa_valor', '') ~ '^[0-9]{1,9}([.][0-9]{1,2})?$' then v_num := (p_doc.payload->>'multa_valor')::numeric;
  end if;
  if v_num > 0 and v_num = round(v_num, 2) and v_num < 1000000000 then
    v_orig := 'EMISSAO';
    if jsonb_typeof(p_doc.payload->'multa_memoria') = 'object' and octet_length((p_doc.payload->'multa_memoria')::text) <= 4096 then
      v_mem := p_doc.payload->'multa_memoria';
    end if;
  else
    v_num := app.valor_multa(p_doc.payload->>'multa');
    if v_num > 0 and v_num < 1000000000 then
      v_orig := 'EXTRAIDO_TEXTO'; v_mem := jsonb_build_object('fonte', 'texto', 'texto', left(p_doc.payload->>'multa', 300));
    else
      v_cod := upper(btrim(coalesce(p_doc.payload->>'multa', '')));
      if v_cod ~ '^[A-Z]{1,4}[0-9]{0,4}$' then
        select x.valor, x.codigo, x.vigencia_inicio, x.norma into v_tab from public.dfp_tabela_valores x
         where x.tenant_id = p_doc.tenant_id and upper(x.codigo) = v_cod
           and x.vigencia_inicio <= coalesce(p_doc.data_fato, (p_doc.emitido_em at time zone app.fuso(p_doc.tenant_id))::date)
           and (x.vigencia_fim is null or x.vigencia_fim >= coalesce(p_doc.data_fato, (p_doc.emitido_em at time zone app.fuso(p_doc.tenant_id))::date))
         order by x.vigencia_inicio desc limit 1;
        if v_tab.valor > 0 then
          v_num := round(v_tab.valor::numeric, 2); v_orig := 'EXTRAIDO_TEXTO';
          v_mem := jsonb_build_object('fonte', 'tabela_valores', 'codigo', v_tab.codigo, 'vigencia_inicio', v_tab.vigencia_inicio, 'norma', v_tab.norma);
        end if;
      end if;
    end if;
  end if;
  if v_orig is null then return v; end if;
  insert into public.dfp_auto_valor (documento_id, tenant_id, valor_originario, memoria, origem)
  values (p_doc.id, p_doc.tenant_id, round(v_num, 2), v_mem, v_orig)
  on conflict (documento_id) do nothing;
  select * into v from public.dfp_auto_valor x where x.documento_id = p_doc.id;
  return v;
end $$;

-- sujeito passivo: payload.sujeito estruturado (app 2.14) ou, para autos antigos, os campos do auto com o ENDEREÇO DO ATO
-- (origem ATO: nunca cria CGM no e-Cidade — J3). Natureza pelo documento (11 = PF, 14 = PJ).
-- J3 (revisão da 2.14): o payload da emissão é escrito pelo APARELHO do fiscal. Dele só se aceita o local do ato (ATO) ou o domicílio
-- que o autuado declarou ao fiscal (DECLARADO_AUTUADO, consta do auto assinado). CHEFIA, CADASTRO_MOBILIARIO, BRASILAPI e ECIDADE
-- vindos do aparelho viram ATO (não criam CGM): só valem por dfp_auto_sujeito_confirmar (chefia, auditado) ou por consulta feita
-- no servidor. O que o aparelho informou fica em domicilio.origem_informada, para a chefia conferir e confirmar com um toque.
create or replace function app.auto_sujeito_garantir(p_doc public.dfp_documentos) returns public.dfp_auto_sujeito
language plpgsql security definer set search_path = ''
as $$
declare v public.dfp_auto_sujeito; s jsonb; v_docn text; v_nome text; v_dom jsonb; v_ibge text; v_uf text; v_og text;
begin
  select * into v from public.dfp_auto_sujeito x where x.documento_id = p_doc.id;
  if v.documento_id is not null or p_doc.id is null or p_doc.tipo <> 'AUTO DE INFRAÇÃO' then return v; end if;
  s := case when jsonb_typeof(p_doc.payload->'sujeito') = 'object' then p_doc.payload->'sujeito' else '{}'::jsonb end;
  -- o documento do autuado é o do auto emitido (coluna impressa e assinada); o do payload estruturado só supre a falta (Súmula 392)
  v_docn := app.doc_norm(coalesce(nullif(btrim(coalesce(p_doc.cnpj, '')), ''), s->>'cpf_cnpj', ''));
  if length(v_docn) not in (11, 14) then return v; end if;
  v_nome := left(btrim(regexp_replace(coalesce(nullif(s->>'nome', ''), p_doc.razao_social, ''), '[[:space:]]+', ' ', 'g')), 150);
  if length(v_nome) < 3 then return v; end if;
  select t.ibge_code into v_ibge from public.tenants t where t.slug = p_doc.tenant_id;
  select t.uf into v_uf from public.dfp_tenants t where t.id = p_doc.tenant_id;
  if jsonb_typeof(s->'domicilio') = 'object' then
    v_og := upper(coalesce(s->'domicilio'->>'origem', 'ATO'));
    v_dom := jsonb_build_object('logradouro', left(coalesce(s->'domicilio'->>'logradouro', ''), 100), 'numero', left(coalesce(s->'domicilio'->>'numero', ''), 20),
               'complemento', left(coalesce(s->'domicilio'->>'complemento', ''), 100), 'bairro', left(coalesce(s->'domicilio'->>'bairro', ''), 60),
               'municipio_ibge', coalesce(nullif(regexp_replace(coalesce(s->'domicilio'->>'municipio_ibge', ''), '[^0-9]', '', 'g'), ''), ''),
               'uf', upper(left(coalesce(s->'domicilio'->>'uf', ''), 2)), 'cep', left(regexp_replace(coalesce(s->'domicilio'->>'cep', ''), '[^0-9]', '', 'g'), 8),
               'origem', case when v_og = 'DECLARADO_AUTUADO' then v_og else 'ATO' end)
             || case when v_og in ('CADASTRO_MOBILIARIO', 'BRASILAPI', 'CHEFIA', 'ECIDADE') then jsonb_build_object('origem_informada', v_og) else '{}'::jsonb end
             -- nome do município como o fiscal anotou (o domicílio declarado de outro município vai sem IBGE: é o que a chefia confere);
             -- só para exibição e conferência — o payload do e-Cidade é lista fechada e não leva este campo
             || jsonb_strip_nulls(jsonb_build_object('municipio_nome',
                  nullif(left(btrim(regexp_replace(coalesce(s->'domicilio'->>'municipio_nome', ''), '[[:cntrl:][:space:]]+', ' ', 'g')), 80), '')));
  else
    v_dom := jsonb_build_object('logradouro', left(coalesce(p_doc.endereco, ''), 100), 'numero', '', 'complemento', '',
               'bairro', left(coalesce(p_doc.payload->>'bairro', ''), 60), 'municipio_ibge', coalesce(v_ibge, ''), 'uf', coalesce(v_uf, ''),
               'cep', '', 'origem', 'ATO');
  end if;
  insert into public.dfp_auto_sujeito (documento_id, tenant_id, natureza, nome, cpf_cnpj, inscricao_municipal, matricula_imovel, domicilio, origem)
  values (p_doc.id, p_doc.tenant_id, case length(v_docn) when 11 then 'PF' else 'PJ' end, v_nome, v_docn,
          nullif(left(btrim(coalesce(nullif(s->>'inscricao_municipal', ''), p_doc.inscricao, '')), 30), ''),
          nullif(left(btrim(coalesce(s->>'matricula_imovel', '')), 30), ''), v_dom, 'EMISSAO')
  on conflict (documento_id) do nothing;
  select * into v from public.dfp_auto_sujeito x where x.documento_id = p_doc.id;
  return v;
end $$;

-- valor vigente do auto: o mais recente entre a decisão de mérito (valor resultante) e a revisão (art. 65); senão o originário
create or replace function app.auto_valor_atual(p_doc public.dfp_documentos) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v public.dfp_auto_valor; v_val numeric; v_fonte text; v_conf boolean; v_quando timestamptz; r record;
begin
  select * into v from public.dfp_auto_valor x where x.documento_id = p_doc.id;
  v_val := v.valor_originario; v_fonte := coalesce(v.origem, 'AUSENTE');
  v_conf := v.origem in ('EMISSAO', 'CONFIRMADO_CHEFIA') or v.confirmado_em is not null;
  for r in select x.quando, x.valor, x.fonte from (
             select coalesce(c.reexame_decidido_em, c.decidido_em) as quando, c.valor_resultante as valor, 'DECISAO_' || c.instancia as fonte
               from public.dfp_contencioso c where c.documento_id = p_doc.id and c.status in ('IMPROCEDENTE', 'PARCIAL') and c.valor_resultante is not null
             union all
             select x.revisado_em, x.valor_novo, 'REVISAO' from public.dfp_auto_revisoes x where x.documento_id = p_doc.id and x.acao = 'REDUZIR') x
            order by x.quando loop
    if r.valor > 0 then v_val := r.valor; v_fonte := r.fonte; v_conf := true; v_quando := r.quando; end if;
  end loop;
  return jsonb_build_object('valor', v_val, 'fonte', v_fonte, 'confirmado', coalesce(v_conf, false),
    'originario', v.valor_originario, 'origem_originario', v.origem, 'memoria', coalesce(v.memoria, '{}'::jsonb),
    'alterado_por_decisao', v_fonte <> coalesce(v.origem, 'AUSENTE'));
end $$;

-- ---------------------------------------------------------------------------------------------- 6. constituição definitiva
-- conector ATIVO do e-Cidade do município (um só: índice único da migração A)
create or replace function app.cobranca_conector_ecidade(p_tenant text) returns public.dfp_conectores
language sql stable security definer set search_path = ''
as $$ select c from public.dfp_conectores c where c.tenant_id = p_tenant and c.sistema = 'ECIDADE' and c.ativo limit 1 $$;

-- código de um erro "DFP: CODIGO: mensagem" (payload, envio)
create or replace function app.cobranca_codigo_erro(p_msg text) returns text
language sql immutable set search_path = ''
as $$ select substring(coalesce(p_msg, '') from '^DFP: ([A-Z][A-Z0-9_]{2,60}):') $$;

-- vencimento do pagamento (§3.3; J2): modo A = fim do prazo que tornou o auto definitivo (sem prazo mínimo inventado; só com
-- pagamento_minimo_dias configurado pela Procuradoria); modo B = notificação para pagar em N dias depois da constituição
create or replace function app.auto_vencimento_pagamento(p_tenant text, p_proc jsonb, p_data_constituicao date, p_hoje date) returns date
language plpgsql stable security definer set search_path = ''
as $$
declare v_cfg jsonb := app.cfg_cobranca(p_tenant); v_base date; v_min integer;
begin
  if upper(coalesce(v_cfg->'prazos'->>'pagamento_modo', 'A')) = 'B' then
    return app.vencimento(p_tenant, p_data_constituicao, app.cfg_int(v_cfg->'prazos', 'pagamento_dias', 30, 1, 365));
  end if;
  v_base := case p_proc->>'fundamento' when 'REVELIA' then (p_proc->>'prazo_defesa_vencimento')::date
                                        when 'SEM_RECURSO' then (p_proc->>'prazo_recurso_vencimento')::date
                                        else p_data_constituicao end;
  v_base := coalesce(v_base, p_data_constituicao);
  if coalesce(v_cfg->'prazos'->>'pagamento_minimo_dias', '') ~ '^[0-9]{1,3}$' then
    v_min := (v_cfg->'prazos'->>'pagamento_minimo_dias')::integer;
    if v_min > 0 then v_base := greatest(v_base, app.vencimento(p_tenant, p_hoje, v_min)); end if;
  end if;
  return v_base;
end $$;

-- constitui (uma vez) o auto que está DEFINITIVO e sem impedimento; devolve {status, constituicao?, codigo?, mensagem?}.
-- status: JA_CONSTITUIDO | CONSTITUIDO | NAO_DEFINITIVO | BLOQUEADO | PENDENCIA | NAO_SE_APLICA. Com p_pendencias, abre a pendência
-- humana do motivo (VALOR_A_CONFIRMAR, DADOS_INCOMPLETOS, AUTO_NAO_CONSTITUIVEL).
create or replace function app.constituir_definitivo_det(p_doc public.dfp_documentos, p_por text, p_pendencias boolean default true) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare k public.dfp_auto_constituicao; v_proc jsonb; v_hoje date; v_ec public.dfp_conectores; v_val jsonb; v_cfg jsonb;
        v_data date; v_venc date; v_base date; v_versao smallint; v_cod text; v_msg text; v_tipo text; v_b text;
begin
  if p_doc.id is null or p_doc.tipo <> 'AUTO DE INFRAÇÃO' then return jsonb_build_object('status', 'NAO_SE_APLICA'); end if;
  perform pg_advisory_xact_lock(hashtext('dfp:constituicao:' || p_doc.id));
  select * into k from public.dfp_auto_constituicao x where x.documento_id = p_doc.id and x.anulada_em is null;
  if k.documento_id is not null then return jsonb_build_object('status', 'JA_CONSTITUIDO', 'constituicao', to_jsonb(k)); end if;
  v_hoje := app.hoje(p_doc.tenant_id);
  v_proc := app.auto_processo(p_doc, v_hoje, null);
  if v_proc->>'situacao' <> 'DEFINITIVO' then
    return jsonb_build_object('status', 'NAO_DEFINITIVO', 'situacao', v_proc->>'situacao', 'carencia_ate', v_proc->'carencia_ate',
      'mensagem', 'o auto não está definitivo (' || coalesce(v_proc->>'situacao', '?') || ')');
  end if;
  v_ec := app.cobranca_conector_ecidade(p_doc.tenant_id);
  if jsonb_array_length(v_proc->'bloqueios') > 0 then
    v_b := v_proc->'bloqueios'->>0;
    v_cod := case v_b when 'SUSPENSAO_JUDICIAL' then 'IMPEDIMENTO_REGISTRADO' when 'OBITO' then 'IMPEDIMENTO_REGISTRADO' else v_b end;
    v_tipo := case v_b when 'DECISAO_PARCIAL_SEM_VALOR' then 'VALOR_A_CONFIRMAR' else 'AUTO_NAO_CONSTITUIVEL' end;
    v_msg := case v_b when 'ASSINATURA_NAO_VALIDA' then 'auto sem assinatura validada (ICP-Brasil, gov.br ou SEI): não pode ser constituído'
                      when 'SUSPENSAO_JUDICIAL' then 'suspensão judicial registrada: a constituição aguarda o fim da suspensão'
                      when 'OBITO' then 'óbito do autuado registrado: decisão da Procuradoria (cobrança do espólio ou arquivamento)'
                      when 'DECISAO_PARCIAL_SEM_VALOR' then 'decisão parcialmente procedente sem o valor resultante: informe o valor decidido'
                      when 'VERIFICAR_PETICAO' then 'há petição no SEI depois da ciência: confira antes de constituir'
                      else 'constituição impedida: ' || v_b end;
    if p_pendencias and v_b <> 'VERIFICAR_PETICAO' then
      perform app.integracao_pendencia_abrir(p_doc.tenant_id, v_tipo, v_msg, v_ec.id, p_doc.id, null, v_cod, jsonb_build_object('bloqueios', v_proc->'bloqueios'));
    end if;
    return jsonb_build_object('status', 'BLOQUEADO', 'codigo', v_cod, 'mensagem', v_msg, 'bloqueios', v_proc->'bloqueios');
  end if;
  perform app.auto_valor_garantir(p_doc);
  v_val := app.auto_valor_atual(p_doc);
  if (v_val->>'valor') is null then
    v_msg := 'valor da multa não encontrado no auto: informe o valor e a memória de cálculo';
    if p_pendencias then
      perform app.integracao_pendencia_abrir(p_doc.tenant_id, 'VALOR_A_CONFIRMAR', v_msg, v_ec.id, p_doc.id, null, 'DADOS_INCOMPLETOS', '{}'::jsonb);
    end if;
    return jsonb_build_object('status', 'PENDENCIA', 'codigo', 'VALOR_A_CONFIRMAR', 'mensagem', v_msg);
  end if;
  if not (v_val->>'confirmado')::boolean then
    v_msg := 'valor extraído do texto do auto (R$ ' || to_char((v_val->>'valor')::numeric, 'FM999G999G990D00') || '): a chefia confirma o valor antes do lançamento';
    if p_pendencias then
      perform app.integracao_pendencia_abrir(p_doc.tenant_id, 'VALOR_A_CONFIRMAR', v_msg, v_ec.id, p_doc.id, null, 'VALOR_A_CONFIRMAR',
        jsonb_build_object('valor_extraido', v_val->'valor', 'memoria', v_val->'memoria'));
    end if;
    return jsonb_build_object('status', 'PENDENCIA', 'codigo', 'VALOR_A_CONFIRMAR', 'mensagem', v_msg);
  end if;
  v_cfg := app.cfg_cobranca(p_doc.tenant_id);
  v_data := (v_proc->>'data_constituicao')::date;
  v_venc := app.auto_vencimento_pagamento(p_doc.tenant_id, v_proc, v_data, v_hoje);
  v_base := case when upper(coalesce(v_cfg->>'data_base_valor', 'CONSTITUICAO')) = 'CONVERSAO'
                      and coalesce(v_val->'memoria'->>'data_conversao', '') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
                 then (v_val->'memoria'->>'data_conversao')::date else v_data end;
  select coalesce(max(x.versao), 0) + 1 into v_versao from public.dfp_auto_constituicao x where x.documento_id = p_doc.id;
  insert into public.dfp_auto_constituicao (documento_id, versao, tenant_id, data_constituicao, fundamento, valor_definitivo, vencimento_pagamento,
                                            data_base_valor, exercicio, detalhe, criado_por)
  values (p_doc.id, v_versao, p_doc.tenant_id, v_data, v_proc->>'fundamento', (v_val->>'valor')::numeric, v_venc, v_base,
          extract(year from v_data)::integer,
          jsonb_build_object('processo', v_proc, 'valor', v_val - 'memoria', 'pagamento_modo', upper(coalesce(v_cfg->'prazos'->>'pagamento_modo', 'A'))),
          left(coalesce(p_por, 'sistema'), 80))
  returning * into k;
  select x.situacao into v_cod from public.dfp_auto_cobranca x where x.documento_id = p_doc.id;
  -- nova constituição depois de cobrança extinta por cancelamento/anulação (ex.: defesa tempestiva que chegou tarde e foi julgada
  -- improcedente): novo ciclo de cobrança
  insert into public.dfp_auto_cobranca (documento_id, tenant_id, situacao, valor, vencimento, versao_constituicao, conector_id, atualizado_por, atualizado_em)
  values (p_doc.id, p_doc.tenant_id, 'AGUARDANDO', k.valor_definitivo, k.vencimento_pagamento, k.versao, v_ec.id, left(coalesce(p_por, 'sistema'), 80), now())
  on conflict (documento_id) do update set situacao = 'AGUARDANDO', versao_constituicao = excluded.versao_constituicao, valor = excluded.valor,
     vencimento = excluded.vencimento, conector_id = coalesce(excluded.conector_id, public.dfp_auto_cobranca.conector_id), numpre = null,
     valor_lancado = null, valor_atualizado = null, valor_atualizado_em = null, divida = null, data_cda = null, numero_cda = null, execucao = null,
     parcelamento = null, pagamento = null, cobranca_adm = null, protesto = null, extinto_motivo = null, situacao_anterior = null,
     suspensao_origem = null, versao_externa = 0, ultimo_erro = null, cancelamento = null, simulacao = null,
     atualizado_por = excluded.atualizado_por, atualizado_em = now()
   where public.dfp_auto_cobranca.situacao = 'AGUARDANDO'
      or (public.dfp_auto_cobranca.situacao = 'EXTINTO' and public.dfp_auto_cobranca.extinto_motivo in ('CANCELADO', 'ANULACAO_ADMINISTRATIVA')
          and not exists (select 1 from public.dfp_integracao_vinculos v where v.documento_id = excluded.documento_id and v.sistema = 'ECIDADE' and v.ativo));
  if v_cod = 'EXTINTO' and (select x.situacao from public.dfp_auto_cobranca x where x.documento_id = p_doc.id) = 'AGUARDANDO' then
    perform app.auditar('COBRANCA_TRANSICAO', 'documento', p_doc.id, jsonb_build_object('de', 'EXTINTO', 'para', 'AGUARDANDO', 'origem', 'SISTEMA',
      'motivo', 'NOVA_CONSTITUICAO', 'versao', k.versao, 'por', p_por), p_doc.tenant_id);
  end if;
  perform app.integracao_pendencia_resolver(p_doc.tenant_id, t.x, null, p_doc.id, coalesce(p_por, 'sistema'), jsonb_build_object('constituicao_versao', k.versao))
     from unnest(array['VALOR_A_CONFIRMAR', 'AUTO_NAO_CONSTITUIVEL']) t(x);
  perform app.auditar('CONSTITUICAO_DEFINITIVA', 'documento', p_doc.id, jsonb_build_object('versao', k.versao, 'fundamento', k.fundamento,
    'data_constituicao', k.data_constituicao, 'valor_definitivo', k.valor_definitivo, 'vencimento_pagamento', k.vencimento_pagamento,
    'data_base_valor', k.data_base_valor, 'exercicio', k.exercicio, 'por', p_por), p_doc.tenant_id);
  return jsonb_build_object('status', 'CONSTITUIDO', 'constituicao', to_jsonb(k));
end $$;

create or replace function app.constituir_definitivo(p_doc public.dfp_documentos, p_por text) returns public.dfp_auto_constituicao
language plpgsql security definer set search_path = ''
as $$
declare r jsonb; k public.dfp_auto_constituicao;
begin
  r := app.constituir_definitivo_det(p_doc, p_por, true);
  if r->>'status' in ('CONSTITUIDO', 'JA_CONSTITUIDO') then
    select * into k from public.dfp_auto_constituicao x where x.documento_id = p_doc.id and x.anulada_em is null;
  end if;
  return k;
end $$;

-- anula a constituição vigente (defesa tempestiva registrada depois, ciência renovada, anulação, substituição) — auditado
create or replace function app.auto_constituicao_anular(p_documento_id text, p_motivo text, p_por text) returns smallint
language plpgsql security definer set search_path = ''
as $$
declare k public.dfp_auto_constituicao;
begin
  update public.dfp_auto_constituicao set anulada_em = now(), anulada_motivo = left(coalesce(nullif(btrim(p_motivo), ''), 'anulada'), 500),
         anulada_por = left(coalesce(p_por, 'sistema'), 80)
   where documento_id = p_documento_id and anulada_em is null
  returning * into k;
  if k.documento_id is not null then
    perform app.auditar('CONSTITUICAO_ANULADA', 'documento', k.documento_id, jsonb_build_object('versao', k.versao, 'motivo', k.anulada_motivo,
      'por', p_por), k.tenant_id);
  end if;
  return k.versao;
end $$;

-- o auto deixa de ser definitivo (defesa/recurso tempestivo registrado depois da constituição, ciência renovada): o que não
-- chegou ao e-Cidade é descartado e a cobrança some; o que chegou é cancelado (§3.6). A constituição é anulada.
create or replace function app.cobranca_desconstituir(p_doc public.dfp_documentos, p_motivo text, p_por text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare k public.dfp_auto_constituicao; b public.dfp_auto_cobranca; v_em_voo boolean; v_ec boolean; r jsonb;
begin
  perform pg_advisory_xact_lock(hashtext('dfp:constituicao:' || p_doc.id));
  select * into k from public.dfp_auto_constituicao x where x.documento_id = p_doc.id and x.anulada_em is null;
  if k.documento_id is null then return jsonb_build_object('acao', 'NENHUMA'); end if;
  select * into b from public.dfp_auto_cobranca x where x.documento_id = p_doc.id for update;
  v_em_voo := exists (select 1 from public.dfp_eventos_saida e join public.dfp_conectores c on c.id = e.conector_id
                       where c.tenant_id = p_doc.tenant_id and c.sistema = 'ECIDADE' and e.entidade_id = p_doc.id and e.evento_tipo = 'auto.definitivo'
                         and (e.status in ('RESERVADO', 'ENTREGUE', 'INCERTO', 'CONCLUIDO') or (e.status = 'PENDENTE' and e.entregas > 0)));
  v_ec := exists (select 1 from public.dfp_eventos_saida e join public.dfp_conectores c on c.id = e.conector_id
                   where c.tenant_id = p_doc.tenant_id and c.sistema = 'ECIDADE' and e.entidade_id = p_doc.id and e.evento_tipo = 'auto.definitivo');
  if b.documento_id is null or b.situacao = 'AGUARDANDO' or (b.situacao = 'ENVIADO' and v_ec and not v_em_voo) then
    update public.dfp_eventos_saida e set status = 'DESCARTADO', concluido_em = now(), reservado_em = null, atualizado_em = now(),
           ultimo_erro = left('descartado: ' || coalesce(p_motivo, 'auto deixou de ser definitivo'), 500)
     where e.tenant_id = p_doc.tenant_id and e.entidade_id = p_doc.id and e.evento_tipo in ('auto.definitivo', 'auto.simular')
       and (e.status in ('REJEITADO', 'DEAD_LETTER') or (e.status = 'PENDENTE' and e.entregas = 0));
    perform app.auto_constituicao_anular(p_doc.id, p_motivo, p_por);
    if b.documento_id is not null then
      delete from public.dfp_auto_cobranca x where x.documento_id = p_doc.id and x.situacao in ('AGUARDANDO', 'ENVIADO');
      perform app.auditar('COBRANCA_TRANSICAO', 'documento', p_doc.id, jsonb_build_object('de', b.situacao, 'para', null, 'origem', 'SISTEMA',
        'motivo', p_motivo, 'por', p_por), p_doc.tenant_id);
    end if;
    return jsonb_build_object('acao', 'DESCONSTITUIDO');
  end if;
  r := app.cobranca_cancelar(p_doc, 'ERRO_MATERIAL', null, p_motivo, null, p_por);
  perform app.auto_constituicao_anular(p_doc.id, p_motivo, p_por);
  return jsonb_build_object('acao', 'CANCELAMENTO', 'resultado', r);
end $$;

-- nova versão com o valor reduzido (decisão parcial/revisão depois do lançamento: §3.6 "cancelamento + nova versão")
create or replace function app.auto_constituicao_substituir(p_documento_id text, p_novo_valor numeric, p_motivo text, p_por text)
returns public.dfp_auto_constituicao language plpgsql security definer set search_path = ''
as $$
declare k public.dfp_auto_constituicao; n public.dfp_auto_constituicao; v_ec public.dfp_conectores;
begin
  if p_novo_valor is null or p_novo_valor <= 0 or p_novo_valor <> round(p_novo_valor, 2) then
    raise exception 'DFP: valor da nova versão inválido' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtext('dfp:constituicao:' || p_documento_id));
  select * into k from public.dfp_auto_constituicao x where x.documento_id = p_documento_id and x.anulada_em is null;
  if k.documento_id is null then
    select * into k from public.dfp_auto_constituicao x where x.documento_id = p_documento_id order by x.versao desc limit 1;
    if k.documento_id is null then raise exception 'DFP: auto sem constituição para substituir' using errcode = '22023'; end if;
  else
    perform app.auto_constituicao_anular(p_documento_id, 'substituída: ' || coalesce(p_motivo, 'redução do valor'), p_por);
  end if;
  insert into public.dfp_auto_constituicao (documento_id, versao, tenant_id, data_constituicao, fundamento, valor_definitivo, vencimento_pagamento,
                                            data_base_valor, exercicio, substitui_versao, detalhe, criado_por)
  select k.documento_id, (select max(x.versao) + 1 from public.dfp_auto_constituicao x where x.documento_id = k.documento_id), k.tenant_id,
         k.data_constituicao, k.fundamento, p_novo_valor, k.vencimento_pagamento, k.data_base_valor, k.exercicio, k.versao,
         k.detalhe || jsonb_build_object('substituicao', jsonb_build_object('motivo', p_motivo, 'valor_anterior', k.valor_definitivo)),
         left(coalesce(p_por, 'sistema'), 80)
  returning * into n;
  v_ec := app.cobranca_conector_ecidade(n.tenant_id);
  insert into public.dfp_auto_cobranca (documento_id, tenant_id, situacao, valor, vencimento, versao_constituicao, conector_id, atualizado_por, atualizado_em)
  values (n.documento_id, n.tenant_id, 'AGUARDANDO', n.valor_definitivo, n.vencimento_pagamento, n.versao, v_ec.id, left(coalesce(p_por, 'sistema'), 80), now())
  on conflict (documento_id) do update set situacao = 'AGUARDANDO', versao_constituicao = excluded.versao_constituicao, valor = excluded.valor,
     vencimento = excluded.vencimento, numpre = null, valor_lancado = null, valor_atualizado = null, valor_atualizado_em = null, divida = null,
     data_cda = null, numero_cda = null, execucao = null, parcelamento = null, pagamento = null, cobranca_adm = null, protesto = null,
     extinto_motivo = null, situacao_anterior = null, suspensao_origem = null, versao_externa = 0, ultimo_erro = null,
     atualizado_por = excluded.atualizado_por, atualizado_em = now();
  perform app.auditar('CONSTITUICAO_DEFINITIVA', 'documento', n.documento_id, jsonb_build_object('versao', n.versao, 'fundamento', n.fundamento,
    'valor_definitivo', n.valor_definitivo, 'substitui_versao', k.versao, 'motivo', p_motivo, 'por', p_por), n.tenant_id);
  return n;
end $$;

-- ---------------------------------------------------------------------------------------------- 7. de-para e payloads
-- linha do de-para vigente na data (chave da infração, senão o padrão '*')
create or replace function app.ecidade_resolver_mapa(p_conector text, p_chave_infracao text, p_data date) returns public.dfp_ecidade_mapa_infracao
language sql stable security definer set search_path = ''
as $$ select m from public.dfp_ecidade_mapa_infracao m
       where m.conector_id = p_conector and m.ativo and m.chave_infracao in (coalesce(nullif(p_chave_infracao, ''), '*'), '*')
         and m.vigencia_inicio <= coalesce(p_data, current_date) and (m.vigencia_fim is null or m.vigencia_fim >= coalesce(p_data, current_date))
       order by (m.chave_infracao = '*'), m.vigencia_inicio desc limit 1 $$;

-- fundamento legal do auto (lei, dispositivo infringido e da sanção) a partir do catálogo normativo ou do texto do auto
create or replace function app.auto_fundamento(p_doc public.dfp_documentos) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_lei text; v_disp text;
begin
  if p_doc.dispositivo_autuacao_id is not null then
    select btrim(coalesce(nullif(l.titulo, ''), '') || coalesce(' (' || nullif(l.numero_lei, '') || coalesce('/' || l.ano, '') || ')', '')), d.rotulo
      into v_lei, v_disp
      from public.tenant_lei_dispositivos d join public.tenant_leis l on l.id = d.lei_id where d.id = p_doc.dispositivo_autuacao_id;
  end if;
  return jsonb_build_object(
    'lei', left(coalesce(nullif(v_lei, ''), nullif(p_doc.payload->>'baseLegal', ''), nullif(p_doc.fundamento_autuacao_direta, ''), ''), 300),
    'dispositivo_infringido', left(coalesce(nullif(p_doc.payload->>'infringencia', ''), v_disp, ''), 300),
    'dispositivo_sancao', left(coalesce(p_doc.payload->>'sancao', ''), 300),
    'norma_versao_id', p_doc.norma_versao_id,
    'chave_infracao', coalesce(p_doc.dispositivo_autuacao_id::text, '*'));
end $$;

-- payload do auto.definitivo / auto.simular (§2.6, lista FECHADA de campos — L-01/L-08: sem telefone, e-mail, recebedor, IP,
-- geolocalização, fotos, relato). Erros: "DFP: CODIGO: mensagem" (MAPA_AUSENTE, DADOS_INCOMPLETOS, DOCUMENTO_INVALIDO,
-- CNPJ_ALFANUMERICO_SEM_SUPORTE_ECIDADE, NOME_LONGO, SEM_CONECTOR, CONSTITUICAO_INEXISTENTE).
create or replace function app.payload_auto_definitivo(p_doc public.dfp_documentos, p_versao smallint) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare c public.dfp_conectores; k public.dfp_auto_constituicao; s public.dfp_auto_sujeito; m public.dfp_ecidade_mapa_infracao;
        v_docn text; v_nome text; v_dom jsonb; v_modo text; v_fund jsonb; v_val jsonb; v_cont jsonb; v_ree jsonb; v_proc text; v_marca text;
        v_obs text; v_cgm jsonb; v_criar boolean; v_numcgm integer; v_url text; v_base text; v_hoje date; v_cfgcgm jsonb;
begin
  c := app.cobranca_conector_ecidade(p_doc.tenant_id);
  if c.id is null then raise exception 'DFP: SEM_CONECTOR: o município não tem conector do e-Cidade ativo' using errcode = '22023'; end if;
  select * into k from public.dfp_auto_constituicao x where x.documento_id = p_doc.id and x.versao = p_versao;
  if k.documento_id is null or k.anulada_em is not null then
    raise exception 'DFP: CONSTITUICAO_INEXISTENTE: a versão % da constituição do auto não existe ou foi anulada', p_versao using errcode = '22023';
  end if;
  s := app.auto_sujeito_garantir(p_doc);
  if s.documento_id is null then
    raise exception 'DFP: DADOS_INCOMPLETOS: sujeito passivo sem CPF/CNPJ ou sem nome (o lançamento automático exige o documento: C-01)' using errcode = '22023';
  end if;
  v_docn := s.cpf_cnpj;
  if v_docn ~ '[A-Z]' and not coalesce(app.integracao_bool(c.config->'aceita_cnpj_alfanumerico', 'aceita_cnpj_alfanumerico'), false) then
    raise exception 'DFP: CNPJ_ALFANUMERICO_SEM_SUPORTE_ECIDADE: CNPJ alfanumérico: o e-Cidade do município não declarou suporte (B-13)' using errcode = '22023';
  end if;
  if (length(v_docn) = 11 and not app.cpf_valido(v_docn)) or (length(v_docn) = 14 and not app.cnpj_valido(v_docn)) then
    raise exception 'DFP: DOCUMENTO_INVALIDO: CPF/CNPJ do autuado com dígito verificador inválido' using errcode = '22023';
  end if;
  v_nome := app.ecidade_nome(s.nome);
  if length(v_nome) > 100 then raise exception 'DFP: NOME_LONGO: nome com mais de 100 caracteres: abrevie (LTDA, ME, EIRELI) na confirmação do sujeito' using errcode = '22023'; end if;
  if length(v_nome) < 3 then raise exception 'DFP: DADOS_INCOMPLETOS: nome do autuado inválido' using errcode = '22023'; end if;
  v_dom := s.domicilio;
  if coalesce(v_dom->>'municipio_ibge', '') !~ '^[0-9]{7}$' or btrim(coalesce(v_dom->>'logradouro', '')) = '' then
    raise exception 'DFP: DADOS_INCOMPLETOS: domicílio sem logradouro ou sem município (código IBGE)' using errcode = '22023';
  end if;
  v_fund := app.auto_fundamento(p_doc);
  m := app.ecidade_resolver_mapa(c.id, v_fund->>'chave_infracao', k.data_constituicao);
  if m.id is null then
    raise exception 'DFP: MAPA_AUSENTE: infração sem de-para vigente em % (cadastre a chave % ou o padrão *)', k.data_constituicao, v_fund->>'chave_infracao' using errcode = '22023';
  end if;
  v_modo := upper(coalesce(m.modo_lancamento, nullif(c.config->>'modo_lancamento', ''), 'DIVERSOS'));
  if (v_modo = 'DIVERSOS' and m.procdiver is null) or (v_modo = 'AUTO_FISCAL_LEGADO' and m.fiscalproc is null) then
    raise exception 'DFP: MAPA_AUSENTE: o de-para da infração não informa a procedência do modo %', v_modo using errcode = '22023';
  end if;
  v_val := app.auto_valor_atual(p_doc);
  select coalesce(jsonb_agg(jsonb_build_object('instancia', x.instancia, 'tipo', x.tipo, 'protocolo', app.ecidade_texto(x.protocolo, 60),
           'protocolado_em', x.protocolado_em, 'tempestiva', x.tempestiva, 'conhecida', x.conhecida, 'resultado', x.status,
           'valor_resultante', x.valor_resultante, 'decidido_em', app.iso_tz(x.decidido_em, p_doc.tenant_id), 'autoridade_papel', x.autoridade_papel,
           'documento_sei_decisao', x.documento_sei_decisao, 'ciencia_decisao_em', x.ciencia_decisao_em,
           'prazo_recurso_vencimento', x.prazo_recurso_vencimento) order by x.instancia), '[]'::jsonb),
         (select jsonb_build_object('resultado', y.reexame_resultado, 'decidido_em', app.iso_tz(y.reexame_decidido_em, p_doc.tenant_id))
            from public.dfp_contencioso y where y.documento_id = p_doc.id and y.reexame_resultado is not null order by y.instancia desc limit 1)
    into v_cont, v_ree
    from public.dfp_contencioso x where x.documento_id = p_doc.id;
  v_proc := nullif(btrim(coalesce(p_doc.sei_protocolo, p_doc.payload->>'processo_sei', p_doc.payload->>'processo', '')), '');
  v_marca := '[DFP:' || p_doc.id || ']';
  v_obs := app.ecidade_texto('AI nº ' || regexp_replace(p_doc.numero_doc, '^AI[[:space:]-]*', '') || coalesce(' - Proc. SEI ' || v_proc, '')
                             || coalesce(' - ' || nullif(btrim(v_fund->>'dispositivo_infringido'), ''), '')
                             || coalesce(' - ' || nullif(btrim(v_fund->>'lei'), ''), ''), 150 - length(v_marca) - 1);
  select x.numcgm into v_numcgm from public.dfp_ecidade_contribuinte x
   where x.tenant_id = p_doc.tenant_id and x.documento = v_docn and x.situacao in ('VINCULADO', 'CRIADO') and x.numcgm is not null;
  v_cfgcgm := case when jsonb_typeof(c.config->'cgm') = 'object' then c.config->'cgm' else '{}'::jsonb end;
  -- J3: domicílio do ATO (local da infração) nunca cria CGM; criação só com domicílio de cadastro, BrasilAPI, declaração ou chefia
  v_criar := coalesce(app.integracao_bool(v_cfgcgm->'criar_se_ausente', 'cgm.criar_se_ausente'), false)
             and coalesce(v_dom->>'origem', 'ATO') in ('CADASTRO_MOBILIARIO', 'BRASILAPI', 'DECLARADO_AUTUADO', 'CHEFIA');
  v_cgm := jsonb_build_object('criar_se_ausente', v_criar, 'desempate', coalesce(v_cfgcgm->>'desempate', 'MANUAL'),
             'tipo_empresa_pf', v_cfgcgm->'tipo_empresa_pf', 'tipo_empresa_pj', v_cfgcgm->'tipo_empresa_pj',
             'tipo_empresa_ambulante', v_cfgcgm->'tipo_empresa_ambulante',
             'respeitar_obrigatorios', coalesce(app.integracao_bool(v_cfgcgm->'respeitar_obrigatorios', 'cgm.respeitar_obrigatorios'), false),
             'enviar_contatos', false);
  select t.validation_base_url into v_base from public.dfp_tenants t where t.id = p_doc.tenant_id;
  if coalesce(v_base, '') ~ '^https://' and p_doc.codigo_verificacao is not null then
    v_url := v_base || case when v_base like '%?%' then '&' else '?' end || 'numero=' || replace(p_doc.numero_doc, ' ', '%20') || '&codigo=' || p_doc.codigo_verificacao;
  end if;
  v_hoje := app.hoje(p_doc.tenant_id);
  return jsonb_build_object(
    'schema', 'dfp.auto.definitivo/2', 'versao_constituicao', k.versao,
    'auto', jsonb_build_object('documento_id', p_doc.id, 'numero', p_doc.numero_doc, 'ano', p_doc.ano, 'seq_num', p_doc.seq_num,
       'codigo_verificacao', p_doc.codigo_verificacao, 'url_validacao', v_url,
       'hash_pdf_assinado_sha256', coalesce(p_doc.hash_pdf_assinado_sha256, p_doc.hash_pdf_sha256), 'assinatura_meio', p_doc.assinatura_meio,
       'emitido_em', app.iso_tz(p_doc.emitido_em, p_doc.tenant_id), 'data_fato', p_doc.data_fato,
       'infracao_permanente', coalesce(app.integracao_bool(p_doc.payload->'infracao_permanente', 'infracao_permanente'), false),
       'data_cessacao', case when coalesce(p_doc.payload->>'data_cessacao', '') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then p_doc.payload->>'data_cessacao' end,
       'fiscal_matricula', nullif(p_doc.fiscal_matricula, '')),
    'sujeito_passivo', jsonb_build_object('natureza', s.natureza, 'nome', v_nome, 'cpf_cnpj', v_docn,
       'inscricao_municipal', s.inscricao_municipal, 'matricula_imovel', s.matricula_imovel,
       'domicilio', jsonb_build_object('logradouro', app.ecidade_nome(v_dom->>'logradouro', 100), 'numero', app.ecidade_nome(v_dom->>'numero', 20),
          'complemento', app.ecidade_nome(v_dom->>'complemento', 100), 'bairro', app.ecidade_nome(v_dom->>'bairro', 40),
          'municipio_ibge', v_dom->>'municipio_ibge', 'uf', upper(coalesce(v_dom->>'uf', '')), 'cep', nullif(v_dom->>'cep', ''),
          'origem', coalesce(v_dom->>'origem', 'ATO')),
       'ecidade_numcgm_conhecido', v_numcgm),
    'fundamento', jsonb_build_object('lei', app.ecidade_texto(v_fund->>'lei', 300), 'dispositivo_infringido', app.ecidade_texto(v_fund->>'dispositivo_infringido', 300),
       'dispositivo_sancao', app.ecidade_texto(v_fund->>'dispositivo_sancao', 300), 'norma_versao_id', v_fund->'norma_versao_id',
       'chave_infracao', v_fund->>'chave_infracao'),
    'valor', jsonb_build_object('originario', coalesce((v_val->>'originario')::numeric, k.valor_definitivo), 'definitivo', k.valor_definitivo, 'moeda', 'BRL',
       'memoria', coalesce(v_val->'memoria', '{}'::jsonb), 'alterado_por_decisao', k.valor_definitivo is distinct from (v_val->>'originario')::numeric),
    'processo', jsonb_build_object('processo_sei', v_proc,
       'ciencia_auto', jsonb_build_object('data', p_doc.ciencia_em, 'meio', case p_doc.ciencia_meio when 'PRESENCIAL' then 'PESSOAL' when 'AR' then 'AR'
          when 'DIARIO_OFICIAL' then 'EDITAL' when 'EMAIL_CONFIRMADO' then 'ELETRONICO' when 'WHATSAPP_CONFIRMADO' then 'ELETRONICO'
          when 'DOMICILIO_ELETRONICO' then 'ELETRONICO' when 'COMPARECIMENTO' then 'COMPARECIMENTO' else p_doc.ciencia_meio end),
       'prazo_defesa_vencimento', p_doc.prazo_vencimento, 'contencioso', v_cont, 'reexame', v_ree,
       'data_constituicao_definitiva', k.data_constituicao, 'fundamento_constituicao', k.fundamento),
    'cobranca', jsonb_build_object('vencimento_pagamento', k.vencimento_pagamento, 'data_base_valor', k.data_base_valor,
       'exercicio', k.exercicio, 'data_lancamento', v_hoje),
    'ecidade', jsonb_build_object('instit', c.config->'instit', 'id_usuario', c.config->'usuario_integracao'->'id_usuario',
       'coddepto', c.config->'coddepto', 'login', c.config->'usuario_integracao'->'login', 'modo_lancamento', v_modo,
       'procdiver', m.procdiver, 'receita_esperada', m.receita_esperada, 'tipo_debito_esperado', m.tipo_debito_esperado,
       'historico_esperado', m.historico_esperado, 'proced_divida_esperada', m.proced_divida_esperada,
       'fiscalproc', m.fiscalproc, 'tipofiscaliza', c.config->'fiscal'->'tipofiscaliza',
       'historico_arrehist', coalesce(c.config->'fiscal'->'historico_arrehist', c.config->'esperado'->'historico'),
       -- §4.3/E4: CGM é o padrão; inscrição/matrícula como origem só com parecer da Procuradoria registrado (a multa é pessoal do autuado)
       'origem_preferida', case when c.config->>'origem_preferida' in ('INSCRICAO_SE_TITULAR', 'MATRICULA_SE_PROPRIETARIO')
                                 and coalesce(btrim(c.config->>'parecer_origem'), btrim(c.config->'parecer_origem'->>'numero'), '') <> ''
                                 and coalesce(jsonb_typeof(c.config->'parecer_origem'), '') in ('string', 'object')
                                then c.config->>'origem_preferida' else 'CGM' end, 'cgm', v_cgm,
       'texto_obs', btrim(v_obs || ' ' || v_marca), 'dry_run', app.integracao_dry_run(c),
       'aceita_cnpj_alfanumerico', coalesce(app.integracao_bool(c.config->'aceita_cnpj_alfanumerico', 'aceita_cnpj_alfanumerico'), false)));
end $$;

-- payload do auto.cancelamento_solicitado (§2.7; E12: tipo 1 = Normal, nunca renúncia; texto curto ≤ 50 Latin-1 saneado)
create or replace function app.payload_auto_cancelamento(p_doc public.dfp_documentos, p_versao smallint, p_motivo text, p_texto text,
  p_documento_sei text, p_numpre integer) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare c public.dfp_conectores; v public.dfp_integracao_vinculos; v_proc text;
begin
  c := app.cobranca_conector_ecidade(p_doc.tenant_id);
  if c.id is null then raise exception 'DFP: SEM_CONECTOR: o município não tem conector do e-Cidade ativo' using errcode = '22023'; end if;
  if upper(coalesce(p_motivo, '')) not in ('RECURSO_PROCEDENTE', 'REVISAO_ART65', 'DECISAO_JUDICIAL', 'ERRO_MATERIAL', 'SUBSTITUICAO_VALOR') then
    raise exception 'DFP: ESQUEMA_INVALIDO: motivo de cancelamento inválido' using errcode = '22023';
  end if;
  select * into v from public.dfp_integracao_vinculos x where x.documento_id = p_doc.id and x.tenant_id = p_doc.tenant_id and x.sistema = 'ECIDADE'
     and x.chave_externa = p_numpre::text order by x.versao desc limit 1;
  v_proc := nullif(btrim(coalesce(p_doc.sei_protocolo, p_doc.payload->>'processo_sei', p_doc.payload->>'processo', '')), '');
  return jsonb_build_object('schema', 'dfp.auto.cancelamento/2', 'versao_constituicao', p_versao, 'motivo', upper(p_motivo),
    'descricao_curta', app.ecidade_texto('DFP ' || replace(upper(p_motivo), '_', ' ') || coalesce(' ' || v_proc, ''), 50),
    'fundamento_texto', app.ecidade_texto(coalesce(p_texto, ''), 900), 'processo_sei', app.ecidade_texto(v_proc, 60),
    'documento_sei_decisao', app.ecidade_texto(p_documento_sei, 60),
    'vinculo', jsonb_build_object('numpre', p_numpre, 'coddiver', v.dados->'coddiver', 'codauto', v.dados->'codauto'),
    'ecidade', jsonb_build_object('instit', c.config->'instit', 'id_usuario', c.config->'usuario_integracao'->'id_usuario',
      'coddepto', c.config->'coddepto', 'cancdebitostipo', 1));
end $$;

-- payload do contribuinte.verificar (§2.8): só identificação, sem contatos
create or replace function app.payload_contribuinte_verificar(p_doc public.dfp_documentos) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare c public.dfp_conectores; s public.dfp_auto_sujeito;
begin
  c := app.cobranca_conector_ecidade(p_doc.tenant_id);
  select * into s from public.dfp_auto_sujeito x where x.documento_id = p_doc.id;
  if s.documento_id is null then return null; end if;
  return jsonb_build_object('schema', 'dfp.contribuinte.verificar/2',
    'sujeito_passivo', jsonb_build_object('natureza', s.natureza, 'nome', app.ecidade_nome(s.nome, 100), 'cpf_cnpj', s.cpf_cnpj,
                                          'inscricao_municipal', s.inscricao_municipal),
    'ecidade', jsonb_build_object('instit', c.config->'instit', 'id_usuario', c.config->'usuario_integracao'->'id_usuario'));
end $$;

-- ---------------------------------------------------------------------------------------------- 8. máquina de estados da cobrança
-- §2.10 + juridico §12.8. "Alcançável": o retorno do e-Cidade pode pular estados que a varredura não viu (ex.: inscrito e
-- ajuizado entre duas leituras), mas nunca voltar (estorno/reabertura é fase 2). Do SUSPENSO_JUDICIAL volta-se ao estado
-- anterior; do PARCELADO rompido (E8: termo anulado) também.
create or replace function app.cobranca_alcancavel(p_de text, p_para text, p_anterior text default null) returns boolean
language sql immutable set search_path = ''
as $$
  with recursive arestas(de, para) as (values
    ('AGUARDANDO', 'ENVIADO'), ('AGUARDANDO', 'LANCADO'), ('AGUARDANDO', 'EXTINTO'),
    ('ENVIADO', 'LANCADO'), ('ENVIADO', 'AGUARDANDO'), ('ENVIADO', 'EXTINTO'),
    ('LANCADO', 'PAGO'), ('LANCADO', 'PARCELADO'), ('LANCADO', 'COBRANCA_ADMINISTRATIVA'), ('LANCADO', 'DIVIDA_ATIVA'),
    ('LANCADO', 'EXTINTO'), ('LANCADO', 'SUSPENSO_JUDICIAL'),
    ('COBRANCA_ADMINISTRATIVA', 'DIVIDA_ATIVA'), ('COBRANCA_ADMINISTRATIVA', 'PARCELADO'), ('COBRANCA_ADMINISTRATIVA', 'PAGO'),
    ('COBRANCA_ADMINISTRATIVA', 'EXTINTO'), ('COBRANCA_ADMINISTRATIVA', 'SUSPENSO_JUDICIAL'),
    ('DIVIDA_ATIVA', 'PROTESTADO'), ('DIVIDA_ATIVA', 'EXECUCAO_FISCAL'), ('DIVIDA_ATIVA', 'PARCELADO'), ('DIVIDA_ATIVA', 'PAGO'),
    ('DIVIDA_ATIVA', 'EXTINTO'), ('DIVIDA_ATIVA', 'SUSPENSO_JUDICIAL'),
    ('PROTESTADO', 'EXECUCAO_FISCAL'), ('PROTESTADO', 'PARCELADO'), ('PROTESTADO', 'PAGO'), ('PROTESTADO', 'EXTINTO'), ('PROTESTADO', 'SUSPENSO_JUDICIAL'),
    ('EXECUCAO_FISCAL', 'PARCELADO'), ('EXECUCAO_FISCAL', 'PAGO'), ('EXECUCAO_FISCAL', 'EXTINTO'), ('EXECUCAO_FISCAL', 'SUSPENSO_JUDICIAL'),
    ('PARCELADO', 'PAGO'), ('PARCELADO', 'EXTINTO'), ('PARCELADO', 'SUSPENSO_JUDICIAL'),
    -- parcelamento de origem desconhecida (registro manual antigo): só para frente; com a origem conhecida, o rompido volta a ela
    -- (e segue o caminho dela) — nunca um atalho que regrida (execução fiscal → parcelado → dívida ativa)
    ('PARCELADO*', 'DIVIDA_ATIVA'), ('PARCELADO*', 'EXECUCAO_FISCAL')),
  base(estado) as (select case when p_de = 'PARCELADO' and p_anterior is null then 'PARCELADO*' else p_de end
                   union select p_anterior where p_de in ('SUSPENSO_JUDICIAL', 'PARCELADO') and p_anterior is not null),
  alc(estado, n) as (select b.estado, 0 from base b
                     union select a.para, x.n + 1 from alc x join arestas a on a.de = x.estado or (x.estado = 'PARCELADO*' and a.de = 'PARCELADO')
                     where x.n < 8)
  select p_para is not null and p_para is distinct from p_de
     and exists (select 1 from alc where alc.estado = p_para and (alc.n > 0 or alc.estado is distinct from p_de))
$$;

-- retenção LGPD vinculada à cobrança (L-09): suspensa enquanto houver cobrança; depois de PAGO/EXTINTO, 5 anos (Decreto 20.910)
create or replace function app.cobranca_retencao(p_documento_id text, p_tenant text, p_situacao text) returns void
language plpgsql security definer set search_path = ''
as $$ begin
  if p_situacao in ('PAGO', 'EXTINTO') then
    update public.dfp_entrega_pii p set retencao_suspensa = false,
           anonimizar_apos = greatest(p.anonimizar_apos, (app.hoje(p_tenant) + interval '5 years')::date)
     where p.entrega_id in (select e.id from public.dfp_entregas e where e.documento_id = p_documento_id) and p.anonimizado_em is null;
  elsif p_situacao in ('ENVIADO', 'LANCADO', 'COBRANCA_ADMINISTRATIVA', 'PARCELADO', 'DIVIDA_ATIVA', 'PROTESTADO', 'EXECUCAO_FISCAL', 'SUSPENSO_JUDICIAL') then
    update public.dfp_entrega_pii p set retencao_suspensa = true
     where p.entrega_id in (select e.id from public.dfp_entregas e where e.documento_id = p_documento_id) and not p.retencao_suspensa;
  end if;
end $$;

-- gancho do SEI (migração C, app.sei_enfileirar): andamento do fato da cobrança (a C sincroniza o processo pelo estado gravado,
-- inclusive a conclusão); nunca derruba a cobrança
create or replace function app.cobranca_sei(p_documento_id text, p_acao text, p_extra jsonb) returns text
language plpgsql security definer set search_path = ''
as $$
declare d public.dfp_documentos; v_n integer;
begin
  if to_regprocedure('app.sei_enfileirar(public.dfp_documentos,text,jsonb)') is null then return 'SEM_SEI'; end if;
  select * into d from public.dfp_documentos x where x.id = p_documento_id;
  begin
    execute 'select app.sei_enfileirar($1, $2, $3)' into v_n using d, p_acao, p_extra;
    return coalesce(v_n::text, '0');
  exception when others then
    raise warning 'DFP cobrança: andamento no SEI não enfileirado (%): %', p_documento_id, sqlerrm;
    return 'ERRO: ' || left(sqlerrm, 200);
  end;
end $$;

-- muda a situação da cobrança (única porta de escrita): valida a máquina, grava os campos, audita (documento.id), retenção, SEI
create or replace function app.cobranca_mudar(p_documento_id text, p_tenant text, p_para text, p_campos jsonb, p_origem text, p_por text)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare b public.dfp_auto_cobranca; v_de text; f jsonb := coalesce(p_campos, '{}'::jsonb); v_mudou boolean; v_ant text; v_sei text; v_txt text;
begin
  select * into b from public.dfp_auto_cobranca x where x.documento_id = p_documento_id and x.tenant_id = p_tenant for update;
  if b.documento_id is null then
    insert into public.dfp_auto_cobranca (documento_id, tenant_id, situacao, atualizado_por) values (p_documento_id, p_tenant, 'AGUARDANDO', left(p_por, 80))
    returning * into b;
  end if;
  v_de := b.situacao;
  v_mudou := p_para is distinct from v_de;
  if v_mudou and not app.cobranca_alcancavel(v_de, p_para, b.situacao_anterior) then
    raise exception 'DFP: transição da cobrança inválida: % → % (reabertura/estorno é ato próprio, fora desta versão)', v_de, p_para using errcode = '22023';
  end if;
  v_ant := case when v_mudou and p_para in ('SUSPENSO_JUDICIAL', 'PARCELADO') and v_de in ('LANCADO', 'COBRANCA_ADMINISTRATIVA', 'DIVIDA_ATIVA', 'PROTESTADO', 'EXECUCAO_FISCAL')
                then v_de when v_mudou and p_para not in ('SUSPENSO_JUDICIAL', 'PARCELADO') then null else b.situacao_anterior end;
  update public.dfp_auto_cobranca set situacao = p_para,
    situacao_anterior = v_ant,
    suspensao_origem = case when p_para = 'SUSPENSO_JUDICIAL'
                            then coalesce(case when v_mudou then case when p_origem = 'INTEGRACAO' then 'INTEGRACAO' else 'MANUAL' end end,
                                          suspensao_origem, case when p_origem = 'INTEGRACAO' then 'INTEGRACAO' else 'MANUAL' end) end,
    numpre = case when f ? 'numpre' then (f->>'numpre')::integer else numpre end,
    vencimento = case when f ? 'vencimento' then (f->>'vencimento')::date else vencimento end,
    valor_lancado = case when f ? 'valor_lancado' then (f->>'valor_lancado')::numeric else valor_lancado end,
    valor = case when f ? 'valor' then (f->>'valor')::numeric when f ? 'valor_lancado' then (f->>'valor_lancado')::numeric else valor end,
    valor_atualizado = case when f ? 'valor_atualizado' then (f->>'valor_atualizado')::numeric else valor_atualizado end,
    valor_atualizado_em = case when f ? 'valor_atualizado_em' then (f->>'valor_atualizado_em')::date else valor_atualizado_em end,
    divida = case when f ? 'divida' then nullif(f->'divida', 'null'::jsonb) else divida end,
    numero_cda = case when f ? 'numero_cda' then left(f->>'numero_cda', 60) else numero_cda end,
    data_cda = case when f ? 'data_cda' then (f->>'data_cda')::date else data_cda end,
    execucao = case when f ? 'execucao' then nullif(f->'execucao', 'null'::jsonb) else execucao end,
    parcelamento = case when f ? 'parcelamento' then nullif(f->'parcelamento', 'null'::jsonb) else parcelamento end,
    pagamento = case when f ? 'pagamento' then nullif(f->'pagamento', 'null'::jsonb) else pagamento end,
    cobranca_adm = case when f ? 'cobranca_adm' then nullif(f->'cobranca_adm', 'null'::jsonb) else cobranca_adm end,
    protesto = case when f ? 'protesto' then nullif(f->'protesto', 'null'::jsonb) else protesto end,
    bloqueado = case when f ? 'bloqueado' then coalesce((f->>'bloqueado')::boolean, false) else bloqueado end,
    extinto_motivo = case when p_para = 'EXTINTO' then coalesce(f->>'extinto_motivo', extinto_motivo) else null end,
    processo = case when f ? 'processo' then left(f->>'processo', 80) else processo end,
    data_referencia = case when f ? 'data_referencia' then (f->>'data_referencia')::date else data_referencia end,
    observacao = case when f ? 'observacao' then left(f->>'observacao', 1000) else observacao end,
    versao_externa = case when f ? 'versao_externa' then greatest(versao_externa, (f->>'versao_externa')::bigint) else versao_externa end,
    versao_constituicao = case when f ? 'versao_constituicao' then (f->>'versao_constituicao')::smallint else versao_constituicao end,
    conector_id = case when f ? 'conector_id' then f->>'conector_id' else conector_id end,
    cancelamento = case when f ? 'cancelamento' then nullif(f->'cancelamento', 'null'::jsonb) else cancelamento end,
    ultimo_erro = case when f ? 'ultimo_erro' then left(f->>'ultimo_erro', 1000) when v_mudou then null else ultimo_erro end,
    origem_atualizacao = case when p_origem = 'INTEGRACAO' then 'INTEGRACAO' else 'MANUAL' end,
    atualizado_por = left(coalesce(p_por, 'sistema'), 80), atualizado_em = now()
   where documento_id = b.documento_id;
  if v_mudou then
    perform app.auditar('COBRANCA_TRANSICAO', 'documento', p_documento_id, jsonb_build_object('de', v_de, 'para', p_para, 'origem', p_origem,
      'por', p_por, 'motivo', f->>'extinto_motivo'), p_tenant);
    perform app.cobranca_retencao(p_documento_id, p_tenant, p_para);
    v_txt := case p_para
      when 'LANCADO' then 'Lançado no tributário' || coalesce(': numpre ' || (f->>'numpre'), '')
      when 'DIVIDA_ATIVA' then 'Inscrito em dívida ativa' || coalesce(' nº ' || (f->'divida'->>'coddiv'), '') || coalesce(' em ' || (f->'divida'->>'dtinsc'), '')
      when 'EXECUCAO_FISCAL' then 'Execução fiscal ajuizada' || coalesce(': processo ' || (f->'execucao'->>'processo_foro'), '')
      when 'PAGO' then 'Multa paga' || coalesce(' em ' || (f->'pagamento'->>'data'), '')
      when 'EXTINTO' then 'Crédito extinto (' || coalesce(f->>'extinto_motivo', 'motivo não informado') || ')' end;
    if v_txt is not null and (p_para <> 'DIVIDA_ATIVA' or f->>'numero_cda' is not null or f ? 'divida') then
      v_sei := app.cobranca_sei(p_documento_id, 'andamento', jsonb_build_object('tipo', 'COBRANCA_' || p_para, 'texto', v_txt,
                                'referencia', p_para || ':' || coalesce(f->>'versao_externa', f->>'numpre', '0')));
    end if;
    -- (a conclusão do processo no SEI sai do estado gravado da cobrança, pela migração do SEI: nada a pedir aqui)
  end if;
  return jsonb_build_object('de', v_de, 'para', p_para, 'mudou', v_mudou);
end $$;

-- ---------------------------------------------------------------------------------------------- 9. envio ao e-Cidade
-- janela de lançamento (dias 1=segunda … 7=domingo; HH:MM no fuso do município)
create or replace function app.cobranca_na_janela(p_c public.dfp_conectores) returns boolean
language plpgsql stable security definer set search_path = ''
as $$
declare j jsonb := p_c.config->'janela_lancamento'; v_agora timestamp := now() at time zone app.fuso(p_c.tenant_id); v_h text;
begin
  if coalesce(jsonb_typeof(j), '') <> 'object' then return true; end if;
  v_h := to_char(v_agora, 'HH24:MI');
  return (coalesce(jsonb_typeof(j->'dias'), '') <> 'array' or (j->'dias') @> to_jsonb(extract(isodow from v_agora)::integer))
     and (coalesce(j->>'inicio', '00:00') <= v_h) and (v_h < coalesce(j->>'fim', '24:00'));
end $$;

-- envia o auto constituído: lançamento real (conector liberado: homologado + fora da simulação) → auto.definitivo v{versão};
-- conector em simulação → auto.simular (chave própria; uma por conteúdo); modo MANUAL → guia de implantação.
-- Devolve {status: ENVIADO | JA_ENVIADO | JA_LANCADO | SIMULACAO | SIMULACAO_JA_FEITA | MANUAL | REJEITADO | NAO_CONSTITUIDO | SEM_CONECTOR
--          | SEM_MODULO | NAO_ENFILEIRADO, ...}. Erros de dados: "DFP: CODIGO: …" (payload).
create or replace function app.cobranca_enviar(p_doc public.dfp_documentos, p_por text, p_manual boolean default false) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare c public.dfp_conectores; k public.dfp_auto_constituicao; b public.dfp_auto_cobranca; v_dados jsonb; v_chave text; e public.dfp_eventos_saida;
        v_id bigint; v_hash text; v_uuid uuid;
begin
  c := app.cobranca_conector_ecidade(p_doc.tenant_id);
  if c.id is null then return jsonb_build_object('status', 'SEM_CONECTOR'); end if;
  if not app.integracao_tem_modulo(c.tenant_id, 'ECIDADE') then return jsonb_build_object('status', 'SEM_MODULO'); end if;
  select * into k from public.dfp_auto_constituicao x where x.documento_id = p_doc.id and x.anulada_em is null;
  if k.documento_id is null then return jsonb_build_object('status', 'NAO_CONSTITUIDO'); end if;
  select * into b from public.dfp_auto_cobranca x where x.documento_id = p_doc.id for update;
  if b.situacao is not null and b.situacao not in ('AGUARDANDO', 'ENVIADO') then
    return jsonb_build_object('status', 'JA_LANCADO', 'situacao', b.situacao);
  end if;
  if exists (select 1 from public.dfp_integracao_vinculos v where v.documento_id = p_doc.id and v.tenant_id = p_doc.tenant_id
                and v.sistema = 'ECIDADE' and v.ativo) then
    return jsonb_build_object('status', 'JA_LANCADO', 'situacao', coalesce(b.situacao, 'LANCADO'));
  end if;
  if c.modo = 'MANUAL' then
    return jsonb_build_object('status', 'MANUAL', 'mensagem', 'modo manual: lance pela guia de implantação e informe o numpre na cobrança do auto');
  end if;
  v_dados := app.payload_auto_definitivo(p_doc, k.versao);
  if app.integracao_liberado_escrita(c.id) then
    v_chave := p_doc.tenant_id || ':' || p_doc.id || ':auto.definitivo:v' || k.versao;
    select * into e from public.dfp_eventos_saida x where x.conector_id = c.id and x.chave_idempotencia = v_chave;
    if e.id is not null then
      if e.status in ('PENDENTE', 'ENVIANDO', 'RESERVADO', 'ENTREGUE', 'INCERTO') then
        if b.situacao = 'AGUARDANDO' then
          perform app.cobranca_mudar(p_doc.id, p_doc.tenant_id, 'ENVIADO', jsonb_build_object('versao_constituicao', k.versao, 'conector_id', c.id), 'SISTEMA', p_por);
        end if;
        return jsonb_build_object('status', 'JA_ENVIADO', 'evento_uuid', e.evento_uuid, 'evento_status', e.status);
      elsif e.status = 'CONCLUIDO' then
        return jsonb_build_object('status', 'JA_LANCADO', 'evento_uuid', e.evento_uuid);
      elsif e.status = 'DESCARTADO' and p_manual then
        -- lançamento anterior descartado pelo administrador: a chefia relança numa versão nova (mesmos dados)
        k := app.auto_constituicao_substituir(p_doc.id, k.valor_definitivo, 'relançamento após descarte do envio anterior', p_por);
        return app.cobranca_enviar(p_doc, p_por, false);
      else
        return jsonb_build_object('status', 'REJEITADO', 'evento_uuid', e.evento_uuid, 'evento_status', e.status,
          'mensagem', 'o envio desta versão foi recusado ou descartado: use Regerar/Reenviar no painel da integração');
      end if;
    end if;
    v_id := app.integracao_enfileirar_conector(c.id, 'auto.definitivo', p_doc.id, v_chave, v_dados);
    if v_id is null then return jsonb_build_object('status', 'NAO_ENFILEIRADO', 'bloqueios', to_jsonb(app.integracao_bloqueios_operacao(c.id))); end if;
    select * into e from public.dfp_eventos_saida x where x.id = v_id;
    update public.dfp_auto_constituicao set payload_sha256 = e.payload_sha256 where documento_id = k.documento_id and versao = k.versao;
    perform app.cobranca_mudar(p_doc.id, p_doc.tenant_id, 'ENVIADO', jsonb_build_object('versao_constituicao', k.versao, 'conector_id', c.id,
      'vencimento', k.vencimento_pagamento, 'valor', k.valor_definitivo), 'SISTEMA', p_por);
    perform app.integracao_pendencia_resolver(p_doc.tenant_id, t.x, c.id, p_doc.id, coalesce(p_por, 'sistema'), jsonb_build_object('enviado', e.evento_uuid))
       from unnest(array['MAPA_AUSENTE', 'DADOS_INCOMPLETOS', 'CNPJ_ALFANUMERICO', 'VALOR_A_CONFIRMAR']) t(x);
    perform app.auditar('LANCAMENTO_SOLICITADO', 'documento', p_doc.id, jsonb_build_object('versao', k.versao, 'evento_uuid', e.evento_uuid,
      'conector', c.id, 'manual', p_manual, 'por', p_por, 'payload_sha256', e.payload_sha256), p_doc.tenant_id);
    return jsonb_build_object('status', 'ENVIADO', 'evento_id', v_id, 'evento_uuid', e.evento_uuid, 'versao', k.versao);
  end if;
  -- simulação (E3): não consome a chave do lançamento real; uma por conteúdo (a data do lançamento não conta)
  v_hash := md5((v_dados #- '{cobranca,data_lancamento}')::text);
  if b.simulacao->>'hash' = v_hash and not p_manual then
    return jsonb_build_object('status', 'SIMULACAO_JA_FEITA', 'simulacao', b.simulacao);
  end if;
  v_uuid := gen_random_uuid();
  v_id := app.integracao_enfileirar_conector(c.id, 'auto.simular', p_doc.id, p_doc.tenant_id || ':' || p_doc.id || ':auto.simular:' || v_uuid,
                                            jsonb_set(v_dados, '{ecidade,dry_run}', 'true'::jsonb));
  if v_id is null then return jsonb_build_object('status', 'NAO_ENFILEIRADO', 'bloqueios', to_jsonb(app.integracao_bloqueios_operacao(c.id))); end if;
  update public.dfp_auto_cobranca set simulacao = jsonb_build_object('hash', v_hash, 'situacao', 'ENFILEIRADA', 'enfileirada_em', now(),
         'evento_uuid', (select x.evento_uuid from public.dfp_eventos_saida x where x.id = v_id), 'versao', k.versao)
   where documento_id = p_doc.id;
  return jsonb_build_object('status', 'SIMULACAO', 'evento_id', v_id, 'bloqueios', to_jsonb(app.integracao_bloqueios_operacao(c.id)),
    'mensagem', 'conector em simulação: o lançamento real só sai depois da homologação (ata) com dry_run desligado');
end $$;

-- pede ao agente o cancelamento do débito lançado (versão vigente), ou abre a pendência quando não há canal
create or replace function app.cobranca_pedir_cancelamento(p_doc public.dfp_documentos, p_canc jsonb, p_por text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare c public.dfp_conectores; b public.dfp_auto_cobranca; v_id bigint; v_versao smallint; v_payload jsonb; v_chave text; e public.dfp_eventos_saida;
begin
  c := app.cobranca_conector_ecidade(p_doc.tenant_id);
  select * into b from public.dfp_auto_cobranca x where x.documento_id = p_doc.id;
  v_versao := coalesce(b.versao_constituicao, (p_canc->>'versao')::smallint);
  if c.id is null or c.modo = 'MANUAL' or b.numpre is null then
    perform app.integracao_pendencia_abrir(p_doc.tenant_id, 'CANCELAR_NO_TRIBUTARIO',
      'Cancele no tributário o débito do auto ' || p_doc.numero_doc || coalesce(' (numpre ' || b.numpre || ')', '') || ': ' || coalesce(p_canc->>'motivo', ''),
      c.id, p_doc.id, null, p_canc->>'motivo', p_canc);
    return jsonb_build_object('acao', 'PENDENCIA_MANUAL');
  end if;
  v_payload := app.payload_auto_cancelamento(p_doc, v_versao, p_canc->>'motivo', p_canc->>'texto', p_canc->>'documento_sei', b.numpre);
  v_chave := p_doc.tenant_id || ':' || p_doc.id || ':auto.cancelamento_solicitado:v' || v_versao;
  select * into e from public.dfp_eventos_saida x where x.conector_id = c.id and x.chave_idempotencia = v_chave;
  if e.id is not null then
    return jsonb_build_object('acao', 'JA_SOLICITADO', 'evento_uuid', e.evento_uuid, 'evento_status', e.status);
  end if;
  v_id := app.integracao_enfileirar_conector(c.id, 'auto.cancelamento_solicitado', p_doc.id, v_chave, v_payload);
  if v_id is null then
    perform app.integracao_pendencia_abrir(p_doc.tenant_id, 'CANCELAR_NO_TRIBUTARIO',
      'O cancelamento não pôde ser enviado ao e-Cidade (' || array_to_string(app.integracao_bloqueios_operacao(c.id), '; ') || '): cancele na tela do e-Cidade',
      c.id, p_doc.id, null, p_canc->>'motivo', p_canc);
    return jsonb_build_object('acao', 'PENDENCIA_MANUAL');
  end if;
  update public.dfp_auto_cobranca set cancelamento = p_canc || jsonb_build_object('estado', 'SOLICITADO', 'evento_id', v_id, 'versao', v_versao)
   where documento_id = p_doc.id;
  perform app.auditar('COBRANCA_CANCELAMENTO_SOLICITADO', 'documento', p_doc.id, p_canc || jsonb_build_object('evento_id', v_id, 'versao', v_versao),
    p_doc.tenant_id);
  return jsonb_build_object('acao', 'SOLICITADO', 'evento_id', v_id);
end $$;

-- conclui localmente o cancelamento de algo que nunca chegou ao e-Cidade (descarte ou retorno "não encontrado"): anulação → a
-- constituição é anulada e a cobrança EXTINTO (anulação administrativa); redução → nova versão com o valor novo
create or replace function app.cobranca_concluir_sem_debito(p_doc public.dfp_documentos, p_canc jsonb, p_por text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare b public.dfp_auto_cobranca; n public.dfp_auto_constituicao; v_env jsonb;
begin
  select * into b from public.dfp_auto_cobranca x where x.documento_id = p_doc.id for update;
  if (p_canc->>'novo_valor') is not null then
    n := app.auto_constituicao_substituir(p_doc.id, (p_canc->>'novo_valor')::numeric, p_canc->>'motivo', p_por);
    update public.dfp_auto_cobranca set cancelamento = p_canc || jsonb_build_object('estado', 'CONCLUIDO', 'concluido_em', now(), 'sem_debito', true)
     where documento_id = p_doc.id;
    v_env := app.cobranca_enviar(p_doc, p_por, false);
    return jsonb_build_object('acao', 'SUBSTITUIDO', 'versao', n.versao, 'envio', v_env);
  end if;
  perform app.auto_constituicao_anular(p_doc.id, coalesce(p_canc->>'motivo', 'anulação'), p_por);
  if b.documento_id is not null and b.situacao in ('AGUARDANDO', 'ENVIADO') then
    perform app.cobranca_mudar(p_doc.id, p_doc.tenant_id, 'EXTINTO', jsonb_build_object('extinto_motivo', 'ANULACAO_ADMINISTRATIVA',
      'cancelamento', p_canc || jsonb_build_object('estado', 'CONCLUIDO', 'concluido_em', now(), 'sem_debito', true)), 'SISTEMA', p_por);
  end if;
  return jsonb_build_object('acao', 'ANULADO_SEM_DEBITO');
end $$;

-- cancelamento/redução depois da constituição (§3.6): p_motivo ∈ RECURSO_PROCEDENTE | REVISAO_ART65 | DECISAO_JUDICIAL | ERRO_MATERIAL |
-- SUBSTITUICAO_VALOR (com p_novo_valor). Devolve {acao}: NENHUMA | DESCARTADO/ANULADO_SEM_DEBITO | SUBSTITUIDO | AGUARDA_RETORNO |
-- SOLICITADO | PENDENCIA_MANUAL | BLOQUEADO_PAGO | PROCURADORIA
create or replace function app.cobranca_cancelar(p_doc public.dfp_documentos, p_motivo text, p_novo_valor numeric default null,
  p_texto text default null, p_documento_sei text default null, p_por text default 'sistema') returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare k public.dfp_auto_constituicao; b public.dfp_auto_cobranca; c public.dfp_conectores; v_canc jsonb; v_em_voo boolean; n integer;
begin
  perform pg_advisory_xact_lock(hashtext('dfp:constituicao:' || p_doc.id));
  select * into k from public.dfp_auto_constituicao x where x.documento_id = p_doc.id and x.anulada_em is null;
  select * into b from public.dfp_auto_cobranca x where x.documento_id = p_doc.id and x.tenant_id = p_doc.tenant_id for update;
  if k.documento_id is null and (b.documento_id is null or b.situacao in ('AGUARDANDO', 'EXTINTO')) then
    return jsonb_build_object('acao', 'NENHUMA', 'mensagem', 'auto sem constituição/cobrança: nada a cancelar no tributário');
  end if;
  v_canc := jsonb_strip_nulls(jsonb_build_object('motivo', upper(p_motivo), 'novo_valor', p_novo_valor, 'texto', left(p_texto, 2000),
              'documento_sei', left(p_documento_sei, 80), 'solicitado_em', now(), 'por', p_por, 'versao', coalesce(b.versao_constituicao, k.versao)));
  c := app.cobranca_conector_ecidade(p_doc.tenant_id);
  if b.documento_id is null or b.situacao in ('AGUARDANDO', 'ENVIADO') then
    -- o lançamento já foi puxado pelo agente (pode estar sendo gravado agora): espera o retorno e cancela depois
    v_em_voo := exists (select 1 from public.dfp_eventos_saida e where e.conector_id = c.id and e.entidade_id = p_doc.id
                          and e.evento_tipo = 'auto.definitivo' and (e.status in ('RESERVADO', 'ENTREGUE', 'INCERTO') or (e.status = 'PENDENTE' and e.entregas > 0)));
    if v_em_voo then
      update public.dfp_auto_cobranca set cancelamento = v_canc || jsonb_build_object('estado', 'AGUARDANDO_RETORNO') where documento_id = p_doc.id;
      perform app.auditar('COBRANCA_CANCELAMENTO_SOLICITADO', 'documento', p_doc.id, v_canc || jsonb_build_object('estado', 'AGUARDANDO_RETORNO'), p_doc.tenant_id);
      return jsonb_build_object('acao', 'AGUARDA_RETORNO', 'mensagem', 'o lançamento já foi entregue ao agente: o cancelamento sai assim que o e-Cidade responder');
    end if;
    -- legado 2.13: a multa foi a um conector do tributário (push v1) — o cancelamento é manual lá
    if b.situacao = 'ENVIADO' and not exists (select 1 from public.dfp_eventos_saida e where e.conector_id = c.id and e.entidade_id = p_doc.id
                                                 and e.evento_tipo = 'auto.definitivo') then
      perform app.integracao_pendencia_abrir(p_doc.tenant_id, 'CANCELAR_NO_TRIBUTARIO',
        'A multa do auto ' || p_doc.numero_doc || ' foi enviada ao sistema tributário: cancele lá (' || upper(p_motivo) || ') e registre a situação',
        c.id, p_doc.id, null, upper(p_motivo), v_canc);
      update public.dfp_auto_cobranca set cancelamento = v_canc || jsonb_build_object('estado', 'MANUAL') where documento_id = p_doc.id;
      return jsonb_build_object('acao', 'PENDENCIA_MANUAL');
    end if;
    -- nada saiu: descarta o que estava na fila
    update public.dfp_eventos_saida e set status = 'DESCARTADO', concluido_em = now(), reservado_em = null, atualizado_em = now(),
           ultimo_erro = left('descartado: ' || upper(p_motivo) || ' antes do envio ao e-Cidade', 500)
     where e.tenant_id = p_doc.tenant_id and e.entidade_id = p_doc.id and e.evento_tipo in ('auto.definitivo', 'auto.simular')
       and e.conector_id in (select x.id from public.dfp_conectores x where x.tenant_id = p_doc.tenant_id and x.sistema = 'ECIDADE')
       and (e.status in ('REJEITADO', 'DEAD_LETTER') or (e.status = 'PENDENTE' and e.entregas = 0));
    get diagnostics n = row_count;
    return app.cobranca_concluir_sem_debito(p_doc, v_canc, p_por) || jsonb_build_object('descartados', n);
  end if;
  if b.situacao = 'LANCADO' then
    return app.cobranca_pedir_cancelamento(p_doc, v_canc, p_por);
  end if;
  if b.situacao = 'PAGO' then
    perform app.integracao_pendencia_abrir(p_doc.tenant_id, 'CANCELAMENTO_BLOQUEADO',
      'Auto ' || p_doc.numero_doc || ' anulado/reduzido depois do pagamento (' || upper(p_motivo) || '): restituição é rito próprio da Fazenda',
      c.id, p_doc.id, null, 'CANCELAMENTO_BLOQUEADO_PAGO', v_canc);
    update public.dfp_auto_cobranca set cancelamento = v_canc || jsonb_build_object('estado', 'BLOQUEADO_PAGO') where documento_id = p_doc.id;
    return jsonb_build_object('acao', 'BLOQUEADO_PAGO');
  end if;
  if b.situacao = 'EXTINTO' then return jsonb_build_object('acao', 'NENHUMA'); end if;
  -- parcelado, cobrança administrativa, dívida ativa, protesto, execução, suspensão: ato da Procuradoria (LEF art. 2º §3º; G-08)
  perform app.integracao_pendencia_abrir(p_doc.tenant_id, 'REQUER_ATO_PROCURADORIA',
    'Ofício à Procuradoria: o auto ' || p_doc.numero_doc || ' foi ' || case when p_novo_valor is null then 'anulado' else 'reduzido para R$ ' || translate(to_char(p_novo_valor, 'FM999,999,990.00'), ',.', '.,') end
    || ' (' || upper(p_motivo) || coalesce(', ' || p_documento_sei, '') || ') e o débito está em ' || b.situacao
    || coalesce(' (dívida ' || (b.divida->>'coddiv') || ')', '') || coalesce(', CDA ' || b.numero_cda, '') || ': anular/substituir a inscrição é ato do órgão competente.',
    c.id, p_doc.id, null, 'REQUER_ATO_PROCURADORIA', v_canc || jsonb_build_object('situacao', b.situacao));
  update public.dfp_auto_cobranca set cancelamento = v_canc || jsonb_build_object('estado', 'PROCURADORIA') where documento_id = p_doc.id;
  return jsonb_build_object('acao', 'PROCURADORIA');
end $$;

-- ---------------------------------------------------------------------------------------------- 10. rotina (pg_cron, 15 min)
-- §3.4/§5.7: para cada município com conector do e-Cidade ativo: (1) constitui os autos definitivos (sem impedimento); (2) com
-- lancamento_automatico e dentro da janela, envia (real só homologado — E3; senão simulação); (3) atualiza a data do lançamento
-- dos envios ainda não entregues (E15); (4) reconciliação diária depois de reconciliacao_hora. Cada documento isolado.
create or replace function app.cobranca_rotina(p_tenant text default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare c public.dfp_conectores; d public.dfp_documentos; r jsonb; v_hoje date; v_cfg jsonb; v_res jsonb := '{}'::jsonb;
        n_const integer := 0; n_env integer := 0; n_sim integer := 0; n_pend integer := 0; n_atual integer := 0; n_rec integer := 0; v_err jsonb := '[]'::jsonb;
        v_cod text; e record; v_auto boolean; v_itens jsonb; v_lote integer; v_hora text;
begin
  for c in select x.* from public.dfp_conectores x
            where x.sistema = 'ECIDADE' and x.ativo and (p_tenant is null or x.tenant_id = p_tenant)
              and app.integracao_tem_modulo(x.tenant_id, 'ECIDADE') order by x.tenant_id loop
    v_hoje := app.hoje(c.tenant_id);
    v_auto := coalesce(app.integracao_bool(c.config->'lancamento_automatico', 'lancamento_automatico'), false);
    -- 1. constituição dos definitivos (sem lançamento legado, sem cobrança em andamento)
    for d in select o.* from public.dfp_documentos o
              where o.tenant_id = c.tenant_id and o.tipo = 'AUTO DE INFRAÇÃO' and o.status_doc not in ('CANCELADO', 'RETIFICADO', 'RASCUNHO')
                and not exists (select 1 from public.dfp_auto_constituicao k where k.documento_id = o.id and k.anulada_em is null)
                and not exists (select 1 from public.dfp_auto_cobranca b where b.documento_id = o.id and b.situacao <> 'AGUARDANDO')
                and ((o.prazo_vencimento is not null and o.prazo_vencimento < v_hoje)
                     or exists (select 1 from public.dfp_contencioso x where x.documento_id = o.id and x.status <> 'EM_ANALISE'))
                and not exists (select 1 from public.dfp_contencioso x where x.documento_id = o.id and x.status = 'EM_ANALISE')
                -- impedido/pendente: a chefia resolve (a confirmação reprocessa na hora); a rotina reavalia uma vez por dia
                and not exists (select 1 from public.dfp_integracao_pendencias p where p.documento_id = o.id and p.tenant_id = o.tenant_id
                                  and p.status = 'ABERTA' and p.tipo in ('VALOR_A_CONFIRMAR', 'AUTO_NAO_CONSTITUIVEL', 'DADOS_INCOMPLETOS')
                                  and p.atualizado_em > now() - interval '24 hours')
              order by o.emitido_em desc limit 500 loop
      begin
        if app.auto_lancado(d.id, d.tenant_id) then continue; end if;
        r := app.constituir_definitivo_det(d, 'rotina', true);
        if r->>'status' = 'CONSTITUIDO' then n_const := n_const + 1; elsif r->>'status' in ('PENDENCIA', 'BLOQUEADO') then n_pend := n_pend + 1; end if;
      exception when others then
        v_err := v_err || jsonb_build_array(jsonb_build_object('documento', d.id, 'etapa', 'constituicao', 'erro', left(sqlerrm, 300)));
      end;
    end loop;
    -- 2. envio automático (ou simulação) dos constituídos que aguardam
    if c.modo <> 'MANUAL' and (v_auto or app.integracao_dry_run(c)) and app.cobranca_na_janela(c) then
      for d in select o.* from public.dfp_documentos o join public.dfp_auto_cobranca b on b.documento_id = o.id
                where o.tenant_id = c.tenant_id and b.situacao = 'AGUARDANDO' and o.status_doc not in ('CANCELADO', 'RETIFICADO')
                  and exists (select 1 from public.dfp_auto_constituicao k where k.documento_id = o.id and k.anulada_em is null)
                  and not exists (select 1 from public.dfp_eventos_saida es where es.conector_id = c.id and es.entidade_id = o.id
                                    and es.evento_tipo = 'auto.definitivo' and es.chave_idempotencia = o.tenant_id || ':' || o.id || ':auto.definitivo:v' || b.versao_constituicao)
                order by b.atualizado_em limit 200 loop
        begin
          if not v_auto and app.integracao_liberado_escrita(c.id) then continue; end if;   -- real só com lancamento_automatico
          r := app.cobranca_enviar(d, 'rotina', false);
          if r->>'status' = 'ENVIADO' then n_env := n_env + 1; elsif r->>'status' = 'SIMULACAO' then n_sim := n_sim + 1; end if;
        exception when others then
          v_cod := coalesce(app.cobranca_codigo_erro(sqlerrm), 'ERRO_INTERNO');
          if v_cod <> 'ERRO_INTERNO' then
            perform app.integracao_pendencia_abrir(d.tenant_id, app.integracao_pendencia_do_codigo(v_cod, 'ECIDADE'),
              regexp_replace(sqlerrm, '^DFP: [A-Z0-9_]+: ', ''), c.id, d.id, null, v_cod, jsonb_build_object('etapa', 'payload'));
            n_pend := n_pend + 1;
          else
            v_err := v_err || jsonb_build_array(jsonb_build_object('documento', d.id, 'etapa', 'envio', 'erro', left(sqlerrm, 300)));
          end if;
        end;
      end loop;
    end if;
    -- 3. E15: envio ainda não entregue leva a data do lançamento de hoje (a do dia do enfileiramento ficaria velha)
    for e in select x.id, x.entidade_id, x.payload from public.dfp_eventos_saida x
              where x.conector_id = c.id and x.evento_tipo = 'auto.definitivo' and x.status = 'PENDENTE' and x.entregas = 0 and x.expurgado_em is null
                and coalesce(x.payload->'cobranca'->>'data_lancamento', '') <> v_hoje::text limit 200 loop
      update public.dfp_eventos_saida set payload = jsonb_set(e.payload, '{cobranca,data_lancamento}', to_jsonb(v_hoje::text)), atualizado_em = now()
       where id = e.id;
      n_atual := n_atual + 1;
    end loop;
    -- 4. reconciliação diária (lotes de 500 vínculos ativos não terminais)
    v_hora := coalesce(nullif(c.config->>'reconciliacao_hora', ''), '02:30');
    if c.modo in ('PULL', 'PUSH') and to_char(now() at time zone app.fuso(c.tenant_id), 'HH24:MI') >= v_hora
       and not exists (select 1 from public.dfp_eventos_saida x where x.conector_id = c.id and x.evento_tipo = 'ecidade.reconciliacao_solicitada'
                         and x.chave_idempotencia like c.tenant_id || '::ecidade.reconciliacao:' || v_hoje || '%') then
      v_lote := 0;
      for v_itens in select jsonb_agg(jsonb_build_object('documento_id', z.documento_id, 'numpre', z.chave_externa::integer, 'versao_externa', z.versao_externa))
                       from (select v.documento_id, v.chave_externa, v.versao_externa, (row_number() over (order by v.id) - 1) / 500 as lote
                               from public.dfp_integracao_vinculos v
                              where v.conector_id = c.id and v.ativo and v.sistema = 'ECIDADE' and v.chave_externa ~ '^[0-9]{1,10}$'
                                and coalesce(v.situacao_externa, '') not in ('PAGO', 'EXTINTO')) z
                      group by z.lote order by z.lote loop
        v_lote := v_lote + 1;
        if app.integracao_enfileirar_conector(c.id, 'ecidade.reconciliacao_solicitada', null,
             c.tenant_id || '::ecidade.reconciliacao:' || v_hoje || ':' || v_lote, jsonb_build_object('itens', v_itens, 'lote', v_lote)) is not null then
          n_rec := n_rec + 1;
        end if;
      end loop;
      if v_lote = 0 then   -- sem vínculos: a reconciliação ainda procura débitos com marcador lançados à mão (SO_NO_ECIDADE)
        if app.integracao_enfileirar_conector(c.id, 'ecidade.reconciliacao_solicitada', null, c.tenant_id || '::ecidade.reconciliacao:' || v_hoje || ':1',
             jsonb_build_object('itens', '[]'::jsonb, 'lote', 1)) is not null then n_rec := n_rec + 1; end if;
      end if;
    end if;
  end loop;
  return jsonb_build_object('constituidos', n_const, 'enviados', n_env, 'simulados', n_sim, 'pendencias', n_pend,
    'datas_atualizadas', n_atual, 'reconciliacoes', n_rec, 'erros', v_err);
end $$;

-- ---------------------------------------------------------------------------------------------- 11. retornos do e-Cidade
-- conferência do de-para com o diagnóstico do agente (E5/E31, lado DFP): procdiver autorizada, tipo Diversos (k03_tipo 7),
-- procedência da dívida NÃO tributária (v03_tributaria 2), não é de cobrança administrativa, dentro da validade, receita
-- exclusiva (o caminho em lote pega a 1ª procdiver da receita) e códigos esperados iguais aos do e-Cidade
create or replace function app.ecidade_conferir_mapa(p_c public.dfp_conectores, p_diag jsonb) returns integer
language plpgsql security definer set search_path = ''
as $$
declare m record; p jsonb; v_prob jsonb := '[]'::jsonb; v_aut jsonb; v_lista jsonb; v_msg text; v_hoje date := app.hoje(p_c.tenant_id); n integer;
begin
  v_lista := case when jsonb_typeof(p_diag->'procdivers') = 'array' then p_diag->'procdivers' end;
  v_aut := case when jsonb_typeof(p_diag->'procdivers_autorizadas') = 'array' then p_diag->'procdivers_autorizadas' end;
  if v_lista is null and v_aut is null then return null; end if;   -- diagnóstico sem as listas: nada a conferir
  for m in select x.* from public.dfp_ecidade_mapa_infracao x where x.conector_id = p_c.id and x.ativo and x.procdiver is not null
              and (x.vigencia_fim is null or x.vigencia_fim >= v_hoje) loop
    v_msg := null;
    if v_aut is not null and not exists (select 1 from jsonb_array_elements(v_aut) a where (a->>'procdiver') = m.procdiver::text and coalesce(a->>'ok', 'true') = 'true') then
      v_msg := 'procdiver ' || m.procdiver || ' não autorizada (ou inválida) no e-Cidade (procdiver_permitidas do DBA)';
    end if;
    if v_lista is not null then
      select a into p from jsonb_array_elements(v_lista) a where (a->>'dv09_procdiver') = m.procdiver::text limit 1;
      if p is null then v_msg := coalesce(v_msg, 'procdiver ' || m.procdiver || ' não existe na instituição');
      else
        if coalesce(p->>'k03_tipo', '') <> '7' then v_msg := coalesce(v_msg, 'procdiver ' || m.procdiver || ': tipo de débito não é Diversos (k03_tipo ≠ 7)'); end if;
        if coalesce(p->>'v03_tributaria', '') <> '2' then v_msg := coalesce(v_msg, 'procdiver ' || m.procdiver || ': procedência da dívida tributária ou ausente (a multa exige v03_tributaria = 2)'); end if;
        if coalesce(p->>'dv09_cobranca', 'false') = 'true' then v_msg := coalesce(v_msg, 'procdiver ' || m.procdiver || ': é de cobrança administrativa'); end if;
        if coalesce(p->>'dv09_dtlimite', '') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}' and (p->>'dv09_dtlimite')::date < v_hoje then
          v_msg := coalesce(v_msg, 'procdiver ' || m.procdiver || ': vencida (dv09_dtlimite)'); end if;
        select count(*) into n from jsonb_array_elements(v_lista) a where (a->>'dv09_receit') = (p->>'dv09_receit');
        if n > 1 then v_msg := coalesce(v_msg, 'procdiver ' || m.procdiver || ': receita ' || (p->>'dv09_receit') || ' compartilhada por ' || n || ' procedências (E5)'); end if;
        if (m.receita_esperada is not null and (p->>'dv09_receit') is distinct from m.receita_esperada::text)
           or (m.historico_esperado is not null and (p->>'dv09_hist') is distinct from m.historico_esperado::text)
           or (m.tipo_debito_esperado is not null and (p->>'dv09_tipo') is distinct from m.tipo_debito_esperado::text)
           or (m.proced_divida_esperada is not null and (p->>'dv09_proced') is distinct from m.proced_divida_esperada::text) then
          v_msg := coalesce(v_msg, 'procdiver ' || m.procdiver || ': receita/histórico/tipo/procedência diferentes do esperado no de-para');
        end if;
      end if;
    end if;
    if v_msg is not null then v_prob := v_prob || jsonb_build_array(jsonb_build_object('mapa_id', m.id, 'chave', m.chave_infracao, 'problema', v_msg)); end if;
  end loop;
  if jsonb_array_length(v_prob) > 0 then
    perform app.integracao_pendencia_abrir(p_c.tenant_id, 'MAPA_INCOMPATIVEL',
      'De-para incompatível com o e-Cidade: ' || (select string_agg(x->>'problema', '; ') from jsonb_array_elements(v_prob) x),
      p_c.id, null, null, 'MAPA_INCOMPATIVEL', jsonb_build_object('problemas', v_prob));
  else
    perform app.integracao_pendencia_resolver(p_c.tenant_id, 'MAPA_INCOMPATIVEL', p_c.id, null, 'integracao', '{"diagnostico": "ok"}'::jsonb);
  end if;
  if exists (select 1 from jsonb_array_elements(case when jsonb_typeof(p_diag->'avisos') = 'array' then p_diag->'avisos' else '[]'::jsonb end) a
              where coalesce(a->>'codigo', a #>> '{}') = 'PROCEDENCIA_DIVIDA_MANUAL') then
    perform app.integracao_pendencia_abrir(p_c.tenant_id, 'PROCEDENCIA_DIVIDA_MANUAL',
      'Esta versão do e-Cidade não vincula receita e procedência: a inscrição em dívida segue o procedimento manual assinado pela Fazenda',
      p_c.id, null, null, 'PROCEDENCIA_DIVIDA_MANUAL', '{}'::jsonb);
  end if;
  return jsonb_array_length(v_prob);
end $$;

-- pendências que o agente aponta na situação do débito (E4 TITULAR_ALTERADO, E5 PROCEDENCIA_DIVIDA_INCOMPATIVEL) e avisos (E9)
create or replace function app.ecidade_pendencias_situacao(p_c public.dfp_conectores, p_doc text, p_dados jsonb) returns void
language plpgsql security definer set search_path = ''
as $$
declare p jsonb; v_cod text;
begin
  for p in select x from jsonb_array_elements(case when jsonb_typeof(p_dados->'pendencias') = 'array' then p_dados->'pendencias' else '[]'::jsonb end) x loop
    v_cod := upper(coalesce(p->>'codigo', ''));
    if v_cod = 'TITULAR_ALTERADO' then
      perform app.integracao_pendencia_abrir(p_c.tenant_id, 'TITULAR_ALTERADO',
        'O débito passou a outro titular no e-Cidade (CGM ' || coalesce(p->>'numcgm_autuado', '?') || ' → ' || coalesce(p->>'numcgm_atual', '?')
        || '): a multa é pessoal do autuado — não inscrever contra o novo titular', p_c.id, p_doc, null, v_cod, p);
    elsif v_cod = 'PROCEDENCIA_DIVIDA_INCOMPATIVEL' then
      perform app.integracao_pendencia_abrir(p_c.tenant_id, 'PROCEDENCIA_DIVIDA_INCOMPATIVEL',
        'Ofício à Procuradoria: a multa (crédito não tributário) foi inscrita sob a procedência ' || coalesce(p->>'proced', '?')
        || ' (tributária): a CDA sairia com natureza e fundamento errados (LEF art. 2º §5º III) — retificar a inscrição.', p_c.id, p_doc, null, v_cod, p);
    elsif v_cod <> '' and exists (select 1 from public.dfp_integracao_pendencia_tipos t where t.tipo = v_cod) then
      perform app.integracao_pendencia_abrir(p_c.tenant_id, v_cod,
        coalesce(app.integracao_texto_usuario(p->>'mensagem'), (select t.titulo from public.dfp_integracao_pendencia_tipos t where t.tipo = v_cod)),
        p_c.id, p_doc, null, v_cod, p);
    end if;
  end loop;
  if exists (select 1 from jsonb_array_elements(case when jsonb_typeof(p_dados->'avisos') = 'array' then p_dados->'avisos' else '[]'::jsonb end) a
              where coalesce(a->>'codigo', a #>> '{}') like 'CALCULO_INDISPONIVEL%') then
    perform app.integracao_pendencia_abrir(p_c.tenant_id, 'CALCULO_INDISPONIVEL',
      'O e-Cidade não conseguiu calcular o valor atualizado (fc_calcula): o valor fica indisponível até o próximo cálculo válido',
      p_c.id, p_doc, null, 'CALCULO_INDISPONIVEL', jsonb_build_object('avisos', p_dados->'avisos'));
  elsif jsonb_typeof(p_dados->'valor_atualizado') = 'object' then
    perform app.integracao_pendencia_resolver(p_c.tenant_id, 'CALCULO_INDISPONIVEL', p_c.id, p_doc, 'integracao', '{}'::jsonb);
  end if;
end $$;

-- aplicador dos retornos do e-Cidade (§2.9/§2.10/§3.5). Recebe o ENVELOPE completo já validado pela base (dados em
-- p_payload->'dados'). A base já registrou diagnóstico/reconciliação, marcou o evento de origem e abre a pendência pelo código;
-- aqui ficam a cobrança, os vínculos, o cache do contribuinte e as pendências de domínio. Erro → REJEITADO (reaplicável).
-- DEFEITO-J-2 (ponta a ponta): o débito lançado à mão (achado pelo marcador [DFP:id] quando o lançamento automático foi recusado com
-- DUPLICIDADE_SUSPEITA) acabou de ser vinculado pelo agente (fc_vincular_lancamento_manual conferiu o marcador). A recusa fica superada:
--   · o auto.definitivo da MESMA versão recusado com DUPLICIDADE_SUSPEITA → DESCARTADO ("superado: débito lançado à mão e vinculado") —
--     sai do painel de problemas; nada é reenviado (o débito existe e está vinculado);
--   · a pendência DUPLICIDADE_SUSPEITA dessa recusa → RESOLVIDA (automática).
-- Só quando o débito que o pacote achou é o numpre vinculado (ou o pacote não o informou). Continuam abertas: recusa que achou OUTRO
-- numpre, pendência de "dois débitos para a mesma versão" (numpre_recebido) e a de numpre já vinculado a outro auto.
create or replace function app.ecidade_vinculo_manual_superar_recusa(p_c public.dfp_conectores, p_doc public.dfp_documentos, p_versao smallint,
  p_numpre integer, p_por text) returns integer
language plpgsql security definer set search_path = ''
as $$
declare r record; v_ids bigint[] := '{}'; n integer := 0;
begin
  for r in select e.id, x.payload->'dados'->'detalhe'->>'numpre' as numpre_achado
             from public.dfp_eventos_saida e
             left join lateral (select y.payload from public.dfp_eventos_entrada y
                                 where y.conector_id = e.conector_id and y.em_resposta_a = e.evento_uuid and y.evento_tipo = 'ecidade.lancamento_rejeitado'
                                 order by y.id desc limit 1) x on true
            where e.conector_id = p_c.id and e.entidade_id = p_doc.id and e.evento_tipo = 'auto.definitivo' and e.status = 'REJEITADO'
              and e.resposta->>'codigo' = 'DUPLICIDADE_SUSPEITA'
              and coalesce(case when (e.payload->>'versao_constituicao') ~ '^[0-9]{1,3}$' then (e.payload->>'versao_constituicao')::smallint end,
                           case when substring(e.chave_idempotencia from ':auto[.]definitivo:v([0-9]{1,3})$') is not null
                                then substring(e.chave_idempotencia from ':auto[.]definitivo:v([0-9]{1,3})$')::smallint end,
                           p_versao) = p_versao
            for update of e loop
    if r.numpre_achado is not null and r.numpre_achado <> p_numpre::text then continue; end if;   -- o pacote achou OUTRO débito
    update public.dfp_eventos_saida set status = 'DESCARTADO', concluido_em = now(), atualizado_em = now(),
           ultimo_erro = left('superado: débito lançado à mão e vinculado (numpre ' || p_numpre || ')', 500),
           resposta = coalesce(resposta, '{}'::jsonb) || jsonb_build_object('superado_por', 'VINCULO_MANUAL', 'numpre', p_numpre)
     where id = r.id;
    v_ids := v_ids || r.id;
  end loop;
  if cardinality(v_ids) = 0 then return 0; end if;
  update public.dfp_integracao_pendencias p set status = 'RESOLVIDA', resolvida_em = now(), resolvida_por = left(coalesce(p_por, 'integracao'), 80),
         atualizado_em = now(),
         resolucao = jsonb_build_object('automatica', true, 'motivo', 'débito lançado à mão e vinculado pelo agente', 'numpre', p_numpre)
   where p.tenant_id = p_c.tenant_id and p.conector_id = p_c.id and p.documento_id = p_doc.id and p.tipo = 'DUPLICIDADE_SUSPEITA'
     and p.status = 'ABERTA' and not (p.detalhe ? 'numpre_recebido') and not (p.detalhe ? 'numpre_vinculado')
     and (p.evento_saida_id = any (v_ids) or exists (select 1 from unnest(v_ids) i where p.detalhe->'eventos' @> to_jsonb(i)))
     and (p.detalhe->>'numpre' is null or p.detalhe->>'numpre' = p_numpre::text);
  get diagnostics n = row_count;
  perform app.auditar('INTEGRACAO_RECUSA_SUPERADA', 'documento', p_doc.id, jsonb_build_object('conector', p_c.id, 'eventos', to_jsonb(v_ids),
    'numpre', p_numpre, 'pendencias_resolvidas', n, 'por', p_por), p_doc.tenant_id);
  return cardinality(v_ids);
end $$;

create or replace function app.integracao_aplicar_ecidade(p_conector text, p_tipo text, p_entidade text, p_payload jsonb) returns text
language plpgsql security definer set search_path = ''
as $$
declare c public.dfp_conectores; d jsonb; s public.dfp_eventos_saida; v_doc public.dfp_documentos; v_resp uuid; v_vext bigint;
        b public.dfp_auto_cobranca; vi public.dfp_integracao_vinculos; k public.dfp_auto_constituicao; v_numpre integer; v_versao smallint;
        v_sit text; v_de text; v_campos jsonb; v_docn text; v_cs text; v_por text; v_canc jsonb; v_r jsonb; v_val numeric;
begin
  select * into c from public.dfp_conectores x where x.id = p_conector;
  d := case when jsonb_typeof(p_payload->'dados') = 'object' then p_payload->'dados' else '{}'::jsonb end;
  v_por := 'integracao:' || c.id;
  if p_tipo = 'ecidade.diagnostico' then perform app.ecidade_conferir_mapa(c, d); return 'APLICADO'; end if;
  if p_tipo in ('ecidade.reconciliacao_resultado', 'ecidade.reconciliacao_rejeitada', 'ecidade.contribuinte_rejeitado') then return 'APLICADO'; end if;
  if coalesce(p_payload->>'em_resposta_a', '') <> '' then
    v_resp := (p_payload->>'em_resposta_a')::uuid;
    select * into s from public.dfp_eventos_saida x where x.conector_id = c.id and x.evento_uuid = v_resp;
  end if;
  select * into v_doc from public.dfp_documentos x where x.id = coalesce(p_entidade, s.entidade_id) and x.tenant_id = c.tenant_id;
  v_vext := case when jsonb_typeof(p_payload->'versao_externa') = 'number' then (p_payload->>'versao_externa')::bigint end;

  if p_tipo = 'ecidade.contribuinte_verificado' then
    v_docn := app.doc_norm(coalesce(nullif(d->>'documento', ''), (select x.cpf_cnpj from public.dfp_auto_sujeito x where x.documento_id = v_doc.id),
                                    s.payload->'sujeito_passivo'->>'cpf_cnpj', v_doc.cnpj));
    if length(v_docn) not in (11, 14) then raise exception 'DFP: retorno de verificação sem CPF/CNPJ identificável'; end if;
    v_cs := case upper(coalesce(d->>'situacao', '')) when 'ENCONTRADO' then 'VINCULADO' when 'NAO_ENCONTRADO' then 'NAO_ENCONTRADO'
                 when 'AMBIGUO' then 'AMBIGUO' when 'SEM_SUPORTE' then 'SEM_SUPORTE' end;
    if v_cs is null then raise exception 'DFP: situação do contribuinte inválida: %', d->>'situacao'; end if;
    insert into public.dfp_ecidade_contribuinte as x (tenant_id, documento, numcgm, situacao, origem, candidatos, inscricoes_ativas, verificado_em, atualizado_por)
    values (c.tenant_id, v_docn, case when jsonb_typeof(d->'numcgm') = 'number' then (d->>'numcgm')::integer end, v_cs, 'ECIDADE',
            case when jsonb_typeof(d->'candidatos') = 'array' then d->'candidatos' else '[]'::jsonb end,
            case when jsonb_typeof(d->'inscricoes_ativas') = 'array' then d->'inscricoes_ativas' else '[]'::jsonb end, now(), v_por)
    on conflict (tenant_id, documento) do update set
       -- o CGM informado pela chefia não é desfeito por uma verificação que não o encontrou
       numcgm = case when x.origem = 'CHEFIA' and excluded.situacao <> 'VINCULADO' then x.numcgm else excluded.numcgm end,
       situacao = case when x.origem = 'CHEFIA' and excluded.situacao <> 'VINCULADO' then x.situacao else excluded.situacao end,
       origem = case when x.origem = 'CHEFIA' and excluded.situacao <> 'VINCULADO' then x.origem else 'ECIDADE' end,
       candidatos = excluded.candidatos, inscricoes_ativas = excluded.inscricoes_ativas, verificado_em = now(), atualizado_por = excluded.atualizado_por;
    if v_cs = 'AMBIGUO' then
      perform app.integracao_pendencia_abrir(c.tenant_id, 'CGM_AMBIGUO', 'Contribuinte com ' || coalesce(jsonb_array_length(d->'candidatos'), 0)
        || ' cadastros (CGM) no e-Cidade: confirme com a Fazenda qual é o do autuado', c.id, v_doc.id, null, 'CGM_AMBIGUO', jsonb_build_object('candidatos', d->'candidatos'));
    elsif v_cs = 'SEM_SUPORTE' then
      perform app.integracao_pendencia_abrir(c.tenant_id, case when coalesce(d->>'motivo', '') = 'DOCUMENTO_INVALIDO' then 'DADOS_INCOMPLETOS' else 'CNPJ_ALFANUMERICO' end,
        'O e-Cidade não aceita este documento (' || coalesce(d->>'motivo', 'sem suporte') || ')', c.id, v_doc.id, null,
        coalesce(d->>'motivo', 'CNPJ_ALFANUMERICO_SEM_SUPORTE_ECIDADE'), '{}'::jsonb);
    elsif v_cs = 'VINCULADO' then
      perform app.integracao_pendencia_resolver(c.tenant_id, 'CGM_AMBIGUO', c.id, v_doc.id, v_por, jsonb_build_object('numcgm', d->'numcgm'));
    end if;
    return 'APLICADO';
  end if;

  if p_tipo in ('ecidade.situacao_rejeitada', 'ecidade.vinculo_manual_rejeitado') then return 'APLICADO'; end if;
  if v_doc.id is null then raise exception 'DFP: retorno % sem documento do município (entidade ou evento de origem)', p_tipo; end if;
  select * into b from public.dfp_auto_cobranca x where x.documento_id = v_doc.id for update;

  if p_tipo = 'ecidade.lancamento_simulado' then
    update public.dfp_auto_cobranca set simulacao = coalesce(simulacao, '{}'::jsonb) || jsonb_strip_nulls(jsonb_build_object('situacao', 'OK',
             'recebida_em', now(), 'numpre_previsto', d->'numpre', 'numcgm', d->'numcgm', 'origem', d->'origem', 'valor_lancado', d->'valor_lancado',
             'vencimento', d->'vencimento', 'receita', d->'receita', 'avisos', d->'avisos', 'evento_uuid', v_resp))
     where documento_id = v_doc.id;
    return 'APLICADO';   -- simulação: não muda a cobrança nem cria vínculo
  end if;

  if p_tipo = 'ecidade.lancamento_rejeitado' then
    if s.evento_tipo = 'auto.simular' then
      update public.dfp_auto_cobranca set simulacao = coalesce(simulacao, '{}'::jsonb) || jsonb_build_object('situacao', 'REJEITADA', 'recebida_em', now(),
               'codigo', d->>'codigo', 'mensagem', left(d->>'mensagem', 500)) where documento_id = v_doc.id;
      return 'APLICADO';
    end if;
    if b.situacao = 'ENVIADO' then
      perform app.cobranca_mudar(v_doc.id, v_doc.tenant_id, 'AGUARDANDO', jsonb_build_object('ultimo_erro',
        coalesce(d->>'codigo', 'REJEITADO') || ': ' || left(coalesce(d->>'mensagem', ''), 400)), 'INTEGRACAO', v_por);
    end if;
    if b.cancelamento->>'estado' = 'AGUARDANDO_RETORNO' then   -- o lançamento não aconteceu: o cancelamento pendente se resolve aqui
      perform app.cobranca_concluir_sem_debito(v_doc, b.cancelamento, v_por);
    end if;
    return 'APLICADO';
  end if;

  if p_tipo = 'ecidade.debito_lancado' then
    if coalesce(jsonb_typeof(d->'numpre'), '') <> 'number' or (d->>'numpre')::bigint not between 1 and 2147483647 then
      raise exception 'DFP: débito lançado sem numpre válido';
    end if;
    v_numpre := (d->>'numpre')::integer;
    v_versao := coalesce(case when (s.payload->>'versao_constituicao') ~ '^[0-9]{1,3}$' then (s.payload->>'versao_constituicao')::smallint end,
                         case when substring(s.chave_idempotencia from ':auto[.]definitivo:v([0-9]{1,3})$') is not null
                              then substring(s.chave_idempotencia from ':auto[.]definitivo:v([0-9]{1,3})$')::smallint end,
                         b.versao_constituicao,
                         (select x.versao from public.dfp_auto_constituicao x where x.documento_id = v_doc.id and x.anulada_em is null));
    if v_versao is null then raise exception 'DFP: débito lançado sem versão da constituição identificável'; end if;
    select * into vi from public.dfp_integracao_vinculos x where x.sistema = 'ECIDADE' and x.documento_id = v_doc.id and x.versao = v_versao;
    if vi.id is not null and vi.chave_externa is distinct from v_numpre::text then
      perform app.integracao_pendencia_abrir(c.tenant_id, 'DUPLICIDADE_SUSPEITA', 'Dois débitos para a mesma versão do auto (numpre ' || vi.chave_externa
        || ' e ' || v_numpre || '): confira no e-Cidade e cancele o duplicado', c.id, v_doc.id, s.id, 'DUPLICIDADE_SUSPEITA',
        jsonb_build_object('numpre_vinculado', vi.chave_externa, 'numpre_recebido', v_numpre));
      return 'PENDENCIA';
    end if;
    if vi.id is null then
      begin
        insert into public.dfp_integracao_vinculos (tenant_id, conector_id, documento_id, sistema, versao, chave_externa, dados, situacao_externa, versao_externa, sincronizado_em)
        values (c.tenant_id, c.id, v_doc.id, 'ECIDADE', v_versao, v_numpre::text,
                jsonb_strip_nulls(jsonb_build_object('modo', d->'modo', 'numpar', d->'numpar', 'numtot', d->'numtot', 'coddiver', d->'coddiver',
                  'codauto', d->'codauto', 'numcgm', d->'numcgm', 'origem', d->'origem', 'inscr', d->'inscr', 'matric', d->'matric',
                  'receita', d->'receita', 'tipo_debito', d->'tipo_debito', 'historico', d->'historico', 'valor_lancado', d->'valor_lancado',
                  'vencimento', d->'vencimento', 'data_lancamento', d->'data_lancamento', 'exercicio', d->'exercicio', 'cgm_criado', d->'cgm_criado',
                  'ja_existia', d->'ja_existia', 'avisos', d->'avisos', 'evento_uuid', v_resp)),
                'LANCADO', coalesce(v_vext, 1), now());
      exception when unique_violation then
        perform app.integracao_pendencia_abrir(c.tenant_id, 'DUPLICIDADE_SUSPEITA', 'O numpre ' || v_numpre || ' já está vinculado a outro auto do município',
          c.id, v_doc.id, s.id, 'DUPLICIDADE_SUSPEITA', jsonb_build_object('numpre', v_numpre));
        return 'PENDENCIA';
      end;
    end if;
    -- CGM usado no lançamento entra no cache do contribuinte
    v_docn := (select x.cpf_cnpj from public.dfp_auto_sujeito x where x.documento_id = v_doc.id);
    if jsonb_typeof(d->'numcgm') = 'number' and v_docn is not null then
      insert into public.dfp_ecidade_contribuinte as x (tenant_id, documento, numcgm, situacao, origem, verificado_em, atualizado_por)
      values (c.tenant_id, v_docn, (d->>'numcgm')::integer, case when coalesce((d->>'cgm_criado')::boolean, false) then 'CRIADO' else 'VINCULADO' end,
              'ECIDADE', now(), v_por)
      on conflict (tenant_id, documento) do update set numcgm = excluded.numcgm, situacao = excluded.situacao, origem = 'ECIDADE',
         verificado_em = now(), atualizado_por = excluded.atualizado_por;
      perform app.integracao_pendencia_resolver(c.tenant_id, t.x, c.id, v_doc.id, v_por, jsonb_build_object('numcgm', d->'numcgm'))
         from unnest(array['CGM_AMBIGUO', 'CGM_NAO_ENCONTRADO', 'CGM_DIVERGENTE', 'CGM_INCOMPLETO']) t(x);
    end if;
    -- conferência do valor e do vencimento com a constituição da versão
    select * into k from public.dfp_auto_constituicao x where x.documento_id = v_doc.id and x.versao = v_versao;
    v_val := case when jsonb_typeof(d->'valor_lancado') = 'number' then round((d->>'valor_lancado')::numeric, 2) end;
    if k.documento_id is not null and (v_val is distinct from k.valor_definitivo
        or (coalesce(d->>'vencimento', '') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' and (d->>'vencimento')::date is distinct from k.vencimento_pagamento)) then
      perform app.integracao_pendencia_abrir(c.tenant_id, 'DIVERGENCIA_RECONCILIACAO', 'Débito lançado com valor/vencimento diferente da constituição (R$ '
        || coalesce(v_val::text, '?') || ' × R$ ' || k.valor_definitivo || '; ' || coalesce(d->>'vencimento', '?') || ' × ' || k.vencimento_pagamento || ')',
        c.id, v_doc.id, s.id, 'VALOR_DIFERENTE', jsonb_build_object('lancado', d->'valor_lancado', 'vencimento', d->'vencimento'));
    end if;
    if b.situacao is null or b.situacao in ('AGUARDANDO', 'ENVIADO') then
      perform app.cobranca_mudar(v_doc.id, v_doc.tenant_id, 'LANCADO', jsonb_strip_nulls(jsonb_build_object('numpre', v_numpre, 'valor_lancado', v_val,
        'vencimento', case when coalesce(d->>'vencimento', '') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then d->>'vencimento' end,
        'versao_constituicao', v_versao, 'conector_id', c.id, 'versao_externa', coalesce(v_vext, 1),
        'data_referencia', case when coalesce(d->>'data_lancamento', '') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then d->>'data_lancamento' end)), 'INTEGRACAO', v_por);
    end if;
    -- cancelamento pedido enquanto o lançamento estava no agente: sai agora, com o numpre
    select * into b from public.dfp_auto_cobranca x where x.documento_id = v_doc.id;
    if b.cancelamento->>'estado' = 'AGUARDANDO_RETORNO' then
      perform app.cobranca_pedir_cancelamento(v_doc, b.cancelamento - 'estado', v_por);
    elsif k.anulada_em is not null and b.cancelamento is null then
      perform app.integracao_pendencia_abrir(c.tenant_id, 'DIVERGENCIA_RECONCILIACAO', 'Débito lançado para uma versão anulada da constituição: confira e cancele',
        c.id, v_doc.id, s.id, 'VERSAO_ANULADA', jsonb_build_object('versao', v_versao, 'numpre', v_numpre));
    end if;
    return 'APLICADO';
  end if;

  if p_tipo = 'ecidade.situacao_atualizada' then
    if coalesce(jsonb_typeof(d->'numpre'), '') <> 'number' then raise exception 'DFP: situação sem numpre'; end if;
    v_numpre := (d->>'numpre')::integer;
    select * into vi from public.dfp_integracao_vinculos x
     where x.tenant_id = c.tenant_id and x.sistema = 'ECIDADE' and x.documento_id = v_doc.id and x.chave_externa = v_numpre::text
     order by x.ativo desc, x.versao desc limit 1;
    if vi.id is null then
      -- vínculo de lançamento feito à mão pela guia (F10): só quando o pedido partiu do DFP para este documento e numpre
      if s.evento_tipo = 'ecidade.vinculo_manual_solicitado' and (s.payload->>'numpre') = v_numpre::text then
        v_versao := coalesce((s.payload->>'versao_constituicao')::smallint, b.versao_constituicao, 1);
        insert into public.dfp_integracao_vinculos (tenant_id, conector_id, documento_id, sistema, versao, chave_externa, dados, situacao_externa, versao_externa, sincronizado_em)
        values (c.tenant_id, c.id, v_doc.id, 'ECIDADE', v_versao, v_numpre::text, jsonb_build_object('modo', 'MANUAL', 'vinculado_em', now(), 'evento_uuid', v_resp),
                'LANCADO', 0, now())
        returning * into vi;
        if b.situacao is null or b.situacao in ('AGUARDANDO', 'ENVIADO') then
          perform app.cobranca_mudar(v_doc.id, v_doc.tenant_id, 'LANCADO', jsonb_build_object('numpre', v_numpre, 'versao_constituicao', v_versao,
            'conector_id', c.id), 'INTEGRACAO', v_por);
          select * into b from public.dfp_auto_cobranca x where x.documento_id = v_doc.id for update;
        end if;
        perform app.ecidade_vinculo_manual_superar_recusa(c, v_doc, v_versao, v_numpre, v_por);
      else
        raise exception 'DFP: débito % sem vínculo com o auto no DFP (use a reconciliação ou o vínculo manual)', v_numpre;
      end if;
    end if;
    if v_vext is not null and v_vext <= vi.versao_externa then return 'IGNORADO_ANTIGO'; end if;
    v_sit := upper(coalesce(d->>'situacao', ''));
    if v_sit not in ('LANCADO', 'PAGO', 'PARCELADO', 'COBRANCA_ADMINISTRATIVA', 'DIVIDA_ATIVA', 'PROTESTADO', 'EXECUCAO_FISCAL', 'SUSPENSO_JUDICIAL', 'EXTINTO') then
      raise exception 'DFP: situação do débito inválida: %', v_sit;
    end if;
    -- B-09 / B-11: dívida ativa só com inscrição; execução e protesto só com CDA (e processo judicial na execução)
    if v_sit in ('DIVIDA_ATIVA', 'EXECUCAO_FISCAL', 'PROTESTADO') and (d->'divida'->>'coddiv' is null or coalesce(d->'divida'->>'dtinsc', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}') then
      raise exception 'DFP: % sem número e data da inscrição em dívida (B-09)', v_sit;
    end if;
    if v_sit in ('EXECUCAO_FISCAL', 'PROTESTADO') and d->'cda'->>'numero' is null then raise exception 'DFP: % sem CDA emitida (B-11)', v_sit; end if;
    if v_sit = 'EXECUCAO_FISCAL' and coalesce(d->'execucao'->>'processo_foro', '') = '' then
      raise exception 'DFP: execução fiscal sem o número do processo judicial (B-11)';
    end if;
    if v_sit = 'PARCELADO' and d->'parcelamento'->>'termo' is null then raise exception 'DFP: parcelamento sem o termo'; end if;
    if v_sit = 'EXTINTO' and coalesce(d->>'motivo_extincao', '') not in ('CANCELADO', 'PRESCRICAO', 'PAGAMENTO', 'REMISSAO', 'DECISAO_JUDICIAL') then
      raise exception 'DFP: extinção sem motivo válido';
    end if;
    -- vínculo de versão anterior (substituída/cancelada): só registra; a cobrança segue a versão vigente
    if not vi.ativo or (b.versao_constituicao is not null and vi.versao <> b.versao_constituicao) then
      update public.dfp_integracao_vinculos set situacao_externa = v_sit, versao_externa = greatest(versao_externa, coalesce(v_vext, versao_externa)),
             dados = dados || jsonb_build_object('ultima_situacao', d - 'avisos'), sincronizado_em = now() where id = vi.id;
      return 'APLICADO';
    end if;
    v_de := coalesce(b.situacao, 'AGUARDANDO');
    -- o e-Cidade não acompanha protesto nem a suspensão registrada pela Procuradoria: o estado do DFP fica
    if (v_de = 'PROTESTADO' and v_sit = 'DIVIDA_ATIVA')
       or (v_de = 'SUSPENSO_JUDICIAL' and b.suspensao_origem = 'MANUAL' and v_sit not in ('PAGO', 'EXTINTO', 'SUSPENSO_JUDICIAL')) then
      v_sit := v_de;
    end if;
    if v_sit <> v_de and not app.cobranca_alcancavel(v_de, v_sit, b.situacao_anterior) then
      raise exception 'DFP: transição da cobrança inválida: % → % (estorno/reabertura fica fora desta versão)', v_de, v_sit;
    end if;
    v_campos := jsonb_build_object('numpre', v_numpre, 'versao_externa', coalesce(v_vext, b.versao_externa), 'conector_id', c.id,
      'bloqueado', coalesce((d->>'bloqueado')::boolean, false), 'data_referencia', app.hoje(c.tenant_id));
    if d ? 'divida' then v_campos := v_campos || jsonb_build_object('divida', d->'divida',
        'processo', 'Dívida ativa nº ' || (d->'divida'->>'coddiv') || coalesce('/' || (d->'divida'->>'exercicio'), '')); end if;
    if d ? 'cda' then v_campos := v_campos || jsonb_build_object('numero_cda', d->'cda'->>'numero',
        'data_cda', case when coalesce(d->'cda'->>'data_emissao', '') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}' then left(d->'cda'->>'data_emissao', 10) end); end if;
    if d ? 'execucao' then v_campos := v_campos || jsonb_build_object('execucao', d->'execucao', 'processo', left(d->'execucao'->>'processo_foro', 80)); end if;
    if d ? 'parcelamento' then v_campos := v_campos || jsonb_build_object('parcelamento', d->'parcelamento'); end if;
    if d ? 'pagamento' then v_campos := v_campos || jsonb_build_object('pagamento', d->'pagamento'); end if;
    if d ? 'cobranca_adm' then v_campos := v_campos || jsonb_build_object('cobranca_adm', d->'cobranca_adm'); end if;
    if v_sit = 'EXTINTO' then v_campos := v_campos || jsonb_build_object('extinto_motivo', d->>'motivo_extincao'); end if;
    -- E9: valor atualizado só quando o cálculo do e-Cidade foi válido
    if jsonb_typeof(d->'valor_atualizado') = 'object' and jsonb_typeof(d->'valor_atualizado'->'total') = 'number' then
      v_campos := v_campos || jsonb_build_object('valor_atualizado', round((d->'valor_atualizado'->>'total')::numeric, 2),
        'valor_atualizado_em', case when coalesce(d->'valor_atualizado'->>'data', '') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}' then left(d->'valor_atualizado'->>'data', 10)
                                    else app.hoje(c.tenant_id)::text end);
    elsif exists (select 1 from jsonb_array_elements(case when jsonb_typeof(d->'avisos') = 'array' then d->'avisos' else '[]'::jsonb end) a
                   where coalesce(a->>'codigo', a #>> '{}') like 'CALCULO_INDISPONIVEL%') then
      v_campos := v_campos || jsonb_build_object('valor_atualizado', null, 'valor_atualizado_em', null);
    end if;
    perform app.cobranca_mudar(v_doc.id, v_doc.tenant_id, v_sit, v_campos, 'INTEGRACAO', v_por);
    update public.dfp_integracao_vinculos set situacao_externa = v_sit, versao_externa = greatest(versao_externa, coalesce(v_vext, versao_externa)),
           dados = dados || jsonb_build_object('ultima_situacao', d - 'avisos'), sincronizado_em = now(),
           ativo = case when v_sit = 'EXTINTO' and d->>'motivo_extincao' = 'CANCELADO' then false else ativo end
     where id = vi.id;
    perform app.ecidade_pendencias_situacao(c, v_doc.id, d);
    return 'APLICADO';
  end if;

  if p_tipo = 'ecidade.debito_cancelado' then
    v_numpre := case when jsonb_typeof(d->'numpre') = 'number' then (d->>'numpre')::integer end;
    update public.dfp_integracao_vinculos set ativo = false, situacao_externa = 'EXTINTO', sincronizado_em = now(),
           versao_externa = greatest(versao_externa, coalesce(v_vext, versao_externa)), dados = dados || jsonb_build_object('cancelamento', d)
     where tenant_id = c.tenant_id and sistema = 'ECIDADE' and documento_id = v_doc.id and chave_externa = coalesce(v_numpre::text, chave_externa)
       and (v_numpre is not null or ativo);
    v_canc := coalesce(b.cancelamento, jsonb_build_object('motivo', coalesce(d->>'motivo', 'CANCELADO')));
    if (v_canc->>'novo_valor') is not null then
      -- redução: o débito antigo saiu; nasce a versão nova com o valor decidido e é enviada
      perform app.auto_constituicao_substituir(v_doc.id, (v_canc->>'novo_valor')::numeric, v_canc->>'motivo', v_por);
      update public.dfp_auto_cobranca set cancelamento = v_canc || jsonb_build_object('estado', 'CONCLUIDO', 'concluido_em', now(), 'cancdebitos', d->'cancdebitos')
       where documento_id = v_doc.id;
      perform app.auditar('COBRANCA_TRANSICAO', 'documento', v_doc.id, jsonb_build_object('de', b.situacao, 'para', 'AGUARDANDO', 'origem', 'INTEGRACAO',
        'motivo', 'SUBSTITUICAO_VALOR', 'por', v_por), v_doc.tenant_id);
      begin
        v_r := app.cobranca_enviar(v_doc, v_por, false);
      exception when others then
        perform app.integracao_pendencia_abrir(c.tenant_id, coalesce(app.integracao_pendencia_do_codigo(app.cobranca_codigo_erro(sqlerrm), 'ECIDADE'), 'LANCAMENTO_REJEITADO'),
          'O valor reduzido (nova versão do débito) não foi enviado ao e-Cidade: '
            || coalesce(app.integracao_texto_usuario(sqlerrm), 'erro interno do DFP — o suporte vê o detalhe técnico desta pendência'),
          c.id, v_doc.id, null, app.cobranca_codigo_erro(sqlerrm), jsonb_build_object('tecnico', left(sqlerrm, 500)));
      end;
      return 'APLICADO';
    end if;
    if b.situacao is not null and b.situacao <> 'EXTINTO' then
      perform app.cobranca_mudar(v_doc.id, v_doc.tenant_id, 'EXTINTO', jsonb_build_object('extinto_motivo', 'CANCELADO', 'versao_externa', coalesce(v_vext, b.versao_externa),
        'cancelamento', v_canc || jsonb_build_object('estado', 'CONCLUIDO', 'concluido_em', now(), 'cancdebitos', d->'cancdebitos')), 'INTEGRACAO', v_por);
    end if;
    perform app.auto_constituicao_anular(v_doc.id, 'débito cancelado no e-Cidade: ' || coalesce(v_canc->>'motivo', 'CANCELADO'), v_por);
    return 'APLICADO';
  end if;

  if p_tipo = 'ecidade.cancelamento_rejeitado' then
    if upper(coalesce(d->>'codigo', '')) = 'NAO_ENCONTRADO'
       and not exists (select 1 from public.dfp_integracao_vinculos x where x.documento_id = v_doc.id and x.tenant_id = c.tenant_id and x.sistema = 'ECIDADE' and x.ativo) then
      perform app.cobranca_concluir_sem_debito(v_doc, coalesce(b.cancelamento, jsonb_build_object('motivo', 'ERRO_MATERIAL')), v_por);
      return 'APLICADO';
    end if;
    update public.dfp_auto_cobranca set cancelamento = coalesce(cancelamento, '{}'::jsonb) || jsonb_build_object('estado', 'RECUSADO', 'codigo', d->>'codigo',
           'mensagem', left(d->>'mensagem', 500), 'recusado_em', now()) where documento_id = v_doc.id;
    return 'APLICADO';
  end if;

  raise exception 'DFP: retorno do e-Cidade sem tratamento nesta versão: %', p_tipo;
end $$;

-- ---------------------------------------------------------------------------------------------- 12. ganchos da migração A
-- E17 "Regerar e reenviar": remonta os dados atuais do evento (mesma chave; a base troca o evento_uuid)
create or replace function app.integracao_regerar_payload_ecidade(p_evento public.dfp_eventos_saida) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare d public.dfp_documentos; v_versao smallint; b public.dfp_auto_cobranca; v_payload jsonb;
begin
  select * into d from public.dfp_documentos x where x.id = p_evento.entidade_id and x.tenant_id = p_evento.tenant_id;
  if d.id is null then raise exception 'DFP: o evento não tem documento para regerar' using errcode = '22023'; end if;
  if p_evento.evento_tipo in ('auto.definitivo', 'auto.simular') then
    v_versao := coalesce(case when (p_evento.payload->>'versao_constituicao') ~ '^[0-9]{1,3}$' then (p_evento.payload->>'versao_constituicao')::smallint end,
                         substring(p_evento.chave_idempotencia from ':auto[.]definitivo:v([0-9]{1,3})$')::smallint,
                         (select x.versao from public.dfp_auto_constituicao x where x.documento_id = d.id and x.anulada_em is null));
    if not exists (select 1 from public.dfp_auto_constituicao x where x.documento_id = d.id and x.versao = v_versao and x.anulada_em is null) then
      raise exception 'DFP: a constituição desta versão foi anulada: descarte o evento' using errcode = '22023';
    end if;
    if p_evento.evento_tipo = 'auto.simular' then return jsonb_set(app.payload_auto_definitivo(d, v_versao), '{ecidade,dry_run}', 'true'::jsonb); end if;
    v_payload := app.payload_auto_definitivo(d, v_versao);
    -- o lançamento recusado volta à fila: a cobrança volta a ENVIADO (o auto conta de novo como lançado — renovação da ciência barrada)
    select * into b from public.dfp_auto_cobranca x where x.documento_id = d.id for update;
    if b.situacao = 'AGUARDANDO' and b.versao_constituicao = v_versao then
      perform app.cobranca_mudar(d.id, d.tenant_id, 'ENVIADO', jsonb_build_object('conector_id', p_evento.conector_id), 'SISTEMA', 'regerar');
    end if;
    return v_payload;
  elsif p_evento.evento_tipo = 'auto.cancelamento_solicitado' then
    select * into b from public.dfp_auto_cobranca x where x.documento_id = d.id;
    if b.cancelamento is null or b.numpre is null then raise exception 'DFP: cancelamento sem pedido registrado na cobrança' using errcode = '22023'; end if;
    return app.payload_auto_cancelamento(d, coalesce((p_evento.payload->>'versao_constituicao')::smallint, b.versao_constituicao),
      b.cancelamento->>'motivo', b.cancelamento->>'texto', b.cancelamento->>'documento_sei', b.numpre);
  elsif p_evento.evento_tipo = 'contribuinte.verificar' then
    perform app.auto_sujeito_garantir(d);
    return app.payload_contribuinte_verificar(d);
  end if;
  raise exception 'DFP: evento % não é regerável', p_evento.evento_tipo using errcode = '22023';
end $$;

-- descarte pelo administrador: o auto volta a aguardar (relança-se numa versão nova pela chefia); o cancelamento descartado vira
-- pendência manual (a anulação continua valendo)
create or replace function app.integracao_evento_descartado_ecidade(p_evento public.dfp_eventos_saida, p_motivo text) returns void
language plpgsql security definer set search_path = ''
as $$
declare d public.dfp_documentos; b public.dfp_auto_cobranca;
begin
  select * into d from public.dfp_documentos x where x.id = p_evento.entidade_id and x.tenant_id = p_evento.tenant_id;
  if d.id is null then return; end if;
  select * into b from public.dfp_auto_cobranca x where x.documento_id = d.id for update;
  if p_evento.evento_tipo = 'auto.definitivo' and b.situacao = 'ENVIADO' then
    perform app.cobranca_mudar(d.id, d.tenant_id, 'AGUARDANDO', jsonb_build_object('ultimo_erro', left('envio descartado: ' || coalesce(p_motivo, ''), 500)),
      'SISTEMA', 'descarte');
  elsif p_evento.evento_tipo = 'auto.cancelamento_solicitado' then
    update public.dfp_auto_cobranca set cancelamento = coalesce(cancelamento, '{}'::jsonb) || jsonb_build_object('estado', 'DESCARTADO', 'descartado_em', now())
     where documento_id = d.id;
    perform app.integracao_pendencia_abrir(d.tenant_id, 'CANCELAR_NO_TRIBUTARIO', 'Cancelamento descartado no painel (' || left(coalesce(p_motivo, ''), 200)
      || '): o auto continua anulado/reduzido — cancele na tela do e-Cidade e registre', p_evento.conector_id, d.id, null, 'CANCELAMENTO_DESCARTADO', '{}'::jsonb);
  end if;
end $$;

-- ações de domínio das pendências: INFORMAR_NUMCGM, CONFIRMAR_VALOR, CONFIRMAR_SUJEITO
create or replace function app.integracao_resolver_pendencia_ecidade(p public.dfp_integracao_pendencias, p_acao text, p_dados jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare d public.dfp_documentos; s public.dfp_auto_sujeito; v_cgm integer; v_me public.dfp_servidores := app.servidor_da_sessao(); e public.dfp_eventos_saida;
        v_r jsonb; v_val numeric;
begin
  select * into d from public.dfp_documentos x where x.id = p.documento_id and x.tenant_id = p.tenant_id;
  if upper(p_acao) = 'INFORMAR_NUMCGM' then
    if coalesce(p_dados->>'numcgm', '') !~ '^[0-9]{1,9}$' or (p_dados->>'numcgm')::integer < 1 then raise exception 'DFP: informe o número do CGM' using errcode = '22023'; end if;
    v_cgm := (p_dados->>'numcgm')::integer;
    s := app.auto_sujeito_garantir(d);
    if s.documento_id is null then raise exception 'DFP: o auto não tem CPF/CNPJ do autuado para vincular o CGM' using errcode = '22023'; end if;
    insert into public.dfp_ecidade_contribuinte as x (tenant_id, documento, numcgm, situacao, origem, verificado_em, atualizado_por)
    values (p.tenant_id, s.cpf_cnpj, v_cgm, 'VINCULADO', 'CHEFIA', now(), v_me.id)
    on conflict (tenant_id, documento) do update set numcgm = excluded.numcgm, situacao = 'VINCULADO', origem = 'CHEFIA', atualizado_por = excluded.atualizado_por;
    perform app.auditar('ECIDADE_CGM_INFORMADO', 'documento', d.id, jsonb_build_object('numcgm', v_cgm, 'pendencia_id', p.id), p.tenant_id);
    -- o lançamento recusado é remontado com o CGM informado (Regerar) quando quem resolve é o administrador
    select * into e from public.dfp_eventos_saida x where x.id = p.evento_saida_id;
    if e.id is not null and e.status = 'REJEITADO' and v_me.role = 'admin' then
      execute 'select public.dfp_admin_regerar_evento($1)' into v_r using e.id;
      return jsonb_build_object('numcgm', v_cgm, 'reenvio', v_r);
    elsif e.id is not null and e.status = 'REJEITADO' then
      return jsonb_build_object('numcgm', v_cgm, 'manter_aberta', true, 'aviso', 'CGM registrado: o administrador usa Reenviar para remontar o lançamento');
    end if;
    return jsonb_build_object('numcgm', v_cgm);
  elsif upper(p_acao) = 'CONFIRMAR_VALOR' then
    v_val := case when jsonb_typeof(p_dados->'valor') = 'number' then (p_dados->>'valor')::numeric end;
    execute 'select public.dfp_auto_valor_confirmar($1, $2, $3)' into v_r using d.id, v_val, coalesce(p_dados->'memoria', '{}'::jsonb);
    return v_r;
  elsif upper(p_acao) = 'CONFIRMAR_SUJEITO' then
    execute 'select public.dfp_auto_sujeito_confirmar($1, $2)' into v_r using d.id, coalesce(p_dados->'sujeito', p_dados - 'justificativa');
    return v_r;
  end if;
  raise exception 'DFP: ação % sem tratamento no e-Cidade', p_acao using errcode = '22023';
end $$;

-- "Reenviar" numa pendência sem evento (MAPA_AUSENTE, DADOS_INCOMPLETOS…): tenta constituir/enviar de novo agora
create or replace function app.integracao_reenviar_pendencia_ecidade(p public.dfp_integracao_pendencias) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare d public.dfp_documentos; r jsonb; v_cod text;
begin
  select * into d from public.dfp_documentos x where x.id = p.documento_id and x.tenant_id = p.tenant_id;
  if d.id is null then raise exception 'DFP: pendência sem documento para reenviar' using errcode = '22023'; end if;
  r := app.constituir_definitivo_det(d, coalesce(app.servidor_id_atual(), 'pendencia'), true);
  if r->>'status' not in ('CONSTITUIDO', 'JA_CONSTITUIDO') then return r || jsonb_build_object('manter_aberta', true); end if;
  begin
    r := app.cobranca_enviar(d, coalesce(app.servidor_id_atual(), 'pendencia'), true);
  exception when others then
    -- o dado que faltava continua faltando (MAPA_AUSENTE, DADOS_INCOMPLETOS…): a pendência fica aberta, com o motivo de agora
    v_cod := app.cobranca_codigo_erro(sqlerrm);
    if v_cod is null then raise; end if;
    return jsonb_build_object('status', 'PENDENCIA', 'codigo', v_cod, 'mensagem', left(regexp_replace(sqlerrm, '^DFP: [A-Z0-9_]+: ', ''), 500), 'manter_aberta', true);
  end;
  return r || jsonb_build_object('manter_aberta', r->>'status' not in ('ENVIADO', 'JA_ENVIADO', 'JA_LANCADO', 'SIMULACAO', 'SIMULACAO_JA_FEITA'));
end $$;

-- validação extra da config do conector ECIDADE (B)
create or replace function app.validar_config_ecidade_extra(p_config jsonb) returns text[]
language plpgsql stable security definer set search_path = ''
as $$
declare e text[] := '{}';
begin
  if p_config ? 'parecer_origem' and jsonb_typeof(p_config->'parecer_origem') not in ('string', 'object') then
    e := e || 'parecer_origem: texto ou {numero, data}'::text;
  end if;
  if p_config ? 'modo_lancamento' and coalesce(p_config->>'modo_lancamento', '') = 'AUTO_FISCAL_LEGADO'
     and not (p_config ? 'fiscal') then
    e := e || 'modo AUTO_FISCAL_LEGADO exige o bloco fiscal (rua/bairro "não informado", histórico)'::text;
  end if;
  if p_config ? 'verificar_contribuinte_na_emissao' and jsonb_typeof(p_config->'verificar_contribuinte_na_emissao') not in ('boolean', 'string') then
    e := e || 'verificar_contribuinte_na_emissao: verdadeiro ou falso'::text;
  end if;
  return e;
end $$;

-- ---------------------------------------------------------------------------------------------- 13. gatilhos de documentos
-- emissão do auto: valor numérico e sujeito estruturado (nunca impede a emissão) + verificação do contribuinte no e-Cidade
create or replace function app.cobranca_documento_inserido() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare c public.dfp_conectores; v_dados jsonb;
begin
  if new.tipo <> 'AUTO DE INFRAÇÃO' or new.status_doc = 'RASCUNHO' then return null; end if;
  begin
    perform app.auto_valor_garantir(new);
    perform app.auto_sujeito_garantir(new);
    c := app.cobranca_conector_ecidade(new.tenant_id);
    if c.id is not null and c.modo <> 'MANUAL'
       and coalesce(app.integracao_bool(c.config->'verificar_contribuinte_na_emissao', 'verificar_contribuinte_na_emissao'), true) then
      v_dados := app.payload_contribuinte_verificar(new);
      if v_dados is not null then
        perform app.integracao_enfileirar_conector(c.id, 'contribuinte.verificar', new.id, new.tenant_id || ':' || new.id || ':contribuinte.verificar:v1', v_dados);
      end if;
    end if;
  exception when others then
    raise warning 'DFP cobrança: dados do auto % não estruturados: %', new.id, sqlerrm;
  end;
  return null;
end $$;
drop trigger if exists dfp_documentos_cobranca_ins on public.dfp_documentos;
create trigger dfp_documentos_cobranca_ins after insert on public.dfp_documentos
  for each row execute function app.cobranca_documento_inserido();

-- cancelamento/retificação do auto e renovação da ciência depois da constituição (§3.6)
create or replace function app.cobranca_documento_alterado() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare k public.dfp_auto_constituicao; v_r jsonb;
begin
  if new.tipo <> 'AUTO DE INFRAÇÃO' then return null; end if;
  if new.status_doc in ('CANCELADO', 'RETIFICADO') and old.status_doc not in ('CANCELADO', 'RETIFICADO') then
    v_r := app.cobranca_cancelar(new, 'ERRO_MATERIAL', null, coalesce(new.motivo_cancelamento, 'auto ' || lower(new.status_doc) || ' no DFP'), null,
                                 coalesce(app.servidor_id_atual(), 'sistema'));
    perform app.auditar('COBRANCA_AUTO_CANCELADO', 'documento', new.id, jsonb_build_object('status_doc', new.status_doc, 'resultado', v_r), new.tenant_id);
  elsif new.entrega_situacao = 'CIENCIA_A_RENOVAR' and old.entrega_situacao is distinct from 'CIENCIA_A_RENOVAR' then
    -- a ciência que sustentava a revelia caiu: a constituição ainda não enviada é desfeita (a renovação do auto lançado é recusada antes)
    select * into k from public.dfp_auto_constituicao x where x.documento_id = new.id and x.anulada_em is null;
    if k.documento_id is not null and not app.auto_lancado(new.id, new.tenant_id) then
      perform app.cobranca_desconstituir(new, 'ciência renovada (vício formal): a constituição dependia dela', coalesce(app.servidor_id_atual(), 'sistema'));
    end if;
  end if;
  return null;
end $$;
drop trigger if exists dfp_documentos_cobranca_upd on public.dfp_documentos;
create trigger dfp_documentos_cobranca_upd after update of status_doc, entrega_situacao on public.dfp_documentos
  for each row execute function app.cobranca_documento_alterado();

-- ---------------------------------------------------------------------------------------------- 14. contencioso v3 (app)
-- prazo recursal a partir da ciência da decisão (G-02): 1º dia útil seguinte; dias corridos ou úteis (parâmetros do município)
create or replace function app.contencioso_prazo_recurso(p_tenant text, p_ciencia date) returns date
language plpgsql stable security definer set search_path = ''
as $$
declare v_cfg jsonb := app.cfg_cobranca(p_tenant); v_dias integer; v_ini date;
begin
  if p_ciencia is null then return null; end if;
  v_dias := app.cfg_int(v_cfg->'prazos', 'recurso_dias', 10, 1, 90);
  v_ini := app.prazo_inicio(p_tenant, p_ciencia);
  if coalesce(app.integracao_bool(v_cfg->'prazos'->'recurso_uteis', 'recurso_uteis'), false) then
    return app.dias_uteis_apos(p_tenant, v_ini - 1, v_dias);
  end if;
  return app.vencimento(p_tenant, v_ini - 1, v_dias);
end $$;

-- autoridade da instância (cobranca.autoridades; padrão: 1ª coordenador/diretor/admin, 2ª diretor/admin)
create or replace function app.contencioso_autoridade(p_me public.dfp_servidores, p_instancia integer) returns boolean
language sql stable security definer set search_path = ''
as $$ select coalesce((app.cfg_cobranca(p_me.tenant_id)->'autoridades'->('instancia_' || p_instancia)) ? p_me.role, false) $$;

-- protocolo de defesa (1ª) ou recurso (2ª), v3: tempestividade (pela data do protocolo, ou da postagem/origem se a lei adotar — J1),
-- intempestivo fica PENDENTE_CONHECIMENTO (B-02, não suspende), recurso antes da ciência da decisão = comparecimento (art. 26 §5º);
-- defesa/recurso tempestivo que chega depois da constituição desfaz a constituição (e cancela o que já foi ao tributário)
drop function if exists public.dfp_contencioso_registrar(text, text, date);
create or replace function public.dfp_contencioso_registrar(p_documento_id text, p_protocolo text, p_data date, p_protocolado_em_origem date default null)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_doc public.dfp_documentos; v_ant public.dfp_contencioso; v_inst smallint; v_id uuid;
        v_cfg jsonb; v_hoje date; v_ref date; v_prazo date; v_tempestiva boolean; v_ciente boolean; v_desc jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'contencioso', 'Contencioso e Pós-Autuação');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: protocolo de defesa/recurso é registrado pela chefia/cartório' using errcode = '42501'; end if;
  select * into v_doc from public.dfp_documentos o where o.id = p_documento_id and o.tenant_id = v_me.tenant_id;
  if v_doc.id is null or v_doc.tipo <> 'AUTO DE INFRAÇÃO' then raise exception 'DFP: defesa e recurso valem para auto de infração' using errcode = '22023'; end if;
  v_hoje := app.hoje(v_me.tenant_id);
  if length(trim(coalesce(p_protocolo, ''))) < 3 or p_data is null or p_data > v_hoje then raise exception 'DFP: protocolo/data inválidos' using errcode = '22023'; end if;
  if p_protocolado_em_origem is not null and p_protocolado_em_origem > p_data then
    raise exception 'DFP: a data da postagem/protocolo de origem não pode ser posterior ao registro' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtext('dfp:contencioso:' || v_doc.id));
  v_cfg := app.cfg_cobranca(v_me.tenant_id);
  select * into v_ant from public.dfp_contencioso c where c.documento_id = v_doc.id order by c.instancia desc limit 1;
  if v_ant.id is null then v_inst := 1;
  elsif v_ant.status = 'EM_ANALISE' then raise exception 'DFP: já existe %/% em análise', v_ant.tipo, v_ant.instancia using errcode = '22023';
  elsif v_ant.instancia = 1 and v_ant.status in ('IMPROCEDENTE', 'PARCIAL') then
    if app.cfg_int(v_cfg->'prazos', 'instancias', 2, 1, 2) < 2 then
      raise exception 'DFP: a lei do município prevê instância única: não cabe recurso administrativo' using errcode = '22023';
    end if;
    v_inst := 2;
  else raise exception 'DFP: não cabe nova instância para este auto' using errcode = '22023';
  end if;
  v_ciente := app.ciencia_vigente(v_doc);
  -- v2.11: defesa protocolada sem ciência vigente = comparecimento espontâneo (Lei 9.784/1999, art. 26, §5º)
  if v_inst = 1 and not v_ciente and v_doc.assinatura_meio is not null and v_doc.status_doc not in ('CANCELADO', 'RETIFICADO', 'RASCUNHO') then
    perform app.registrar_entrega(v_doc, 'COMPARECIMENTO', 'COMPARECEU', jsonb_build_object('protocolo', left(trim(p_protocolo), 60), 'data', p_data,
      'origem', 'DEFESA_PROTOCOLADA'), v_me.id);
    perform app.registrar_ciencia(v_doc, 'COMPARECIMENTO', p_data, null, 'COMPARECIMENTO', 'NAO_SE_APLICA', jsonb_build_object('protocolo',
      left(trim(p_protocolo), 60), 'fundamento', 'Lei 9.784/1999, art. 26, §5º (comparecimento supre a intimação)'), v_me.id);
  end if;
  -- recurso antes da ciência formal da decisão: o comparecimento supre a intimação da decisão
  if v_inst = 2 and v_ant.ciencia_decisao_em is null then
    if p_data < (v_ant.decidido_em at time zone app.fuso(v_me.tenant_id))::date then
      raise exception 'DFP: recurso com data anterior à decisão de 1ª instância' using errcode = '22023';
    end if;
    update public.dfp_contencioso set ciencia_decisao_em = p_data, ciencia_decisao_meio = 'COMPARECIMENTO',
           prazo_recurso_vencimento = app.contencioso_prazo_recurso(v_me.tenant_id, p_data), ultima_movimentacao = now()
     where id = v_ant.id returning * into v_ant;
    perform app.auditar('CIENCIA_DECISAO_REGISTRADA', 'documento', v_doc.id, jsonb_build_object('contencioso_id', v_ant.id, 'instancia', 1,
      'data', p_data, 'meio', 'COMPARECIMENTO', 'prazo_recurso_vencimento', v_ant.prazo_recurso_vencimento, 'origem', 'RECURSO_PROTOCOLADO'), v_me.tenant_id);
  end if;
  -- tempestividade (C-07): data do protocolo, ou da postagem/origem quando a lei do município a adota (J1)
  v_ref := case when coalesce(app.integracao_bool(v_cfg->'prazos'->'tempestividade_pela_postagem', 'tempestividade_pela_postagem'), false)
                     and p_protocolado_em_origem is not null then p_protocolado_em_origem else p_data end;
  if v_inst = 1 then
    if not v_ciente then v_tempestiva := true;    -- o prazo de defesa nem tinha começado
    else
      v_prazo := coalesce(v_doc.prazo_vencimento, (app.auto_processo(v_doc, v_hoje, null)->>'prazo_defesa_vencimento')::date);
      v_tempestiva := v_prazo is null or v_ref <= v_prazo;
    end if;
  else
    v_prazo := v_ant.prazo_recurso_vencimento;
    v_tempestiva := v_prazo is null or v_ref <= v_prazo;
  end if;
  update public.dfp_entrega_pii set retencao_suspensa = true where entrega_id in (select e.id from public.dfp_entregas e where e.documento_id = v_doc.id);
  insert into public.dfp_contencioso (tenant_id, documento_id, instancia, tipo, protocolo, protocolado_em, criado_por, tempestiva, conhecida,
                                      protocolado_em_origem, suspende_exigibilidade)
  values (v_me.tenant_id, v_doc.id, v_inst, case v_inst when 1 then 'DEFESA' else 'RECURSO' end, left(trim(p_protocolo), 60), p_data, v_me.id,
          v_tempestiva, case when v_tempestiva then true end, p_protocolado_em_origem, v_tempestiva)
  returning id into v_id;
  perform app.auditar('CONTENCIOSO_PROTOCOLADO', 'documento', v_doc.id, jsonb_build_object('instancia', v_inst, 'protocolo', p_protocolo,
    'tempestiva', v_tempestiva, 'prazo', v_prazo, 'data_referencia', v_ref), v_me.tenant_id);
  if v_tempestiva and exists (select 1 from public.dfp_auto_constituicao k where k.documento_id = v_doc.id and k.anulada_em is null) then
    v_desc := app.cobranca_desconstituir(v_doc, 'defesa/recurso tempestivo registrado depois da constituição (protocolo ' || left(trim(p_protocolo), 60) || ')', v_me.id);
  end if;
  return jsonb_strip_nulls(jsonb_build_object('id', v_id, 'instancia', v_inst, 'tipo', case v_inst when 1 then 'DEFESA' else 'RECURSO' end,
    'exigibilidade_suspensa', v_tempestiva, 'tempestiva', v_tempestiva, 'conhecimento_pendente', not v_tempestiva, 'prazo', v_prazo,
    'constituicao', v_desc));
end $$;

-- juízo de conhecimento da defesa/recurso intempestivo (Lei 9.784, art. 63; B-02)
create or replace function public.dfp_contencioso_conhecimento(p_id uuid, p_conhecida boolean, p_texto text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_c public.dfp_contencioso;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'contencioso', 'Contencioso e Pós-Autuação');
  select * into v_c from public.dfp_contencioso c where c.id = p_id and c.tenant_id = v_me.tenant_id for update;
  if v_c.id is null then raise exception 'DFP: processo não encontrado' using errcode = '22023'; end if;
  if not app.contencioso_autoridade(v_me, v_c.instancia) then
    raise exception 'DFP: o juízo de conhecimento é da autoridade julgadora da %ª instância', v_c.instancia using errcode = '42501';
  end if;
  if v_c.status <> 'EM_ANALISE' or v_c.conhecida is not null then
    raise exception 'DFP: não há juízo de conhecimento pendente (só defesa/recurso intempestivo em análise)' using errcode = '22023';
  end if;
  if p_conhecida is null or length(btrim(coalesce(p_texto, ''))) < 10 then
    raise exception 'DFP: informe se conhece e a fundamentação (mínimo 10 caracteres)' using errcode = '22023';
  end if;
  if p_conhecida then
    update public.dfp_contencioso set conhecida = true, suspende_exigibilidade = true, conhecimento_texto = left(btrim(p_texto), 4000),
           conhecimento_em = now(), conhecimento_por = v_me.id, ultima_movimentacao = now() where id = v_c.id;
  else
    update public.dfp_contencioso set conhecida = false, status = 'NAO_CONHECIDO', decisao = left(btrim(p_texto), 4000), decidido_em = now(),
           decidido_por = v_me.id, suspende_exigibilidade = false, conhecimento_texto = left(btrim(p_texto), 4000), conhecimento_em = now(),
           conhecimento_por = v_me.id, ultima_movimentacao = now() where id = v_c.id;
  end if;
  perform app.auditar('CONTENCIOSO_CONHECIMENTO', 'documento', v_c.documento_id, jsonb_build_object('contencioso_id', v_c.id, 'instancia', v_c.instancia,
    'conhecida', p_conhecida), v_me.tenant_id);
  return jsonb_build_object('conhecida', p_conhecida, 'status', case when p_conhecida then 'EM_ANALISE' else 'NAO_CONHECIDO' end);
end $$;

-- decisão (núcleo): autoridade por instância; PARCIAL exige valor resultante (A4) — tolerado sem valor só pelo app da 2.13 (a
-- constituição fica impedida até o valor ser informado); agravamento só com ciência prévia (B-04); recurso de ofício (B-03);
-- decidir o mérito de defesa intempestiva = conhecer de ofício; decisão depois da constituição/lançamento aplica a §3.6
create or replace function app.contencioso_decidir(p_me public.dfp_servidores, p_id uuid, p_resultado text, p_texto text, p_valor numeric,
  p_documento_sei text, p_tolerante boolean) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_c public.dfp_contencioso; v_doc public.dfp_documentos; v_cfg jsonb; v_res text := upper(btrim(coalesce(p_resultado, ''))); v_atual jsonb;
        v_val numeric; v_ree boolean := false; v_min numeric; v_cob jsonb; k public.dfp_auto_constituicao; v_vatual numeric;
begin
  perform app.exigir_modulo(p_me.tenant_id, 'contencioso', 'Contencioso e Pós-Autuação');
  if p_me.role not in ('diretor', 'admin', 'coordenador') then raise exception 'DFP: decisão restrita à autoridade julgadora' using errcode = '42501'; end if;
  select * into v_c from public.dfp_contencioso c where c.id = p_id and c.tenant_id = p_me.tenant_id for update;
  if v_c.id is null or v_c.status <> 'EM_ANALISE' then raise exception 'DFP: processo não encontrado ou já decidido' using errcode = '22023'; end if;
  if not app.contencioso_autoridade(p_me, v_c.instancia) then
    if v_c.instancia = 2 then raise exception 'DFP: recurso (2ª instância) é decidido pela direção/conselho' using errcode = '42501'; end if;
    raise exception 'DFP: decisão restrita à autoridade julgadora da 1ª instância (parâmetros do município)' using errcode = '42501';
  end if;
  if v_res not in ('PROCEDENTE', 'IMPROCEDENTE', 'PARCIAL') or length(trim(coalesce(p_texto, ''))) < 10 then
    raise exception 'DFP: resultado inválido ou decisão sem fundamentação' using errcode = '22023';
  end if;
  if p_documento_sei is not null and length(p_documento_sei) > 80 then raise exception 'DFP: número do documento SEI longo demais' using errcode = '22023'; end if;
  select * into v_doc from public.dfp_documentos d where d.id = v_c.documento_id;
  v_cfg := app.cfg_cobranca(p_me.tenant_id);
  perform app.auto_valor_garantir(v_doc);   -- auto sem o valor estruturado (gatilho não rodou): estrutura agora
  v_atual := app.auto_valor_atual(v_doc);
  v_vatual := (v_atual->>'valor')::numeric;
  if v_res = 'PARCIAL' then
    if p_valor is null then
      if not p_tolerante then raise exception 'DFP: decisão parcialmente procedente exige o valor resultante (liquidez: LEF art. 2º §5º II)' using errcode = '22023'; end if;
    else
      if p_valor <= 0 or p_valor <> round(p_valor, 2) or p_valor >= 1000000000 then raise exception 'DFP: valor resultante inválido' using errcode = '22023'; end if;
      if v_vatual is not null and p_valor = v_vatual then raise exception 'DFP: valor igual ao do auto: a decisão é IMPROCEDENTE' using errcode = '22023'; end if;
      if v_vatual is not null and p_valor > v_vatual and v_c.agravamento_cientificado_em is null then
        raise exception 'DFP: agravamento da sanção exige ciência prévia ao recorrente para alegações (Lei 9.784, art. 64, parágrafo único)' using errcode = '22023';
      end if;
      v_val := p_valor;
    end if;
  elsif v_res = 'IMPROCEDENTE' then
    if p_valor is not null and (v_vatual is null or p_valor <> v_vatual) then
      raise exception 'DFP: na decisão improcedente vale o valor do auto (para alterar, use PARCIAL)' using errcode = '22023';
    end if;
    v_val := case when (v_atual->>'confirmado')::boolean then v_vatual end;   -- null = mantém o valor do auto (confirmado à parte)
  else
    v_val := 0;
  end if;
  if coalesce(app.integracao_bool(v_cfg->'prazos'->'recurso_oficio', 'recurso_oficio'), false) and v_res in ('PROCEDENTE', 'PARCIAL') then
    v_min := case when coalesce(v_cfg->'prazos'->>'recurso_oficio_valor_minimo', '') ~ '^[0-9]{1,12}([.][0-9]{1,2})?$'
                  then (v_cfg->'prazos'->>'recurso_oficio_valor_minimo')::numeric end;
    v_ree := v_min is null or (coalesce(v_vatual, 0) - coalesce(v_val, 0)) >= v_min;
  end if;
  update public.dfp_contencioso set status = v_res, decisao = left(trim(p_texto), 4000), decidido_em = now(), decidido_por = p_me.id,
         valor_resultante = v_val, documento_sei_decisao = nullif(btrim(coalesce(p_documento_sei, '')), ''), autoridade_papel = p_me.role,
         conhecida = coalesce(conhecida, true), suspende_exigibilidade = false, reexame_pendente = v_ree, ultima_movimentacao = now()
   where id = v_c.id;
  perform app.auditar('CONTENCIOSO_DECIDIDO', 'documento', v_c.documento_id, jsonb_build_object('instancia', v_c.instancia, 'resultado', v_res,
    'valor_resultante', v_val, 'reexame_pendente', v_ree, 'conhecida_de_oficio', v_c.conhecida is null, 'documento_sei', p_documento_sei), p_me.tenant_id);
  if v_res = 'PARCIAL' and v_val is null then
    perform app.integracao_pendencia_abrir(p_me.tenant_id, 'VALOR_A_CONFIRMAR', 'Decisão parcialmente procedente sem o valor resultante: informe o valor decidido',
      (app.cobranca_conector_ecidade(p_me.tenant_id)).id, v_c.documento_id, null, 'DECISAO_PARCIAL_SEM_VALOR', jsonb_build_object('contencioso_id', v_c.id));
  end if;
  -- decisão depois da constituição (recurso conhecido de ofício, decisão tardia): §3.6
  if not v_ree then
    select * into k from public.dfp_auto_constituicao x where x.documento_id = v_doc.id and x.anulada_em is null;
    if v_res = 'PROCEDENTE' and (k.documento_id is not null or app.auto_lancado(v_doc.id, v_doc.tenant_id)) then
      v_cob := app.cobranca_cancelar(v_doc, 'RECURSO_PROCEDENTE', null, p_texto, p_documento_sei, p_me.id);
    elsif v_res = 'PARCIAL' and v_val is not null and k.documento_id is not null and v_val <> k.valor_definitivo then
      v_cob := app.cobranca_cancelar(v_doc, 'SUBSTITUICAO_VALOR', v_val, p_texto, p_documento_sei, p_me.id);
    end if;
  end if;
  return jsonb_strip_nulls(jsonb_build_object('status', v_res, 'valor_resultante', v_val, 'reexame_pendente', v_ree,
    'conhecida_de_oficio', v_c.conhecida is null, 'cobranca', v_cob));
end $$;

-- app da 2.13 (3 argumentos): mesmo núcleo; PARCIAL sem valor é aceita, mas a constituição fica impedida até o valor
create or replace function public.dfp_contencioso_decidir(p_id uuid, p_resultado text, p_texto text) returns jsonb
language plpgsql security definer set search_path = ''
as $$ begin
  return app.contencioso_decidir(app.exigir_servidor(), p_id, p_resultado, p_texto, null, null, true);
end $$;

-- v3 (2.14): valor resultante obrigatório na PARCIAL; número do documento SEI da decisão
create or replace function public.dfp_contencioso_decidir(p_id uuid, p_resultado text, p_texto text, p_valor_resultante numeric,
  p_documento_sei text default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$ begin
  return app.contencioso_decidir(app.exigir_servidor(), p_id, p_resultado, p_texto, p_valor_resultante, p_documento_sei, false);
end $$;

-- completa o valor de decisão PARCIAL registrada sem ele (app da 2.13)
create or replace function public.dfp_contencioso_valor_resultante(p_id uuid, p_valor numeric, p_texto text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_c public.dfp_contencioso; v_doc public.dfp_documentos; v_orig numeric;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'contencioso', 'Contencioso e Pós-Autuação');
  select * into v_c from public.dfp_contencioso c where c.id = p_id and c.tenant_id = v_me.tenant_id for update;
  if v_c.id is null then raise exception 'DFP: processo não encontrado' using errcode = '22023'; end if;
  if not app.contencioso_autoridade(v_me, v_c.instancia) then raise exception 'DFP: restrito à autoridade julgadora da instância' using errcode = '42501'; end if;
  if v_c.status <> 'PARCIAL' or v_c.valor_resultante is not null then
    raise exception 'DFP: só decisão parcialmente procedente sem valor recebe o valor resultante' using errcode = '22023';
  end if;
  if p_valor is null or p_valor <= 0 or p_valor <> round(p_valor, 2) or p_valor >= 1000000000 or length(btrim(coalesce(p_texto, ''))) < 10 then
    raise exception 'DFP: informe o valor resultante e a referência da decisão (mínimo 10 caracteres)' using errcode = '22023';
  end if;
  select * into v_doc from public.dfp_documentos d where d.id = v_c.documento_id;
  v_orig := (app.auto_valor_garantir(v_doc)).valor_originario;
  if v_orig is not null and p_valor > v_orig and v_c.agravamento_cientificado_em is null then
    raise exception 'DFP: agravamento da sanção exige ciência prévia ao recorrente para alegações (Lei 9.784, art. 64, parágrafo único)' using errcode = '22023';
  end if;
  update public.dfp_contencioso set valor_resultante = p_valor, ultima_movimentacao = now() where id = v_c.id;
  perform app.integracao_pendencia_resolver(v_me.tenant_id, 'VALOR_A_CONFIRMAR', null, v_doc.id, v_me.id, jsonb_build_object('valor_resultante', p_valor));
  perform app.auditar('VALOR_RESULTANTE_INFORMADO', 'documento', v_doc.id, jsonb_build_object('contencioso_id', v_c.id, 'valor', p_valor,
    'referencia', left(btrim(p_texto), 500)), v_me.tenant_id);
  return jsonb_build_object('valor_resultante', p_valor);
end $$;

-- ciência da decisão (G-02): abre o prazo de recurso (1º dia útil seguinte); gravação única; andamento no SEI
create or replace function public.dfp_contencioso_ciencia_decisao(p_id uuid, p_data date, p_meio text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_c public.dfp_contencioso; v_meio text := upper(btrim(coalesce(p_meio, '')));
        v_final boolean; v_prazo date; v_cfg jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'contencioso', 'Contencioso e Pós-Autuação');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: a ciência da decisão é registrada pela chefia/cartório' using errcode = '42501'; end if;
  select * into v_c from public.dfp_contencioso c where c.id = p_id and c.tenant_id = v_me.tenant_id for update;
  if v_c.id is null then raise exception 'DFP: processo não encontrado' using errcode = '22023'; end if;
  if v_c.status not in ('PROCEDENTE', 'IMPROCEDENTE', 'PARCIAL', 'NAO_CONHECIDO') then raise exception 'DFP: registre a ciência depois da decisão' using errcode = '22023'; end if;
  if v_c.ciencia_decisao_em is not null then
    raise exception 'DFP: ciência da decisão já registrada em % (gravação única)', to_char(v_c.ciencia_decisao_em, 'DD/MM/YYYY') using errcode = '22023';
  end if;
  if v_meio not in ('PESSOAL', 'AR', 'EDITAL', 'ELETRONICO', 'COMPARECIMENTO', 'DOMICILIO_ELETRONICO') then
    raise exception 'DFP: meio da ciência inválido (PESSOAL, AR, EDITAL, ELETRONICO, COMPARECIMENTO, DOMICILIO_ELETRONICO)' using errcode = '22023';
  end if;
  if p_data is null or p_data > app.hoje(v_me.tenant_id) or p_data < (coalesce(v_c.decidido_em, now()) at time zone app.fuso(v_me.tenant_id))::date then
    raise exception 'DFP: data da ciência inválida (entre a decisão e hoje)' using errcode = '22023';
  end if;
  v_cfg := app.cfg_cobranca(v_me.tenant_id);
  v_final := v_c.instancia >= app.cfg_int(v_cfg->'prazos', 'instancias', 2, 1, 2) or v_c.decisao_final;
  if not v_final and v_c.status in ('IMPROCEDENTE', 'PARCIAL') then v_prazo := app.contencioso_prazo_recurso(v_me.tenant_id, p_data); end if;
  update public.dfp_contencioso set ciencia_decisao_em = p_data, ciencia_decisao_meio = v_meio, prazo_recurso_vencimento = v_prazo, ultima_movimentacao = now()
   where id = v_c.id;
  perform app.auditar('CIENCIA_DECISAO_REGISTRADA', 'documento', v_c.documento_id, jsonb_build_object('contencioso_id', v_c.id, 'instancia', v_c.instancia,
    'data', p_data, 'meio', v_meio, 'prazo_recurso_vencimento', v_prazo, 'decisao_final', v_final), v_me.tenant_id);
  perform app.cobranca_sei(v_c.documento_id, 'andamento', jsonb_build_object('tipo', 'CIENCIA_DECISAO', 'referencia', v_c.instancia || ':' || p_data,
    'texto', 'Ciência da decisão de ' || v_c.instancia || 'ª instância em ' || to_char(p_data, 'DD/MM/YYYY')
             || coalesce('; prazo de recurso até ' || to_char(v_prazo, 'DD/MM/YYYY'), '')));
  return jsonb_strip_nulls(jsonb_build_object('ciencia_decisao_em', p_data, 'prazo_recurso_vencimento', v_prazo, 'decisao_final', v_final));
end $$;

-- ciência prévia ao recorrente antes de decisão que agrave a sanção (B-04)
create or replace function public.dfp_contencioso_cientificar_agravamento(p_id uuid, p_data date, p_referencia text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_c public.dfp_contencioso;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'contencioso', 'Contencioso e Pós-Autuação');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: restrito à chefia' using errcode = '42501'; end if;
  select * into v_c from public.dfp_contencioso c where c.id = p_id and c.tenant_id = v_me.tenant_id for update;
  if v_c.id is null or v_c.status <> 'EM_ANALISE' then raise exception 'DFP: processo não encontrado ou já decidido' using errcode = '22023'; end if;
  if p_data is null or p_data > app.hoje(v_me.tenant_id) or length(btrim(coalesce(p_referencia, ''))) < 3 then
    raise exception 'DFP: informe a data e a referência da intimação para alegações' using errcode = '22023';
  end if;
  update public.dfp_contencioso set agravamento_cientificado_em = p_data, agravamento_referencia = left(btrim(p_referencia), 300), ultima_movimentacao = now()
   where id = v_c.id;
  perform app.auditar('AGRAVAMENTO_CIENTIFICADO', 'documento', v_c.documento_id, jsonb_build_object('contencioso_id', v_c.id, 'data', p_data,
    'referencia', left(btrim(p_referencia), 300)), v_me.tenant_id);
  return jsonb_build_object('agravamento_cientificado_em', p_data);
end $$;

-- reexame necessário (recurso de ofício, B-03): confirma ou reforma a decisão favorável; a reforma é decisão final e precisa de ciência
create or replace function public.dfp_contencioso_reexame(p_id uuid, p_confirma boolean, p_texto text, p_valor numeric default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_c public.dfp_contencioso; v_doc public.dfp_documentos; v_orig numeric; v_novo text;
        v_val numeric; v_cob jsonb; k public.dfp_auto_constituicao;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'contencioso', 'Contencioso e Pós-Autuação');
  if not app.contencioso_autoridade(v_me, 2) then raise exception 'DFP: o reexame necessário é decidido pela autoridade superior (2ª instância)' using errcode = '42501'; end if;
  select * into v_c from public.dfp_contencioso c where c.id = p_id and c.tenant_id = v_me.tenant_id for update;
  if v_c.id is null or not v_c.reexame_pendente then raise exception 'DFP: não há reexame pendente neste processo' using errcode = '22023'; end if;
  if p_confirma is null or length(btrim(coalesce(p_texto, ''))) < 10 then raise exception 'DFP: informe a decisão do reexame e a fundamentação' using errcode = '22023'; end if;
  select * into v_doc from public.dfp_documentos d where d.id = v_c.documento_id;
  if p_confirma then
    update public.dfp_contencioso set reexame_pendente = false, reexame_decidido_em = now(), reexame_resultado = 'CONFIRMADA',
           decisao = left(coalesce(decisao, '') || ' | Reexame (confirmada): ' || btrim(p_texto), 4000), ultima_movimentacao = now() where id = v_c.id;
    v_novo := v_c.status; v_val := v_c.valor_resultante;
  else
    v_orig := (select x.valor_originario from public.dfp_auto_valor x where x.documento_id = v_doc.id);
    if p_valor is not null and (p_valor <= 0 or p_valor <> round(p_valor, 2)) then raise exception 'DFP: valor inválido' using errcode = '22023'; end if;
    if p_valor is not null and v_orig is not null and p_valor > v_orig then
      raise exception 'DFP: o reexame não agrava além do valor do auto' using errcode = '22023';
    end if;
    v_novo := case when p_valor is null or (v_orig is not null and p_valor = v_orig) then 'IMPROCEDENTE' else 'PARCIAL' end;
    v_val := case when v_novo = 'PARCIAL' then p_valor end;
    update public.dfp_contencioso set status = v_novo, valor_resultante = v_val, reexame_pendente = false, reexame_decidido_em = now(),
           reexame_resultado = 'REFORMADA', decisao_final = true, ciencia_decisao_em = null, ciencia_decisao_meio = null, prazo_recurso_vencimento = null,
           decisao = left(coalesce(decisao, '') || ' | Reexame (reformada): ' || btrim(p_texto), 4000), ultima_movimentacao = now() where id = v_c.id;
  end if;
  perform app.auditar('REEXAME_DECIDIDO', 'documento', v_c.documento_id, jsonb_build_object('contencioso_id', v_c.id, 'confirmada', p_confirma,
    'resultado', v_novo, 'valor_resultante', v_val), v_me.tenant_id);
  select * into k from public.dfp_auto_constituicao x where x.documento_id = v_doc.id and x.anulada_em is null;
  if p_confirma and v_novo = 'PROCEDENTE' and (k.documento_id is not null or app.auto_lancado(v_doc.id, v_doc.tenant_id)) then
    v_cob := app.cobranca_cancelar(v_doc, 'RECURSO_PROCEDENTE', null, p_texto, null, v_me.id);
  elsif p_confirma and v_novo = 'PARCIAL' and v_val is not null and k.documento_id is not null and v_val <> k.valor_definitivo then
    v_cob := app.cobranca_cancelar(v_doc, 'SUBSTITUICAO_VALOR', v_val, p_texto, null, v_me.id);
  end if;
  return jsonb_strip_nulls(jsonb_build_object('resultado', case when p_confirma then 'CONFIRMADA' else 'REFORMADA' end, 'status', v_novo,
    'valor_resultante', v_val, 'cobranca', v_cob));
end $$;

-- ---------------------------------------------------------------------------------------------- 15. lançamento e painel (app)
-- "Lançar no tributário" v3 (§3.4): constitui (uma vez) e envia. e-Cidade: real só homologado (E3), senão simulação; modo MANUAL
-- devolve a guia. Conectores do tributário da 2.13.1 (TRIBUTARIO; CADASTRO_BIC_REGIN que assina multa.*): multa.definitiva v1.
-- Sem conector nenhum: recusa (B3). A cobrança vai a ENVIADO — LANCADO só com o retorno (B-07).
create or replace function public.dfp_contencioso_lancar(p_documento_id text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_doc public.dfp_documentos; v_ec public.dfp_conectores; v_leg integer; r jsonb; r2 jsonb;
        k public.dfp_auto_constituicao; n integer; v_cob text;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'contencioso', 'Contencioso e Pós-Autuação');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: lançamento restrito à chefia' using errcode = '42501'; end if;
  select * into v_doc from public.dfp_documentos o where o.id = p_documento_id and o.tenant_id = v_me.tenant_id for update;
  if v_doc.id is null or v_doc.tipo <> 'AUTO DE INFRAÇÃO' then
    raise exception 'DFP: só auto de infração é lançado (documento não encontrado ou de outro tipo)' using errcode = '22023';
  end if;
  if v_doc.status_doc in ('CANCELADO', 'RETIFICADO', 'RASCUNHO') then raise exception 'DFP: auto cancelado, retificado ou não emitido não é lançado' using errcode = '22023'; end if;
  v_ec := app.cobranca_conector_ecidade(v_me.tenant_id);
  if v_ec.id is not null and not app.integracao_tem_modulo(v_me.tenant_id, 'ECIDADE') then v_ec := null; end if;
  select count(*) into v_leg from public.dfp_conectores c
   where c.tenant_id = v_me.tenant_id and c.ativo and c.sistema = 'GENERICO' and app.conector_tributario(c.tipo, c.eventos)
     and ('multa.definitiva' = any(c.eventos) or 'multa.*' = any(c.eventos));
  if v_ec.id is null and v_leg = 0 then
    raise exception 'DFP: nenhum conector ativo do sistema tributário (e-Cidade ou "Sistema tributário (multa definitiva)") recebe a multa — nada foi lançado. O administrador cadastra o conector em Administração → Integrações; até lá, lance a multa no tributário e registre no Processo de cobrança do auto.'
      using errcode = '22023';
  end if;
  select b.situacao into v_cob from public.dfp_auto_cobranca b where b.documento_id = v_doc.id;
  if (v_cob is not null and v_cob <> 'AGUARDANDO') or app.auto_lancado(v_doc.id, v_doc.tenant_id) then
    raise exception 'DFP: auto já enviado/lançado no tributário (situação: %)', coalesce(v_cob, 'LANCADO') using errcode = '22023';
  end if;
  r := app.constituir_definitivo_det(v_doc, v_me.id, true);
  if r->>'status' = 'NAO_DEFINITIVO' then
    if r->>'situacao' = 'CARENCIA_PROTOCOLO' then
      raise exception 'DFP: prazo vencido, mas o lançamento aguarda a carência de protocolo em trânsito até % (defesa postada no prazo ainda pode chegar)',
        to_char((r->>'carencia_ate')::date, 'DD/MM/YYYY') using errcode = '22023';
    end if;
    raise exception 'DFP: só auto definitivo é lançado (situação: %)', r->>'situacao' using errcode = '22023';
  elsif r->>'status' in ('BLOQUEADO', 'PENDENCIA') then
    raise exception 'DFP: %', r->>'mensagem' using errcode = '22023';
  end if;
  select * into k from public.dfp_auto_constituicao x where x.documento_id = v_doc.id and x.anulada_em is null;
  if v_ec.id is not null then
    r2 := app.cobranca_enviar(v_doc, v_me.id, true);
    if r2->>'status' = 'ENVIADO' then
      -- relançamento depois de descarte gera versão nova: devolve a constituição vigente
      select * into k from public.dfp_auto_constituicao x where x.documento_id = v_doc.id and x.anulada_em is null;
      return jsonb_build_object('status', 'ENVIADO', 'eventos', 1, 'situacao', 'ENVIADO', 'evento_uuid', r2->'evento_uuid', 'versao', k.versao,
        'constituicao', jsonb_build_object('data', k.data_constituicao, 'fundamento', k.fundamento, 'valor', k.valor_definitivo, 'vencimento', k.vencimento_pagamento));
    elsif r2->>'status' in ('SIMULACAO', 'SIMULACAO_JA_FEITA') then
      return jsonb_build_object('status', r2->>'status', 'eventos', 0, 'situacao', 'AGUARDANDO', 'simulacao', true, 'bloqueios', r2->'bloqueios',
        'mensagem', 'e-Cidade em simulação (homologação): o lançamento foi só simulado; o real sai depois da homologação');
    elsif r2->>'status' = 'MANUAL' then
      return jsonb_build_object('status', 'MANUAL', 'eventos', 0, 'situacao', 'AGUARDANDO', 'versao', k.versao,
        'mensagem', 'e-Cidade em modo manual: lance pela guia de implantação e informe o numpre na cobrança do auto');
    elsif r2->>'status' = 'JA_ENVIADO' then
      return jsonb_build_object('status', 'JA_ENVIADO', 'eventos', 0, 'situacao', 'ENVIADO');
    end if;
    raise exception 'DFP: lançamento não enviado (%): %', r2->>'status', coalesce(r2->>'mensagem', array_to_string(array(select jsonb_array_elements_text(coalesce(r2->'bloqueios', '[]'::jsonb))), '; '))
      using errcode = '22023';
  end if;
  -- conector do tributário da 2.13.1 (webhook): multa.definitiva v1, uma por versão
  insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload, chave_idempotencia, versao)
  select v_me.tenant_id, c.id, 'multa.definitiva', v_doc.id,
         jsonb_build_object('evento', 'multa.definitiva', 'tenant_id', v_me.tenant_id, 'documento_id', v_doc.id, 'numero', v_doc.numero_doc,
                            'contribuinte', v_doc.razao_social, 'documento_fiscal', v_doc.cnpj, 'inscricao', v_doc.inscricao,
                            'valor', v_doc.payload->>'multa', 'valor_definitivo', k.valor_definitivo, 'vencimento_pagamento', k.vencimento_pagamento,
                            'data_constituicao', k.data_constituicao, 'fundamento_constituicao', k.fundamento, 'versao_constituicao', k.versao,
                            'data_fato', v_doc.data_fato, 'emitido_em', v_doc.emitido_em),
         v_me.tenant_id || ':' || v_doc.id || ':multa.definitiva:v' || k.versao, 1
    from public.dfp_conectores c
   where c.tenant_id = v_me.tenant_id and c.ativo and c.sistema = 'GENERICO' and app.conector_tributario(c.tipo, c.eventos)
     and ('multa.definitiva' = any(c.eventos) or 'multa.*' = any(c.eventos))
  on conflict (conector_id, chave_idempotencia) where chave_idempotencia is not null do nothing;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'DFP: a multa desta versão já foi enviada ao sistema tributário' using errcode = '22023'; end if;
  perform app.auditar('MULTA_LANCADA', 'documento', v_doc.id, jsonb_build_object('conectores', n, 'versao', k.versao), v_me.tenant_id);
  perform app.cobranca_mudar(v_doc.id, v_doc.tenant_id, 'ENVIADO', jsonb_build_object('versao_constituicao', k.versao, 'valor', k.valor_definitivo,
    'vencimento', k.vencimento_pagamento), 'SISTEMA', v_me.id);
  return jsonb_build_object('status', 'ENVIADO', 'eventos', n, 'situacao', 'ENVIADO', 'versao', k.versao);
end $$;

-- painel do contencioso v3: situação compatível (2.13) + processual + constituição + cobrança; A8: "PRESCRITO" só com lei
-- municipal de prescrição intercorrente (Tema 1.294/STJ); sem lei, só alerta de razoável duração (CF art. 5º LXXVIII)
create or replace function public.dfp_contencioso_painel() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_hoje date := app.hoje(v_me.tenant_id); v_t public.dfp_tenants; v_cfg jsonb;
        v_lei text; v_presc integer; v_alerta integer; v_def integer;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'contencioso', 'Contencioso e Pós-Autuação');
  select * into v_t from public.dfp_tenants where id = v_me.tenant_id;
  v_cfg := app.cfg_cobranca(v_me.tenant_id);
  v_lei := nullif(btrim(coalesce(v_cfg->'fundamento'->>'lei_prescricao_intercorrente', '')), '');
  v_presc := case when v_lei is not null then coalesce(case when coalesce(v_cfg->'prazos'->>'prescricao_intercorrente_dias', '') ~ '^[0-9]{2,4}$'
                                                            then (v_cfg->'prazos'->>'prescricao_intercorrente_dias')::integer end, 1095) end;
  v_alerta := app.cfg_int(v_cfg->'prazos', 'alerta_parado_dias', 365, 30, 3650);
  v_def := coalesce(nullif(v_t.canais->>'prazo_defesa_intimacao', '')::int, 30);
  return jsonb_build_object('prescricao_dias', v_presc, 'lei_prescricao_intercorrente', v_lei, 'alerta_parado_dias', v_alerta,
    'autos', coalesce((select jsonb_agg(x order by x->>'emitido_em' desc) from (
      select jsonb_build_object('documento_id', o.id, 'numero', o.numero_doc, 'razao', o.razao_social, 'emitido_em', o.emitido_em::date,
        'multa', coalesce(o.payload->>'multa', ''), 'multa_valor', (app.auto_valor_atual(o)->>'valor')::numeric,
        'situacao', app.situacao_auto(o, v_hoje, v_def), 'processo', app.auto_processo(o, v_hoje, v_def),
        'constituicao', (select jsonb_build_object('versao', k.versao, 'data', k.data_constituicao, 'fundamento', k.fundamento, 'valor', k.valor_definitivo,
                                                   'vencimento', k.vencimento_pagamento)
                           from public.dfp_auto_constituicao k where k.documento_id = o.id and k.anulada_em is null),
        'cobranca', (select jsonb_strip_nulls(jsonb_build_object('situacao', b.situacao, 'numpre', b.numpre, 'vencimento', b.vencimento,
                                                   'valor_lancado', b.valor_lancado, 'valor_atualizado', b.valor_atualizado, 'numero_cda', b.numero_cda,
                                                   'simulacao', b.simulacao->>'situacao', 'ultimo_erro', b.ultimo_erro))
                       from public.dfp_auto_cobranca b where b.documento_id = o.id),
        'processos', coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', c.id, 'instancia', c.instancia, 'tipo', c.tipo, 'protocolo', c.protocolo,
             'protocolado_em', c.protocolado_em, 'status', c.status, 'suspende', c.suspende_exigibilidade, 'tempestiva', c.tempestiva,
             'conhecida', c.conhecida, 'conhecimento_pendente', c.status = 'EM_ANALISE' and c.conhecida is null and c.tempestiva is false,
             'valor_resultante', c.valor_resultante, 'ciencia_decisao_em', c.ciencia_decisao_em, 'prazo_recurso_vencimento', c.prazo_recurso_vencimento,
             'reexame_pendente', c.reexame_pendente, 'decisao_final', c.decisao_final, 'parado_dias', (v_hoje - c.ultima_movimentacao::date),
             'prescricao', case when c.status = 'EM_ANALISE' then
                 case when v_presc is not null and v_hoje - c.ultima_movimentacao::date >= v_presc then 'PRESCRITO'
                      when v_presc is not null and v_hoje - c.ultima_movimentacao::date >= v_presc - 90 then 'ALERTA'
                      when v_presc is null and v_hoje - c.ultima_movimentacao::date >= v_alerta then 'ALERTA_RAZOAVEL_DURACAO' end end))
             order by c.instancia)
           from public.dfp_contencioso c where c.documento_id = o.id), '[]'::jsonb)) x
      from public.dfp_documentos o
     where o.tenant_id = v_me.tenant_id and o.tipo = 'AUTO DE INFRAÇÃO' and o.status_doc not in ('CANCELADO', 'RETIFICADO', 'RASCUNHO')
       and (v_me.role <> 'fiscal' or o.fiscal_id = v_me.id)
     order by o.emitido_em desc limit 300) q), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------------------------------------- 16. auto: valor, sujeito, revelia, impedimentos, revisão
create or replace function public.dfp_auto_valor_confirmar(p_documento_id text, p_valor numeric, p_memoria jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; k public.dfp_auto_constituicao; r jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: o valor do auto é confirmado pela chefia' using errcode = '42501'; end if;
  v := app.doc_visivel(v_me, p_documento_id);
  if v.tipo <> 'AUTO DE INFRAÇÃO' or v.status_doc in ('CANCELADO', 'RETIFICADO', 'RASCUNHO') then raise exception 'DFP: só auto de infração emitido' using errcode = '22023'; end if;
  if p_valor is null or p_valor <= 0 or p_valor <> round(p_valor, 2) or p_valor >= 1000000000 then raise exception 'DFP: valor inválido (positivo, 2 casas)' using errcode = '22023'; end if;
  if p_memoria is not null and (coalesce(jsonb_typeof(p_memoria), '') <> 'object' or octet_length(p_memoria::text) > 4096) then
    raise exception 'DFP: memória de cálculo inválida (objeto até 4 KB)' using errcode = '22023';
  end if;
  select * into k from public.dfp_auto_constituicao x where x.documento_id = v.id and x.anulada_em is null;
  if k.documento_id is not null and k.valor_definitivo <> p_valor then
    raise exception 'DFP: o auto já foi constituído com R$ % — alteração só por decisão ou revisão (art. 65)', translate(to_char(k.valor_definitivo, 'FM999,999,990.00'), ',.', '.,') using errcode = '22023';
  end if;
  insert into public.dfp_auto_valor as x (documento_id, tenant_id, valor_originario, memoria, origem, confirmado_por, confirmado_em)
  values (v.id, v.tenant_id, p_valor, coalesce(p_memoria, '{}'::jsonb), 'CONFIRMADO_CHEFIA', v_me.id, now())
  on conflict (documento_id) do update set valor_originario = excluded.valor_originario, memoria = case when excluded.memoria = '{}'::jsonb then x.memoria else excluded.memoria end,
     origem = 'CONFIRMADO_CHEFIA', confirmado_por = excluded.confirmado_por, confirmado_em = now(), atualizado_em = now();
  perform app.integracao_pendencia_resolver(v.tenant_id, 'VALOR_A_CONFIRMAR', null, v.id, v_me.id, jsonb_build_object('valor', p_valor));
  perform app.auditar('AUTO_VALOR_CONFIRMADO', 'documento', v.id, jsonb_build_object('valor', p_valor, 'memoria', p_memoria), v.tenant_id);
  r := app.constituir_definitivo_det(v, v_me.id, true);
  return jsonb_build_object('valor', p_valor, 'constituicao', r->>'status');
end $$;

-- sujeito/domicílio confirmados pela chefia: o CPF/CNPJ é o do auto (Súmula 392: erro de sujeito passivo se corrige com novo auto)
create or replace function public.dfp_auto_sujeito_confirmar(p_documento_id text, p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_docn text; v_nome text; d jsonb; v_og text; v_nat text; r jsonb;
        v_mun_nome text;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: o sujeito passivo é confirmado pela chefia' using errcode = '42501'; end if;
  v := app.doc_visivel(v_me, p_documento_id);
  if v.tipo <> 'AUTO DE INFRAÇÃO' or v.status_doc in ('CANCELADO', 'RETIFICADO', 'RASCUNHO') then raise exception 'DFP: só auto de infração emitido' using errcode = '22023'; end if;
  if p is null or coalesce(jsonb_typeof(p), '') <> 'object' then raise exception 'DFP: dados do sujeito inválidos' using errcode = '22023'; end if;
  v_docn := app.doc_norm(v.cnpj);
  if coalesce(p->>'cpf_cnpj', '') <> '' and app.doc_norm(p->>'cpf_cnpj') <> v_docn then
    raise exception 'DFP: o sujeito passivo é o do auto (CPF/CNPJ do documento): erro de sujeito se corrige com novo auto (Súmula 392/STJ)' using errcode = '22023';
  end if;
  if length(v_docn) not in (11, 14) or (length(v_docn) = 11 and not app.cpf_valido(v_docn)) or (length(v_docn) = 14 and not app.cnpj_valido(v_docn)) then
    raise exception 'DFP: o auto não tem CPF/CNPJ válido: o lançamento automático exige o documento (C-01)' using errcode = '22023';
  end if;
  v_nat := case length(v_docn) when 11 then 'PF' else 'PJ' end;
  v_nome := left(btrim(regexp_replace(coalesce(nullif(p->>'nome', ''), v.razao_social, ''), '[[:space:]]+', ' ', 'g')), 150);
  if length(v_nome) < 3 then raise exception 'DFP: nome do autuado inválido' using errcode = '22023'; end if;
  d := p->'domicilio';
  if coalesce(jsonb_typeof(d), '') <> 'object' then raise exception 'DFP: informe o domicílio (logradouro, número, bairro, município IBGE, UF, CEP, origem)' using errcode = '22023'; end if;
  v_og := upper(coalesce(d->>'origem', ''));
  if v_og not in ('CADASTRO_MOBILIARIO', 'BRASILAPI', 'DECLARADO_AUTUADO', 'CHEFIA', 'ATO') then
    raise exception 'DFP: origem do domicílio: CADASTRO_MOBILIARIO, BRASILAPI, DECLARADO_AUTUADO, CHEFIA ou ATO (local da infração — não cria CGM)' using errcode = '22023';
  end if;
  if btrim(coalesce(d->>'logradouro', '')) = '' or coalesce(regexp_replace(d->>'municipio_ibge', '[^0-9]', '', 'g'), '') !~ '^[0-9]{7}$'
     or upper(coalesce(d->>'uf', '')) !~ '^[A-Z]{2}$' or (coalesce(d->>'cep', '') <> '' and regexp_replace(d->>'cep', '[^0-9]', '', 'g') !~ '^[0-9]{8}$') then
    raise exception 'DFP: domicílio incompleto (logradouro, município IBGE com 7 dígitos, UF e CEP com 8 dígitos)' using errcode = '22023';
  end if;
  -- nome do município (opcional, só exibição): o informado agora; senão o que já estava anotado, se o município (IBGE) não mudou
  v_mun_nome := coalesce(nullif(left(btrim(regexp_replace(coalesce(d->>'municipio_nome', ''), '[[:cntrl:][:space:]]+', ' ', 'g')), 80), ''),
    (select x.domicilio->>'municipio_nome' from public.dfp_auto_sujeito x where x.documento_id = v.id
      and x.domicilio->>'municipio_ibge' = regexp_replace(d->>'municipio_ibge', '[^0-9]', '', 'g')));
  insert into public.dfp_auto_sujeito as x (documento_id, tenant_id, natureza, nome, cpf_cnpj, inscricao_municipal, matricula_imovel, domicilio, origem, confirmado_por, atualizado_em)
  values (v.id, v.tenant_id, v_nat, v_nome, v_docn, nullif(left(btrim(coalesce(p->>'inscricao_municipal', v.inscricao, '')), 30), ''),
          nullif(left(btrim(coalesce(p->>'matricula_imovel', '')), 30), ''),
          jsonb_build_object('logradouro', left(btrim(d->>'logradouro'), 100), 'numero', left(coalesce(d->>'numero', ''), 20),
            'complemento', left(coalesce(d->>'complemento', ''), 100), 'bairro', left(coalesce(d->>'bairro', ''), 60),
            'municipio_ibge', regexp_replace(d->>'municipio_ibge', '[^0-9]', '', 'g'), 'uf', upper(d->>'uf'),
            'cep', regexp_replace(coalesce(d->>'cep', ''), '[^0-9]', '', 'g'), 'origem', v_og)
            || jsonb_strip_nulls(jsonb_build_object('municipio_nome', v_mun_nome)), 'CHEFIA', v_me.id, now())
  on conflict (documento_id) do update set natureza = excluded.natureza, nome = excluded.nome, inscricao_municipal = excluded.inscricao_municipal,
     matricula_imovel = excluded.matricula_imovel, domicilio = excluded.domicilio, origem = 'CHEFIA', confirmado_por = excluded.confirmado_por, atualizado_em = now();
  perform app.integracao_pendencia_resolver(v.tenant_id, t.x, null, v.id, v_me.id, jsonb_build_object('acao', 'CONFIRMAR_SUJEITO'))
     from unnest(array['DADOS_INCOMPLETOS', 'DOMICILIO_NAO_CONFIRMADO']) t(x);
  perform app.auditar('AUTO_SUJEITO_CONFIRMADO', 'documento', v.id, jsonb_build_object('natureza', v_nat, 'origem_domicilio', v_og,
    'municipio_ibge', d->>'municipio_ibge'), v.tenant_id);
  r := app.constituir_definitivo_det(v, v_me.id, true);
  return jsonb_build_object('status', 'ok', 'constituicao', r->>'status');
end $$;

-- termo de revelia (quando a lei exige: cobranca.prazos.termo_revelia)
create or replace function public.dfp_auto_registrar_revelia(p_documento_id text, p_data date, p_referencia text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_proc jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'contencioso', 'Contencioso e Pós-Autuação');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: o termo de revelia é registrado pela chefia' using errcode = '42501'; end if;
  v := app.doc_visivel(v_me, p_documento_id);
  v_proc := app.auto_processo(v, app.hoje(v.tenant_id), null);
  if v_proc->>'situacao' not in ('AGUARDANDO_TERMO_REVELIA', 'CARENCIA_PROTOCOLO', 'DEFINITIVO') or v_proc ? 'decisao' or (v_proc->>'defesa') is not null then
    raise exception 'DFP: termo de revelia só depois do prazo de defesa vencido sem defesa (situação: %)', v_proc->>'situacao' using errcode = '22023';
  end if;
  if p_data is null or p_data > app.hoje(v.tenant_id) or p_data <= (v_proc->>'prazo_defesa_vencimento')::date or length(btrim(coalesce(p_referencia, ''))) < 3 then
    raise exception 'DFP: informe a data (depois do prazo de defesa) e a referência do termo' using errcode = '22023';
  end if;
  insert into public.dfp_auto_revelia (documento_id, tenant_id, data, referencia, registrado_por)
  values (v.id, v.tenant_id, p_data, left(btrim(p_referencia), 300), v_me.id)
  on conflict (documento_id) do nothing;
  if not found then raise exception 'DFP: termo de revelia já registrado (gravação única)' using errcode = '22023'; end if;
  perform app.auditar('TERMO_REVELIA_REGISTRADO', 'documento', v.id, jsonb_build_object('data', p_data, 'referencia', left(btrim(p_referencia), 300)), v.tenant_id);
  return jsonb_build_object('data', p_data, 'situacao', app.situacao_processual_auto(v, app.hoje(v.tenant_id)));
end $$;

-- suspensão judicial / óbito (B-05): impedem a constituição; com cobrança em curso, a suspensão leva a SUSPENSO_JUDICIAL (ato
-- registrado pela Procuradoria) e o encerramento devolve à situação anterior
create or replace function public.dfp_auto_impedimento(p_documento_id text, p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_acao text := upper(coalesce(p->>'acao', 'REGISTRAR'));
        v_tipo text := upper(coalesce(p->>'tipo', '')); v_data date; i public.dfp_auto_impedimentos; b public.dfp_auto_cobranca; v_id bigint; v_r jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: impedimentos são registrados pela chefia/Procuradoria' using errcode = '42501'; end if;
  v := app.doc_visivel(v_me, p_documento_id);
  if v.tipo <> 'AUTO DE INFRAÇÃO' then raise exception 'DFP: só auto de infração' using errcode = '22023'; end if;
  v_data := case when coalesce(p->>'data', '') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then (p->>'data')::date else app.hoje(v.tenant_id) end;
  if v_data > app.hoje(v.tenant_id) then raise exception 'DFP: data no futuro' using errcode = '22023'; end if;
  select * into b from public.dfp_auto_cobranca x where x.documento_id = v.id;
  if v_acao = 'REGISTRAR' then
    if v_tipo not in ('SUSPENSAO_JUDICIAL', 'OBITO') or length(btrim(coalesce(p->>'referencia', ''))) < 3 then
      raise exception 'DFP: tipo (SUSPENSAO_JUDICIAL ou OBITO) e referência (processo judicial, certidão) obrigatórios' using errcode = '22023';
    end if;
    if exists (select 1 from public.dfp_auto_impedimentos x where x.documento_id = v.id and x.tipo = v_tipo and x.encerrado_em is null) then
      raise exception 'DFP: já há % ativo para este auto', v_tipo using errcode = '22023';
    end if;
    insert into public.dfp_auto_impedimentos (documento_id, tenant_id, tipo, referencia, desde, registrado_por)
    values (v.id, v.tenant_id, v_tipo, left(btrim(p->>'referencia'), 300), v_data, v_me.id) returning id into v_id;
    if v_tipo = 'SUSPENSAO_JUDICIAL' and b.situacao in ('LANCADO', 'COBRANCA_ADMINISTRATIVA', 'PARCELADO', 'DIVIDA_ATIVA', 'PROTESTADO', 'EXECUCAO_FISCAL') then
      v_r := app.cobranca_mudar(v.id, v.tenant_id, 'SUSPENSO_JUDICIAL', jsonb_build_object('observacao', 'Suspensão judicial: ' || left(btrim(p->>'referencia'), 200)),
        'MANUAL', v_me.id);
    elsif v_tipo = 'OBITO' and b.situacao is not null and b.situacao not in ('AGUARDANDO', 'PAGO', 'EXTINTO') then
      perform app.integracao_pendencia_abrir(v.tenant_id, 'REQUER_ATO_PROCURADORIA', 'Óbito do autuado registrado com cobrança em ' || b.situacao
        || ': decisão da Procuradoria (cobrança do espólio ou arquivamento)', (app.cobranca_conector_ecidade(v.tenant_id)).id, v.id, null, 'OBITO', '{}'::jsonb);
    end if;
    perform app.auditar('AUTO_IMPEDIMENTO_REGISTRADO', 'documento', v.id, jsonb_build_object('id', v_id, 'tipo', v_tipo, 'desde', v_data), v.tenant_id);
    return jsonb_strip_nulls(jsonb_build_object('id', v_id, 'tipo', v_tipo, 'cobranca', v_r));
  elsif v_acao = 'ENCERRAR' then
    select * into i from public.dfp_auto_impedimentos x where x.documento_id = v.id and x.encerrado_em is null
       and (x.id = case when coalesce(p->>'id', '') ~ '^[0-9]+$' then (p->>'id')::bigint end or x.tipo = v_tipo) order by x.id desc limit 1 for update;
    if i.id is null then raise exception 'DFP: impedimento ativo não encontrado' using errcode = '22023'; end if;
    if length(btrim(coalesce(p->>'texto', ''))) < 10 then raise exception 'DFP: informe o fundamento do encerramento (mínimo 10 caracteres)' using errcode = '22023'; end if;
    update public.dfp_auto_impedimentos set encerrado_em = v_data, encerramento = left(btrim(p->>'texto'), 500) where id = i.id;
    if i.tipo = 'SUSPENSAO_JUDICIAL' and b.situacao = 'SUSPENSO_JUDICIAL' and b.suspensao_origem = 'MANUAL' and b.situacao_anterior is not null then
      v_r := app.cobranca_mudar(v.id, v.tenant_id, b.situacao_anterior, '{}'::jsonb, 'MANUAL', v_me.id);
    end if;
    perform app.auditar('AUTO_IMPEDIMENTO_ENCERRADO', 'documento', v.id, jsonb_build_object('id', i.id, 'tipo', i.tipo, 'encerrado_em', v_data), v.tenant_id);
    return jsonb_strip_nulls(jsonb_build_object('id', i.id, 'encerrado_em', v_data, 'cobranca', v_r));
  end if;
  raise exception 'DFP: ação inválida (REGISTRAR ou ENCERRAR)' using errcode = '22023';
end $$;

-- revisão de ofício (Lei 9.784, art. 65: a qualquer tempo, sem agravar): ANULAR ou REDUZIR; depois da constituição aplica a §3.6
create or replace function public.dfp_auto_revisar(p_documento_id text, p_acao text, p_valor numeric, p_texto text, p_documento_sei text default null)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_acao text := upper(btrim(coalesce(p_acao, ''))); v_atual numeric;
        v_id bigint; v_cob jsonb; k public.dfp_auto_constituicao;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'contencioso', 'Contencioso e Pós-Autuação');
  if not app.contencioso_autoridade(v_me, 2) then raise exception 'DFP: a revisão de ofício é da autoridade superior (2ª instância)' using errcode = '42501'; end if;
  v := app.doc_visivel(v_me, p_documento_id);
  if v.tipo <> 'AUTO DE INFRAÇÃO' or v.status_doc in ('CANCELADO', 'RETIFICADO', 'RASCUNHO') then raise exception 'DFP: só auto de infração emitido' using errcode = '22023'; end if;
  if v_acao not in ('ANULAR', 'REDUZIR') or length(btrim(coalesce(p_texto, ''))) < 10 then
    raise exception 'DFP: ação (ANULAR ou REDUZIR) e fundamentação (mínimo 10 caracteres) obrigatórias' using errcode = '22023';
  end if;
  if exists (select 1 from public.dfp_auto_revisoes x where x.documento_id = v.id and x.acao = 'ANULAR') then raise exception 'DFP: auto já anulado em revisão' using errcode = '22023'; end if;
  perform app.auto_valor_garantir(v);
  v_atual := (app.auto_valor_atual(v)->>'valor')::numeric;
  if v_acao = 'REDUZIR' and (p_valor is null or p_valor <= 0 or p_valor <> round(p_valor, 2) or (v_atual is not null and p_valor >= v_atual)) then
    raise exception 'DFP: a revisão só reduz (art. 65, sem agravamento): valor entre 0 e R$ %', coalesce(translate(to_char(v_atual, 'FM999,999,990.00'), ',.', '.,'), '?') using errcode = '22023';
  end if;
  insert into public.dfp_auto_revisoes (documento_id, tenant_id, acao, valor_anterior, valor_novo, texto, documento_sei, revisado_por)
  values (v.id, v.tenant_id, v_acao, v_atual, case when v_acao = 'REDUZIR' then p_valor end, left(btrim(p_texto), 4000), nullif(left(btrim(coalesce(p_documento_sei, '')), 80), ''), v_me.id)
  returning id into v_id;
  perform app.auditar('AUTO_REVISADO', 'documento', v.id, jsonb_build_object('revisao_id', v_id, 'acao', v_acao, 'valor_anterior', v_atual,
    'valor_novo', p_valor), v.tenant_id);
  select * into k from public.dfp_auto_constituicao x where x.documento_id = v.id and x.anulada_em is null;
  if v_acao = 'ANULAR' and (k.documento_id is not null or app.auto_lancado(v.id, v.tenant_id)) then
    v_cob := app.cobranca_cancelar(v, 'REVISAO_ART65', null, p_texto, p_documento_sei, v_me.id);
  elsif v_acao = 'REDUZIR' and k.documento_id is not null then
    v_cob := app.cobranca_cancelar(v, 'SUBSTITUICAO_VALOR', p_valor, 'Revisão (art. 65): ' || p_texto, p_documento_sei, v_me.id);
  end if;
  return jsonb_strip_nulls(jsonb_build_object('revisao_id', v_id, 'acao', v_acao, 'cobranca', v_cob));
end $$;

-- situação completa do auto (detalhe do documento): processual, compatível, constituições, cobrança, valor; sujeito só para a chefia
create or replace function public.dfp_auto_situacao(p_documento_id text) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_hoje date; v_chefia boolean;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  v := app.doc_visivel(v_me, p_documento_id);
  if v.tipo <> 'AUTO DE INFRAÇÃO' then raise exception 'DFP: só auto de infração' using errcode = '22023'; end if;
  v_hoje := app.hoje(v.tenant_id);
  v_chefia := v_me.role in ('coordenador', 'diretor', 'admin');
  return jsonb_build_object('documento_id', v.id, 'numero', v.numero_doc, 'hoje', v_hoje,
    'situacao', app.situacao_auto(v, v_hoje, 30), 'processo', app.auto_processo(v, v_hoje, null), 'valor', app.auto_valor_atual(v),
    'constituicoes', coalesce((select jsonb_agg(jsonb_build_object('versao', k.versao, 'data', k.data_constituicao, 'fundamento', k.fundamento,
        'valor', k.valor_definitivo, 'vencimento', k.vencimento_pagamento, 'data_base_valor', k.data_base_valor, 'exercicio', k.exercicio,
        'substitui_versao', k.substitui_versao, 'anulada_em', k.anulada_em, 'anulada_motivo', k.anulada_motivo) order by k.versao)
        from public.dfp_auto_constituicao k where k.documento_id = v.id), '[]'::jsonb),
    'cobranca', (select to_jsonb(b) - 'tenant_id' from public.dfp_auto_cobranca b where b.documento_id = v.id),
    'sujeito', case when v_chefia then (select jsonb_build_object('natureza', s.natureza, 'nome', s.nome, 'cpf_cnpj', s.cpf_cnpj,
        'inscricao_municipal', s.inscricao_municipal, 'domicilio', s.domicilio, 'origem', s.origem) from public.dfp_auto_sujeito s where s.documento_id = v.id) end,
    'impedimentos', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'tipo', i.tipo, 'desde', i.desde, 'encerrado_em', i.encerrado_em) order by i.id)
        from public.dfp_auto_impedimentos i where i.documento_id = v.id and v_chefia), '[]'::jsonb),
    'revisoes', coalesce((select jsonb_agg(jsonb_build_object('acao', r.acao, 'valor_novo', r.valor_novo, 'em', r.revisado_em) order by r.id)
        from public.dfp_auto_revisoes r where r.documento_id = v.id), '[]'::jsonb),
    'revelia', (select jsonb_build_object('data', r.data, 'referencia', r.referencia) from public.dfp_auto_revelia r where r.documento_id = v.id));
end $$;

-- detalhe do documento (2.13, controle de documentos) com o que o app da 2.14 precisava ler numa chamada a mais (pedido do app):
--   · fiscal_id (o app sabe se é o autor sem outra consulta; o nome e a matrícula do fiscal já vinham);
--   · resumo da cobrança v3: inscrição em dívida (número e data — B-09), data da CDA, numpre, valores lançado/atualizado, motivo da
--     extinção e a origem da última atualização (MANUAL/INTEGRACAO).
-- Mesma visibilidade de antes (app.doc_visivel: chefia, ou o fiscal autor) — a mesma de dfp_auto_situacao, que já devolve a cobrança
-- inteira a quem vê o documento. Só acréscimos: nada saiu nem mudou de nome; sem cobrança, "cobranca" continua null.
create or replace function public.dfp_documento_detalhe(p_id text) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_fuso text; v_hoje date;
        v_chefia boolean;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  v := app.doc_visivel(v_me, p_id);
  v_fuso := app.fuso(v_me.tenant_id); v_hoje := app.hoje(v_me.tenant_id);
  v_chefia := v_me.role in ('coordenador', 'diretor', 'admin');
  return jsonb_build_object(
    'id', v.id, 'numero', v.numero_doc, 'tipo', v.tipo, 'status_doc', v.status_doc, 'cancelado', v.status_doc in ('CANCELADO', 'RETIFICADO'),
    'motivo_cancelamento', v.motivo_cancelamento, 'razao', v.razao_social, 'endereco', v.endereco, 'inscricao', v.inscricao,
    'documento', case when length(regexp_replace(coalesce(v.cnpj, ''), '\D', '', 'g')) = 11 and coalesce(v.cnpj, '') !~ '[A-Za-z]'
                      then '***.' || substr(regexp_replace(v.cnpj, '\D', '', 'g'), 4, 3) || '.' || substr(regexp_replace(v.cnpj, '\D', '', 'g'), 7, 3) || '-**'
                      else v.cnpj end,
    'natureza', coalesce(v.sujeito_natureza, app.natureza_documento(v.cnpj)),
    'fiscal_id', v.fiscal_id,
    'fiscal_nome', v.fiscal_nome, 'fiscal_matricula', v.fiscal_matricula, 'codigo', v.codigo_verificacao,
    'emitido_em', v.emitido_em, 'data_fato', v.data_fato, 'prazo_dias', v.prazo_dias,
    'assinatura_meio', v.assinatura_meio, 'assinatura_assinante', v.assinatura_assinante, 'assinatura_data', v.assinatura_data,
    'entrega_situacao', v.entrega_situacao, 'ciencia_em', v.ciencia_em, 'ciencia_meio', v.ciencia_meio, 'ciencia_nivel', v.ciencia_nivel,
    'prazo_inicio', v.prazo_inicio, 'prazo_vencimento', v.prazo_vencimento,
    'prazo_vencido', v.prazo_vencimento is not null and v.prazo_vencimento < v_hoje and v.status_doc not in ('CANCELADO', 'RETIFICADO')
                     and v.entrega_situacao = 'CIENTE' and v.ciencia_em is not null
                     and not exists (select 1 from public.dfp_revistorias r where r.documento_id = v.id and r.status = 'CUMPRIDA'),
    'multa', case when v.tipo = 'AUTO DE INFRAÇÃO' then v.payload->>'multa' end,
    'multa_valor', case when v.tipo = 'AUTO DE INFRAÇÃO' then app.valor_multa(v.payload->>'multa') end,
    'pdf_path', coalesce(v.pdf_assinado_path, v.pdf_path), 'pdf_assinado', v.pdf_assinado_path is not null,
    'pode_registrar', v_chefia,
    'entregas', coalesce((select jsonb_agg(jsonb_build_object('evento', e.evento, 'meio', e.meio, 'em', e.registrado_em) order by e.registrado_em)
                            from public.dfp_entregas e where e.documento_id = v.id), '[]'::jsonb),
    'recursos', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'instancia', c.instancia, 'tipo', c.tipo, 'protocolo', c.protocolo,
                            'protocolado_em', c.protocolado_em, 'status', c.status, 'decisao', c.decisao, 'decidido_em', c.decidido_em,
                            'suspende', c.suspende_exigibilidade) order by c.instancia)
                            from public.dfp_contencioso c where c.documento_id = v.id), '[]'::jsonb),
    'cobranca', (select jsonb_build_object('situacao', b.situacao, 'processo', b.processo, 'numero_cda', b.numero_cda, 'valor', b.valor,
                         'data_referencia', b.data_referencia, 'observacao', b.observacao, 'atualizado_em', b.atualizado_em,
                         'numero_inscricao', b.divida->>'coddiv', 'data_inscricao', b.divida->>'dtinsc', 'data_cda', b.data_cda,
                         'numpre', b.numpre, 'valor_lancado', b.valor_lancado, 'valor_atualizado', b.valor_atualizado,
                         'valor_atualizado_em', b.valor_atualizado_em, 'extinto_motivo', b.extinto_motivo, 'origem_atualizacao', b.origem_atualizacao)
                   from public.dfp_auto_cobranca b where b.documento_id = v.id),
    'vinculos', coalesce((select jsonb_agg(x) from (
        select jsonb_build_object('relacao', 'Intimação descumprida (hipótese A)', 'numero', i.numero_doc, 'tipo', i.tipo) as x
          from public.dfp_documentos i where i.id = v.intimacao_vinculada_id
        union all
        select jsonb_build_object('relacao', 'Auto de infração por descumprimento', 'numero', a.numero_doc, 'tipo', a.tipo)
          from public.dfp_documentos a where a.intimacao_vinculada_id = v.id and a.tenant_id = v.tenant_id
        union all
        select jsonb_build_object('relacao', 'Retifica o documento', 'numero', r.numero_doc, 'tipo', r.tipo)
          from public.dfp_documentos r where r.id = v.retifica_documento_id
        union all
        select jsonb_build_object('relacao', 'Retificado por', 'numero', r.numero_doc, 'tipo', r.tipo)
          from public.dfp_documentos r where r.id = v.retificado_por_documento_id) q), '[]'::jsonb));
end $$;
revoke all on function public.dfp_documento_detalhe(text) from public, anon;
grant execute on function public.dfp_documento_detalhe(text) to authenticated;

-- ---------------------------------------------------------------------------------------------- 17. cobrança (app)
-- registro manual v3 (A5): só auto constituído (o legado da 2.13 já registrado continua editável), pela máquina de estados; dívida
-- ativa com nº e data da inscrição (B-09); execução/protesto com CDA (B-11). Com o e-Cidade integrado (PULL/PUSH) a situação vem
-- do e-Cidade: à mão só protesto e suspensão judicial (atos da Procuradoria), e o "LANCADO com numpre" vira pedido de vínculo.
-- Conector e-Cidade em modo MANUAL: LANCADO exige o numpre e cria o vínculo.
create or replace function public.dfp_cobranca_registrar(p_documento_id text, p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_sit text := upper(btrim(coalesce(p->>'situacao', '')));
        v_valor numeric; v_data date; v_proc text; v_cda text; v_obs text; v_txt text; c public.dfp_conectores; b public.dfp_auto_cobranca;
        k public.dfp_auto_constituicao; r jsonb; v_numpre integer; v_campos jsonb := '{}'::jsonb; v_div jsonb; v_dtinsc date; v_cod text; v_hoje date;
        v_motivo text; v_id bigint;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then
    raise exception 'DFP: a cobrança do auto é registrada pela chefia (ou pelo setor de cobrança)' using errcode = '42501';
  end if;
  v := app.doc_visivel(v_me, p_documento_id);
  if v.tipo <> 'AUTO DE INFRAÇÃO' then raise exception 'DFP: processo de cobrança vale para auto de infração' using errcode = '22023'; end if;
  if v.status_doc in ('CANCELADO', 'RETIFICADO', 'RASCUNHO') then raise exception 'DFP: auto cancelado, retificado ou não emitido' using errcode = '22023'; end if;
  if v_sit not in ('LANCADO', 'COBRANCA_ADMINISTRATIVA', 'DIVIDA_ATIVA', 'PROTESTADO', 'EXECUCAO_FISCAL', 'PARCELADO', 'SUSPENSO_JUDICIAL', 'PAGO', 'EXTINTO') then
    raise exception 'DFP: situação da cobrança inválida (LANCADO, COBRANCA_ADMINISTRATIVA, PARCELADO, DIVIDA_ATIVA, PROTESTADO, EXECUCAO_FISCAL, SUSPENSO_JUDICIAL, PAGO, EXTINTO)' using errcode = '22023';
  end if;
  v_hoje := app.hoje(v_me.tenant_id);
  v_proc := nullif(btrim(coalesce(p->>'processo', '')), ''); v_cda := nullif(btrim(coalesce(p->>'numero_cda', '')), '');
  v_obs := nullif(btrim(coalesce(p->>'observacao', '')), '');
  if length(v_proc) > 80 or length(v_cda) > 60 or length(v_obs) > 1000 then
    raise exception 'DFP: texto longo demais (processo até 80, CDA até 60, observação até 1000 caracteres)' using errcode = '22023';
  end if;
  if jsonb_typeof(p->'valor') = 'number' then
    v_valor := (p->>'valor')::numeric;
    if v_valor < 0 or v_valor >= 1e12 or v_valor <> round(v_valor, 2) then raise exception 'DFP: valor inválido' using errcode = '22023'; end if;
  elsif coalesce(btrim(p->>'valor'), '') <> '' then
    v_txt := btrim(p->>'valor');
    if v_txt ~ '^\d{1,3}(\.\d{3})+(,\d{1,2})?$' then v_valor := replace(replace(v_txt, '.', ''), ',', '.')::numeric;
    elsif v_txt ~ '^\d{1,12}(,\d{1,2})?$' then v_valor := replace(v_txt, ',', '.')::numeric;
    elsif v_txt ~ '^\d{1,12}\.\d{1,2}$' then v_valor := v_txt::numeric;
    else raise exception 'DFP: valor inválido' using errcode = '22023'; end if;
  end if;
  if coalesce(p->>'data_referencia', '') <> '' then
    if p->>'data_referencia' !~ '^\d{4}-\d{2}-\d{2}$' then raise exception 'DFP: data inválida' using errcode = '22023'; end if;
    v_data := (p->>'data_referencia')::date;
    if v_data > v_hoje then raise exception 'DFP: data no futuro' using errcode = '22023'; end if;
  end if;
  if v_sit in ('DIVIDA_ATIVA', 'EXECUCAO_FISCAL', 'PARCELADO', 'COBRANCA_ADMINISTRATIVA', 'SUSPENSO_JUDICIAL') and length(coalesce(v_proc, '')) < 3 then
    raise exception 'DFP: informe o número do processo de cobrança' using errcode = '22023';
  end if;
  if coalesce(p->>'numpre', '') <> '' then
    if p->>'numpre' !~ '^[0-9]{1,10}$' or (p->>'numpre')::bigint not between 1 and 2147483647 then raise exception 'DFP: numpre inválido' using errcode = '22023'; end if;
    v_numpre := (p->>'numpre')::integer;
  end if;
  c := app.cobranca_conector_ecidade(v_me.tenant_id);
  if c.id is not null and not app.integracao_tem_modulo(v_me.tenant_id, 'ECIDADE') then c := null; end if;
  select * into b from public.dfp_auto_cobranca x where x.documento_id = v.id for update;
  select * into k from public.dfp_auto_constituicao x where x.documento_id = v.id and x.anulada_em is null;
  -- e-Cidade integrado: a situação vem do e-Cidade
  if c.id is not null and c.modo in ('PULL', 'PUSH') and v_sit not in ('PROTESTADO', 'SUSPENSO_JUDICIAL') then
    if v_sit = 'LANCADO' and v_numpre is not null and k.documento_id is not null and coalesce(b.situacao, 'AGUARDANDO') in ('AGUARDANDO', 'ENVIADO') then
      v_id := app.integracao_enfileirar_conector(c.id, 'ecidade.vinculo_manual_solicitado', v.id, v.tenant_id || ':' || v.id || ':ecidade.vinculo_manual:' || v_numpre,
                jsonb_build_object('versao_constituicao', k.versao, 'numpre', v_numpre));
      if v_id is null then raise exception 'DFP: o pedido de vínculo não entrou na fila (já pedido ou conector indisponível)' using errcode = '22023'; end if;
      perform app.auditar('COBRANCA_VINCULO_SOLICITADO', 'documento', v.id, jsonb_build_object('numpre', v_numpre, 'versao', k.versao, 'evento_id', v_id), v.tenant_id);
      return jsonb_build_object('situacao', coalesce(b.situacao, 'AGUARDANDO'), 'status', 'VINCULO_SOLICITADO',
        'mensagem', 'o agente confere o débito no e-Cidade (marcador do auto e procedência) e devolve a situação');
    end if;
    raise exception 'DFP: com o e-Cidade integrado (modo %) a situação da cobrança vem do e-Cidade: use "Atualizar situação" (à mão só protesto e suspensão judicial, atos da Procuradoria)', c.modo
      using errcode = '22023';
  end if;
  -- só auto definitivo tem cobrança (A5); o registro legado da 2.13 continua editável
  if k.documento_id is null and (b.documento_id is null or b.situacao = 'AGUARDANDO') then
    r := app.constituir_definitivo_det(v, v_me.id, true);
    if r->>'status' not in ('CONSTITUIDO', 'JA_CONSTITUIDO') then
      raise exception 'DFP: só auto definitivo tem cobrança (%)', coalesce(r->>'mensagem', r->>'situacao', r->>'status') using errcode = '22023';
    end if;
    select * into k from public.dfp_auto_constituicao x where x.documento_id = v.id and x.anulada_em is null;
    select * into b from public.dfp_auto_cobranca x where x.documento_id = v.id for update;
  end if;
  -- campos exigidos por situação
  if v_sit = 'LANCADO' and coalesce(b.situacao, 'AGUARDANDO') in ('AGUARDANDO', 'ENVIADO') then
    if c.id is not null and c.modo = 'MANUAL' and v_numpre is null then
      raise exception 'DFP: informe o numpre do débito lançado no e-Cidade (guia de implantação)' using errcode = '22023';
    end if;
    if v_numpre is null and length(coalesce(v_proc, '')) < 3 then
      raise exception 'DFP: informe o numpre (e-Cidade) ou o número do lançamento no sistema tributário' using errcode = '22023';
    end if;
  end if;
  if v_sit in ('DIVIDA_ATIVA', 'EXECUCAO_FISCAL', 'PROTESTADO') then
    v_div := case when jsonb_typeof(p->'divida') = 'object' then p->'divida' else '{}'::jsonb end;
    v_div := v_div || jsonb_strip_nulls(jsonb_build_object('coddiv', coalesce(v_div->>'coddiv', nullif(btrim(coalesce(p->>'numero_inscricao', '')), '')),
               'dtinsc', coalesce(v_div->>'dtinsc', nullif(btrim(coalesce(p->>'data_inscricao', '')), '')),
               'livro', coalesce(v_div->>'livro', p->>'livro'), 'folha', coalesce(v_div->>'folha', p->>'folha')));
    if v_div->>'coddiv' is null then v_div := coalesce(b.divida, '{}'::jsonb) || v_div; end if;
    if coalesce(v_div->>'coddiv', '') = '' or coalesce(v_div->>'dtinsc', '') !~ '^\d{4}-\d{2}-\d{2}$' or (v_div->>'dtinsc')::date > v_hoje then
      raise exception 'DFP: dívida ativa exige o número e a data da inscrição (LEF art. 2º §5º V; B-09)' using errcode = '22023';
    end if;
    if length(v_div::text) > 2000 then raise exception 'DFP: dados da inscrição longos demais' using errcode = '22023'; end if;
    v_campos := v_campos || jsonb_build_object('divida', v_div);
  end if;
  if v_sit in ('EXECUCAO_FISCAL', 'PROTESTADO') and coalesce(v_cda, b.numero_cda) is null then
    raise exception 'DFP: % exige a CDA emitida (número da certidão; B-11)', v_sit using errcode = '22023';
  end if;
  if v_sit = 'EXECUCAO_FISCAL' then
    v_campos := v_campos || jsonb_build_object('execucao', jsonb_strip_nulls(jsonb_build_object('processo_foro', v_proc, 'inicial', p->'inicial')));
  end if;
  if v_sit = 'PROTESTADO' then
    v_campos := v_campos || jsonb_build_object('protesto', jsonb_strip_nulls(jsonb_build_object('data', coalesce(v_data, v_hoje), 'cartorio', left(p->>'cartorio', 120),
      'protocolo', left(p->>'protocolo_protesto', 60))));
  end if;
  if v_sit = 'PAGO' then
    if v_data is null then raise exception 'DFP: informe a data do pagamento (data_referencia)' using errcode = '22023'; end if;
    v_campos := v_campos || jsonb_build_object('pagamento', jsonb_strip_nulls(jsonb_build_object('data', v_data, 'valor_total', v_valor)));
  end if;
  if v_sit = 'EXTINTO' then
    v_motivo := upper(coalesce(p->>'extinto_motivo', p->>'motivo_extincao', ''));
    if v_motivo not in ('PAGAMENTO', 'CANCELADO', 'PRESCRICAO', 'REMISSAO', 'DECISAO_JUDICIAL', 'ANULACAO_ADMINISTRATIVA') then
      raise exception 'DFP: informe o motivo da extinção (PAGAMENTO, CANCELADO, PRESCRICAO, REMISSAO, DECISAO_JUDICIAL, ANULACAO_ADMINISTRATIVA)' using errcode = '22023';
    end if;
    v_campos := v_campos || jsonb_build_object('extinto_motivo', v_motivo);
  end if;
  if v_sit not in (coalesce(b.situacao, 'AGUARDANDO')) and not app.cobranca_alcancavel(coalesce(b.situacao, 'AGUARDANDO'), v_sit, b.situacao_anterior) then
    raise exception 'DFP: transição da cobrança inválida: % → %', coalesce(b.situacao, 'AGUARDANDO'), v_sit using errcode = '22023';
  end if;
  -- campos do registro manual: como na 2.13, cada registro substitui processo/CDA/valor/data/observação (a CDA anterior vale para a
  -- exigência da execução e do protesto)
  v_campos := v_campos || jsonb_build_object('processo', v_proc, 'numero_cda', case when v_sit in ('EXECUCAO_FISCAL', 'PROTESTADO') then coalesce(v_cda, b.numero_cda) else v_cda end,
    'valor', v_valor, 'data_referencia', v_data,
    'observacao', v_obs) || case when v_numpre is not null then jsonb_build_object('numpre', v_numpre) else '{}'::jsonb end
    || case when v_cda is not null then jsonb_build_object('data_cda', coalesce(case when coalesce(p->>'data_cda', '') ~ '^\d{4}-\d{2}-\d{2}$' then p->>'data_cda' end,
                                                                                (b.data_cda)::text, v_data::text)) else '{}'::jsonb end;
  -- e-Cidade em modo MANUAL: o numpre informado vira o vínculo ECIDADE (leitura posterior pelo canal REST, se houver)
  if v_sit = 'LANCADO' and v_numpre is not null and c.id is not null and c.modo = 'MANUAL' and k.documento_id is not null then
    begin
      insert into public.dfp_integracao_vinculos (tenant_id, conector_id, documento_id, sistema, versao, chave_externa, dados, situacao_externa, sincronizado_em)
      values (v.tenant_id, c.id, v.id, 'ECIDADE', k.versao, v_numpre::text, jsonb_build_object('modo', 'MANUAL', 'informado_por', v_me.id), 'LANCADO', now())
      on conflict (sistema, documento_id, versao) do update set chave_externa = excluded.chave_externa, dados = excluded.dados, sincronizado_em = now();
    exception when unique_violation then
      raise exception 'DFP: o numpre % já está vinculado a outro auto do município', v_numpre using errcode = '22023';
    end;
    v_campos := v_campos || jsonb_build_object('versao_constituicao', k.versao, 'conector_id', c.id, 'vencimento', k.vencimento_pagamento, 'valor_lancado', k.valor_definitivo);
  end if;
  perform app.cobranca_mudar(v.id, v.tenant_id, v_sit, v_campos, 'MANUAL', v_me.id);
  perform app.auditar('COBRANCA_ATUALIZADA', 'documento', v.numero_doc,
    jsonb_build_object('documento_id', v.id, 'situacao', v_sit, 'processo', v_proc, 'numero_cda', v_cda, 'valor', v_valor, 'data_referencia', v_data,
                       'observacao', v_obs, 'numpre', v_numpre, 'divida', v_campos->'divida', 'extinto_motivo', v_campos->>'extinto_motivo'), v.tenant_id);
  return jsonb_build_object('situacao', v_sit);
end $$;

-- "Atualizar situação" (chefia): pede ao agente a leitura do débito agora (uma por hora)
create or replace function public.dfp_cobranca_atualizar(p_documento_id text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; c public.dfp_conectores; vi public.dfp_integracao_vinculos;
        v_chave text; e public.dfp_eventos_saida; v_id bigint;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'integracao_ecidade', 'Integração e-Cidade');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: restrito à chefia' using errcode = '42501'; end if;
  v := app.doc_visivel(v_me, p_documento_id);
  c := app.cobranca_conector_ecidade(v_me.tenant_id);
  if c.id is null or c.modo not in ('PULL', 'PUSH') then raise exception 'DFP: sem agente do e-Cidade (modo PULL) para ler a situação' using errcode = '22023'; end if;
  select * into vi from public.dfp_integracao_vinculos x where x.documento_id = v.id and x.tenant_id = v.tenant_id and x.sistema = 'ECIDADE' and x.ativo
   order by x.versao desc limit 1;
  if vi.id is null then raise exception 'DFP: o auto não tem débito vinculado no e-Cidade' using errcode = '22023'; end if;
  v_chave := v.tenant_id || ':' || v.id || ':ecidade.situacao_solicitada:' || to_char(now() at time zone app.fuso(v.tenant_id), 'YYYYMMDDHH24');
  select * into e from public.dfp_eventos_saida x where x.conector_id = c.id and x.chave_idempotencia = v_chave;
  if e.id is not null then return jsonb_build_object('status', 'JA_SOLICITADO', 'evento_uuid', e.evento_uuid, 'evento_status', e.status); end if;
  v_id := app.integracao_enfileirar_conector(c.id, 'ecidade.situacao_solicitada', v.id, v_chave,
            jsonb_strip_nulls(jsonb_build_object('numpre', vi.chave_externa::integer, 'coddiver', vi.dados->'coddiver', 'codauto', vi.dados->'codauto')));
  if v_id is null then raise exception 'DFP: o pedido não entrou na fila (conector indisponível)' using errcode = '22023'; end if;
  return jsonb_build_object('status', 'SOLICITADO', 'evento_uuid', (select x.evento_uuid from public.dfp_eventos_saida x where x.id = v_id));
end $$;

-- guia de implantação (modo MANUAL, F10): autos constituídos sem débito, com os campos da tela "Diversos > Inclusão"
create or replace function public.dfp_ecidade_guia_implantacao(p_ate date default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); c public.dfp_conectores; d record; v_doc public.dfp_documentos; v_p jsonb; v_out jsonb := '[]'::jsonb;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'integracao_ecidade', 'Integração e-Cidade');
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: a guia de implantação é da chefia/Fazenda' using errcode = '42501'; end if;
  c := app.cobranca_conector_ecidade(v_me.tenant_id);
  if c.id is null then raise exception 'DFP: o município não tem conector do e-Cidade ativo' using errcode = '22023'; end if;
  for d in select k.documento_id, k.versao, k.data_constituicao from public.dfp_auto_constituicao k join public.dfp_auto_cobranca b on b.documento_id = k.documento_id
            where k.tenant_id = v_me.tenant_id and k.anulada_em is null and b.situacao = 'AGUARDANDO'
              and (p_ate is null or k.data_constituicao <= p_ate)
              and not exists (select 1 from public.dfp_integracao_vinculos v where v.documento_id = k.documento_id and v.sistema = 'ECIDADE' and v.ativo)
            order by k.data_constituicao, k.documento_id limit 500 loop
    select * into v_doc from public.dfp_documentos x where x.id = d.documento_id;
    begin
      v_p := app.payload_auto_definitivo(v_doc, d.versao);
      v_out := v_out || jsonb_build_array(jsonb_build_object('documento_id', v_doc.id, 'numero', v_doc.numero_doc, 'versao', d.versao,
        'cpf_cnpj', v_p->'sujeito_passivo'->>'cpf_cnpj', 'nome', v_p->'sujeito_passivo'->>'nome', 'numcgm_conhecido', v_p->'sujeito_passivo'->'ecidade_numcgm_conhecido',
        'procdiver', v_p->'ecidade'->'procdiver', 'receita', v_p->'ecidade'->'receita_esperada', 'valor', v_p->'valor'->'definitivo',
        'vencimento', v_p->'cobranca'->>'vencimento_pagamento', 'data_lancamento', v_p->'cobranca'->>'data_lancamento',
        'data_operacao', v_p->'cobranca'->>'data_base_valor', 'exercicio', v_p->'cobranca'->'exercicio', 'observacao', v_p->'ecidade'->>'texto_obs',
        'processo_sei', v_p->'processo'->>'processo_sei', 'origem_preferida', v_p->'ecidade'->>'origem_preferida'));
    exception when others then
      v_out := v_out || jsonb_build_array(jsonb_build_object('documento_id', v_doc.id, 'numero', v_doc.numero_doc, 'versao', d.versao,
        'erro', jsonb_build_object('codigo', app.cobranca_codigo_erro(sqlerrm), 'mensagem', regexp_replace(sqlerrm, '^DFP: ([A-Z0-9_]+: )?', ''))));
    end;
  end loop;
  perform app.auditar('ECIDADE_GUIA_GERADA', 'conector', c.id, jsonb_build_object('itens', jsonb_array_length(v_out), 'ate', p_ate), v_me.tenant_id);
  return jsonb_build_object('modo', c.modo, 'gerada_em', now(), 'itens', v_out,
    'instrucao', 'Diversos > Inclusão: CGM pelo CPF/CNPJ, procedência (procdiver), valor, vencimento, data de operação e a observação COM o marcador [DFP:…] (a reconciliação depende dele). Depois informe o numpre na cobrança do auto.');
end $$;

-- ---------------------------------------------------------------------------------------------- 18. de-para e parâmetros (app)
create or replace function public.dfp_admin_ecidade_mapa_salvar(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); c public.dfp_conectores; v_id bigint; v_chave text; v_ini date; v_fim date; v_modo text;
        x public.dfp_ecidade_mapa_infracao; f text; v_ativo boolean;
begin
  if v_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
  perform app.exigir_modulo(v_me.tenant_id, 'integracao_ecidade', 'Integração e-Cidade');
  if p is null or coalesce(jsonb_typeof(p), '') <> 'object' then raise exception 'DFP: dados do de-para inválidos' using errcode = '22023'; end if;
  select * into c from public.dfp_conectores k where k.tenant_id = v_me.tenant_id and k.sistema = 'ECIDADE'
     and (k.id = p->>'conector_id' or (coalesce(p->>'conector_id', '') = '' and k.ativo)) order by k.ativo desc limit 1;
  if c.id is null then raise exception 'DFP: conector do e-Cidade não encontrado' using errcode = '22023'; end if;
  v_id := case when coalesce(p->>'id', '') ~ '^[0-9]{1,18}$' then (p->>'id')::bigint end;
  if v_id is not null then
    select * into x from public.dfp_ecidade_mapa_infracao m where m.id = v_id and m.tenant_id = v_me.tenant_id;
    if x.id is null then raise exception 'DFP: linha do de-para não encontrada' using errcode = '22023'; end if;
  end if;
  v_chave := coalesce(nullif(btrim(coalesce(p->>'chave_infracao', '')), ''), x.chave_infracao, '*');
  if v_chave <> '*' and v_chave !~ '^[A-Za-z0-9_.:-]{1,80}$' then raise exception 'DFP: chave da infração inválida (id do dispositivo ou *)' using errcode = '22023'; end if;
  if v_chave ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
     and not exists (select 1 from public.tenant_lei_dispositivos dd join public.tenants t on t.id = dd.tenant_id where dd.id = v_chave::uuid and t.slug = v_me.tenant_id) then
    raise exception 'DFP: dispositivo da infração não pertence ao catálogo normativo do município' using errcode = '22023';
  end if;
  v_modo := upper(coalesce(nullif(p->>'modo_lancamento', ''), x.modo_lancamento, 'DIVERSOS'));
  if v_modo not in ('DIVERSOS', 'AUTO_FISCAL_LEGADO') then raise exception 'DFP: modo de lançamento: DIVERSOS ou AUTO_FISCAL_LEGADO' using errcode = '22023'; end if;
  foreach f in array array['procdiver', 'fiscalproc', 'receita_esperada', 'tipo_debito_esperado', 'historico_esperado', 'proced_divida_esperada'] loop
    if p ? f and not app.integracao_json_inteiro(p->f) then raise exception 'DFP: % deve ser código inteiro positivo', f using errcode = '22023'; end if;
  end loop;
  v_ini := case when coalesce(p->>'vigencia_inicio', '') ~ '^\d{4}-\d{2}-\d{2}$' then (p->>'vigencia_inicio')::date else coalesce(x.vigencia_inicio, date '2000-01-01') end;
  v_fim := case when p ? 'vigencia_fim' then case when coalesce(p->>'vigencia_fim', '') ~ '^\d{4}-\d{2}-\d{2}$' then (p->>'vigencia_fim')::date end else x.vigencia_fim end;
  if v_fim is not null and v_fim < v_ini then raise exception 'DFP: vigência final antes da inicial' using errcode = '22023'; end if;
  v_ativo := coalesce(app.integracao_bool(p->'ativo', 'ativo'), x.ativo, true);
  if (v_modo = 'DIVERSOS' and coalesce((p->>'procdiver')::integer, x.procdiver) is null) or (v_modo = 'AUTO_FISCAL_LEGADO' and coalesce((p->>'fiscalproc')::bigint, x.fiscalproc) is null) then
    raise exception 'DFP: informe a procedência do modo % (procdiver no Diversos; fiscalproc no auto fiscal)', v_modo using errcode = '22023';
  end if;
  if v_ativo and exists (select 1 from public.dfp_ecidade_mapa_infracao m where m.conector_id = c.id and m.chave_infracao = v_chave and m.ativo
                            and m.id is distinct from v_id and daterange(m.vigencia_inicio, m.vigencia_fim, '[]') && daterange(v_ini, v_fim, '[]')) then
    raise exception 'DFP: já há de-para ativo para esta infração com vigência sobreposta' using errcode = '22023';
  end if;
  if v_id is null then
    insert into public.dfp_ecidade_mapa_infracao (tenant_id, conector_id, chave_infracao, descricao, modo_lancamento, procdiver, fiscalproc, receita_esperada,
      tipo_debito_esperado, historico_esperado, proced_divida_esperada, vigencia_inicio, vigencia_fim, ativo, atualizado_por)
    values (v_me.tenant_id, c.id, v_chave, left(p->>'descricao', 200), v_modo, (p->>'procdiver')::integer, (p->>'fiscalproc')::bigint,
      (p->>'receita_esperada')::integer, (p->>'tipo_debito_esperado')::integer, (p->>'historico_esperado')::integer, (p->>'proced_divida_esperada')::integer,
      v_ini, v_fim, v_ativo, v_me.id)
    returning * into x;
  else
    update public.dfp_ecidade_mapa_infracao set chave_infracao = v_chave, descricao = coalesce(left(p->>'descricao', 200), descricao), modo_lancamento = v_modo,
      procdiver = case when p ? 'procdiver' then (p->>'procdiver')::integer else procdiver end,
      fiscalproc = case when p ? 'fiscalproc' then (p->>'fiscalproc')::bigint else fiscalproc end,
      receita_esperada = case when p ? 'receita_esperada' then (p->>'receita_esperada')::integer else receita_esperada end,
      tipo_debito_esperado = case when p ? 'tipo_debito_esperado' then (p->>'tipo_debito_esperado')::integer else tipo_debito_esperado end,
      historico_esperado = case when p ? 'historico_esperado' then (p->>'historico_esperado')::integer else historico_esperado end,
      proced_divida_esperada = case when p ? 'proced_divida_esperada' then (p->>'proced_divida_esperada')::integer else proced_divida_esperada end,
      vigencia_inicio = v_ini, vigencia_fim = v_fim, ativo = v_ativo, atualizado_por = v_me.id, atualizado_em = now()
     where id = v_id returning * into x;
  end if;
  perform app.auditar('ECIDADE_MAPA_SALVO', 'conector', c.id, to_jsonb(x) - 'tenant_id', v_me.tenant_id);
  return jsonb_build_object('status', 'ok', 'id', x.id);
end $$;

create or replace function public.dfp_admin_ecidade_mapa_listar(p_conector text default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor();
begin
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: restrito à chefia' using errcode = '42501'; end if;
  perform app.exigir_modulo(v_me.tenant_id, 'integracao_ecidade', 'Integração e-Cidade');
  return coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'conector_id', m.conector_id, 'chave_infracao', m.chave_infracao,
      'dispositivo', case when m.chave_infracao <> '*' then (select dd.rotulo || coalesce(' — ' || l.titulo, '') from public.tenant_lei_dispositivos dd
                       join public.tenant_leis l on l.id = dd.lei_id where dd.id::text = m.chave_infracao) end,
      'descricao', m.descricao, 'modo_lancamento', m.modo_lancamento, 'procdiver', m.procdiver, 'fiscalproc', m.fiscalproc,
      'receita_esperada', m.receita_esperada, 'tipo_debito_esperado', m.tipo_debito_esperado, 'historico_esperado', m.historico_esperado,
      'proced_divida_esperada', m.proced_divida_esperada, 'vigencia_inicio', m.vigencia_inicio, 'vigencia_fim', m.vigencia_fim, 'ativo', m.ativo,
      'atualizado_em', m.atualizado_em) order by m.chave_infracao = '*', m.chave_infracao, m.vigencia_inicio desc)
    from public.dfp_ecidade_mapa_infracao m where m.tenant_id = v_me.tenant_id and (p_conector is null or m.conector_id = p_conector)), '[]'::jsonb);
end $$;

create or replace function public.dfp_admin_ecidade_mapa_remover(p_id bigint, p_motivo text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); x public.dfp_ecidade_mapa_infracao;
begin
  if v_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
  perform app.exigir_modulo(v_me.tenant_id, 'integracao_ecidade', 'Integração e-Cidade');
  if length(btrim(coalesce(p_motivo, ''))) < 10 then raise exception 'DFP: informe o motivo (mínimo 10 caracteres)' using errcode = '22023'; end if;
  update public.dfp_ecidade_mapa_infracao set ativo = false, atualizado_por = v_me.id, atualizado_em = now()
   where id = p_id and tenant_id = v_me.tenant_id returning * into x;
  if x.id is null then raise exception 'DFP: linha do de-para não encontrada' using errcode = '22023'; end if;
  perform app.auditar('ECIDADE_MAPA_DESATIVADO', 'conector', x.conector_id, jsonb_build_object('id', x.id, 'chave', x.chave_infracao, 'motivo', left(btrim(p_motivo), 500)), v_me.tenant_id);
  return jsonb_build_object('status', 'ok', 'id', x.id);
end $$;

-- parâmetros jurídicos efetivos (chefia lê; o admin salva)
create or replace function public.dfp_cobranca_parametros() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v jsonb;
begin
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: restrito à chefia' using errcode = '42501'; end if;
  v := app.cfg_cobranca(v_me.tenant_id);
  return v || jsonb_build_object('pendencias_configuracao', to_jsonb(array_remove(array[
    case when coalesce(btrim(v->'fundamento'->>'lei_encargos'), '') = '' then 'lei dos encargos do crédito não tributário (J2: sem ela o lançamento real não liga)' end,
    case when coalesce(btrim(v->'fundamento'->>'lei_posturas'), '') = '' then 'lei de posturas (fundamento do auto)' end,
    case when coalesce(btrim(v->'fundamento'->>'ato_orgao_inscricao'), '') = '' then 'ato do órgão competente para inscrever em dívida (P-07)' end,
    case when not coalesce((v->'lgpd'->>'compartilhamento_registrado')::boolean, false) then 'registro do compartilhamento LGPD (P-12)' end], null)));
end $$;

create or replace function public.dfp_admin_salvar_cobranca(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_atual jsonb; v_novo jsonb; v_antes jsonb; k text; v jsonb; n text;
begin
  if v_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
  if p is null or coalesce(jsonb_typeof(p), '') <> 'object' then raise exception 'DFP: parâmetros inválidos' using errcode = '22023'; end if;
  if exists (select 1 from jsonb_object_keys(p) x where x not in ('fundamento', 'prazos', 'autoridades', 'valores_minimos', 'data_base_valor', 'notificar_pagamento', 'lgpd')) then
    raise exception 'DFP: chave desconhecida nos parâmetros da cobrança (fundamento, prazos, autoridades, valores_minimos, data_base_valor, notificar_pagamento, lgpd)' using errcode = '22023';
  end if;
  v_antes := app.cfg_cobranca(v_me.tenant_id);
  select coalesce(case when jsonb_typeof(t.settings->'cobranca') = 'object' then t.settings->'cobranca' end, '{}'::jsonb) into v_atual
    from public.tenants t where t.slug = v_me.tenant_id;
  v_novo := v_atual;
  if p ? 'fundamento' then
    if coalesce(jsonb_typeof(p->'fundamento'), '') <> 'object' then raise exception 'DFP: fundamento inválido' using errcode = '22023'; end if;
    for k, v in select * from jsonb_each(p->'fundamento') loop
      if k not in ('lei_posturas', 'artigo_defesa', 'artigo_recurso', 'artigo_pagamento', 'lei_processo_administrativo', 'lei_encargos',
                   'lei_encargos_nao_tributarios', 'lei_prescricao_intercorrente', 'lei_valor_minimo_inscricao', 'ato_orgao_inscricao',
                   'ato_autoriza_rotina_inscricao', 'parecer_procuradoria') or coalesce(jsonb_typeof(v), '') <> 'string' or length(v #>> '{}') > 300 then
        raise exception 'DFP: fundamento legal inválido (%: texto até 300 caracteres)', k using errcode = '22023';
      end if;
    end loop;
    v_novo := v_novo || jsonb_build_object('fundamento', coalesce(v_atual->'fundamento', '{}'::jsonb) || (p->'fundamento'));
  end if;
  if p ? 'prazos' then
    if coalesce(jsonb_typeof(p->'prazos'), '') <> 'object' then raise exception 'DFP: prazos inválidos' using errcode = '22023'; end if;
    for k, v in select * from jsonb_each(p->'prazos') loop
      if k in ('recurso_uteis', 'recurso_oficio', 'termo_revelia', 'tempestividade_pela_postagem') then
        if coalesce(jsonb_typeof(v), '') <> 'boolean' then raise exception 'DFP: % deve ser verdadeiro ou falso', k using errcode = '22023'; end if;
      elsif k = 'pagamento_modo' then
        if coalesce(v #>> '{}', '') not in ('A', 'B') then raise exception 'DFP: pagamento_modo: A (pagar ou defender) ou B (notificação para pagar)' using errcode = '22023'; end if;
      elsif k in ('recurso_dias', 'instancias', 'pagamento_dias', 'pagamento_minimo_dias', 'carencia_protocolo_dias_uteis', 'decadencia_punitiva_anos',
                  'alerta_parado_dias', 'prescricao_intercorrente_dias', 'recurso_oficio_valor_minimo') then
        if jsonb_typeof(v) = 'null' and k in ('pagamento_minimo_dias', 'prescricao_intercorrente_dias', 'recurso_oficio_valor_minimo') then null;
        elsif coalesce(jsonb_typeof(v), '') <> 'number' or (v #>> '{}')::numeric < 0
           or (k = 'recurso_dias' and (v #>> '{}')::numeric not between 1 and 90) or (k = 'instancias' and (v #>> '{}')::numeric not in (1, 2))
           or (k = 'pagamento_dias' and (v #>> '{}')::numeric not between 1 and 365) or (k = 'pagamento_minimo_dias' and (v #>> '{}')::numeric not between 1 and 90)
           or (k = 'carencia_protocolo_dias_uteis' and (v #>> '{}')::numeric not between 0 and 30) or (k = 'decadencia_punitiva_anos' and (v #>> '{}')::numeric not between 1 and 20)
           or (k = 'alerta_parado_dias' and (v #>> '{}')::numeric not between 30 and 3650) or (k = 'prescricao_intercorrente_dias' and (v #>> '{}')::numeric not between 30 and 3650) then
          raise exception 'DFP: prazo inválido (%)', k using errcode = '22023';
        end if;
      else raise exception 'DFP: prazo desconhecido (%)', k using errcode = '22023';
      end if;
    end loop;
    v_novo := v_novo || jsonb_build_object('prazos', coalesce(v_atual->'prazos', '{}'::jsonb) || (p->'prazos'));
  end if;
  if p ? 'autoridades' then
    if coalesce(jsonb_typeof(p->'autoridades'), '') <> 'object' then raise exception 'DFP: autoridades inválidas' using errcode = '22023'; end if;
    for k, v in select * from jsonb_each(p->'autoridades') loop
      if k not in ('instancia_1', 'instancia_2') or coalesce(jsonb_typeof(v), '') <> 'array' or jsonb_array_length(v) = 0
         or exists (select 1 from jsonb_array_elements_text(v) r where r not in ('coordenador', 'diretor', 'admin')) then
        raise exception 'DFP: autoridades: instancia_1/instancia_2 com papéis coordenador, diretor ou admin' using errcode = '22023';
      end if;
    end loop;
    v_novo := v_novo || jsonb_build_object('autoridades', coalesce(v_atual->'autoridades', '{}'::jsonb) || (p->'autoridades'));
  end if;
  if p ? 'valores_minimos' then
    if coalesce(jsonb_typeof(p->'valores_minimos'), '') <> 'object' or exists (select 1 from jsonb_each(p->'valores_minimos') x
         where x.key not in ('inscricao', 'protesto', 'ajuizamento') or (coalesce(jsonb_typeof(x.value), '') <> 'null' and (coalesce(jsonb_typeof(x.value), '') <> 'number' or (x.value #>> '{}')::numeric < 0))) then
      raise exception 'DFP: valores mínimos: inscricao, protesto, ajuizamento (número ou nulo)' using errcode = '22023';
    end if;
    v_novo := v_novo || jsonb_build_object('valores_minimos', coalesce(v_atual->'valores_minimos', '{}'::jsonb) || (p->'valores_minimos'));
  end if;
  if p ? 'data_base_valor' then
    if coalesce(p->>'data_base_valor', '') not in ('CONVERSAO', 'CONSTITUICAO') then raise exception 'DFP: data_base_valor: CONVERSAO ou CONSTITUICAO' using errcode = '22023'; end if;
    v_novo := v_novo || jsonb_build_object('data_base_valor', p->'data_base_valor');
  end if;
  if p ? 'notificar_pagamento' then
    if coalesce(jsonb_typeof(p->'notificar_pagamento'), '') <> 'boolean' then raise exception 'DFP: notificar_pagamento deve ser verdadeiro ou falso' using errcode = '22023'; end if;
    v_novo := v_novo || jsonb_build_object('notificar_pagamento', p->'notificar_pagamento');
  end if;
  if p ? 'lgpd' then
    if coalesce(jsonb_typeof(p->'lgpd'), '') <> 'object' then raise exception 'DFP: lgpd inválido' using errcode = '22023'; end if;
    for k, v in select * from jsonb_each(p->'lgpd') loop
      if not ((k = 'compartilhamento_registrado' and jsonb_typeof(v) = 'boolean') or (k = 'aviso_privacidade_versao' and jsonb_typeof(v) = 'string' and length(v #>> '{}') <= 40)
              or (k = 'outbox_retencao_dias' and jsonb_typeof(v) = 'number' and (v #>> '{}')::numeric between 7 and 3650)) then
        raise exception 'DFP: lgpd inválido (%)', k using errcode = '22023';
      end if;
    end loop;
    v_novo := v_novo || jsonb_build_object('lgpd', coalesce(v_atual->'lgpd', '{}'::jsonb) || (p->'lgpd'));
  end if;
  n := coalesce(v_novo->'prazos'->>'prescricao_intercorrente_dias', '');
  if n <> '' and coalesce(btrim(v_novo->'fundamento'->>'lei_prescricao_intercorrente'), '') = '' then
    raise exception 'DFP: prazo de prescrição intercorrente só com a lei municipal que o prevê (Tema 1.294/STJ)' using errcode = '22023';
  end if;
  update public.tenants set settings = jsonb_set(settings, '{cobranca}', v_novo) where slug = v_me.tenant_id;
  perform app.auditar('COBRANCA_PARAMETROS_SALVOS', 'tenant', v_me.tenant_id, jsonb_build_object('antes', v_antes, 'depois', app.cfg_cobranca(v_me.tenant_id)), v_me.tenant_id);
  return app.cfg_cobranca(v_me.tenant_id);
end $$;

-- ---------------------------------------------------------------------------------------------- 19. carga dos autos já emitidos
-- valor e sujeito dos autos existentes (idempotente: só cria o que falta; erro num auto não para a migração)
do $$
declare d public.dfp_documentos; n_v integer := 0; n_s integer := 0; n_e integer := 0;
begin
  for d in select o.* from public.dfp_documentos o
            where o.tipo = 'AUTO DE INFRAÇÃO' and o.status_doc not in ('RASCUNHO')
              and (not exists (select 1 from public.dfp_auto_valor x where x.documento_id = o.id)
                   or not exists (select 1 from public.dfp_auto_sujeito x where x.documento_id = o.id)) loop
    begin
      if (app.auto_valor_garantir(d)).documento_id is not null then n_v := n_v + 1; end if;
      if (app.auto_sujeito_garantir(d)).documento_id is not null then n_s := n_s + 1; end if;
    exception when others then n_e := n_e + 1;
    end;
  end loop;
  if n_v + n_s + n_e > 0 then
    raise notice 'DFP 2.14 (cobrança): autos já emitidos — % valor(es) e % sujeito(s) estruturados (% com erro); valores extraídos do texto aguardam confirmação da chefia', n_v, n_s, n_e;
  end if;
end $$;

-- ---------------------------------------------------------------------------------------------- 20. RLS e privilégios
select app.politicas_modulo('dfp_auto_valor', 'campo_core',
  '(select app.eh_chefia()) or exists (select 1 from public.dfp_documentos d where d.id = documento_id and d.fiscal_id = (select app.servidor_id_atual()))');
select app.politicas_modulo('dfp_auto_sujeito', 'campo_core', '(select app.eh_chefia())');
select app.politicas_modulo('dfp_auto_constituicao', 'campo_core',
  '(select app.eh_chefia()) or exists (select 1 from public.dfp_documentos d where d.id = documento_id and d.fiscal_id = (select app.servidor_id_atual()))');
select app.politicas_modulo('dfp_auto_revelia', 'contencioso',
  '(select app.eh_chefia()) or exists (select 1 from public.dfp_documentos d where d.id = documento_id and d.fiscal_id = (select app.servidor_id_atual()))');
select app.politicas_modulo('dfp_auto_revisoes', 'contencioso',
  '(select app.eh_chefia()) or exists (select 1 from public.dfp_documentos d where d.id = documento_id and d.fiscal_id = (select app.servidor_id_atual()))');
select app.politicas_modulo('dfp_auto_impedimentos', 'campo_core', '(select app.eh_chefia())');
select app.politicas_modulo('dfp_ecidade_mapa_infracao', 'integracao_ecidade', '(select app.eh_chefia())');
select app.politicas_modulo('dfp_ecidade_contribuinte', 'integracao_ecidade', '(select app.eh_chefia())');
do $$
declare t text; q text;
begin
  foreach t in array array['dfp_auto_impedimentos', 'dfp_auto_revisoes', 'dfp_ecidade_mapa_infracao'] loop
    q := pg_get_serial_sequence('public.' || t, 'id');
    if q is not null then execute format('revoke all on sequence %s from anon, authenticated', q); end if;
  end loop;
end $$;

-- coerência do de-para: conector e-Cidade do mesmo município
create or replace function app.ecidade_mapa_coerencia() returns trigger
language plpgsql security definer set search_path = ''
as $$ begin
  if not exists (select 1 from public.dfp_conectores c where c.id = new.conector_id and c.tenant_id = new.tenant_id and c.sistema = 'ECIDADE') then
    raise exception 'DFP: de-para com conector de outro município ou de outro sistema' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists dfp_ecidade_mapa_coerencia on public.dfp_ecidade_mapa_infracao;
create trigger dfp_ecidade_mapa_coerencia before insert or update of tenant_id, conector_id on public.dfp_ecidade_mapa_infracao
  for each row execute function app.ecidade_mapa_coerencia();

do $$
declare f text;
begin
  foreach f in array array['app.cfg_cobranca(text)', 'app.dias_uteis_apos(text, date, integer)', 'app.ecidade_latin1(text)', 'app.ecidade_texto(text, integer)',
      'app.ecidade_nome(text, integer)', 'app.auto_constituicao_imutavel()', 'app.auto_processo(public.dfp_documentos, date, integer)',
      'app.situacao_processual_auto(public.dfp_documentos, date)', 'app.auto_lancado(text, text)', 'app.situacao_auto(public.dfp_documentos, date, int)',
      'app.auto_valor_garantir(public.dfp_documentos)', 'app.auto_sujeito_garantir(public.dfp_documentos)', 'app.auto_valor_atual(public.dfp_documentos)',
      'app.cobranca_conector_ecidade(text)', 'app.cobranca_codigo_erro(text)', 'app.auto_vencimento_pagamento(text, jsonb, date, date)',
      'app.constituir_definitivo_det(public.dfp_documentos, text, boolean)', 'app.constituir_definitivo(public.dfp_documentos, text)',
      'app.auto_constituicao_anular(text, text, text)', 'app.cobranca_desconstituir(public.dfp_documentos, text, text)',
      'app.auto_constituicao_substituir(text, numeric, text, text)', 'app.ecidade_resolver_mapa(text, text, date)', 'app.auto_fundamento(public.dfp_documentos)',
      'app.payload_auto_definitivo(public.dfp_documentos, smallint)', 'app.payload_auto_cancelamento(public.dfp_documentos, smallint, text, text, text, integer)',
      'app.payload_contribuinte_verificar(public.dfp_documentos)', 'app.cobranca_alcancavel(text, text, text)', 'app.cobranca_retencao(text, text, text)',
      'app.cobranca_sei(text, text, jsonb)', 'app.cobranca_mudar(text, text, text, jsonb, text, text)', 'app.cobranca_na_janela(public.dfp_conectores)',
      'app.cobranca_enviar(public.dfp_documentos, text, boolean)', 'app.cobranca_pedir_cancelamento(public.dfp_documentos, jsonb, text)',
      'app.cobranca_concluir_sem_debito(public.dfp_documentos, jsonb, text)',
      'app.cobranca_cancelar(public.dfp_documentos, text, numeric, text, text, text)', 'app.cobranca_rotina(text)',
      'app.ecidade_conferir_mapa(public.dfp_conectores, jsonb)', 'app.ecidade_pendencias_situacao(public.dfp_conectores, text, jsonb)',
      'app.integracao_aplicar_ecidade(text, text, text, jsonb)', 'app.integracao_regerar_payload_ecidade(public.dfp_eventos_saida)',
      'app.ecidade_vinculo_manual_superar_recusa(public.dfp_conectores, public.dfp_documentos, smallint, integer, text)',
      'app.integracao_evento_descartado_ecidade(public.dfp_eventos_saida, text)',
      'app.integracao_resolver_pendencia_ecidade(public.dfp_integracao_pendencias, text, jsonb)',
      'app.integracao_reenviar_pendencia_ecidade(public.dfp_integracao_pendencias)', 'app.validar_config_ecidade_extra(jsonb)',
      'app.cobranca_documento_inserido()', 'app.cobranca_documento_alterado()', 'app.contencioso_prazo_recurso(text, date)',
      'app.contencioso_autoridade(public.dfp_servidores, integer)',
      'app.contencioso_decidir(public.dfp_servidores, uuid, text, text, numeric, text, boolean)', 'app.ecidade_mapa_coerencia()',
      'app.conector_tributario(text)', 'app.conector_tributario(text, text[])'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
  foreach f in array array['public.dfp_contencioso_registrar(text, text, date, date)', 'public.dfp_contencioso_conhecimento(uuid, boolean, text)',
      'public.dfp_contencioso_decidir(uuid, text, text)', 'public.dfp_contencioso_decidir(uuid, text, text, numeric, text)',
      'public.dfp_contencioso_valor_resultante(uuid, numeric, text)', 'public.dfp_contencioso_ciencia_decisao(uuid, date, text)',
      'public.dfp_contencioso_cientificar_agravamento(uuid, date, text)', 'public.dfp_contencioso_reexame(uuid, boolean, text, numeric)',
      'public.dfp_contencioso_lancar(text)', 'public.dfp_contencioso_painel()', 'public.dfp_auto_valor_confirmar(text, numeric, jsonb)',
      'public.dfp_auto_sujeito_confirmar(text, jsonb)', 'public.dfp_auto_registrar_revelia(text, date, text)', 'public.dfp_auto_impedimento(text, jsonb)',
      'public.dfp_auto_revisar(text, text, numeric, text, text)', 'public.dfp_auto_situacao(text)', 'public.dfp_cobranca_registrar(text, jsonb)',
      'public.dfp_cobranca_atualizar(text)', 'public.dfp_ecidade_guia_implantacao(date)', 'public.dfp_admin_ecidade_mapa_salvar(jsonb)',
      'public.dfp_admin_ecidade_mapa_listar(text)', 'public.dfp_admin_ecidade_mapa_remover(bigint, text)', 'public.dfp_cobranca_parametros()',
      'public.dfp_admin_salvar_cobranca(jsonb)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
end $$;

select app.instalar_trava_sandbox();

notify pgrst, 'reload schema';
