-- =====================================================================
-- DFP Campo 2.14.0 — Migração C: INTEGRAÇÃO COM O SEI
-- "SEI LESTE" = SEI do programa RJ Digital Municípios / SEI Municípios RJ, região Leste Fluminense (instância regional
-- multi-órgão operada pelo Estado: SETD/PRODERJ). Cada prefeitura é um ÓRGÃO com sigla própria (Niterói = NIT; processos
-- NIT-050133/000334/2026). Nada fica fixo no código: URL, versão, WSDL, sigla e IDs vêm da configuração do conector.
-- Idempotente (aplicar 2x seguidas não muda nada); sem begin/commit; depende da migração A (20261213000100) e funciona
-- com ou sem a migração B (20261213000200): as colunas da B são lidas por to_jsonb, nunca por nome.
--
--  1. Catálogos (linhas novas nos catálogos da A: pendências e códigos do SEI) e presets de numeração (D1/§7.12):
--     SEI_LESTE (sigla do órgão por município), SEI Municípios RJ, SEI-RJ estadual, NUP, São Gonçalo, Itaboraí e
--     e-CIGA de Niterói (legado). app.sei_numero_valido / app.sei_normalizar / app.sei_extrair_numero.
--  2. Modelo: dfp_sei_processos (processo por município e número), dfp_sei_processo_documentos (documento → processo),
--     dfp_sei_documentos (o que foi/irá ao SEI por documento e papel), dfp_sei_comandos (andamentos, envios e conclusões
--     que esperam o processo ou são feitos à mão), dfp_sei_consultas (importação 1 clique: sei.processo_consultar — D7).
--     dfp_servidores.sei_sigla/sei_id_usuario (quem assina no SEI: L-05).
--  3. Modos: MANUAL (S4, produto completo: pacote para protocolo manual + número informado e validado + checklist dos
--     andamentos), PULL (agente) e DIRETO (sei-direto). Escrita no SEI só com o conector liberado pela A (WSDL da instância
--     verificado pelo teste de contrato — S1 —, hipótese "Informação Pessoal", sigla do órgão, homologação) E com as
--     unidades conferidas contra o listarUnidades da descoberta + sigla do órgão (D1). Leitura (consulta/verificação)
--     só com o contrato verificado. Um conector, um serviço (IdentificacaoServico) e uma chave por município: dois
--     municípios na mesma instância não usam o mesmo órgão, serviço nem chave (gatilhos de isolamento). PUSH = middleware
--     legado da 2.13: o pedido de assinatura continua (agora único: B7) e o retorno convertido pela sei-retorno passa
--     pelas mesmas regras da L-05; com conector v2 ativo, o retorno legado direto (5 argumentos) é recusado.
--  4. granularidade_processo (D2): processo_da_demanda_ou_novo (padrão: número SEI válido no documento/demanda → anexa;
--     senão abre um processo por documento), por_auto (sempre abre), somente_anexar (nunca abre: pede o número),
--     por_fiscalizacao (um processo por demanda). Estratégia de assinatura: externo_assinado_dfp (padrão; PDF assinado
--     ICP/gov.br como documento externo Tipo R) ou gerado_bloco_sei (Tipo G + bloco; retorno de assinatura com L-05).
--  5. Acesso e minimização (§7.6, S3): Especificação/Observação sem nome nem CPF; Interessados só a razão social da PJ
--     (PF: nada); PF e comprovante de ciência → restrito + "Informação Pessoal"; PJ → hipótese própria (hipoteses.PJ) ou
--     público (nivel_acesso "0"), nunca "Informação Pessoal". Enquanto essa decisão da Controladoria não está no conector,
--     TODA a escrita automática no SEI fica bloqueada — também a de PF e a do comprovante (app.sei_conferir_config →
--     app.sei_escrita_liberada; o modo MANUAL não é afetado). Conservador de propósito: o conector só grava depois de a
--     configuração de acesso estar completa para os dois tipos de autuado.
--  6. Idempotência e INCERTO (§7.9, S2): chaves estáveis; incluirDocumento incerto é reconciliado pelo executor
--     (listarAndamentos 2/13 + consultarDocumento: Série + Número + Data); gerarProcedimento incerto vai para a pendência
--     com o marcador [DFP tenant=… doc=…] e o operador informa o protocolo (INFORMAR_PROTOCOLO_SEI).
--  7. Polling (§7.8): blocos em assinatura (polling_min), processos com contencioso (polling_processo_min) e verificação de
--     petição antes de constituir (J1: VERIFICAR_PETICAO); retorno de assinatura (§7.10, L-05); descoberta assistida
--     (§7.11: contrato do WSDL, unidades do órgão, feriados, usuários).
-- Ganchos da A implementados aqui: app.integracao_aplicar_sei, app.sei_rotina, app.integracao_regerar_payload_sei,
-- app.integracao_evento_descartado_sei, app.integracao_resolver_pendencia_sei, app.validar_config_sei_extra.
-- Para a B: app.sei_enfileirar(doc, acao, extra), app.sei_protocolo_do_documento(text), app.sei_peticao_pendente(doc).
-- =====================================================================

-- ---------------------------------------------------------------------------------------------- 1. catálogos da A (linhas novas)
insert into public.dfp_integracao_pendencia_tipos (tipo, sistema, titulo, orientacao, acoes) values
  ('SEI_PROCESSO_A_INFORMAR', 'SEI', 'Documento aguardando o número do processo SEI',
   'A configuração manda só anexar a processo existente (ou o processo do caso não é conhecido): informe o número do processo SEI e o documento segue.',
   array['INFORMAR_PROTOCOLO_SEI', 'MARCAR_RESOLVIDA', 'DESCARTAR']),
  ('SEI_HASH_DIVERGENTE', 'SEI', 'Arquivo incluído no SEI difere do PDF assinado do DFP',
   'O executor informou um SHA-256 diferente do PDF assinado: confira o documento no SEI (cancele e inclua de novo se for o caso).',
   array['MARCAR_RESOLVIDA']),
  ('SEI_BLOCO_SEM_ASSINATURA', 'SEI', 'Documento aguardando assinatura no SEI',
   'O documento está no bloco de assinatura há dias: lembre o fiscal de assinar no SEI (ou assine com gov.br/ICP no DFP).',
   array['MARCAR_RESOLVIDA', 'DESCARTAR']),
  ('SEI_DOCUMENTO_DUPLICADO', 'SEI', 'Cópia do documento no processo do SEI',
   'A conferência depois de uma operação incerta achou mais de uma cópia do documento no processo (um intermediário repetiu o pedido). O DFP ficou com a primeira: cancele as cópias excedentes no SEI e marque como resolvida.',
   array['MARCAR_RESOLVIDA'])
on conflict (tipo) do nothing;

insert into public.dfp_integracao_codigos (codigo, sistema, descricao, pendencia_tipo, definitivo, prefixo) values
  ('SEI_PROCESSO_DESCONHECIDO', 'SEI', 'Comando do SEI sem processo conhecido (o documento ainda não está no SEI).', 'SEI_PROCESSO_A_INFORMAR', true, false),
  ('SEI_CONTRATO_DIVERGENTE', 'SEI', 'WSDL da instância diverge do contrato usado pelo DFP (S1): escrita bloqueada.', 'CONFIG_INVALIDA', true, false),
  ('SEI_HASH_DIVERGENTE', 'SEI', 'O arquivo enviado ao SEI não tem o SHA-256 do PDF assinado do DFP.', 'SEI_HASH_DIVERGENTE', true, false),
  ('SEI_CONFIG_INCOMPLETA', 'SEI', 'Configuração do SEI incompleta para o documento (unidade, série, tipo de processo, hipótese).', 'CONFIG_INVALIDA', false, false),
  ('SEI_UNIDADE_FORA_DO_ORGAO', 'SEI', 'Unidade configurada não pertence ao órgão do município na instância (D1).', 'CONFIG_INVALIDA', true, false),
  ('SEI_ASSINATURA_DIVERGENTE', 'SEI', 'Assinatura no SEI sem a sigla do fiscal emitente (L-05).', 'SEI_ASSINATURA_DIVERGENTE', true, false),
  ('SEI_PROCESSO_INEXISTENTE', 'SEI', 'Processo informado não existe na instância.', 'SEI_PROCESSO_INEXISTENTE', true, false),
  ('SEI_SINCRONIZACAO', 'SEI', 'Falha interna ao preparar o envio ao SEI (o ato no DFP não foi afetado).', 'CONFIG_INVALIDA', false, false)
on conflict (codigo) do nothing;

-- ---------------------------------------------------------------------------------------------- 2. servidor: quem assina no SEI (L-05)
alter table public.dfp_servidores add column if not exists sei_sigla text, add column if not exists sei_id_usuario text;
alter table public.dfp_servidores drop constraint if exists dfp_servidores_sei_ck;
alter table public.dfp_servidores add constraint dfp_servidores_sei_ck check (
  (sei_sigla is null or sei_sigla ~ '^[A-Za-z0-9][A-Za-z0-9._@-]{1,59}$') and (sei_id_usuario is null or sei_id_usuario ~ '^[0-9]{1,15}$'));
create unique index if not exists dfp_servidores_sei_sigla_uq on public.dfp_servidores (tenant_id, lower(sei_sigla)) where sei_sigla is not null;

-- ---------------------------------------------------------------------------------------------- 3. presets de numeração (§7.12, D1)
-- regex_orgao: instância regional multi-órgão — a regex do município troca {SIGLA} pela sigla do órgão (orgao.sigla).
create table if not exists public.dfp_sei_presets (
  preset text primary key check (preset ~ '^[A-Z][A-Z0-9_]{2,40}$'),
  nome text not null,
  operador text not null check (operador in ('ESTADO_RJ_SETD_PRODERJ', 'PROPRIA', 'FEDERAL', 'OUTRO')),
  sistema text not null default 'SEI' check (sistema in ('SEI', 'E_CIGA', 'NUP', 'OUTRO')),
  regex text not null check (length(regex) <= 300),
  regex_orgao text check (regex_orgao is null or (length(regex_orgao) <= 300 and position('{SIGLA}' in regex_orgao) > 0)),
  exemplo text not null,
  legado boolean not null default false,
  regiao text, programa text, observacao text, fonte text,
  ordem integer not null default 100
);
insert into public.dfp_sei_presets (preset, nome, operador, sistema, regex, regex_orgao, exemplo, legado, regiao, programa, observacao, fonte, ordem) values
  ('SEI_LESTE', 'SEI LESTE — SEI Municípios RJ, Leste Fluminense', 'ESTADO_RJ_SETD_PRODERJ', 'SEI',
   '^[A-Z]{2,5}-\d{6}/\d{6}/\d{4}$', '^{SIGLA}-\d{6}/\d{6}/\d{4}$', 'NIT-050133/000334/2026', false,
   'Leste Fluminense', 'RJ Digital Municípios / SEI-MUNICÍPIOS RJ',
   'Instância regional compartilhada: cada prefeitura é um órgão com sigla própria (Niterói = NIT). Informe orgao.sigla.',
   'sei-leste.md §3.2 e §6.3; DECISOES D1', 10),
  ('SEI_MUNICIPIOS_RJ', 'SEI Municípios RJ (outras regiões do programa estadual)', 'ESTADO_RJ_SETD_PRODERJ', 'SEI',
   '^[A-Z]{2,5}-\d{6}/\d{6}/\d{4}$', '^{SIGLA}-\d{6}/\d{6}/\d{4}$', 'RSD-020115/001134/2026', false,
   null, 'RJ Digital Municípios / SEI-MUNICÍPIOS RJ', 'Mesma regra de numeração do SEI LESTE; informe orgao.sigla.', 'sei-leste.md §4.1', 20),
  ('SEI_RJ_ESTADUAL', 'SEI-RJ (Estado do Rio de Janeiro)', 'ESTADO_RJ_SETD_PRODERJ', 'SEI',
   '^SEI-\d{6}/\d{6}/\d{4}$', null, 'SEI-150018/000096/2026', false,
   null, 'SEI-RJ', 'Órgãos do Executivo estadual (o município só é usuário externo).', 'sei-leste.md §4.1', 30),
  ('NUP', 'NUP federal (Portaria Interministerial MJ/MP 11/2019)', 'FEDERAL', 'NUP',
   '^\d{5}\.\d{6}/\d{4}-\d{2}$', null, '00000.000000/0000-00', false, null, null, null, 'sei-leste.md §6.3', 40),
  ('SAO_GONCALO', 'SEI São Gonçalo (instância própria)', 'PROPRIA', 'SEI',
   '^\d{2}\.\d{5}/\d{4}-\d$', null, '74.00210/2025-0', false, 'Leste Fluminense', null,
   'Formato deduzido de um único exemplo publicado: confirme na homologação.', 'sei-leste.md §5', 50),
  ('ITABORAI', 'SEI Itaboraí', 'OUTRO', 'SEI',
   '^\d{4}\.\d{6}/\d{4}-\d{2}$', null, '0014.000060/2025-30', false, 'Leste Fluminense', null,
   'Formato deduzido de um único exemplo publicado: confirme na homologação.', 'sei-leste.md §5', 60),
  ('E_CIGA_NITEROI', 'e-CIGA Niterói (legado: só consulta desde 02/01/2027)', 'PROPRIA', 'E_CIGA',
   '^\d{10}/(\d{4}|\d{2})$', null, '9900007873/2026', true, 'Leste Fluminense', null,
   'Processos antigos de Niterói: aceitos como referência, nunca recebem documentos do SEI.', 'sei-leste.md §3.1-3.2', 90)
on conflict (preset) do update set nome = excluded.nome, operador = excluded.operador, sistema = excluded.sistema, regex = excluded.regex,
  regex_orgao = excluded.regex_orgao, exemplo = excluded.exemplo, legado = excluded.legado, regiao = excluded.regiao,
  programa = excluded.programa, observacao = excluded.observacao, fonte = excluded.fonte, ordem = excluded.ordem;

-- ---------------------------------------------------------------------------------------------- 4. modelo do SEI
-- processo SEI conhecido pelo município (criado pelo DFP, informado à mão, da demanda ou legado). documento_id: o documento
-- que CRIOU o processo (só esse processo é concluído pelo DFP ao encerrar o caso). demanda_id: processo da fiscalização.
create table if not exists public.dfp_sei_processos (
  id bigint generated always as identity primary key,
  tenant_id text not null references public.dfp_tenants(id),
  conector_id text references public.dfp_conectores(id) on delete set null,
  documento_id text references public.dfp_documentos(id),
  demanda_id text,
  protocolo_formatado text not null check (length(protocolo_formatado) between 3 and 60),
  id_procedimento text check (id_procedimento is null or length(id_procedimento) <= 40),
  link_acesso text check (link_acesso is null or (length(link_acesso) <= 1000 and link_acesso ~ '^https?://')),
  origem text not null check (origem in ('CRIADO_PELO_DFP', 'INFORMADO_MANUAL', 'LEGADO', 'DEMANDA', 'RETORNO')),
  sistema_origem text not null default 'SEI' check (sistema_origem in ('SEI', 'E_CIGA', 'PAPEL', 'OUTRO')),
  existe boolean,
  verificado_em timestamptz,
  situacao jsonb not null default '{}'::jsonb check (jsonb_typeof(situacao) = 'object' and octet_length(situacao::text) <= 16384),
  versao_externa bigint not null default 0 check (versao_externa >= 0),
  concluido_em timestamptz,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  unique (tenant_id, protocolo_formatado)
);
create index if not exists dfp_sei_processos_doc_idx on public.dfp_sei_processos (tenant_id, documento_id) where documento_id is not null;
create index if not exists dfp_sei_processos_dem_idx on public.dfp_sei_processos (tenant_id, demanda_id) where demanda_id is not null;

