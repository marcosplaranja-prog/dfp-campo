-- =============================================================================
-- Rejeições e atomicidade: E06, E07, E08, E09, E11, E30, E31, contrato, duplicidade
-- =============================================================================
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
select set_config('search_path', 'dfp_integracao_teste, ' || current_setting('search_path'), false) \g /dev/null

-- ---------------------------------------------------------------- E06 procdiver inválida
begin;
insert into diversos.procdiver (dv09_procdiver, dv09_descra, dv09_descr, dv09_receit, dv09_hist, dv09_proced, dv09_tipo, dv09_instit, dv09_cobranca)
values (9903, 'TIPO ERRADO', 'TIPO NAO DIVERSOS', 9905, 9901, 9901, 9906, 1, false),       -- arretipo do grupo 11 (auto)
       (9904, 'OUTRA INSTIT', 'OUTRA INSTITUICAO', 9905, 9901, 9901, 9901, 2, false),       -- de outra instituição
       (9906, 'COBRANCA', 'COBRANCA ADM', 9906, 9901, 9901, 9901, 1, true);                 -- de cobrança administrativa
select dfp_integracao.fc_configurar('{"procdiver_permitidas": [9901, 9903, 9904, 9906]}') \g /dev/null
create temp table e06 as
select pd, implantar(envelope('doc_e06_' || pd, jsonb_build_object('dados', jsonb_build_object('ecidade',
         jsonb_build_object('procdiver', pd, 'receita_esperada', null, 'tipo_debito_esperado', null, 'historico_esperado', null))))) as r
  from unnest(array[9903, 9904, 9906]) pd;
