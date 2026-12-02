-- =============================================================================
-- DFP Campo - pacote de integração com o e-Cidade (DBSeller)
-- Arquivo: agente/sql/dfp_integracao_ecidade.sql          versão do pacote 1.0.0
--
-- O QUE É
--   Esquema próprio "dfp_integracao", instalado pelo DBA no banco do e-Cidade do
--   município. O agente do DFP (dfp-agente, modelo pull) só executa as funções
--   públicas deste esquema (papel dfp_agente, só EXECUTE - ver papeis.sql).
--   Nenhuma tabela do e-Cidade é lida ou gravada pelo agente diretamente.
--
-- COMO O LANÇAMENTO É FEITO
--   Modo DIVERSOS (padrão): a mesma sequência da tela oficial
--   "Diversos > Inclusão" (dvr3_diversos005.php): nextval('numpref_k03_numpre_seq')
--   -> INSERT diversos -> arreinscr/arrematric (se a origem for inscrição ou
--   matrícula) -> fc_geraarrecad(7, numpre, true, 2) -> sucesso só se o retorno
--   começar com '9'. Tudo numa transação; qualquer falha desfaz tudo.
--   Modo AUTO_FISCAL_LEGADO (opcional): auto no módulo Fiscal + fc_autodeinfracao.
--
-- SEGURANÇA (CRITICA.md E1, E2, E7, E13, E14)
--   * Dono das funções: papel NÃO superusuário dfp_integracao_dono (nologin).
--   * search_path FIXO em toda função (a lista de esquemas do banco, sem "$user",
--     com pg_temp por último) - impede sequestro por tabela temporária.
--   * Nenhum EXECUTE para PUBLIC; o agente recebe EXECUTE só nas funções da API.
--   * Fronteira de confiança: dfp_integracao.parametro (gravada pelo DBA com
--     fc_configurar). Instituição, usuário, departamento, procedências e teto de
--     valor vêm SÓ daqui; o DFP manda os mesmos valores apenas para conferência.
--   * Nenhum SQL dinâmico com texto vindo do DFP; textos livres são saneados por
--     lista fechada antes de gravar (o e-Cidade interpola dv05_obs em SQL).
--
-- INSTALAÇÃO (superusuário ou dono do banco do e-Cidade; idempotente):
--     psql -d <banco_ecidade> -v ON_ERROR_STOP=1 -f dfp_integracao_ecidade.sql
--     psql -d <banco_ecidade> -v ON_ERROR_STOP=1 -v senha_agente="..." -f papeis.sql
--     select dfp_integracao.fc_configurar('{"tenant_id":"...","instit":1,...}');
--     select dfp_integracao.fc_diagnostico('{}');
--   Reinstale (mesmo comando) depois de cada atualização do e-Cidade: a lista de
--   esquemas do search_path fixo é relida do banco.
--
-- API (papel dfp_agente; uma chamada por transação; todas devolvem jsonb):
--   fc_versao() -> text '1.0.0' (o agente exige o mesmo número maior)
--   fc_implantar_documento(envelope auto.definitivo | auto.simular [+ "execucao":{"dry_run":bool}])
--       -> {ok:true, evento:'ecidade.debito_lancado'|'ecidade.lancamento_simulado', simulado, dados:{modo, numpre,
--           numpar:[1], numtot:1, coddiver, codauto, numcgm, origem, inscr, matric, receita, tipo_debito, historico,
--           valor_lancado, vencimento, data_lancamento, exercicio, cgm_criado, ja_existia, avisos[]}}
--        | {ok:false, evento:'ecidade.lancamento_rejeitado', dados:{codigo, mensagem, campo?, detalhe?, definitivo}}
--   fc_cancelar_documento(envelope auto.cancelamento_solicitado [+ execucao.dry_run])
--       -> ecidade.debito_cancelado {numpre, cancdebitos, data, motivo, versao_constituicao, ja_existia}
--        | ecidade.cancelamento_rejeitado {codigo, mensagem, definitivo}
--   fc_situacao_debito(numpre, coddiver default null, codauto default null)
--       -> ecidade.situacao_atualizada {numpre, situacao, motivo_extincao?, bloqueado, pagamento?, parcelamento?,
--          cobranca_adm?, divida?, cda?, execucao?, valor_atualizado?, cadeia[], avisos[], pendencias[]}
--        | ecidade.situacao_rejeitada {codigo: NAO_ENCONTRADO|CONFIG_AUSENTE}
--   fc_varrer_situacoes(limite) -> setof {evento, tenant_id, documento_id, versao, numpre, versao_externa,
--          chave_idempotencia, dados} (só o que mudou)
--   fc_reconciliar(envelope ecidade.reconciliacao_solicitada) -> ecidade.reconciliacao_resultado {data, total, divergencias[]}
--   fc_verificar_contribuinte(envelope contribuinte.verificar) -> ecidade.contribuinte_verificado {situacao, numcgm?, ...}
--   fc_vincular_lancamento_manual(envelope ecidade.vinculo_manual_solicitado) -> como fc_situacao_debito
--   fc_diagnostico({fingerprints_aprovados}) -> ecidade.diagnostico {ok, falhas[], avisos[], ...}
-- Erros transitórios (classes 08, 40, 53, 57, 58, 55P03) NÃO viram rejeição: o
-- PostgreSQL devolve o erro e o agente repete. Texto fora do Latin-1 é recusado
-- pelo próprio PostgreSQL na conversão (SQLSTATE 22P05): o agente devolve
-- CARACTERE_INVALIDO. A sessão do e-Cidade (fc_putsession) é limpa ao fim de
-- cada chamada: DISCARD ALL não é necessário.
-- Configuração (só o DBA): fc_configurar(jsonb). Ver o comentário da função.
--
-- REGRAS DE CÓDIGO
--   * Este arquivo não usa barra invertida em literais (o e-Cidade roda com
--     standard_conforming_strings = off); expressões regulares só com classes
--     [[:space:]], [0-9] etc.
--   * Nomes do e-Cidade sempre qualificados (caixa.arrecad, public.fc_geraarrecad).
-- =============================================================================

begin;
set local client_min_messages = warning;

-- -----------------------------------------------------------------------------
-- 0. Pré-condições: é mesmo um banco do e-Cidade?
-- -----------------------------------------------------------------------------
do $pre$
begin
  if to_regclass('caixa.arrecad') is null or to_regclass('diversos.diversos') is null
     or to_regprocedure('public.fc_geraarrecad(integer,integer,boolean,integer,boolean)') is null then
    raise exception 'dfp_integracao: este banco não parece ser do e-Cidade (caixa.arrecad, diversos.diversos ou fc_geraarrecad ausentes)';
  end if;
  if current_setting('server_version_num')::int < 90500 then
    raise exception 'dfp_integracao: PostgreSQL 9.5 ou superior é obrigatório (jsonb, ON CONFLICT)';
  end if;
end $pre$;

-- -----------------------------------------------------------------------------
-- 1. Papel dono (não superusuário) e privilégios mínimos sobre o e-Cidade
-- -----------------------------------------------------------------------------
do $dono$
begin
  if not exists (select 1 from pg_roles where rolname = 'dfp_integracao_dono') then
    create role dfp_integracao_dono nologin nosuperuser nocreatedb nocreaterole noinherit noreplication;
  end if;
  -- se alguém tiver promovido o papel, rebaixa (E1)
  alter role dfp_integracao_dono nologin nosuperuser nocreatedb nocreaterole noinherit noreplication;
  if exists (select 1 from pg_roles where rolname = 'dfp_integracao_dono' and rolbypassrls) then
    execute 'alter role dfp_integracao_dono nobypassrls';
  end if;
end $dono$;

-- Privilégios do dono. A lista foi levantada pela análise estática das PLs e
-- gatilhos oficiais alcançados pelo pacote (fc_privilegios_necessarios, abaixo)
-- e confirmada pelos testes E01-E37 executados com este papel no dump oficial e
-- na variante 2024. Objetos inexistentes na versão do município são ignorados;
-- o diagnóstico lista o que faltar (PRIVILEGIO_FALTANDO) com o GRANT pronto.
do $grants$
declare
  r record;
  v_sql text;
begin
  -- esquemas (USAGE)
  for r in select n.nspname from pg_namespace n
            where n.nspname in ('public','caixa','diversos','divida','protocolo','configuracoes','issqn',
                                'cadastro','juridico','fiscal','arrecadacao','inflatores','patrimonio')
  loop
    execute format('grant usage on schema %I to dfp_integracao_dono', r.nspname);
  end loop;

  -- SELECT (leitura de configuração e de situação)
  for r in select * from (values
      ('caixa','arrecad'),('caixa','arreold'),('caixa','arrecant'),('caixa','arrepaga'),('caixa','arreprescr'),
      ('caixa','arreinscr'),('caixa','arrematric'),('caixa','arrenumcgm'),('caixa','arreinstit'),('caixa','arrehist'),
      ('caixa','arretipo'),('caixa','cadtipo'),('caixa','tabrec'),('caixa','tabrecjm'),('caixa','tabrecregrasjm'),
      ('caixa','histcalc'),('caixa','numpref'),('caixa','cancdebitos'),('caixa','cancdebitosreg'),
      ('caixa','cancdebitosproc'),('caixa','cancdebitosprocreg'),('caixa','cancdebitostipo'),
      ('caixa','recibopaga'),('caixa','reciboregistra'),('caixa','recibobarpix'),('caixa','arreidret'),
      ('caixa','arreauto'),('caixa','vinculoreceitaprocedencia'),('caixa','prescricao'),('caixa','disbanco'),
      ('caixa','cornump'),('caixa','abatimento'),('caixa','abatimentoarreckey'),('caixa','arreckey'),
      ('caixa','declaracaoquitacao'),('caixa','declaracaoquitacaomatric'),('caixa','declaracaoquitacaoinscr'),
      ('caixa','declaracaoquitacaocgm'),('caixa','informacaodebito'),('caixa','tabrecarretipo'),
      ('arrecadacao','arresusp'),('arrecadacao','suspensao'),('arrecadacao','numprebloqpag'),
      ('arrecadacao','arrecadcompos'),('arrecadacao','declaracaoquitacao'),('arrecadacao','declaracaoquitacaomatric'),
      ('arrecadacao','declaracaoquitacaoinscr'),('arrecadacao','declaracaoquitacaocgm'),
      ('arrecadacao','informacaodebito'),('arrecadacao','abatimento'),('arrecadacao','abatimentoarreckey'),
      ('arrecadacao','arreckey'),
      ('diversos','diversos'),('diversos','procdiver'),('diversos','diverimportaold'),
      ('divida','divida'),('divida','divold'),('divida','proced'),('divida','procedparag'),('divida','pardiv'),
      ('divida','certid'),('divida','certdiv'),('divida','certter'),('divida','termo'),('divida','termodiver'),
      ('divida','termodiv'),('divida','termoini'),('divida','termoreparc'),
      ('juridico','inicial'),('juridico','inicialnumpre'),('juridico','inicialcert'),('juridico','inicialmov'),
      ('juridico','processoforo'),('juridico','processoforoinicial'),
      ('protocolo','cgm'),('protocolo','db_cgmcpf'),('protocolo','db_cgmcgc'),('protocolo','cgmfisico'),
      ('protocolo','cgmjuridico'),('protocolo','cgmtipoempresa'),('protocolo','cgmcorreto'),('protocolo','cgmerrado'),
      ('protocolo','cgm_campos_obrigatorios'),('protocolo','db_cgmruas'),('protocolo','db_cgmbairro'),
      ('protocolo','personacgm'),('configuracoes','tipoempresa'),('protocolo','cgmalt'),
      ('configuracoes','db_config'),('configuracoes','db_usuarios'),('configuracoes','db_depart'),
      ('configuracoes','cadendermunicipio'),('configuracoes','cadendermunicipiosistema'),
      ('configuracoes','cadenderestado'),('configuracoes','cadenderpais'),('configuracoes','cadenderparam'),
      ('configuracoes','cadenderbairro'),('configuracoes','cadenderrua'),('configuracoes','cadenderbairrocadenderrua'),
      ('configuracoes','cadenderlocal'),('configuracoes','endereco'),('configuracoes','cadenderruaruastipo'),
      ('configuracoes','db_itensmenu'),('configuracoes','db_sysmodulo'),('configuracoes','db_logsacessa'),
      ('configuracoes','db_sysarquivo'),('configuracoes','db_sysarqmod'),('configuracoes','db_syscampo'),
      ('configuracoes','db_auditoria_migracao_depara_codarq_codmod_id_modulo'),
      ('issqn','issbase'),('issqn','cissqn'),('issqn','socios'),('issqn','issbaseintegracaoexterna'),
      ('cadastro','iptubase'),('cadastro','ruas'),('cadastro','bairro'),('cadastro','propri'),('cadastro','promitente'),
      ('inflatores','infla'),
      ('fiscal','auto'),('fiscal','autonumpre'),('fiscal','autotipo'),('fiscal','autotipobaixa'),
      ('fiscal','autotipobaixaproc'),('fiscal','autocgm'),('fiscal','autoinscr'),('fiscal','automatric'),
      ('fiscal','autosanitario'),('fiscal','autofiscal'),('fiscal','autorec'),('fiscal','autolocal'),
      ('fiscal','autoexec'),('fiscal','autolevanta'),('fiscal','fiscalproc'),('fiscal','fiscalprocrec'),
      ('fiscal','parfiscal'),('fiscal','tipofiscaliza'),('fiscal','tipoandam'),('fiscal','fandam'),
      ('fiscal','fiscalinscr'),('fiscal','fiscalmatric'),('fiscal','fiscalcgm'),('fiscal','sanitario'),
      ('fiscal','levanta'),('fiscal','levvalor'),('fiscal','fiscal'),('fiscal','autoandam'),('fiscal','autoultandam'),
      ('caixa','arreoldcalc'),('caixa','arrevenc'),('caixa','calend'),('caixa','db_reciboweb'),('caixa','recibo'),
      ('caixa','recibounica'),('caixa','tabrecjmmulta'),('configuracoes','db_plugin'),('inflatores','inflan'),
      ('issqn','issvar'),('issqn','issvarlev'),('patrimonio','cgmendereco'),
      ('public','migrations')
    ) t(s, t)
  loop
    if to_regclass(format('%I.%I', r.s, r.t)) is not null then
      execute format('grant select on table %I.%I to dfp_integracao_dono', r.s, r.t);
    end if;
  end loop;

  -- INSERT (o que o fluxo oficial grava)
  for r in select * from (values
      ('diversos','diversos'),('caixa','arrecad'),('caixa','arreold'),('caixa','arrecant'),('caixa','arreinscr'),
      ('caixa','arrematric'),('caixa','arrenumcgm'),('caixa','arreinstit'),('caixa','arrehist'),
      ('caixa','cancdebitos'),('caixa','cancdebitosreg'),('caixa','cancdebitosproc'),('caixa','cancdebitosprocreg'),
      ('caixa','arreauto'),('caixa','informacaodebito'),('arrecadacao','informacaodebito'),
      ('caixa','declaracaoquitacaocancelamento'),('arrecadacao','declaracaoquitacaocancelamento'),
      ('juridico','inicialmov'),
      ('protocolo','cgm'),('protocolo','db_cgmcpf'),('protocolo','db_cgmcgc'),('protocolo','cgmfisico'),
      ('protocolo','cgmjuridico'),('protocolo','cgmtipoempresa'),('protocolo','db_cgmruas'),('protocolo','db_cgmbairro'),
      ('protocolo','personacgm'),('protocolo','cgmendereco'),('patrimonio','cgmendereco'),('caixa','arreoldcalc'),
      ('configuracoes','cadendermunicipio'),('configuracoes','cadendermunicipiosistema'),
      ('configuracoes','cadenderbairro'),('configuracoes','cadenderrua'),('configuracoes','cadenderbairrocadenderrua'),
      ('configuracoes','cadenderlocal'),('configuracoes','endereco'),('configuracoes','cadenderruaruastipo'),
      ('configuracoes','db_acount'),('configuracoes','db_acountkey'),
      ('configuracoes','db_acountacesso'),
      ('fiscal','auto'),('fiscal','autonumpre'),('fiscal','autotipo'),('fiscal','autocgm'),('fiscal','autoinscr'),
      ('fiscal','autorec'),('fiscal','autolocal'),('fiscal','autoexec'),('fiscal','fandam'),('fiscal','autoandam'),
      ('fiscal','autoultandam'),('fiscal','autousu'),('fiscal','fandamusu'),('fiscal','autotipobaixa'),
      ('fiscal','autotipobaixaproc')
    ) t(s, t)
  loop
    if to_regclass(format('%I.%I', r.s, r.t)) is not null then
      execute format('grant insert on table %I.%I to dfp_integracao_dono', r.s, r.t);
    end if;
  end loop;

  -- UPDATE / DELETE: só onde as PLs e gatilhos oficiais o fazem
  for r in select * from (values
      ('caixa','arrecad','update, delete'),       -- fc_geraarrecad (recalcular), cancelamento (incluir_arrecant)
      ('caixa','arreinscr','update, delete'),     -- fc_arrecad_inc "toca" arreinscr; fc_autodeinfracao_geradebito
      ('caixa','arrematric','update, delete'),    -- idem
      ('caixa','arrenumcgm','delete'),            -- fc_arrematric_arreinscr reconstrói o arrenumcgm
      ('caixa','arrehist','delete'),              -- tela do auto: delete+insert do histórico
      ('diversos','diversos','update'),           -- fc_geraarrecad com numpre novo
      ('caixa','declaracaoquitacao','update'),    -- fc_arrecad_after_inc cancela declaração de quitação
      ('arrecadacao','declaracaoquitacao','update'),
      ('juridico','inicial','update'),            -- fc_arrecad_exc (inicial quitada)
      ('fiscal','autoultandam','delete'),
      ('protocolo','personacgm','delete'),
      ('caixa','arreoldcalc','delete'),           -- fc_arreoldcalc_atu (gatilho de arreold)
      ('patrimonio','cgmendereco','delete'),      -- fc_cgmendereco_incalt (endereço estruturado do CGM)
      ('configuracoes','endereco','update'),      -- idem
      ('caixa','informacaodebito','update'),      -- fc_arrecad_informacaodebito
      ('arrecadacao','informacaodebito','update')
    ) t(s, t, p)
  loop
    if to_regclass(format('%I.%I', r.s, r.t)) is not null then
      execute format('grant %s on table %I.%I to dfp_integracao_dono', r.p, r.s, r.t);
    end if;
  end loop;

  -- sequências (nextval)
  for r in select * from (values
      ('caixa','numpref_k03_numpre_seq'),('diversos','diversos_dv05_coddiver_seq'),('caixa','arrehist_k00_idhist_seq'),
      ('caixa','cancdebitos_k20_codigo_seq'),('caixa','cancdebitosreg_k21_sequencia_seq'),
      ('caixa','cancdebitosproc_k23_codigo_seq'),('caixa','cancdebitosprocreg_k24_sequencia_seq'),
      ('protocolo','cgm_z01_numcgm_seq'),('protocolo','cgmfisico_z04_sequencial_seq'),
      ('protocolo','cgmjuridico_z08_sequencial_seq'),('protocolo','cgmtipoempresa_z03_sequencial_seq'),
      ('protocolo','personacgm_z12_sequencial_seq'),('protocolo','personacgm_p121_sequencial_seq'),('protocolo','cgmendereco_z07_sequencial_seq'),
      ('configuracoes','db_acount_id_acount_seq'),
      ('configuracoes','cadendermunicipio_db72_sequencial_seq'),('configuracoes','cadendermunicipiosistema_db125_sequencial_seq'),
      ('configuracoes','cadenderbairro_db73_sequencial_seq'),('configuracoes','cadenderrua_db74_sequencial_seq'),
      ('configuracoes','cadenderbairrocadenderrua_db87_sequencial_seq'),('configuracoes','cadenderlocal_db75_sequencial_seq'),
      ('configuracoes','endereco_db76_sequencial_seq'),('configuracoes','cadenderruaruastipo_db85_sequencial_seq'),
      ('caixa','informacaodebito_k163_sequencial_seq'),('arrecadacao','informacaodebito_k163_sequencial_seq'),
      ('caixa','declaracaoquitacaocancelamento_ar32_sequencial_seq'),
      ('arrecadacao','declaracaoquitacaocancelamento_ar32_sequencial_seq'),
      ('juridico','inicialmov_v56_codmov_seq'),('caixa','arreoldcalc_k00_arreoldcalc_seq'),
      ('patrimonio','cgmendereco_z07_sequencial_seq'),
      ('fiscal','auto_y50_codauto_seq'),('fiscal','autotipo_y59_codigo_seq'),('fiscal','fandam_y39_codandam_seq'),
      ('fiscal','autotipobaixaproc_y87_baixaproc_seq')
    ) t(s, q)
  loop
    if to_regclass(format('%I.%I', r.s, r.q)) is not null then
      execute format('grant usage, select on sequence %I.%I to dfp_integracao_dono', r.s, r.q);
    end if;
  end loop;

  -- funções oficiais chamadas (no PostgreSQL funções nascem com EXECUTE para
  -- PUBLIC; o GRANT explícito cobre bancos onde o DBA revogou)
  for r in select p.oid::regprocedure as f from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public'
              and p.proname in ('fc_startsession','fc_putsession','fc_getsession','fc_sessionname','fc_geraarrecad',
                                'fc_digito','fc_vencimento','fc_statusdebitos','fc_calcula','fc_cgmcorreto',
                                'fc_verifica_abatimento','fc_autodeinfracao','fc_autodeinfracao_getprocedencias',
                                'fc_arrematric_arreinscr','fc_debug')
  loop
    execute format('grant execute on function %s to dfp_integracao_dono', r.f);
  end loop;
end $grants$;

-- -----------------------------------------------------------------------------
-- 2. Esquema e tabelas próprias
-- -----------------------------------------------------------------------------
create schema if not exists dfp_integracao;
revoke all on schema dfp_integracao from public;

-- Fronteira de confiança (E2): gravada pelo DBA com dfp_integracao.fc_configurar.
create table if not exists dfp_integracao.parametro (
  chave         text primary key,
  valor         jsonb not null,
  atualizado_em timestamptz not null default now(),
  atualizado_por text not null default session_user
);

-- Vínculo documento do DFP <-> débito do e-Cidade (idempotência, camada 3).
create table if not exists dfp_integracao.vinculo (
  id                 bigserial primary key,
  tenant_id          text not null,
  documento_id       text not null,
  versao             smallint not null,
  chave_idempotencia text not null unique,
  evento_uuid        uuid,
  modo               text not null check (modo in ('DIVERSOS','AUTO_FISCAL_LEGADO','MANUAL')),
  instit             integer not null,
  numcgm             integer not null,
  origem             text not null check (origem in ('CGM','INSCRICAO','MATRICULA')),
  inscr              integer,
  matric             integer,
  coddiver           integer,
  codauto            integer,
  numpre             integer not null unique,
  procdiver          integer,
  receita            integer,
  tipo_debito        integer,
  historico          integer,
  valor              numeric(14,2) not null,
  vencimento         date not null,
  data_lancamento    date not null,
  texto_obs          text,
  dados_retorno      jsonb not null default '{}'::jsonb,
  ativo              boolean not null default true,
  situacao           text not null default 'LANCADO',
  situacao_detalhe   jsonb,
  situacao_hash      text,
  versao_externa     bigint not null default 1,
  verificado_em      timestamptz,
  cancelado_em       timestamptz,
  cancdebitos        bigint,
  criado_em          timestamptz not null default now(),
  atualizado_em      timestamptz not null default now(),
  unique (tenant_id, documento_id, versao)
);
create index if not exists vinculo_documento_ix on dfp_integracao.vinculo (tenant_id, documento_id);
create index if not exists vinculo_varredura_ix on dfp_integracao.vinculo (verificado_em nulls first) where ativo;

-- Espelho servidor da idempotência por evento (cancelamento, vínculo manual).
create table if not exists dfp_integracao.evento_processado (
  evento_uuid        uuid primary key,
  chave_idempotencia text not null,
  tipo               text not null,
  processado_em      timestamptz not null default now(),
  resultado          jsonb not null
);
create unique index if not exists evento_processado_chave_ux on dfp_integracao.evento_processado (chave_idempotencia);

-- Trilha de cada chamada (E2: quem, quando, documento consultado; limite por hora).
create table if not exists dfp_integracao.consulta_log (
  id            bigserial primary key,
  em            timestamptz not null default now(),
  funcao        text not null,
  evento_uuid   uuid,
  chave         text,
  documento_id  text,
  documento     text,               -- CPF/CNPJ consultado (só dígitos), quando houver
  resultado     text not null,      -- OK | REJEITADO | SIMULADO | JA_EXISTIA | ERRO
  codigo        text,
  usuario       text not null default session_user,
  aplicacao     text default current_setting('application_name', true)
);
create index if not exists consulta_log_funcao_em_ix on dfp_integracao.consulta_log (funcao, em);

-- -----------------------------------------------------------------------------
-- 3. Utilitários internos (não expostos ao agente)
-- -----------------------------------------------------------------------------

create or replace function dfp_integracao.fc_versao()
returns text language sql immutable security definer set search_path = pg_catalog, pg_temp
as $f$ select '1.0.0'::text $f$;

-- Erro de negócio: SQLSTATE próprio DF001 com JSON {codigo, mensagem, campo, detalhe}.
create or replace function dfp_integracao.fc_erro(p_codigo text, p_mensagem text, p_campo text default null, p_detalhe jsonb default null)
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
begin
  raise exception using errcode = 'DF001',
    message = jsonb_build_object('codigo', p_codigo, 'mensagem', p_mensagem, 'campo', p_campo, 'detalhe', p_detalhe)::text;
end $f$;

-- Códigos que se resolvem sozinhos com nova tentativa (os demais exigem ação humana).
create or replace function dfp_integracao.fc_codigo_definitivo(p_codigo text)
returns boolean language sql immutable security definer set search_path = pg_catalog, pg_temp
as $f$ select coalesce(p_codigo, '') not in ('LIMITE_CONSULTAS', 'LANCAMENTO_EM_ANDAMENTO') $f$;

create or replace function dfp_integracao.fc_rejeicao(p_evento text, p_codigo text, p_mensagem text, p_campo text default null, p_detalhe jsonb default null)
returns jsonb language sql immutable security definer set search_path = pg_catalog, pg_temp
as $f$
  select jsonb_build_object('ok', false, 'evento', p_evento,
           'dados', jsonb_strip_nulls(jsonb_build_object('codigo', p_codigo, 'mensagem', p_mensagem, 'campo', p_campo,
                     'detalhe', p_detalhe, 'definitivo', dfp_integracao.fc_codigo_definitivo(p_codigo))))