-- documento → processo (um processo por documento; a origem diz como o vínculo nasceu)
create table if not exists public.dfp_sei_processo_documentos (
  documento_id text primary key references public.dfp_documentos(id),
  tenant_id text not null references public.dfp_tenants(id),
  processo_id bigint not null references public.dfp_sei_processos(id),
  origem text not null check (origem in ('CRIADO_PELO_DFP', 'INFORMADO_MANUAL', 'DEMANDA', 'VINCULADO', 'RETORNO')),
  criado_por text,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
create index if not exists dfp_sei_processo_documentos_proc_idx on public.dfp_sei_processo_documentos (processo_id);

-- documentos do DFP no SEI (ato assinado, comprovante de ciência...). PENDENTE sem evento = aguardando (processo, liberação,
-- configuração ou protocolo manual). abre_processo: o envio deste documento cria o processo (gerarProcedimento).
create table if not exists public.dfp_sei_documentos (
  id bigint generated always as identity primary key,
  tenant_id text not null references public.dfp_tenants(id),
  conector_id text references public.dfp_conectores(id) on delete set null,
  documento_id text not null references public.dfp_documentos(id),
  papel text not null check (papel in ('ATO', 'COMPROVANTE_CIENCIA', 'DEFESA', 'RECURSO', 'DECISAO', 'OUTRO')),
  processo_id bigint references public.dfp_sei_processos(id),
  tipo_sei text not null check (tipo_sei in ('R', 'G')),
  modo text not null default 'AUTOMATICO' check (modo in ('AUTOMATICO', 'MANUAL')),
  id_documento text check (id_documento is null or length(id_documento) <= 40),
  documento_formatado text check (documento_formatado is null or length(documento_formatado) <= 40),
  link_acesso text check (link_acesso is null or (length(link_acesso) <= 1000 and link_acesso ~ '^https?://')),
  id_bloco text check (id_bloco is null or length(id_bloco) <= 40),
  situacao text not null default 'PENDENTE'
    check (situacao in ('PENDENTE', 'INCLUIDO', 'EM_BLOCO', 'ASSINADO', 'AUTENTICADO', 'ERRO', 'INCERTO', 'DESCARTADO')),
  hash_pdf_enviado text check (hash_pdf_enviado is null or hash_pdf_enviado ~ '^[0-9a-f]{64}$'),
  arquivo_path text check (arquivo_path is null or length(arquivo_path) <= 500),
  abre_processo boolean not null default false,
  evento_saida_id bigint references public.dfp_eventos_saida(id) on delete set null,
  motivo_espera text check (motivo_espera is null or length(motivo_espera) <= 500),
  erro text check (erro is null or length(erro) <= 1000),
  assinaturas jsonb not null default '[]'::jsonb check (jsonb_typeof(assinaturas) = 'array' and octet_length(assinaturas::text) <= 16384),
  codigo_verificador text check (codigo_verificador is null or length(codigo_verificador) <= 60),
  crc text check (crc is null or length(crc) <= 60),
  incluido_em timestamptz,
  assinado_em timestamptz,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
-- avisos do executor sobre a inclusão (revisão da 2.14): {reconciliado: true, duplicados: ["0004012", …], aviso_bloco: "…"}
alter table public.dfp_sei_documentos add column if not exists avisos jsonb not null default '{}'::jsonb;
create unique index if not exists dfp_sei_documentos_uq on public.dfp_sei_documentos (documento_id, papel, tipo_sei, (coalesce(hash_pdf_enviado, '')));
create index if not exists dfp_sei_documentos_pend_idx on public.dfp_sei_documentos (tenant_id, situacao) where situacao in ('PENDENTE', 'INCERTO', 'EM_BLOCO', 'ERRO');
create index if not exists dfp_sei_documentos_evento_idx on public.dfp_sei_documentos (evento_saida_id) where evento_saida_id is not null;

-- andamentos, envios e conclusões: AGUARDANDO (processo ainda desconhecido), ENFILEIRADO, MANUAL (checklist do modo
-- manual), CONCLUIDO/CONCLUIDO_MANUAL, ERRO, INCERTO, DESCARTADO (expirado ou descartado). chave = a do evento de saída.
create table if not exists public.dfp_sei_comandos (
  id bigint generated always as identity primary key,
  tenant_id text not null references public.dfp_tenants(id),
  conector_id text references public.dfp_conectores(id) on delete set null,
  documento_id text not null references public.dfp_documentos(id),
  acao text not null check (acao in ('andamento_lancar', 'processo_enviar', 'processo_concluir')),
  tipo text not null check (tipo ~ '^[A-Z][A-Z0-9_]{2,60}$'),
  chave text not null check (length(chave) between 3 and 300),
  dados jsonb not null default '{}'::jsonb check (jsonb_typeof(dados) = 'object' and octet_length(dados::text) <= 16384),
  situacao text not null check (situacao in ('AGUARDANDO', 'ENFILEIRADO', 'CONCLUIDO', 'MANUAL', 'CONCLUIDO_MANUAL', 'ERRO', 'INCERTO', 'DESCARTADO')),
  evento_saida_id bigint references public.dfp_eventos_saida(id) on delete set null,
  protocolo text check (protocolo is null or length(protocolo) <= 60),
  observacao text check (observacao is null or length(observacao) <= 500),
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  concluido_em timestamptz,
  concluido_por text,
  unique (tenant_id, chave)
);
create index if not exists dfp_sei_comandos_doc_idx on public.dfp_sei_comandos (documento_id, id);
create index if not exists dfp_sei_comandos_pend_idx on public.dfp_sei_comandos (tenant_id, situacao) where situacao in ('AGUARDANDO', 'MANUAL', 'ERRO', 'INCERTO');
create index if not exists dfp_sei_comandos_evento_idx on public.dfp_sei_comandos (evento_saida_id) where evento_saida_id is not null;

-- importação 1 clique (D7): consulta de processo pelo número; resultado minimizado (sem CPF, sem interessado PF), 7 dias
create table if not exists public.dfp_sei_consultas (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  conector_id text references public.dfp_conectores(id) on delete set null,
  solicitado_por text not null check (length(solicitado_por) between 1 and 80),
  protocolo text not null check (length(protocolo) between 3 and 60),
  evento_saida_id bigint references public.dfp_eventos_saida(id) on delete set null,
  situacao text not null default 'PENDENTE' check (situacao in ('PENDENTE', 'CONCLUIDA', 'NAO_ENCONTRADO', 'ERRO', 'EXPIRADA')),
  resultado jsonb check (resultado is null or (jsonb_typeof(resultado) = 'object' and octet_length(resultado::text) <= 65536)),
  erro text check (erro is null or length(erro) <= 500),
  solicitado_em timestamptz not null default now(),
  respondido_em timestamptz
);
create index if not exists dfp_sei_consultas_proto_idx on public.dfp_sei_consultas (tenant_id, protocolo, solicitado_em desc);
create index if not exists dfp_sei_consultas_usuario_idx on public.dfp_sei_consultas (tenant_id, solicitado_por, solicitado_em desc);
create index if not exists dfp_sei_consultas_evento_idx on public.dfp_sei_consultas (evento_saida_id) where evento_saida_id is not null;

-- coerência: conector, documento e processo do MESMO município (nenhum caminho mistura municípios na mesma instância)
create or replace function app.sei_coerencia() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v jsonb := to_jsonb(new);
begin
  if v->>'conector_id' is not null
     and not exists (select 1 from public.dfp_conectores c where c.id = v->>'conector_id' and c.tenant_id = new.tenant_id and c.sistema = 'SEI') then
    raise exception 'DFP: conector SEI de outro município (isolamento da integração)' using errcode = '42501';
  end if;
  if v->>'documento_id' is not null
     and not exists (select 1 from public.dfp_documentos d where d.id = v->>'documento_id' and d.tenant_id = new.tenant_id) then
    raise exception 'DFP: documento de outro município (isolamento da integração)' using errcode = '42501';
  end if;
  if v->>'processo_id' is not null
     and not exists (select 1 from public.dfp_sei_processos p where p.id = (v->>'processo_id')::bigint and p.tenant_id = new.tenant_id) then
    raise exception 'DFP: processo SEI de outro município (isolamento da integração)' using errcode = '42501';
  end if;
  if v ? 'atualizado_em' and tg_op = 'UPDATE' then
    new := jsonb_populate_record(new, jsonb_build_object('atualizado_em', now()));
  end if;
  return new;
end $$;
do $$
declare t text;
begin
  foreach t in array array['dfp_sei_processos', 'dfp_sei_processo_documentos', 'dfp_sei_documentos', 'dfp_sei_comandos', 'dfp_sei_consultas'] loop
    execute format('drop trigger if exists %I on public.%I', t || '_coerencia', t);
    execute format('create trigger %I before insert or update on public.%I for each row execute function app.sei_coerencia()', t || '_coerencia', t);
  end loop;
end $$;

-- ---------------------------------------------------------------------------------------------- 5. numeração (§7.12; sei-leste.md §6.3)
-- normaliza o número digitado/colado: maiúsculas, sem prefixos ("Processo SEI nº", "SEI nº", "Nº"), travessões → hífen,
-- sem espaços internos nem pontuação final. "SEI-150018/…" (SEI-RJ estadual) não perde o "SEI-".
create or replace function app.sei_normalizar(p text) returns text
language plpgsql immutable set search_path = ''
as $$
declare v text := upper(btrim(coalesce(p, '')));
begin
  v := translate(v, '–—‒−﹣－', '------');
  v := regexp_replace(v, '^PROCESSO(\s+ADMINISTRATIVO)?(\s+ELETR[OÔ]NICO)?(\s+SEI)?\s*(N[º°]\.?|NO\.|N\.)?\s*:?\s*', '');
  v := regexp_replace(v, '^SEI(\s*:|\s+N[º°]\.?|\s+NO\.|\s+N\.|\s+)\s*', '');
  v := regexp_replace(v, '^(N[º°]\.?|NO\.|N\.)\s*', '');
  v := regexp_replace(v, '\s+', '', 'g');
  v := regexp_replace(v, '[.;,:]+$', '');
  return left(v, 120);
end $$;

-- máscara de CPF em texto livre que venha do SEI (especificação, observações, andamentos): LGPD
create or replace function app.sei_mascarar(p text) returns text
language sql immutable set search_path = ''
as $$ select regexp_replace(coalesce(p, ''), '(^|[^0-9])([0-9]{3}[.]?[0-9]{3}[.]?[0-9]{3}-?[0-9]{2})([^0-9]|$)', '\1***.***.***-**\3', 'g') $$;

-- numeração do município: a do conector SEI (ativo primeiro; numeracao.regex/preset, preset, orgao.sigla) ou, sem
-- conector, a do pacote do município (tenants.settings.sei_numeracao: {preset, orgao_sigla, regex?, exemplo?, legados?}).
-- Devolve {configurada, regex, exemplo, preset, preset_nome, sistema, orgao_sigla, regex_generica, legados[{sistema, regex,
-- exemplo, aceitar_ate}], origem: conector|municipio}.
create or replace function app.sei_numeracao(p_tenant text) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare c public.dfp_conectores; v_cfg jsonb; v_num jsonb := '{}'::jsonb; v_preset text; v_sigla text; v_origem text; v_s jsonb;
        p public.dfp_sei_presets; v_regex text; v_ex text; v_leg jsonb := '[]'::jsonb; l jsonb; lp public.dfp_sei_presets; v_lout jsonb := '[]'::jsonb;
begin
  select * into c from public.dfp_conectores k where k.tenant_id = p_tenant and k.sistema = 'SEI' order by k.ativo desc, k.updated_at desc limit 1;
  v_cfg := coalesce(c.config, '{}'::jsonb);
  if c.id is not null then
    if jsonb_typeof(v_cfg->'numeracao') = 'object' then v_num := v_cfg->'numeracao'; end if;
    v_preset := upper(nullif(btrim(coalesce(v_num->>'preset', v_cfg->>'preset', '')), ''));
    v_sigla := upper(nullif(btrim(coalesce(v_cfg->'orgao'->>'sigla', '')), ''));
    v_origem := 'conector';
    if jsonb_typeof(v_num->'legados') = 'array' then v_leg := v_num->'legados'; end if;
  end if;
  if coalesce(v_num->>'regex', '') = '' and v_preset is null then
    select case when jsonb_typeof(t.settings->'sei_numeracao') = 'object' then t.settings->'sei_numeracao' end into v_s
      from public.tenants t where t.slug = p_tenant;
    if v_s is not null then
      v_num := v_s; v_origem := 'municipio';
      v_preset := upper(nullif(btrim(coalesce(v_s->>'preset', '')), ''));
      v_sigla := upper(nullif(btrim(coalesce(v_s->>'orgao_sigla', v_s->'orgao'->>'sigla', '')), ''));
      v_leg := case when jsonb_typeof(v_s->'legados') = 'array' then v_s->'legados' else '[]'::jsonb end;
    end if;
  end if;
  if v_preset is not null then select * into p from public.dfp_sei_presets x where x.preset = v_preset; end if;
  if v_sigla is not null and v_sigla !~ '^[A-Z][A-Z0-9]{1,9}$' then v_sigla := null; end if;
  v_regex := coalesce(nullif(v_num->>'regex', ''),
                      case when p.regex_orgao is not null and v_sigla is not null then replace(p.regex_orgao, '{SIGLA}', v_sigla) else p.regex end);
  if v_regex is null then return jsonb_build_object('configurada', false); end if;
  v_ex := coalesce(nullif(v_num->>'exemplo', ''),
                   case when p.regex_orgao is not null and v_sigla is not null then v_sigla || substr(p.exemplo, position('-' in p.exemplo)) else p.exemplo end);
  for l in select x from jsonb_array_elements(v_leg) x limit 10 loop
    lp := null;
    if jsonb_typeof(l) = 'string' then select * into lp from public.dfp_sei_presets x where x.preset = upper(l #>> '{}');
    elsif coalesce(l->>'preset', '') <> '' then select * into lp from public.dfp_sei_presets x where x.preset = upper(l->>'preset'); end if;
    v_lout := v_lout || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object(
      'sistema', upper(coalesce(case when jsonb_typeof(l) = 'object' then l->>'sistema' end, lp.sistema, 'OUTRO')),
      'regex', coalesce(case when jsonb_typeof(l) = 'object' then nullif(l->>'regex', '') end, lp.regex),
      'exemplo', coalesce(case when jsonb_typeof(l) = 'object' then nullif(l->>'exemplo', '') end, lp.exemplo),
      'aceitar_ate', case when jsonb_typeof(l) = 'object' then l->>'aceitar_ate' end)));
  end loop;
  return jsonb_strip_nulls(jsonb_build_object('configurada', true, 'regex', v_regex, 'exemplo', v_ex, 'preset', v_preset, 'preset_nome', p.nome,
    'sistema', coalesce(p.sistema, 'SEI'), 'orgao_sigla', v_sigla, 'regex_generica', case when p.regex_orgao is not null then p.regex end,
    'legados', v_lout, 'origem', v_origem));
end $$;

-- confere um número de processo contra a numeração do município (sem numeração configurada: texto livre, compatibilidade)
-- {valido, livre, legado, sistema, normalizado, preset, exemplo, motivo}
create or replace function app.sei_numero_valido(p_tenant text, p_numero text) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare n jsonb := app.sei_numeracao(p_tenant); v text := app.sei_normalizar(p_numero); l jsonb; v_outro text;
begin
  if btrim(coalesce(p_numero, '')) = '' then return jsonb_build_object('valido', false, 'motivo', 'informe o número do processo'); end if;
  if not coalesce((n->>'configurada')::boolean, false) then
    return jsonb_build_object('valido', true, 'livre', true, 'legado', false, 'normalizado', left(btrim(p_numero), 120));
  end if;
  begin
    if v ~ (n->>'regex') then
      return jsonb_strip_nulls(jsonb_build_object('valido', true, 'livre', false, 'legado', false, 'sistema', n->>'sistema', 'normalizado', v,
        'preset', n->>'preset', 'exemplo', n->>'exemplo'));
    end if;
    for l in select x from jsonb_array_elements(coalesce(n->'legados', '[]'::jsonb)) x loop
      if coalesce(l->>'regex', '') <> '' and v ~ (l->>'regex') then
        if coalesce(l->>'aceitar_ate', '') ~ '^\d{4}-\d{2}-\d{2}$' and (l->>'aceitar_ate')::date < app.hoje(p_tenant) then
          return jsonb_build_object('valido', false, 'legado', true, 'sistema', l->>'sistema', 'normalizado', v,
            'motivo', 'número do sistema legado ' || coalesce(l->>'sistema', '') || ' não é mais aceito (desde ' || to_char((l->>'aceitar_ate')::date, 'DD/MM/YYYY') || ')');
        end if;
        return jsonb_build_object('valido', true, 'livre', false, 'legado', true, 'sistema', l->>'sistema', 'normalizado', v, 'exemplo', l->>'exemplo');
      end if;
    end loop;
    if coalesce(n->>'regex_generica', '') <> '' and v ~ (n->>'regex_generica') then
      v_outro := split_part(v, '-', 1);
      return jsonb_build_object('valido', false, 'legado', false, 'normalizado', v, 'exemplo', n->>'exemplo',
        'motivo', 'número de outro órgão da instância (' || v_outro || '): os processos deste município começam por ' || coalesce(n->>'orgao_sigla', '?') || '-');
    end if;
  exception when others then
    return jsonb_build_object('valido', false, 'normalizado', v, 'motivo', 'numeração do SEI mal configurada (regex inválida): fale com o administrador');
  end;
  return jsonb_strip_nulls(jsonb_build_object('valido', false, 'legado', false, 'normalizado', v, 'exemplo', n->>'exemplo',
    'motivo', 'fora do formato dos processos do SEI do município' || coalesce(' (ex.: ' || (n->>'exemplo') || ')', '')));
end $$;

-- extrai de um texto livre (referência da demanda, campo "processo" do ato) o PRIMEIRO número no formato principal do SEI
-- do município (nunca o legado). Sem numeração configurada: null (não há como reconhecer com segurança).
create or replace function app.sei_extrair_numero(p_tenant text, p_texto text) returns text
language plpgsql stable security definer set search_path = ''
as $$
declare n jsonb; r jsonb; v_un text; v_t text; v_m text;
begin
  if btrim(coalesce(p_texto, '')) = '' then return null; end if;
  n := app.sei_numeracao(p_tenant);
  if not coalesce((n->>'configurada')::boolean, false) then return null; end if;
  r := app.sei_numero_valido(p_tenant, p_texto);
  if coalesce((r->>'valido')::boolean, false) and not coalesce((r->>'legado')::boolean, false) then return r->>'normalizado'; end if;
  begin
    v_un := regexp_replace(regexp_replace(n->>'regex', '^\^', ''), '[$]$', '');
    v_t := translate(upper(left(p_texto, 500)), '–—‒−﹣－', '------');
    v_m := substring(v_t from '(' || v_un || ')');
  exception when others then return null;
  end;
  if v_m is not null and v_m ~ (n->>'regex') then return v_m; end if;
  return null;
end $$;

-- ---------------------------------------------------------------------------------------------- 6. configuração do conector SEI
-- conector SEI v2 do município em operação (ativo, PULL/DIRETO/MANUAL, módulo do plano). PUSH = middleware legado (fora daqui).
create or replace function app.sei_conector(p_tenant text) returns public.dfp_conectores
language sql stable security definer set search_path = ''
as $$ select c.* from public.dfp_conectores c
       where c.tenant_id = p_tenant and c.sistema = 'SEI' and c.ativo and c.modo in ('PULL', 'DIRETO', 'MANUAL')
         and app.integracao_tem_modulo(p_tenant, 'SEI')
       order by c.updated_at desc limit 1 $$;

-- configuração efetiva (padrões seguros + o que o município configurou)
create or replace function app.sei_cfg(p_c public.dfp_conectores) returns jsonb
language sql stable set search_path = ''
as $$ select jsonb_build_object(
    'estrategia_assinatura', 'externo_assinado_dfp', 'granularidade_processo', 'processo_da_demanda_ou_novo',
    'nivel_acesso', '1', 'enviar_comprovante_ciencia', true, 'concluir_ao_encerrar', true, 'verificar_decisao_no_sei', false,
    'interessado_com_documento', false, 'interessado_pf_nome', false, 'vincular_auto_a_intimacao', false,
    'limite_inline_bytes', 4194304, 'conteudo_charset', 'UTF-8', 'polling_min', 15, 'polling_processo_min', 1440,
    'lembrete_bloco_dias', 3, 'comandos_validade_dias', 30, 'sigla_sistema', 'DFP', 'consulta_limite_hora_usuario', 30,
    'andamentos', jsonb_build_object('ciencia', true, 'contencioso', true, 'cancelamento', true,
                                     'cobranca', jsonb_build_array('LANCADO', 'DIVIDA_ATIVA', 'EXECUCAO_FISCAL', 'PARCELADO', 'PAGO', 'EXTINTO')))
  || coalesce(p_c.config, '{}'::jsonb) $$;

-- id de um item de configuração: "123" | 123 | {"id": "123", "sigla"/"nome": …}; "?" e vazio = não configurado
create or replace function app.sei_cfg_id(p jsonb) returns text
language sql immutable set search_path = ''
as $$ select nullif(nullif(btrim(case jsonb_typeof(p) when 'string' then p #>> '{}' when 'number' then p #>> '{}'
                                                     when 'object' then coalesce(p->>'id', '') else '' end), ''), '?') $$;

create or replace function app.sei_cfg_rotulo(p jsonb) returns text
language sql immutable set search_path = ''
as $$ select nullif(btrim(case jsonb_typeof(p) when 'string' then p #>> '{}' when 'number' then p #>> '{}'
                                             when 'object' then coalesce(p->>'nome', p->>'descricao', p->>'sigla', p->>'id', '') else '' end), '') $$;

create or replace function app.sei_tipo_rotulo(p_tipo text) returns text
language sql immutable set search_path = ''
as $$ select case upper(coalesce(p_tipo, '')) when 'AUTO DE INFRAÇÃO' then 'Auto de Infração' when 'INTIMAÇÃO' then 'Intimação'
              when 'NOTIFICAÇÃO' then 'Notificação' when 'TERMO DE ORIENTAÇÃO' then 'Termo de Orientação'
              when 'COMPROVANTE_CIENCIA' then 'Comprovante de ciência' else initcap(lower(coalesce(p_tipo, 'Documento'))) end $$;

create or replace function app.sei_meio_rotulo(p_meio text) returns text
language sql immutable set search_path = ''
as $$ select case upper(coalesce(p_meio, '')) when 'PRESENCIAL' then 'pessoal' when 'AR' then 'AR (Correios)'
              when 'DIARIO_OFICIAL' then 'edital no Diário Oficial' when 'EMAIL_CONFIRMADO' then 'e-mail confirmado'
              when 'WHATSAPP_CONFIRMADO' then 'WhatsApp confirmado' when 'WHATSAPP_ENVIO' then 'WhatsApp'
              when 'ELETRONICA_TACITA' then 'eletrônica (tácita)' when 'LEITURA_DIGITAL' then 'leitura digital'
              when 'DOMICILIO_ELETRONICO' then 'domicílio eletrônico' when 'COMPARECIMENTO' then 'comparecimento espontâneo'
              when 'RECUSA_TESTEMUNHA' then 'recusa testemunhada' else lower(replace(coalesce(p_meio, 'não informado'), '_', ' ')) end $$;

-- granularidade do processo para o tipo do documento (texto ou objeto por tipo; "*" = padrão do objeto)
create or replace function app.sei_granularidade(p_cfg jsonb, p_tipo text) returns text
language sql immutable set search_path = ''
as $$ select coalesce(case jsonb_typeof(p_cfg->'granularidade_processo')
                        when 'string' then p_cfg->>'granularidade_processo'
                        when 'object' then coalesce(p_cfg->'granularidade_processo'->>p_tipo, p_cfg->'granularidade_processo'->>'*') end,
                      'processo_da_demanda_ou_novo') $$;

-- a partir de quando o DFP manda documentos ao SEI (catch-up): enviar_desde, senão a homologação, senão a criação do conector
create or replace function app.sei_enviar_desde(p_c public.dfp_conectores) returns timestamptz
language plpgsql stable security definer set search_path = ''
as $$
declare v_cfg jsonb := coalesce(p_c.config, '{}'::jsonb); v timestamptz;
begin
  if coalesce(v_cfg->>'enviar_desde', '') ~ '^\d{4}-\d{2}-\d{2}$' then
    return ((v_cfg->>'enviar_desde')::date)::timestamp at time zone app.fuso(p_c.tenant_id);
  end if;
  begin v := (v_cfg->>'homologado_em')::timestamptz; exception when others then v := null; end;
  return coalesce(v, p_c.created_at, now());
end $$;

-- leitura no SEI (consulta/verificação): conector no agente ou direto, ativo, sem pausa, com o módulo e o contrato do WSDL
-- da instância verificado (S1). Não exige homologação: ler não grava nada.
create or replace function app.sei_leitura_liberada(p_c public.dfp_conectores) returns boolean
language sql stable security definer set search_path = ''
as $$ select p_c.id is not null and p_c.sistema = 'SEI' and p_c.ativo and p_c.modo in ('PULL', 'DIRETO') and p_c.pausado_motivo is null
         and app.integracao_tem_modulo(p_c.tenant_id, 'SEI')
         and coalesce(p_c.config->>'contrato_wsdl_sha256', '') ~ '^[0-9a-f]{64}$' and coalesce(btrim(p_c.config->>'contrato_verificado_em'), '') <> '' $$;

-- unidades da instância que são do órgão do município (último "Testar e descobrir"): sigla do órgão na unidade
-- (NIT, NIT/…, NIT-…), órgão informado pelo executor ou lista confirmada pelo admin (orgao.unidades_permitidas)
create or replace function app.sei_unidades_do_orgao(p_c public.dfp_conectores) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_res jsonb; v_sigla text := upper(coalesce(p_c.config->'orgao'->>'sigla', '')); v_perm jsonb;
begin
  select d.resultado into v_res from public.dfp_integracao_diagnosticos d
   where d.conector_id = p_c.id and jsonb_typeof(d.resultado->'unidades') = 'array' order by d.id desc limit 1;
  if v_res is null then return null; end if;
  v_perm := case when jsonb_typeof(p_c.config->'orgao'->'unidades_permitidas') = 'array' then p_c.config->'orgao'->'unidades_permitidas' else '[]'::jsonb end;
  return coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', u->>'id', 'sigla', u->>'sigla', 'descricao', u->>'descricao'))
                                    order by u->>'sigla')
                     from jsonb_array_elements(v_res->'unidades') u
                    where coalesce(u->>'id', '') <> ''
                      and ((v_sigla ~ '^[A-Z][A-Z0-9]{1,9}$'
                            and (upper(coalesce(u->>'orgao_sigla', u->>'orgao', '')) = v_sigla
                                 or upper(coalesce(u->>'sigla', '')) ~ ('^' || v_sigla || '([-/_. ]|$)')))
                           or v_perm @> jsonb_build_array(u->>'id'))), '[]'::jsonb);
end $$;

-- impedimentos do LADO SEI para gravar (além dos da A: contrato, hipótese PF, órgão, homologação): unidades do órgão (D1),
-- decisão de acesso para PJ (S3). Vazio = pode gravar.
create or replace function app.sei_conferir_config(p_c public.dfp_conectores) returns text[]
language plpgsql stable security definer set search_path = ''
as $$
declare b text[] := '{}'; v_cfg jsonb := app.sei_cfg(p_c); v_un jsonb; v_id text; k text; v jsonb;
begin
  if p_c.id is null or p_c.modo not in ('PULL', 'DIRETO') then return b; end if;
  v_id := app.sei_cfg_id(v_cfg->'unidade_geradora');
  if v_id is null then b := b || 'informe a unidade geradora no SEI (unidade_geradora.id)'::text; end if;
  v_un := app.sei_unidades_do_orgao(p_c);
  if v_un is null then
    b := b || 'use Testar e descobrir: a lista de unidades da instância (listarUnidades) ainda não foi recebida'::text;
  else
    if v_id is not null and not v_un @> jsonb_build_array(jsonb_build_object('id', v_id)) then
      b := b || ('a unidade geradora ' || v_id || ' não pertence ao órgão ' || coalesce(v_cfg->'orgao'->>'sigla', '?') || ' na instância (D1)');
    end if;
    for k, v in select x.key, x.value from jsonb_each(case when jsonb_typeof(v_cfg->'unidades_destino') = 'object' then v_cfg->'unidades_destino' else '{}'::jsonb end) x loop
      if app.sei_cfg_id(v) is not null and not v_un @> jsonb_build_array(jsonb_build_object('id', app.sei_cfg_id(v))) then
        b := b || ('a unidade de destino ' || k || ' (' || app.sei_cfg_id(v) || ') não pertence ao órgão na instância');
      end if;
    end loop;
  end if;
  if app.sei_cfg_id(v_cfg->'hipoteses'->'PJ') is null and coalesce(v_cfg->>'nivel_acesso', '1') <> '0' then
    b := b || 'defina o acesso dos documentos de pessoa jurídica (hipoteses.PJ, com a Controladoria, ou nivel_acesso "0" = público): "Informação Pessoal" é só para pessoa física (S3)'::text;
  end if;
  return b;
end $$;

-- escrita no SEI liberada: travas da A (E3/S1/homologação) + as do SEI acima
create or replace function app.sei_escrita_liberada(p_c public.dfp_conectores) returns boolean
language sql stable security definer set search_path = ''
as $$ select p_c.id is not null and p_c.modo in ('PULL', 'DIRETO') and app.integracao_liberado_escrita(p_c.id)
         and cardinality(app.sei_conferir_config(p_c)) = 0 $$;

-- validação da configuração do SEI (gancho da A: app.validar_config_conector). Nunca lança: devolve a lista de erros.
create or replace function app.validar_config_sei_extra(p jsonb) returns text[]
language plpgsql stable security definer set search_path = ''
as $$
declare e text[] := '{}'; v_preset text; pr public.dfp_sei_presets; k text; v jsonb; x jsonb; b text;
begin
  if p is null or jsonb_typeof(p) <> 'object' then return e; end if;
  v_preset := upper(nullif(btrim(coalesce(p->'numeracao'->>'preset', p->>'preset', '')), ''));
  if v_preset is not null then
    select * into pr from public.dfp_sei_presets s where s.preset = v_preset;
    if pr.preset is null then
      e := e || ('preset de numeração desconhecido: ' || v_preset || ' (use ' || (select string_agg(s.preset, ', ' order by s.ordem) from public.dfp_sei_presets s where not s.legado) || ')');
    elsif pr.legado then e := e || ('o preset ' || v_preset || ' é de sistema legado: use-o em numeracao.legados');
    elsif pr.regex_orgao is not null and coalesce(btrim(p->'orgao'->>'sigla'), '') = '' then
      e := e || ('o preset ' || v_preset || ' exige a sigla do órgão do município na instância (orgao.sigla, ex.: NIT)');
    end if;
  end if;
  if jsonb_typeof(p->'numeracao'->'legados') = 'array' then
    for x in select y from jsonb_array_elements(p->'numeracao'->'legados') y loop
      if jsonb_typeof(x) = 'object' and coalesce(x->>'preset', '') <> ''
         and not exists (select 1 from public.dfp_sei_presets s where s.preset = upper(x->>'preset')) then
        e := e || ('numeracao.legados: preset desconhecido ' || (x->>'preset'));
      end if;
      if jsonb_typeof(x) = 'object' and coalesce(x->>'aceitar_ate', '') <> '' and (x->>'aceitar_ate') !~ '^\d{4}-\d{2}-\d{2}$' then
        e := e || 'numeracao.legados: aceitar_ate no formato AAAA-MM-DD'::text;
      end if;
    end loop;
  end if;
  if p ? 'hipoteses' then
    if jsonb_typeof(p->'hipoteses') <> 'object' then e := e || 'hipoteses: objeto {"PF": "<id>", "PJ": "<id>" ou null}'::text;
    else
      for k, v in select y.key, y.value from jsonb_each(p->'hipoteses') y loop
        if k not in ('PF', 'PJ') then e := e || ('hipoteses: só PF e PJ (' || k || ')');
        elsif jsonb_typeof(v) not in ('string', 'number', 'object', 'null') then e := e || ('hipoteses.' || k || ': id ou {"id", "nome"}');
        end if;
      end loop;
    end if;
  end if;
  foreach k in array array['unidade_geradora'] loop
    if p ? k and jsonb_typeof(p->k) not in ('object', 'string', 'number', 'null') then e := e || (k || ': id ou {"id", "sigla"}'); end if;
  end loop;
  foreach k in array array['unidades_destino', 'series', 'tipos_procedimento'] loop
    if p ? k and jsonb_typeof(p->k) <> 'object' then e := e || (k || ': objeto');
    elsif p ? k and exists (select 1 from jsonb_each(p->k) y where jsonb_typeof(y.value) not in ('object', 'string', 'number', 'null')) then
      e := e || (k || ': cada item é um id ou {"id", "nome"}');
    end if;
  end loop;
  if p ? 'unidades_destino' and jsonb_typeof(p->'unidades_destino') = 'object'
     and exists (select 1 from jsonb_object_keys(p->'unidades_destino') y where y not in ('julgamento_1a', 'recurso_2a', 'divida_ativa_pgm')) then
    e := e || 'unidades_destino: julgamento_1a, recurso_2a, divida_ativa_pgm'::text;
  end if;
  if p ? 'assuntos' and jsonb_typeof(p->'assuntos') <> 'array' then e := e || 'assuntos: lista de códigos estruturados'::text; end if;
  if p ? 'orgao' and jsonb_typeof(p->'orgao') = 'object' and p->'orgao' ? 'unidades_permitidas' and jsonb_typeof(p->'orgao'->'unidades_permitidas') <> 'array' then
    e := e || 'orgao.unidades_permitidas: lista de ids de unidade'::text;
  end if;
  foreach b in array array['interessado_pf_nome', 'vincular_auto_a_intimacao'] loop
    begin perform app.integracao_bool(p->b, b);
    exception when others then e := e || regexp_replace(sqlerrm, '^DFP: ', ''); end;
  end loop;
  if p ? 'enviar_desde' and jsonb_typeof(p->'enviar_desde') <> 'null' and coalesce(p->>'enviar_desde', '') !~ '^\d{4}-\d{2}-\d{2}$' then
    e := e || 'enviar_desde: data AAAA-MM-DD'::text;
  end if;
  if not app.integracao_json_inteiro(p->'polling_processo_min', 15, 10080) then e := e || 'polling_processo_min: 15 a 10080 minutos'::text; end if;
  if not app.integracao_json_inteiro(p->'lembrete_bloco_dias', 1, 60) then e := e || 'lembrete_bloco_dias: 1 a 60'::text; end if;
  if not app.integracao_json_inteiro(p->'comandos_validade_dias', 1, 365) then e := e || 'comandos_validade_dias: 1 a 365'::text; end if;
  if not app.integracao_json_inteiro(p->'consulta_limite_hora_usuario', 1, 500) then e := e || 'consulta_limite_hora_usuario: 1 a 500'::text; end if;
  if p ? 'servico' and coalesce(p->>'servico', '') !~ '^[A-Za-z0-9_.-]{2,60}$' then
    e := e || 'servico: nome do serviço cadastrado no SEI para este município (letras, dígitos, _ . -)'::text;
  end if;
  if length(coalesce(p->>'remetente_nome', '')) > 100 then e := e || 'remetente_nome: até 100 caracteres'::text; end if;
  if length(coalesce(p->>'especificacao_sufixo', '')) > 60 then e := e || 'especificacao_sufixo: até 60 caracteres'::text; end if;
  if p ? 'andamentos' then
    if jsonb_typeof(p->'andamentos') <> 'object' then e := e || 'andamentos: objeto {ciencia, contencioso, cancelamento, cobranca:[…]}'::text;
    else
      foreach b in array array['ciencia', 'contencioso', 'cancelamento'] loop
        begin perform app.integracao_bool(p->'andamentos'->b, 'andamentos.' || b);
        exception when others then e := e || regexp_replace(sqlerrm, '^DFP: ', ''); end;
      end loop;
      if p->'andamentos' ? 'cobranca' and (jsonb_typeof(p->'andamentos'->'cobranca') <> 'array'
         or exists (select 1 from jsonb_array_elements_text(p->'andamentos'->'cobranca') y
                     where y not in ('LANCADO', 'COBRANCA_ADMINISTRATIVA', 'PARCELADO', 'DIVIDA_ATIVA', 'PROTESTADO', 'EXECUCAO_FISCAL', 'SUSPENSO_JUDICIAL', 'PAGO', 'EXTINTO'))) then
        e := e || 'andamentos.cobranca: lista de situações da cobrança (LANCADO, DIVIDA_ATIVA, PAGO, EXTINTO…)'::text;
      end if;
    end if;
  end if;
  return e;
end $$;

-- ---------------------------------------------------------------------------------------------- 7. processo do documento
-- processo SEI já vinculado ao documento (ou null)
create or replace function app.sei_processo_do_documento(p_documento_id text) returns public.dfp_sei_processos
language sql stable security definer set search_path = ''
as $$ select p.* from public.dfp_sei_processo_documentos l join public.dfp_sei_processos p on p.id = l.processo_id
       where l.documento_id = p_documento_id $$;

-- registra (ou reaproveita) o processo do município e vincula o documento a ele. p_forcar troca o vínculo existente.
create or replace function app.sei_vincular_processo(p_tenant text, p_conector text, p_documento_id text, p_protocolo text, p_origem text,
  p_extra jsonb default '{}'::jsonb, p_forcar boolean default false, p_por text default 'integracao')
returns bigint language plpgsql security definer set search_path = ''
as $$
declare v_pid bigint; v_ext jsonb := case when jsonb_typeof(p_extra) = 'object' then p_extra else '{}'::jsonb end; v_proc_origem text;
begin
  if coalesce(btrim(p_protocolo), '') = '' then raise exception 'DFP: protocolo do processo SEI vazio' using errcode = '22023'; end if;
  v_proc_origem := case when p_origem = 'VINCULADO' then 'RETORNO' else p_origem end;
  insert into public.dfp_sei_processos as x (tenant_id, conector_id, documento_id, demanda_id, protocolo_formatado, id_procedimento, link_acesso,
                                             origem, sistema_origem)
  values (p_tenant, p_conector, case when p_origem in ('CRIADO_PELO_DFP', 'INFORMADO_MANUAL') then p_documento_id end,
          nullif(v_ext->>'demanda_id', ''), left(p_protocolo, 60), left(nullif(v_ext->>'id_procedimento', ''), 40),
          case when coalesce(v_ext->>'link_acesso', '') ~ '^https?://' then left(v_ext->>'link_acesso', 1000) end,
          v_proc_origem, coalesce(nullif(v_ext->>'sistema_origem', ''), 'SEI'))
  on conflict (tenant_id, protocolo_formatado) do update set
     conector_id = coalesce(x.conector_id, excluded.conector_id),
     id_procedimento = coalesce(x.id_procedimento, excluded.id_procedimento),
     link_acesso = coalesce(excluded.link_acesso, x.link_acesso),
     documento_id = case when excluded.origem = 'CRIADO_PELO_DFP' then excluded.documento_id else coalesce(x.documento_id, excluded.documento_id) end,
     origem = case when excluded.origem = 'CRIADO_PELO_DFP' then 'CRIADO_PELO_DFP' else x.origem end,
     demanda_id = coalesce(x.demanda_id, excluded.demanda_id)
  returning x.id into v_pid;
  if p_documento_id is not null then
    insert into public.dfp_sei_processo_documentos as l (documento_id, tenant_id, processo_id, origem, criado_por)
    values (p_documento_id, p_tenant, v_pid, p_origem, left(p_por, 80))
    on conflict (documento_id) do update set processo_id = excluded.processo_id, origem = excluded.origem, criado_por = excluded.criado_por
     where p_forcar or l.processo_id = excluded.processo_id;
  end if;
  return v_pid;
end $$;

-- algum documento está criando o processo agora? (gerarProcedimento enfileirado/em andamento/incerto)
create or replace function app.sei_criacao_em_andamento(p_documento_id text) returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.dfp_sei_documentos s left join public.dfp_eventos_saida e on e.id = s.evento_saida_id
                      where s.documento_id = p_documento_id and s.abre_processo and s.situacao in ('PENDENTE', 'INCERTO')
                        and s.evento_saida_id is not null
                        and coalesce(e.status, 'DESCARTADO') not in ('REJEITADO', 'DESCARTADO', 'DEAD_LETTER')) $$;