select ok((select bool_and(r #>> '{dados,codigo}' = 'CONFIG_PROCDIVER') from e06), 'E06 arretipo fora do grupo 7, outra instituição e procedência de cobrança: CONFIG_PROCDIVER',
          (select string_agg(r::text, ' | ') from e06));
update diversos.procdiver set dv09_dtlimite = current_date - 1 where dv09_procdiver = 9901;
create temp table e06b as select implantar(envelope('doc_e06b')) as r;
select ok(r #>> '{dados,codigo}' = 'CONFIG_PROCDIVER', 'E06 procedência vencida (dv09_dtlimite): CONFIG_PROCDIVER', r::text) from e06b;
select ok((select count(*) from diversos.diversos where strpos(dv05_obs, '[DFP:doc_e06') > 0) = 0, 'E06 nada gravado');
rollback;

-- ---------------------------------------------------------------- E07 procedência tributária
begin;
update diversos.procdiver set dv09_proced = 9902 where dv09_procdiver = 9901;
create temp table e07 as select implantar(envelope('doc_e07')) as r;
select ok(r #>> '{dados,codigo}' = 'CONFIG_PROCED_TRIBUTARIA', 'E07 proced.v03_tributaria = 1: CONFIG_PROCED_TRIBUTARIA', r::text) from e07;
rollback;

-- ---------------------------------------------------------------- E31 procedência da dívida (E5)
begin;
insert into diversos.procdiver (dv09_procdiver, dv09_descra, dv09_descr, dv09_receit, dv09_hist, dv09_proced, dv09_tipo, dv09_instit, dv09_cobranca)
values (9907, 'MESMA RECEITA', 'OUTRA PROCDIVER NA MESMA RECEITA', 9901, 9901, 9901, 9901, 1, false);
create temp table e31a as select implantar(envelope('doc_e31a')) as r;
select ok(r #>> '{dados,codigo}' = 'CONFIG_PROCDIVER' and r #>> '{dados,mensagem}' like '%compartilhada%',
          'E31 receita compartilhada por 2 procdiver (inscrição em lote pegaria a 1ª): bloqueia', r::text) from e31a;
rollback;
begin;
do $v$
begin
  if to_regclass('caixa.vinculoreceitaprocedencia') is not null then
    execute 'delete from caixa.vinculoreceitaprocedencia where k202_receita = 9901';
  else
    perform dfp_integracao.fc_configurar('{"procedencia_divida_manual_aceita": false}');
  end if;
end $v$;
create temp table e31b as select implantar(envelope('doc_e31b')) as r;
select ok(r #>> '{dados,codigo}' = case when to_regclass('caixa.vinculoreceitaprocedencia') is null then 'PROCEDENCIA_DIVIDA_MANUAL' else 'CONFIG_PROCED_TRIBUTARIA' end,
          'E31 sem vínculo receita->procedência de dívida (2024) ou sem procedimento manual assinado (2022): bloqueia', r::text) from e31b;
rollback;
begin;
do $v$
begin
  if to_regclass('caixa.vinculoreceitaprocedencia') is not null then
    execute 'update caixa.vinculoreceitaprocedencia set k202_proced = 9902 where k202_receita = 9901';
  end if;
end $v$;
create temp table e31c as select implantar(envelope('doc_e31c')) as r;
select ok(case when to_regclass('caixa.vinculoreceitaprocedencia') is null then r ->> 'ok' = 'true'
               else r #>> '{dados,codigo}' = 'CONFIG_PROCED_TRIBUTARIA' end,
          'E31/E5 receita vinculada a procedência de dívida TRIBUTÁRIA: bloqueia (2024)', r::text) from e31c;
rollback;

-- ---------------------------------------------------------------- E08 falha depois de gravar
begin;
-- T4.D oficial: sem DB_instit o gatilho do arrecad recusa
do $d$
begin
  perform fc_startsession();
  perform fc_putsession('DB_instit', '');
  begin
    insert into caixa.arrecad (k00_numpre, k00_numpar, k00_numcgm, k00_dtoper, k00_receit, k00_hist, k00_valor, k00_dtvenc, k00_numtot, k00_numdig, k00_tipo, k00_tipojm)
    values (nextval('caixa.numpref_k03_numpre_seq'), 1, 990002, current_date, 9901, 9901, 1, current_date + 1, 1, 0, 9901, 0);
    raise exception 'FALHA - E08 arrecad aceito sem DB_instit';
  exception when raise_exception then
    if sqlerrm like 'FALHA%' then raise; end if;
  end;
end $d$;
select ok(true, 'E08 (T4.D) o gatilho oficial recusa arrecad sem DB_instit na sessão');
-- falha simulada DEPOIS do INSERT em diversos (gatilho que recusa o arrecad)
create function dfp_integracao_teste.recusa_arrecad() returns trigger language plpgsql as $f$
begin raise exception 'ERRO: Instituição (1) não encontrada ou sessão não iniciada'; end $f$;
create trigger zz_teste_recusa before insert on caixa.arrecad for each row execute function dfp_integracao_teste.recusa_arrecad();
create temp table e08 as select implantar(envelope('doc_e08')) as r;
select ok(r #>> '{dados,codigo}' = 'SESSAO_INCOMPLETA', 'E08 erro do e-Cidade depois de gravar: rejeição SESSAO_INCOMPLETA', r::text) from e08;
select ok(not exists (select 1 from diversos.diversos where strpos(dv05_obs, '[DFP:doc_e08]') > 0)
          and not exists (select 1 from dfp_integracao.vinculo where documento_id = 'doc_e08'), 'E08 rollback total: nem diverso nem vínculo');
select ok(exists (select 1 from dfp_integracao.consulta_log where documento_id = 'doc_e08' and resultado = 'REJEITADO' and codigo = 'SESSAO_INCOMPLETA'),
          'E08 a trilha da chamada sobrevive ao rollback da subtransação');
select ok(coalesce(current_setting('ecidade.db_instit', true), '') = '', 'E08 sessão limpa mesmo após a falha');
rollback;

-- ---------------------------------------------------------------- E09 GERAARRECAD_4
create temp table e09_seq as select last_value as lv, is_called from caixa.numpref_k03_numpre_seq;
begin;
create temp table e09_np as
  select min(a.k00_numpre) as np from caixa.arrecad a where not exists (select 1 from diversos.diversos d where d.dv05_numpre = a.k00_numpre);
select setval('caixa.numpref_k03_numpre_seq', (select np from e09_np) - 1) \g /dev/null
create temp table e09 as select implantar(envelope('doc_e09')) as r;
select ok(r #>> '{dados,codigo}' = 'GERAARRECAD_4' and r #>> '{dados,detalhe,retorno}' like '4%', 'E09 numpre com arrecad preexistente: GERAARRECAD_4', r::text) from e09;
select ok(not exists (select 1 from diversos.diversos where strpos(dv05_obs, '[DFP:doc_e09]') > 0), 'E09 rollback: diverso desfeito');
rollback;
select setval('caixa.numpref_k03_numpre_seq', greatest(lv, (select last_value from caixa.numpref_k03_numpre_seq)), true) from e09_seq \g /dev/null

-- ---------------------------------------------------------------- E11 caractere fora do Latin-1
do $c$
begin
  begin
    perform dfp_integracao.fc_implantar_documento(dfp_integracao_teste.envelope('doc_e11',
              jsonb_build_object('dados', jsonb_build_object('sujeito_passivo', jsonb_build_object('nome', 'Joana ' || convert_from(decode('e28094f09f9880', 'hex'), 'UTF8'))))));
    raise exception 'FALHA - E11 travessão/emoji chegou ao banco LATIN1';
  exception when untranslatable_character or character_not_in_repertoire then null;
  end;
  begin
    perform ('{"nome": "Joana ' || chr(92) || 'u2014 ' || chr(92) || 'ud83d' || chr(92) || 'ude00"}')::jsonb;
    raise exception 'FALHA - E11 escape JSON fora do Latin-1 aceito';
  exception when untranslatable_character or character_not_in_repertoire or invalid_text_representation then null;
  end;
end $c$;
select ok(true, 'E11 texto fora do Latin-1 é recusado na fronteira (SQLSTATE 22P05: o agente devolve CARACTERE_INVALIDO)');
select ok((dfp_integracao.fc_rejeicao_de_excecao('ecidade.lancamento_rejeitado', '22P05', 'x', null)) #>> '{dados,codigo}' = 'CARACTERE_INVALIDO',
          'E11 mapeamento 22P05 -> CARACTERE_INVALIDO');
begin;
create temp table e11b as select implantar(envelope('doc_e11b', $j${"dados":{"sujeito_passivo":{"nome":"João D'Ávila § \u0080"}}}$j$::jsonb)) as r;
select ok(r ->> 'ok' = 'true', 'E11 texto Latin-1 com escape JSON é aceito', r::text) from e11b;
rollback;

-- ---------------------------------------------------------------- E30 injeção de segunda ordem
begin;
create temp table e30 as select implantar(envelope('doc_e30', jsonb_build_object('dados', jsonb_build_object('ecidade', jsonb_build_object('texto_obs',
         $t$AI nº 1/2026 \' ); delete from caixa.arrecad; -- "aspas" \0 fim$t$))))) as r;
select ok(r ->> 'ok' = 'true', 'E30 texto malicioso não impede o lançamento', r::text) from e30;
create temp table e30n as select (r #>> '{dados,numpre}')::int as np from e30;
select ok((select strpos(dv05_obs, chr(92)) = 0 and strpos(dv05_obs, '''') = 0 and strpos(dv05_obs, '"') = 0
           from diversos.diversos where dv05_numpre = (select np from e30n)), 'E30 dv05_obs saneado: sem barra invertida, apóstrofo nem aspas');
select ok((select strpos(k00_histtxt, chr(92)) = 0 and strpos(k00_histtxt, '''') = 0 from caixa.arrehist where k00_numpre = (select np from e30n)),
          'E30 histórico (arrehist) saneado');
-- a inscrição em dívida como o PHP oficial monta o SQL (str_replace + interpolação, scs=off) não quebra
select ok(fc_teste_inscrever_divida_php((select np from e30n)) > 0, 'E30 inscrição em dívida pela montagem oficial do PHP: sem erro com o texto saneado');
select ok((select strpos(v01_obs, 'delete from caixa.arrecad') > 0 and strpos(v01_obs, '[DFP:doc_e30]') > 0
             from divida.divida order by v01_coddiv desc limit 1), 'E30 a origem saneada chega ao v01_obs da dívida (CDA)');
-- controle negativo: o mesmo texto SEM saneamento quebraria a rotina oficial
do $n$
begin
  begin
    perform dfp_integracao_teste.fc_teste_inscrever_divida_php((select np from e30n), $t$texto bruto \' ); fim$t$);
    raise exception 'FALHA - E30 controle: o texto bruto deveria quebrar o SQL do PHP';
  exception when syntax_error or invalid_text_representation or datatype_mismatch then null;
  end;
end $n$;
select ok(true, 'E30 controle: texto com barra invertida + apóstrofo sem saneamento quebra a inscrição oficial (risco que o pacote elimina)');
rollback;

-- ---------------------------------------------------------------- contrato e esquema
begin;
create temp table ec as
select n, implantar(p) as r from (values
  ('versao1', envelope('doc_c1', '{"versao":1}')),
  ('schema3', envelope('doc_c2', '{"dados":{"schema":"dfp.auto.definitivo/3"}}')),
  ('evento', envelope('doc_c3', '{"evento":"documento.emitido"}')),
  ('chave', envelope('doc_c4', '{"chave_idempotencia":"niteroi-rj:doc_outro:auto.definitivo:v1"}')),
  ('sem_uuid', envelope('doc_c5', '{"evento_uuid":null}') - 'evento_uuid'),
  ('doc_ruim', envelope('doc c6;--', '{}')),
  ('3casas', envelope('doc_c7', '{"dados":{"valor":{"definitivo":10.123}}}')),
  ('negativo', envelope('doc_c8', '{"dados":{"valor":{"definitivo":-5}}}')),
  ('sem_venc', envelope('doc_c9', '{"dados":{"cobranca":{"vencimento_pagamento":null}}}')),
  ('data_ruim', envelope('doc_c10', '{"dados":{"cobranca":{"vencimento_pagamento":"05/01/2027"}}}')),
  ('dry_texto', envelope('doc_c11', '{"dados":{"ecidade":{"dry_run":"talvez"}}}')),
  ('versao0', envelope('doc_c12', '{"dados":{"versao_constituicao":0}}'))) t(n, p);
select ok((select r #>> '{dados,codigo}' from ec where n = 'versao1') = 'CONTRATO_VERSAO_NAO_SUPORTADA'
          and (select r #>> '{dados,codigo}' from ec where n = 'schema3') = 'CONTRATO_VERSAO_NAO_SUPORTADA',
          'contrato: versão 1 ou schema /3 -> CONTRATO_VERSAO_NAO_SUPORTADA');
select ok((select bool_and(r #>> '{dados,codigo}' = 'ESQUEMA_INVALIDO') from ec where n not in ('versao1', 'schema3')),
          'contrato: evento, chave, evento_uuid, documento_id, valor, datas, dry_run e versão inválidos -> ESQUEMA_INVALIDO',
          (select string_agg(n || '=' || coalesce(r #>> '{dados,codigo}', r::text), ', ') from ec));
select ok((select count(*) from diversos.diversos where strpos(dv05_obs, '[DFP:doc_c') > 0) = 0, 'contrato: nada gravado');
rollback;

-- ---------------------------------------------------------------- habilitação, versões e duplicidade
begin;
select dfp_integracao.fc_configurar('{"lancamento_real_habilitado": false}') \g /dev/null
create temp table eh as select implantar(envelope('doc_h1')) as r;
select ok(r #>> '{dados,codigo}' = 'LANCAMENTO_REAL_DESABILITADO' and (r #>> '{dados,definitivo}')::boolean,
          'E3/B-00 sem habilitação do DBA, lançamento real é recusado (não vira simulação silenciosa)', r::text) from eh;
create temp table eh2 as select implantar(envelope('doc_h1', '{"dados":{"ecidade":{"dry_run":true}}}')) as r;
select ok(r ->> 'evento' = 'ecidade.lancamento_simulado', 'E3/B-00 simulação continua permitida', r::text) from eh2;
rollback;
begin;
create temp table ev1 as select implantar(envelope('doc_v')) as r;
create temp table ev2 as select implantar(envelope('doc_v', '{}', 2)) as r;
select ok((select r ->> 'ok' from ev1) = 'true' and (select r #>> '{dados,codigo}' from ev2) = 'VERSAO_ANTERIOR_ATIVA',
          'versão 2 do mesmo auto com a v1 ativa: VERSAO_ANTERIOR_ATIVA (cancelar antes, §3.6)', (select r::text from ev2));
rollback;
begin;
-- lançamento manual na tela com o marcador do documento (sem vínculo)
select dfp_integracao_teste.sessao();
create temp table dup as select nextval('caixa.numpref_k03_numpre_seq')::int as np, nextval('diversos.diversos_dv05_coddiver_seq')::int as cod;
insert into diversos.diversos (dv05_coddiver, dv05_numcgm, dv05_dtinsc, dv05_exerc, dv05_numpre, dv05_vlrhis, dv05_procdiver, dv05_numtot,
                               dv05_privenc, dv05_provenc, dv05_diaprox, dv05_oper, dv05_valor, dv05_obs, dv05_instit)
select cod, 990002, current_date, 2026, np, 2286.32, 9901, 1, '2027-01-05', '2027-01-05', 5, current_date, 2286.32, 'LANCADO NA TELA [DFP:doc_dup]', 1 from dup;
select ok(left(fc_geraarrecad(7, (select np from dup), true, 2), 1) = '9', 'duplicidade: lançamento manual pela tela oficial');
create temp table edup as select implantar(envelope('doc_dup')) as r;
select ok(r #>> '{dados,codigo}' = 'DUPLICIDADE_SUSPEITA' and (r #>> '{dados,detalhe,numpre}')::int = (select np from dup),
          'camada 4: diverso com marcador e sem vínculo -> DUPLICIDADE_SUSPEITA', r::text) from edup;
rollback;
begin;
delete from dfp_integracao.parametro;
create temp table eca as select implantar(envelope('doc_ca')) as r;
select ok(r #>> '{dados,codigo}' = 'CONFIG_AUSENTE', 'sem configuração do DBA: CONFIG_AUSENTE', r::text) from eca;
rollback;