$f$;

-- Parâmetros do DBA (E2). Devolve {} se nada foi configurado.
create or replace function dfp_integracao.fc_parametros()
returns jsonb language sql stable security definer set search_path = pg_catalog, pg_temp
as $f$ select coalesce(jsonb_object_agg(chave, valor), '{}'::jsonb) from dfp_integracao.parametro $f$;

-- Relógio. O desvio de teste (dfp_integracao.agora_teste) só vale se o DBA ligar
-- "relogio_de_teste_permitido" (nunca em produção); o agente não grava parametro.
create or replace function dfp_integracao.fc_agora()
returns timestamptz language plpgsql stable security definer set search_path = pg_catalog, pg_temp
as $f$
declare v text;
begin
  if coalesce((select (valor #>> '{}')::boolean from dfp_integracao.parametro where chave = 'relogio_de_teste_permitido'), false) then
    v := nullif(current_setting('dfp_integracao.agora_teste', true), '');
    if v is not null then
      return v::timestamptz;
    end if;
  end if;
  return now();
end $f$;

create or replace function dfp_integracao.fc_fuso()
returns text language sql stable security definer set search_path = pg_catalog, pg_temp
as $f$ select coalesce((select valor #>> '{}' from dfp_integracao.parametro where chave = 'fuso'), 'America/Sao_Paulo') $f$;

-- Data e hora locais do município (E15): nunca o current_date do servidor.
create or replace function dfp_integracao.fc_hoje()
returns date language sql stable security definer set search_path = pg_catalog, pg_temp
as $f$ select (dfp_integracao.fc_agora() at time zone dfp_integracao.fc_fuso())::date $f$;

create or replace function dfp_integracao.fc_hora()
returns text language sql stable security definer set search_path = pg_catalog, pg_temp
as $f$ select to_char(dfp_integracao.fc_agora() at time zone dfp_integracao.fc_fuso(), 'HH24:MI') $f$;

-- Maiúsculas com acento (o cluster do e-Cidade costuma usar LC_CTYPE=C).
create or replace function dfp_integracao.fc_maiuscula(p text)
returns text language sql immutable security definer set search_path = pg_catalog, pg_temp
as $f$ select upper(translate(coalesce(p, ''), 'áàâãäéèêëíìîïóòôõöúùûüçñý', 'ÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇÑÝ')) $f$;

-- Saneamento por LISTA FECHADA (E7). O e-Cidade interpola dv05_obs, histórico e
-- nomes em SQL montado no PHP com standard_conforming_strings=off: barra
-- invertida e aspas viram injeção de segunda ordem. Permitidos: letras ASCII e
-- Latin-1 acentuadas, dígitos, espaço e . , ; : / ( ) # º ª ° · _ -
-- p_nome = true também permite o apóstrofo (D'ÁVILA) e o "&" de razões sociais.
create or replace function dfp_integracao.fc_saneia(p text, p_nome boolean default false, p_max integer default null)
returns text language plpgsql immutable security definer set search_path = pg_catalog, pg_temp
as $f$
declare v text := coalesce(p, '');
begin
  if p_nome then
    v := regexp_replace(v, '[^A-Za-z0-9ÀÁÂÃÄÅÆÇÈÉÊËÌÍÎÏÐÑÒÓÔÕÖØÙÚÛÜÝÞßàáâãäåæçèéêëìíîïðñòóôõöøùúûüýþÿ .,;:/()#ºª°·&''-]', ' ', 'g');
    -- apóstrofo só entre letras (D'ÁVILA); qualquer outro vira espaço
    v := regexp_replace(v, '(?<![A-Za-zÀ-ÖØ-öø-ÿ])''|''(?![A-Za-zÀ-ÖØ-öø-ÿ])', ' ', 'g');
  else
    v := regexp_replace(v, '[^A-Za-z0-9ÀÁÂÃÄÅÆÇÈÉÊËÌÍÎÏÐÑÒÓÔÕÖØÙÚÛÜÝÞßàáâãäåæçèéêëìíîïðñòóôõöøùúûüýþÿ .,;:/()#ºª°·_-]', ' ', 'g');
  end if;
  v := btrim(regexp_replace(v, '[[:space:]]+', ' ', 'g'));
  if p_max is not null and length(v) > p_max then
    v := rtrim(left(v, p_max));
  end if;
  return v;
end $f$;

-- Validação de CPF/CNPJ (só numérico; o e-Cidade não suporta CNPJ alfanumérico).
create or replace function dfp_integracao.fc_doc_valido(p_doc text)
returns boolean language plpgsql immutable security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  d text := regexp_replace(coalesce(p_doc, ''), '[^0-9]', '', 'g');
  s int; r int; i int; dv1 int; dv2 int;
  w1 int[] := array[5,4,3,2,9,8,7,6,5,4,3,2];
  w2 int[] := array[6,5,4,3,2,9,8,7,6,5,4,3,2];
begin
  if coalesce(p_doc, '') ~ '[A-Za-z]' then return false; end if;
  if length(d) not in (11, 14) or d = repeat(substr(d, 1, 1), length(d)) then return false; end if;
  if length(d) = 11 then
    s := 0; for i in 1..9 loop s := s + substr(d, i, 1)::int * (11 - i); end loop;
    r := s % 11; dv1 := case when r < 2 then 0 else 11 - r end;
    s := 0; for i in 1..10 loop s := s + substr(d, i, 1)::int * (12 - i); end loop;
    r := s % 11; dv2 := case when r < 2 then 0 else 11 - r end;
    return substr(d, 10, 1)::int = dv1 and substr(d, 11, 1)::int = dv2;
  end if;
  s := 0; for i in 1..12 loop s := s + substr(d, i, 1)::int * w1[i]; end loop;
  r := s % 11; dv1 := case when r < 2 then 0 else 11 - r end;
  s := 0; for i in 1..13 loop s := s + substr(d, i, 1)::int * w2[i]; end loop;
  r := s % 11; dv2 := case when r < 2 then 0 else 11 - r end;
  return substr(d, 13, 1)::int = dv1 and substr(d, 14, 1)::int = dv2;
end $f$;

-- Nome para z01_nome (varchar(40)): abrevia termos usuais de razão social antes
-- de cortar (CRITICA §E, lacuna 7); corta em fronteira de palavra.
create or replace function dfp_integracao.fc_abreviar_nome(p text, p_max integer default 40)
returns text language plpgsql immutable security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  v text := dfp_integracao.fc_maiuscula(dfp_integracao.fc_saneia(p, true));
  v_suf text;
  v_lim integer;
begin
  if length(v) <= p_max then return v; end if;
  v := btrim(regexp_replace(' ' || v || ' ', ' EMPRESA INDIVIDUAL DE RESPONSABILIDADE LIMITADA ', ' EIRELI ', 'g'));
  v := btrim(regexp_replace(' ' || v || ' ', ' LIMITADA ', ' LTDA ', 'g'));
  v := btrim(regexp_replace(' ' || v || ' ', ' MICROEMPRESA ', ' ME ', 'g'));
  v := btrim(regexp_replace(' ' || v || ' ', ' EMPRESA DE PEQUENO PORTE ', ' EPP ', 'g'));
  v := btrim(regexp_replace(' ' || v || ' ', ' COMERCIO ', ' COM ', 'g'));
  v := btrim(regexp_replace(' ' || v || ' ', ' COMÉRCIO ', ' COM ', 'g'));
  v := btrim(regexp_replace(' ' || v || ' ', ' INDUSTRIA ', ' IND ', 'g'));
  v := btrim(regexp_replace(' ' || v || ' ', ' INDÚSTRIA ', ' IND ', 'g'));
  v := btrim(regexp_replace(' ' || v || ' ', ' SERVICOS ', ' SERV ', 'g'));
  v := btrim(regexp_replace(' ' || v || ' ', ' SERVIÇOS ', ' SERV ', 'g'));
  v := btrim(regexp_replace(' ' || v || ' ', ' ADMINISTRACAO ', ' ADM ', 'g'));
  v := btrim(regexp_replace(' ' || v || ' ', ' ADMINISTRAÇÃO ', ' ADM ', 'g'));
  v := btrim(regexp_replace(' ' || v || ' ', ' PARTICIPACOES ', ' PART ', 'g'));
  v := btrim(regexp_replace(' ' || v || ' ', ' PARTICIPAÇÕES ', ' PART ', 'g'));
  v := btrim(regexp_replace(v, '[[:space:]]+', ' ', 'g'));
  if length(v) <= p_max then return v; end if;
  -- preserva a natureza jurídica no fim (LTDA, ME, EPP, EIRELI, SA...) e corta o meio
  v_suf := substring(v from ' (LTDA|ME|EPP|EIRELI|SA|S/A|S.A.|MEI|SS|COOP)$');
  if v_suf is not null then
    v := left(v, length(v) - length(v_suf) - 1);
  end if;
  v_lim := p_max - coalesce(length(v_suf) + 1, 0);
  if length(v) > v_lim then
    if substr(v, v_lim + 1, 1) <> ' ' and strpos(left(v, v_lim), ' ') > 0 then
      v := regexp_replace(left(v, v_lim), ' [^ ]*$', '');
    else
      v := left(v, v_lim);
    end if;
  end if;
  -- não termina em conectivo
  v := regexp_replace(rtrim(v), '( (DE|DA|DO|DAS|DOS|E))+$', '');
  return rtrim(left(btrim(v || coalesce(' ' || v_suf, '')), p_max));
end $f$;

-- Sessão do e-Cidade (§1.4 passo 1; cgm.md §2.6). fc_putsession grava GUC de
-- SESSÃO: fc_sessao_fechar limpa tudo no fim de cada chamada (E14).
create or replace function dfp_integracao.fc_sessao_abrir(p_instit integer, p_usuario integer, p_depto integer,
                                                          p_login text, p_data date, p_acessado integer default null)
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
begin
  perform public.fc_startsession();
  perform public.fc_putsession('DB_instit', p_instit::text);
  perform public.fc_putsession('DB_id_usuario', p_usuario::text);
  perform public.fc_putsession('DB_coddepto', coalesce(p_depto::text, ''));
  perform public.fc_putsession('DB_login', coalesce(left(p_login, 20), ''));
  perform public.fc_putsession('DB_anousu', to_char(p_data, 'YYYY'));
  perform public.fc_putsession('DB_datausu', to_char(p_data, 'YYYY-MM-DD'));
  perform public.fc_putsession('DB_DATAHORAUSU', to_char(p_data, 'YYYY-MM-DD') || ' ' || dfp_integracao.fc_hora() || ':00');
  perform public.fc_putsession('DB_acessado', coalesce(p_acessado::text, ''));
  perform public.fc_putsession('DB_habilita_trigger_endereco', '');   -- vazio = gatilho de endereço LIGADO
  perform public.fc_putsession('DB_debugon', '');
  -- CURRENT_DATE das PLs do e-Cidade (fc_autodeinfracao, gatilhos) no fuso do
  -- município (E15); fc_sessao_fechar devolve o fuso anterior
  if coalesce(current_setting('dfp_integracao.fuso_anterior', true), '') = '' then   -- chamada aninhada não sobrescreve
    perform set_config('dfp_integracao.fuso_anterior', current_setting('timezone'), true);
  end if;
  perform set_config('timezone', dfp_integracao.fc_fuso(), true);
end $f$;

create or replace function dfp_integracao.fc_sessao_fechar()
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
declare k text;
begin
  foreach k in array array['DB_instit','DB_id_usuario','DB_coddepto','DB_login','DB_anousu','DB_datausu',
                           'DB_DATAHORAUSU','DB_acessado','DB_habilita_trigger_endereco','DB_debugon'] loop
    perform public.fc_putsession(k, '');
  end loop;
  if coalesce(current_setting('dfp_integracao.fuso_anterior', true), '') <> '' then
    perform set_config('timezone', current_setting('dfp_integracao.fuso_anterior'), true);
    perform set_config('dfp_integracao.fuso_anterior', '', true);
  end if;
end $f$;

-- Registro de acesso (db_logsacessa / DB_acessado, CRITICA E20): o pacote NÃO
-- grava db_logsacessa. A tabela é particionada por gatilho que cria partições
-- com DDL (fc_auditoria_particao_cria) e o dono não superusuário não pode criar
-- tabelas; com DB_acessado vazio, a auditoria oficial (SECURITY DEFINER) cria o
-- registro automático quando precisa ("LogsAcessa Automatico DML Manual").

-- Registra no db_log de aplicação (db_acount*) a inclusão do diverso, como o DAO
-- cl_diversos::incluir faz (db_diversos_classe.php; codarq 372). Só se a tabela
-- não tiver gatilho de auditoria próprio.
create or replace function dfp_integracao.fc_db_acount_diversos(p_coddiver integer, p_usuario integer, p_acessado integer)
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  d record;
  v_id integer;
  v_ts bigint := extract(epoch from dfp_integracao.fc_agora())::bigint;
  v_tem_login boolean;
begin
  if to_regclass('configuracoes.db_acount') is null or to_regclass('configuracoes.db_acountkey') is null then
    return;
  end if;
  if exists (select 1 from pg_trigger t join pg_proc p on p.oid = t.tgfoid
              where t.tgrelid = 'diversos.diversos'::regclass and not t.tgisinternal and p.proname like 'fc_auditoria%') then
    return;   -- a versão do e-Cidade já audita diversos por gatilho
  end if;
  select * into d from diversos.diversos where dv05_coddiver = p_coddiver;
  v_id := nextval('configuracoes.db_acount_id_acount_seq');
  if p_acessado is not null then
    insert into configuracoes.db_acountacesso values (v_id, p_acessado);
  end if;
  insert into configuracoes.db_acountkey values (v_id, 3470, d.dv05_coddiver::text, 'I');
  insert into configuracoes.db_acount (id_acount, codarq, codcam, contant, contatu, datahr, id_usuario)
  select v_id, 372, c.codcam, '', c.valor, v_ts, p_usuario
    from (values (3470, d.dv05_coddiver::text), (3471, d.dv05_numcgm::text), (3472, d.dv05_dtinsc::text),
                 (3473, d.dv05_exerc::text), (3474, d.dv05_numpre::text), (3478, d.dv05_vlrhis::text),
                 (3479, d.dv05_procdiver::text), (4760, d.dv05_numtot::text), (4761, d.dv05_privenc::text),
                 (3481, d.dv05_provenc::text), (4762, d.dv05_diaprox::text), (3482, d.dv05_oper::text),
                 (3483, d.dv05_valor::text), (3480, d.dv05_obs), (10552, d.dv05_instit::text)) c(codcam, valor)
   where exists (select 1 from configuracoes.db_syscampo s where s.codcam = c.codcam);
  v_tem_login := exists (select 1 from pg_attribute where attrelid = 'diversos.diversos'::regclass and attname = 'dv05_login' and not attisdropped);
  if v_tem_login then
    insert into configuracoes.db_acount (id_acount, codarq, codcam, contant, contatu, datahr, id_usuario)
    select v_id, 372, c.codcam, '', c.valor, v_ts, p_usuario
      from (select 1015380 as codcam, (to_jsonb(d) ->> 'dv05_login') as valor
            union all select 1015381, (to_jsonb(d) ->> 'dv05_depto')) c
     where exists (select 1 from configuracoes.db_syscampo s where s.codcam = c.codcam);
  end if;
end $f$;

-- Trilha de chamada (E2) - gravada FORA da subtransação de lançamento.
create or replace function dfp_integracao.fc_log(p_funcao text, p_evento uuid, p_chave text, p_documento_id text,
                                                 p_documento text, p_resultado text, p_codigo text)
returns void language sql security definer set search_path = pg_catalog, pg_temp
as $f$
  insert into dfp_integracao.consulta_log (funcao, evento_uuid, chave, documento_id, documento, resultado, codigo)
  values (p_funcao, p_evento, left(p_chave, 300), left(p_documento_id, 80), left(p_documento, 14), p_resultado, p_codigo);
$f$;

-- Leitura segura de uuid/inteiros/datas do JSON (erro vira ESQUEMA_INVALIDO).
create or replace function dfp_integracao.fc_json_uuid(p jsonb, p_campo text)
returns uuid language plpgsql immutable security definer set search_path = pg_catalog, pg_temp
as $f$
begin
  return (p ->> p_campo)::uuid;
exception when others then
  perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'campo ' || p_campo || ' não é um UUID', p_campo);
end $f$;

create or replace function dfp_integracao.fc_json_data(p text, p_campo text, p_obrigatorio boolean default true)
returns date language plpgsql immutable security definer set search_path = pg_catalog, pg_temp
as $f$
begin
  if p is null or p = '' then
    if p_obrigatorio then
      perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'campo obrigatório ausente: ' || p_campo, p_campo);
    end if;
    return null;
  end if;
  if p !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
    perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'data fora do formato AAAA-MM-DD: ' || p_campo, p_campo);
  end if;
  return p::date;
exception
  when sqlstate 'DF001' then raise;
  when others then
    perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'data inválida: ' || p_campo, p_campo);
end $f$;

create or replace function dfp_integracao.fc_json_int(p text, p_campo text, p_obrigatorio boolean default true)
returns integer language plpgsql immutable security definer set search_path = pg_catalog, pg_temp
as $f$
begin
  if p is null or p = '' then
    if p_obrigatorio then
      perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'campo obrigatório ausente: ' || p_campo, p_campo);
    end if;
    return null;
  end if;
  if p !~ '^-?[0-9]{1,10}$' then
    perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'campo não é inteiro: ' || p_campo, p_campo);
  end if;
  return p::integer;
exception
  when sqlstate 'DF001' then raise;
  when others then
    perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'inteiro inválido: ' || p_campo, p_campo);
end $f$;

-- Confere o envelope v2 e a fronteira de confiança (E2). Devolve o contexto.
-- p_eventos: eventos aceitos por esta função.
create or replace function dfp_integracao.fc_envelope(p jsonb, p_eventos text[], p_schema text)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  par jsonb := dfp_integracao.fc_parametros();
  e jsonb;
  v_tenant text;
  v_doc text;
  v_k text;