-- de onde vem o processo do documento (D2): CONHECIDO (vinculado), CONHECIDO_NOVO (número SEI válido no ato/demanda),
-- AGUARDANDO (outro envio está criando o processo), ABRIR (gerarProcedimento) ou INFORMAR (somente_anexar sem processo)
create or replace function app.sei_resolver_processo(p_c public.dfp_conectores, p_doc public.dfp_documentos) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_cfg jsonb := app.sei_cfg(p_c); v_gran text; p public.dfp_sei_processos; v_num text; v_ref text; v_int public.dfp_documentos; r record;
begin
  p := app.sei_processo_do_documento(p_doc.id);
  if p.id is not null then
    return jsonb_build_object('estado', 'CONHECIDO', 'processo_id', p.id, 'protocolo', p.protocolo_formatado, 'origem', p.origem);
  end if;
  if app.sei_criacao_em_andamento(p_doc.id) then
    return jsonb_build_object('estado', 'AGUARDANDO', 'por_documento', p_doc.id, 'motivo', 'o processo está sendo criado pelo envio deste documento');
  end if;
  v_gran := app.sei_granularidade(v_cfg, p_doc.tipo);
  if v_gran = 'por_auto' then return jsonb_build_object('estado', 'ABRIR', 'granularidade', v_gran); end if;
  -- auto da hipótese A no processo da intimação descumprida (opcional: vincular_auto_a_intimacao)
  if coalesce((v_cfg->>'vincular_auto_a_intimacao')::boolean, false) and p_doc.intimacao_vinculada_id is not null then
    select * into v_int from public.dfp_documentos d where d.id = p_doc.intimacao_vinculada_id and d.tenant_id = p_doc.tenant_id;
    if v_int.id is not null then
      p := app.sei_processo_do_documento(v_int.id);
      if p.id is not null then
        return jsonb_build_object('estado', 'CONHECIDO_NOVO', 'protocolo', p.protocolo_formatado, 'origem', 'VINCULADO', 'de_documento', v_int.id);
      end if;
      if app.sei_criacao_em_andamento(v_int.id) then
        return jsonb_build_object('estado', 'AGUARDANDO', 'por_documento', v_int.id, 'motivo', 'aguardando o processo da intimação ' || v_int.numero_doc);
      end if;
    end if;
  end if;
  -- processo da demanda: número SEI válido no próprio ato (campo processo) ou na referência da demanda (nunca legado)
  select dm.referencia_sei into v_ref from public.dfp_demandas dm where dm.id = p_doc.demanda_id and dm.tenant_id = p_doc.tenant_id;
  v_num := coalesce(app.sei_extrair_numero(p_doc.tenant_id, p_doc.payload->>'processo'), app.sei_extrair_numero(p_doc.tenant_id, v_ref));
  if v_num is not null then
    return jsonb_build_object('estado', 'CONHECIDO_NOVO', 'protocolo', v_num, 'origem', 'DEMANDA', 'granularidade', v_gran);
  end if;
  if v_gran = 'por_fiscalizacao' and p_doc.demanda_id is not null then
    select * into p from public.dfp_sei_processos x where x.tenant_id = p_doc.tenant_id and x.demanda_id = p_doc.demanda_id
     order by (x.origem = 'CRIADO_PELO_DFP') desc, x.id limit 1;
    if p.id is not null then
      return jsonb_build_object('estado', 'CONHECIDO_NOVO', 'protocolo', p.protocolo_formatado, 'origem', 'DEMANDA', 'granularidade', v_gran);
    end if;
    for r in select d.id, d.numero_doc from public.dfp_documentos d where d.tenant_id = p_doc.tenant_id and d.demanda_id = p_doc.demanda_id and d.id <> p_doc.id loop
      if app.sei_criacao_em_andamento(r.id) then
        return jsonb_build_object('estado', 'AGUARDANDO', 'por_documento', r.id, 'motivo', 'aguardando o processo da fiscalização (' || r.numero_doc || ')');
      end if;
    end loop;
  end if;
  if v_gran = 'somente_anexar' then
    return jsonb_build_object('estado', 'INFORMAR', 'granularidade', v_gran, 'motivo', 'a configuração só anexa a processo existente: informe o número do processo SEI');
  end if;
  return jsonb_build_object('estado', 'ABRIR', 'granularidade', v_gran,
    'demanda_id', case when v_gran = 'por_fiscalizacao' then p_doc.demanda_id end);
end $$;

-- nível de acesso e hipótese legal (§7.6, S3): PF e comprovante de ciência (dados do recebedor) → restrito + Informação
-- Pessoal; PJ → hipótese própria (hipoteses.PJ) ou público (nivel_acesso "0"); sem decisão para PJ → faltando (nunca
-- "Informação Pessoal" para PJ). Sigiloso nunca.
create or replace function app.sei_acesso(p_cfg jsonb, p_doc public.dfp_documentos, p_papel text) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_nat text := coalesce(p_doc.sujeito_natureza, app.natureza_documento(p_doc.cnpj), 'PF'); v_pf jsonb; v_pj jsonb;
begin
  v_pf := coalesce(case when jsonb_typeof(p_cfg->'hipoteses') = 'object' then p_cfg->'hipoteses'->'PF' end, p_cfg->'id_hipotese_legal');
  v_pj := case when jsonb_typeof(p_cfg->'hipoteses') = 'object' then p_cfg->'hipoteses'->'PJ' end;
  if p_papel = 'COMPROVANTE_CIENCIA' or v_nat = 'PF' then
    return jsonb_strip_nulls(jsonb_build_object('natureza', v_nat, 'nivel_acesso', '1', 'id_hipotese_legal', app.sei_cfg_id(v_pf),
      'rotulo', 'Restrito — ' || coalesce(case when jsonb_typeof(v_pf) = 'object' then app.sei_cfg_rotulo(v_pf) end, 'Informação Pessoal (art. 31 da Lei 12.527/2011)'),
      'faltando', case when app.sei_cfg_id(v_pf) is null then 'hipótese legal "Informação Pessoal" (hipoteses.PF)' end));
  end if;
  if app.sei_cfg_id(v_pj) is not null then
    return jsonb_build_object('natureza', v_nat, 'nivel_acesso', '1', 'id_hipotese_legal', app.sei_cfg_id(v_pj),
      'rotulo', 'Restrito — ' || coalesce(case when jsonb_typeof(v_pj) = 'object' then app.sei_cfg_rotulo(v_pj) end, 'hipótese configurada para pessoa jurídica'));
  end if;
  if coalesce(p_cfg->>'nivel_acesso', '1') = '0' then
    return jsonb_build_object('natureza', v_nat, 'nivel_acesso', '0', 'rotulo', 'Público');
  end if;
  return jsonb_build_object('natureza', v_nat, 'nivel_acesso', null, 'rotulo', 'a definir',
    'faltando', 'acesso de documentos de pessoa jurídica (hipoteses.PJ ou nivel_acesso "0") — S3');
end $$;

-- monta o comando sei.documento_registrar (§7.5) — ou, com p_manual, o pacote para o protocolo à mão. Lista fechada de
-- campos: sem domicílio, sem contatos, sem CPF; nome só da PJ (Interessados). "faltando" = configuração ausente.
create or replace function app.sei_montar_documento(p_c public.dfp_conectores, p_doc public.dfp_documentos, p_papel text, p_tipo_sei text,
  p_hash text, p_path text, p_resol jsonb, p_manual boolean default false) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_cfg jsonb := app.sei_cfg(p_c); v_ac jsonb := app.sei_acesso(app.sei_cfg(p_c), p_doc, p_papel); v_falta text[] := '{}';
        v_t public.dfp_tenants; v_fiscal public.dfp_servidores; v_cc public.dfp_ciencia_comprovantes; v_unid text; v_serie_k text; v_serie jsonb;
        v_tp jsonb; v_inter jsonb := '[]'::jsonb; v_nat text; v_esp text; v_num text; v_data text; v_abrir jsonb; v_proc jsonb; v_desc text;
        v_nome_arq text; v_marc text; v_conteudo jsonb;
begin
  select * into v_t from public.dfp_tenants t where t.id = p_doc.tenant_id;
  select * into v_fiscal from public.dfp_servidores s where s.id = p_doc.fiscal_id;
  v_nat := v_ac->>'natureza';
  v_unid := app.sei_cfg_id(v_cfg->'unidade_geradora');
  if v_unid is null and not p_manual then v_falta := v_falta || 'unidade geradora (unidade_geradora.id)'::text; end if;
  v_serie_k := case p_papel when 'ATO' then p_doc.tipo else p_papel end;
  v_serie := v_cfg->'series'->v_serie_k;
  if app.sei_cfg_id(v_serie) is null and not p_manual then v_falta := v_falta || ('série do documento "' || v_serie_k || '" (series)'); end if;
  if v_ac ? 'faltando' then v_falta := v_falta || (v_ac->>'faltando'); end if;
  v_marc := '[DFP tenant=' || p_doc.tenant_id || ' doc=' || p_doc.id || ']';
  if p_papel = 'COMPROVANTE_CIENCIA' then
    select * into v_cc from public.dfp_ciencia_comprovantes k where k.documento_id = p_doc.id and k.ciencia_id = p_doc.ciencia_registro_id;
    if v_cc.ciencia_id is null then
      select * into v_cc from public.dfp_ciencia_comprovantes k where k.documento_id = p_doc.id order by k.gerado_em desc limit 1;
    end if;
    v_num := coalesce(v_cc.numero, p_doc.numero_doc || '/CC');
    v_data := to_char(coalesce(v_cc.gerado_em, now()) at time zone app.fuso(p_doc.tenant_id), 'DD/MM/YYYY');
    v_desc := 'Comprovante de ciência — ' || app.sei_tipo_rotulo(p_doc.tipo) || ' ' || p_doc.numero_doc;
  else
    v_num := p_doc.numero_doc;
    v_data := to_char(coalesce(p_doc.emitido_em, p_doc.created_at, now()) at time zone app.fuso(p_doc.tenant_id), 'DD/MM/YYYY');
    v_desc := app.sei_tipo_rotulo(p_doc.tipo) || ' ' || p_doc.numero_doc || ' (DFP Campo)';
  end if;
  v_nome_arq := regexp_replace(v_num, '[^A-Za-z0-9._-]', '-', 'g') || '.pdf';
  -- Interessados: PJ → razão social (CNPJ só com interessado_com_documento); PF → nada (nome só com interessado_pf_nome)
  if v_nat = 'PJ' and coalesce(btrim(p_doc.razao_social), '') <> '' then
    v_inter := jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('nome', left(btrim(p_doc.razao_social), 150),
      'cnpj', case when coalesce((v_cfg->>'interessado_com_documento')::boolean, false) and length(app.so_digitos(p_doc.cnpj)) = 14
                   then app.so_digitos(p_doc.cnpj) end)));
  elsif v_nat = 'PF' and coalesce((v_cfg->>'interessado_pf_nome')::boolean, false) and coalesce(btrim(p_doc.razao_social), '') <> '' then
    v_inter := jsonb_build_array(jsonb_build_object('nome', left(btrim(p_doc.razao_social), 150)));
  end if;
  -- Especificação: tipo + número + área (nunca nome nem documento do autuado: §7.6)
  v_esp := left(app.sei_tipo_rotulo(p_doc.tipo) || ' ' || p_doc.numero_doc || ' — '
                || coalesce(nullif(btrim(v_cfg->>'especificacao_sufixo'), ''), nullif(btrim(v_t.identidade->>'nome_departamento'), ''), 'Fiscalização') , 100);
  if coalesce(p_resol->>'estado', '') = 'ABRIR' then
    v_tp := v_cfg->'tipos_procedimento'->p_doc.tipo;
    if app.sei_cfg_id(v_tp) is null and not p_manual then v_falta := v_falta || ('tipo de processo para "' || p_doc.tipo || '" (tipos_procedimento)'); end if;
    v_abrir := jsonb_strip_nulls(jsonb_build_object('id_tipo_procedimento', app.sei_cfg_id(v_tp), 'tipo_procedimento_rotulo', app.sei_cfg_rotulo(v_tp),
      'especificacao', v_esp, 'assuntos', case when jsonb_typeof(v_cfg->'assuntos') = 'array' then v_cfg->'assuntos' else '[]'::jsonb end,
      'interessados', v_inter, 'observacao', v_marc, 'nivel_acesso', v_ac->>'nivel_acesso', 'id_hipotese_legal', v_ac->>'id_hipotese_legal',
      'demanda_id', p_resol->>'demanda_id'));
    v_proc := jsonb_build_object('protocolo', null, 'abrir', v_abrir);
  else
    v_proc := jsonb_strip_nulls(jsonb_build_object('protocolo', p_resol->>'protocolo', 'abrir', null));
  end if;
  if p_tipo_sei = 'G' then
    -- estratégia gerado_bloco_sei (fase 2 no executor): o conteúdo do ato vai ao SEI para ser assinado lá (lista fechada de campos)
    v_conteudo := jsonb_strip_nulls(jsonb_build_object('formato', 'campos_do_ato', 'charset', v_cfg->>'conteudo_charset',
      'campos', (select coalesce(jsonb_object_agg(k.key, k.value), '{}'::jsonb) from jsonb_each(coalesce(p_doc.payload, '{}'::jsonb)) k
                  where k.key in ('relato', 'fato', 'exigencia', 'baseLegal', 'sancaoPrevista', 'prazo', 'orientacao', 'textoInformativo', 'multa',
                                  'fundamentoDireto', 'hipotese', 'intimacaoVinculadaNumero', 'razao', 'endereco', 'inscricao', 'processo'))));
  end if;
  return jsonb_build_object('faltando', to_jsonb(v_falta), 'dados', jsonb_strip_nulls(jsonb_build_object(
    'schema', 'dfp.sei.documento_registrar/2', 'papel', p_papel, 'tipo_sei', p_tipo_sei,
    'estrategia', case p_tipo_sei when 'G' then 'gerado_bloco_sei' else 'externo_assinado_dfp' end,
    'documento', jsonb_strip_nulls(jsonb_build_object('documento_id', p_doc.id, 'tipo', p_doc.tipo, 'numero', p_doc.numero_doc,
        'emitido_em', app.iso_tz(p_doc.emitido_em, p_doc.tenant_id), 'data_fato', p_doc.data_fato, 'codigo_verificacao', p_doc.codigo_verificacao,
        'natureza', v_nat, 'assinatura', jsonb_strip_nulls(jsonb_build_object('meio', p_doc.assinatura_meio, 'status', p_doc.assinatura_status,
                                                                                 'data', app.iso_tz(p_doc.assinatura_data, p_doc.tenant_id))),
        'fiscal', jsonb_strip_nulls(jsonb_build_object('matricula', p_doc.fiscal_matricula, 'sei_sigla', v_fiscal.sei_sigla)))),
    'processo', v_proc,
    'sei', jsonb_strip_nulls(jsonb_build_object('sigla_sistema', coalesce(v_cfg->>'sigla_sistema', 'DFP'), 'id_unidade', v_unid,
        'unidade_rotulo', app.sei_cfg_rotulo(v_cfg->'unidade_geradora'), 'id_serie', app.sei_cfg_id(v_serie), 'serie_rotulo', app.sei_cfg_rotulo(v_serie),
        'tipo', p_tipo_sei, 'numero', v_num, 'data', v_data, 'descricao', v_desc, 'nome_arvore', v_num,
        'nivel_acesso', v_ac->>'nivel_acesso', 'id_hipotese_legal', v_ac->>'id_hipotese_legal', 'acesso_rotulo', v_ac->>'rotulo',
        'remetente_nome', coalesce(nullif(btrim(v_cfg->>'remetente_nome'), ''), coalesce(nullif(btrim(v_t.sigla_orgao), ''), 'Fiscalização') || ' — DFP Campo'),
        'sin_bloqueado', 'S', 'interessados', v_inter, 'limite_inline_bytes', (v_cfg->>'limite_inline_bytes')::bigint,
        'conteudo_charset', v_cfg->>'conteudo_charset')),
    'arquivo', case when p_tipo_sei = 'R' then jsonb_strip_nulls(jsonb_build_object('papel', p_papel, 'nome', v_nome_arq, 'sha256', p_hash,
        'assinado', p_papel = 'ATO', 'path', case when p_manual then p_path end)) end,
    'conteudo', v_conteudo,
    'bloco', case when p_tipo_sei = 'G' then jsonb_strip_nulls(jsonb_build_object('tipo', 'A',
        'descricao', left('DFP - ' || to_char(now() at time zone app.fuso(p_doc.tenant_id), 'DD/MM/YYYY') || ' - ' || coalesce(v_fiscal.sei_sigla, p_doc.fiscal_matricula, ''), 100),
        'unidades_disponibilizacao', jsonb_build_array(coalesce(app.sei_cfg_id(v_cfg->'bloco'->'unidade'), v_unid)),
        'assinante_sigla', v_fiscal.sei_sigla)) end,
    'marcador', v_marc)));
end $$;

-- ---------------------------------------------------------------------------------------------- 8. envio (documentos e comandos)
-- envia (ou mantém aguardando) um documento ao SEI. Devolve a situação: ENFILEIRADO | AGUARDANDO | MANUAL | <situação atual>
create or replace function app.sei_documento_despachar(p_id bigint) returns text
language plpgsql security definer set search_path = ''
as $$
declare sd public.dfp_sei_documentos; c public.dfp_conectores; d public.dfp_documentos; v_res jsonb; m jsonb; v_chave text; v_ev bigint;
        v_pid bigint; v_motivo text; n integer;
begin
  select * into sd from public.dfp_sei_documentos x where x.id = p_id for update;
  if sd.id is null or sd.situacao <> 'PENDENTE' then return coalesce(sd.situacao, 'INEXISTENTE'); end if;
  if sd.evento_saida_id is not null then return 'ENFILEIRADO'; end if;
  c := app.sei_conector(sd.tenant_id);
  if c.id is null then
    update public.dfp_sei_documentos set motivo_espera = 'sem conector SEI ativo' where id = sd.id and motivo_espera is distinct from 'sem conector SEI ativo';
    return 'AGUARDANDO';
  end if;
  if c.modo = 'MANUAL' or sd.modo = 'MANUAL' then return 'MANUAL'; end if;
  if not app.sei_escrita_liberada(c) then
    update public.dfp_sei_documentos set motivo_espera = 'conector não liberado para gravar no SEI', conector_id = c.id where id = sd.id;
    return 'AGUARDANDO';
  end if;
  select * into d from public.dfp_documentos x where x.id = sd.documento_id;
  -- documentos da mesma demanda decidem o processo um de cada vez (dois atos assinados juntos não abrem dois processos)
  if d.demanda_id is not null then perform pg_advisory_xact_lock(hashtext('dfp:sei:processo:' || d.tenant_id || ':' || d.demanda_id)); end if;
  v_res := app.sei_resolver_processo(c, d);
  if v_res->>'estado' = 'CONHECIDO_NOVO' then
    v_pid := app.sei_vincular_processo(c.tenant_id, c.id, d.id, v_res->>'protocolo', coalesce(v_res->>'origem', 'DEMANDA'),
               jsonb_build_object('demanda_id', case when v_res->>'origem' = 'DEMANDA' then d.demanda_id end), false, 'integracao');
    v_res := jsonb_build_object('estado', 'CONHECIDO', 'processo_id', v_pid, 'protocolo', v_res->>'protocolo');
  end if;
  if v_res->>'estado' = 'AGUARDANDO' or (v_res->>'estado' = 'ABRIR' and sd.papel <> 'ATO') then
    v_motivo := coalesce(v_res->>'motivo', 'aguardando o processo do ato no SEI');
    update public.dfp_sei_documentos set motivo_espera = left(v_motivo, 500), conector_id = c.id where id = sd.id;
    return 'AGUARDANDO';
  end if;
  if v_res->>'estado' = 'INFORMAR' then
    update public.dfp_sei_documentos set motivo_espera = left(v_res->>'motivo', 500), conector_id = c.id where id = sd.id;
    perform app.integracao_pendencia_abrir(c.tenant_id, 'SEI_PROCESSO_A_INFORMAR',
      'Informe o processo SEI de ' || app.sei_tipo_rotulo(d.tipo) || ' ' || d.numero_doc || ' (a configuração só anexa a processo existente)',
      c.id, d.id, null, 'SEI_PROCESSO_DESCONHECIDO', jsonb_build_object('papel', sd.papel, 'sei_documento_id', sd.id));
    return 'AGUARDANDO';
  end if;
  m := app.sei_montar_documento(c, d, sd.papel, sd.tipo_sei, sd.hash_pdf_enviado, sd.arquivo_path, v_res, false);
  if jsonb_array_length(m->'faltando') > 0 then
    v_motivo := 'configuração do SEI incompleta: ' || (select string_agg(x, '; ') from jsonb_array_elements_text(m->'faltando') x);
    update public.dfp_sei_documentos set motivo_espera = left(v_motivo, 500), conector_id = c.id where id = sd.id;
    perform app.integracao_pendencia_abrir(c.tenant_id, 'CONFIG_INVALIDA', left(v_motivo, 500) || ' — ' || d.numero_doc, c.id, d.id, null,
      'SEI_CONFIG_INCOMPLETA', jsonb_build_object('faltando', m->'faltando', 'sei_documento_id', sd.id));
    return 'AGUARDANDO';
  end if;
  v_chave := c.tenant_id || ':' || d.id || ':sei.documento_registrar:' || case when sd.tipo_sei = 'G' then 'G' else left(sd.hash_pdf_enviado, 16) end;
  if exists (select 1 from public.dfp_eventos_saida e where e.conector_id = c.id and e.chave_idempotencia = v_chave and e.status = 'DESCARTADO') then
    v_chave := v_chave || ':' || floor(extract(epoch from clock_timestamp()))::bigint::text;   -- novo pedido depois de um descarte
  end if;
  v_ev := app.integracao_enfileirar_conector(c.id, 'sei.documento_registrar', d.id, v_chave, m->'dados');
  if v_ev is null then
    select e.id into v_ev from public.dfp_eventos_saida e where e.conector_id = c.id and e.chave_idempotencia = v_chave and e.status <> 'DESCARTADO';
  end if;
  if v_ev is null then
    update public.dfp_sei_documentos set motivo_espera = 'não entrou na fila do conector (inativo, sem módulo ou não liberado)', conector_id = c.id where id = sd.id;
    return 'AGUARDANDO';
  end if;
  update public.dfp_sei_documentos set evento_saida_id = v_ev, abre_processo = (v_res->>'estado' = 'ABRIR'),
         processo_id = case when v_res->>'estado' = 'CONHECIDO' then (v_res->>'processo_id')::bigint end,
         motivo_espera = null, erro = null, conector_id = c.id
   where id = sd.id;
  n := app.integracao_pendencia_resolver(c.tenant_id, 'SEI_PROCESSO_A_INFORMAR', c.id, d.id, 'integracao', jsonb_build_object('enfileirado', v_ev));
  update public.dfp_integracao_pendencias p set status = 'RESOLVIDA', resolvida_em = now(), resolvida_por = 'integracao',
         resolucao = jsonb_build_object('automatica', true, 'enfileirado', v_ev), atualizado_em = now()
   where p.tenant_id = c.tenant_id and p.documento_id = d.id and p.conector_id = c.id and p.tipo = 'CONFIG_INVALIDA' and p.status = 'ABERTA'
     and p.codigo = 'SEI_CONFIG_INCOMPLETA';
  return 'ENFILEIRADO';
end $$;

-- prepara (idempotente) um documento para o SEI; no automático tenta enviar já
create or replace function app.sei_documento_registrar(p_c public.dfp_conectores, p_doc public.dfp_documentos, p_papel text, p_tipo_sei text,
  p_hash text, p_path text) returns integer
language plpgsql security definer set search_path = ''
as $$
declare v_id bigint;
begin
  insert into public.dfp_sei_documentos (tenant_id, conector_id, documento_id, papel, tipo_sei, modo, hash_pdf_enviado, arquivo_path, situacao,
                                         motivo_espera)
  values (p_doc.tenant_id, p_c.id, p_doc.id, p_papel, p_tipo_sei, case when p_c.modo = 'MANUAL' then 'MANUAL' else 'AUTOMATICO' end,
          lower(p_hash), p_path, 'PENDENTE', case when p_c.modo = 'MANUAL' then 'aguardando o protocolo manual no SEI' end)
  on conflict (documento_id, papel, tipo_sei, (coalesce(hash_pdf_enviado, ''))) do nothing
  returning id into v_id;
  if v_id is null then return 0; end if;
  if p_c.modo <> 'MANUAL' then perform app.sei_documento_despachar(v_id); end if;
  return 1;
end $$;

-- envia (ou mantém aguardando) um andamento/envio/conclusão: precisa do processo conhecido e do ato já no SEI ou a caminho
create or replace function app.sei_comando_despachar(p_id bigint) returns text
language plpgsql security definer set search_path = ''
as $$
declare cm public.dfp_sei_comandos; c public.dfp_conectores; p public.dfp_sei_processos; v_cfg jsonb; v_ev bigint; v_dados jsonb;
begin
  select * into cm from public.dfp_sei_comandos x where x.id = p_id for update;
  if cm.id is null or cm.situacao <> 'AGUARDANDO' then return coalesce(cm.situacao, 'INEXISTENTE'); end if;
  c := app.sei_conector(cm.tenant_id);
  if c.id is null or c.modo = 'MANUAL' or not app.sei_escrita_liberada(c) then return 'AGUARDANDO'; end if;
  p := app.sei_processo_do_documento(cm.documento_id);
  if p.id is null then return 'AGUARDANDO'; end if;
  -- o ato do documento vai antes (se está esperando sem evento, o comando espera também)
  if exists (select 1 from public.dfp_sei_documentos s where s.documento_id = cm.documento_id and s.papel = 'ATO'
              and s.situacao = 'PENDENTE' and s.evento_saida_id is null) then
    return 'AGUARDANDO';
  end if;
  v_cfg := app.sei_cfg(c);
  v_dados := cm.dados || jsonb_build_object('protocolo', p.protocolo_formatado, 'id_unidade', app.sei_cfg_id(v_cfg->'unidade_geradora'),
                                            'sigla_sistema', coalesce(v_cfg->>'sigla_sistema', 'DFP'));
  v_ev := app.integracao_enfileirar_conector(c.id, 'sei.' || cm.acao, cm.documento_id, cm.chave, v_dados);
  if v_ev is null then
    select e.id into v_ev from public.dfp_eventos_saida e where e.conector_id = c.id and e.chave_idempotencia = cm.chave;
  end if;
  if v_ev is null then return 'AGUARDANDO'; end if;
  update public.dfp_sei_comandos set situacao = 'ENFILEIRADO', evento_saida_id = v_ev, protocolo = p.protocolo_formatado, conector_id = c.id
   where id = cm.id;
  return 'ENFILEIRADO';
end $$;

-- registra (idempotente) um andamento/envio/conclusão do documento. Só quando o documento tem (ou terá) processo no SEI:
-- processo vinculado ou ato preparado. MANUAL: entra no checklist do protocolo à mão.
create or replace function app.sei_comando(p_c public.dfp_conectores, p_doc public.dfp_documentos, p_acao text, p_tipo text, p_ref text, p_dados jsonb)
returns integer language plpgsql security definer set search_path = ''
as $$
declare v_chave text; v_id bigint;
begin
  v_chave := p_doc.tenant_id || ':' || p_doc.id || ':' || case p_acao
               when 'andamento_lancar' then 'sei.andamento:' || p_tipo || ':' || coalesce(p_ref, 'v1')
               when 'processo_enviar' then 'sei.processo_enviar:' || coalesce(p_ref, '1')
               else 'sei.processo_concluir:' || coalesce(p_ref, 'v1') end;
  if exists (select 1 from public.dfp_sei_comandos x where x.tenant_id = p_doc.tenant_id and x.chave = v_chave) then return 0; end if;
  if (app.sei_processo_do_documento(p_doc.id)).id is null
     and not exists (select 1 from public.dfp_sei_documentos s where s.documento_id = p_doc.id and s.papel = 'ATO' and s.situacao not in ('DESCARTADO')) then
    return 0;   -- nada deste documento está (nem vai) ao SEI: não há onde lançar
  end if;
  insert into public.dfp_sei_comandos (tenant_id, conector_id, documento_id, acao, tipo, chave, dados, situacao)
  values (p_doc.tenant_id, p_c.id, p_doc.id, p_acao, p_tipo, v_chave,
          jsonb_build_object('schema', 'dfp.sei.' || p_acao || '/2', 'tipo', p_tipo) || coalesce(p_dados, '{}'::jsonb),
          case when p_c.modo = 'MANUAL' then 'MANUAL' else 'AGUARDANDO' end)
  on conflict (tenant_id, chave) do nothing
  returning id into v_id;
  if v_id is null then return 0; end if;
  if p_c.modo <> 'MANUAL' then perform app.sei_comando_despachar(v_id); end if;
  return 1;
