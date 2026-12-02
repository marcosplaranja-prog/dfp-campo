-- =============================================================================
-- Simulação (dry-run): E23 e CRITICA E3 (a simulação NÃO consome idempotência)
-- =============================================================================
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
select set_config('search_path', 'dfp_integracao_teste, ' || current_setting('search_path'), false) \g /dev/null

begin;
create temp table antes as
select (select count(*) from diversos.diversos) as div, (select count(*) from caixa.arrecad) as arr, (select count(*) from caixa.arrehist) as hist,
       (select count(*) from protocolo.cgm) as cgm, (select count(*) from dfp_integracao.vinculo) as vinc,
       (select count(*) from dfp_integracao.evento_processado) as ev, (select last_value from caixa.numpref_k03_numpre_seq) as seq;
-- E23 dry_run no payload, com criação de CGM no caminho
create temp table e23 as select implantar(envelope('doc_e23', '{"dados":{"sujeito_passivo":{"cpf_cnpj":"99000000564","nome":"Pessoa Simulada Ficticia","domicilio":{"origem":"DECLARADO_AUTUADO"}},"ecidade":{"dry_run":true,"cgm":{"criar_se_ausente":true}}}}')) as r;
select ok(r ->> 'ok' = 'true' and r ->> 'evento' = 'ecidade.lancamento_simulado' and (r ->> 'simulado')::boolean
          and (r #>> '{dados,simulado}')::boolean and (r #>> '{dados,numpre}') is not null and (r #>> '{dados,cgm_criado}')::boolean,
          'E23 dry-run devolve lancamento_simulado com o previsto (numpre, CGM a criar)', r::text) from e23;
select ok((select count(*) from diversos.diversos) = div and (select count(*) from caixa.arrecad) = arr and (select count(*) from caixa.arrehist) = hist
          and (select count(*) from protocolo.cgm) = cgm and (select count(*) from dfp_integracao.vinculo) = vinc
          and (select count(*) from dfp_integracao.evento_processado) = ev, 'E23 nenhuma linha persistida (diversos, arrecad, arrehist, CGM, vínculo)') from antes;
select ok((select last_value from caixa.numpref_k03_numpre_seq) > seq, 'E23 só as sequências foram consumidas (buraco aceitável no numpre)') from antes;
select ok(exists (select 1 from dfp_integracao.consulta_log where documento_id = 'doc_e23' and resultado = 'SIMULADO'), 'E23 simulação registrada na trilha');
select ok(coalesce(current_setting('ecidade.db_instit', true), '') = '', 'E23 sessão limpa depois da simulação');
-- E3: a mesma chave, agora de verdade, lança
create temp table e3 as select implantar(envelope('doc_e23', '{"dados":{"sujeito_passivo":{"cpf_cnpj":"99000000564","nome":"Pessoa Simulada Ficticia","domicilio":{"origem":"DECLARADO_AUTUADO"}},"ecidade":{"dry_run":false,"cgm":{"criar_se_ausente":true}}}}')) as r;
select ok(r ->> 'evento' = 'ecidade.debito_lancado' and not (r #>> '{dados,ja_existia}')::boolean,
          'E3 homologa -> desliga dry-run -> a MESMA chave lança de verdade (não ficou consumida)', r::text) from e3;
-- auto.simular: evento próprio, chave própria; avisa que já está lançado
create temp table e3s as select implantar(envelope('doc_e23', jsonb_build_object('evento', 'auto.simular',
         'chave_idempotencia', 'niteroi-rj:doc_e23:auto.simular:' || gen_random_uuid()::text,
         'dados', jsonb_build_object('sujeito_passivo', jsonb_build_object('cpf_cnpj', '99000000564'))))) as r;
select ok(r ->> 'evento' = 'ecidade.lancamento_simulado' and r #> '{dados,avisos}' @> '[{"codigo":"JA_LANCADO"}]',
          'E3 auto.simular de documento já lançado: simulação com aviso JA_LANCADO', r::text) from e3s;
select ok((select count(*) from dfp_integracao.vinculo where documento_id = 'doc_e23') = 1, 'E3 a simulação não criou vínculo');
rollback;

begin;
-- o agente pode forçar a simulação (o mais restritivo entre payload e pull, E3)
create temp table e3a as select implantar(envelope('doc_e3a', '{"execucao":{"dry_run":true}}')) as r;
select ok(r ->> 'evento' = 'ecidade.lancamento_simulado', 'E3 execucao.dry_run=true do agente prevalece sobre dry_run=false do payload', r::text) from e3a;
create temp table e3b as select implantar(envelope('doc_e3a', '{"execucao":{"dry_run":false}}')) as r;
select ok(r ->> 'evento' = 'ecidade.debito_lancado', 'E3 depois, sem o bloqueio do agente, a mesma chave lança', r::text) from e3b;
-- auto.simular nunca grava, mesmo com dry_run=false no payload
create temp table e3c as select implantar(envelope('doc_e3c', jsonb_build_object('evento', 'auto.simular',
         'chave_idempotencia', 'niteroi-rj:doc_e3c:auto.simular:' || gen_random_uuid()::text))) as r;
select ok(r ->> 'evento' = 'ecidade.lancamento_simulado' and not exists (select 1 from dfp_integracao.vinculo where documento_id = 'doc_e3c'),
          'E3 auto.simular é sempre simulação', r::text) from e3c;
-- simulação de AUTO_FISCAL_LEGADO também não grava
create temp table e3d as select implantar(envelope('doc_e3d', '{"dados":{"ecidade":{"modo_lancamento":"AUTO_FISCAL_LEGADO","fiscalproc":9901,"dry_run":true}}}')) as r;
select ok(r ->> 'evento' = 'ecidade.lancamento_simulado' and (r #>> '{dados,codauto}') is not null
          and not exists (select 1 from fiscal.auto where y50_codauto = (r #>> '{dados,codauto}')::int),
          'E23 simulação no modo AUTO_FISCAL_LEGADO não deixa auto', r::text) from e3d;
rollback;