begin
  if p is null or jsonb_typeof(p) <> 'object' then
    perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'envelope ausente ou não é objeto JSON');
  end if;
  if coalesce(p ->> 'versao', '') <> '2' then
    perform dfp_integracao.fc_erro('CONTRATO_VERSAO_NAO_SUPORTADA', 'só a versão 2 do contrato é aceita', 'versao');
  end if;
  if not (coalesce(p ->> 'evento', '') = any (p_eventos)) then
    perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'evento não aceito por esta função: ' || coalesce(p ->> 'evento', '(nulo)'), 'evento');
  end if;
  if p_schema is not null and coalesce(p #>> '{dados,schema}', '') <> p_schema then
    perform dfp_integracao.fc_erro('CONTRATO_VERSAO_NAO_SUPORTADA', 'schema de dados não suportado: ' || coalesce(p #>> '{dados,schema}', '(nulo)'), 'dados.schema');
  end if;
  if coalesce(p ->> 'evento_uuid', '') = '' then
    perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'evento_uuid obrigatório', 'evento_uuid');
  end if;
  perform dfp_integracao.fc_json_uuid(p, 'evento_uuid');
  if par ->> 'tenant_id' is null or par ->> 'instit' is null or par ->> 'id_usuario' is null then
    perform dfp_integracao.fc_erro('CONFIG_AUSENTE', 'o DBA ainda não configurou dfp_integracao.fc_configurar (tenant_id, instit, id_usuario)');
  end if;
  v_tenant := p ->> 'tenant_id';
  if v_tenant is distinct from par ->> 'tenant_id' then
    perform dfp_integracao.fc_erro('CONFIG_DIVERGENTE', 'tenant_id do evento difere do configurado neste banco', 'tenant_id',
                                   jsonb_build_object('recebido', v_tenant));
  end if;
  v_doc := coalesce(p #>> '{entidade,id}', '');
  if v_doc <> '' and v_doc !~ '^[A-Za-z0-9_-]{1,64}$' then
    perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'identificador de documento com caracteres não permitidos', 'entidade.id');
  end if;
  -- identidade de sessão: só conferência; o valor usado é sempre o do DBA
  e := coalesce(p #> '{dados,ecidade}', '{}'::jsonb);
  foreach v_k in array array['instit','id_usuario','coddepto','login'] loop
    if e ? v_k and jsonb_typeof(e -> v_k) <> 'null' and (e ->> v_k) is distinct from (par ->> v_k) then
      perform dfp_integracao.fc_erro('CONFIG_DIVERGENTE', 'dados.ecidade.' || v_k || ' difere do parâmetro do banco do e-Cidade',
                                     'dados.ecidade.' || v_k);
    end if;
  end loop;
  return jsonb_build_object('par', par, 'tenant', v_tenant, 'documento_id', nullif(v_doc, ''),
                            'evento_uuid', p ->> 'evento_uuid', 'evento', p ->> 'evento',
                            'chave', p ->> 'chave_idempotencia');
end $f$;

-- Decompõe o erro capturado em rejeição padronizada.
create or replace function dfp_integracao.fc_rejeicao_de_excecao(p_evento text, p_sqlstate text, p_msg text, p_det text)
returns jsonb language plpgsql immutable security definer set search_path = pg_catalog, pg_temp
as $f$
declare j jsonb;
begin
  if p_sqlstate = 'DF001' then
    begin
      j := p_msg::jsonb;
    exception when others then
      j := jsonb_build_object('codigo', 'ERRO_INTERNO', 'mensagem', p_msg);
    end;
    return dfp_integracao.fc_rejeicao(p_evento, j ->> 'codigo', j ->> 'mensagem', j ->> 'campo', j -> 'detalhe');
  elsif p_sqlstate = '42501' then
    return dfp_integracao.fc_rejeicao(p_evento, 'PRIVILEGIO_INSUFICIENTE',
             'o papel dfp_integracao_dono não tem um privilégio exigido pelo e-Cidade; rode fc_diagnostico e aplique os GRANTs indicados',
             null, jsonb_build_object('sqlstate', p_sqlstate, 'erro', left(p_msg, 300)));
  elsif p_sqlstate in ('22P05', '22021') then
    return dfp_integracao.fc_rejeicao(p_evento, 'CARACTERE_INVALIDO', 'texto com caractere fora do Latin-1',
             null, jsonb_build_object('sqlstate', p_sqlstate));
  elsif p_sqlstate = 'P0001' then
    -- gatilho ou PL do e-Cidade recusou (ex.: 'ERRO: Instituição ... sessão não iniciada')
    return dfp_integracao.fc_rejeicao(p_evento,
             case when p_msg ilike '%sess%' or p_msg ilike '%institui%' then 'SESSAO_INCOMPLETA' else 'ERRO_ECIDADE' end,
             'o e-Cidade recusou a operação: ' || left(p_msg, 300), null,
             jsonb_build_object('sqlstate', p_sqlstate, 'detalhe', left(p_det, 300)));
  end if;
  return dfp_integracao.fc_rejeicao(p_evento, 'ERRO_INTERNO', left(p_msg, 300), null,
           jsonb_build_object('sqlstate', p_sqlstate));
end $f$;

-- Erros transitórios: a função NÃO os converte em rejeição; o agente repete
-- (classes 08, 40, 53, 55P03, 57, 58 - SINTESE §6.10).
create or replace function dfp_integracao.fc_transitorio(p_sqlstate text)
returns boolean language sql immutable security definer set search_path = pg_catalog, pg_temp
as $f$ select left(p_sqlstate, 2) in ('08', '40', '53', '57', '58') or p_sqlstate in ('55P03', '55006', '25P02') $f$;

-- -----------------------------------------------------------------------------
-- 4. CGM (cgm.md §9; CRITICA E4, J3) - funções internas
-- -----------------------------------------------------------------------------

-- Localiza por CPF/CNPJ (só leitura). Candidatos ordenados pelo desempate testado.
create or replace function dfp_integracao.fc_cgm_localizar(p_doc text)
returns jsonb language sql stable security definer set search_path = pg_catalog, pg_temp
as $f$
  with d as (select regexp_replace(coalesce(p_doc, ''), '[^0-9]', '', 'g') as doc),
  cand as (
    select c.z01_numcgm from protocolo.cgm c, d where c.z01_cgccpf = d.doc
    union select p.z01_numcgm from protocolo.db_cgmcpf p, d where p.z01_cpf = d.doc
    union select j.z01_numcgm from protocolo.db_cgmcgc j, d where j.z01_cgc = d.doc
  ),
  det as (
    select c.z01_numcgm as numcgm, c.z01_nome as nome, c.z01_ultalt,
           exists (select 1 from protocolo.cgmerrado e
                     join protocolo.cgmcorreto k on k.z10_codigo = e.z11_codigo
                    where e.z11_numcgm = c.z01_numcgm) as marcado_errado,
           (select coalesce(jsonb_agg(jsonb_build_object('q02_inscr', b.q02_inscr, 'q02_inscmu', b.q02_inscmu) order by b.q02_inscr), '[]'::jsonb)
              from issqn.issbase b
             where b.q02_numcgm = c.z01_numcgm and b.q02_dtbaix is null) as inscricoes_ativas
      from cand join protocolo.cgm c on c.z01_numcgm = cand.z01_numcgm, d
     where btrim(c.z01_cgccpf) = d.doc and length(d.doc) in (11, 14)
       and d.doc <> repeat(substr(d.doc, 1, 1), length(d.doc))
  )
  select jsonb_build_object(
           'documento', (select doc from d),
           'quantidade', (select count(*) from det),
           'situacao', case (select count(*) from det) when 0 then 'NAO_ENCONTRADO' when 1 then 'ENCONTRADO' else 'AMBIGUO' end,
           'candidatos', coalesce((select jsonb_agg(jsonb_build_object('numcgm', det.numcgm, 'nome', det.nome,
                                                                        'marcado_errado', det.marcado_errado,
                                                                        'inscricoes_ativas', det.inscricoes_ativas)
                                                    order by det.marcado_errado, jsonb_array_length(det.inscricoes_ativas) desc,
                                                             det.z01_ultalt desc nulls last, det.numcgm) from det), '[]'::jsonb));
$f$;

-- Cria CGM (replica CgmFisico/CgmJuridico::save + salvaBairroRua). Exige a
-- sessão já aberta. NUNCA grava telefone/e-mail (L-08) e nunca altera CGM
-- existente (J3). p = {cpf_cnpj, nome, logradouro, numero, complemento, bairro,
-- municipio_ibge, cep, tipo_empresa, respeitar_obrigatorios, instit, id_usuario, data}
create or replace function dfp_integracao.fc_cgm_criar(p jsonb)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  v_doc     text := regexp_replace(coalesce(p ->> 'cpf_cnpj', ''), '[^0-9]', '', 'g');
  v_pf      boolean := length(regexp_replace(coalesce(p ->> 'cpf_cnpj', ''), '[^0-9]', '', 'g')) = 11;
  v_cgm     integer;
  v_munic   text; v_uf text;
  v_nomec   text := dfp_integracao.fc_maiuscula(dfp_integracao.fc_saneia(p ->> 'nome', true, 100));
  v_nome    text := dfp_integracao.fc_abreviar_nome(p ->> 'nome', 40);
  v_ender   text := dfp_integracao.fc_maiuscula(dfp_integracao.fc_saneia(p ->> 'logradouro', false, 100));
  v_bairro  text := dfp_integracao.fc_maiuscula(dfp_integracao.fc_saneia(p ->> 'bairro', false, 40));
  v_compl   text := dfp_integracao.fc_maiuscula(dfp_integracao.fc_saneia(p ->> 'complemento', false, 100));
  v_cep     text := left(regexp_replace(coalesce(p ->> 'cep', ''), '[^0-9]', '', 'g'), 8);
  v_numero  integer := least(coalesce(substring(coalesce(p ->> 'numero', '') from '[0-9]+')::bigint, 0), 2147483647)::integer;
  v_instit  integer := (p ->> 'instit')::integer;
  v_usuario integer := (p ->> 'id_usuario')::integer;
  v_data    date := (p ->> 'data')::date;
  v_tipo    integer := coalesce(nullif(p ->> 'tipo_empresa', '')::integer, case when length(regexp_replace(coalesce(p ->> 'cpf_cnpj', ''), '[^0-9]', '', 'g')) = 11 then 31 else 36 end);
  v_instmunic text;
  v_rua integer; v_bai integer;
  v_faltando text[] := '{}';
  r record;
begin
  if length(v_nome) < 2 or v_ender = '' then
    perform dfp_integracao.fc_erro('CGM_INCOMPLETO', 'nome e logradouro são obrigatórios para criar o CGM', 'sujeito_passivo');
  end if;
  select m.db72_descricao, e.db71_sigla into v_munic, v_uf
    from configuracoes.cadendermunicipiosistema s
    join configuracoes.cadendermunicipio m on m.db72_sequencial = s.db125_cadendermunicipio
    join configuracoes.cadenderestado e on e.db71_sequencial = m.db72_cadenderestado
   where s.db125_db_sistemaexterno = 4
     and s.db125_codigosistema = regexp_replace(coalesce(p ->> 'municipio_ibge', ''), '[^0-9]', '', 'g')
   order by m.db72_sequencial
   limit 1;
  if v_munic is null then
    perform dfp_integracao.fc_erro('MUNICIPIO_IBGE_NAO_ENCONTRADO', 'código IBGE do município do domicílio não cadastrado no e-Cidade',
                                   'sujeito_passivo.domicilio.municipio_ibge');
  end if;
  -- campos obrigatórios configurados pelo município (só a tela do e-Cidade aplica)
  for r in select p73_label, p73_html_id from protocolo.cgm_campos_obrigatorios
            where p73_obrigatorio is true and p73_tipo_pessoa = case when v_pf then 'fisica' else 'juridica' end loop
    if (r.p73_html_id = 'txtCepEndpri' and v_cep = '')
       or (r.p73_html_id = 'txtDescrBairropri' and v_bairro = '')
       or (r.p73_html_id = 'txtDescrRuapri' and v_ender = '')
       or (r.p73_html_id not in ('txtCepEndpri', 'txtDescrBairropri', 'txtDescrRuapri', 'z01_nomecomple')) then
      v_faltando := v_faltando || r.p73_label::text;
    end if;
  end loop;
  if coalesce((p ->> 'respeitar_obrigatorios')::boolean, false) and coalesce(array_length(v_faltando, 1), 0) > 0 then
    perform dfp_integracao.fc_erro('CGM_INCOMPLETO', 'campos obrigatórios do CGM no município não informados', 'sujeito_passivo',
                                   jsonb_build_object('faltando', to_jsonb(v_faltando)));
  end if;
  -- número pela sequência oficial, pulando números já ocupados (max+1 do REST)
  loop
    v_cgm := nextval('protocolo.cgm_z01_numcgm_seq');
    exit when not exists (select 1 from protocolo.cgm where z01_numcgm = v_cgm);
  end loop;
  insert into protocolo.cgm (z01_numcgm, z01_nome, z01_nomecomple, z01_cgccpf, z01_ender, z01_numero, z01_compl,
                             z01_bairro, z01_munic, z01_uf, z01_cep, z01_nacion, z01_cadast, z01_ultalt, z01_hora, z01_login)
  values (v_cgm, v_nome, v_nomec, v_doc, v_ender, v_numero, v_compl, v_bairro, v_munic, v_uf, v_cep,
          1, v_data, v_data, dfp_integracao.fc_hora(), v_usuario);
  if v_pf then
    insert into protocolo.db_cgmcpf (z01_numcgm, z01_cpf) values (v_cgm, v_doc);
    insert into protocolo.cgmfisico (z04_sequencial, z04_numcgm) values (nextval('protocolo.cgmfisico_z04_sequencial_seq'), v_cgm);
  else
    insert into protocolo.db_cgmcgc (z01_numcgm, z01_cgc) values (v_cgm, v_doc);
    insert into protocolo.cgmjuridico (z08_sequencial, z08_numcgm) values (nextval('protocolo.cgmjuridico_z08_sequencial_seq'), v_cgm);
  end if;
  insert into protocolo.cgmtipoempresa (z03_sequencial, z03_numcgm, z03_tipoempresa)
  values (nextval('protocolo.cgmtipoempresa_z03_sequencial_seq'), v_cgm, v_tipo);
  -- CgmBase::salvaBairroRua(): só quando o endereço é do município da instituição
  select munic into v_instmunic from configuracoes.db_config where codigo = v_instit;
  if btrim(coalesce(v_instmunic, '')) = btrim(v_munic) then
    select j14_codigo into v_rua from cadastro.ruas where btrim(j14_nome) = v_ender order by j14_codigo limit 1;
    select j13_codi into v_bai from cadastro.bairro where btrim(j13_descr) = v_bairro order by j13_codi limit 1;
    if v_rua is not null then insert into protocolo.db_cgmruas (z01_numcgm, j14_codigo) values (v_cgm, v_rua); end if;
    if v_bai is not null then insert into protocolo.db_cgmbairro (z01_numcgm, j13_codi) values (v_cgm, v_bai); end if;
  end if;
  return jsonb_build_object('numcgm', v_cgm, 'criado', true, 'tipo', case when v_pf then 'FISICA' else 'JURIDICA' end,
                            'municipio', v_munic, 'uf', v_uf, 'obrigatorios_faltando', to_jsonb(v_faltando));
end $f$;

-- Resolve o devedor (§4.3). Devolve {numcgm, criado, avisos[]}. Exige sessão aberta.
-- Ordem: CGM conhecido (revalidado por fc_cgmcorreto e conferido com o documento)
-- -> localizar -> criar (só se criar_se_ausente E o DBA permitir E o domicílio
-- for confirmado; ATO nunca cria: DOMICILIO_NAO_CONFIRMADO, J3).
create or replace function dfp_integracao.fc_resolver_cgm(p_sujeito jsonb, p_cgm_cfg jsonb, p_par jsonb, p_data date)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  v_bruto text := coalesce(p_sujeito ->> 'cpf_cnpj', '');
  v_doc text := regexp_replace(coalesce(p_sujeito ->> 'cpf_cnpj', ''), '[^0-9]', '', 'g');
  v_conhecido integer;
  v_cgm integer;
  v_loc jsonb;
  v_avisos jsonb := '[]'::jsonb;
  v_origem_dom text := coalesce(p_sujeito #>> '{domicilio,origem}', '');
  v_tipo integer;
  v_cria jsonb;
  v_desempate text := upper(coalesce(p_cgm_cfg ->> 'desempate', 'MANUAL'));
begin
  if v_bruto ~ '[A-Za-z]' then
    perform dfp_integracao.fc_erro('CNPJ_ALFANUMERICO_SEM_SUPORTE_ECIDADE',
      'o e-Cidade não aceita CNPJ alfanumérico; lançamento manual pela Fazenda', 'sujeito_passivo.cpf_cnpj');
  end if;
  if not dfp_integracao.fc_doc_valido(v_doc) then
    perform dfp_integracao.fc_erro('DOCUMENTO_INVALIDO', 'CPF/CNPJ inválido', 'sujeito_passivo.cpf_cnpj');
  end if;
  v_conhecido := nullif(p_sujeito ->> 'ecidade_numcgm_conhecido', '')::integer;
  if v_conhecido is not null then
    v_cgm := public.fc_cgmcorreto(v_conhecido);
    if v_cgm is null or not exists (select 1 from protocolo.cgm c where c.z01_numcgm = v_cgm and btrim(c.z01_cgccpf) = v_doc) then
      perform dfp_integracao.fc_erro('CGM_DIVERGENTE', 'o CGM informado pelo DFP não existe ou não pertence a este CPF/CNPJ',
                                     'sujeito_passivo.ecidade_numcgm_conhecido');
    end if;
    if v_cgm <> v_conhecido then
      v_avisos := v_avisos || jsonb_build_object('codigo', 'CGM_UNIFICADO', 'de', v_conhecido, 'para', v_cgm);
    end if;
    return jsonb_build_object('numcgm', v_cgm, 'criado', false, 'avisos', v_avisos);
  end if;
  v_loc := dfp_integracao.fc_cgm_localizar(v_doc);
  if (v_loc ->> 'quantidade')::int = 1 then
    v_cgm := public.fc_cgmcorreto((v_loc #>> '{candidatos,0,numcgm}')::integer);
    return jsonb_build_object('numcgm', v_cgm, 'criado', false, 'avisos', v_avisos);
  elsif (v_loc ->> 'quantidade')::int > 1 then
    if v_desempate = 'AUTOMATICO' then
      v_cgm := public.fc_cgmcorreto((v_loc #>> '{candidatos,0,numcgm}')::integer);
      v_avisos := v_avisos || jsonb_build_object('codigo', 'CGM_DESEMPATE_AUTOMATICO', 'candidatos',
                    (select jsonb_agg(c -> 'numcgm') from jsonb_array_elements(v_loc -> 'candidatos') c));
      return jsonb_build_object('numcgm', v_cgm, 'criado', false, 'avisos', v_avisos);
    end if;
    perform dfp_integracao.fc_erro('CGM_AMBIGUO', 'há mais de um CGM com este CPF/CNPJ; escolha manual', 'sujeito_passivo.cpf_cnpj',
      jsonb_build_object('candidatos', (select jsonb_agg(jsonb_build_object('numcgm', c -> 'numcgm', 'nome', c -> 'nome',
                                                                              'inscricoes_ativas', c -> 'inscricoes_ativas'))
                                          from jsonb_array_elements(v_loc -> 'candidatos') c)));
  end if;
  -- não encontrado
  if not coalesce((p_cgm_cfg ->> 'criar_se_ausente')::boolean, false)
     or not coalesce((p_par ->> 'cgm_criar_permitido')::boolean, false) then
    perform dfp_integracao.fc_erro('CGM_NAO_ENCONTRADO', 'contribuinte sem CGM no e-Cidade e a criação automática está desligada',
                                   'sujeito_passivo.cpf_cnpj');
  end if;
  if v_origem_dom not in ('CADASTRO_MOBILIARIO', 'BRASILAPI', 'DECLARADO_AUTUADO', 'CHEFIA') then
    perform dfp_integracao.fc_erro('DOMICILIO_NAO_CONFIRMADO',
      'o domicílio informado não foi confirmado (origem ' || coalesce(nullif(v_origem_dom, ''), 'não informada') ||
      '); o local da infração nunca cria CGM', 'sujeito_passivo.domicilio.origem');
  end if;
  v_tipo := coalesce(nullif(p_cgm_cfg ->> case when length(v_doc) = 11 then 'tipo_empresa_pf' else 'tipo_empresa_pj' end, '')::integer,
                     case when length(v_doc) = 11 then 31 else 36 end);
  if not (to_jsonb(v_tipo) <@ coalesce(p_par -> 'tipos_empresa_permitidos', '[31,32,34,36,52]'::jsonb)) then
    perform dfp_integracao.fc_erro('CONFIG_DIVERGENTE', 'tipo de empresa do CGM não autorizado pelo DBA', 'dados.ecidade.cgm.tipo_empresa');
  end if;
  v_cria := dfp_integracao.fc_cgm_criar(jsonb_build_object(
              'cpf_cnpj', v_doc, 'nome', p_sujeito ->> 'nome',
              'logradouro', p_sujeito #>> '{domicilio,logradouro}', 'numero', p_sujeito #>> '{domicilio,numero}',
              'complemento', p_sujeito #>> '{domicilio,complemento}', 'bairro', p_sujeito #>> '{domicilio,bairro}',
              'municipio_ibge', p_sujeito #>> '{domicilio,municipio_ibge}', 'cep', p_sujeito #>> '{domicilio,cep}',
              'tipo_empresa', v_tipo, 'respeitar_obrigatorios', coalesce((p_cgm_cfg ->> 'respeitar_obrigatorios')::boolean, false),
              'instit', p_par ->> 'instit', 'id_usuario', p_par ->> 'id_usuario', 'data', p_data));
  v_avisos := v_avisos || jsonb_build_object('codigo', 'CGM_CRIADO', 'numcgm', v_cria -> 'numcgm');
  if jsonb_array_length(coalesce(v_cria -> 'obrigatorios_faltando', '[]')) > 0 then
    v_avisos := v_avisos || jsonb_build_object('codigo', 'CGM_OBRIGATORIOS_FALTANDO', 'campos', v_cria -> 'obrigatorios_faltando');
  end if;
  return jsonb_build_object('numcgm', (v_cria ->> 'numcgm')::integer, 'criado', true, 'avisos', v_avisos);
end $f$;

-- Origem do débito (E4): padrão CGM. INSCRICAO/MATRICULA só se o DBA permitir e o
-- autuado for o titular ativo / proprietário; senão rebaixa para CGM com aviso.
create or replace function dfp_integracao.fc_origem(p_pref text, p_sujeito jsonb, p_numcgm integer, p_par jsonb)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  v_pref text := upper(coalesce(nullif(p_pref, ''), 'CGM'));
  v_perm jsonb := coalesce(p_par -> 'origens_permitidas', '["CGM"]'::jsonb);
  v_insc text := btrim(coalesce(p_sujeito ->> 'inscricao_municipal', ''));
  v_mat  text := btrim(coalesce(p_sujeito ->> 'matricula_imovel', ''));
  v_i integer;
  v_avisos jsonb := '[]'::jsonb;
begin
  if v_pref not in ('CGM', 'INSCRICAO_SE_TITULAR', 'MATRICULA_SE_PROPRIETARIO') then
    perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'origem_preferida inválida', 'dados.ecidade.origem_preferida');
  end if;
  if v_pref = 'INSCRICAO_SE_TITULAR' then
    if not (v_perm ? 'INSCRICAO') then
      v_avisos := v_avisos || jsonb_build_object('codigo', 'ORIGEM_NAO_AUTORIZADA_NO_ECIDADE', 'pedida', 'INSCRICAO');
    elsif v_insc <> '' then
      select b.q02_inscr into v_i from issqn.issbase b
       where (case when v_insc ~ '^[0-9]{1,9}$' then b.q02_inscr = v_insc::integer else false end
              or btrim(b.q02_inscmu) = v_insc)
         and b.q02_numcgm = p_numcgm and b.q02_dtbaix is null
       order by b.q02_inscr limit 1;
      if v_i is not null then
        return jsonb_build_object('origem', 'INSCRICAO', 'inscr', v_i, 'avisos', v_avisos);
      end if;
      v_avisos := v_avisos || jsonb_build_object('codigo', 'ORIGEM_REBAIXADA_PARA_CGM', 'pedida', 'INSCRICAO',
                                                 'motivo', 'autuado não é o titular ativo da inscrição informada');
    end if;
  elsif v_pref = 'MATRICULA_SE_PROPRIETARIO' then
    if not (v_perm ? 'MATRICULA') then
      v_avisos := v_avisos || jsonb_build_object('codigo', 'ORIGEM_NAO_AUTORIZADA_NO_ECIDADE', 'pedida', 'MATRICULA');
    elsif v_mat ~ '^[0-9]{1,9}$' then
      select j.j01_matric into v_i from cadastro.iptubase j
       where j.j01_matric = v_mat::integer and j.j01_numcgm = p_numcgm and j.j01_baixa is null;
      if v_i is not null then
        return jsonb_build_object('origem', 'MATRICULA', 'matric', v_i, 'avisos', v_avisos);
      end if;
      v_avisos := v_avisos || jsonb_build_object('codigo', 'ORIGEM_REBAIXADA_PARA_CGM', 'pedida', 'MATRICULA',
                                                 'motivo', 'autuado não é o proprietário da matrícula informada');
    end if;
  end if;
  return jsonb_build_object('origem', 'CGM', 'avisos', v_avisos);
end $f$;

-- Procedência de diversos (§1.4 passo 6; E5). Levanta CONFIG_* se inválida.
create or replace function dfp_integracao.fc_validar_procdiver(p_procdiver integer, p_instit integer, p_data date, p_esperado jsonb, p_par jsonb)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  r record;
  v_qtd_receita integer;
  v_vinc record;
  v_proced_div integer;
  v_tem_vinc boolean := to_regclass('caixa.vinculoreceitaprocedencia') is not null;
begin
  select p.dv09_procdiver, p.dv09_receit, p.dv09_hist, p.dv09_tipo, p.dv09_proced, p.dv09_instit, p.dv09_dtlimite,
         p.dv09_cobranca, a.k03_tipo, a.k00_instit as arretipo_instit, pr.v03_tributaria
    into r
    from diversos.procdiver p
    left join caixa.arretipo a on a.k00_tipo = p.dv09_tipo
    left join divida.proced pr on pr.v03_codigo = p.dv09_proced
   where p.dv09_procdiver = p_procdiver;
  if not found then
    perform dfp_integracao.fc_erro('CONFIG_PROCDIVER', 'procedência de diversos inexistente', 'dados.ecidade.procdiver');
  end if;
  if r.dv09_instit <> p_instit or r.arretipo_instit is distinct from p_instit then
    perform dfp_integracao.fc_erro('CONFIG_PROCDIVER', 'procedência (ou seu tipo de débito) de outra instituição', 'dados.ecidade.procdiver');
  end if;
  if r.dv09_dtlimite is not null and r.dv09_dtlimite < p_data then
    perform dfp_integracao.fc_erro('CONFIG_PROCDIVER', 'procedência vencida (dv09_dtlimite)', 'dados.ecidade.procdiver');
  end if;
  if r.k03_tipo is distinct from 7 then
    perform dfp_integracao.fc_erro('CONFIG_PROCDIVER', 'o tipo de débito da procedência não é do grupo DIVERSOS (k03_tipo = 7)',
                                   'dados.ecidade.procdiver', jsonb_build_object('k03_tipo', r.k03_tipo));
  end if;
  if r.dv09_cobranca then
    perform dfp_integracao.fc_erro('CONFIG_PROCDIVER', 'procedência de cobrança administrativa não serve para o lançamento', 'dados.ecidade.procdiver');
  end if;
  if r.v03_tributaria is distinct from 2 then
    perform dfp_integracao.fc_erro('CONFIG_PROCED_TRIBUTARIA', 'a procedência de dívida da procdiver não é NÃO TRIBUTÁRIA (v03_tributaria = 2)',
                                   'dados.ecidade.procdiver', jsonb_build_object('dv09_proced', r.dv09_proced));
  end if;
  -- conferência com o que o DFP espera (§4.2)
  if (p_esperado ->> 'receita_esperada') is not null and (p_esperado ->> 'receita_esperada')::int <> r.dv09_receit
     or (p_esperado ->> 'tipo_debito_esperado') is not null and (p_esperado ->> 'tipo_debito_esperado')::int <> r.dv09_tipo
     or (p_esperado ->> 'historico_esperado') is not null and (p_esperado ->> 'historico_esperado')::int <> r.dv09_hist then
    perform dfp_integracao.fc_erro('CONFIG_PROCDIVER', 'receita, tipo de débito ou histórico da procdiver diferem do esperado pelo DFP',
      'dados.ecidade', jsonb_build_object('receita', r.dv09_receit, 'tipo_debito', r.dv09_tipo, 'historico', r.dv09_hist));
  end if;
  -- E5: a inscrição em lote pega a 1ª procdiver da receita -> receita exclusiva
  select count(*) into v_qtd_receita from diversos.procdiver where dv09_receit = r.dv09_receit;
  if v_qtd_receita <> 1 then
    perform dfp_integracao.fc_erro('CONFIG_PROCDIVER', 'a receita da procedência é compartilhada por outra procdiver (precisa ser exclusiva da integração)',
                                   'dados.ecidade.procdiver', jsonb_build_object('receita', r.dv09_receit, 'procdivers', v_qtd_receita));
  end if;
  -- E5: procedência da DÍVIDA é escolhida por receita na inscrição
  if v_tem_vinc then
    execute 'select count(*) as qtd, min(pr.v03_codigo) as v03_codigo, min(pr.v03_tributaria) as v03_tributaria
               from caixa.vinculoreceitaprocedencia v
               join divida.proced pr on pr.v03_codigo = v.k202_proced
              where v.k202_receita = $1 and v.k202_proced is not null'
       into v_vinc using r.dv09_receit;
    if v_vinc.qtd > 1 then
      perform dfp_integracao.fc_erro('CONFIG_PROCED_TRIBUTARIA', 'a receita tem mais de uma procedência de dívida vinculada',
                                     'dados.ecidade.procdiver', jsonb_build_object('receita', r.dv09_receit));
    elsif v_vinc.v03_codigo is null then
      perform dfp_integracao.fc_erro('CONFIG_PROCED_TRIBUTARIA', 'a receita não tem vínculo com procedência de dívida (caixa.vinculoreceitaprocedencia)',
                                     'dados.ecidade.procdiver', jsonb_build_object('receita', r.dv09_receit));
    elsif v_vinc.v03_tributaria is distinct from 2 then
      perform dfp_integracao.fc_erro('CONFIG_PROCED_TRIBUTARIA', 'a procedência de dívida vinculada à receita é TRIBUTÁRIA',
                                     'dados.ecidade.procdiver', jsonb_build_object('receita', r.dv09_receit, 'proced', v_vinc.v03_codigo));
    end if;
    if (p_esperado ->> 'proced_divida_esperada') is not null and (p_esperado ->> 'proced_divida_esperada')::int <> v_vinc.v03_codigo then
      perform dfp_integracao.fc_erro('CONFIG_PROCED_TRIBUTARIA', 'procedência de dívida vinculada difere da esperada pelo DFP',
                                     'dados.ecidade.proced_divida_esperada', jsonb_build_object('vinculada', v_vinc.v03_codigo));
    end if;
    v_proced_div := v_vinc.v03_codigo;
  elsif not coalesce((p_par ->> 'procedencia_divida_manual_aceita')::boolean, false) then
    perform dfp_integracao.fc_erro('PROCEDENCIA_DIVIDA_MANUAL',
      'esta versão do e-Cidade não vincula receita a procedência de dívida; a Fazenda precisa assinar o procedimento e o DBA registrar procedencia_divida_manual_aceita',
      'dados.ecidade.procdiver');
  end if;
  return jsonb_build_object('receita', r.dv09_receit, 'historico', r.dv09_hist, 'tipo_debito', r.dv09_tipo,
                            'proced', r.dv09_proced, 'proced_divida', v_proced_div);
end $f$;

-- Texto de origem (E16): <= 150 caracteres, saneado, marcador [DFP:<id>] por último.
create or replace function dfp_integracao.fc_texto_obs(p_texto text, p_numero text, p_processo text, p_doc text)
returns text language plpgsql immutable security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  v_marca text := '[DFP:' || p_doc || ']';
  v text;
begin
  v := regexp_replace(coalesce(p_texto, ''), '[[]DFP:[^]]*[]]', ' ', 'g');
  v := dfp_integracao.fc_saneia(v);
  if v = '' then
    v := dfp_integracao.fc_saneia(coalesce('AI nº ' || nullif(regexp_replace(coalesce(p_numero, ''), '^AI[[:space:]]*', ''), ''), '')
                                  || coalesce(' · Proc. SEI ' || nullif(p_processo, ''), ''));
  end if;
  v := rtrim(left(v, 150 - length(v_marca) - 1));
  return btrim(v || ' ' || v_marca);
end $f$;

-- -----------------------------------------------------------------------------
-- 5. Lançamento: ramos DIVERSOS e AUTO_FISCAL_LEGADO (internos)
-- -----------------------------------------------------------------------------

-- Duplicidade (E13): diverso com o marcador do documento SEM vínculo, buscado por
-- índice (arrenumcgm por CGM -> diversos por numpre), nunca LIKE com varredura.
create or replace function dfp_integracao.fc_diverso_marcado(p_numcgm integer, p_procdivers integer[], p_marcador text)
returns table (coddiver integer, numpre integer)
language sql stable security definer set search_path = pg_catalog, pg_temp
as $f$
  select d.dv05_coddiver, d.dv05_numpre
    from caixa.arrenumcgm n
    join diversos.diversos d on d.dv05_numpre = n.k00_numpre
   where n.k00_numcgm = p_numcgm
     and d.dv05_procdiver = any (p_procdivers)
     and strpos(d.dv05_obs, p_marcador) > 0
     and not exists (select 1 from dfp_integracao.vinculo v where v.numpre = d.dv05_numpre)
$f$;

create or replace function dfp_integracao.fc_lancar_diversos(c jsonb)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  v_numpre integer;
  v_coddiver integer;
  v_ret text;
  v_tem_login boolean;
  v_numcgm integer := (c ->> 'numcgm')::integer;
  v_instit integer := (c ->> 'instit')::integer;
  v_valor numeric := (c ->> 'valor')::numeric;
  v_venc date := (c ->> 'vencimento')::date;
  v_data date := (c ->> 'data_lancamento')::date;
  v_oper date := (c ->> 'data_base_valor')::date;
  v_proc jsonb := c -> 'procdiver_cfg';
  r record;
  v_qtd integer;
  v_soma numeric;
begin
  v_numpre := nextval('caixa.numpref_k03_numpre_seq');
  v_coddiver := nextval('diversos.diversos_dv05_coddiver_seq');
  v_tem_login := exists (select 1 from pg_attribute where attrelid = 'diversos.diversos'::regclass
                            and attname = 'dv05_login' and not attisdropped)
             and exists (select 1 from pg_attribute where attrelid = 'diversos.diversos'::regclass
                            and attname = 'dv05_depto' and not attisdropped);
  -- passo 8: diverso (1 parcela: provenc = privenc; diaprox = dia do vencimento)
  if v_tem_login then
    -- variante com dv05_login/dv05_depto (migração M25522, 2023)
    insert into diversos.diversos (dv05_coddiver, dv05_numcgm, dv05_dtinsc, dv05_exerc, dv05_numpre, dv05_vlrhis,
                                   dv05_procdiver, dv05_numtot, dv05_privenc, dv05_provenc, dv05_diaprox, dv05_oper,
                                   dv05_valor, dv05_obs, dv05_instit, dv05_login, dv05_depto)
    values (v_coddiver, v_numcgm, v_data, (c ->> 'exercicio')::integer, v_numpre, v_valor::float8,
            (c ->> 'procdiver')::integer, 1, v_venc, v_venc, extract(day from v_venc)::integer, v_oper,
            v_valor::float8, c ->> 'texto_obs', v_instit, (c ->> 'id_usuario')::integer, (c ->> 'coddepto')::integer);
  else
    insert into diversos.diversos (dv05_coddiver, dv05_numcgm, dv05_dtinsc, dv05_exerc, dv05_numpre, dv05_vlrhis,
                                   dv05_procdiver, dv05_numtot, dv05_privenc, dv05_provenc, dv05_diaprox, dv05_oper,
                                   dv05_valor, dv05_obs, dv05_instit)
    values (v_coddiver, v_numcgm, v_data, (c ->> 'exercicio')::integer, v_numpre, v_valor::float8,
            (c ->> 'procdiver')::integer, 1, v_venc, v_venc, extract(day from v_venc)::integer, v_oper,
            v_valor::float8, c ->> 'texto_obs', v_instit);
  end if;
  -- passo 9: vínculo de origem ANTES do fc_geraarrecad (tela oficial)
  if c ->> 'origem' = 'INSCRICAO' then
    insert into caixa.arreinscr (k00_numpre, k00_inscr, k00_perc) values (v_numpre, (c ->> 'inscr')::integer, 100);
  elsif c ->> 'origem' = 'MATRICULA' then
    insert into caixa.arrematric (k00_numpre, k00_matric, k00_perc) values (v_numpre, (c ->> 'matric')::integer, 100);
  end if;
  -- passo 10: PL oficial
  v_ret := public.fc_geraarrecad(7, v_numpre, true, 2);
  if left(btrim(coalesce(v_ret, '')), 1) <> '9' then
    perform dfp_integracao.fc_erro('GERAARRECAD_' || coalesce(nullif(left(btrim(coalesce(v_ret, '')), 1), ''), 'X'),
                                   'fc_geraarrecad recusou: ' || coalesce(v_ret, '(nulo)'), null,
                                   jsonb_build_object('retorno', v_ret));
  end if;
  -- passo 11: verificação posterior
  select count(*), round(sum(k00_valor)::numeric, 2) into v_qtd, v_soma from caixa.arrecad where k00_numpre = v_numpre;
  select * into r from caixa.arrecad where k00_numpre = v_numpre limit 1;
  if v_qtd <> 1 or v_soma <> round(v_valor, 2)
     or r.k00_receit <> (v_proc ->> 'receita')::int or r.k00_tipo <> (v_proc ->> 'tipo_debito')::int
     or r.k00_hist <> (v_proc ->> 'historico')::int or r.k00_dtvenc <> v_venc or r.k00_numpar <> 1 or r.k00_numtot <> 1
     or coalesce(r.k00_tipojm, 0) <> 0 or r.k00_numdig is distinct from public.fc_digito(v_numpre, 1, 1)
     or not exists (select 1 from caixa.arreinstit i where i.k00_numpre = v_numpre and i.k00_instit = v_instit)
     or not exists (select 1 from caixa.arrenumcgm n where n.k00_numpre = v_numpre
                     and n.k00_numcgm = case when c ->> 'origem' = 'INSCRICAO'
                                             then (select q02_numcgm from issqn.issbase where q02_inscr = (c ->> 'inscr')::integer)
                                             else v_numcgm end) then
    perform dfp_integracao.fc_erro('POS_VERIFICACAO_FALHOU', 'o débito gerado pelo e-Cidade não confere com o esperado', null,
      jsonb_build_object('parcelas', v_qtd, 'soma', v_soma, 'receita', r.k00_receit, 'tipo', r.k00_tipo,
                         'historico', r.k00_hist, 'vencimento', r.k00_dtvenc));
  end if;
  -- passo 12: histórico textual (acréscimo ao fluxo da tela; E20)
  insert into caixa.arrehist (k00_numpre, k00_numpar, k00_hist, k00_dtoper, k00_hora, k00_id_usuario, k00_histtxt,
                              k00_limithist, k00_idhist)
  values (v_numpre, 1, coalesce((c ->> 'historico_arrehist')::integer, (v_proc ->> 'historico')::integer), v_data,
          dfp_integracao.fc_hora(), (c ->> 'id_usuario')::integer, c ->> 'texto_hist', null,
          nextval('caixa.arrehist_k00_idhist_seq'));
  if coalesce((c ->> 'gravar_db_acount')::boolean, true) then
    perform dfp_integracao.fc_db_acount_diversos(v_coddiver, (c ->> 'id_usuario')::integer, nullif(c ->> 'acessado', '')::integer);
  end if;
  return jsonb_build_object('numpre', v_numpre, 'coddiver', v_coddiver, 'codauto', null, 'geraarrecad', btrim(v_ret));
end $f$;

-- AUTO_FISCAL_LEGADO (§1.5; fiscal-auto.md §10): auto no módulo Fiscal +
-- fc_autodeinfracao. Valor em real (y59_valor): teto R$ 99.999,99 (N6).
create or replace function dfp_integracao.fc_lancar_auto_fiscal(c jsonb)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  f jsonb := coalesce(c #> '{par,fiscal}', '{}'::jsonb);
  v_instit integer := (c ->> 'instit')::integer;
  v_valor numeric := (c ->> 'valor')::numeric;
  v_data date := (c ->> 'data_lancamento')::date;
  v_venc date := (c ->> 'vencimento')::date;
  v_fp bigint := (c ->> 'fiscalproc')::bigint;
  v_auto integer;
  v_andam bigint;
  v_tipoandam integer;
  v_ret text;
  v_numpre integer;
  v_soma numeric;
  v_prev numeric;
  v_rua integer := nullif(f ->> 'rua_nao_informada', '')::integer;
  v_bai integer := nullif(f ->> 'bairro_nao_informado', '')::integer;
  v_num integer := least(coalesce(substring(coalesce(c ->> 'numero_endereco', '') from '[0-9]+')::bigint, 0), 2147483647)::integer;
  r record;
begin
  if v_valor > 99999.99 then
    perform dfp_integracao.fc_erro('VALOR_PRECISAO', 'no modo AUTO_FISCAL_LEGADO o e-Cidade guarda o valor em real (y59_valor); acima de R$ 99.999,99 perde centavos - use DIVERSOS', 'valor.definitivo');
  end if;
  if (f ->> 'tipofiscaliza') is null or v_rua is null or v_bai is null then
    perform dfp_integracao.fc_erro('CONFIG_FISCALPROC', 'parâmetros fiscal.tipofiscaliza, rua_nao_informada e bairro_nao_informado são obrigatórios no modo AUTO_FISCAL_LEGADO');
  end if;
  if not exists (select 1 from fiscal.parfiscal where y32_instit = v_instit) then
    perform dfp_integracao.fc_erro('CONFIG_FISCALPROC', 'parfiscal da instituição não configurado (tipo de débito e histórico do auto)');
  end if;
  -- inflator do ano (fc_autodeinfracao exige mesmo com valor variável)
  if not exists (select 1 from issqn.cissqn ci join inflatores.infla i on ci.q04_inflat = i.i02_codigo
                  where ci.q04_anousu = extract(year from v_data) and extract(year from i.i02_data) = extract(year from v_data)) then
    perform dfp_integracao.fc_erro('CONFIG_INFLATOR', 'inflator do exercício não cadastrado (cissqn/infla); o cálculo do auto falharia');
  end if;
  select fp.y29_codtipo, fp.y29_tipoproced, fp.y29_tipoandam into r from fiscal.fiscalproc fp where fp.y29_codtipo = v_fp;
  if not found or r.y29_tipoproced is distinct from 'A' then
    perform dfp_integracao.fc_erro('CONFIG_FISCALPROC', 'procedência fiscal inexistente ou não é de auto (y29_tipoproced = A)', 'dados.ecidade.fiscalproc');
  end if;
  if not exists (select 1 from fiscal.fiscalprocrec x where x.y45_codtipo = v_fp)
     or exists (select 1 from fiscal.fiscalprocrec x where x.y45_codtipo = v_fp
                 and (coalesce(x.y45_vlrfixo, false) or coalesce(x.y45_percentual, false))) then
    perform dfp_integracao.fc_erro('CONFIG_FISCALPROC', 'a procedência fiscal precisa de receita com valor variável (y45_vlrfixo = false, y45_percentual = false)', 'dados.ecidade.fiscalproc');
  end if;
  v_tipoandam := coalesce(nullif(f ->> 'tipoandam', '')::integer, r.y29_tipoandam::integer);
  v_auto := nextval('fiscal.auto_y50_codauto_seq');
  insert into fiscal.auto (y50_codauto, y50_data, y50_hora, y50_obs, y50_setor, y50_nome, y50_dtvenc, y50_numbloco,
                           y50_prazorec, y50_codtipo, y50_instit)
  values (v_auto, coalesce((c ->> 'data_fato')::date, v_data), dfp_integracao.fc_hora(), c ->> 'texto_obs',
          (c ->> 'coddepto')::integer, left(c ->> 'nome', 50), v_venc, left(c ->> 'numbloco', 20), null,
          (f ->> 'tipofiscaliza')::integer, v_instit);
  insert into fiscal.autolocal (y14_codauto, y14_codigo, y14_codi, y14_numero, y14_compl) values (v_auto, v_rua, v_bai, v_num, '');
  insert into fiscal.autoexec (y15_codauto, y15_codigo, y15_codi, y15_numero, y15_compl) values (v_auto, v_rua, v_bai, v_num, '');
  if c ->> 'origem' = 'INSCRICAO' then
    insert into fiscal.autoinscr (y52_codauto, y52_inscr) values (v_auto, (c ->> 'inscr')::integer);
  else
    insert into fiscal.autocgm (y54_codauto, y54_numcgm) values (v_auto, (c ->> 'numcgm')::integer);
  end if;
  insert into fiscal.autotipo (y59_codigo, y59_codauto, y59_codtipo, y59_valor, y59_tipo, y59_fator)
  values (nextval('fiscal.autotipo_y59_codigo_seq'), v_auto, v_fp, v_valor::real, 0, 0);
  insert into fiscal.autorec (y57_codauto, y57_receit, y57_descr, y57_valor)
  select v_auto, x.y45_receit, coalesce(x.y45_descr, 'MULTA'), v_valor::float8 from fiscal.fiscalprocrec x where x.y45_codtipo = v_fp
  on conflict do nothing;
  if v_tipoandam is not null then
    v_andam := nextval('fiscal.fandam_y39_codandam_seq');
    insert into fiscal.fandam (y39_codandam, y39_data, y39_codtipo, y39_obs, y39_id_usuario, y39_hora)
    values (v_andam, v_data, v_tipoandam, 'DFP Campo', (c ->> 'id_usuario')::integer, dfp_integracao.fc_hora());
    insert into fiscal.autoultandam (y16_codauto, y16_codandam) values (v_auto, v_andam);
    insert into fiscal.autoandam (y58_codauto, y58_codandam) values (v_auto, v_andam);
  end if;
  insert into fiscal.autousu (y56_codauto, y56_id_usuario, y56_obs) values (v_auto, (c ->> 'id_usuario')::integer, 'DFP Campo');
  -- conferência prévia (dry-run oficial)
  select round(sum(valor_procedencia)::numeric, 2) into v_prev from public.fc_autodeinfracao_getprocedencias(v_auto, null);
  if v_prev is distinct from round(v_valor, 2) then
    perform dfp_integracao.fc_erro('AUTODEINFRACAO_TEXTO', 'o valor que o e-Cidade calcularia para o auto difere do valor do DFP', null,
                                   jsonb_build_object('previsto', v_prev));
  end if;
  v_ret := public.fc_autodeinfracao(v_auto);
  select y17_numpre into v_numpre from fiscal.autonumpre where y17_codauto = v_auto;
  select round(sum(k00_valor)::numeric, 2) into v_soma from caixa.arrecad where k00_numpre = v_numpre;
  if strpos(coalesce(v_ret, ''), 'Executado') = 0 or v_numpre is null then
    perform dfp_integracao.fc_erro('AUTODEINFRACAO_TEXTO', 'fc_autodeinfracao não executou o cálculo: ' || coalesce(v_ret, '(nulo)'), null,
                                   jsonb_build_object('retorno', v_ret));
  end if;
  if v_soma is distinct from round(v_valor, 2)
     or not exists (select 1 from caixa.arreinstit i where i.k00_numpre = v_numpre and i.k00_instit = v_instit) then
    perform dfp_integracao.fc_erro('POS_VERIFICACAO_FALHOU', 'o débito do auto não confere com o esperado', null,
                                   jsonb_build_object('soma', v_soma));
  end if;
  -- histórico como a tela (fis1_autocalc001.php), com o código configurado (84 fixo vira parâmetro)
  delete from caixa.arrehist where k00_numpre = v_numpre;
  insert into caixa.arrehist (k00_numpre, k00_numpar, k00_hist, k00_dtoper, k00_hora, k00_id_usuario, k00_histtxt, k00_limithist, k00_idhist)
  values (v_numpre, 1, coalesce(nullif(f ->> 'historico_arrehist', '')::integer, 84), v_data, dfp_integracao.fc_hora(),
          (c ->> 'id_usuario')::integer, c ->> 'texto_hist', null, nextval('caixa.arrehist_k00_idhist_seq'));
  select * into r from caixa.arrecad where k00_numpre = v_numpre limit 1;
  return jsonb_build_object('numpre', v_numpre, 'coddiver', null, 'codauto', v_auto, 'receita', r.k00_receit,
                            'tipo_debito', r.k00_tipo, 'historico', r.k00_hist, 'retorno', btrim(v_ret));
end $f$;

-- -----------------------------------------------------------------------------
-- 6. API: fc_implantar_documento (auto.definitivo / auto.simular)
-- -----------------------------------------------------------------------------
-- Entrada: o envelope v2 recebido do DFP + opcional "execucao": {"dry_run": bool}.
-- Saída (sempre jsonb; erros transitórios são relançados para o agente repetir):
--   sucesso:   {ok:true,  evento:'ecidade.debito_lancado'|'ecidade.lancamento_simulado', dados:{...}}
--   rejeição:  {ok:false, evento:'ecidade.lancamento_rejeitado', dados:{codigo, mensagem, campo?, detalhe?, definitivo}}
create or replace function dfp_integracao.fc_implantar_documento(p jsonb)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  ctx jsonb;
  par jsonb;
  d jsonb;
  e jsonb;
  v_evento text;
  v_uuid uuid;
  v_chave text;
  v_tenant text;
  v_doc text;
  v_versao integer;
  v_dry boolean;
  v_res jsonb;
  v_vinc dfp_integracao.vinculo%rowtype;
  v_hoje date;
  v_data date;
  v_venc date;
  v_oper date;
  v_dtconst date;
  v_exerc integer;
  v_valor numeric;
  v_modo text;
  v_proc integer;
  v_fp bigint;
  v_cgm jsonb;
  v_orig jsonb;
  v_pcfg jsonb;
  v_avisos jsonb := '[]'::jsonb;
  v_obs text;
  v_hist text;
  v_acessado integer;
  v_lanc jsonb;
  v_c jsonb;
  v_marca text;
  v_dup record;
  v_sqlstate text; v_msg text; v_det text;
  v_documento text;
  v_resultado text;
  v_sit jsonb;
begin
  -- 1) envelope e fronteira de confiança (sem gravar nada no e-Cidade)
  begin
    ctx := dfp_integracao.fc_envelope(p, array['auto.definitivo', 'auto.simular'], 'dfp.auto.definitivo/2');
  exception when sqlstate 'DF001' then
    get stacked diagnostics v_msg = message_text;
    v_res := dfp_integracao.fc_rejeicao_de_excecao('ecidade.lancamento_rejeitado', 'DF001', v_msg, null);
    perform dfp_integracao.fc_log('fc_implantar_documento', null, left(p ->> 'chave_idempotencia', 300),
                                  left(p #>> '{entidade,id}', 80), null, 'REJEITADO', v_res #>> '{dados,codigo}');
    return v_res;
  end;
  par := ctx -> 'par';
  d := p -> 'dados';
  e := coalesce(d -> 'ecidade', '{}'::jsonb);
  v_evento := ctx ->> 'evento';
  v_uuid := (ctx ->> 'evento_uuid')::uuid;
  v_chave := ctx ->> 'chave';
  v_tenant := ctx ->> 'tenant';
  v_doc := coalesce(ctx ->> 'documento_id', d #>> '{auto,documento_id}');
  v_documento := regexp_replace(coalesce(d #>> '{sujeito_passivo,cpf_cnpj}', ''), '[^0-9]', '', 'g');

  -- 2) idempotência ANTES das regras de negócio: uma reentrega (agente que caiu
  -- entre o commit e o retorno, mesmo dias depois) sempre recebe o resultado
  -- gravado. Serialização (E03) por chave e por documento até o fim da transação.
  -- A chave só é usada se for a do próprio documento (nunca a de outro).
  if v_evento = 'auto.definitivo' and v_doc ~ '^[A-Za-z0-9_-]{1,64}$'
     and v_chave = v_tenant || ':' || v_doc || ':auto.definitivo:v' || coalesce(d ->> 'versao_constituicao', '?') then
    perform pg_advisory_xact_lock(hashtext('dfp:' || v_chave));
    perform pg_advisory_xact_lock(hashtext('dfp:doc:' || v_tenant || ':' || v_doc));
    select * into v_vinc from dfp_integracao.vinculo where chave_idempotencia = v_chave;
    if found then
      v_res := jsonb_build_object('ok', true, 'evento', 'ecidade.debito_lancado', 'simulado', false,
                 'dados', v_vinc.dados_retorno || jsonb_build_object('ja_existia', true,
                          'avisos', coalesce(v_vinc.dados_retorno -> 'avisos', '[]'::jsonb)
                                    || case when v_vinc.ativo then '[]'::jsonb else jsonb_build_array(jsonb_build_object('codigo', 'VINCULO_CANCELADO')) end));
      perform dfp_integracao.fc_log('fc_implantar_documento', v_uuid, v_chave, v_doc, nullif(v_documento, ''), 'JA_EXISTIA', null);
      return v_res;
    end if;
  end if;

  begin
    -- dry-run efetivo = o mais restritivo (E3): evento de simulação, payload ou agente
    if coalesce(e ->> 'dry_run', 'false') not in ('true', 'false') or coalesce(p #>> '{execucao,dry_run}', 'false') not in ('true', 'false')
       or coalesce(p ->> 'dry_run', 'false') not in ('true', 'false') then
      perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'dry_run deve ser booleano', 'dry_run');
    end if;
    v_dry := v_evento = 'auto.simular' or coalesce((e ->> 'dry_run')::boolean, false)
             or coalesce((p #>> '{execucao,dry_run}')::boolean, false) or coalesce((p ->> 'dry_run')::boolean, false);
    -- 2) validações de forma e de negócio que não dependem de gravar
    if v_doc is null or v_doc !~ '^[A-Za-z0-9_-]{1,64}$' or v_doc is distinct from coalesce(d #>> '{auto,documento_id}', v_doc) then
      perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'documento_id ausente, inválido ou divergente entre envelope e dados', 'dados.auto.documento_id');
    end if;
    v_versao := dfp_integracao.fc_json_int(d ->> 'versao_constituicao', 'dados.versao_constituicao');
    if v_versao < 1 or v_versao > 999 then
      perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'versao_constituicao fora do intervalo', 'dados.versao_constituicao');
    end if;
    if v_evento = 'auto.definitivo' and v_chave is distinct from (v_tenant || ':' || v_doc || ':auto.definitivo:v' || v_versao) then
      perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'chave_idempotencia não corresponde a {tenant}:{documento}:auto.definitivo:v{versao}', 'chave_idempotencia');
    end if;
    if v_evento = 'auto.simular' and (v_chave is null or left(v_chave, length(v_tenant || ':' || v_doc || ':auto.simular:')) <> v_tenant || ':' || v_doc || ':auto.simular:') then
      perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'chave_idempotencia de simulação inválida', 'chave_idempotencia');
    end if;
    if not v_dry and not coalesce((par ->> 'lancamento_real_habilitado')::boolean, false) then
      perform dfp_integracao.fc_erro('LANCAMENTO_REAL_DESABILITADO',
        'o DBA ainda não habilitou lançamentos reais neste banco (lancamento_real_habilitado); só simulação');
    end if;
    begin
      v_valor := (d #>> '{valor,definitivo}')::numeric;
    exception when others then
      v_valor := null;
    end;
    if v_valor is null or v_valor <= 0 or v_valor <> round(v_valor, 2) or v_valor > 999999999.99 then
      perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'valor.definitivo precisa ser número positivo com até 2 casas', 'dados.valor.definitivo');
    end if;
    if v_valor > coalesce((par ->> 'valor_maximo')::numeric, 50000) then
      perform dfp_integracao.fc_erro('VALOR_ACIMA_DO_LIMITE', 'valor acima do teto configurado pelo DBA; conferência humana',
                                     'dados.valor.definitivo', jsonb_build_object('teto', (par ->> 'valor_maximo')::numeric));
    end if;
    v_hoje := dfp_integracao.fc_hoje();
    v_data := coalesce(dfp_integracao.fc_json_data(d #>> '{cobranca,data_lancamento}', 'dados.cobranca.data_lancamento', false), v_hoje);
    -- E15: a data do lançamento é a data LOCAL do município. Data no futuro
    -- (relógio/fuso errado) é recusada; data passada há mais de 1 dia é
    -- entrega atrasada (agente parado): lança com a data de hoje e avisa.
    if v_data > v_hoje + 1 then
      perform dfp_integracao.fc_erro('DATA_LANCAMENTO_DIVERGENTE', 'data_lancamento à frente da data local do município (relógio ou fuso errado)',
                                     'dados.cobranca.data_lancamento', jsonb_build_object('hoje_local', v_hoje));
    elsif v_data < v_hoje - 1 then
      v_avisos := v_avisos || jsonb_build_object('codigo', 'DATA_LANCAMENTO_AJUSTADA', 'informada', v_data, 'usada', v_hoje);
      v_data := v_hoje;
    end if;
    v_venc := dfp_integracao.fc_json_data(d #>> '{cobranca,vencimento_pagamento}', 'dados.cobranca.vencimento_pagamento');
    v_dtconst := dfp_integracao.fc_json_data(d #>> '{processo,data_constituicao_definitiva}', 'dados.processo.data_constituicao_definitiva');
    v_oper := coalesce(dfp_integracao.fc_json_data(d #>> '{cobranca,data_base_valor}', 'dados.cobranca.data_base_valor', false), v_dtconst);
    v_exerc := coalesce(dfp_integracao.fc_json_int(d #>> '{cobranca,exercicio}', 'dados.cobranca.exercicio', false),
                        extract(year from v_dtconst)::integer);
    if v_exerc < 1990 or v_exerc > extract(year from v_hoje)::integer + 1 then
      perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'exercício fora do intervalo', 'dados.cobranca.exercicio');
    end if;
    if v_venc < v_data then
      v_avisos := v_avisos || jsonb_build_object('codigo', 'VENCIMENTO_ANTERIOR_AO_LANCAMENTO', 'vencimento', v_venc);
    end if;
    v_modo := upper(coalesce(nullif(e ->> 'modo_lancamento', ''), 'DIVERSOS'));
    if v_modo not in ('DIVERSOS', 'AUTO_FISCAL_LEGADO')
       or not (to_jsonb(v_modo) <@ coalesce(par -> 'modos_permitidos', '["DIVERSOS"]'::jsonb)) then
      perform dfp_integracao.fc_erro('CONFIG_DIVERGENTE', 'modo de lançamento não autorizado neste banco', 'dados.ecidade.modo_lancamento');
    end if;
    if v_modo = 'DIVERSOS' then
      v_proc := dfp_integracao.fc_json_int(e ->> 'procdiver', 'dados.ecidade.procdiver');
      if not (to_jsonb(v_proc) <@ coalesce(par -> 'procdiver_permitidas', '[]'::jsonb)) then
        perform dfp_integracao.fc_erro('PROCDIVER_NAO_AUTORIZADA', 'procedência de diversos fora da lista autorizada pelo DBA', 'dados.ecidade.procdiver');
      end if;
    else
      v_fp := dfp_integracao.fc_json_int(e ->> 'fiscalproc', 'dados.ecidade.fiscalproc');
      if not (to_jsonb(v_fp) <@ coalesce(par -> 'fiscalproc_permitidas', '[]'::jsonb)) then
        perform dfp_integracao.fc_erro('PROCDIVER_NAO_AUTORIZADA', 'procedência fiscal fora da lista autorizada pelo DBA', 'dados.ecidade.fiscalproc');
      end if;
    end if;
  exception when sqlstate 'DF001' then
    get stacked diagnostics v_msg = message_text;
    v_res := dfp_integracao.fc_rejeicao_de_excecao('ecidade.lancamento_rejeitado', 'DF001', v_msg, null);
    perform dfp_integracao.fc_log('fc_implantar_documento', v_uuid, v_chave, v_doc, nullif(v_documento, ''), 'REJEITADO', v_res #>> '{dados,codigo}');
    return v_res;
  end;

  -- 3) serialização também para a simulação (idempotente se já travado acima)
  perform pg_advisory_xact_lock(hashtext('dfp:' || v_chave));
  perform pg_advisory_xact_lock(hashtext('dfp:doc:' || v_tenant || ':' || v_doc));

  -- 4) execução numa subtransação: qualquer falha desfaz TUDO o que foi gravado
  begin
    if v_evento = 'auto.definitivo' and exists (select 1 from dfp_integracao.vinculo
                                                 where tenant_id = v_tenant and documento_id = v_doc and versao = v_versao) then
      perform dfp_integracao.fc_erro('DUPLICIDADE_SUSPEITA', 'esta versão do documento já tem vínculo com outra chave de idempotência');
    end if;
    if v_evento = 'auto.definitivo'
       and exists (select 1 from dfp_integracao.vinculo where tenant_id = v_tenant and documento_id = v_doc and ativo and versao <> v_versao) then
      perform dfp_integracao.fc_erro('VERSAO_ANTERIOR_ATIVA', 'há débito ativo de outra versão deste auto; cancele-o antes (SINTESE §3.6)', null,
        (select jsonb_build_object('versao', versao, 'numpre', numpre) from dfp_integracao.vinculo
          where tenant_id = v_tenant and documento_id = v_doc and ativo and versao <> v_versao limit 1));
    end if;
    if v_evento = 'auto.simular' and exists (select 1 from dfp_integracao.vinculo where tenant_id = v_tenant and documento_id = v_doc and ativo) then
      v_avisos := v_avisos || (select jsonb_build_object('codigo', 'JA_LANCADO', 'versao', versao, 'numpre', numpre)
                                 from dfp_integracao.vinculo where tenant_id = v_tenant and documento_id = v_doc and ativo
                                order by versao desc limit 1);
    end if;
    if v_modo = 'DIVERSOS' then
      v_pcfg := dfp_integracao.fc_validar_procdiver(v_proc, (par ->> 'instit')::integer, v_data, e, par);
    end if;
    v_acessado := null;
    perform dfp_integracao.fc_sessao_abrir((par ->> 'instit')::integer, (par ->> 'id_usuario')::integer,
                                           nullif(par ->> 'coddepto', '')::integer, par ->> 'login', v_data, v_acessado);
    -- devedor (CGM) e origem
    v_cgm := dfp_integracao.fc_resolver_cgm(d -> 'sujeito_passivo', coalesce(e -> 'cgm', '{}'::jsonb), par, v_data);
    v_avisos := v_avisos || coalesce(v_cgm -> 'avisos', '[]'::jsonb);
    v_orig := dfp_integracao.fc_origem(coalesce(e ->> 'origem_preferida', 'CGM'), d -> 'sujeito_passivo', (v_cgm ->> 'numcgm')::integer, par);
    v_avisos := v_avisos || coalesce(v_orig -> 'avisos', '[]'::jsonb);
    -- duplicidade manual (camada 4, E13): só depois de saber o CGM, por índice
    v_marca := '[DFP:' || v_doc || ']';
    if v_modo = 'DIVERSOS' then
      select * into v_dup from dfp_integracao.fc_diverso_marcado((v_cgm ->> 'numcgm')::integer,
               array(select jsonb_array_elements_text(coalesce(par -> 'procdiver_permitidas', '[]'::jsonb))::integer), v_marca) limit 1;
      if found then
        perform dfp_integracao.fc_erro('DUPLICIDADE_SUSPEITA', 'já existe diverso com o marcador deste documento e sem vínculo (lançamento manual?)',
                                       null, jsonb_build_object('coddiver', v_dup.coddiver, 'numpre', v_dup.numpre));
      end if;
    elsif exists (select 1 from fiscal.auto a where a.y50_instit = (par ->> 'instit')::integer and strpos(a.y50_obs, v_marca) > 0
                     and not exists (select 1 from dfp_integracao.vinculo v where v.codauto = a.y50_codauto)
                     and a.y50_data >= v_data - 400) then
      perform dfp_integracao.fc_erro('DUPLICIDADE_SUSPEITA', 'já existe auto fiscal com o marcador deste documento e sem vínculo');
    end if;
    v_obs := dfp_integracao.fc_texto_obs(e ->> 'texto_obs', d #>> '{auto,numero}', d #>> '{processo,processo_sei}', v_doc);
    v_hist := dfp_integracao.fc_saneia('DFP Campo - Auto de Infração nº ' || coalesce(d #>> '{auto,numero}', '?')
                                       || coalesce(' - Processo SEI nº ' || nullif(d #>> '{processo,processo_sei}', ''), '')
                                       || ' - Doc ' || v_doc, false, 400);
    v_c := jsonb_build_object('numcgm', v_cgm -> 'numcgm', 'instit', par -> 'instit', 'id_usuario', par -> 'id_usuario',
             'coddepto', par -> 'coddepto', 'valor', v_valor, 'vencimento', v_venc, 'data_lancamento', v_data,
             'data_base_valor', v_oper, 'exercicio', v_exerc, 'procdiver', v_proc, 'fiscalproc', v_fp,
             'procdiver_cfg', v_pcfg, 'origem', v_orig ->> 'origem', 'inscr', v_orig -> 'inscr', 'matric', v_orig -> 'matric',
             'texto_obs', v_obs, 'texto_hist', v_hist, 'historico_arrehist', par -> 'historico_arrehist',
             'gravar_db_acount', coalesce(par -> 'gravar_db_acount', 'true'::jsonb), 'acessado', v_acessado,
             'par', par, 'nome', dfp_integracao.fc_abreviar_nome(d #>> '{sujeito_passivo,nome}', 50),
             'numero_endereco', d #>> '{sujeito_passivo,domicilio,numero}', 'data_fato', d #>> '{auto,data_fato}',
             'numbloco', case when coalesce(d #>> '{auto,ano}', '') ~ '^[0-9]{4}$' and coalesce(d #>> '{auto,seq_num}', '') ~ '^[0-9]{1,9}$'
                              then (d #>> '{auto,ano}') || lpad(d #>> '{auto,seq_num}', 6, '0')
                              else left(regexp_replace(coalesce(d #>> '{auto,numero}', ''), '[^0-9]', '', 'g'), 20) end);
    if v_modo = 'DIVERSOS' then
      v_lanc := dfp_integracao.fc_lancar_diversos(v_c);
    else
      v_lanc := dfp_integracao.fc_lancar_auto_fiscal(v_c);
      v_pcfg := jsonb_build_object('receita', v_lanc -> 'receita', 'tipo_debito', v_lanc -> 'tipo_debito', 'historico', v_lanc -> 'historico');
    end if;
    v_res := jsonb_build_object(
      'modo', v_modo, 'numpre', (v_lanc ->> 'numpre')::integer, 'numpar', jsonb_build_array(1), 'numtot', 1,
      'coddiver', v_lanc -> 'coddiver', 'codauto', v_lanc -> 'codauto', 'numcgm', (v_cgm ->> 'numcgm')::integer,
      'origem', v_orig ->> 'origem', 'inscr', v_orig -> 'inscr', 'matric', v_orig -> 'matric',
      'receita', v_pcfg -> 'receita', 'tipo_debito', v_pcfg -> 'tipo_debito', 'historico', v_pcfg -> 'historico',
      'valor_lancado', v_valor, 'vencimento', v_venc, 'data_lancamento', v_data, 'exercicio', v_exerc,
      'cgm_criado', coalesce((v_cgm ->> 'criado')::boolean, false), 'ja_existia', false, 'avisos', v_avisos);
    if v_dry then
      -- simulação: devolve o previsto e desfaz tudo (não consome idempotência - E3)
      raise exception using errcode = 'DF900', message = v_res::text;
    end if;
    insert into dfp_integracao.vinculo (tenant_id, documento_id, versao, chave_idempotencia, evento_uuid, modo, instit, numcgm,
                                        origem, inscr, matric, coddiver, codauto, numpre, procdiver, receita, tipo_debito,
                                        historico, valor, vencimento, data_lancamento, texto_obs, dados_retorno)
    values (v_tenant, v_doc, v_versao, v_chave, v_uuid, v_modo, (par ->> 'instit')::integer, (v_cgm ->> 'numcgm')::integer,
            v_orig ->> 'origem', (v_orig ->> 'inscr')::integer, (v_orig ->> 'matric')::integer,
            (v_lanc ->> 'coddiver')::integer, (v_lanc ->> 'codauto')::integer, (v_lanc ->> 'numpre')::integer, v_proc,
            (v_pcfg ->> 'receita')::integer, (v_pcfg ->> 'tipo_debito')::integer, (v_pcfg ->> 'historico')::integer,
            v_valor, v_venc, v_data, v_obs, v_res);
    insert into dfp_integracao.evento_processado (evento_uuid, chave_idempotencia, tipo, resultado)
    values (v_uuid, v_chave, v_evento, v_res)
    on conflict do nothing;
    -- situação inicial já registrada: a varredura só envia mudanças (E27)
    v_sit := dfp_integracao.fc_situacao_debito((v_lanc ->> 'numpre')::integer, null, null);
    if v_sit ->> 'ok' = 'true' then
      update dfp_integracao.vinculo
         set situacao = v_sit #>> '{dados,situacao}', situacao_detalhe = v_sit -> 'dados',
             situacao_hash = dfp_integracao.fc_hash_situacao(v_sit -> 'dados'), verificado_em = now()
       where chave_idempotencia = v_chave;
    end if;
    v_res := jsonb_build_object('ok', true, 'evento', 'ecidade.debito_lancado', 'simulado', false, 'dados', v_res);
    v_resultado := 'OK';
  exception
    when sqlstate 'DF900' then
      get stacked diagnostics v_msg = message_text;
      v_res := jsonb_build_object('ok', true, 'evento', 'ecidade.lancamento_simulado', 'simulado', true,
                                  'dados', v_msg::jsonb || jsonb_build_object('simulado', true));
      v_resultado := 'SIMULADO';
    when others then
      get stacked diagnostics v_sqlstate = returned_sqlstate, v_msg = message_text, v_det = pg_exception_detail;
      if dfp_integracao.fc_transitorio(v_sqlstate) then
        perform dfp_integracao.fc_sessao_fechar();
        raise;
      end if;
      v_res := dfp_integracao.fc_rejeicao_de_excecao('ecidade.lancamento_rejeitado', v_sqlstate, v_msg, v_det);
      v_resultado := 'REJEITADO';
  end;
  perform dfp_integracao.fc_sessao_fechar();
  perform dfp_integracao.fc_log('fc_implantar_documento', v_uuid, v_chave, v_doc, nullif(v_documento, ''), v_resultado,
                                v_res #>> '{dados,codigo}');
  return v_res;
end $f$;

-- -----------------------------------------------------------------------------
-- 7. Situação do débito (§1.6; E4, E5, E8, E9) - só leitura
-- -----------------------------------------------------------------------------

-- Estado de um numpre, sem seguir cadeia. Usa a PL oficial fc_statusdebitos.
create or replace function dfp_integracao.fc_estado_numpre(p_numpre integer)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  v_ab int := 0; v_pg int := 0; v_ca int := 0; v_pr int := 0; v_bl int := 0; v_dv int := 0; v_sus int := 0;
  r record;
begin
  for r in select rtstatus, count(*) as n from public.fc_statusdebitos(p_numpre, null, null, null, false) group by rtstatus loop
    case r.rtstatus
      when 'ABERTO' then v_ab := r.n;
      when 'PAGO' then v_pg := r.n;
      when 'CANCELADO' then v_ca := r.n;
      when 'PRESCRITO' then v_pr := r.n;
      when 'BLOQUEADO' then v_bl := r.n;
      when 'DIVIDA' then v_dv := r.n;
      else null;
    end case;
  end loop;
  if to_regclass('arrecadacao.arresusp') is not null then
    select count(*) into v_sus from arrecadacao.arresusp s join arrecadacao.suspensao u on u.ar18_sequencial = s.k00_suspensao
     where s.k00_numpre = p_numpre and u.ar18_situacao = 1;
  end if;
  return jsonb_build_object('aberto', v_ab, 'pago', v_pg, 'cancelado', v_ca, 'prescrito', v_pr, 'bloqueado', v_bl,
                            'divida', v_dv, 'suspenso', v_sus,
                            'arreold', (select count(*) from caixa.arreold where k00_numpre = p_numpre));
end $f$;

-- Termo de parcelamento vigente a partir de um termo (E8): situação 3
-- (reparcelado) segue termoreparc até o termo ativo; 2 (anulado) = rompido.
create or replace function dfp_integracao.fc_termo_vigente(p_parcel integer)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  t record;
  v_parcel integer := p_parcel;
  i integer;
  v_novo integer;
begin
  for i in 1..5 loop
    select v07_parcel, v07_situacao, v07_numpre, v07_totpar into t from divida.termo where v07_parcel = v_parcel;
    if not found then return null; end if;
    if coalesce(t.v07_situacao, 1) = 3 then
      select v08_parcel into v_novo from divida.termoreparc where v08_parcelorigem = v_parcel order by v08_sequencial desc limit 1;
      if v_novo is null then
        return jsonb_build_object('termo', t.v07_parcel, 'situacao', 'REPARCELADO', 'numpre', t.v07_numpre, 'parcelas', t.v07_totpar);
      end if;
      v_parcel := v_novo;
      continue;
    end if;
    return jsonb_build_object('termo', t.v07_parcel,
             'situacao', case coalesce(t.v07_situacao, 1) when 1 then 'ATIVO' when 2 then 'ANULADO' else 'SITUACAO_' || t.v07_situacao end,
             'numpre', t.v07_numpre, 'parcelas', t.v07_totpar,
             'parcelas_pagas', (select count(distinct k00_numpar) from caixa.arrepaga where k00_numpre = t.v07_numpre),
             'parcelas_abertas', (select count(distinct k00_numpar) from caixa.arrecad where k00_numpre = t.v07_numpre),
             'origem_reparcelamento', case when v_parcel <> p_parcel then p_parcel end);
  end loop;
  return null;
end $f$;

-- Interpreta o retorno de fc_calcula (posições fixas, db_sql.php:845-868).
-- Código diferente de '1' (E9) ou correção negativa (inflator ausente: a PL
-- devolve -1) -> valor indisponível, com aviso.
create or replace function dfp_integracao.fc_interpretar_calcula(p_ret text)
returns jsonb language plpgsql immutable security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  v_cod text := left(coalesce(p_ret, ''), 1);
  h numeric; c numeric; j numeric; m numeric; ds numeric;
begin
  if v_cod <> '1' then
    return jsonb_build_object('aviso', 'CALCULO_INDISPONIVEL_' || coalesce(nullif(v_cod, ''), 'X'));
  end if;
  begin
    h := coalesce(nullif(btrim(substr(p_ret, 2, 13)), '')::numeric, 0);
    c := coalesce(nullif(btrim(substr(p_ret, 15, 13)), '')::numeric, 0);
    j := coalesce(nullif(btrim(substr(p_ret, 28, 13)), '')::numeric, 0);
    m := coalesce(nullif(btrim(substr(p_ret, 41, 13)), '')::numeric, 0);
    ds := coalesce(nullif(btrim(substr(p_ret, 54, 13)), '')::numeric, 0);
  exception when others then
    return jsonb_build_object('aviso', 'CALCULO_INDISPONIVEL_FORMATO');
  end;
  if h < 0 or c < 0 or j < 0 or m < 0 or ds < 0 then
    return jsonb_build_object('aviso', 'CALCULO_INDISPONIVEL_INFLATOR');
  end if;
  return jsonb_build_object('vlrhis', h, 'vlrcor', c, 'juros', j, 'multa', m, 'desconto', ds);
end $f$;

-- Valor atualizado (E9): fc_calcula por receita real de cada linha do arrecad.
create or replace function dfp_integracao.fc_valor_atualizado(p_numpre integer, p_data date)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  r record;
  x jsonb;
  h numeric := 0; c numeric := 0; j numeric := 0; m numeric := 0; ds numeric := 0;
  v_n int := 0;
begin
  for r in select distinct k00_numpar, k00_receit from caixa.arrecad where k00_numpre = p_numpre order by 1, 2 loop
    x := dfp_integracao.fc_interpretar_calcula(
           public.fc_calcula(p_numpre, r.k00_numpar, r.k00_receit, p_data, p_data, extract(year from p_data)::integer));
    if x ? 'aviso' then
      return jsonb_build_object('total', null, 'aviso', x ->> 'aviso');
    end if;
    h := h + (x ->> 'vlrhis')::numeric; c := c + (x ->> 'vlrcor')::numeric; j := j + (x ->> 'juros')::numeric;
    m := m + (x ->> 'multa')::numeric; ds := ds + (x ->> 'desconto')::numeric;
    v_n := v_n + 1;
  end loop;
  if v_n = 0 then
    return null;
  end if;
  return jsonb_build_object('data', p_data, 'vlrhis', round(h, 2), 'vlrcor', round(c, 2), 'juros', round(j, 2),
                            'multa', round(m, 2), 'desconto', round(ds, 2), 'total', round(c + j + m - ds, 2));
end $f$;

-- Núcleo da leitura de situação: segue o numpre de destino (diverso -> cobrança
-- administrativa -> dívida -> parcelamento/execução), profundidade máxima 5.
create or replace function dfp_integracao.fc_situacao_calcular(p_numpre integer, p_coddiver integer, p_hoje date)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  v_numpre integer := p_numpre;
  v_coddiver integer := p_coddiver;
  v_cadeia jsonb := '[]'::jsonb;
  v_avisos jsonb := '[]'::jsonb;
  v_pend jsonb := '[]'::jsonb;
  v_situ text;
  v_motivo text;
  v_bloq boolean := false;
  v_pag jsonb; v_parc jsonb; v_cob jsonb; v_div jsonb; v_cda jsonb; v_exec jsonb; v_val jsonb;
  st jsonb;
  t jsonb;
  v_nivel integer := 0;
  v_ctx text := 'LANCADO';
  r record;
  v_cod integer;
  v_novo integer;
  v_ini integer;
begin
  loop
    v_nivel := v_nivel + 1;
    if v_nivel > 6 then
      v_avisos := v_avisos || jsonb_build_object('codigo', 'CADEIA_PROFUNDA');
      exit;
    end if;
    v_cadeia := v_cadeia || to_jsonb(v_numpre);
    st := dfp_integracao.fc_estado_numpre(v_numpre);
    v_bloq := v_bloq or (st ->> 'bloqueado')::int > 0;
    if v_coddiver is null then
      select dv05_coddiver into v_coddiver from diversos.diversos where dv05_numpre = v_numpre;
    end if;

    -- parcelamento do diverso (termodiver) ou da dívida (termodiv) / inicial (termoini)
    t := null;
    if v_coddiver is not null then
      select dfp_integracao.fc_termo_vigente(td.dv10_parcel) into t
        from divida.termodiver td where td.dv10_coddiver = v_coddiver order by td.dv10_parcel desc limit 1;
    end if;
    if t is null and v_div is not null then
      select dfp_integracao.fc_termo_vigente(td.parcel) into t
        from divida.termodiv td where td.coddiv = (v_div ->> 'coddiv')::integer order by td.parcel desc limit 1;
      if t is null and v_exec is not null then
        select dfp_integracao.fc_termo_vigente(ti.parcel) into t
          from divida.termoini ti where ti.inicial = (v_exec ->> 'inicial')::integer order by ti.parcel desc limit 1;
      end if;
    end if;
    if t is not null and t ->> 'situacao' in ('ATIVO', 'REPARCELADO') and (st ->> 'aberto')::int = 0 then
      v_parc := t;
      if (t ->> 'parcelas_abertas')::int = 0 and (t ->> 'parcelas_pagas')::int > 0
         and (t ->> 'parcelas_pagas')::int >= coalesce((t ->> 'parcelas')::int, 1) then
        v_situ := 'PAGO'; v_motivo := 'PAGAMENTO';
        v_pag := (select jsonb_build_object('data', max(k00_dtpaga), 'valor_total', round(sum(k00_valor)::numeric, 2))
                    from caixa.arrepaga where k00_numpre = (t ->> 'numpre')::integer);
      else
        v_situ := 'PARCELADO';
        v_val := dfp_integracao.fc_valor_atualizado((t ->> 'numpre')::integer, p_hoje);
      end if;
      v_cadeia := v_cadeia || (t -> 'numpre');
      exit;
    elsif t is not null and t ->> 'situacao' = 'ANULADO' then
      v_avisos := v_avisos || jsonb_build_object('codigo', 'PARCELAMENTO_ROMPIDO', 'termo', t -> 'termo');
    end if;

    -- suspensão judicial
    if (st ->> 'suspenso')::int > 0 and (st ->> 'aberto')::int = 0 then
      v_situ := 'SUSPENSO_JUDICIAL';
      exit;
    end if;

    -- ainda em aberto neste numpre
    if (st ->> 'aberto')::int > 0 then
      v_situ := v_ctx;
      v_val := dfp_integracao.fc_valor_atualizado(v_numpre, p_hoje);
      exit;
    end if;

    -- cobrança administrativa: novo diverso com procdiver de cobrança
    select o.dv13_diversos, d.dv05_numpre into v_cod, v_novo
      from diversos.diverimportaold o
      join diversos.diversos d on d.dv05_coddiver = o.dv13_diversos
      join diversos.procdiver pd on pd.dv09_procdiver = d.dv05_procdiver and pd.dv09_cobranca
     where o.dv13_numpre = v_numpre
     order by o.dv13_sequencial desc limit 1;
    if v_novo is not null then
      v_cob := jsonb_build_object('coddiver', v_cod, 'numpre', v_novo);
      v_ctx := 'COBRANCA_ADMINISTRATIVA';
      v_numpre := v_novo; v_coddiver := v_cod; v_novo := null; v_cod := null;
      continue;
    end if;

    -- dívida ativa (arreold x divold)
    if (st ->> 'divida')::int > 0 then
      select dv.v01_coddiv, dv.v01_exerc, dv.v01_dtinsc, dv.v01_livro, dv.v01_folha, dv.v01_numpre, dv.v01_proced, dv.v01_numcgm,
             pr.v03_tributaria
        into r
        from divida.divold o join divida.divida dv on dv.v01_coddiv = o.k10_coddiv
        left join divida.proced pr on pr.v03_codigo = dv.v01_proced
       where o.k10_numpre = v_numpre
       order by dv.v01_coddiv desc limit 1;
      if r.v01_coddiv is not null then
        v_div := jsonb_build_object('coddiv', r.v01_coddiv, 'exercicio', r.v01_exerc, 'dtinsc', r.v01_dtinsc,
                                    'livro', r.v01_livro, 'folha', r.v01_folha, 'numpre', r.v01_numpre, 'proced', r.v01_proced);
        if r.v03_tributaria is distinct from 2 then
          v_pend := v_pend || jsonb_build_object('codigo', 'PROCEDENCIA_DIVIDA_INCOMPATIVEL', 'proced', r.v01_proced,
                                                 'v03_tributaria', r.v03_tributaria,
                                                 'mensagem', 'multa não tributária inscrita sob procedência tributária: aviso à Procuradoria');
        end if;
        select c.v13_certid into v_cod from divida.certdiv cd join divida.certid c on c.v13_certid = cd.v14_certid
         where cd.v14_coddiv = r.v01_coddiv order by c.v13_certid desc limit 1;
        if v_cod is not null then
          v_cda := (select jsonb_build_object('numero', c.v13_certid, 'data_emissao', c.v13_dtemis) from divida.certid c where c.v13_certid = v_cod);
        end if;
        select i.v50_inicial into v_ini
          from juridico.inicial i
         where i.v50_inicial in (select v59_inicial from juridico.inicialnumpre where v59_numpre = r.v01_numpre
                                 union select v51_inicial from juridico.inicialcert
                                        where v51_certidao in (select v14_certid from divida.certdiv where v14_coddiv = r.v01_coddiv))
         order by i.v50_inicial desc limit 1;
        if v_ini is not null then
          v_exec := jsonb_build_object('inicial', v_ini, 'processo_foro',
                      (select pf.v70_codforo from juridico.processoforoinicial pfi
                         join juridico.processoforo pf on pf.v70_sequencial = pfi.v71_processoforo
                        where pfi.v71_inicial = v_ini and not pfi.v71_anulado and not pf.v70_anulado
                        order by pfi.v71_sequencial desc limit 1));
          v_ctx := 'EXECUCAO_FISCAL';
        else
          v_ctx := 'DIVIDA_ATIVA';
        end if;
        v_numpre := r.v01_numpre; v_coddiver := null; v_cod := null; v_ini := null;
        continue;
      end if;
    end if;

    -- baixado neste numpre
    if (st ->> 'pago')::int > 0 then
      v_situ := 'PAGO'; v_motivo := 'PAGAMENTO';
      v_pag := (select jsonb_build_object('data', max(k00_dtpaga), 'valor_total', round(sum(k00_valor)::numeric, 2))
                  from caixa.arrepaga where k00_numpre = v_numpre);
    elsif (st ->> 'cancelado')::int > 0 then
      v_situ := 'EXTINTO'; v_motivo := 'CANCELADO';
    elsif (st ->> 'prescrito')::int > 0 then
      v_situ := 'EXTINTO'; v_motivo := 'PRESCRICAO';
    else
      v_situ := null;   -- sem rastro: o débito não existe (ou foi apagado fora do fluxo oficial)
    end if;
    exit;
  end loop;

  if v_situ is null then
    return jsonb_build_object('encontrado', false, 'cadeia', v_cadeia, 'avisos', v_avisos);
  end if;
  return jsonb_strip_nulls(jsonb_build_object(
    'encontrado', true, 'situacao', v_situ, 'motivo_extincao', v_motivo, 'bloqueado', v_bloq,
    'pagamento', v_pag, 'parcelamento', v_parc, 'cobranca_adm', v_cob, 'divida', v_div, 'cda', v_cda,
    'execucao', v_exec, 'valor_atualizado', case when v_val ? 'aviso' then null else v_val end,
    'cadeia', v_cadeia,
    'avisos', v_avisos || case when v_val ? 'aviso' then jsonb_build_array(jsonb_build_object('codigo', v_val ->> 'aviso')) else '[]'::jsonb end,
    'pendencias', v_pend)) || jsonb_build_object('bloqueado', v_bloq);
end $f$;

-- API: situação de um débito. Só débitos de origem DFP (vínculo ou marcador
-- [DFP:...] no diverso/auto): a função não vira oráculo financeiro.
create or replace function dfp_integracao.fc_situacao_debito(p_numpre integer, p_coddiver integer default null, p_codauto integer default null)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  par jsonb := dfp_integracao.fc_parametros();
  v_numpre integer := p_numpre;
  v_vinc dfp_integracao.vinculo%rowtype;
  v_res jsonb;
  v_hoje date := dfp_integracao.fc_hoje();
  v_atual integer;
  v_pend jsonb;
begin
  if par ->> 'instit' is null then
    return dfp_integracao.fc_rejeicao('ecidade.situacao_rejeitada', 'CONFIG_AUSENTE', 'o DBA ainda não configurou o pacote');
  end if;
  if v_numpre is null and p_codauto is not null then
    select y17_numpre into v_numpre from fiscal.autonumpre where y17_codauto = p_codauto;
  end if;
  if v_numpre is null and p_coddiver is not null then
    select v.numpre into v_numpre from dfp_integracao.vinculo v where v.coddiver = p_coddiver;
  end if;
  select * into v_vinc from dfp_integracao.vinculo where numpre = v_numpre;
  if not found and not exists (select 1 from diversos.diversos d where d.dv05_numpre = v_numpre and strpos(d.dv05_obs, '[DFP:') > 0
                                  and d.dv05_instit = (par ->> 'instit')::integer)
     and not exists (select 1 from fiscal.autonumpre n join fiscal.auto a on a.y50_codauto = n.y17_codauto
                      where n.y17_numpre = v_numpre and strpos(a.y50_obs, '[DFP:') > 0) then
    return dfp_integracao.fc_rejeicao('ecidade.situacao_rejeitada', 'NAO_ENCONTRADO', 'débito sem vínculo nem marcador do DFP neste banco');
  end if;
  perform dfp_integracao.fc_sessao_abrir((par ->> 'instit')::integer, (par ->> 'id_usuario')::integer,
                                         nullif(par ->> 'coddepto', '')::integer, par ->> 'login', v_hoje, null);
  v_res := dfp_integracao.fc_situacao_calcular(v_numpre, coalesce(p_coddiver, v_vinc.coddiver), v_hoje);
  perform dfp_integracao.fc_sessao_fechar();
  if not coalesce((v_res ->> 'encontrado')::boolean, false) then
    return dfp_integracao.fc_rejeicao('ecidade.situacao_rejeitada', 'NAO_ENCONTRADO', 'nenhum rastro do débito no e-Cidade',
                                      null, jsonb_build_object('numpre', v_numpre));
  end if;
  -- E4: devedor do débito mudou (troca de titular da inscrição, por exemplo)
  if v_vinc.id is not null and v_res ->> 'situacao' not in ('PAGO', 'EXTINTO') then
    select k00_numcgm into v_atual from caixa.arrecad
     where k00_numpre = (v_res -> 'cadeia' ->> (jsonb_array_length(v_res -> 'cadeia') - 1))::integer limit 1;
    if v_atual is null and v_res ? 'divida' then
      select v01_numcgm into v_atual from divida.divida where v01_coddiv = (v_res #>> '{divida,coddiv}')::integer;
    end if;
    if v_atual is not null and public.fc_cgmcorreto(v_atual) is distinct from public.fc_cgmcorreto(v_vinc.numcgm) then
      v_pend := jsonb_build_object('codigo', 'TITULAR_ALTERADO', 'numcgm_autuado', v_vinc.numcgm, 'numcgm_atual', v_atual,
                                   'mensagem', 'o devedor do débito no e-Cidade não é mais o autuado; bloquear CDA e avisar a Fazenda');
      v_res := jsonb_set(v_res, '{pendencias}', coalesce(v_res -> 'pendencias', '[]'::jsonb) || v_pend);
    end if;
  end if;
  return jsonb_build_object('ok', true, 'evento', 'ecidade.situacao_atualizada',
           'documento_id', v_vinc.documento_id, 'versao', v_vinc.versao,
           'dados', (v_res - 'encontrado') || jsonb_build_object('numpre', v_numpre));
end $f$;

-- -----------------------------------------------------------------------------
-- 8. API: varredura (só mudanças) e reconciliação
-- -----------------------------------------------------------------------------
-- O hash ignora valor_atualizado (muda todo dia) e avisos, para não gerar
-- retorno diário.
create or replace function dfp_integracao.fc_hash_situacao(p jsonb)
returns text language sql immutable security definer set search_path = pg_catalog, pg_temp
as $f$ select md5(((p - 'valor_atualizado') - 'avisos')::text) $f$;

create or replace function dfp_integracao.fc_varrer_situacoes(p_limite integer default 500)
returns setof jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  v record;
  s jsonb;
  h text;
  v_lim integer := least(greatest(coalesce(p_limite, 500), 1), 5000);
begin
  for v in select * from dfp_integracao.vinculo
            where ativo and situacao not in ('PAGO', 'EXTINTO')
            order by verificado_em nulls first, id
            limit v_lim
            for update skip locked loop
    s := dfp_integracao.fc_situacao_debito(v.numpre, v.coddiver, v.codauto);
    if not coalesce((s ->> 'ok')::boolean, false) then
      update dfp_integracao.vinculo set verificado_em = now() where id = v.id;
      continue;
    end if;
    h := dfp_integracao.fc_hash_situacao(s -> 'dados');
    if h is distinct from v.situacao_hash then
      update dfp_integracao.vinculo
         set situacao = s #>> '{dados,situacao}', situacao_detalhe = s -> 'dados', situacao_hash = h,
             versao_externa = versao_externa + 1, verificado_em = now(), atualizado_em = now()
       where id = v.id
      returning versao_externa into v.versao_externa;
      return next jsonb_build_object('evento', 'ecidade.situacao_atualizada', 'tenant_id', v.tenant_id,
                    'documento_id', v.documento_id, 'versao', v.versao, 'numpre', v.numpre,
                    'versao_externa', v.versao_externa,
                    'chave_idempotencia', v.tenant_id || ':' || v.documento_id || ':ecidade.situacao:' || v.versao_externa,
                    'dados', s -> 'dados');
    else
      update dfp_integracao.vinculo set verificado_em = now() where id = v.id;
    end if;
  end loop;
  return;
end $f$;

-- Entrada: envelope ecidade.reconciliacao_solicitada, dados {itens:[{documento_id, numpre, versao_externa}]}.
create or replace function dfp_integracao.fc_reconciliar(p jsonb)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  ctx jsonb;
  par jsonb;
  it jsonb;
  v dfp_integracao.vinculo%rowtype;
  v_div jsonb := '[]'::jsonb;
  v_total integer := 0;
  s jsonb;
  v_msg text;
  r record;
  v_valor numeric;
  v_procs integer[];
begin
  begin
    ctx := dfp_integracao.fc_envelope(p, array['ecidade.reconciliacao_solicitada'], null);
  exception when sqlstate 'DF001' then
    get stacked diagnostics v_msg = message_text;
    return dfp_integracao.fc_rejeicao_de_excecao('ecidade.reconciliacao_rejeitada', 'DF001', v_msg, null);
  end;
  par := ctx -> 'par';
  v_procs := array(select jsonb_array_elements_text(coalesce(par -> 'procdiver_permitidas', '[]'::jsonb))::integer);
  for it in select * from jsonb_array_elements(coalesce(p #> '{dados,itens}', '[]'::jsonb)) loop
    v_total := v_total + 1;
    if v_total > 5000 then exit; end if;
    select * into v from dfp_integracao.vinculo
     where tenant_id = ctx ->> 'tenant' and (numpre = (it ->> 'numpre')::integer or documento_id = it ->> 'documento_id')
     order by (numpre = (it ->> 'numpre')::integer) desc, versao desc limit 1;
    if not found or not exists (select 1 from caixa.arrecad where k00_numpre = v.numpre
                                union all select 1 from caixa.arreold where k00_numpre = v.numpre
                                union all select 1 from caixa.arrecant where k00_numpre = v.numpre
                                union all select 1 from caixa.arrepaga where k00_numpre = v.numpre
                                union all select 1 from caixa.arreprescr where k30_numpre = v.numpre) then
      v_div := v_div || jsonb_build_object('tipo', 'SO_NO_DFP', 'documento_id', it ->> 'documento_id', 'numpre', it -> 'numpre',
                                           'detalhe', case when found then 'vínculo sem débito no e-Cidade' else 'sem vínculo neste banco' end);
      continue;
    end if;
    if v.numpre is distinct from (it ->> 'numpre')::integer then
      v_div := v_div || jsonb_build_object('tipo', 'SITUACAO_DIFERENTE', 'documento_id', v.documento_id, 'numpre', v.numpre,
                                           'detalhe', jsonb_build_object('numpre_dfp', it -> 'numpre'));
    end if;
    if coalesce((it ->> 'versao_externa')::bigint, 0) < v.versao_externa then
      v_div := v_div || jsonb_build_object('tipo', 'SITUACAO_DIFERENTE', 'documento_id', v.documento_id, 'numpre', v.numpre,
                                           'detalhe', jsonb_build_object('situacao', v.situacao, 'versao_externa', v.versao_externa,
                                                                         'versao_externa_dfp', it -> 'versao_externa'));
    end if;
    select round(dv05_vlrhis::numeric * dv05_numtot, 2) into v_valor from diversos.diversos where dv05_numpre = v.numpre;
    if v.coddiver is not null and v_valor is distinct from v.valor then
      v_div := v_div || jsonb_build_object('tipo', 'VALOR_DIFERENTE', 'documento_id', v.documento_id, 'numpre', v.numpre,
                                           'detalhe', jsonb_build_object('valor_vinculo', v.valor, 'valor_ecidade', v_valor));
    end if;
  end loop;
  -- diversos com marcador do DFP e sem vínculo (lançamento manual em duplicidade):
  -- busca por procdiver (índice) e data de inscrição recente (E13)
  for r in select d.dv05_coddiver, d.dv05_numpre, substring(d.dv05_obs from '[[]DFP:([A-Za-z0-9_-]{1,64})[]]') as doc
             from diversos.diversos d
            where d.dv05_procdiver = any (v_procs)
              and d.dv05_dtinsc >= dfp_integracao.fc_hoje() - 400
              and strpos(d.dv05_obs, '[DFP:') > 0
              and not exists (select 1 from dfp_integracao.vinculo x where x.numpre = d.dv05_numpre)
            order by d.dv05_coddiver limit 500 loop
    v_div := v_div || jsonb_build_object('tipo', 'SO_NO_ECIDADE', 'documento_id', r.doc, 'numpre', r.dv05_numpre,
                                         'detalhe', jsonb_build_object('coddiver', r.dv05_coddiver));
  end loop;
  perform dfp_integracao.fc_log('fc_reconciliar', (ctx ->> 'evento_uuid')::uuid, ctx ->> 'chave', null, null, 'OK', null);
  -- expurgo da trilha antiga (retenção configurável)
  delete from dfp_integracao.consulta_log
   where em < now() - make_interval(days => coalesce((par ->> 'log_retencao_dias')::int, 730));
  return jsonb_build_object('ok', true, 'evento', 'ecidade.reconciliacao_resultado',
           'dados', jsonb_build_object('data', dfp_integracao.fc_hoje(), 'total', v_total, 'divergencias', v_div));
end $f$;

-- -----------------------------------------------------------------------------
-- 9. API: cancelamento (§3.6; E12)
-- -----------------------------------------------------------------------------
-- Entrada: envelope auto.cancelamento_solicitado (dados dfp.auto.cancelamento/2).
-- Replica cancelamentoDebitos::geraCancelamento: cancdebitos -> cancdebitosreg ->
-- cancdebitosproc -> arrecant (+ remoção do arrecad) -> arrehist -> cancdebitosprocreg.
-- Tipo SEMPRE 1 (Normal): anulação não é renúncia. O diverso NÃO é apagado.
create or replace function dfp_integracao.fc_cancelar_documento(p jsonb)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  ctx jsonb; par jsonb; d jsonb;
  v_uuid uuid; v_chave text; v_doc text; v_tenant text; v_versao integer;
  v_vinc dfp_integracao.vinculo%rowtype;
  v_ep dfp_integracao.evento_processado%rowtype;
  v_numpre integer;
  v_hoje date := dfp_integracao.fc_hoje();
  v_hora text := dfp_integracao.fc_hora();
  v_sit jsonb;
  v_k20 bigint; v_k23 bigint; v_k21 bigint;
  v_curto text; v_longo text;
  r record; reg record;
  v_calc jsonb;
  v_res jsonb;
  v_msg text; v_sqlstate text; v_det text;
  v_resultado text;
  v_dry boolean;
  v_acessado integer;
  v_baixa integer;
  v_motivo text;
begin
  begin
    ctx := dfp_integracao.fc_envelope(p, array['auto.cancelamento_solicitado'], 'dfp.auto.cancelamento/2');
    par := ctx -> 'par';
    d := p -> 'dados';
    v_uuid := (ctx ->> 'evento_uuid')::uuid;
    v_chave := ctx ->> 'chave';
    v_tenant := ctx ->> 'tenant';
    v_doc := ctx ->> 'documento_id';
    v_versao := dfp_integracao.fc_json_int(d ->> 'versao_constituicao', 'dados.versao_constituicao');
    v_numpre := dfp_integracao.fc_json_int(d #>> '{vinculo,numpre}', 'dados.vinculo.numpre');
    -- dry-run efetivo = o mais restritivo (E3): agente (execucao), payload (dados.ecidade) ou envelope (vigente no pull)
    if coalesce(p #>> '{execucao,dry_run}', 'false') not in ('true', 'false') or coalesce(d #>> '{ecidade,dry_run}', 'false') not in ('true', 'false')
       or coalesce(p ->> 'dry_run', 'false') not in ('true', 'false') then
      perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'dry_run deve ser booleano', 'dry_run');
    end if;
    v_dry := coalesce((p #>> '{execucao,dry_run}')::boolean, false) or coalesce((d #>> '{ecidade,dry_run}')::boolean, false)
             or coalesce((p ->> 'dry_run')::boolean, false);
    if coalesce(d #>> '{ecidade,cancdebitostipo}', '1') <> '1' then
      perform dfp_integracao.fc_erro('CONFIG_DIVERGENTE', 'só o tipo de cancelamento 1 (Normal) é permitido: anulação não é renúncia', 'dados.ecidade.cancdebitostipo');
    end if;
    v_motivo := upper(coalesce(d ->> 'motivo', ''));
    if v_motivo not in ('RECURSO_PROCEDENTE', 'REVISAO_ART65', 'DECISAO_JUDICIAL', 'ERRO_MATERIAL', 'SUBSTITUICAO_VALOR') then
      perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'motivo de cancelamento inválido', 'dados.motivo');
    end if;
  exception when sqlstate 'DF001' then
    get stacked diagnostics v_msg = message_text;
    v_res := dfp_integracao.fc_rejeicao_de_excecao('ecidade.cancelamento_rejeitado', 'DF001', v_msg, null);
    perform dfp_integracao.fc_log('fc_cancelar_documento', null, left(p ->> 'chave_idempotencia', 300), left(p #>> '{entidade,id}', 80), null, 'REJEITADO', v_res #>> '{dados,codigo}');
    return v_res;
  end;

  perform pg_advisory_xact_lock(hashtext('dfp:' || coalesce(v_chave, v_uuid::text)));
  perform pg_advisory_xact_lock(hashtext('dfp:doc:' || v_tenant || ':' || v_doc));

  select * into v_ep from dfp_integracao.evento_processado where chave_idempotencia = v_chave or evento_uuid = v_uuid limit 1;
  if found then
    perform dfp_integracao.fc_log('fc_cancelar_documento', v_uuid, v_chave, v_doc, null, 'JA_EXISTIA', null);
    return v_ep.resultado || jsonb_build_object('dados', (v_ep.resultado -> 'dados') || jsonb_build_object('ja_existia', true));
  end if;

  begin
    -- E3 (revisão da 2.14): a trava do DBA vale para TODA escrita real, não só para o lançamento. Com lancamento_real_habilitado
    -- desligado (homologação, ou escrita suspensa pelo DBA) o cancelamento só roda em simulação. Fica depois da conferência de
    -- idempotência: o cancelamento já feito continua devolvendo o mesmo resultado (ja_existia).
    if not v_dry and not coalesce((par ->> 'lancamento_real_habilitado')::boolean, false) then
      perform dfp_integracao.fc_erro('LANCAMENTO_REAL_DESABILITADO',
        'o DBA não habilitou escritas reais neste banco (lancamento_real_habilitado); cancelamento só em simulação');
    end if;
    select * into v_vinc from dfp_integracao.vinculo
     where tenant_id = v_tenant and documento_id = v_doc and versao = v_versao and numpre = v_numpre;
    if not found then
      perform dfp_integracao.fc_erro('NAO_ENCONTRADO', 'não há débito do DFP com este documento, versão e numpre neste banco');
    end if;
    v_acessado := null;
    perform dfp_integracao.fc_sessao_abrir(v_vinc.instit, (par ->> 'id_usuario')::integer, nullif(par ->> 'coddepto', '')::integer,
                                           par ->> 'login', v_hoje, v_acessado);
    v_sit := dfp_integracao.fc_situacao_calcular(v_numpre, v_vinc.coddiver, v_hoje);
    if v_sit ->> 'situacao' = 'EXTINTO' and v_sit ->> 'motivo_extincao' = 'CANCELADO' then
      -- já cancelado (pelo DFP ou na tela): devolve o cancelamento existente
      select k21_codigo into v_k20 from caixa.cancdebitosreg where k21_numpre = v_numpre order by k21_sequencia desc limit 1;
      v_res := jsonb_build_object('ok', true, 'evento', 'ecidade.debito_cancelado',
                 'dados', jsonb_build_object('numpre', v_numpre, 'cancdebitos', v_k20, 'data', v_hoje, 'motivo', v_motivo,
                                             'ja_existia', true));
      raise exception using errcode = 'DF901', message = v_res::text;
    end if;
    if exists (select 1 from caixa.arrepaga where k00_numpre = v_numpre)
       or v_sit ->> 'situacao' = 'PAGO'
       or coalesce(public.fc_verifica_abatimento(1, v_numpre), false) then
      perform dfp_integracao.fc_erro('CANCELAMENTO_BLOQUEADO_PAGO', 'há pagamento (total ou parcial) do débito: restituição tem rito próprio');
    end if;
    if v_sit ->> 'situacao' is distinct from 'LANCADO' then
      perform dfp_integracao.fc_erro('REQUER_ATO_PROCURADORIA', 'o débito não está mais só lançado (' || coalesce(v_sit ->> 'situacao', '?') ||
                                     '); anular inscrição, parcelamento ou CDA é ato do órgão competente', null,
                                     jsonb_build_object('situacao', v_sit ->> 'situacao'));
    end if;
    -- E12: recibo válido, boleto registrado ou PIX emitido
    if exists (select 1 from caixa.recibopaga rp where rp.k00_numpre = v_numpre and rp.k00_dtvenc >= v_hoje)
       or exists (select 1 from caixa.recibopaga rp join caixa.reciboregistra g on g.k146_numpre = rp.k00_numnov
                   where rp.k00_numpre = v_numpre)
       or exists (select 1 from caixa.reciboregistra g where g.k146_numpre = v_numpre)
       or exists (select 1 from caixa.recibobarpix x where x.k00_numpre = v_numpre)
       or exists (select 1 from caixa.recibopaga rp join caixa.recibobarpix x on x.k00_numpre = rp.k00_numnov
                   where rp.k00_numpre = v_numpre) then
      perform dfp_integracao.fc_erro('CANCELAMENTO_REQUER_BAIXA_BOLETO',
        'há recibo válido, boleto registrado ou PIX emitido para o débito: a Fazenda precisa baixá-lo no banco antes do cancelamento');
    end if;
    v_curto := left(dfp_integracao.fc_saneia('DFP ' || replace(v_motivo, '_', ' ') || ' ' || coalesce(d ->> 'processo_sei', '')), 50);
    v_longo := dfp_integracao.fc_saneia('DFP Campo - cancelamento do auto ' || v_doc || ' versão ' || v_versao || ' - motivo ' ||
                                        v_motivo || ' - ' || coalesce(d ->> 'fundamento_texto', '') ||
                                        coalesce(' - Processo SEI ' || nullif(d ->> 'processo_sei', ''), '') ||
                                        coalesce(' - Documento SEI ' || nullif(d ->> 'documento_sei_decisao', ''), ''), false, 1000);
    v_k20 := nextval('caixa.cancdebitos_k20_codigo_seq');
    insert into caixa.cancdebitos (k20_codigo, k20_descr, k20_hora, k20_data, k20_usuario, k20_instit, k20_cancdebitostipo, k20_depart)
    values (v_k20, v_curto, v_hora, v_hoje, (par ->> 'id_usuario')::integer, v_vinc.instit, 1, nullif(par ->> 'coddepto', '')::integer);
    for r in select distinct k00_numpre, k00_numpar, k00_receit from caixa.arrecad where k00_numpre = v_numpre order by 2, 3 loop
      if not exists (select 1 from caixa.cancdebitosreg where k21_numpre = r.k00_numpre and k21_numpar = r.k00_numpar and k21_receit = r.k00_receit) then
        insert into caixa.cancdebitosreg (k21_sequencia, k21_codigo, k21_numpre, k21_numpar, k21_receit, k21_data, k21_hora, k21_obs)
        values (nextval('caixa.cancdebitosreg_k21_sequencia_seq'), v_k20, r.k00_numpre, r.k00_numpar, r.k00_receit, v_hoje, v_hora, v_longo);
      end if;
    end loop;
    v_k23 := nextval('caixa.cancdebitosproc_k23_codigo_seq');
    insert into caixa.cancdebitosproc (k23_codigo, k23_data, k23_hora, k23_usuario, k23_obs, k23_cancdebitostipo)
    values (v_k23, v_hoje, v_hora, (par ->> 'id_usuario')::integer, v_longo, 1);
    for reg in select * from caixa.cancdebitosreg where k21_codigo = v_k20 order by k21_numpre, k21_numpar, k21_receit loop
      select * into r from caixa.arrecad a
       where a.k00_numpre = reg.k21_numpre and a.k00_numpar = reg.k21_numpar and a.k00_receit = reg.k21_receit
         and exists (select 1 from caixa.arreinstit i where i.k00_numpre = a.k00_numpre and i.k00_instit = v_vinc.instit)
       limit 1;
      if not found then continue; end if;
      v_calc := dfp_integracao.fc_interpretar_calcula(
                  public.fc_calcula(reg.k21_numpre, reg.k21_numpar, reg.k21_receit, v_hoje, v_hoje, extract(year from v_hoje)::integer));
      if v_calc ? 'aviso' then
        v_calc := jsonb_build_object('vlrhis', r.k00_valor, 'vlrcor', r.k00_valor, 'juros', 0, 'multa', 0, 'desconto', 0);
      end if;
      -- incluir_arrecant: copia para arrecant e remove do arrecad
      insert into caixa.arrecant (k00_numpre, k00_numpar, k00_numcgm, k00_dtoper, k00_receit, k00_hist, k00_valor, k00_dtvenc,
                                  k00_numtot, k00_numdig, k00_tipo, k00_tipojm)
      select k00_numpre, k00_numpar, k00_numcgm, k00_dtoper, k00_receit, k00_hist, k00_valor, k00_dtvenc, k00_numtot, k00_numdig, k00_tipo, k00_tipojm
        from caixa.arrecad where k00_numpre = reg.k21_numpre and k00_numpar = reg.k21_numpar and k00_receit = reg.k21_receit;
      delete from caixa.arrecad where k00_numpre = reg.k21_numpre and k00_numpar = reg.k21_numpar and k00_receit = reg.k21_receit;
      insert into caixa.arrehist (k00_numpre, k00_numpar, k00_hist, k00_dtoper, k00_hora, k00_id_usuario, k00_histtxt, k00_limithist, k00_idhist)
      values (reg.k21_numpre, reg.k21_numpar, r.k00_hist, v_hoje, v_hora, (par ->> 'id_usuario')::integer, v_longo, null,
              nextval('caixa.arrehist_k00_idhist_seq'));
      insert into caixa.cancdebitosprocreg (k24_sequencia, k24_codigo, k24_cancdebitosreg, k24_vlrhis, k24_vlrcor, k24_juros, k24_multa, k24_desconto)
      values (nextval('caixa.cancdebitosprocreg_k24_sequencia_seq'), v_k23, reg.k21_sequencia,
              (v_calc ->> 'vlrhis')::float8, (v_calc ->> 'vlrcor')::float8, (v_calc ->> 'juros')::float8,
              (v_calc ->> 'multa')::float8, (v_calc ->> 'desconto')::float8);
    end loop;
    if exists (select 1 from caixa.arrecad where k00_numpre = v_numpre)
       or not exists (select 1 from public.fc_statusdebitos(v_numpre, null, null, null, false) where rtstatus = 'CANCELADO') then
      perform dfp_integracao.fc_erro('POS_VERIFICACAO_FALHOU', 'o cancelamento não deixou o débito como CANCELADO');
    end if;
    -- auto do módulo Fiscal: baixa das procedências com trilha (modelo do módulo novo)
    if v_vinc.codauto is not null then
      v_baixa := nextval('fiscal.autotipobaixaproc_y87_baixaproc_seq');
      insert into fiscal.autotipobaixaproc (y87_baixaproc, y87_dtbaixa, y87_usuario, y87_data, y87_hora)
      values (v_baixa, v_hoje, (par ->> 'id_usuario')::integer, v_hoje, v_hora);
      insert into fiscal.autotipobaixa (y86_codautotipo, y86_codbaixaproc)
      select y59_codigo, v_baixa from fiscal.autotipo t where t.y59_codauto = v_vinc.codauto
         and not exists (select 1 from fiscal.autotipobaixa b where b.y86_codautotipo = t.y59_codigo);
    end if;
    v_res := jsonb_build_object('ok', true, 'evento', 'ecidade.debito_cancelado',
               'dados', jsonb_build_object('numpre', v_numpre, 'cancdebitos', v_k20, 'data', v_hoje, 'motivo', v_motivo,
                                           'versao_constituicao', v_versao, 'ja_existia', false));
    if v_dry then
      raise exception using errcode = 'DF900', message = v_res::text;
    end if;
    update dfp_integracao.vinculo
       set ativo = false, situacao = 'EXTINTO', cancelado_em = now(), cancdebitos = v_k20,
           versao_externa = versao_externa + 1, atualizado_em = now()
     where id = v_vinc.id;
    insert into dfp_integracao.evento_processado (evento_uuid, chave_idempotencia, tipo, resultado)
    values (v_uuid, coalesce(v_chave, v_uuid::text), 'auto.cancelamento_solicitado', v_res);
    v_resultado := 'OK';
  exception
    when sqlstate 'DF901' then
      get stacked diagnostics v_msg = message_text;
      v_res := v_msg::jsonb;
      update dfp_integracao.vinculo set ativo = false, situacao = 'EXTINTO', cancelado_em = coalesce(cancelado_em, now()),
             cancdebitos = coalesce(cancdebitos, (v_res #>> '{dados,cancdebitos}')::bigint), atualizado_em = now()
       where tenant_id = v_tenant and documento_id = v_doc and versao = v_versao and numpre = v_numpre;
      v_resultado := 'JA_EXISTIA';
    when sqlstate 'DF900' then
      get stacked diagnostics v_msg = message_text;
      v_res := jsonb_set(v_msg::jsonb, '{simulado}', 'true'::jsonb);
      v_resultado := 'SIMULADO';
    when others then
      get stacked diagnostics v_sqlstate = returned_sqlstate, v_msg = message_text, v_det = pg_exception_detail;
      if dfp_integracao.fc_transitorio(v_sqlstate) then
        perform dfp_integracao.fc_sessao_fechar();
        raise;
      end if;
      v_res := dfp_integracao.fc_rejeicao_de_excecao('ecidade.cancelamento_rejeitado', v_sqlstate, v_msg, v_det);
      v_resultado := 'REJEITADO';
  end;
  perform dfp_integracao.fc_sessao_fechar();
  perform dfp_integracao.fc_log('fc_cancelar_documento', v_uuid, v_chave, v_doc, null, v_resultado, v_res #>> '{dados,codigo}');
  return v_res;
end $f$;

-- -----------------------------------------------------------------------------
-- 10. API: verificação de contribuinte (não grava no e-Cidade)
-- -----------------------------------------------------------------------------
-- Entrada: envelope contribuinte.verificar (dados dfp.contribuinte.verificar/2).
-- Saída: ecidade.contribuinte_verificado {situacao, numcgm?, candidatos?, inscricoes_ativas}.
-- Minimização (LGPD): só número, nome e inscrições; limite por hora (E2).
create or replace function dfp_integracao.fc_verificar_contribuinte(p jsonb)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  ctx jsonb; par jsonb;
  v_bruto text; v_doc text;
  v_loc jsonb;
  v_res jsonb;
  v_msg text;
  v_qtd integer;
begin
  begin
    ctx := dfp_integracao.fc_envelope(p, array['contribuinte.verificar'], 'dfp.contribuinte.verificar/2');
  exception when sqlstate 'DF001' then
    get stacked diagnostics v_msg = message_text;
    v_res := dfp_integracao.fc_rejeicao_de_excecao('ecidade.contribuinte_rejeitado', 'DF001', v_msg, null);
    perform dfp_integracao.fc_log('fc_verificar_contribuinte', null, left(p ->> 'chave_idempotencia', 300), left(p #>> '{entidade,id}', 80), null, 'REJEITADO', v_res #>> '{dados,codigo}');
    return v_res;
  end;
  par := ctx -> 'par';
  v_bruto := coalesce(p #>> '{dados,sujeito_passivo,cpf_cnpj}', '');
  v_doc := regexp_replace(v_bruto, '[^0-9]', '', 'g');
  select count(*) into v_qtd from dfp_integracao.consulta_log
   where funcao = 'fc_verificar_contribuinte' and em > now() - interval '1 hour';
  if v_qtd >= coalesce((par ->> 'limite_consultas_hora')::int, 500) then
    v_res := dfp_integracao.fc_rejeicao('ecidade.contribuinte_rejeitado', 'LIMITE_CONSULTAS', 'limite de consultas por hora atingido');
    perform dfp_integracao.fc_log('fc_verificar_contribuinte', (ctx ->> 'evento_uuid')::uuid, ctx ->> 'chave', ctx ->> 'documento_id', nullif(v_doc, ''), 'REJEITADO', 'LIMITE_CONSULTAS');
    return v_res;
  end if;
  if v_bruto ~ '[A-Za-z]' then
    v_res := jsonb_build_object('situacao', 'SEM_SUPORTE', 'motivo', 'CNPJ_ALFANUMERICO_SEM_SUPORTE_ECIDADE', 'inscricoes_ativas', '[]'::jsonb);
  elsif not dfp_integracao.fc_doc_valido(v_doc) then
    v_res := jsonb_build_object('situacao', 'SEM_SUPORTE', 'motivo', 'DOCUMENTO_INVALIDO', 'inscricoes_ativas', '[]'::jsonb);
  else
    v_loc := dfp_integracao.fc_cgm_localizar(v_doc);
    if v_loc ->> 'situacao' = 'ENCONTRADO' then
      v_res := jsonb_build_object('situacao', 'ENCONTRADO', 'numcgm', public.fc_cgmcorreto((v_loc #>> '{candidatos,0,numcgm}')::integer),
                                  'inscricoes_ativas', v_loc #> '{candidatos,0,inscricoes_ativas}');
    elsif v_loc ->> 'situacao' = 'AMBIGUO' then
      v_res := jsonb_build_object('situacao', 'AMBIGUO',
                 'candidatos', (select jsonb_agg(jsonb_build_object('numcgm', c -> 'numcgm', 'nome', c -> 'nome',
                                                                     'inscricoes_ativas', c -> 'inscricoes_ativas'))
                                  from jsonb_array_elements(v_loc -> 'candidatos') c),
                 'inscricoes_ativas', '[]'::jsonb);
    else
      v_res := jsonb_build_object('situacao', 'NAO_ENCONTRADO', 'inscricoes_ativas', '[]'::jsonb);
    end if;
  end if;
  perform dfp_integracao.fc_log('fc_verificar_contribuinte', (ctx ->> 'evento_uuid')::uuid, ctx ->> 'chave', ctx ->> 'documento_id',
                                nullif(v_doc, ''), 'OK', v_res ->> 'situacao');
  return jsonb_build_object('ok', true, 'evento', 'ecidade.contribuinte_verificado', 'dados', v_res);
end $f$;

-- -----------------------------------------------------------------------------
-- 11. API: vínculo de lançamento feito à mão pela Fazenda (modo MANUAL, F10)
-- -----------------------------------------------------------------------------
-- Entrada: envelope ecidade.vinculo_manual_solicitado, dados {versao_constituicao, numpre}.
-- Só aceita diverso desta instituição, com procdiver autorizada e o marcador
-- [DFP:<documento_id>] no dv05_obs (a guia de implantação o inclui).
create or replace function dfp_integracao.fc_vincular_lancamento_manual(p jsonb)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  ctx jsonb; par jsonb; d jsonb;
  v_doc text; v_tenant text; v_versao integer; v_numpre integer;
  r record;
  v_origem text; v_inscr integer; v_matric integer;
  v_res jsonb; v_msg text;
  v_chave text;
begin
  begin
    ctx := dfp_integracao.fc_envelope(p, array['ecidade.vinculo_manual_solicitado'], null);
    par := ctx -> 'par'; d := p -> 'dados';
    v_doc := ctx ->> 'documento_id'; v_tenant := ctx ->> 'tenant';
    v_versao := dfp_integracao.fc_json_int(d ->> 'versao_constituicao', 'dados.versao_constituicao');
    v_numpre := dfp_integracao.fc_json_int(d ->> 'numpre', 'dados.numpre');
    v_chave := v_tenant || ':' || v_doc || ':auto.definitivo:v' || v_versao;
    if v_doc is null then
      perform dfp_integracao.fc_erro('ESQUEMA_INVALIDO', 'entidade.id obrigatório', 'entidade.id');
    end if;
    perform pg_advisory_xact_lock(hashtext('dfp:doc:' || v_tenant || ':' || v_doc));
    if exists (select 1 from dfp_integracao.vinculo where numpre = v_numpre and documento_id = v_doc and versao = v_versao) then
      return dfp_integracao.fc_situacao_debito(v_numpre, null, null);
    end if;
    if exists (select 1 from dfp_integracao.vinculo where numpre = v_numpre or chave_idempotencia = v_chave) then
      perform dfp_integracao.fc_erro('DUPLICIDADE_SUSPEITA', 'numpre ou versão do documento já vinculados a outro lançamento');
    end if;
    select d2.*, a.k00_numcgm as titular into r
      from diversos.diversos d2 left join caixa.arrecad a on a.k00_numpre = d2.dv05_numpre
     where d2.dv05_numpre = v_numpre limit 1;
    if not found then
      perform dfp_integracao.fc_erro('NAO_ENCONTRADO', 'numpre não é de um diverso deste banco');
    end if;
    if r.dv05_instit <> (par ->> 'instit')::integer
       or not (to_jsonb(r.dv05_procdiver) <@ coalesce(par -> 'procdiver_permitidas', '[]'::jsonb))
       or strpos(coalesce(r.dv05_obs, ''), '[DFP:' || v_doc || ']') = 0 then
      perform dfp_integracao.fc_erro('NAO_ENCONTRADO', 'o diverso não é desta instituição, usa procedência não autorizada ou não tem o marcador do documento');
    end if;
    select k00_inscr into v_inscr from caixa.arreinscr where k00_numpre = v_numpre limit 1;
    select k00_matric into v_matric from caixa.arrematric where k00_numpre = v_numpre limit 1;
    v_origem := case when v_inscr is not null then 'INSCRICAO' when v_matric is not null then 'MATRICULA' else 'CGM' end;
    insert into dfp_integracao.vinculo (tenant_id, documento_id, versao, chave_idempotencia, evento_uuid, modo, instit, numcgm, origem,
                                        inscr, matric, coddiver, numpre, procdiver, valor, vencimento, data_lancamento, texto_obs, dados_retorno)
    values (v_tenant, v_doc, v_versao, v_chave, (ctx ->> 'evento_uuid')::uuid, 'MANUAL', r.dv05_instit, r.dv05_numcgm, v_origem,
            v_inscr, v_matric, r.dv05_coddiver, v_numpre, r.dv05_procdiver, round(r.dv05_vlrhis::numeric * r.dv05_numtot, 2),
            r.dv05_privenc, r.dv05_dtinsc, r.dv05_obs,
            jsonb_build_object('modo', 'MANUAL', 'numpre', v_numpre, 'coddiver', r.dv05_coddiver, 'numcgm', r.dv05_numcgm, 'origem', v_origem));
  exception when sqlstate 'DF001' then
    get stacked diagnostics v_msg = message_text;
    v_res := dfp_integracao.fc_rejeicao_de_excecao('ecidade.vinculo_manual_rejeitado', 'DF001', v_msg, null);
    perform dfp_integracao.fc_log('fc_vincular_lancamento_manual', null, left(p ->> 'chave_idempotencia', 300), left(p #>> '{entidade,id}', 80), null, 'REJEITADO', v_res #>> '{dados,codigo}');
    return v_res;
  end;
  perform dfp_integracao.fc_log('fc_vincular_lancamento_manual', (ctx ->> 'evento_uuid')::uuid, ctx ->> 'chave', v_doc, null, 'OK', null);
  return dfp_integracao.fc_situacao_debito(v_numpre, null, null);
end $f$;

-- -----------------------------------------------------------------------------
-- 12. Privilégios necessários (análise estática das PLs oficiais alcançadas)
-- -----------------------------------------------------------------------------
-- Percorre o grafo de chamadas a partir das PLs que o pacote chama e dos gatilhos
-- das tabelas que ele grava, e extrai as tabelas citadas em INSERT/UPDATE/DELETE/
-- FROM/JOIN e as sequências de nextval. Usado pelo diagnóstico (E1) para listar
-- o que falta ao dono depois de uma atualização do e-Cidade.
create or replace function dfp_integracao.fc_privilegios_necessarios()
returns table (objeto text, tipo text, privilegio text, origem text)
language plpgsql stable security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  v_caminho text[];
  v_fila oid[];
  v_vistos oid[] := '{}';
  v_oid oid;
  v_src text;
  v_nome text;
  m text[];
  v_rec record;
  v_seqrec record;
  v_kw text;
  v_cmd text;
  v_bit integer;
begin
  v_caminho := array(select btrim(x, ' "') from unnest(string_to_array(
                 coalesce((select valor #>> '{}' from dfp_integracao.parametro where chave = 'search_path_fixo'),
                          current_setting('search_path')), ',')) x
                 where btrim(x, ' "') not in ('$user', 'pg_temp', 'pg_catalog'));
  -- pontos de entrada: PLs chamadas pelo pacote + gatilhos das tabelas que o
  -- pacote grava, só dos eventos que ele dispara (bits de tgtype: 4 INSERT,
  -- 8 DELETE, 16 UPDATE)
  v_fila := array(
    select p.oid from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname in ('fc_startsession','fc_putsession','fc_getsession','fc_geraarrecad','fc_digito',
           'fc_vencimento','fc_statusdebitos','fc_calcula','fc_cgmcorreto','fc_verifica_abatimento','fc_autodeinfracao',
           'fc_autodeinfracao_getprocedencias')
    union
    select t.tgfoid
      from (values ('diversos','diversos',4),('caixa','arrecad',4|8),('caixa','arreinscr',4),('caixa','arrematric',4),
                   ('caixa','arreinstit',4),('caixa','arrehist',4|8),('caixa','arrecant',4),
                   ('caixa','cancdebitos',4),('caixa','cancdebitosreg',4),('caixa','cancdebitosproc',4),('caixa','cancdebitosprocreg',4),
                   ('protocolo','cgm',4),('protocolo','db_cgmcpf',4),('protocolo','db_cgmcgc',4),('protocolo','cgmfisico',4),
                   ('protocolo','cgmjuridico',4),('protocolo','cgmtipoempresa',4),('protocolo','db_cgmruas',4),('protocolo','db_cgmbairro',4),
                   ('configuracoes','db_acount',4),('configuracoes','db_acountkey',4),
                   ('configuracoes','db_acountacesso',4),
                   ('fiscal','auto',4),('fiscal','autotipo',4),('fiscal','fandam',4),('fiscal','autocgm',4),('fiscal','autoinscr',4),
                   ('fiscal','autorec',4),('fiscal','autolocal',4),('fiscal','autoexec',4),('fiscal','autoandam',4),
                   ('fiscal','autoultandam',4),('fiscal','autousu',4),('fiscal','autotipobaixa',4),('fiscal','autotipobaixaproc',4))
           e(s, t, ops)
      join pg_namespace n on n.nspname = e.s
      join pg_class c on c.relnamespace = n.oid and c.relname = e.t
      join pg_trigger t on t.tgrelid = c.oid
     where not t.tgisinternal and t.tgenabled <> 'D' and (t.tgtype::integer & e.ops) <> 0
  );
  while coalesce(array_length(v_fila, 1), 0) > 0 loop
    v_oid := v_fila[1];
    v_fila := v_fila[2:];
    continue when v_oid = any (v_vistos);
    v_vistos := v_vistos || v_oid;
    -- funções SECURITY DEFINER (auditoria do e-Cidade) rodam com o dono delas
    continue when (select prosecdef from pg_proc where oid = v_oid);
    select p.prosrc, p.proname into v_src, v_nome from pg_proc p where p.oid = v_oid;
    v_src := lower(regexp_replace(v_src, '--[^' || chr(10) || ']*', ' ', 'g'));
    -- tabelas (resolução pelo catálogo, na ordem do search_path fixo; não exige USAGE)
    for m in select regexp_matches(v_src, '(insert[[:space:]]+into|update|delete[[:space:]]+from|from|join)[[:space:]]+([a-z_][a-z0-9_]*([.][a-z_][a-z0-9_]*)?)', 'g') loop
      v_kw := regexp_replace(m[1], '[[:space:]]+', ' ', 'g');
      v_rec := null;
      select n.nspname, c.relname, c.relkind, c.oid as reloid into v_rec
        from unnest(v_caminho) with ordinality u(s, o)
        join pg_namespace n on n.nspname = case when strpos(m[2], '.') > 0 then split_part(m[2], '.', 1) else u.s end
        join pg_class c on c.relnamespace = n.oid and c.relname = case when strpos(m[2], '.') > 0 then split_part(m[2], '.', 2) else m[2] end
       order by u.o limit 1;
      continue when v_rec.relname is null or v_rec.relkind not in ('r', 'p', 'v', 'm', 'f');
      v_cmd := case v_kw when 'insert into' then 'INSERT' when 'update' then 'UPDATE' when 'delete from' then 'DELETE' else 'SELECT' end;
      objeto := v_rec.nspname; tipo := 'SCHEMA'; privilegio := 'USAGE'; origem := v_nome;
      return next;
      objeto := format('%I.%I', v_rec.nspname, v_rec.relname); tipo := 'TABLE'; privilegio := v_cmd; origem := v_nome;
      return next;
      -- INSERT usa as sequências dos DEFAULT das colunas (exige USAGE)
      if v_cmd = 'INSERT' then
        for v_seqrec in select sn.nspname as esq, sc.relname as seq
                          from pg_attrdef ad
                          join pg_depend dp on dp.classid = 'pg_attrdef'::regclass and dp.objid = ad.oid
                          join pg_class sc on sc.oid = dp.refobjid and sc.relkind = 'S'
                          join pg_namespace sn on sn.oid = sc.relnamespace
                         where ad.adrelid = v_rec.reloid loop
          objeto := v_seqrec.esq; tipo := 'SCHEMA'; privilegio := 'USAGE'; origem := v_nome;
          return next;
          objeto := format('%I.%I', v_seqrec.esq, v_seqrec.seq); tipo := 'SEQUENCE'; privilegio := 'USAGE'; origem := v_nome;
          return next;
        end loop;
      end if;
      -- a gravação dispara os gatilhos daquela tabela: segue-os também
      v_bit := case v_cmd when 'INSERT' then 4 when 'DELETE' then 8 when 'UPDATE' then 16 else 0 end;
      if v_bit > 0 then
        v_fila := v_fila || array(select t.tgfoid from pg_trigger t
                                   where t.tgrelid = v_rec.reloid and not t.tgisinternal and t.tgenabled <> 'D'
                                     and (t.tgtype::integer & v_bit) <> 0 and not (t.tgfoid = any (v_vistos)));
      end if;
    end loop;
    -- sequências
    for m in select regexp_matches(v_src, 'nextval[[:space:]]*[(][[:space:]]*''([a-z_][a-z0-9_.]*)''', 'g') loop
      v_rec := null;
      select n.nspname, c.relname into v_rec
        from unnest(v_caminho) with ordinality u(s, o)
        join pg_namespace n on n.nspname = case when strpos(m[1], '.') > 0 then split_part(m[1], '.', 1) else u.s end
        join pg_class c on c.relnamespace = n.oid and c.relname = case when strpos(m[1], '.') > 0 then split_part(m[1], '.', 2) else m[1] end
       where c.relkind = 'S'
       order by u.o limit 1;
      continue when v_rec.relname is null;
      objeto := v_rec.nspname; tipo := 'SCHEMA'; privilegio := 'USAGE'; origem := v_nome;
      return next;
      objeto := format('%I.%I', v_rec.nspname, v_rec.relname); tipo := 'SEQUENCE'; privilegio := 'USAGE'; origem := v_nome;
      return next;
    end loop;
    -- esquema da própria função (resolução pelo search_path exige USAGE)
    objeto := (select n.nspname from pg_proc p join pg_namespace n on n.oid = p.pronamespace where p.oid = v_oid);
    tipo := 'SCHEMA'; privilegio := 'USAGE'; origem := v_nome;
    if objeto not in ('pg_catalog', 'public') then
      return next;
    end if;
    -- funções chamadas (PL/pgSQL e SQL do e-Cidade)
    v_fila := v_fila || array(
      select distinct p.oid from regexp_matches(v_src, '([a-z_][a-z0-9_]*)[[:space:]]*[(]', 'g') x(mm)
        join pg_proc p on p.proname = x.mm[1]
        join pg_namespace n on n.oid = p.pronamespace
        join pg_language l on l.oid = p.prolang
       where n.nspname = any (v_caminho) and l.lanname in ('plpgsql', 'sql') and not (p.oid = any (v_vistos)));
  end loop;
end $f$;

-- -----------------------------------------------------------------------------
-- 13. API: diagnóstico (§4.5; E1, E5, E10, E20, J2)
-- -----------------------------------------------------------------------------
-- Entrada: {"fingerprints_aprovados": {"<assinatura>": "<sha256>", ...}} (opcional;
-- aceita também o envelope ecidade.diagnostico_solicitado com isso em dados).
-- Saída: {ok:true, evento:'ecidade.diagnostico', dados:{ok, falhas[], avisos[], ...}}.
create or replace function dfp_integracao.fc_diagnostico(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  par jsonb := dfp_integracao.fc_parametros();
  v_ap jsonb := coalesce(p -> 'fingerprints_aprovados', p #> '{dados,fingerprints_aprovados}', '{}'::jsonb);
  v_falhas jsonb := '[]'::jsonb;
  v_avisos jsonb := '[]'::jsonb;
  v_fp jsonb := '{}'::jsonb;
  v_gat jsonb := '{}'::jsonb;
  v_col jsonb;
  v_cfg jsonb := '{}'::jsonb;
  v_seg jsonb := '{}'::jsonb;
  v_procs jsonb := '[]'::jsonb;
  f text; h text;
  r record;
  v_instit integer := nullif(par ->> 'instit', '')::integer;
  v_hoje date := dfp_integracao.fc_hoje();
  v_falt jsonb := '[]'::jsonb;
  v_agente boolean := exists (select 1 from pg_roles where rolname = 'dfp_agente');
  v_caminho text[];
  v_mig text;
  v_tem_vinc boolean := to_regclass('caixa.vinculoreceitaprocedencia') is not null;
  v_tipoinscr text;
  v_vok boolean;
  v_scs text;
begin
  -- funções oficiais e fingerprint (sha256 de pg_get_functiondef)
  foreach f in array array['fc_startsession()','fc_putsession(text,text)','fc_getsession(text)',
                           'fc_geraarrecad(integer,integer,boolean,integer,boolean)','fc_geraarrecad(integer,integer,boolean,integer)',
                           'fc_digito(integer,integer,integer)','fc_vencimento(date,integer,integer)',
                           'fc_statusdebitos(integer,integer,integer,text,boolean)','fc_calcula(integer,integer,integer,date,date,integer)',
                           'fc_calcula(integer,integer,integer,date,date,integer,character varying)','fc_cgmcorreto(integer)',
                           'fc_arrematric_arreinscr(integer)','fc_arrecad_inc()','fc_arreinstit(character varying,integer)',
                           'fc_verifica_abatimento(integer,integer)','fc_autodeinfracao(integer)',
                           'fc_autodeinfracao_getprocedencias(integer,bigint)'] loop
    if to_regprocedure('public.' || f) is null then
      if f not like 'fc_autodeinfracao%' then
        v_falhas := v_falhas || jsonb_build_object('codigo', 'FUNCAO_AUSENTE', 'funcao', f);
      end if;
      continue;
    end if;
    h := encode(sha256(convert_to(pg_get_functiondef(to_regprocedure('public.' || f)), 'UTF8')), 'hex');
    v_fp := v_fp || jsonb_build_object(f, h);
    if v_ap ? f and v_ap ->> f <> h then
      v_falhas := v_falhas || jsonb_build_object('codigo', 'FINGERPRINT_DIVERGENTE', 'funcao', f, 'aprovado', v_ap ->> f, 'atual', h);
    end if;
  end loop;
  if v_ap = '{}'::jsonb then
    v_avisos := v_avisos || jsonb_build_object('codigo', 'FINGERPRINTS_NAO_APROVADOS',
                  'mensagem', 'aprove no DFP os fingerprints deste diagnóstico depois da bateria de homologação');
  end if;
  -- gatilhos obrigatórios em caixa.arrecad (N3)
  foreach f in array array['tg_arrecad_inc', 'tg_arrecad_informacaodebito'] loop
    select t.tgenabled into r from pg_trigger t where t.tgrelid = 'caixa.arrecad'::regclass and t.tgname = f;
    v_gat := v_gat || jsonb_build_object(f, found and r.tgenabled <> 'D');
    if not found or r.tgenabled = 'D' then
      v_falhas := v_falhas || jsonb_build_object('codigo', 'GATILHO_AUSENTE_OU_DESABILITADO', 'gatilho', f);
    end if;
  end loop;
  -- banco
  select setting into v_scs from pg_settings where name = 'standard_conforming_strings';
  if coalesce((select c from pg_db_role_setting s join pg_database d on d.oid = s.setdatabase, unnest(s.setconfig) c
                where d.datname = current_database() and s.setrole = 0 and c like 'standard_conforming_strings=%'), '') <> 'standard_conforming_strings=off' then
    v_falhas := v_falhas || jsonb_build_object('codigo', 'STANDARD_CONFORMING_STRINGS', 'mensagem', 'o banco do e-Cidade deve ter standard_conforming_strings = off');
  end if;
  if (select pg_encoding_to_char(encoding) from pg_database where datname = current_database()) <> 'LATIN1' then
    v_avisos := v_avisos || jsonb_build_object('codigo', 'ENCODING', 'mensagem', 'o e-Cidade de produção usa LATIN1');
  end if;
  -- sequências
  foreach f in array array['caixa.numpref_k03_numpre_seq','diversos.diversos_dv05_coddiver_seq','caixa.arrehist_k00_idhist_seq',
                           'protocolo.cgm_z01_numcgm_seq'] loop
    if to_regclass(f) is null then
      v_falhas := v_falhas || jsonb_build_object('codigo', 'SEQUENCIA_AUSENTE', 'sequencia', f);
    end if;
  end loop;
  -- versão do e-Cidade (D3/E10)
  v_col := jsonb_build_object(
    'dv05_login', exists (select 1 from pg_attribute where attrelid = 'diversos.diversos'::regclass and attname = 'dv05_login' and not attisdropped),
    'dv05_depto', exists (select 1 from pg_attribute where attrelid = 'diversos.diversos'::regclass and attname = 'dv05_depto' and not attisdropped),
    'k03_tipoinscricao', exists (select 1 from pg_attribute where attrelid = 'caixa.numpref'::regclass and attname = 'k03_tipoinscricao' and not attisdropped),
    'vinculoreceitaprocedencia', v_tem_vinc);
  if to_regclass('public.migrations') is not null then
    execute 'select max(migration) from public.migrations' into v_mig;
  end if;
  if (v_col ->> 'k03_tipoinscricao')::boolean and v_instit is not null then
    execute 'select k03_tipoinscricao::text from caixa.numpref where k03_instit = $1 order by k03_anousu desc limit 1' into v_tipoinscr using v_instit;
  end if;
  -- configuração do DBA (E2)
  if par ->> 'tenant_id' is null or v_instit is null or par ->> 'id_usuario' is null then
    v_falhas := v_falhas || jsonb_build_object('codigo', 'CONFIG_AUSENTE', 'mensagem', 'rode dfp_integracao.fc_configurar');
  else
    v_cfg := v_cfg || jsonb_build_object(
      'usuario_ok', exists (select 1 from configuracoes.db_usuarios u where u.id_usuario = (par ->> 'id_usuario')::integer and u.usuarioativo = 1),
      'depto_ok', par ->> 'coddepto' is null or exists (select 1 from configuracoes.db_depart d where d.coddepto = (par ->> 'coddepto')::integer and d.instit = v_instit),
      'instit_ok', exists (select 1 from configuracoes.db_config c where c.codigo = v_instit),
      'cadenderparam_ok', exists (select 1 from configuracoes.cadenderparam),
      'lancamento_real_habilitado', coalesce((par ->> 'lancamento_real_habilitado')::boolean, false),
      'cgm_criar_permitido', coalesce((par ->> 'cgm_criar_permitido')::boolean, false));
    if not (v_cfg ->> 'usuario_ok')::boolean then v_falhas := v_falhas || jsonb_build_object('codigo', 'USUARIO_INVALIDO'); end if;
    if not (v_cfg ->> 'depto_ok')::boolean then v_falhas := v_falhas || jsonb_build_object('codigo', 'DEPARTAMENTO_INVALIDO'); end if;
    if not (v_cfg ->> 'cadenderparam_ok')::boolean then
      v_avisos := v_avisos || jsonb_build_object('codigo', 'CADENDERPARAM_VAZIO', 'mensagem', 'endereço estruturado do CGM não será gerado');
    end if;
    -- procedências autorizadas: mesmas regras do lançamento (E5, E31)
    for r in select x::integer as pd from jsonb_array_elements_text(coalesce(par -> 'procdiver_permitidas', '[]'::jsonb)) x loop
      begin
        perform dfp_integracao.fc_validar_procdiver(r.pd, v_instit, v_hoje, '{}'::jsonb, par);
        v_procs := v_procs || jsonb_build_object('procdiver', r.pd, 'ok', true);
      exception when sqlstate 'DF001' then
        get stacked diagnostics f = message_text;
        v_procs := v_procs || jsonb_build_object('procdiver', r.pd, 'ok', false, 'erro', f::jsonb);
        v_falhas := v_falhas || jsonb_build_object('codigo', f::jsonb ->> 'codigo', 'procdiver', r.pd, 'mensagem', f::jsonb ->> 'mensagem');
      end;
    end loop;
    if jsonb_array_length(coalesce(par -> 'procdiver_permitidas', '[]'::jsonb)) = 0
       and coalesce(par -> 'modos_permitidos', '["DIVERSOS"]'::jsonb) ? 'DIVERSOS' then
      v_falhas := v_falhas || jsonb_build_object('codigo', 'CONFIG_PROCDIVER', 'mensagem', 'nenhuma procdiver autorizada');
    end if;
    -- encargos (J2): mostrar a regra vigente para a Fazenda confirmar
    v_cfg := v_cfg || jsonb_build_object('encargos', (
      select coalesce(jsonb_agg(jsonb_build_object('receita', t.k02_codigo, 'k02_codjm', t.k02_codjm,
               'regra_vigente', exists (select 1 from caixa.tabrecregrasjm g where g.k04_receit = t.k02_codigo
                                         and (g.k04_dtini is null or g.k04_dtini <= v_hoje) and (g.k04_dtfim is null or g.k04_dtfim >= v_hoje)))), '[]'::jsonb)
        from caixa.tabrec t where t.k02_codigo in (select dv09_receit from diversos.procdiver
                                                    where to_jsonb(dv09_procdiver) <@ coalesce(par -> 'procdiver_permitidas', '[]'::jsonb))));
    -- parâmetros da dívida (impressão na CDA)
    select v04_imphistcda, v04_implivrofolha into r from divida.pardiv where v04_instit = v_instit limit 1;
    v_cfg := v_cfg || jsonb_build_object('pardiv_imphistcda', r.v04_imphistcda, 'pardiv_implivrofolha', r.v04_implivrofolha);
    if r.v04_imphistcda is distinct from true then
      v_avisos := v_avisos || jsonb_build_object('codigo', 'PARDIV_IMPHISTCDA', 'mensagem', 'a CDA não imprimirá a origem (AI e processo) do débito');
    end if;
    if not v_tem_vinc then
      if coalesce((par ->> 'procedencia_divida_manual_aceita')::boolean, false) then
        v_avisos := v_avisos || jsonb_build_object('codigo', 'PROCEDENCIA_DIVIDA_MANUAL', 'mensagem', 'procedimento manual assinado pela Fazenda');
      end if;
    end if;
    -- modo AUTO
    if coalesce(par -> 'modos_permitidos', '["DIVERSOS"]'::jsonb) ? 'AUTO_FISCAL_LEGADO' then
      if not exists (select 1 from fiscal.parfiscal where y32_instit = v_instit) then
        v_falhas := v_falhas || jsonb_build_object('codigo', 'CONFIG_FISCALPROC', 'mensagem', 'parfiscal da instituição ausente');
      end if;
      if not exists (select 1 from issqn.cissqn ci join inflatores.infla i on ci.q04_inflat = i.i02_codigo
                      where ci.q04_anousu = extract(year from v_hoje) and extract(year from i.i02_data) = extract(year from v_hoje)) then
        v_falhas := v_falhas || jsonb_build_object('codigo', 'CONFIG_INFLATOR', 'mensagem', 'inflator do exercício ausente');
      end if;
      if extract(month from v_hoje) = 12 and not exists (select 1 from issqn.cissqn ci join inflatores.infla i on ci.q04_inflat = i.i02_codigo
                      where ci.q04_anousu = extract(year from v_hoje) + 1 and extract(year from i.i02_data) = extract(year from v_hoje) + 1) then
        v_avisos := v_avisos || jsonb_build_object('codigo', 'CONFIG_INFLATOR_PROXIMO_ANO', 'mensagem', 'cadastre o inflator de janeiro');
      end if;
      if exists (select 1 from configuracoes.db_itensmenu where id_item = 229038 and coalesce(libcliente::text, '') in ('t', 'true')) then
        v_avisos := v_avisos || jsonb_build_object('codigo', 'MODULO_FISCALIZACAO_NOVO_EM_USO', 'mensagem', 'o auto legado não aparece na tela nova');
      end if;
    end if;
  end if;
  -- segurança (E1, E26b)
  v_caminho := array(select btrim(x, ' "') from unnest(string_to_array(coalesce(par ->> 'search_path_fixo', ''), ',')) x where btrim(x) <> '');
  v_seg := jsonb_build_object(
    'dono_superusuario', exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace join pg_roles o on o.oid = p.proowner
                                  where n.nspname = 'dfp_integracao' and o.rolsuper),
    'funcoes_sem_search_path', (select coalesce(jsonb_agg(p.proname), '[]'::jsonb) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                                 where n.nspname = 'dfp_integracao'
                                   and not exists (select 1 from unnest(coalesce(p.proconfig, '{}')) c where c like 'search_path=%pg_temp')),
    'execute_public', (select coalesce(jsonb_agg(p.proname), '[]'::jsonb) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                        where n.nspname = 'dfp_integracao' and has_function_privilege('public', p.oid, 'EXECUTE')),
    'agente_existe', v_agente);
  if (v_seg ->> 'dono_superusuario')::boolean then
    v_falhas := v_falhas || jsonb_build_object('codigo', 'DONO_SUPERUSUARIO', 'mensagem', 'as funções devem pertencer a dfp_integracao_dono (não superusuário)');
  end if;
  if jsonb_array_length(v_seg -> 'funcoes_sem_search_path') > 0 then
    v_falhas := v_falhas || jsonb_build_object('codigo', 'SEARCH_PATH_NAO_FIXO', 'funcoes', v_seg -> 'funcoes_sem_search_path');
  end if;
  if jsonb_array_length(v_seg -> 'execute_public') > 0 then
    v_falhas := v_falhas || jsonb_build_object('codigo', 'EXECUTE_PUBLIC', 'funcoes', v_seg -> 'execute_public');
  end if;
  if v_agente then
    v_seg := v_seg || jsonb_build_object(
      'agente_superusuario', (select rolsuper from pg_roles where rolname = 'dfp_agente'),
      'agente_create', (select coalesce(jsonb_agg(s), '[]'::jsonb) from unnest(v_caminho || array['dfp_integracao']) s
                         where to_regnamespace(s) is not null and has_schema_privilege('dfp_agente', s, 'CREATE')),
      'agente_tabelas', (select coalesce(jsonb_agg(t), '[]'::jsonb) from unnest(array['caixa.arrecad','diversos.diversos','protocolo.cgm',
                           'dfp_integracao.vinculo','dfp_integracao.parametro','dfp_integracao.consulta_log']) t
                          where to_regclass(t) is not null and (has_table_privilege('dfp_agente', t, 'SELECT')
                                or has_table_privilege('dfp_agente', t, 'INSERT') or has_table_privilege('dfp_agente', t, 'UPDATE'))),
      'agente_membro_de', (select coalesce(jsonb_agg(g.rolname), '[]'::jsonb) from pg_auth_members m join pg_roles g on g.oid = m.roleid
                            join pg_roles a on a.oid = m.member where a.rolname = 'dfp_agente'),
      'agente_valido_ate', (select rolvaliduntil from pg_roles where rolname = 'dfp_agente'),
      'agente_limite_conexoes', (select rolconnlimit from pg_roles where rolname = 'dfp_agente'));
    if (v_seg ->> 'agente_superusuario')::boolean then
      v_falhas := v_falhas || jsonb_build_object('codigo', 'AGENTE_SUPERUSUARIO');
    end if;
    if jsonb_array_length(v_seg -> 'agente_create') > 0 then
      v_falhas := v_falhas || jsonb_build_object('codigo', 'AGENTE_COM_CREATE', 'esquemas', v_seg -> 'agente_create',
                    'mensagem', 'revoke create on schema ... from public (ou do papel) - risco de sequestro de nomes');
    end if;
    if jsonb_array_length(v_seg -> 'agente_tabelas') > 0 then
      v_falhas := v_falhas || jsonb_build_object('codigo', 'AGENTE_COM_ACESSO_A_TABELAS', 'tabelas', v_seg -> 'agente_tabelas');
    end if;
    if jsonb_array_length(v_seg -> 'agente_membro_de') > 0 then
      v_falhas := v_falhas || jsonb_build_object('codigo', 'AGENTE_MEMBRO_DE_PAPEL', 'papeis', v_seg -> 'agente_membro_de');
    end if;
  else
    v_avisos := v_avisos || jsonb_build_object('codigo', 'AGENTE_AUSENTE', 'mensagem', 'rode papeis.sql');
  end if;
  -- privilégios do dono exigidos pelas PLs oficiais desta versão
  for r in select distinct n.objeto, n.tipo, n.privilegio from dfp_integracao.fc_privilegios_necessarios() n loop
    if r.tipo = 'TABLE' then
      v_vok := has_table_privilege('dfp_integracao_dono', r.objeto, r.privilegio);
    elsif r.tipo = 'SCHEMA' then
      v_vok := has_schema_privilege('dfp_integracao_dono', r.objeto, 'USAGE');
    else
      v_vok := has_sequence_privilege('dfp_integracao_dono', r.objeto, 'USAGE');
    end if;
    if not v_vok then
      v_falt := v_falt || jsonb_build_object('objeto', r.objeto, 'privilegio', r.privilegio,
                  'grant', format('grant %s on %s %s to dfp_integracao_dono;', lower(r.privilegio),
                                  lower(r.tipo), r.objeto));
    end if;
  end loop;
  if jsonb_array_length(v_falt) > 0 then
    v_falhas := v_falhas || jsonb_build_object('codigo', 'PRIVILEGIO_FALTANDO', 'itens', v_falt);
  end if;
  -- search_path fixo ainda igual ao do banco?
  if coalesce(par ->> 'search_path_fixo', '') = '' then
    v_falhas := v_falhas || jsonb_build_object('codigo', 'SEARCH_PATH_NAO_FIXO', 'mensagem', 'reinstale o pacote');
  end if;
  return jsonb_build_object('ok', true, 'evento', 'ecidade.diagnostico', 'dados', jsonb_build_object(
    'ok', jsonb_array_length(v_falhas) = 0,
    'versao_pacote', dfp_integracao.fc_versao(),
    'pg_versao', current_setting('server_version'), 'pg_versao_num', current_setting('server_version_num')::int,
    'standard_conforming_strings', v_scs,
    'encoding', (select pg_encoding_to_char(encoding) from pg_database where datname = current_database()),
    'ultima_migracao', v_mig, 'k03_tipoinscricao', v_tipoinscr,
    'agora_servidor', now(), 'hoje_local', v_hoje, 'fuso', dfp_integracao.fc_fuso(),
    'fingerprints', v_fp, 'gatilhos', v_gat, 'colunas', v_col, 'configuracao', v_cfg, 'seguranca', v_seg,
    'procdivers_autorizadas', v_procs,
    'procdivers', (select coalesce(jsonb_agg(jsonb_build_object('dv09_procdiver', p2.dv09_procdiver, 'dv09_descr', p2.dv09_descr,
                     'dv09_receit', p2.dv09_receit, 'dv09_tipo', p2.dv09_tipo, 'k03_tipo', a.k03_tipo, 'dv09_hist', p2.dv09_hist,
                     'dv09_proced', p2.dv09_proced, 'v03_tributaria', pr.v03_tributaria, 'dv09_cobranca', p2.dv09_cobranca,
                     'dv09_dtlimite', p2.dv09_dtlimite) order by p2.dv09_procdiver), '[]'::jsonb)
                     from diversos.procdiver p2 left join caixa.arretipo a on a.k00_tipo = p2.dv09_tipo
                     left join divida.proced pr on pr.v03_codigo = p2.dv09_proced
                    where p2.dv09_instit = v_instit),
    'fiscalprocs', (select coalesce(jsonb_agg(jsonb_build_object('y29_codtipo', fp.y29_codtipo, 'y29_descr', fp.y29_descr,
                     'y29_tipoproced', fp.y29_tipoproced, 'y29_coddepto', fp.y29_coddepto) order by fp.y29_codtipo), '[]'::jsonb)
                     from fiscal.fiscalproc fp where fp.y29_tipoproced = 'A'),
    'tipofiscaliza', (select coalesce(jsonb_agg(jsonb_build_object('y27_codtipo', y27_codtipo, 'y27_descr', y27_descr) order by y27_codtipo), '[]'::jsonb)
                       from fiscal.tipofiscaliza where y27_instit = v_instit),
    'departamentos', (select coalesce(jsonb_agg(jsonb_build_object('coddepto', coddepto, 'descrdepto', descrdepto) order by coddepto), '[]'::jsonb)
                       from configuracoes.db_depart where instit = v_instit),
    'cgm_campos_obrigatorios', (select coalesce(jsonb_agg(jsonb_build_object('tipo', p73_tipo_pessoa, 'campo', p73_html_id)), '[]'::jsonb)
                                 from protocolo.cgm_campos_obrigatorios where p73_obrigatorio),
    'parametro', par - 'search_path_fixo',
    'contadores', (select jsonb_build_object('lancados', count(*) filter (where funcao = 'fc_implantar_documento' and resultado = 'OK'),
                                             'rejeitados', count(*) filter (where resultado = 'REJEITADO'),
                                             'simulados', count(*) filter (where resultado = 'SIMULADO'))
                     from dfp_integracao.consulta_log where em > now() - interval '24 hours'),
    'falhas', v_falhas, 'avisos', v_avisos));
end $f$;

-- -----------------------------------------------------------------------------
-- 14. Configuração pelo DBA (fronteira de confiança) - NUNCA concedida ao agente
-- -----------------------------------------------------------------------------
-- p (todas as chaves opcionais; as informadas substituem as atuais):
--   tenant_id, instit, id_usuario, coddepto, login, procdiver_permitidas[], fiscalproc_permitidas[],
--   valor_maximo, modos_permitidos[], origens_permitidas[], cgm_criar_permitido, tipos_empresa_permitidos[],
--   limite_consultas_hora, fuso, lancamento_real_habilitado, procedencia_divida_manual_aceita,
--   historico_arrehist, gravar_db_acount, log_retencao_dias, relogio_de_teste_permitido,
--   fiscal {tipofiscaliza, rua_nao_informada, bairro_nao_informado, historico_arrehist, tipoandam}
create or replace function dfp_integracao.fc_configurar(p jsonb)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $f$
declare
  k text;
  v jsonb;
  par jsonb;
  v_permitidas text[] := array['tenant_id','instit','id_usuario','coddepto','login','procdiver_permitidas','fiscalproc_permitidas',
    'valor_maximo','modos_permitidos','origens_permitidas','cgm_criar_permitido','tipos_empresa_permitidos','limite_consultas_hora',
    'fuso','lancamento_real_habilitado','procedencia_divida_manual_aceita','historico_arrehist','gravar_db_acount',
    'log_retencao_dias','relogio_de_teste_permitido','fiscal'];
  x text;
begin
  if p is null or jsonb_typeof(p) <> 'object' then
    raise exception 'fc_configurar: informe um objeto JSON';
  end if;
  for k in select jsonb_object_keys(p) loop
    if not (k = any (v_permitidas)) then
      raise exception 'fc_configurar: chave desconhecida %', k;
    end if;
  end loop;
  -- validações
  if p ? 'tenant_id' and coalesce(p ->> 'tenant_id', '') !~ '^[a-z0-9][a-z0-9_-]{1,62}$' then
    raise exception 'fc_configurar: tenant_id inválido';
  end if;
  if p ? 'instit' and not exists (select 1 from configuracoes.db_config where codigo = (p ->> 'instit')::integer) then
    raise exception 'fc_configurar: instituição % não existe em db_config', p ->> 'instit';
  end if;
  if p ? 'id_usuario' then
    if not exists (select 1 from configuracoes.db_usuarios where id_usuario = (p ->> 'id_usuario')::integer and usuarioativo = 1) then
      raise exception 'fc_configurar: usuário % inexistente ou inativo', p ->> 'id_usuario';
    end if;
    if not p ? 'login' then
      p := p || jsonb_build_object('login', (select btrim(login) from configuracoes.db_usuarios where id_usuario = (p ->> 'id_usuario')::integer));
    end if;
  end if;
  if p ? 'login' and p ? 'id_usuario'
     and (p ->> 'login') is distinct from (select btrim(login) from configuracoes.db_usuarios where id_usuario = (p ->> 'id_usuario')::integer) then
    raise exception 'fc_configurar: login não corresponde ao id_usuario';
  end if;
  if p ? 'coddepto' and jsonb_typeof(p -> 'coddepto') <> 'null' and not exists (
        select 1 from configuracoes.db_depart where coddepto = (p ->> 'coddepto')::integer
           and instit = coalesce((p ->> 'instit')::integer, (select (valor #>> '{}')::integer from dfp_integracao.parametro where chave = 'instit'))) then
    raise exception 'fc_configurar: departamento % não é da instituição', p ->> 'coddepto';
  end if;
  foreach k in array array['procdiver_permitidas','fiscalproc_permitidas','modos_permitidos','origens_permitidas','tipos_empresa_permitidos'] loop
    if p ? k and jsonb_typeof(p -> k) <> 'array' then
      raise exception 'fc_configurar: % deve ser uma lista', k;
    end if;
  end loop;
  if p ? 'procdiver_permitidas' then
    for x in select jsonb_array_elements_text(p -> 'procdiver_permitidas') loop
      if not exists (select 1 from diversos.procdiver where dv09_procdiver = x::integer) then
        raise exception 'fc_configurar: procdiver % não existe', x;
      end if;
    end loop;
  end if;
  if p ? 'modos_permitidos' and exists (select 1 from jsonb_array_elements_text(p -> 'modos_permitidos') m
                                         where m not in ('DIVERSOS','AUTO_FISCAL_LEGADO')) then
    raise exception 'fc_configurar: modos_permitidos aceita DIVERSOS e AUTO_FISCAL_LEGADO';
  end if;
  if p ? 'origens_permitidas' and exists (select 1 from jsonb_array_elements_text(p -> 'origens_permitidas') m
                                           where m not in ('CGM','INSCRICAO','MATRICULA')) then
    raise exception 'fc_configurar: origens_permitidas aceita CGM, INSCRICAO e MATRICULA';
  end if;
  if p ? 'valor_maximo' and (p ->> 'valor_maximo')::numeric <= 0 then
    raise exception 'fc_configurar: valor_maximo deve ser positivo';
  end if;
  if p ? 'fuso' and not exists (select 1 from pg_timezone_names where name = p ->> 'fuso') then
    raise exception 'fc_configurar: fuso horário desconhecido';
  end if;
  if p ? 'historico_arrehist' and jsonb_typeof(p -> 'historico_arrehist') <> 'null'
     and not exists (select 1 from caixa.histcalc where k01_codigo = (p ->> 'historico_arrehist')::integer) then
    raise exception 'fc_configurar: histórico % não existe em histcalc', p ->> 'historico_arrehist';
  end if;
  foreach k in array array['procdiver_permitidas','fiscalproc_permitidas','tipos_empresa_permitidos'] loop
    if p ? k then
      p := jsonb_set(p, array[k], (select coalesce(jsonb_agg(to_jsonb(el.vl::bigint)), '[]'::jsonb) from jsonb_array_elements_text(p -> k) el(vl)));
    end if;
  end loop;
  for k, v in select * from jsonb_each(p) loop
    insert into dfp_integracao.parametro (chave, valor) values (k, v)
    on conflict (chave) do update set valor = excluded.valor, atualizado_em = now(), atualizado_por = session_user;
  end loop;
  perform dfp_integracao.fc_log('fc_configurar', null, null, null, null, 'OK', array_to_string(array(select jsonb_object_keys(p)), ','));
  par := dfp_integracao.fc_parametros();
  return par - 'search_path_fixo';
end $f$;

-- -----------------------------------------------------------------------------
-- 15. Dono, search_path fixo e privilégios (E1) - refeito a cada instalação
-- -----------------------------------------------------------------------------
do $fixar$
declare
  v_lista text;
  v_cfg text;
  r record;
begin
  -- lista de esquemas do banco (ALTER DATABASE ... SET search_path), sem "$user"
  select substr(c, strpos(c, '=') + 1) into v_cfg
    from pg_db_role_setting s join pg_database d on d.oid = s.setdatabase, unnest(s.setconfig) c
   where d.datname = current_database() and s.setrole = 0 and c like 'search_path=%';
  v_cfg := coalesce(v_cfg, current_setting('search_path'));
  select string_agg(quote_ident(s), ', ' order by o) into v_lista
    from (select btrim(x, ' "') as s, min(o) as o
            from unnest(string_to_array(v_cfg, ',')) with ordinality u(x, o)
           where btrim(x, ' "') not in ('$user', 'pg_temp', 'pg_catalog', 'dfp_integracao', '')
           group by 1) z
   where to_regnamespace(quote_ident(s)) is not null;
  if v_lista is null or strpos(v_lista, 'caixa') = 0 or strpos(v_lista, 'public') = 0 then
    raise exception 'dfp_integracao: search_path do banco sem os esquemas do e-Cidade (%)', v_cfg;
  end if;
  -- pg_catalog explícito primeiro e pg_temp por último (E1)
  v_lista := 'pg_catalog, ' || v_lista || ', pg_temp';
  insert into dfp_integracao.parametro (chave, valor) values ('search_path_fixo', to_jsonb(v_lista))
  on conflict (chave) do update set valor = excluded.valor, atualizado_em = now(), atualizado_por = session_user;
  insert into dfp_integracao.parametro (chave, valor) values ('versao_pacote', to_jsonb(dfp_integracao.fc_versao()))
  on conflict (chave) do update set valor = excluded.valor, atualizado_em = now(), atualizado_por = session_user;

  -- funções de versões anteriores que não existem mais nesta versão: toda função
  -- criada/substituída por ESTE script tem xmin = transação corrente
  for r in select p.oid::regprocedure as f from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'dfp_integracao' and p.xmin::text::bigint <> (txid_current() % 4294967296) loop
    execute format('drop function %s', r.f);
  end loop;
  for r in select p.oid::regprocedure as f, p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'dfp_integracao' loop
    execute format('alter function %s owner to dfp_integracao_dono', r.f);
    execute format('alter function %s security definer', r.f);
    execute format('alter function %s set search_path = %s', r.f, v_lista);
    execute format('alter function %s set standard_conforming_strings = off', r.f);
    execute format('alter function %s set lock_timeout = %L', r.f, '10s');
    execute format('revoke all on function %s from public', r.f);
  end loop;
  for r in select c.oid::regclass as t, c.relkind from pg_class c join pg_namespace n on n.oid = c.relnamespace
            where n.nspname = 'dfp_integracao' and c.relkind in ('r', 'S', 'p') loop
    -- sequências de colunas serial acompanham a tabela
    if r.relkind <> 'S' then
      execute format('alter table %s owner to dfp_integracao_dono', r.t);
    end if;
    execute format('revoke all on %s %s from public', case when r.relkind = 'S' then 'sequence' else 'table' end, r.t);
  end loop;
  execute 'alter schema dfp_integracao owner to dfp_integracao_dono';
  execute 'revoke all on schema dfp_integracao from public';
  execute 'alter default privileges for role dfp_integracao_dono in schema dfp_integracao revoke execute on functions from public';
  execute format('alter default privileges for role %I in schema dfp_integracao revoke execute on functions from public', current_user);
  -- se o papel do agente já existir (reinstalação), reconcede só a API
  if exists (select 1 from pg_roles where rolname = 'dfp_agente') then
    execute 'grant usage on schema dfp_integracao to dfp_agente';
    execute 'grant execute on function dfp_integracao.fc_versao(), dfp_integracao.fc_diagnostico(jsonb),
               dfp_integracao.fc_verificar_contribuinte(jsonb), dfp_integracao.fc_implantar_documento(jsonb),
               dfp_integracao.fc_cancelar_documento(jsonb), dfp_integracao.fc_situacao_debito(integer,integer,integer),
               dfp_integracao.fc_varrer_situacoes(integer), dfp_integracao.fc_reconciliar(jsonb),
               dfp_integracao.fc_vincular_lancamento_manual(jsonb) to dfp_agente';
    execute 'revoke all on all tables in schema dfp_integracao from dfp_agente';
    execute 'revoke all on all sequences in schema dfp_integracao from dfp_agente';
  end if;
end $fixar$;

commit;
select 'dfp_integracao ' || dfp_integracao.fc_versao() || ' instalado' as resultado;