end $$;

-- andamento de texto livre (tarefa 65, atributo DESCRICAO), sem dados pessoais
create or replace function app.sei_andamento(p_c public.dfp_conectores, p_doc public.dfp_documentos, p_tipo text, p_ref text, p_texto text)
returns integer language sql security definer set search_path = ''
as $$ select app.sei_comando(p_c, p_doc, 'andamento_lancar', p_tipo, p_ref,
       jsonb_build_object('id_tarefa', '65', 'texto', left(app.sei_mascarar(p_texto), 500),
                          'atributos', jsonb_build_array(jsonb_build_object('nome', 'DESCRICAO', 'valor', left(app.sei_mascarar(p_texto), 500))))) $$;

-- libera o que esperava (processo conhecido, conector liberado, configuração corrigida): documentos primeiro, depois comandos
create or replace function app.sei_liberar(p_tenant text, p_limite integer default 300) returns integer
language plpgsql security definer set search_path = ''
as $$
declare r record; n integer := 0; v text;
begin
  for r in select s.id from public.dfp_sei_documentos s
            where s.tenant_id = p_tenant and s.situacao = 'PENDENTE' and s.modo = 'AUTOMATICO'
              and s.evento_saida_id is null
            order by s.id limit greatest(1, least(p_limite, 1000)) loop
    v := app.sei_documento_despachar(r.id);
    if v = 'ENFILEIRADO' then n := n + 1; end if;
  end loop;
  for r in select x.id from public.dfp_sei_comandos x where x.tenant_id = p_tenant and x.situacao = 'AGUARDANDO'
            order by x.documento_id, x.id limit greatest(1, least(p_limite, 1000)) loop
    v := app.sei_comando_despachar(r.id);
    if v = 'ENFILEIRADO' then n := n + 1; end if;
  end loop;
  return n;
end $$;

-- estado desejado do documento no SEI (idempotente, pelas chaves): ato assinado, ciência (+ comprovante), contencioso,
-- cobrança, cancelamento e conclusão do processo criado pelo DFP. Chamado pelos gatilhos e pela rotina (catch-up).
create or replace function app.sei_sincronizar(p_documento_id text) returns integer
language plpgsql security definer set search_path = ''
as $$
declare d public.dfp_documentos; c public.dfp_conectores; v_cfg jsonb; v_desde timestamptz; n integer := 0; r record; v_cc public.dfp_ciencia_comprovantes;
        v_cob jsonb; v_sit text; v_txt text; v_un jsonb; v_inst text; p public.dfp_sei_processos; v_valida boolean; v_enc boolean := false;
begin
  select * into d from public.dfp_documentos x where x.id = p_documento_id;
  if d.id is null then return 0; end if;
  c := app.sei_conector(d.tenant_id);
  if c.id is null then return 0; end if;
  if c.modo in ('PULL', 'DIRETO') and not app.sei_escrita_liberada(c) then return 0; end if;   -- E3/S1: nada de escrita antes da liberação
  v_cfg := app.sei_cfg(c);
  v_desde := app.sei_enviar_desde(c);
  -- (a) o ato assinado com ICP/gov.br (externo_assinado_dfp; também na estratégia G se o fiscal assinou fora do SEI)
  v_valida := d.assinatura_status = 'VALIDA' or (d.assinatura_status = 'VALIDA_SEM_CADEIA' and app.demonstracao(d.tenant_id));
  if v_valida and d.assinatura_meio in ('GOVBR', 'ICP') and coalesce(d.pdf_assinado_path, '') <> '' and coalesce(d.hash_pdf_assinado_sha256, '') <> ''
     and d.status_doc in ('ASSINADO', 'ENVIADO', 'EMITIDO') and coalesce(d.assinatura_data, d.emitido_em, d.created_at) >= v_desde then
    n := n + app.sei_documento_registrar(c, d, 'ATO', 'R', d.hash_pdf_assinado_sha256, d.pdf_assinado_path);
  end if;
  -- (b) ciência registrada: andamento + comprovante (série própria)
  if d.ciencia_registro_id is not null and d.entrega_situacao = 'CIENTE' and coalesce((v_cfg->'andamentos'->>'ciencia')::boolean, true)
     and coalesce(d.ciencia_ocorrida_em, d.ciencia_em::timestamptz, now()) >= v_desde - interval '1 day' then
    v_txt := 'DFP Campo: ciência do autuado em ' || to_char(d.ciencia_em, 'DD/MM/YYYY') || ' (' || app.sei_meio_rotulo(d.ciencia_meio) || ')'
             || coalesce('. Prazo até ' || to_char(d.prazo_vencimento, 'DD/MM/YYYY'), '') || ' — ' || app.sei_tipo_rotulo(d.tipo) || ' ' || d.numero_doc || '.';
    n := n + app.sei_andamento(c, d, 'CIENCIA', d.ciencia_registro_id::text, v_txt);
    if coalesce((v_cfg->>'enviar_comprovante_ciencia')::boolean, true) then
      select * into v_cc from public.dfp_ciencia_comprovantes k where k.documento_id = d.id and k.ciencia_id = d.ciencia_registro_id;
      if v_cc.ciencia_id is not null
         and exists (select 1 from public.dfp_sei_documentos s where s.documento_id = d.id and s.papel = 'ATO' and s.situacao <> 'DESCARTADO') then
        n := n + app.sei_documento_registrar(c, d, 'COMPROVANTE_CIENCIA', 'R', v_cc.sha256, v_cc.path);
      end if;
    end if;
  end if;
  -- (c) contencioso (auto): protocolo → andamento + envio à unidade julgadora; decisão; ciência da decisão (coluna da B)
  if d.tipo = 'AUTO DE INFRAÇÃO' and coalesce((v_cfg->'andamentos'->>'contencioso')::boolean, true) then
    for r in select k.*, to_jsonb(k) as j from public.dfp_contencioso k where k.documento_id = d.id and k.criado_em >= v_desde - interval '1 day'
              order by k.instancia, k.criado_em loop
      v_txt := 'DFP Campo: ' || case r.tipo when 'RECURSO' then 'recurso' else 'defesa' end || ' (' || r.instancia || 'ª instância) protocolada em '
               || to_char(r.protocolado_em, 'DD/MM/YYYY') || coalesce(' sob o nº ' || left(btrim(r.protocolo), 60), '') || ' — ' || d.numero_doc || '.';
      n := n + app.sei_andamento(c, d, 'CONTENCIOSO_PROTOCOLO', r.id::text, v_txt);
      v_inst := case r.instancia when 1 then 'julgamento_1a' else 'recurso_2a' end;
      v_un := v_cfg->'unidades_destino'->v_inst;
      if app.sei_cfg_id(v_un) is not null then
        n := n + app.sei_comando(c, d, 'processo_enviar', 'ENVIO_' || upper(v_inst), r.instancia::text,
               jsonb_build_object('instancia', r.instancia, 'unidades_destino', jsonb_build_array(app.sei_cfg_id(v_un)),
                 'unidade_destino_rotulo', app.sei_cfg_rotulo(v_un), 'sin_manter_aberto_unidade', 'S', 'sin_remover_anotacao', 'N',
                 'sin_enviar_email_notificacao', 'S', 'sin_reabrir', 'S'));
      end if;
      if r.status <> 'EM_ANALISE' then
        v_txt := 'DFP Campo: decisão de ' || r.instancia || 'ª instância (' || case r.status when 'PROCEDENTE' then 'procedente'
                   when 'IMPROCEDENTE' then 'improcedente' when 'PARCIAL' then 'parcialmente procedente' else lower(r.status) end
                 || ') registrada em ' || to_char(coalesce(r.decidido_em, now()) at time zone app.fuso(d.tenant_id), 'DD/MM/YYYY')
                 || coalesce(' — documento SEI ' || left(nullif(btrim(r.j->>'documento_sei_decisao'), ''), 40), '') || '.';
        n := n + app.sei_andamento(c, d, 'CONTENCIOSO_DECISAO', r.id::text, v_txt);
      end if;
      if coalesce(r.j->>'ciencia_decisao_em', '') <> '' then
        v_txt := 'DFP Campo: ciência da decisão de ' || r.instancia || 'ª instância em ' || to_char((r.j->>'ciencia_decisao_em')::date, 'DD/MM/YYYY')
                 || coalesce('. Prazo de recurso até ' || to_char((r.j->>'prazo_recurso_vencimento')::date, 'DD/MM/YYYY'), '') || '.';
        n := n + app.sei_andamento(c, d, 'CONTENCIOSO_CIENCIA', r.id::text, v_txt);
      end if;
      if r.status = 'PROCEDENTE' then v_enc := true; end if;
    end loop;
  end if;
  -- (d) cobrança (andamentos da situação; colunas da B lidas por to_jsonb)
  select to_jsonb(k) into v_cob from public.dfp_auto_cobranca k where k.documento_id = d.id;
  v_sit := v_cob->>'situacao';
  if v_sit is not null and v_sit <> 'AGUARDANDO' and coalesce((v_cob->>'atualizado_em')::timestamptz, now()) >= v_desde - interval '1 day'
     and coalesce(v_cfg->'andamentos'->'cobranca', '[]'::jsonb) ? v_sit then
    v_txt := 'DFP Campo: ' || case v_sit
      when 'LANCADO' then 'lançado no tributário' || coalesce(' (débito nº ' || (v_cob->>'numpre') || ')', '')
                          || coalesce(', vencimento ' || to_char((v_cob->>'vencimento')::date, 'DD/MM/YYYY'), '')
      when 'DIVIDA_ATIVA' then 'inscrito em dívida ativa' || coalesce(' — CDA nº ' || left(nullif(btrim(v_cob->>'numero_cda'), ''), 60), '')
      when 'EXECUCAO_FISCAL' then 'ajuizada execução fiscal' || coalesce(' — processo ' || left(nullif(btrim(v_cob->'execucao'->>'processo_foro'), ''), 60), '')
      when 'PARCELADO' then 'débito parcelado'
      when 'PAGO' then 'pago' || coalesce(' em ' || to_char((v_cob->'pagamento'->>'data')::date, 'DD/MM/YYYY'), '')
      when 'EXTINTO' then 'crédito extinto' || coalesce(' (' || lower(replace(v_cob->>'extinto_motivo', '_', ' ')) || ')', '')
      when 'COBRANCA_ADMINISTRATIVA' then 'em cobrança administrativa'
      when 'PROTESTADO' then 'título protestado'
      when 'SUSPENSO_JUDICIAL' then 'exigibilidade suspensa por decisão judicial'
      else lower(v_sit) end || ' — ' || d.numero_doc || '.';
    n := n + app.sei_andamento(c, d, 'COBRANCA_' || v_sit, 'v' || coalesce(nullif(v_cob->>'versao_constituicao', ''), '1'), v_txt);
    if v_sit in ('PAGO', 'EXTINTO') then v_enc := true; end if;
  end if;
  -- (e) cancelamento/retificação do ato que já está (ou vai) ao SEI
  if d.status_doc in ('CANCELADO', 'RETIFICADO') and coalesce((v_cfg->'andamentos'->>'cancelamento')::boolean, true) then
    v_txt := 'DFP Campo: ' || app.sei_tipo_rotulo(d.tipo) || ' ' || d.numero_doc || case d.status_doc when 'CANCELADO' then ' cancelado'
               else ' retificado (substituído por ato retificador)' end
             || coalesce(' em ' || to_char(d.cancelado_em at time zone app.fuso(d.tenant_id), 'DD/MM/YYYY'), '') || ' (motivo registrado no DFP).';
    n := n + app.sei_andamento(c, d, case d.status_doc when 'CANCELADO' then 'CANCELAMENTO' else 'RETIFICACAO' end, 'v1', v_txt);
    if d.status_doc = 'CANCELADO' then v_enc := true; end if;
  end if;
  -- (f) conclusão (na unidade do DFP): só do processo exclusivo deste documento (criado por ele ou informado para ele);
  --     processo compartilhado com outros atos ou vindo da demanda fica aberto
  if v_enc and coalesce((v_cfg->>'concluir_ao_encerrar')::boolean, true) then
    p := app.sei_processo_do_documento(d.id);
    if p.id is not null and p.origem in ('CRIADO_PELO_DFP', 'INFORMADO_MANUAL') and p.documento_id = d.id and p.concluido_em is null
       and not exists (select 1 from public.dfp_sei_processo_documentos l where l.processo_id = p.id and l.documento_id <> d.id) then
      n := n + app.sei_comando(c, d, 'processo_concluir', 'CONCLUSAO', 'v1', '{}'::jsonb);
    end if;
  end if;
  return n;
end $$;

-- versão segura para os gatilhos: uma falha no lado SEI nunca desfaz o ato no DFP (vira pendência para o admin)
create or replace function app.sei_sincronizar_seguro(p_documento_id text) returns integer
language plpgsql security definer set search_path = ''
as $$
declare n integer := 0; v_t text; c public.dfp_conectores;
begin
  begin
    n := app.sei_sincronizar(p_documento_id);
  exception when others then
    begin
      select d.tenant_id into v_t from public.dfp_documentos d where d.id = p_documento_id;
      c := app.sei_conector(v_t);
      if c.id is not null then
        -- texto para a chefia/admin; o erro cru e o SQLSTATE ficam no detalhe (suporte)
        perform app.integracao_pendencia_abrir(v_t, 'CONFIG_INVALIDA',
          'Não foi possível preparar o envio ' || coalesce('do ' || (select d.numero_doc from public.dfp_documentos d where d.id = p_documento_id), 'do documento')
            || ' ao SEI: ' || coalesce(app.integracao_texto_usuario(sqlerrm), 'erro interno do DFP — o suporte vê o detalhe técnico desta pendência'),
          c.id, p_documento_id, null, 'SEI_SINCRONIZACAO', jsonb_build_object('sqlstate', sqlstate, 'tecnico', left(sqlerrm, 500)));
      end if;
    exception when others then
      raise warning 'DFP SEI: falha ao sincronizar % (%)', p_documento_id, sqlerrm;
    end;
  end;
  return n;
end $$;

-- fachada para a migração B e outros chamadores (síntese §5.4): 'sincronizar' | 'documento_registrar' (ato/comprovante pelo
-- estado do documento) | 'andamento' {tipo, texto, ref} | 'processo_enviar' {instancia, unidade} | 'processo_concluir'.
-- Cobrança: {tipo: "COBRANCA"} só sincroniza (o andamento sai da situação gravada em dfp_auto_cobranca: mesma chave, sem duplicar).
-- Devolve quantos itens novos foram registrados (enfileirados, aguardando o processo ou no checklist manual).
create or replace function app.sei_enfileirar(p_doc public.dfp_documentos, p_acao text, p_extra jsonb default '{}'::jsonb) returns integer
language plpgsql security definer set search_path = ''
as $$
declare c public.dfp_conectores; v_ext jsonb := case when jsonb_typeof(p_extra) = 'object' then p_extra else '{}'::jsonb end;
        v_acao text := lower(btrim(coalesce(p_acao, ''))); v_tipo text;
begin
  if p_doc.id is null then return 0; end if;
  c := app.sei_conector(p_doc.tenant_id);
  if c.id is null then return 0; end if;
  if v_acao in ('sincronizar', 'documento_registrar') or upper(coalesce(v_ext->>'tipo', '')) like 'COBRANCA%' or v_ext ? 'situacao_cobranca' then
    return app.sei_sincronizar(p_doc.id);
  end if;
  if c.modo in ('PULL', 'DIRETO') and not app.sei_escrita_liberada(c) then return 0; end if;
  if v_acao = 'andamento' or v_acao = 'andamento_lancar' then
    v_tipo := upper(regexp_replace(coalesce(nullif(v_ext->>'tipo', ''), 'ANDAMENTO'), '[^A-Za-z0-9_]', '_', 'g'));
    -- ciência, contencioso, decisão, cobrança, cancelamento e conclusão já saem do estado gravado (gatilhos desta migração):
    -- o pedido vira sincronização, com a mesma chave — nunca um segundo andamento do mesmo fato
    if v_tipo ~ '^(CIENCIA|CONTENCIOSO|DECISAO|DEFESA|RECURSO|PROTOCOLO|COBRANCA|LANCAD|LANCAMENTO|DIVIDA|CDA|PAGO|PAGAMENTO|EXTIN|PARCEL|EXECUCAO|PROTEST|SUSPENS|CANCEL|RETIFIC|CONCLUS)' then
      return app.sei_sincronizar(p_doc.id);
    end if;
    if v_tipo !~ '^[A-Z][A-Z0-9_]{2,60}$' then raise exception 'DFP: tipo de andamento inválido' using errcode = '22023'; end if;
    if length(btrim(coalesce(v_ext->>'texto', ''))) < 5 then raise exception 'DFP: texto do andamento obrigatório' using errcode = '22023'; end if;
    return app.sei_andamento(c, p_doc, v_tipo, coalesce(nullif(v_ext->>'ref', ''), 'v1'), 'DFP Campo: ' || btrim(v_ext->>'texto'));
  elsif v_acao = 'processo_enviar' then
    if app.sei_cfg_id(v_ext->'unidade_destino') is null then raise exception 'DFP: unidade de destino obrigatória' using errcode = '22023'; end if;
    return app.sei_comando(c, p_doc, 'processo_enviar', 'ENVIO', coalesce(nullif(v_ext->>'instancia', ''), '1'),
      jsonb_build_object('unidades_destino', jsonb_build_array(app.sei_cfg_id(v_ext->'unidade_destino')), 'sin_manter_aberto_unidade', 'S',
                         'sin_remover_anotacao', 'N', 'sin_enviar_email_notificacao', 'S', 'sin_reabrir', 'S'));
  elsif v_acao = 'processo_concluir' then
    return app.sei_comando(c, p_doc, 'processo_concluir', 'CONCLUSAO', 'v1', '{}'::jsonb);
  end if;
  raise exception 'DFP: ação do SEI inválida (%)', p_acao using errcode = '22023';
end $$;

-- ---------------------------------------------------------------------------------------------- 9. gatilhos
create or replace function app.documentos_sei() returns trigger
language plpgsql security definer set search_path = ''
as $$ begin
  if exists (select 1 from public.dfp_conectores c where c.tenant_id = new.tenant_id and c.sistema = 'SEI' and c.ativo and c.modo in ('PULL', 'DIRETO', 'MANUAL')) then
    perform app.sei_sincronizar_seguro(new.id);
  end if;
  return null;
end $$;
drop trigger if exists dfp_documentos_sei on public.dfp_documentos;
create trigger dfp_documentos_sei after update of status_doc, assinatura_status, assinatura_meio, ciencia_em, ciencia_registro_id, entrega_situacao
  on public.dfp_documentos for each row
  when (old.status_doc is distinct from new.status_doc or old.assinatura_status is distinct from new.assinatura_status
        or old.assinatura_meio is distinct from new.assinatura_meio or old.ciencia_em is distinct from new.ciencia_em
        or old.ciencia_registro_id is distinct from new.ciencia_registro_id or old.entrega_situacao is distinct from new.entrega_situacao)
  execute function app.documentos_sei();

-- contencioso, cobrança e comprovante de ciência: mesmo caminho (estado desejado do documento)
create or replace function app.sei_gatilho_documento() returns trigger
language plpgsql security definer set search_path = ''
as $$ begin
  if tg_op = 'UPDATE' then
    if tg_table_name = 'dfp_auto_cobranca' and to_jsonb(old)->>'situacao' is not distinct from to_jsonb(new)->>'situacao' then return null; end if;
    if tg_table_name = 'dfp_contencioso' and (to_jsonb(old) - 'ultima_movimentacao' - 'decisao' - 'suspende_exigibilidade')
                                              = (to_jsonb(new) - 'ultima_movimentacao' - 'decisao' - 'suspende_exigibilidade') then return null; end if;
  end if;
  if exists (select 1 from public.dfp_conectores c where c.tenant_id = new.tenant_id and c.sistema = 'SEI' and c.ativo and c.modo in ('PULL', 'DIRETO', 'MANUAL')) then
    perform app.sei_sincronizar_seguro(new.documento_id);
  end if;
  return null;
end $$;
drop trigger if exists dfp_contencioso_sei on public.dfp_contencioso;
create trigger dfp_contencioso_sei after insert or update on public.dfp_contencioso for each row execute function app.sei_gatilho_documento();
drop trigger if exists dfp_auto_cobranca_sei on public.dfp_auto_cobranca;
create trigger dfp_auto_cobranca_sei after insert or update of situacao on public.dfp_auto_cobranca for each row execute function app.sei_gatilho_documento();
drop trigger if exists dfp_ciencia_comprovantes_sei on public.dfp_ciencia_comprovantes;
create trigger dfp_ciencia_comprovantes_sei after insert on public.dfp_ciencia_comprovantes for each row execute function app.sei_gatilho_documento();

-- isolamento na instância regional (D1): dois municípios ativos na mesma instância não usam o mesmo órgão nem o mesmo serviço
create or replace function app.conectores_sei_isolamento() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_url text; o record;
begin
  if new.sistema <> 'SEI' or not new.ativo then return new; end if;
  v_url := lower(regexp_replace(coalesce(nullif(new.config->>'url_ws', ''), new.config->>'url_wsdl', ''), '([?#].*$|/+$)', ''));
  if v_url = '' then return new; end if;
  for o in select c.id, c.tenant_id, c.config from public.dfp_conectores c
            where c.sistema = 'SEI' and c.ativo and c.tenant_id <> new.tenant_id and c.id <> new.id
              and lower(regexp_replace(coalesce(nullif(c.config->>'url_ws', ''), c.config->>'url_wsdl', ''), '([?#].*$|/+$)', '')) = v_url loop
    if coalesce(upper(new.config->'orgao'->>'sigla'), '') <> '' and upper(new.config->'orgao'->>'sigla') = upper(coalesce(o.config->'orgao'->>'sigla', '')) then
      raise exception 'DFP: a sigla do órgão % já é de outro município nesta instância do SEI (cada município é um órgão)', upper(new.config->'orgao'->>'sigla')
        using errcode = '22023';
    end if;
    if coalesce(new.config->>'servico', '') <> '' and lower(new.config->>'servico') = lower(coalesce(o.config->>'servico', '')) then
      raise exception 'DFP: o serviço SEI "%" já é usado por outro município nesta instância: cada município tem o seu serviço e a sua chave', new.config->>'servico'
        using errcode = '22023';
    end if;
  end loop;
  return new;
end $$;
drop trigger if exists dfp_conectores_sei_isolamento on public.dfp_conectores;
create trigger dfp_conectores_sei_isolamento before insert or update of config, ativo, sistema on public.dfp_conectores
  for each row execute function app.conectores_sei_isolamento();

-- a chave de acesso (IdentificacaoServico) do SEI é de um município só
create or replace function app.conectores_segredos_sei_chave() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_nova text; v_t text; o record;
begin
  if new.sei_chave_acesso is null and new.sei_chave_vault_id is null then return new; end if;
  select c.tenant_id into v_t from public.dfp_conectores c where c.id = new.conector_id;
  if new.sei_chave_vault_id is not null and app.vault_disponivel() then
    execute 'select decrypted_secret from vault.decrypted_secrets where id = $1' into v_nova using new.sei_chave_vault_id;
  else
    v_nova := new.sei_chave_acesso;
  end if;
  if coalesce(v_nova, '') = '' then return new; end if;
  for o in select k.conector_id from public.dfp_conectores_segredos k join public.dfp_conectores c on c.id = k.conector_id
            where c.sistema = 'SEI' and c.tenant_id <> v_t and k.conector_id <> new.conector_id
              and (k.sei_chave_acesso is not null or k.sei_chave_vault_id is not null) loop
    if app.sei_chave(o.conector_id) = v_nova then
      raise exception 'DFP: esta chave de acesso do SEI já é usada por outro município: cada município tem o seu serviço e a sua chave' using errcode = '22023';
    end if;
  end loop;
  return new;
end $$;
drop trigger if exists dfp_conectores_segredos_sei_chave on public.dfp_conectores_segredos;
create trigger dfp_conectores_segredos_sei_chave before insert or update of sei_chave_acesso, sei_chave_vault_id on public.dfp_conectores_segredos
  for each row execute function app.conectores_segredos_sei_chave();

-- ---------------------------------------------------------------------------------------------- 10. retornos do SEI (§2.11)
-- data/hora do SEI (dd/mm/aaaa hh:mm[:ss], no fuso do município) ou ISO 8601
create or replace function app.sei_dt(p text, p_tenant text) returns timestamptz
language plpgsql stable security definer set search_path = ''
as $$
declare v text := btrim(coalesce(p, ''));
begin
  if v ~ '^\d{2}/\d{2}/\d{4} \d{2}:\d{2}(:\d{2})?$' then
    if length(v) = 16 then v := v || ':00'; end if;
    return (to_timestamp(v, 'DD/MM/YYYY HH24:MI:SS')::timestamp) at time zone app.fuso(p_tenant);
  elsif v ~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}' then
    return v::timestamptz;
  end if;
  return null;
exception when others then return null;
end $$;

-- verificação/consulta de processo (leitura): sem entidade na fila (não fica atrás de escrita incerta do documento) e sem
-- empilhar enquanto o executor estiver parado (uma pendente por documento e motivo). Devolve o id do evento ou null.
create or replace function app.sei_verificar(p_c public.dfp_conectores, p_documento_id text, p_protocolo text, p_motivo text,
  p_extra jsonb default '{}'::jsonb, p_ref text default null) returns bigint
language plpgsql security definer set search_path = ''
as $$
declare v_cfg jsonb := app.sei_cfg(p_c);
begin
  if not app.sei_leitura_liberada(p_c) or coalesce(btrim(p_protocolo), '') = '' then return null; end if;
  if exists (select 1 from public.dfp_eventos_saida e where e.conector_id = p_c.id and e.evento_tipo = 'sei.processo_verificar'
              and e.status in ('PENDENTE', 'RESERVADO', 'ENTREGUE') and e.payload->>'motivo' = p_motivo
              and coalesce(e.payload->>'documento_id', '') = coalesce(p_documento_id, '') and e.payload->>'protocolo' = p_protocolo) then
    return null;
  end if;
  return app.integracao_enfileirar_conector(p_c.id, 'sei.processo_verificar', null,
    p_c.tenant_id || ':' || coalesce(p_documento_id, '') || ':sei.processo_verificar:' || p_protocolo || coalesce(':' || p_ref, ''),
    jsonb_build_object('schema', 'dfp.sei.processo_verificar/2', 'motivo', p_motivo, 'protocolo', p_protocolo, 'documento_id', p_documento_id,
      'id_unidade', app.sei_cfg_id(v_cfg->'unidade_geradora'), 'sigla_sistema', coalesce(v_cfg->>'sigla_sistema', 'DFP'),
      'retornar', jsonb_build_object('ultimo_andamento', 'S', 'unidades_abertas', 'S'))
    || coalesce(p_extra, '{}'::jsonb));
end $$;

-- assinatura do SEI (§7.10, L-05): só documento GERADO no SEI pelo DFP (Tipo G); AUTENTICACAO não confere autoria; a sigla
-- do fiscal emitente tem de estar entre as assinaturas; data/hora no fuso do município; decreto do nível mínimo vigente.
-- {resultado: APLICADO | PENDENCIA | REJEITADO, motivo}
create or replace function app.sei_assinatura_aplicar(p_c public.dfp_conectores, p_documento_id text, p jsonb, p_por text default 'integracao')
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare d public.dfp_documentos; sd public.dfp_sei_documentos; f public.dfp_servidores; v_acao text; v_idd text; v_df text; v_ass jsonb; v_m jsonb;
        v_dt timestamptz; v_proc text;
begin
  select * into d from public.dfp_documentos x where x.id = p_documento_id and x.tenant_id = p_c.tenant_id;
  if d.id is null then return jsonb_build_object('resultado', 'REJEITADO', 'motivo', 'documento não pertence ao município do conector'); end if;
  v_idd := nullif(btrim(p->>'id_documento'), ''); v_df := nullif(btrim(p->>'documento_formatado'), '');
  v_proc := nullif(btrim(coalesce(p->>'processo', p->>'protocolo', p->>'protocolo_processo', '')), '');
  if p_c.modo = 'PUSH' then
    -- transição (middleware legado da 2.13 convertido pela sei-retorno): o corpo antigo só tem o protocolo do documento
    v_idd := coalesce(v_idd, v_df); v_proc := coalesce(v_proc, nullif(btrim(d.payload->>'processo'), ''), 'nao-informado');
  end if;
  if v_idd is null or v_df is null or v_proc is null then
    return jsonb_build_object('resultado', 'REJEITADO', 'motivo', 'id_documento, documento_formatado e processo são obrigatórios no retorno de assinatura (L-05)');
  end if;
  v_acao := upper(coalesce(p->>'acao', ''));
  if v_acao not in ('ASSINATURA', 'AUTENTICACAO') then
    return jsonb_build_object('resultado', 'REJEITADO', 'motivo', 'acao deve ser ASSINATURA ou AUTENTICACAO');
  end if;
  if jsonb_typeof(p->'assinaturas') <> 'array' or jsonb_array_length(p->'assinaturas') = 0 then
    return jsonb_build_object('resultado', 'REJEITADO', 'motivo', 'retorno sem assinaturas');
  end if;
  select * into sd from public.dfp_sei_documentos x
   where x.documento_id = d.id and x.tipo_sei = 'G' and x.situacao not in ('DESCARTADO', 'ERRO')
     and (x.id_documento = v_idd or x.documento_formatado = v_df or (x.id_documento is null and x.documento_formatado is null))
   order by (x.id_documento = v_idd) desc nulls last, x.id desc limit 1 for update;
  if sd.id is null and p_c.modo = 'PUSH' and d.sei_solicitado_em is not null and d.assinatura_meio is null then
    -- pedido feito pelo fluxo legado (documento.assinatura_sei_solicitada): registra o documento do SEI agora; as regras da L-05
    -- (sigla do fiscal, AUTENTICACAO sem autoria, decreto) valem do mesmo jeito
    insert into public.dfp_sei_documentos as x (tenant_id, conector_id, documento_id, papel, tipo_sei, modo, situacao, id_documento, documento_formatado,
                                                incluido_em, motivo_espera)
    values (d.tenant_id, p_c.id, d.id, 'ATO', 'G', 'AUTOMATICO', 'INCLUIDO', left(v_idd, 40), left(v_df, 40), now(), 'pedido pelo middleware legado (transição)')
    on conflict (documento_id, papel, tipo_sei, (coalesce(hash_pdf_enviado, ''))) do update
      set situacao = 'INCLUIDO', id_documento = excluded.id_documento, documento_formatado = excluded.documento_formatado
    returning * into sd;
  end if;
  if sd.id is null then
    return jsonb_build_object('resultado', 'REJEITADO',
      'motivo', 'o DFP não gerou este documento no SEI para assinatura: documento externo (PDF assinado no DFP) não é assinado no SEI');
  end if;
  select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('nome', left(a->>'nome', 160), 'cargo', left(coalesce(a->>'cargo', a->>'cargo_funcao'), 120),
           'data_hora', left(a->>'data_hora', 30), 'sigla', left(a->>'sigla', 60), 'id_usuario', left(a->>'id_usuario', 20)))), '[]'::jsonb)
    into v_ass from jsonb_array_elements(p->'assinaturas') a where jsonb_typeof(a) = 'object';
  update public.dfp_sei_documentos set id_documento = coalesce(id_documento, left(v_idd, 40)), documento_formatado = coalesce(documento_formatado, left(v_df, 40)),
         assinaturas = v_ass, codigo_verificador = coalesce(left(nullif(p->>'codigo_verificador', ''), 60), codigo_verificador),
         crc = coalesce(left(nullif(p->>'crc', ''), 60), crc)
   where id = sd.id;
  if v_acao = 'AUTENTICACAO' then
    update public.dfp_sei_documentos set situacao = 'AUTENTICADO' where id = sd.id and situacao not in ('ASSINADO');
    return jsonb_build_object('resultado', 'APLICADO', 'autoria', false, 'motivo', 'autenticação registrada: não confere autoria ao documento');
  end if;
  select * into f from public.dfp_servidores s where s.id = d.fiscal_id and s.tenant_id = d.tenant_id;
  select a into v_m from jsonb_array_elements(v_ass) a
   where f.sei_sigla is not null and lower(a->>'sigla') = lower(f.sei_sigla) and (f.sei_id_usuario is null or a->>'id_usuario' = f.sei_id_usuario)
   limit 1;
  if v_m is null then
    perform app.integracao_pendencia_abrir(d.tenant_id, 'SEI_ASSINATURA_DIVERGENTE',
      'Documento ' || d.numero_doc || ' assinado no SEI sem a sigla do fiscal emitente' || case when f.sei_sigla is null then ' (fiscal sem sigla SEI cadastrada)' else '' end,
      p_c.id, d.id, null, 'SEI_ASSINATURA_DIVERGENTE', jsonb_build_object('assinaturas', v_ass, 'documento_formatado', v_df));
    return jsonb_build_object('resultado', 'PENDENCIA', 'motivo', 'assinatura sem a sigla do fiscal emitente (L-05)');
  end if;
  v_dt := app.sei_dt(v_m->>'data_hora', d.tenant_id);
  if v_dt is null or v_dt > now() + interval '10 minutes' then
    return jsonb_build_object('resultado', 'REJEITADO', 'motivo', 'data/hora da assinatura inválida (dd/mm/aaaa hh:mm:ss)');
  end if;
  if not app.ato_nivel_ok(d.tenant_id) and not app.em_transicao(d.tenant_id) then
    return jsonb_build_object('resultado', 'REJEITADO',
      'motivo', 'assinatura pelo SEI sem o decreto do nível mínimo (Lei 14.063/2020, art. 5º) — assine com ICP-Brasil');
  end if;
  update public.dfp_sei_documentos set situacao = 'ASSINADO', assinado_em = v_dt where id = sd.id;
  update public.dfp_integracao_vinculos set situacao_externa = 'ASSINADO', sincronizado_em = now()
   where documento_id = d.id and sistema = 'SEI' and versao = 1;
  perform app.integracao_pendencia_resolver(d.tenant_id, 'SEI_ASSINATURA_DIVERGENTE', p_c.id, d.id, p_por, jsonb_build_object('documento_formatado', v_df));
  perform app.integracao_pendencia_resolver(d.tenant_id, 'SEI_BLOCO_SEM_ASSINATURA', p_c.id, d.id, p_por, jsonb_build_object('documento_formatado', v_df));
  if d.assinatura_meio is not null then
    return jsonb_build_object('resultado', 'APLICADO', 'ja_assinado', true, 'assinatura_meio', d.assinatura_meio);
  end if;
  update public.dfp_documentos set assinatura_meio = 'SEI', assinatura_status = 'VALIDA', assinatura_assinante = left(coalesce(v_m->>'nome', f.nome), 160),
         assinatura_data = v_dt, assinatura_verificada_em = now(), sei_protocolo = left(v_df, 80),
         status_doc = case when status_doc = 'EMITIDO' then 'ASSINADO' else status_doc end,
         entrega_situacao = case when entrega_situacao = 'AGUARDANDO_ASSINATURA' then 'PRONTO_PARA_ENTREGA' else entrega_situacao end
   where id = d.id;
  perform app.auditar('ASSINATURA_SEI_REGISTRADA', 'documento', d.id, jsonb_build_object('documento_formatado', v_df, 'processo', v_proc,
    'sigla', v_m->>'sigla', 'assinado_em', v_dt, 'por', p_por, 'conector', p_c.id), d.tenant_id);
  return jsonb_build_object('resultado', 'APLICADO', 'assinatura_meio', 'SEI');
end $$;

-- resultado de consulta (importação 1 clique) minimizado: sem CPF, sem interessado pessoa física, textos com CPF mascarado
create or replace function app.sei_minimizar_consulta(p jsonb) returns jsonb
language plpgsql immutable set search_path = ''
as $$
declare v_int jsonb := '[]'::jsonb; v_omit integer := 0; i jsonb; v_cnpj text; v_tp jsonb;
begin
  for i in select x from jsonb_array_elements(case when jsonb_typeof(p->'interessados') = 'array' then p->'interessados' else '[]'::jsonb end) x limit 50 loop
    v_cnpj := regexp_replace(coalesce(i->>'cnpj', i->>'Cnpj', ''), '[^0-9A-Za-z]', '', 'g');
    if length(v_cnpj) = 14 and coalesce(i->>'cpf', i->>'Cpf', '') = '' then
      v_int := v_int || jsonb_build_array(jsonb_build_object('nome', left(coalesce(i->>'nome', i->>'Nome', ''), 150), 'cnpj', upper(v_cnpj)));
    else
      v_omit := v_omit + 1;   -- pessoa física (ou sem CNPJ): não entra na demanda (LGPD; o importador nunca usa o cidadão como razão social)
    end if;
  end loop;
  v_tp := coalesce(p->'tipo_procedimento', p->'TipoProcedimento');
  return jsonb_strip_nulls(jsonb_build_object(
    'protocolo', app.sei_normalizar(coalesce(p->>'protocolo_formatado', p->>'ProcedimentoFormatado', p->>'protocolo')), 'existe', true,
    'especificacao', left(app.sei_mascarar(coalesce(p->>'especificacao', p->>'Especificacao')), 250),
    'tipo_procedimento', case jsonb_typeof(v_tp) when 'object' then jsonb_strip_nulls(jsonb_build_object('id', left(coalesce(v_tp->>'id', v_tp->>'IdTipoProcedimento'), 20),
                              'nome', left(coalesce(v_tp->>'nome', v_tp->>'Nome'), 200)))
                         when 'string' then jsonb_build_object('nome', left(v_tp #>> '{}', 200)) end,
    'assuntos', (select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('codigo', left(coalesce(a->>'codigo', a->>'CodigoEstruturado'), 40),
                    'descricao', left(app.sei_mascarar(coalesce(a->>'descricao', a->>'Descricao')), 200))))
                   from (select y as a from jsonb_array_elements(case when jsonb_typeof(p->'assuntos') = 'array' then p->'assuntos' else '[]'::jsonb end) y limit 20) z),
    'interessados', v_int, 'interessados_omitidos', v_omit,
    'observacoes', (select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('descricao', left(app.sei_mascarar(coalesce(o->>'descricao', o->>'Descricao')), 500),
                       'unidade', left(coalesce(o->'unidade'->>'sigla', o->>'unidade', o->'Unidade'->>'Sigla'), 60))))
                      from (select y as o from jsonb_array_elements(case when jsonb_typeof(p->'observacoes') = 'array' then p->'observacoes' else '[]'::jsonb end) y limit 10) z),
    'unidades_abertas', (select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('sigla', left(coalesce(u->>'sigla', u->'unidade'->>'sigla', u->'Unidade'->>'Sigla'), 60),
                       'descricao', left(coalesce(u->>'descricao', u->'unidade'->>'descricao', u->'Unidade'->>'Descricao'), 200))))
                      from (select y as u from jsonb_array_elements(case when jsonb_typeof(p->'unidades_abertas') = 'array' then p->'unidades_abertas' else '[]'::jsonb end) y limit 20) z),
    'link_acesso', case when coalesce(p->>'link_acesso', '') ~ '^https://' then left(p->>'link_acesso', 1000) end,
    'data_autuacao', left(p->>'data_autuacao', 20),
    'andamento_geracao', case when jsonb_typeof(p->'andamento_geracao') = 'object' then jsonb_strip_nulls(jsonb_build_object(
        'data_hora', left(p->'andamento_geracao'->>'data_hora', 30), 'unidade', left(coalesce(p->'andamento_geracao'->'unidade'->>'sigla', p->'andamento_geracao'->>'unidade'), 60))) end,
    'ultimo_andamento', case when jsonb_typeof(p->'ultimo_andamento') = 'object' then jsonb_strip_nulls(jsonb_build_object(
        'data_hora', left(p->'ultimo_andamento'->>'data_hora', 30), 'descricao', left(app.sei_mascarar(p->'ultimo_andamento'->>'descricao'), 300),
        'unidade', left(coalesce(p->'ultimo_andamento'->'unidade'->>'sigla', p->'ultimo_andamento'->>'unidade'), 60))) end,
    'relacionados', (select jsonb_agg(left(coalesce(r->>'protocolo', r->>'ProcedimentoFormatado', r #>> '{}'), 60))
                      from (select y as r from jsonb_array_elements(case when jsonb_typeof(p->'relacionados') = 'array' then p->'relacionados' else '[]'::jsonb end) y limit 20) z)));
end $$;

-- "Testar e descobrir" (§7.11, S1): contrato do WSDL da instância → libera/bloqueia a escrita; WSDL alterado depois da
-- homologação → homologação revogada (novo aceite); unidades conferidas contra o órgão (D1)
create or replace function app.sei_aplicar_descoberta(p_c public.dfp_conectores, p jsonb) returns text
language plpgsql security definer set search_path = ''
as $$
declare v_cfg jsonb := coalesce(p_c.config, '{}'::jsonb); v_sha text := lower(coalesce(p->>'wsdl_sha256', '')); v_ok boolean; v_prob text[] := '{}';
        c2 public.dfp_conectores; v_msg text;
begin
  v_ok := case when jsonb_typeof(p->'contrato_ok') = 'boolean' then (p->>'contrato_ok')::boolean else false end;
  if v_ok and v_sha ~ '^[0-9a-f]{64}$' then
    if coalesce(v_cfg->>'contrato_wsdl_sha256', '') ~ '^[0-9a-f]{64}$' and v_cfg->>'contrato_wsdl_sha256' <> v_sha
       and coalesce(btrim(v_cfg->>'homologado_em'), '') <> '' then
      perform app.auditar('CONECTOR_HOMOLOGACAO_REVOGADA', 'conector', p_c.id, jsonb_build_object('motivo', 'WSDL da instância do SEI mudou',
        'wsdl_anterior', v_cfg->>'contrato_wsdl_sha256', 'wsdl_novo', v_sha, 'anterior', v_cfg->'homologacao'), p_c.tenant_id);
      v_cfg := v_cfg - 'homologado_em' - 'homologacao';
      v_prob := v_prob || 'o WSDL da instância mudou depois da homologação: confira a versão e homologue de novo (a gravação no SEI está suspensa)'::text;
    end if;
    v_cfg := v_cfg || jsonb_strip_nulls(jsonb_build_object('contrato_wsdl_sha256', v_sha, 'contrato_verificado_em', app.iso_tz(now(), p_c.tenant_id),
                                                           'versao_sei', left(nullif(p->>'versao_sei', ''), 30)));
  else
    v_cfg := v_cfg - 'contrato_wsdl_sha256' - 'contrato_verificado_em';
    v_prob := v_prob || ('WSDL da instância diverge do contrato do DFP (S1)' || coalesce(': ' || left((select string_agg(x #>> '{}', '; ')
                         from jsonb_array_elements(case when jsonb_typeof(p->'divergencias') = 'array' then p->'divergencias' else '[]'::jsonb end) x), 400), ''));
  end if;
  if v_cfg is distinct from p_c.config then
    update public.dfp_conectores set config = v_cfg, updated_at = now() where id = p_c.id returning * into c2;
  else
    c2 := p_c;
  end if;
  select coalesce(array_agg(x), '{}') into v_prob from (select unnest(v_prob) x union all
    select y from unnest(app.sei_conferir_config(c2)) y where y like '%pertence ao órgão%' or y like '%Testar e descobrir%') z;
  if cardinality(v_prob) > 0 then
    v_msg := 'SEI: ' || array_to_string(v_prob, '; ');
    perform app.integracao_pendencia_abrir(p_c.tenant_id, 'CONFIG_INVALIDA', left(v_msg, 1900), p_c.id, null, null,
      case when not v_ok then 'SEI_CONTRATO_DIVERGENTE' when v_msg like '%pertence ao órgão%' then 'SEI_UNIDADE_FORA_DO_ORGAO' else 'SEI_CONTRATO_DIVERGENTE' end,
      jsonb_build_object('problemas', to_jsonb(v_prob), 'divergencias', p->'divergencias'));
  end if;
  return 'APLICADO';
end $$;

-- informa (ou corrige) o processo SEI de um documento: validação pela numeração da instância; com o número do documento no
-- SEI, marca a inclusão (protocolo manual, ou reconciliação de operação incerta); no agente/direto pede a conferência
-- Quem pode o quê (revisão da 2.14; p_por = id do servidor):
--   · chefia (coordenador, diretor, admin): tudo;
--   · fiscal autor, modo MANUAL: informa o processo e confirma a inclusão que ele mesmo protocolou (S4);
--   · fiscal autor, envio automático (PULL/DIRETO/PUSH): só indica o processo de um documento que ainda não saiu. NÃO confirma
--     inclusão (número do documento no SEI) e NÃO toca em operação incerta — resolver SEI_INCERTO é da chefia (S2), pelo painel.
create or replace function app.sei_informar(p_c public.dfp_conectores, p_documento_id text, p_protocolo text, p_extra jsonb, p_por text)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare d public.dfp_documentos; v jsonb; v_prot text; p_atual public.dfp_sei_processos; v_pid bigint; v_ext jsonb := case when jsonb_typeof(p_extra) = 'object' then p_extra else '{}'::jsonb end;
        v_df text; v_papel text; sd public.dfp_sei_documentos; e public.dfp_eventos_saida; v_origem text; v_ver bigint; v_hash text; v_path text;
        v_trocou boolean := false; v_conf boolean := false; v_chefia boolean;
begin
  select * into d from public.dfp_documentos x where x.id = p_documento_id and x.tenant_id = p_c.tenant_id;
  if d.id is null then raise exception 'DFP: documento não encontrado' using errcode = '42501'; end if;
  v_chefia := exists (select 1 from public.dfp_servidores s where s.id = p_por and s.tenant_id = p_c.tenant_id and s.ativo
                         and s.role in ('coordenador', 'diretor', 'admin'));
  v := app.sei_numero_valido(d.tenant_id, p_protocolo);
  if not coalesce((v->>'valido')::boolean, false) then
    raise exception 'DFP: número de processo SEI inválido: %', coalesce(v->>'motivo', 'fora do formato') using errcode = '22023';
  end if;
  if coalesce((v->>'legado')::boolean, false) then
    raise exception 'DFP: % é número do sistema legado (%): documentos do SEI vão para um processo do SEI', v->>'normalizado', v->>'sistema' using errcode = '22023';
  end if;
  v_prot := v->>'normalizado';
  if length(v_prot) < 5 or length(v_prot) > 60 then raise exception 'DFP: número de processo SEI inválido' using errcode = '22023'; end if;
  v_papel := upper(coalesce(nullif(btrim(v_ext->>'papel'), ''), 'ATO'));
  if v_papel not in ('ATO', 'COMPROVANTE_CIENCIA') then raise exception 'DFP: papel inválido (ATO ou COMPROVANTE_CIENCIA)' using errcode = '22023'; end if;
  v_df := nullif(regexp_replace(coalesce(v_ext->>'documento_formatado', ''), '\s', '', 'g'), '');
  if v_df is not null and v_df !~ '^[0-9]{1,20}$' then raise exception 'DFP: número do documento no SEI inválido (só dígitos, ex.: 0012345)' using errcode = '22023'; end if;
  p_atual := app.sei_processo_do_documento(d.id);
  select * into sd from public.dfp_sei_documentos x where x.documento_id = d.id and x.papel = v_papel and x.situacao <> 'DESCARTADO'
   order by x.id desc limit 1 for update;
  if sd.id is not null and sd.evento_saida_id is not null then select * into e from public.dfp_eventos_saida x where x.id = sd.evento_saida_id for update; end if;
  if not v_chefia then
    if e.status = 'INCERTO' or exists (select 1 from public.dfp_eventos_saida x where x.conector_id = p_c.id and x.entidade_id = d.id and x.status = 'INCERTO') then
      raise exception 'DFP: há uma operação incerta deste documento no SEI (pode ter sido gravada): quem confere e resolve é a chefia, nas pendências da integração'
        using errcode = '42501';
    end if;
    if p_c.modo <> 'MANUAL' and (v_df is not null or nullif(btrim(coalesce(v_ext->>'id_documento', '')), '') is not null) then
      raise exception 'DFP: com o envio automático ao SEI, confirmar a inclusão do documento (número do documento no SEI) é da chefia, nas pendências da integração'
        using errcode = '42501';
    end if;
  end if;
  if p_atual.id is not null and p_atual.protocolo_formatado <> v_prot then
    if exists (select 1 from public.dfp_sei_documentos x where x.documento_id = d.id and x.processo_id = p_atual.id
                and x.situacao in ('INCLUIDO', 'EM_BLOCO', 'ASSINADO', 'AUTENTICADO')) then
      raise exception 'DFP: o documento já está no processo % do SEI', p_atual.protocolo_formatado using errcode = '22023';
    end if;
    v_trocou := true;
  end if;
  if e.id is not null and e.status in ('RESERVADO', 'ENTREGUE') then
    raise exception 'DFP: o envio deste documento ao SEI está em andamento: aguarde o retorno (ou a operação ficar incerta)' using errcode = '22023';
  end if;
  v_origem := case when sd.abre_processo and e.status = 'INCERTO' then 'CRIADO_PELO_DFP' else 'INFORMADO_MANUAL' end;
  v_pid := app.sei_vincular_processo(d.tenant_id, p_c.id, d.id, v_prot, v_origem,
             jsonb_build_object('link_acesso', v_ext->>'link_processo'), true, p_por);
  -- confirmação da inclusão: número do documento no SEI (protocolo manual ou reconciliação), ou processo criado pelo
  -- gerarProcedimento incerto (o documento vai na mesma chamada)
  if v_df is not null or (sd.abre_processo and e.status = 'INCERTO') then
    if sd.id is null then
      if v_papel = 'ATO' then
        v_hash := coalesce(d.hash_pdf_assinado_sha256, d.hash_pdf_sha256); v_path := coalesce(d.pdf_assinado_path, d.pdf_path);
      else
        select k.sha256, k.path into v_hash, v_path from public.dfp_ciencia_comprovantes k where k.documento_id = d.id order by k.gerado_em desc limit 1;
      end if;
      insert into public.dfp_sei_documentos (tenant_id, conector_id, documento_id, papel, tipo_sei, modo, hash_pdf_enviado, arquivo_path, situacao)
      values (d.tenant_id, p_c.id, d.id, v_papel, 'R', 'MANUAL', lower(v_hash), v_path, 'PENDENTE')
      on conflict (documento_id, papel, tipo_sei, (coalesce(hash_pdf_enviado, ''))) do update set situacao = 'PENDENTE'
      returning * into sd;
    end if;
    update public.dfp_sei_documentos set situacao = case when situacao in ('ASSINADO', 'AUTENTICADO', 'EM_BLOCO') then situacao else 'INCLUIDO' end,
           documento_formatado = coalesce(v_df, documento_formatado), id_documento = coalesce(left(nullif(v_ext->>'id_documento', ''), 40), id_documento),
           link_acesso = case when coalesce(v_ext->>'link_acesso', '') ~ '^https?://' then left(v_ext->>'link_acesso', 1000) else link_acesso end,
           processo_id = v_pid, incluido_em = coalesce(incluido_em, now()), erro = null,
           motivo_espera = case when v_df is null then 'inclusão confirmada pelo operador (processo criado com o documento)' end
     where id = sd.id;
    v_conf := true;
    if e.id is not null then
      if e.status = 'INCERTO' then
        update public.dfp_eventos_saida set status = 'CONCLUIDO', concluido_em = now(), reservado_em = null, atualizado_em = now(), ultimo_erro = null,
               resposta = coalesce(resposta, '{}'::jsonb) || jsonb_build_object('origem', 'manual', 'por', p_por, 'protocolo', v_prot, 'documento_formatado', v_df)
         where id = e.id;
        perform app.integracao_pendencias_evento_fechar(e.id, 'RESOLVIDA', p_por, jsonb_build_object('acao', 'INFORMAR_PROTOCOLO_SEI', 'protocolo', v_prot));
      elsif e.status = 'PENDENTE' then   -- feito à mão antes de o agente puxar: não pode sair de novo
        update public.dfp_eventos_saida set status = 'DESCARTADO', concluido_em = now(), atualizado_em = now(),
               ultimo_erro = left('incluído à mão no SEI (processo ' || v_prot || ') por ' || coalesce(p_por, '?'), 500) where id = e.id;
      end if;
    end if;
    if v_papel = 'ATO' then
      insert into public.dfp_integracao_vinculos (tenant_id, conector_id, documento_id, sistema, versao, chave_externa, dados, situacao_externa, sincronizado_em)
      values (d.tenant_id, p_c.id, d.id, 'SEI', 1, v_df, jsonb_strip_nulls(jsonb_build_object('protocolo_processo', v_prot, 'papel', 'ATO', 'tipo_sei', 'R',
              'origem', 'INFORMADO', 'link_acesso', v_ext->>'link_acesso')), 'INCLUIDO', now())
      on conflict (sistema, documento_id, versao) do update set chave_externa = coalesce(excluded.chave_externa, public.dfp_integracao_vinculos.chave_externa),
         dados = public.dfp_integracao_vinculos.dados || excluded.dados, situacao_externa = excluded.situacao_externa, sincronizado_em = now(), ativo = true;
    end if;
  elsif sd.id is not null and sd.situacao = 'PENDENTE' and sd.evento_saida_id is not null and e.status = 'PENDENTE'
        and (v_trocou or sd.abre_processo or coalesce(e.payload->'processo'->>'protocolo', '') <> v_prot) then
    -- o envio ainda não saiu e ia para outro lugar (abrir processo novo ou outro processo): descarta o evento e o documento
    -- volta a esperar — a liberação logo abaixo o manda ao processo informado (nada de processo duplicado no SEI)
    update public.dfp_eventos_saida set status = 'DESCARTADO', concluido_em = now(), atualizado_em = now(),
           ultimo_erro = left('processo SEI alterado para ' || v_prot || ' por ' || coalesce(p_por, '?'), 500) where id = e.id;
    update public.dfp_sei_documentos set evento_saida_id = null, abre_processo = false, processo_id = null where id = sd.id;
  end if;
  if p_c.modo in ('PULL', 'DIRETO') then v_ver := app.sei_verificar(p_c, d.id, v_prot, 'INFORMADO', '{}'::jsonb, null); end if;
  perform app.integracao_pendencia_resolver(d.tenant_id, 'SEI_PROCESSO_A_INFORMAR', null, d.id, p_por, jsonb_build_object('protocolo', v_prot));
  perform app.integracao_pendencia_resolver(d.tenant_id, 'SEI_PROCESSO_INEXISTENTE', null, d.id, p_por, jsonb_build_object('protocolo', v_prot));
  perform app.sei_liberar(d.tenant_id);
  perform app.sei_sincronizar(d.id);
  perform app.auditar('SEI_PROCESSO_INFORMADO', 'documento', d.id, jsonb_strip_nulls(jsonb_build_object('protocolo', v_prot, 'anterior', p_atual.protocolo_formatado,
    'documento_formatado', v_df, 'papel', case when v_conf then v_papel end, 'origem', v_origem, 'por', p_por)), d.tenant_id);
  return jsonb_strip_nulls(jsonb_build_object('status', 'ok', 'protocolo', v_prot, 'sistema', v->>'sistema', 'livre', (v->>'livre')::boolean,
    'documento_confirmado', v_conf, 'verificacao', case when v_ver is not null then 'ENFILEIRADA' when p_c.modo = 'MANUAL' then 'MANUAL' else 'INDISPONIVEL' end));
end $$;

-- aplicador do SEI (gancho da A): a A já validou o envelope, marcou o evento de origem, abriu a pendência pelo código e audita;
-- aqui só o efeito no modelo do SEI. Exceção = REJEITADO reaplicável.
create or replace function app.integracao_aplicar_sei(p_conector text, p_tipo text, p_entidade text, p_payload jsonb) returns text
language plpgsql security definer set search_path = ''
as $$
declare c public.dfp_conectores; v_d jsonb; v_resp uuid; e public.dfp_eventos_saida; v_doc text; d public.dfp_documentos; v_prot text; v_pid bigint;
        sd public.dfp_sei_documentos; p public.dfp_sei_processos; v_num jsonb; v_r jsonb; v_msg text; v_vext bigint; v_pet jsonb; q public.dfp_sei_consultas;
        v_sit jsonb;
begin
  select * into c from public.dfp_conectores k where k.id = p_conector;
  v_d := case when jsonb_typeof(p_payload->'dados') = 'object' then p_payload->'dados' else '{}'::jsonb end;
  begin v_resp := nullif(p_payload->>'em_resposta_a', '')::uuid; exception when others then v_resp := null; end;
  if v_resp is not null then select * into e from public.dfp_eventos_saida x where x.conector_id = c.id and x.evento_uuid = v_resp; end if;
  v_doc := coalesce(p_entidade, nullif(v_d->>'documento_id', ''), e.entidade_id, nullif(e.payload->>'documento_id', ''));
  if v_doc is not null then
    select * into d from public.dfp_documentos x where x.id = v_doc and x.tenant_id = c.tenant_id;
    if d.id is null then raise exception 'DFP: documento % não pertence ao município do conector', v_doc using errcode = '42501'; end if;
  end if;
  if jsonb_typeof(p_payload->'versao_externa') = 'number' then v_vext := (p_payload->>'versao_externa')::bigint; end if;

  if p_tipo = 'sei.descoberta' then
    return app.sei_aplicar_descoberta(c, v_d);

  elsif p_tipo = 'sei.processo_registrado' then
    if d.id is null then raise exception 'DFP: processo registrado sem o documento que o criou (entidade)' using errcode = '22023'; end if;
    v_prot := app.sei_normalizar(v_d->>'protocolo_formatado');
    if length(v_prot) < 5 then raise exception 'DFP: protocolo_formatado obrigatório' using errcode = '22023'; end if;
    v_num := app.sei_numero_valido(c.tenant_id, v_prot);
    if not coalesce((v_num->>'valido')::boolean, false) or coalesce((v_num->>'legado')::boolean, false) then
      perform app.integracao_pendencia_abrir(c.tenant_id, 'CONFIG_INVALIDA', 'O SEI gerou o processo ' || v_prot || ' fora da numeração configurada ('
        || coalesce(v_num->>'motivo', '?') || '): ajuste o preset/regex do conector', c.id, null, null, 'SEI_CONFIG_INCOMPLETA', jsonb_build_object('protocolo', v_prot));
    end if;
    v_pid := app.sei_vincular_processo(c.tenant_id, c.id, d.id, v_prot, 'CRIADO_PELO_DFP',
               jsonb_build_object('id_procedimento', v_d->>'id_procedimento', 'link_acesso', v_d->>'link_acesso',
                                  'demanda_id', e.payload->'processo'->'abrir'->>'demanda_id'), true, 'integracao');
    update public.dfp_sei_documentos set processo_id = v_pid where documento_id = d.id and abre_processo and processo_id is null;
    perform app.sei_liberar(c.tenant_id);
    return 'APLICADO';

  elsif p_tipo = 'sei.documento_registrado' then
    if d.id is null then raise exception 'DFP: documento registrado sem a entidade (documento do DFP)' using errcode = '22023'; end if;
    v_prot := app.sei_normalizar(coalesce(v_d->>'protocolo_processo', v_d->>'protocolo'));
    if length(v_prot) < 5 then raise exception 'DFP: protocolo_processo obrigatório' using errcode = '22023'; end if;
    if coalesce(btrim(v_d->>'documento_formatado'), '') = '' then raise exception 'DFP: documento_formatado obrigatório' using errcode = '22023'; end if;
    if e.id is not null then select * into sd from public.dfp_sei_documentos x where x.evento_saida_id = e.id for update; end if;
    if sd.id is null then
      select * into sd from public.dfp_sei_documentos x where x.documento_id = d.id and x.papel = upper(coalesce(nullif(v_d->>'papel', ''), 'ATO'))
         and x.situacao not in ('DESCARTADO')
         and (coalesce(v_d->>'hash_pdf_enviado', '') = '' or x.hash_pdf_enviado = lower(v_d->>'hash_pdf_enviado') or x.tipo_sei = 'G')
       order by x.id desc limit 1 for update;
    end if;
    if sd.id is null then raise exception 'DFP: documento incluído no SEI sem correspondência no DFP (papel/hash)' using errcode = '22023'; end if;
    if sd.situacao in ('ASSINADO', 'AUTENTICADO') then return 'IGNORADO_ANTIGO'; end if;
    v_pid := app.sei_vincular_processo(c.tenant_id, c.id, d.id, v_prot, case when sd.abre_processo then 'CRIADO_PELO_DFP' else 'RETORNO' end,
               jsonb_build_object('id_procedimento', v_d->>'id_procedimento', 'link_acesso', v_d->>'link_processo',
                                  'demanda_id', e.payload->'processo'->'abrir'->>'demanda_id'), true, 'integracao');   -- o SEI diz onde o documento está
    if sd.tipo_sei = 'R' and coalesce(v_d->>'hash_pdf_enviado', '') <> '' and lower(v_d->>'hash_pdf_enviado') is distinct from sd.hash_pdf_enviado then
      perform app.integracao_pendencia_abrir(c.tenant_id, 'SEI_HASH_DIVERGENTE', 'O arquivo incluído no SEI (' || left(v_d->>'documento_formatado', 40)
        || ') não tem o SHA-256 do PDF do DFP', c.id, d.id, sd.evento_saida_id, 'SEI_HASH_DIVERGENTE',
        jsonb_build_object('esperado', sd.hash_pdf_enviado, 'recebido', lower(v_d->>'hash_pdf_enviado')));
    end if;
    update public.dfp_sei_documentos set situacao = case when coalesce(v_d->>'id_bloco', '') <> '' then 'EM_BLOCO' else 'INCLUIDO' end,
           id_documento = left(nullif(v_d->>'id_documento', ''), 40), documento_formatado = left(v_d->>'documento_formatado', 40),
           link_acesso = case when coalesce(v_d->>'link_acesso', '') ~ '^https?://' then left(v_d->>'link_acesso', 1000) end,
           id_bloco = left(nullif(v_d->>'id_bloco', ''), 40), processo_id = v_pid, incluido_em = coalesce(incluido_em, now()), erro = null, motivo_espera = null,
           avisos = jsonb_strip_nulls(jsonb_build_object(
             'reconciliado', case when v_d->'reconciliado' = 'true'::jsonb then true end,
             'duplicados', (select jsonb_agg(left(x #>> '{}', 40)) from (select y from jsonb_array_elements(
                              case when jsonb_typeof(v_d->'duplicados') = 'array' then v_d->'duplicados' else '[]'::jsonb end) y limit 20) z(x)
                             where coalesce(x #>> '{}', '') <> ''),
             'aviso_bloco', nullif(left(case when jsonb_typeof(v_d->'aviso_bloco') = 'string' then v_d->>'aviso_bloco' else (v_d->'aviso_bloco')::text end, 300), '')))
     where id = sd.id
    returning * into sd;
    -- S2: a reconciliação achou CÓPIAS do documento (proxy que repetiu o pedido): alguém precisa cancelar as excedentes no SEI
    if sd.avisos ? 'duplicados' then
      perform app.integracao_pendencia_abrir(c.tenant_id, 'SEI_DOCUMENTO_DUPLICADO', 'O documento ' || d.numero_doc || ' ficou com ' || jsonb_array_length(sd.avisos->'duplicados')
        || ' cópia(s) a mais no processo ' || v_prot || ' do SEI (' || (select string_agg(x, ', ') from jsonb_array_elements_text(sd.avisos->'duplicados') x)
        || '): cancele as cópias no SEI; o DFP ficou com o documento ' || left(v_d->>'documento_formatado', 40),
        c.id, d.id, sd.evento_saida_id, 'SEI_DOCUMENTO_DUPLICADO',
        jsonb_build_object('protocolo', v_prot, 'documento_formatado', left(v_d->>'documento_formatado', 40), 'duplicados', sd.avisos->'duplicados'));
    end if;
    -- estratégia gerado_bloco_sei: documento incluído, mas o bloco de assinatura não foi criado/disponibilizado (ou ficou incerto)
    if sd.avisos ? 'aviso_bloco' then
      perform app.integracao_pendencia_abrir(c.tenant_id, 'SEI_BLOCO_SEM_ASSINATURA', 'O documento ' || d.numero_doc || ' foi incluído no SEI ('
        || left(v_d->>'documento_formatado', 40) || '), mas o bloco de assinatura não ficou pronto: ' || (sd.avisos->>'aviso_bloco')
        || ' — inclua o documento num bloco de assinatura pela tela do SEI', c.id, d.id, sd.evento_saida_id, 'SEI_BLOCO',
        jsonb_build_object('protocolo', v_prot, 'documento_formatado', left(v_d->>'documento_formatado', 40), 'aviso_bloco', sd.avisos->>'aviso_bloco'));
    end if;
    if sd.papel = 'ATO' then
      insert into public.dfp_integracao_vinculos (tenant_id, conector_id, documento_id, sistema, versao, chave_externa, dados, situacao_externa, sincronizado_em)
      values (c.tenant_id, c.id, d.id, 'SEI', 1, left(v_d->>'documento_formatado', 80),
              jsonb_strip_nulls(jsonb_build_object('protocolo_processo', v_prot, 'id_documento', v_d->>'id_documento', 'link_acesso', v_d->>'link_acesso',
                'tipo_sei', sd.tipo_sei, 'papel', 'ATO', 'id_bloco', v_d->>'id_bloco')),
              case when coalesce(v_d->>'id_bloco', '') <> '' then 'EM_BLOCO' else 'INCLUIDO' end, now())
      on conflict (sistema, documento_id, versao) do update set chave_externa = excluded.chave_externa, dados = excluded.dados, conector_id = excluded.conector_id,
         situacao_externa = excluded.situacao_externa, sincronizado_em = now(), ativo = true;
    end if;
    perform app.sei_liberar(c.tenant_id);
    return 'APLICADO';

  elsif p_tipo = 'sei.documento_assinado' then
    if d.id is null then raise exception 'DFP: retorno de assinatura sem documento' using errcode = '22023'; end if;
    v_r := app.sei_assinatura_aplicar(c, d.id, v_d, 'integracao');
    if v_r->>'resultado' = 'REJEITADO' then raise exception 'DFP: %', v_r->>'motivo' using errcode = '22023'; end if;
    return v_r->>'resultado';

  elsif p_tipo in ('sei.andamento_lancado', 'sei.processo_enviado', 'sei.processo_concluido') then
    if e.id is not null then
      update public.dfp_sei_comandos set situacao = 'CONCLUIDO', concluido_em = now(), concluido_por = 'integracao',
             observacao = case when p_tipo = 'sei.andamento_lancado' then left('andamento ' || coalesce(v_d->>'id_andamento', ''), 500) else observacao end
       where evento_saida_id = e.id and situacao in ('ENFILEIRADO', 'INCERTO', 'ERRO');
    end if;
    v_prot := app.sei_normalizar(coalesce(v_d->>'protocolo', e.payload->>'protocolo'));
    if p_tipo = 'sei.processo_concluido' then
      update public.dfp_sei_processos set concluido_em = coalesce(concluido_em, now()), situacao = situacao || jsonb_build_object('concluido', true)
       where tenant_id = c.tenant_id and protocolo_formatado = v_prot;
    elsif p_tipo = 'sei.processo_enviado' then
      update public.dfp_sei_processos set situacao = situacao || jsonb_strip_nulls(jsonb_build_object('enviado_em', app.iso_tz(now(), c.tenant_id),
             'unidades_destino', case when jsonb_typeof(e.payload->'unidades_destino') = 'array' then e.payload->'unidades_destino' end))
       where tenant_id = c.tenant_id and protocolo_formatado = v_prot;
    end if;
    return 'APLICADO';

  elsif p_tipo = 'sei.processo_verificado' then
    v_prot := app.sei_normalizar(coalesce(v_d->>'protocolo', e.payload->>'protocolo'));
    if length(v_prot) < 5 then raise exception 'DFP: protocolo obrigatório' using errcode = '22023'; end if;
    select * into p from public.dfp_sei_processos x where x.tenant_id = c.tenant_id and x.protocolo_formatado = v_prot for update;
    if p.id is not null then
      if v_vext is not null and v_vext <= p.versao_externa then return 'IGNORADO_ANTIGO'; end if;
      v_sit := jsonb_strip_nulls(jsonb_build_object(
        'unidades_abertas', (select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('sigla', left(coalesce(u->>'sigla', u->'unidade'->>'sigla', u #>> '{}'), 60),
                              'descricao', left(coalesce(u->>'descricao', u->'unidade'->>'descricao'), 200))))
                             from (select y as u from jsonb_array_elements(case when jsonb_typeof(v_d->'unidades_abertas') = 'array' then v_d->'unidades_abertas' else '[]'::jsonb end) y limit 20) z),
        'ultimo_andamento', case when jsonb_typeof(v_d->'ultimo_andamento') = 'object' then jsonb_strip_nulls(jsonb_build_object(
                              'data_hora', left(v_d->'ultimo_andamento'->>'data_hora', 30), 'descricao', left(app.sei_mascarar(v_d->'ultimo_andamento'->>'descricao'), 300),
                              'unidade', left(coalesce(v_d->'ultimo_andamento'->'unidade'->>'sigla', v_d->'ultimo_andamento'->>'unidade'), 60))) end,
        'concluido', case when jsonb_typeof(v_d->'concluido') = 'boolean' then v_d->'concluido' end));
      update public.dfp_sei_processos set existe = case when jsonb_typeof(v_d->'existe') = 'boolean' then (v_d->>'existe')::boolean else existe end,
             verificado_em = now(), situacao = situacao || v_sit, versao_externa = coalesce(v_vext, versao_externa)
       where id = p.id;
    end if;
    if v_d->'existe' = 'false'::jsonb then
      v_doc := coalesce(d.id, p.documento_id);
      if v_doc is not null then
        perform app.integracao_pendencia_abrir(c.tenant_id, 'SEI_PROCESSO_INEXISTENTE', 'O processo ' || v_prot || ' não foi encontrado no SEI',
          c.id, v_doc, null, 'SEI_PROCESSO_INEXISTENTE', jsonb_build_object('protocolo', v_prot));
      end if;
    elsif v_d->'existe' = 'true'::jsonb and d.id is not null then
      perform app.integracao_pendencia_resolver(c.tenant_id, 'SEI_PROCESSO_INEXISTENTE', null, d.id, 'integracao', jsonb_build_object('protocolo', v_prot));
    end if;
    -- J1: documento incluído por usuário externo (peticionamento) depois da ciência → não constituir sem conferir
    if d.id is not null and d.ciencia_em is not null and jsonb_typeof(v_d->'peticoes') = 'array' then
      select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('documento_formatado', left(x->>'documento_formatado', 40), 'serie', left(x->>'serie', 120),
               'data_hora', left(x->>'data_hora', 30)))) into v_pet
        from jsonb_array_elements(v_d->'peticoes') x
       where coalesce(app.sei_dt(x->>'data_hora', d.tenant_id), (x->>'data')::date::timestamptz) >= d.ciencia_em::timestamptz
         -- documento que o PRÓPRIO DFP incluiu (ato, comprovante de ciência…) não é petição do autuado, mesmo que o SEI o
         -- atribua a outro usuário (o executor filtra pela sigla do sistema; aqui, pelos documentos já conhecidos)
         and not exists (select 1 from public.dfp_sei_documentos s where s.tenant_id = c.tenant_id and s.documento_formatado is not null
                           and s.documento_formatado = left(x->>'documento_formatado', 40));
      if v_pet is not null then
        perform app.integracao_pendencia_abrir(c.tenant_id, 'VERIFICAR_PETICAO', 'Há ' || jsonb_array_length(v_pet)
          || ' documento(s) incluído(s) por usuário externo no processo ' || v_prot || ' depois da ciência de ' || d.numero_doc,
          c.id, d.id, null, 'PETICAO', jsonb_build_object('protocolo', v_prot, 'peticoes', v_pet));
      end if;
    end if;
    return 'APLICADO';

  elsif p_tipo = 'sei.processo_consultado' then
    if e.id is not null then select * into q from public.dfp_sei_consultas x where x.evento_saida_id = e.id and x.tenant_id = c.tenant_id for update; end if;
    if q.id is null then return 'IGNORADO_ANTIGO'; end if;   -- consulta expirada/apagada (7 dias)
    if v_d->'existe' = 'false'::jsonb then
      update public.dfp_sei_consultas set situacao = 'NAO_ENCONTRADO', resultado = jsonb_build_object('protocolo', q.protocolo, 'existe', false),
             respondido_em = now(), erro = null where id = q.id;
    else
      update public.dfp_sei_consultas set situacao = 'CONCLUIDA', resultado = app.sei_minimizar_consulta(v_d), respondido_em = now(), erro = null where id = q.id;
    end if;
    return 'APLICADO';

  elsif p_tipo = 'sei.operacao_rejeitada' then
    if e.id is null then return 'APLICADO'; end if;
    v_msg := left(app.sei_mascarar(coalesce(v_d->>'fault_string', v_d->>'mensagem', v_d->>'motivo', 'recusado pelo SEI')), 500);
    if e.evento_tipo = 'sei.documento_registrar' then
      update public.dfp_sei_documentos set situacao = 'ERRO', erro = v_msg where evento_saida_id = e.id and situacao in ('PENDENTE', 'INCERTO');
      perform app.sei_liberar(c.tenant_id);   -- quem esperava a criação deste processo volta a decidir
    elsif e.evento_tipo in ('sei.andamento_lancar', 'sei.processo_enviar', 'sei.processo_concluir') then
      update public.dfp_sei_comandos set situacao = 'ERRO', observacao = v_msg where evento_saida_id = e.id and situacao in ('ENFILEIRADO', 'INCERTO');
    elsif e.evento_tipo = 'sei.processo_consultar' then
      update public.dfp_sei_consultas set situacao = case when upper(coalesce(v_d->>'classe', '')) = 'NEGOCIO'
                                                             and v_msg ~* '(n[ãa]o (foi )?encontrad|inexistente|not found)' then 'NAO_ENCONTRADO' else 'ERRO' end,
             erro = v_msg, respondido_em = now() where evento_saida_id = e.id and situacao = 'PENDENTE';
    elsif e.evento_tipo = 'sei.processo_verificar' and e.payload->>'motivo' = 'INFORMADO' and upper(coalesce(v_d->>'classe', '')) = 'NEGOCIO'
          and v_msg ~* '(n[ãa]o (foi )?encontrad|inexistente|not found)' and coalesce(e.payload->>'documento_id', '') <> '' then
      perform app.integracao_pendencia_abrir(c.tenant_id, 'SEI_PROCESSO_INEXISTENTE', 'O processo ' || coalesce(e.payload->>'protocolo', '?') || ' não foi encontrado no SEI',
        c.id, e.payload->>'documento_id', null, 'SEI_PROCESSO_INEXISTENTE', jsonb_build_object('protocolo', e.payload->>'protocolo', 'mensagem', v_msg));
    end if;
    return 'APLICADO';

  elsif p_tipo = 'sei.operacao_incerta' then
    if e.id is null then return 'APLICADO'; end if;
    if e.evento_tipo = 'sei.documento_registrar' then
      update public.dfp_sei_documentos set situacao = 'INCERTO' where evento_saida_id = e.id and situacao = 'PENDENTE' returning * into sd;
      if sd.id is not null and sd.abre_processo then
        -- gerarProcedimento não tem busca por identificador externo (§7.9): o operador localiza pelo marcador e informa o protocolo.
        -- Mesmo texto e detalhe da rotina (E11) — função comum da migração A (DEFEITO-J-1)
        perform app.integracao_pendencia_sei_incerta(e, 'retorno', jsonb_build_object('marcador', coalesce(v_d->>'marcador', e.payload->>'marcador'),
          'operacao', 'gerarProcedimento', 'enviado_em', v_d->>'enviado_em'));
      end if;
    elsif e.evento_tipo in ('sei.andamento_lancar', 'sei.processo_enviar', 'sei.processo_concluir') then
      update public.dfp_sei_comandos set situacao = 'INCERTO' where evento_saida_id = e.id and situacao = 'ENFILEIRADO';
    end if;
    return 'APLICADO';
  end if;
  return 'APLICADO';
end $$;

-- E17 (gancho da A): "Regerar e reenviar" o registro de documento com a configuração e o processo de agora (mesma chave)
create or replace function app.integracao_regerar_payload_sei(p_e public.dfp_eventos_saida) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare sd public.dfp_sei_documentos; c public.dfp_conectores; d public.dfp_documentos; v_res jsonb; v_pid bigint; m jsonb;
begin
  if p_e.evento_tipo <> 'sei.documento_registrar' then raise exception 'DFP: só o registro de documento no SEI é regerável' using errcode = '22023'; end if;
  select * into sd from public.dfp_sei_documentos x where x.evento_saida_id = p_e.id for update;
  select * into c from public.dfp_conectores x where x.id = p_e.conector_id;
  select * into d from public.dfp_documentos x where x.id = p_e.entidade_id and x.tenant_id = p_e.tenant_id;
  if sd.id is null or d.id is null then raise exception 'DFP: documento do SEI não encontrado para regerar' using errcode = '22023'; end if;
  update public.dfp_sei_documentos set abre_processo = false where id = sd.id;   -- não conta como criação em andamento ao decidir de novo
  v_res := app.sei_resolver_processo(c, d);
  if v_res->>'estado' = 'CONHECIDO_NOVO' then
    v_pid := app.sei_vincular_processo(c.tenant_id, c.id, d.id, v_res->>'protocolo', coalesce(v_res->>'origem', 'DEMANDA'),
               jsonb_build_object('demanda_id', d.demanda_id), false, 'integracao');
    v_res := jsonb_build_object('estado', 'CONHECIDO', 'processo_id', v_pid, 'protocolo', v_res->>'protocolo');
  end if;
  if v_res->>'estado' not in ('CONHECIDO', 'ABRIR') or (v_res->>'estado' = 'ABRIR' and sd.papel <> 'ATO') then
    raise exception 'DFP: o processo do documento ainda não é conhecido (%): informe o processo SEI', coalesce(v_res->>'motivo', v_res->>'estado') using errcode = '22023';
  end if;
  m := app.sei_montar_documento(c, d, sd.papel, sd.tipo_sei, sd.hash_pdf_enviado, sd.arquivo_path, v_res, false);
  if jsonb_array_length(m->'faltando') > 0 then
    raise exception 'DFP: configuração do SEI incompleta: %', (select string_agg(x, '; ') from jsonb_array_elements_text(m->'faltando') x) using errcode = '22023';
  end if;
  update public.dfp_sei_documentos set situacao = 'PENDENTE', erro = null, motivo_espera = null, abre_processo = (v_res->>'estado' = 'ABRIR'),
         processo_id = case when v_res->>'estado' = 'CONHECIDO' then (v_res->>'processo_id')::bigint end
   where id = sd.id;
  return m->'dados';
end $$;

-- gancho da A: evento descartado pelo admin → o modelo do SEI acompanha (e quem esperava volta a decidir)
create or replace function app.integracao_evento_descartado_sei(p_e public.dfp_eventos_saida, p_motivo text) returns void
language plpgsql security definer set search_path = ''
as $$ begin
  update public.dfp_sei_documentos set situacao = 'DESCARTADO', erro = left('descartado: ' || coalesce(p_motivo, ''), 1000)
   where evento_saida_id = p_e.id and situacao not in ('INCLUIDO', 'EM_BLOCO', 'ASSINADO', 'AUTENTICADO');
  update public.dfp_sei_comandos set situacao = 'DESCARTADO', observacao = left('descartado: ' || coalesce(p_motivo, ''), 500), concluido_em = now()
   where evento_saida_id = p_e.id and situacao not in ('CONCLUIDO', 'CONCLUIDO_MANUAL');
  update public.dfp_sei_consultas set situacao = 'ERRO', erro = 'consulta descartada', respondido_em = now() where evento_saida_id = p_e.id and situacao = 'PENDENTE';
  perform app.sei_liberar(p_e.tenant_id);
end $$;

-- gancho da A: INFORMAR_PROTOCOLO_SEI nas pendências (SEI_INCERTO, SEI_PROCESSO_A_INFORMAR, SEI_PROCESSO_INEXISTENTE)
create or replace function app.integracao_resolver_pendencia_sei(p_p public.dfp_integracao_pendencias, p_acao text, p_dados jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare c public.dfp_conectores;
begin
  if upper(coalesce(p_acao, '')) <> 'INFORMAR_PROTOCOLO_SEI' then raise exception 'DFP: ação % não é do SEI', p_acao using errcode = '22023'; end if;
  if p_p.documento_id is null then raise exception 'DFP: pendência sem documento: informe o processo pelo detalhe do documento' using errcode = '22023'; end if;
  c := app.sei_conector(p_p.tenant_id);
  if c.id is null then raise exception 'DFP: sem conector SEI ativo no município' using errcode = '22023'; end if;
  if coalesce(btrim(p_dados->>'protocolo'), '') = '' then
    raise exception 'DFP: informe o protocolo do processo SEI ({"protocolo": "NIT-…", "documento_formatado": "…"})' using errcode = '22023';
  end if;
  if p_p.tipo = 'SEI_INCERTO' and p_p.evento_saida_id is not null and coalesce(btrim(p_dados->>'documento_formatado'), '') = ''
     and not exists (select 1 from public.dfp_sei_documentos s where s.evento_saida_id = p_p.evento_saida_id and s.abre_processo) then
    raise exception 'DFP: inclusão incerta em processo conhecido: informe também o número do documento no SEI (ou use Reenviar depois de 1 hora)' using errcode = '22023';
  end if;
  return app.sei_informar(c, p_p.documento_id, p_dados->>'protocolo', p_dados, coalesce(app.servidor_id_atual(), 'chefia'));
end $$;

-- ---------------------------------------------------------------------------------------------- 11. rotina (gancho da A, 15 em 15 min)
create or replace function app.sei_rotina(p_tenant text default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare c public.dfp_conectores; v_cfg jsonb; v_desde timestamptz; r record; p public.dfp_sei_processos; d public.dfp_documentos; m jsonb; n integer;
        n_sync integer := 0; n_lib integer := 0; n_ver integer := 0; n_exp integer := 0; n_bloco integer := 0; n_inc integer := 0; n_cons integer := 0;
        v_pmin integer; v_bk text; v_bk2 text; v_hoje date;
begin
  for c in select k.* from public.dfp_conectores k
            where k.sistema = 'SEI' and k.ativo and k.modo in ('PULL', 'DIRETO', 'MANUAL') and (p_tenant is null or k.tenant_id = p_tenant)
              and app.integracao_tem_modulo(k.tenant_id, 'SEI') loop
    v_cfg := app.sei_cfg(c); v_desde := app.sei_enviar_desde(c); v_hoje := app.hoje(c.tenant_id);
    -- 1. catch-up: o que não chegou ao SEI (conector pausado, liberado depois, gatilho que falhou) e mudanças recentes
    if c.modo = 'MANUAL' or app.sei_escrita_liberada(c) then
      for r in select x.id from (
                 select dd.id from public.dfp_documentos dd
                  where dd.tenant_id = c.tenant_id and dd.assinatura_meio in ('GOVBR', 'ICP') and coalesce(dd.pdf_assinado_path, '') <> ''
                    and dd.assinatura_status in ('VALIDA', 'VALIDA_SEM_CADEIA') and coalesce(dd.assinatura_data, dd.emitido_em, dd.created_at) >= v_desde
                    and not exists (select 1 from public.dfp_sei_documentos s where s.documento_id = dd.id and s.papel = 'ATO')
                 union
                 select dd.id from public.dfp_documentos dd
                  where dd.tenant_id = c.tenant_id and dd.updated_at > now() - interval '2 days'
                    and exists (select 1 from public.dfp_sei_documentos s where s.documento_id = dd.id and s.papel = 'ATO')
                 union
                 select k.documento_id from public.dfp_contencioso k
                  where k.tenant_id = c.tenant_id and coalesce(k.ultima_movimentacao, k.criado_em) > now() - interval '7 days'
                    and exists (select 1 from public.dfp_sei_documentos s where s.documento_id = k.documento_id and s.papel = 'ATO')
                 union
                 select k.documento_id from public.dfp_auto_cobranca k
                  where k.tenant_id = c.tenant_id and k.atualizado_em > now() - interval '7 days'
                    and exists (select 1 from public.dfp_sei_documentos s where s.documento_id = k.documento_id and s.papel = 'ATO')) x
               limit 300 loop
        n_sync := n_sync + app.sei_sincronizar_seguro(r.id);
      end loop;
      if c.modo <> 'MANUAL' then n_lib := n_lib + app.sei_liberar(c.tenant_id); end if;
    end if;
    -- 2. comandos que nunca tiveram processo conhecido expiram
    update public.dfp_sei_comandos set situacao = 'DESCARTADO', concluido_em = now(),
           observacao = 'expirado: o processo SEI do documento não ficou conhecido em ' || app.cfg_int(v_cfg, 'comandos_validade_dias', 30, 1, 365) || ' dias'
     where tenant_id = c.tenant_id and situacao = 'AGUARDANDO' and criado_em < now() - make_interval(days => app.cfg_int(v_cfg, 'comandos_validade_dias', 30, 1, 365));
    get diagnostics n = row_count; n_exp := n_exp + n;
    -- 3. INCERTO (inclusive o ENTREGUE vencido da A): espelha no modelo do SEI
    update public.dfp_sei_documentos s set situacao = 'INCERTO' from public.dfp_eventos_saida e
     where e.id = s.evento_saida_id and e.status = 'INCERTO' and s.situacao = 'PENDENTE' and s.tenant_id = c.tenant_id;
    get diagnostics n = row_count; n_inc := n_inc + n;
    update public.dfp_sei_comandos x set situacao = 'INCERTO' from public.dfp_eventos_saida e
     where e.id = x.evento_saida_id and e.status = 'INCERTO' and x.situacao = 'ENFILEIRADO' and x.tenant_id = c.tenant_id;
    if app.sei_leitura_liberada(c) then
      -- 4. S2: inclusão incerta em processo conhecido → o executor procura (listarAndamentos 2/13 + consultarDocumento: Série, Número, Data)
      for r in select s.*, e.evento_uuid as ev_uuid, coalesce(e.entregue_em, e.atualizado_em) as enviado_em
                 from public.dfp_sei_documentos s join public.dfp_eventos_saida e on e.id = s.evento_saida_id
                where s.tenant_id = c.tenant_id and s.situacao = 'INCERTO' and not s.abre_processo and e.status = 'INCERTO' limit 50 loop
        p := app.sei_processo_do_documento(r.documento_id);
        continue when p.id is null;
        select * into d from public.dfp_documentos x where x.id = r.documento_id;
        m := app.sei_montar_documento(c, d, r.papel, r.tipo_sei, r.hash_pdf_enviado, r.arquivo_path,
               jsonb_build_object('estado', 'CONHECIDO', 'protocolo', p.protocolo_formatado), false)->'dados'->'sei';
        if app.sei_verificar(c, r.documento_id, p.protocolo_formatado, 'RECONCILIAR',
             jsonb_build_object('reconciliar', jsonb_strip_nulls(jsonb_build_object('evento_uuid', r.ev_uuid, 'operacao', 'incluirDocumento', 'papel', r.papel,
               'id_serie', m->>'id_serie', 'numero', m->>'numero', 'data', m->>'data', 'hash_pdf', r.hash_pdf_enviado,
               'enviado_em', app.iso_tz(r.enviado_em, c.tenant_id), 'tarefas', jsonb_build_array('2', '13')))),
             'reconciliar:' || r.evento_saida_id) is not null then
          n_ver := n_ver + 1;
        end if;
      end loop;
      -- 5. assinatura no SEI (estratégia G): blocos a cada polling_min (§7.8)
      v_pmin := app.cfg_int(v_cfg, 'polling_min', 15, 5, 1440);
      v_bk := floor(extract(epoch from now()) / (v_pmin * 60))::bigint::text;
      for r in select s.documento_id, s.processo_id, jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id_documento', s.id_documento,
                      'documento_formatado', s.documento_formatado, 'id_bloco', s.id_bloco))) as docs
                 from public.dfp_sei_documentos s
                where s.tenant_id = c.tenant_id and s.tipo_sei = 'G' and s.situacao in ('EM_BLOCO', 'INCLUIDO') and s.processo_id is not null
                group by s.documento_id, s.processo_id limit 100 loop
        select * into p from public.dfp_sei_processos x where x.id = r.processo_id;
        if app.sei_verificar(c, r.documento_id, p.protocolo_formatado, 'ASSINATURA', jsonb_build_object('documentos', r.docs, 'retornar_assinaturas', 'S'),
             'assinatura:' || v_bk) is not null then n_ver := n_ver + 1; end if;
      end loop;
      -- 6. J1: petição no SEI perto do fim do prazo de defesa (antes de a cobrança constituir) — uma vez por dia
      for r in select dd.id, dd.ciencia_em, px.protocolo_formatado from public.dfp_documentos dd
                 join public.dfp_sei_processo_documentos l on l.documento_id = dd.id join public.dfp_sei_processos px on px.id = l.processo_id
                where dd.tenant_id = c.tenant_id and dd.tipo = 'AUTO DE INFRAÇÃO' and dd.entrega_situacao = 'CIENTE' and dd.ciencia_em is not null
                  and dd.status_doc not in ('CANCELADO', 'RETIFICADO') and dd.prazo_vencimento between v_hoje - 20 and v_hoje + 1
                  and not exists (select 1 from public.dfp_contencioso k where k.documento_id = dd.id) limit 100 loop
        if app.sei_verificar(c, r.id, r.protocolo_formatado, 'PETICAO', jsonb_build_object('peticoes_desde', r.ciencia_em, 'tarefas', jsonb_build_array('2', '13')),
             'peticao:' || to_char(v_hoje, 'YYYYMMDD')) is not null then n_ver := n_ver + 1; end if;
      end loop;
      -- 7. processo com defesa/recurso em análise: tramitação (polling_processo_min, padrão 24 h)
      v_bk2 := floor(extract(epoch from now()) / (app.cfg_int(v_cfg, 'polling_processo_min', 1440, 15, 10080) * 60))::bigint::text;
      for r in select distinct k.documento_id, px.protocolo_formatado from public.dfp_contencioso k
                 join public.dfp_sei_processo_documentos l on l.documento_id = k.documento_id join public.dfp_sei_processos px on px.id = l.processo_id
                where k.tenant_id = c.tenant_id and k.status = 'EM_ANALISE' and px.concluido_em is null limit 100 loop
        if app.sei_verificar(c, r.documento_id, r.protocolo_formatado, 'POLLING', '{}'::jsonb, 'polling:' || v_bk2) is not null then n_ver := n_ver + 1; end if;
      end loop;
    end if;
    -- 8. lembrete: documento no bloco de assinatura há mais de lembrete_bloco_dias
    for r in select s.documento_id, s.incluido_em, dd.numero_doc from public.dfp_sei_documentos s join public.dfp_documentos dd on dd.id = s.documento_id
              where s.tenant_id = c.tenant_id and s.situacao = 'EM_BLOCO'
                and s.incluido_em < now() - make_interval(days => app.cfg_int(v_cfg, 'lembrete_bloco_dias', 3, 1, 60)) limit 200 loop
      perform app.integracao_pendencia_abrir(c.tenant_id, 'SEI_BLOCO_SEM_ASSINATURA', 'Documento ' || r.numero_doc || ' aguardando assinatura no SEI desde '
        || to_char(r.incluido_em at time zone app.fuso(c.tenant_id), 'DD/MM/YYYY'), c.id, r.documento_id, null, 'BLOCO', '{}'::jsonb);
      n_bloco := n_bloco + 1;
    end loop;
  end loop;
  -- 9. consultas da importação: sem resposta em 10 min → EXPIRADA; apagadas depois de 7 dias (LGPD)
  update public.dfp_sei_consultas set situacao = 'EXPIRADA', respondido_em = now(), erro = 'sem resposta do SEI em 10 minutos'
   where situacao = 'PENDENTE' and solicitado_em < now() - interval '10 minutes' and (p_tenant is null or tenant_id = p_tenant);
  delete from public.dfp_sei_consultas where solicitado_em < now() - interval '7 days' and (p_tenant is null or tenant_id = p_tenant);
  get diagnostics n_cons = row_count;
  return jsonb_build_object('ok', true, 'sincronizados', n_sync, 'liberados', n_lib, 'verificacoes', n_ver, 'comandos_expirados', n_exp,
    'incertos', n_inc, 'lembretes_bloco', n_bloco, 'consultas_apagadas', n_cons);
end $$;

-- ---------------------------------------------------------------------------------------------- 12. funções para a migração B
-- processo SEI do documento (vinculado; senão um número SEI válido do ato/demanda) — para o texto do lançamento (E16)
create or replace function app.sei_protocolo_do_documento(p_documento_id text) returns text
language plpgsql stable security definer set search_path = ''
as $$
declare p public.dfp_sei_processos; d public.dfp_documentos; v_ref text;
begin
  p := app.sei_processo_do_documento(p_documento_id);
  if p.id is not null then return p.protocolo_formatado; end if;
  select * into d from public.dfp_documentos x where x.id = p_documento_id;
  if d.id is null then return null; end if;
  select dm.referencia_sei into v_ref from public.dfp_demandas dm where dm.id = d.demanda_id and dm.tenant_id = d.tenant_id;
  return coalesce(app.sei_extrair_numero(d.tenant_id, d.payload->>'processo'), app.sei_extrair_numero(d.tenant_id, v_ref));
end $$;

-- J1: há petição no SEI a conferir (pendência VERIFICAR_PETICAO aberta) ou a verificação de petição ainda está em curso?
-- A rotina da cobrança não constitui por revelia enquanto isto for verdadeiro.
create or replace function app.sei_peticao_pendente(p_doc public.dfp_documentos) returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.dfp_integracao_pendencias x where x.tenant_id = p_doc.tenant_id and x.documento_id = p_doc.id
                       and x.tipo = 'VERIFICAR_PETICAO' and x.status = 'ABERTA')
          or exists (select 1 from public.dfp_eventos_saida e join public.dfp_conectores c on c.id = e.conector_id
                      where c.tenant_id = p_doc.tenant_id and c.sistema = 'SEI' and e.evento_tipo = 'sei.processo_verificar'
                        and e.status in ('PENDENTE', 'RESERVADO', 'ENTREGUE') and e.payload->>'motivo' = 'PETICAO' and e.payload->>'documento_id' = p_doc.id) $$;

-- ---------------------------------------------------------------------------------------------- 13. RPCs do app
-- numeração do SEI do município (Nova Demanda, importador 1 clique): também no ambiente de testes (só lê)
create or replace function public.dfp_sei_validar_numero(p_numero text) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.servidor_da_sessao(); n jsonb;
begin
  n := app.sei_numeracao(v_me.tenant_id);
  return app.sei_numero_valido(v_me.tenant_id, left(p_numero, 200))
    || jsonb_build_object('numeracao', jsonb_strip_nulls(jsonb_build_object('configurada', n->'configurada', 'preset', n->>'preset',
         'preset_nome', n->>'preset_nome', 'exemplo', n->>'exemplo', 'orgao_sigla', n->>'orgao_sigla')));
end $$;

-- o que a integração com o SEI oferece ao usuário (telas, botão "Buscar no SEI", pacote manual)
create or replace function public.dfp_sei_capacidades() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.servidor_da_sessao(); c public.dfp_conectores; v_mod boolean; v_cfg jsonb;
begin
  v_mod := app.integracao_tem_modulo(v_me.tenant_id, 'SEI');
  select * into c from public.dfp_conectores k where k.tenant_id = v_me.tenant_id and k.sistema = 'SEI' order by k.ativo desc, k.updated_at desc limit 1;
  v_cfg := app.sei_cfg(c);
  return jsonb_strip_nulls(jsonb_build_object(
    'modulo', v_mod, 'conector', c.id is not null, 'ativo', coalesce(c.ativo, false), 'modo', c.modo,
    'instancia_nome', case when c.id is not null then coalesce(nullif(v_cfg->>'instancia_nome', ''), 'SEI') end,
    'estrategia_assinatura', case when c.id is not null then v_cfg->>'estrategia_assinatura' end,
    'consulta', v_mod and coalesce(c.ativo, false) and app.sei_leitura_liberada(c),
    'envio_automatico', v_mod and coalesce(c.ativo, false) and app.sei_escrita_liberada(c),
    'manual', v_mod and coalesce(c.ativo, false) and c.modo = 'MANUAL',
    'numeracao', app.sei_numeracao(v_me.tenant_id) - 'regex_generica'));
end $$;

-- informa o processo SEI do documento (modo manual: protocolo feito à mão; ou processo já existente): chefia ou o fiscal autor
create or replace function public.dfp_sei_informar_processo(p_documento_id text, p_protocolo text, p_extra jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); d public.dfp_documentos; c public.dfp_conectores;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'integracao_sei', 'Integração SEI');
  d := app.doc_visivel(v_me, p_documento_id);
  c := app.sei_conector(v_me.tenant_id);
  if c.id is null then raise exception 'DFP: ative o conector do SEI do município (o modo manual serve) para informar processos' using errcode = '22023'; end if;
  return app.sei_informar(c, d.id, p_protocolo, p_extra, v_me.id);
end $$;

-- pacote SEI (S4): tudo para protocolar à mão — processo (abrir ou existente), documentos (série, número, data, arquivo,
-- nível de acesso/hipótese), andamentos e encaminhamentos a lançar, e o que informar de volta. Também serve de prévia.
create or replace function public.dfp_sei_pacote(p_documento_id text) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); d public.dfp_documentos; c public.dfp_conectores; v_res jsonb; v_docs jsonb := '[]'::jsonb;
        r record; m jsonb; v_proc jsonb; v_avisos text[] := '{}'; v_passos text[] := '{}'; v_cmds jsonb; v_num jsonb; v_abrir jsonb; i integer := 1;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'integracao_sei', 'Integração SEI');
  d := app.doc_visivel(v_me, p_documento_id);
  c := app.sei_conector(v_me.tenant_id);
  if c.id is null then raise exception 'DFP: conector do SEI não ativo no município' using errcode = '22023'; end if;
  v_res := app.sei_resolver_processo(c, d);
  v_num := app.sei_numeracao(d.tenant_id);
  for r in select s.* from public.dfp_sei_documentos s where s.documento_id = d.id and s.situacao <> 'DESCARTADO' order by s.id loop
    m := app.sei_montar_documento(c, d, r.papel, r.tipo_sei, r.hash_pdf_enviado, r.arquivo_path, v_res, true);
    if r.papel = 'ATO' then v_abrir := m->'dados'->'processo'->'abrir'; end if;
    v_avisos := v_avisos || array(select x from jsonb_array_elements_text(m->'faltando') x);
    v_docs := v_docs || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('id', r.id, 'papel', r.papel, 'tipo_sei', r.tipo_sei, 'situacao', r.situacao,
      'documento_formatado', r.documento_formatado, 'motivo_espera', r.motivo_espera, 'erro', r.erro,
      'sei', m->'dados'->'sei', 'arquivo', jsonb_strip_nulls(jsonb_build_object('bucket', 'dfp-documentos', 'path', r.arquivo_path, 'sha256', r.hash_pdf_enviado,
                                                                                'nome', m->'dados'->'arquivo'->>'nome')))));
  end loop;
  if jsonb_array_length(v_docs) = 0 then
    v_avisos := v_avisos || 'o documento ainda não está pronto para o SEI (assinatura ICP/gov.br válida e PDF assinado)'::text;
  end if;
  select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', x.id, 'acao', x.acao, 'tipo', x.tipo, 'situacao', x.situacao,
           'texto', x.dados->>'texto', 'unidade_destino', x.dados->>'unidade_destino_rotulo', 'protocolo', x.protocolo, 'concluido_em', x.concluido_em))
           order by x.id), '[]'::jsonb) into v_cmds
    from public.dfp_sei_comandos x where x.documento_id = d.id and x.situacao <> 'DESCARTADO';
  v_proc := jsonb_strip_nulls(jsonb_build_object('estado', v_res->>'estado', 'protocolo', v_res->>'protocolo', 'origem', v_res->>'origem',
              'motivo', v_res->>'motivo', 'abrir', case when v_res->>'estado' = 'ABRIR' then v_abrir end));
  if v_res->>'estado' = 'ABRIR' then
    v_passos := v_passos || (i || '. Abra um processo no SEI' || coalesce(' do tipo "' || (v_abrir->>'tipo_procedimento_rotulo') || '"', '')
      || ' com a especificação "' || coalesce(v_abrir->>'especificacao', '') || '" e o nível de acesso indicado (sem CPF nem nome de pessoa física).');
    i := i + 1;
  elsif v_res->>'estado' in ('CONHECIDO', 'CONHECIDO_NOVO') then
    v_passos := v_passos || (i || '. Abra o processo ' || (v_res->>'protocolo') || ' no SEI.'); i := i + 1;
  elsif v_res->>'estado' = 'INFORMAR' then
    v_passos := v_passos || (i || '. Localize o processo SEI do caso (a configuração só anexa a processo existente).'); i := i + 1;
  end if;
  for r in select x from jsonb_array_elements(v_docs) x where x->>'situacao' = 'PENDENTE' loop
    v_passos := v_passos || (i || '. Inclua o documento externo "' || coalesce(r.x->'sei'->>'serie_rotulo', 'série do ' || app.sei_tipo_rotulo(d.tipo))
      || '" nº ' || coalesce(r.x->'sei'->>'numero', '') || ' de ' || coalesce(r.x->'sei'->>'data', '') || ', arquivo ' || coalesce(r.x->'arquivo'->>'nome', '')
      || ' (nato-digital: sem tipo de conferência), acesso: ' || coalesce(r.x->'sei'->>'acesso_rotulo', '?') || '.');
    i := i + 1;
  end loop;
  for r in select x from jsonb_array_elements(v_cmds) x where x->>'situacao' = 'MANUAL' loop
    v_passos := v_passos || (i || '. ' || case r.x->>'acao' when 'andamento_lancar' then 'Lance o andamento: "' || coalesce(r.x->>'texto', '') || '"'
      when 'processo_enviar' then 'Envie o processo à unidade ' || coalesce(r.x->>'unidade_destino', '?') || ' (mantendo aberto na unidade)'
      else 'Conclua o processo na sua unidade' end || '.');
    i := i + 1;
  end loop;
  v_passos := v_passos || (i || '. Informe aqui o número do processo' || case when jsonb_array_length(v_docs) > 0 then ' e o número do documento no SEI' else '' end
    || coalesce(' (formato ' || (v_num->>'exemplo') || ')', '') || '.');
  return jsonb_strip_nulls(jsonb_build_object('documento', jsonb_build_object('id', d.id, 'numero', d.numero_doc, 'tipo', d.tipo, 'tipo_rotulo', app.sei_tipo_rotulo(d.tipo)),
    'modo', c.modo, 'instancia_nome', coalesce(nullif(c.config->>'instancia_nome', ''), 'SEI'),
    'processo', v_proc, 'documentos', v_docs, 'comandos', v_cmds,
    'informar', jsonb_strip_nulls(jsonb_build_object('numeracao', v_num - 'regex_generica', 'documento_formatado', 'só dígitos (ex.: 0012345)')),
    'avisos', to_jsonb(array(select distinct x from unnest(v_avisos) x)), 'passos', to_jsonb(v_passos)));
end $$;

-- marca como feito um andamento/envio/conclusão do checklist do modo manual
create or replace function public.dfp_sei_manual_concluir(p_comando_id bigint, p_observacao text default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); cm public.dfp_sei_comandos; d public.dfp_documentos; p public.dfp_sei_processos;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'integracao_sei', 'Integração SEI');
  select * into cm from public.dfp_sei_comandos x where x.id = p_comando_id and x.tenant_id = v_me.tenant_id for update;
  if cm.id is null then raise exception 'DFP: item não encontrado' using errcode = '42501'; end if;
  d := app.doc_visivel(v_me, cm.documento_id);
  if cm.situacao <> 'MANUAL' then raise exception 'DFP: só itens do protocolo manual pendentes (situação: %)', cm.situacao using errcode = '22023'; end if;
  update public.dfp_sei_comandos set situacao = 'CONCLUIDO_MANUAL', concluido_em = now(), concluido_por = v_me.id,
         observacao = left(nullif(btrim(coalesce(p_observacao, '')), ''), 500)
   where id = cm.id;
  if cm.acao = 'processo_concluir' then
    p := app.sei_processo_do_documento(d.id);
    if p.id is not null then update public.dfp_sei_processos set concluido_em = coalesce(concluido_em, now()) where id = p.id; end if;
  end if;
  perform app.auditar('SEI_ITEM_MANUAL_CONCLUIDO', 'documento', d.id, jsonb_build_object('comando_id', cm.id, 'acao', cm.acao, 'tipo', cm.tipo), v_me.tenant_id);
  return jsonb_build_object('status', 'CONCLUIDO_MANUAL');
end $$;

-- detalhe do documento › SEI: processo, documentos no SEI (situação, número, link, assinaturas) e andamentos (sem payload)
create or replace function public.dfp_sei_documento(p_documento_id text) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); d public.dfp_documentos; c public.dfp_conectores; p public.dfp_sei_processos; v_res jsonb;
begin
  d := app.doc_visivel(v_me, p_documento_id);
  if not app.integracao_tem_modulo(v_me.tenant_id, 'SEI') then return jsonb_build_object('disponivel', false); end if;
  c := app.sei_conector(v_me.tenant_id);
  p := app.sei_processo_do_documento(d.id);
  if p.id is null and c.id is not null then v_res := app.sei_resolver_processo(c, d); end if;
  return jsonb_strip_nulls(jsonb_build_object('disponivel', true, 'documento_id', d.id, 'numero', d.numero_doc, 'modo', c.modo,
    'instancia_nome', case when c.id is not null then coalesce(nullif(c.config->>'instancia_nome', ''), 'SEI') end,
    'processo', case when p.id is not null then jsonb_strip_nulls(jsonb_build_object('protocolo', p.protocolo_formatado, 'origem', p.origem,
        'link_acesso', p.link_acesso, 'existe', p.existe, 'verificado_em', p.verificado_em, 'concluido_em', p.concluido_em,
        'unidades_abertas', p.situacao->'unidades_abertas', 'ultimo_andamento', p.situacao->'ultimo_andamento')) end,
    'resolucao', case when v_res is not null then jsonb_strip_nulls(jsonb_build_object('estado', v_res->>'estado', 'protocolo', v_res->>'protocolo',
        'motivo', v_res->>'motivo')) end,
    'documentos', coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('papel', s.papel, 'tipo_sei', s.tipo_sei, 'modo', s.modo, 'situacao', s.situacao,
        'documento_formatado', s.documento_formatado, 'link_acesso', s.link_acesso, 'id_bloco', s.id_bloco, 'motivo_espera', s.motivo_espera, 'erro', s.erro,
        'incluido_em', s.incluido_em, 'assinado_em', s.assinado_em,
        'reconciliado', s.avisos->'reconciliado', 'duplicados', s.avisos->'duplicados', 'aviso_bloco', s.avisos->'aviso_bloco',
        'assinaturas', (select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('nome', a->>'nome', 'cargo', a->>'cargo', 'sigla', a->>'sigla', 'data_hora', a->>'data_hora')))
                          from jsonb_array_elements(s.assinaturas) a))) order by s.id)
      from public.dfp_sei_documentos s where s.documento_id = d.id), '[]'::jsonb),
    'comandos', coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', x.id, 'acao', x.acao, 'tipo', x.tipo, 'situacao', x.situacao,
        'texto', x.dados->>'texto', 'protocolo', x.protocolo, 'criado_em', x.criado_em, 'concluido_em', x.concluido_em, 'observacao', x.observacao)) order by x.id)
      from public.dfp_sei_comandos x where x.documento_id = d.id), '[]'::jsonb)));
end $$;

-- o que falta fazer no SEI: chefia vê o município; fiscal vê os próprios documentos
create or replace function public.dfp_sei_pendentes(p_limite integer default 200) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_chefia boolean; v_lim integer := least(greatest(coalesce(p_limite, 200), 1), 500);
begin
  perform app.exigir_modulo(v_me.tenant_id, 'integracao_sei', 'Integração SEI');
  v_chefia := v_me.role in ('coordenador', 'diretor', 'admin');
  return coalesce((select jsonb_agg(x.j order by x.desde) from (
    select s.atualizado_em as desde, jsonb_strip_nulls(jsonb_build_object('documento_id', d.id, 'numero', d.numero_doc, 'tipo', d.tipo, 'fiscal_id', d.fiscal_id,
             'pendencia', case when s.situacao = 'PENDENTE' and s.modo = 'MANUAL' then 'PROTOCOLAR_NO_SEI' when s.situacao = 'PENDENTE' then 'AGUARDANDO'
                               when s.situacao = 'EM_BLOCO' then 'ASSINAR_NO_SEI' else s.situacao end,
             'papel', s.papel, 'motivo', coalesce(s.erro, s.motivo_espera), 'desde', s.atualizado_em)) as j
      from public.dfp_sei_documentos s join public.dfp_documentos d on d.id = s.documento_id
     where s.tenant_id = v_me.tenant_id and (s.situacao in ('ERRO', 'INCERTO', 'EM_BLOCO') or (s.situacao = 'PENDENTE' and s.evento_saida_id is null))
       and (v_chefia or d.fiscal_id = v_me.id)
    union all
    select x.criado_em, jsonb_strip_nulls(jsonb_build_object('documento_id', d.id, 'numero', d.numero_doc, 'tipo', d.tipo, 'fiscal_id', d.fiscal_id,
             'pendencia', case x.situacao when 'MANUAL' then 'ANDAMENTO_MANUAL' else x.situacao end, 'comando_id', x.id, 'acao', x.acao,
             'texto', x.dados->>'texto', 'motivo', x.observacao, 'desde', x.criado_em))
      from public.dfp_sei_comandos x join public.dfp_documentos d on d.id = x.documento_id
     where x.tenant_id = v_me.tenant_id and x.situacao in ('MANUAL', 'ERRO', 'INCERTO') and (v_chefia or d.fiscal_id = v_me.id)
    order by 1 limit v_lim) x), '[]'::jsonb);
end $$;

-- importação 1 clique (D7): pede ao SEI os dados de um processo pelo número (sei.processo_consultar → sei.processo_consultado)
create or replace function public.dfp_sei_consultar_processo(p_numero text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); c public.dfp_conectores; v jsonb; v_prot text; q public.dfp_sei_consultas; v_cfg jsonb;
        v_lim integer; v_ev bigint; v_id uuid := gen_random_uuid();
begin
  perform app.exigir_modulo(v_me.tenant_id, 'integracao_sei', 'Integração SEI');
  c := app.sei_conector(v_me.tenant_id);
  if c.id is null or c.modo not in ('PULL', 'DIRETO') then
    raise exception 'DFP: a busca no SEI exige o conector no agente (PULL) ou direto; no modo manual, copie os dados da tela do SEI' using errcode = '22023';
  end if;
  if not app.sei_leitura_liberada(c) then
    raise exception 'DFP: o SEI ainda não está liberado para consulta (Testar e descobrir: teste de contrato do WSDL da instância)' using errcode = '22023';
  end if;
  v := app.sei_numero_valido(v_me.tenant_id, p_numero);
  if not coalesce((v->>'valido')::boolean, false) or coalesce((v->>'legado')::boolean, false) then
    raise exception 'DFP: número de processo SEI inválido: %', coalesce(v->>'motivo', 'número de sistema legado') using errcode = '22023';
  end if;
  v_prot := v->>'normalizado';
  select * into q from public.dfp_sei_consultas x where x.tenant_id = v_me.tenant_id and x.protocolo = v_prot and x.situacao in ('CONCLUIDA', 'NAO_ENCONTRADO')
     and x.respondido_em > now() - interval '10 minutes' order by x.respondido_em desc limit 1;
  if q.id is not null then
    return jsonb_strip_nulls(jsonb_build_object('consulta_id', q.id, 'status', q.situacao, 'protocolo', q.protocolo, 'resultado', q.resultado, 'cache', true));
  end if;
  select * into q from public.dfp_sei_consultas x where x.tenant_id = v_me.tenant_id and x.protocolo = v_prot and x.situacao = 'PENDENTE'
     and x.solicitado_em > now() - interval '2 minutes' order by x.solicitado_em desc limit 1;
  if q.id is not null then
    return jsonb_build_object('consulta_id', q.id, 'status', 'PENDENTE', 'protocolo', q.protocolo, 'reaproveitada', true, 'aguardar_s', 60);
  end if;
  v_cfg := app.sei_cfg(c);
  v_lim := app.cfg_int(v_cfg, 'consulta_limite_hora_usuario', 30, 1, 500);
  if (select count(*) from public.dfp_sei_consultas x where x.tenant_id = v_me.tenant_id and x.solicitado_por = v_me.id
        and x.solicitado_em > now() - interval '1 hour') >= v_lim
     or (select count(*) from public.dfp_sei_consultas x where x.tenant_id = v_me.tenant_id and x.solicitado_em > now() - interval '1 hour') >= v_lim * 10 then
    raise exception 'DFP: limite de buscas no SEI por hora atingido: tente mais tarde' using errcode = '22023';
  end if;
  insert into public.dfp_sei_consultas (id, tenant_id, conector_id, solicitado_por, protocolo) values (v_id, v_me.tenant_id, c.id, v_me.id, v_prot);
  v_ev := app.integracao_enfileirar_conector(c.id, 'sei.processo_consultar', null, c.tenant_id || '::sei.processo_consultar:' || v_id::text,
            jsonb_build_object('schema', 'dfp.sei.processo_consultar/2', 'protocolo', v_prot, 'consulta_id', v_id,
              'id_unidade', app.sei_cfg_id(v_cfg->'unidade_geradora'), 'sigla_sistema', coalesce(v_cfg->>'sigla_sistema', 'DFP'),
              'retornar', jsonb_build_object('assuntos', 'S', 'interessados', 'S', 'observacoes', 'S', 'andamento_geracao', 'S', 'ultimo_andamento', 'S',
                                             'unidades_abertas', 'S', 'relacionados', 'S')));
  if v_ev is null then raise exception 'DFP: a busca não entrou na fila do conector do SEI' using errcode = '22023'; end if;
  update public.dfp_sei_consultas set evento_saida_id = v_ev where id = v_id;
  perform app.auditar('SEI_PROCESSO_CONSULTADO', 'sei_consulta', v_id::text, jsonb_build_object('protocolo', v_prot), v_me.tenant_id);
  return jsonb_build_object('consulta_id', v_id, 'status', 'PENDENTE', 'protocolo', v_prot, 'modo', c.modo, 'aguardar_s', 60,
    'evento_uuid', (select e.evento_uuid from public.dfp_eventos_saida e where e.id = v_ev));
end $$;

create or replace function public.dfp_sei_consulta_resultado(p_consulta_id uuid) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); q public.dfp_sei_consultas;
begin
  select * into q from public.dfp_sei_consultas x where x.id = p_consulta_id and x.tenant_id = v_me.tenant_id;
  if q.id is null or (q.solicitado_por <> v_me.id and v_me.role not in ('coordenador', 'diretor', 'admin')) then
    raise exception 'DFP: consulta não encontrada' using errcode = '42501';
  end if;
  return jsonb_strip_nulls(jsonb_build_object('consulta_id', q.id, 'status', q.situacao, 'protocolo', q.protocolo, 'resultado', q.resultado, 'erro', q.erro,
    'solicitado_em', q.solicitado_em, 'respondido_em', q.respondido_em,
    'aguardar_s', case when q.situacao = 'PENDENTE' then greatest(0, 60 - floor(extract(epoch from now() - q.solicitado_em))::integer) end));
end $$;

-- B7 + §5.4: pedido de assinatura NO SEI só na estratégia gerado_bloco_sei (Tipo G + bloco), uma vez (refeito só depois de
-- erro/descarte); na externo_assinado_dfp o SEI recebe o PDF já assinado com gov.br/ICP. Sem conector v2: fluxo legado
-- (middleware PUSH), agora também idempotente.
create or replace function public.dfp_sei_solicitar_assinatura(p_documento_id text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_cfg jsonb; v_n integer; c public.dfp_conectores;
        sd public.dfp_sei_documentos; e public.dfp_eventos_saida; v_st text;
begin
  perform app.exigir_modulo(v_me.tenant_id, 'campo_core', 'Campo (núcleo)');
  select * into v from public.dfp_documentos d where d.id = p_documento_id and d.tenant_id = v_me.tenant_id;
  if v.id is null then raise exception 'DFP: documento não encontrado'; end if;
  if v.fiscal_id is distinct from v_me.id then raise exception 'DFP: só o fiscal que emitiu envia o documento para assinatura' using errcode = '42501'; end if;
  if v.assinatura_meio is not null then raise exception 'DFP: documento já assinado (%)', v.assinatura_meio; end if;
  if v.status_doc in ('CANCELADO', 'RETIFICADO') then raise exception 'DFP: documento cancelado/retificado'; end if;
  c := app.sei_conector(v_me.tenant_id);
  if c.id is not null then
    v_cfg := app.sei_cfg(c);
    if v_cfg->>'estrategia_assinatura' <> 'gerado_bloco_sei' then
      raise exception 'DFP: assine com gov.br ou ICP-Brasil: o SEI recebe o PDF já assinado (documento externo; não se assina no SEI)' using errcode = '22023';
    end if;
    if c.modo = 'MANUAL' then
      raise exception 'DFP: no modo manual a assinatura no SEI não volta conferida ao DFP: assine com gov.br ou ICP-Brasil' using errcode = '22023';
    end if;
    if not app.sei_escrita_liberada(c) then
      raise exception 'DFP: o envio ao SEI ainda não está liberado (homologação, contrato do WSDL, unidades): assine com gov.br ou ICP-Brasil' using errcode = '22023';
    end if;
    if coalesce((select s.sei_sigla from public.dfp_servidores s where s.id = v_me.id), '') = '' then
      raise exception 'DFP: cadastre a sua sigla de usuário do SEI (Administração › Equipe) antes de pedir a assinatura no SEI' using errcode = '22023';
    end if;
    select * into sd from public.dfp_sei_documentos x where x.documento_id = v.id and x.papel = 'ATO' and x.tipo_sei = 'G' for update;
    if sd.id is not null and sd.situacao not in ('ERRO', 'DESCARTADO') then
      raise exception 'DFP: assinatura no SEI já solicitada (situação: %)', sd.situacao using errcode = '22023';
    end if;
    if sd.id is not null and sd.evento_saida_id is not null then select * into e from public.dfp_eventos_saida x where x.id = sd.evento_saida_id; end if;
    if e.id is not null and e.status in ('REJEITADO', 'DEAD_LETTER') then
      raise exception 'DFP: o pedido anterior foi recusado: use Reenviar/Regerar no painel da integração (Administração › Integrações)' using errcode = '22023';
    end if;
    if sd.id is null then
      insert into public.dfp_sei_documentos (tenant_id, conector_id, documento_id, papel, tipo_sei, modo, situacao)
      values (v.tenant_id, c.id, v.id, 'ATO', 'G', 'AUTOMATICO', 'PENDENTE') returning * into sd;
    else
      update public.dfp_sei_documentos set situacao = 'PENDENTE', evento_saida_id = null, erro = null, abre_processo = false where id = sd.id;
    end if;
    v_st := app.sei_documento_despachar(sd.id);
    if v_st <> 'ENFILEIRADO' then
      raise exception 'DFP: o pedido de assinatura no SEI não pôde ser enviado: %',
        coalesce((select x.motivo_espera from public.dfp_sei_documentos x where x.id = sd.id), v_st) using errcode = '22023';
    end if;
    update public.dfp_documentos set sei_solicitado_em = now() where id = v.id;
    perform app.auditar('ASSINATURA_SEI_SOLICITADA', 'documento', v.id, jsonb_build_object('conector', c.id, 'estrategia', 'gerado_bloco_sei'), v.tenant_id);
    return jsonb_build_object('solicitado', true, 'modo', c.modo, 'estrategia', 'gerado_bloco_sei');
  end if;
  -- legado (2.13): tenants.settings.sei + conector do tipo SEI (middleware PUSH)
  select coalesce(t.settings->'sei', '{}'::jsonb) into v_cfg from public.tenants t where t.slug = v_me.tenant_id;
  if not coalesce((v_cfg->>'ativo')::boolean, false) then
    raise exception 'DFP: assinatura pelo SEI não configurada para este município (Administração → Integrações)' using errcode = '22023';
  end if;
  if v.sei_solicitado_em is not null and exists (select 1 from public.dfp_eventos_saida x where x.entidade_id = v.id
       and x.evento_tipo = 'documento.assinatura_sei_solicitada' and x.status not in ('DEAD_LETTER', 'REJEITADO', 'DESCARTADO')) then
    raise exception 'DFP: assinatura pelo SEI já solicitada em % (aguarde o retorno do SEI)', to_char(v.sei_solicitado_em at time zone app.fuso(v.tenant_id), 'DD/MM/YYYY HH24:MI')
      using errcode = '22023';
  end if;
  insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload)
  select v.tenant_id, k.id, 'documento.assinatura_sei_solicitada', v.id,
         jsonb_build_object('evento', 'documento.assinatura_sei_solicitada', 'tenant_id', v.tenant_id, 'documento_id', v.id,
           'numero', v.numero_doc, 'tipo', v.tipo, 'processo', v.payload->>'processo', 'pdf_path', v.pdf_path,
           'hash_pdf_sha256', v.hash_pdf_sha256, 'fiscal_matricula', v.fiscal_matricula,
           'sei', v_cfg - 'segredo' - 'chave' - 'chave_acesso' - 'identificacao_servico' - 'token' - 'senha')
    from public.dfp_conectores k
   where k.tenant_id = v.tenant_id and k.ativo and upper(k.tipo) in ('SEI', 'PROCESSO_SEI') and (k.sistema = 'GENERICO' or k.modo = 'PUSH');
  get diagnostics v_n = row_count;
  if v_n = 0 then raise exception 'DFP: cadastre e ative o conector do tipo SEI do município' using errcode = '22023'; end if;
  update public.dfp_documentos set sei_solicitado_em = now() where id = v.id;
  perform app.auditar('ASSINATURA_SEI_SOLICITADA', 'documento', v.numero_doc, '{}'::jsonb, v.tenant_id);
  return jsonb_build_object('solicitado', true);
end $$;

-- retorno de assinatura (serviço: sei-direto) — o caminho preferido é o envelope sei.documento_assinado (integracao-retorno)
create or replace function public.dfp_srv_sei_assinatura(p_conector text, p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare c public.dfp_conectores; v_r jsonb;
begin
  select * into c from public.dfp_conectores k where k.id = p_conector;
  if c.id is null or not c.ativo or c.sistema <> 'SEI' or c.modo not in ('PULL', 'DIRETO') then
    raise exception 'DFP: conector SEI inexistente, inativo ou sem retorno automático' using errcode = '42501';
  end if;
  if not app.integracao_tem_modulo(c.tenant_id, 'SEI') then raise exception 'DFP: módulo "Integração SEI" inativo no município' using errcode = '42501'; end if;
  if p is null or jsonb_typeof(p) <> 'object' then raise exception 'DFP: ESQUEMA_INVALIDO: dados da assinatura' using errcode = '22023'; end if;
  v_r := app.sei_assinatura_aplicar(c, coalesce(nullif(p->>'documento_id', ''), p->'entidade'->>'id'), p, 'servico');
  if v_r->>'resultado' = 'REJEITADO' then raise exception 'DFP: %', v_r->>'motivo' using errcode = '22023'; end if;
  return v_r;
end $$;

-- legado (middleware PUSH da 2.13, função sei-retorno antiga): continua só para município SEM conector SEI v2 — com o v2,
-- o retorno exige o conector autenticado e as regras da L-05 (sigla do fiscal, AUTENTICACAO não é autoria)
create or replace function public.dfp_srv_sei_assinatura(p_tenant text, p_documento_id text, p_protocolo text, p_assinante text, p_assinado_em timestamptz)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v public.dfp_documentos;
begin
  if (app.sei_conector(p_tenant)).id is not null then
    raise exception 'DFP: retorno legado desativado: o município usa o conector SEI v2 (envelope sei.documento_assinado, autenticado por conector)' using errcode = '42501';
  end if;
  select * into v from public.dfp_documentos d where d.id = p_documento_id and d.tenant_id = p_tenant;
  if v.id is null then raise exception 'DFP: documento não encontrado'; end if;
  if v.sei_solicitado_em is null then raise exception 'DFP: assinatura pelo SEI não foi solicitada para este documento'; end if;
  if v.assinatura_meio is not null then return jsonb_build_object('assinatura_meio', v.assinatura_meio, 'ja_assinado', true); end if;
  if coalesce(trim(p_protocolo), '') = '' or coalesce(trim(p_assinante), '') = '' then raise exception 'DFP: protocolo e assinante do SEI obrigatórios'; end if;
  if not app.ato_nivel_ok(v.tenant_id) and not app.em_transicao(v.tenant_id) then
    raise exception 'DFP: assinatura pelo SEI sem o decreto do nível mínimo (Lei 14.063/2020, art. 5º) — assine com ICP-Brasil' using errcode = '22023';
  end if;
  update public.dfp_documentos set assinatura_meio = 'SEI', sei_protocolo = left(trim(p_protocolo), 80), assinatura_status = 'VALIDA',
         assinatura_assinante = left(trim(p_assinante), 160), assinatura_data = coalesce(p_assinado_em, now()), assinatura_verificada_em = now(),
         status_doc = case when status_doc = 'EMITIDO' then 'ASSINADO' else status_doc end,
         entrega_situacao = case when entrega_situacao = 'AGUARDANDO_ASSINATURA' then 'PRONTO_PARA_ENTREGA' else entrega_situacao end
   where id = v.id;
  perform app.auditar('ASSINATURA_SEI_REGISTRADA', 'documento', v.numero_doc, jsonb_build_object('protocolo', p_protocolo, 'legado', true), v.tenant_id);
  return jsonb_build_object('assinatura_meio', 'SEI');
end $$;

-- admin: sigla e id de usuário do SEI do servidor (conferência do assinante: L-05)
create or replace function public.dfp_admin_servidor_sei(p_servidor text, p_sigla text, p_id_usuario text default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); s public.dfp_servidores; v_sigla text := nullif(btrim(coalesce(p_sigla, '')), '');
        v_idu text := nullif(btrim(coalesce(p_id_usuario, '')), '');
begin
  if v_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
  perform app.exigir_modulo(v_me.tenant_id, 'integracao_sei', 'Integração SEI');
  select * into s from public.dfp_servidores x where x.id = p_servidor and x.tenant_id = v_me.tenant_id for update;
  if s.id is null then raise exception 'DFP: servidor não encontrado' using errcode = '42501'; end if;
  if v_sigla is not null and v_sigla !~ '^[A-Za-z0-9][A-Za-z0-9._@-]{1,59}$' then
    raise exception 'DFP: sigla do SEI inválida (letras, dígitos, ponto, hífen, sublinhado ou @)' using errcode = '22023';
  end if;
  if v_idu is not null and v_idu !~ '^[0-9]{1,15}$' then raise exception 'DFP: id de usuário do SEI inválido (só dígitos)' using errcode = '22023'; end if;
  if v_sigla is null then v_idu := null; end if;
  begin
    update public.dfp_servidores set sei_sigla = v_sigla, sei_id_usuario = v_idu, updated_at = now() where id = s.id;
  exception when unique_violation then
    raise exception 'DFP: a sigla do SEI % já é de outro servidor do município', v_sigla using errcode = '22023';
  end;
  perform app.auditar('SERVIDOR_SEI_ALTERADO', 'servidor', s.id, jsonb_build_object('sigla_anterior', s.sei_sigla, 'sigla', v_sigla,
    'id_usuario_anterior', s.sei_id_usuario, 'id_usuario', v_idu), v_me.tenant_id);
  return jsonb_build_object('servidor_id', s.id, 'sei_sigla', v_sigla, 'sei_id_usuario', v_idu);
end $$;

-- admin: resultado do "Testar e descobrir" para configurar (S13: só as unidades do órgão do município; IDs nunca copiados
-- entre instâncias) + travas que ainda impedem gravar no SEI
create or replace function public.dfp_admin_sei_descoberta(p_conector text) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); c public.dfp_conectores; dg public.dfp_integracao_diagnosticos; v_un jsonb; v_res jsonb;
begin
  c := app.integracao_conector_do_admin(v_me, p_conector);
  if c.sistema <> 'SEI' then raise exception 'DFP: descoberta só para conector do SEI' using errcode = '22023'; end if;
  select * into dg from public.dfp_integracao_diagnosticos x where x.conector_id = c.id order by x.id desc limit 1;
  v_res := coalesce(dg.resultado, '{}'::jsonb);
  v_un := app.sei_unidades_do_orgao(c);
  return jsonb_strip_nulls(jsonb_build_object(
    'conector_id', c.id, 'modo', c.modo, 'recebido_em', dg.recebido_em, 'versao_sei', v_res->>'versao_sei', 'wsdl_sha256', v_res->>'wsdl_sha256',
    'contrato_ok', v_res->'contrato_ok', 'divergencias', v_res->'divergencias',
    'contrato_verificado_em', c.config->>'contrato_verificado_em', 'homologado_em', c.config->>'homologado_em',
    'orgao_sigla', c.config->'orgao'->>'sigla',
    'unidades_do_orgao', v_un,
    'outras_unidades', case when jsonb_typeof(v_res->'unidades') = 'array' then jsonb_array_length(v_res->'unidades') - coalesce(jsonb_array_length(v_un), 0) end,
    'tipos_procedimento', v_res->'tipos_procedimento', 'series', v_res->'series', 'hipoteses_legais', v_res->'hipoteses_legais',
    'extensoes', v_res->'extensoes', 'usuarios', v_res->'usuarios',
    'feriados', (select jsonb_agg(f) from jsonb_array_elements(case when jsonb_typeof(v_res->'feriados') = 'array' then v_res->'feriados' else '[]'::jsonb end) f),
    'servidores', (select jsonb_agg(jsonb_build_object('id', s.id, 'nome', s.nome, 'matricula', s.matricula, 'sei_sigla', s.sei_sigla) order by s.nome)
                     from public.dfp_servidores s where s.tenant_id = c.tenant_id and s.ativo and not s.sandbox),
    'leitura_liberada', app.sei_leitura_liberada(c),
    'bloqueios_escrita', to_jsonb(app.integracao_bloqueios_operacao(c.id) || app.sei_conferir_config(c))));
end $$;

-- admin: importa os feriados do órgão (listarFeriados da descoberta) para o calendário de prazos do município
create or replace function public.dfp_admin_sei_importar_feriados(p_conector text, p_datas text[] default null) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); c public.dfp_conectores; v_res jsonb; v_novos text[]; v_atuais text[]; v_todos text[]; v_hoje date;
begin
  c := app.integracao_conector_do_admin(v_me, p_conector);
  if c.sistema <> 'SEI' then raise exception 'DFP: feriados do SEI só pelo conector do SEI' using errcode = '22023'; end if;
  select x.resultado into v_res from public.dfp_integracao_diagnosticos x where x.conector_id = c.id and jsonb_typeof(x.resultado->'feriados') = 'array'
   order by x.id desc limit 1;
  if v_res is null then raise exception 'DFP: use Testar e descobrir: a lista de feriados do SEI ainda não foi recebida' using errcode = '22023'; end if;
  v_hoje := app.hoje(c.tenant_id);
  select coalesce(array_agg(distinct dt order by dt), '{}') into v_novos from (
    select case when f->>'data' ~ '^\d{4}-\d{2}-\d{2}$' then f->>'data'
                when f->>'data' ~ '^\d{2}/\d{2}/\d{4}$' then to_char(to_date(f->>'data', 'DD/MM/YYYY'), 'YYYY-MM-DD') end as dt
      from jsonb_array_elements(v_res->'feriados') f) z
   where dt is not null and dt::date >= v_hoje and (p_datas is null or dt = any (p_datas));
  select coalesce(array_agg(x), '{}') into v_atuais from public.tenants t, jsonb_array_elements_text(
    case when jsonb_typeof(t.settings->'prazos'->'feriados') = 'array' then t.settings->'prazos'->'feriados' else '[]'::jsonb end) x where t.slug = c.tenant_id;
  select coalesce(array_agg(distinct x order by x), '{}') into v_todos from unnest(v_atuais || v_novos) x where x ~ '^\d{4}-\d{2}-\d{2}$';
  if cardinality(v_todos) > 80 then
    raise exception 'DFP: o calendário passaria de 80 feriados: retire os antigos em Parâmetros › Prazos antes de importar' using errcode = '22023';
  end if;
  update public.tenants set settings = jsonb_set(coalesce(settings, '{}'::jsonb), '{prazos}',
           (case when jsonb_typeof(settings->'prazos') = 'object' then settings->'prazos' else '{}'::jsonb end) || jsonb_build_object('feriados', to_jsonb(v_todos)))
   where slug = c.tenant_id;
  perform app.auditar('PRAZOS_FERIADOS_IMPORTADOS_SEI', 'conector', c.id, jsonb_build_object('incluidos',
    to_jsonb(array(select x from unnest(v_novos) x where not (x = any (v_atuais)))), 'total', cardinality(v_todos)), c.tenant_id);
  return jsonb_build_object('incluidos', cardinality(array(select x from unnest(v_novos) x where not (x = any (v_atuais)))), 'total', cardinality(v_todos));
end $$;

-- ---------------------------------------------------------------------------------------------- 14. RLS e privilégios
-- catálogo de presets: leitura por qualquer usuário logado (a tela de configuração e o importador)
alter table public.dfp_sei_presets enable row level security;
revoke all on table public.dfp_sei_presets from anon, authenticated;
grant select on table public.dfp_sei_presets to authenticated;
drop policy if exists dfp_sei_presets_ler on public.dfp_sei_presets;
create policy dfp_sei_presets_ler on public.dfp_sei_presets for select to authenticated using (true);

-- modelo do SEI: leitura direta só pela chefia do município com o módulo, fora do ambiente de testes (fiscal: pelas RPCs)
select app.politicas_modulo('dfp_sei_processos', 'integracao_sei', '(select app.eh_chefia())');
select app.politicas_modulo('dfp_sei_processo_documentos', 'integracao_sei', '(select app.eh_chefia())');
select app.politicas_modulo('dfp_sei_documentos', 'integracao_sei', '(select app.eh_chefia())');
select app.politicas_modulo('dfp_sei_comandos', 'integracao_sei', '(select app.eh_chefia())');
-- consultas da importação: só pelas RPCs (resultado do próprio usuário)
alter table public.dfp_sei_consultas enable row level security;
revoke all on table public.dfp_sei_consultas from anon, authenticated;

do $$
declare t text; q text;
begin
  foreach t in array array['dfp_sei_processos', 'dfp_sei_documentos', 'dfp_sei_comandos'] loop
    q := pg_get_serial_sequence('public.' || t, 'id');
    if q is not null then execute format('revoke all on sequence %s from anon, authenticated', q); end if;
  end loop;
end $$;

do $$
declare f text;
begin
  foreach f in array array['app.sei_coerencia()', 'app.sei_normalizar(text)', 'app.sei_mascarar(text)', 'app.sei_numeracao(text)',
      'app.sei_numero_valido(text, text)', 'app.sei_extrair_numero(text, text)', 'app.sei_conector(text)', 'app.sei_cfg(public.dfp_conectores)',
      'app.sei_cfg_id(jsonb)', 'app.sei_cfg_rotulo(jsonb)', 'app.sei_tipo_rotulo(text)', 'app.sei_meio_rotulo(text)', 'app.sei_granularidade(jsonb, text)',
      'app.sei_enviar_desde(public.dfp_conectores)', 'app.sei_leitura_liberada(public.dfp_conectores)', 'app.sei_unidades_do_orgao(public.dfp_conectores)',
      'app.sei_conferir_config(public.dfp_conectores)', 'app.sei_escrita_liberada(public.dfp_conectores)', 'app.validar_config_sei_extra(jsonb)',
      'app.sei_processo_do_documento(text)', 'app.sei_vincular_processo(text, text, text, text, text, jsonb, boolean, text)',
      'app.sei_criacao_em_andamento(text)', 'app.sei_resolver_processo(public.dfp_conectores, public.dfp_documentos)',
      'app.sei_acesso(jsonb, public.dfp_documentos, text)',
      'app.sei_montar_documento(public.dfp_conectores, public.dfp_documentos, text, text, text, text, jsonb, boolean)',
      'app.sei_documento_despachar(bigint)', 'app.sei_documento_registrar(public.dfp_conectores, public.dfp_documentos, text, text, text, text)',
      'app.sei_comando_despachar(bigint)', 'app.sei_comando(public.dfp_conectores, public.dfp_documentos, text, text, text, jsonb)',
      'app.sei_andamento(public.dfp_conectores, public.dfp_documentos, text, text, text)', 'app.sei_liberar(text, integer)',
      'app.sei_sincronizar(text)', 'app.sei_sincronizar_seguro(text)', 'app.sei_enfileirar(public.dfp_documentos, text, jsonb)',
      'app.documentos_sei()', 'app.sei_gatilho_documento()', 'app.conectores_sei_isolamento()', 'app.conectores_segredos_sei_chave()',
      'app.sei_dt(text, text)', 'app.sei_verificar(public.dfp_conectores, text, text, text, jsonb, text)',
      'app.sei_assinatura_aplicar(public.dfp_conectores, text, jsonb, text)', 'app.sei_minimizar_consulta(jsonb)',
      'app.sei_aplicar_descoberta(public.dfp_conectores, jsonb)', 'app.sei_informar(public.dfp_conectores, text, text, jsonb, text)',
      'app.integracao_aplicar_sei(text, text, text, jsonb)', 'app.integracao_regerar_payload_sei(public.dfp_eventos_saida)',
      'app.integracao_evento_descartado_sei(public.dfp_eventos_saida, text)',
      'app.integracao_resolver_pendencia_sei(public.dfp_integracao_pendencias, text, jsonb)', 'app.sei_rotina(text)',
      'app.sei_protocolo_do_documento(text)', 'app.sei_peticao_pendente(public.dfp_documentos)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
  foreach f in array array['public.dfp_srv_sei_assinatura(text, jsonb)', 'public.dfp_srv_sei_assinatura(text, text, text, text, timestamptz)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
  foreach f in array array['public.dfp_sei_validar_numero(text)', 'public.dfp_sei_capacidades()', 'public.dfp_sei_informar_processo(text, text, jsonb)',
      'public.dfp_sei_pacote(text)', 'public.dfp_sei_manual_concluir(bigint, text)', 'public.dfp_sei_documento(text)', 'public.dfp_sei_pendentes(integer)',
      'public.dfp_sei_consultar_processo(text)', 'public.dfp_sei_consulta_resultado(uuid)', 'public.dfp_sei_solicitar_assinatura(text)',
      'public.dfp_admin_servidor_sei(text, text, text)', 'public.dfp_admin_sei_descoberta(text)', 'public.dfp_admin_sei_importar_feriados(text, text[])'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
end $$;

-- tabelas novas com a trava do ambiente de testes (o usuário sandbox não grava)
select app.instalar_trava_sandbox();

notify pgrst, 'reload schema';
