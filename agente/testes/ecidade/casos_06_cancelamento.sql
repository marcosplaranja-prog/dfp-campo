-- =============================================================================
-- Cancelamento (§3.6): E16, E35 (CRITICA E12) e recusas por situação
-- =============================================================================
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
select set_config('search_path', 'dfp_integracao_teste, ' || current_setting('search_path'), false) \g /dev/null

create or replace function pg_temp.lancar(p_doc text, p_extra jsonb default '{}')
returns integer language plpgsql as $f$
declare r jsonb;
begin
  r := dfp_integracao_teste.implantar(dfp_integracao_teste.envelope(p_doc, p_extra));
  if r ->> 'ok' <> 'true' then raise exception 'lançamento falhou: %', r; end if;
  return (r #>> '{dados,numpre}')::integer;
end $f$;
create or replace function pg_temp.cancelar(p_doc text, p_numpre integer, p_extra jsonb default '{}')
returns jsonb language sql as $f$
  select dfp_integracao_teste.agente(format('select dfp_integracao.fc_cancelar_documento(%L::jsonb)',
           dfp_integracao_teste.envelope_cancelamento(p_doc, p_numpre, p_extra)::text))
$f$;

-- ---------------------------------------------------------------- E16 sem pagamento
begin;
create temp table n as select pg_temp.lancar('doc_c1') as np;
create temp table c1 as select pg_temp.cancelar('doc_c1', np) as r from n;
select ok(r ->> 'ok' = 'true' and r ->> 'evento' = 'ecidade.debito_cancelado' and (r #>> '{dados,cancdebitos}') is not null,
          'E16 cancelamento sem pagamento: debito_cancelado com o código de cancdebitos', r::text) from c1;
create temp table k as select (r #>> '{dados,cancdebitos}')::bigint as k20 from c1;
select ok((select k20_cancdebitostipo = 1 and length(k20_descr) <= 50 and k20_descr = convert_from(convert_to(k20_descr, 'LATIN1'), 'LATIN1')
                  and k20_usuario = 9901 and k20_instit = 1 and k20_depart = 9901 and k20_descr like 'DFP RECURSO PROCEDENTE%'
             from caixa.cancdebitos where k20_codigo = (select k20 from k)),
          'E35/E12 cancdebitos tipo 1 (Normal), k20_descr <= 50 caracteres Latin-1, usuário e departamento técnicos');
select ok(exists (select 1 from caixa.cancdebitosreg r join caixa.cancdebitosprocreg p on p.k24_cancdebitosreg = r.k21_sequencia
                   join caixa.cancdebitosproc c on c.k23_codigo = p.k24_codigo
                  where r.k21_codigo = (select k20 from k) and r.k21_numpre = (select np from n) and c.k23_cancdebitostipo = 1
                    and strpos(c.k23_obs, 'NIT-050133/000334/2026') > 0 and p.k24_vlrhis = 2286.32),
          'E16 trilha oficial: cancdebitosreg + cancdebitosproc (texto longo com o processo) + cancdebitosprocreg com valores');
select ok(not exists (select 1 from caixa.arrecad where k00_numpre = (select np from n))
          and exists (select 1 from caixa.arrecant where k00_numpre = (select np from n))
          and exists (select 1 from caixa.arrehist where k00_numpre = (select np from n) and strpos(k00_histtxt, 'cancelamento') > 0),
          'E16 arrecad -> arrecant e arrehist do cancelamento');
select ok(exists (select 1 from diversos.diversos where dv05_numpre = (select np from n)), 'E16 o diverso NÃO é apagado (rastreabilidade)');
select ok(exists (select 1 from fc_statusdebitos((select np from n), null, null, null, false) where rtstatus = 'CANCELADO'), 'E16 fc_statusdebitos = CANCELADO');
select ok((situacao((select np from n)) #>> '{dados,situacao}') = 'EXTINTO' and (situacao((select np from n)) #>> '{dados,motivo_extincao}') = 'CANCELADO',
          'E16 situação EXTINTO (CANCELADO)');
select ok((select not ativo and situacao = 'EXTINTO' and cancdebitos = (select k20 from k) from dfp_integracao.vinculo where numpre = (select np from n)),
          'E16 vínculo desativado com o cancdebitos');
-- repetição: idempotente
create temp table c1b as select pg_temp.cancelar('doc_c1', np) as r from n;
select ok((r #>> '{dados,ja_existia}')::boolean and (r #>> '{dados,cancdebitos}')::bigint = (select k20 from k), 'E16 cancelamento repetido devolve o mesmo resultado', r::text) from c1b;
select ok((select count(*) from caixa.cancdebitos where k20_codigo >= (select k20 from k)) = 1, 'E16 sem cancelamento em dobro');
-- depois do cancelamento, a versão 2 (novo valor) pode ser lançada (§3.6, SUBSTITUICAO_VALOR)
create temp table v2 as select implantar(envelope('doc_c1', '{"dados":{"valor":{"definitivo":1500.00}}}', 2)) as r;
select ok(r ->> 'ok' = 'true' and (r #>> '{dados,valor_lancado}')::numeric = 1500.00, 'decisão parcial: v2 lançada com novo numpre após o cancelamento da v1', r::text) from v2;
rollback;

-- ---------------------------------------------------------------- recusas
begin;
create temp table n as select pg_temp.lancar('doc_c2') as np;
select fc_teste_pagar(np) from n \g /dev/null
create temp table c2 as select pg_temp.cancelar('doc_c2', np) as r from n;
select ok(r ->> 'evento' = 'ecidade.cancelamento_rejeitado' and r #>> '{dados,codigo}' = 'CANCELAMENTO_BLOQUEADO_PAGO', 'E16 com pagamento: CANCELAMENTO_BLOQUEADO_PAGO', r::text) from c2;
rollback;
begin;
create temp table n as select pg_temp.lancar('doc_c3') as np;
select fc_teste_inscrever_divida(np) from n \g /dev/null
create temp table c3 as select pg_temp.cancelar('doc_c3', np) as r from n;
select ok(r #>> '{dados,codigo}' = 'REQUER_ATO_PROCURADORIA', 'inscrito em dívida: REQUER_ATO_PROCURADORIA (anular inscrição é do órgão)', r::text) from c3;
rollback;
begin;
create temp table n as select pg_temp.lancar('doc_c4') as np;
select fc_teste_parcelar(np, 2) from n \g /dev/null
create temp table c4 as select pg_temp.cancelar('doc_c4', np) as r from n;
select ok(r #>> '{dados,codigo}' = 'REQUER_ATO_PROCURADORIA', 'parcelado: REQUER_ATO_PROCURADORIA', r::text) from c4;
rollback;

-- ---------------------------------------------------------------- E35 recibo, boleto, PIX
begin;
create temp table n as select pg_temp.lancar('doc_c5a') as a, pg_temp.lancar('doc_c5b') as b, pg_temp.lancar('doc_c5c') as c;
select fc_teste_recibo(a) from n \g /dev/null
select fc_teste_boleto_registrado(b) from n \g /dev/null
select fc_teste_pix(c) from n \g /dev/null
create temp table c5 as
select x.doc, pg_temp.cancelar(x.doc, x.np) as r
  from n, lateral (values ('doc_c5a', n.a), ('doc_c5b', n.b), ('doc_c5c', n.c)) x(doc, np);
select ok((select bool_and(r #>> '{dados,codigo}' = 'CANCELAMENTO_REQUER_BAIXA_BOLETO') from c5),
          'E35 recibo válido, boleto registrado (mesmo vencido) e PIX: CANCELAMENTO_REQUER_BAIXA_BOLETO', (select string_agg(r::text, ' | ') from c5));
select ok((select count(*) from caixa.arrecad where k00_numpre in (select unnest(array[a, b, c]) from n)) = 3, 'E35 nada cancelado');
-- recibo VENCIDO e não registrado não bloqueia
create temp table n2 as select pg_temp.lancar('doc_c5d') as np;
select fc_teste_recibo(np, current_date - 1) from n2 \g /dev/null
create temp table c5d as select pg_temp.cancelar('doc_c5d', np) as r from n2;
select ok(r ->> 'evento' = 'ecidade.debito_cancelado', 'E35 recibo vencido e não registrado: cancela', r::text) from c5d;
rollback;

-- ---------------------------------------------------------------- tipo, vínculo e simulação
begin;
create temp table n as select pg_temp.lancar('doc_c6') as np;
create temp table c6 as select pg_temp.cancelar('doc_c6', np, '{"dados":{"ecidade":{"cancdebitostipo":2}}}') as r from n;
select ok(r #>> '{dados,codigo}' = 'CONFIG_DIVERGENTE', 'E12 cancelamento tipo 2 (Renúncia) é proibido', r::text) from c6;
create temp table c7 as select pg_temp.cancelar('doc_c6', np + 1000000) as r from n;
select ok(r #>> '{dados,codigo}' = 'NAO_ENCONTRADO', 'cancelar numpre que não é do vínculo do documento: NAO_ENCONTRADO', r::text) from c7;
create temp table c8 as select pg_temp.cancelar('doc_c6', np, '{"execucao":{"dry_run":true}}') as r from n;
select ok((r ->> 'simulado')::boolean and exists (select 1 from caixa.arrecad where k00_numpre = (select np from n))
          and not exists (select 1 from caixa.cancdebitosreg where k21_numpre = (select np from n)), 'cancelamento simulado não grava', r::text) from c8;
create temp table c9 as select pg_temp.cancelar('doc_c6', np, '{"dados":{"ecidade":{"id_usuario":1}}}') as r from n;
select ok(r #>> '{dados,codigo}' = 'CONFIG_DIVERGENTE', 'E36 cancelamento com id_usuario divergente: CONFIG_DIVERGENTE', r::text) from c9;
rollback;

-- ---------------------------------------------------------------- E3: a trava do DBA vale para o cancelamento (revisão da 2.14)
begin;
create temp table n as select pg_temp.lancar('doc_c7') as np, pg_temp.lancar('doc_c7b') as npb;
-- o DBA desliga as escritas reais depois do lançamento (homologação, ou suspensão)
select dfp_integracao.fc_configurar('{"lancamento_real_habilitado": false}') \g /dev/null
create temp table d1 as select pg_temp.cancelar('doc_c7', np) as r from n;
select ok(r ->> 'evento' = 'ecidade.cancelamento_rejeitado' and r #>> '{dados,codigo}' = 'LANCAMENTO_REAL_DESABILITADO',
          'E3 cancelamento real com lancamento_real_habilitado=false: LANCAMENTO_REAL_DESABILITADO', r::text) from d1;
select ok(exists (select 1 from caixa.arrecad where k00_numpre = (select np from n))
          and not exists (select 1 from caixa.arrecant where k00_numpre = (select np from n))
          and not exists (select 1 from caixa.cancdebitosreg where k21_numpre = (select np from n))
          and (select ativo and situacao <> 'EXTINTO' from dfp_integracao.vinculo where numpre = (select np from n)),
          'E3 com a trava do DBA nada é cancelado: arrecad intacto, sem cancdebitos, vínculo ativo');
select ok((select count(*) from dfp_integracao.consulta_log where funcao = 'fc_cancelar_documento' and documento_id = 'doc_c7'
              and resultado = 'REJEITADO' and codigo = 'LANCAMENTO_REAL_DESABILITADO') = 1, 'E3 a recusa fica na trilha (consulta_log)');
-- em simulação continua permitido (e não grava); o dry_run do payload e o do envelope contam como o do agente
create temp table d2 as
select x.rotulo, pg_temp.cancelar('doc_c7', n.np, x.extra::jsonb) as r
  from n, (values ('execucao', '{"execucao":{"dry_run":true}}'), ('payload', '{"dados":{"ecidade":{"dry_run":true}}}'), ('envelope', '{"dry_run":true}')) x(rotulo, extra);
select ok((select bool_and((r ->> 'simulado')::boolean and r ->> 'evento' = 'ecidade.debito_cancelado') from d2)
          and exists (select 1 from caixa.arrecad where k00_numpre = (select np from n))
          and not exists (select 1 from caixa.cancdebitosreg where k21_numpre = (select np from n)),
          'E3 cancelamento simulado (dry_run do agente, do payload ou do envelope) segue permitido com a trava e não grava',
          (select string_agg(rotulo || '=' || r::text, ' | ') from d2));
-- dry_run que não é booleano: rejeição padronizada (não erro do banco)
create temp table d3 as
select pg_temp.cancelar('doc_c7', n.np, x.extra::jsonb) as r
  from n, (values ('{"execucao":{"dry_run":"talvez"}}'), ('{"dados":{"ecidade":{"dry_run":"sim"}}}'), ('{"dry_run":1}')) x(extra);
select ok((select bool_and(r ->> 'evento' = 'ecidade.cancelamento_rejeitado' and r #>> '{dados,codigo}' = 'ESQUEMA_INVALIDO') from d3),
          'dry_run não booleano no cancelamento: ESQUEMA_INVALIDO (rejeição padronizada)', (select string_agg(r::text, ' | ') from d3));
-- religado pelo DBA, o cancelamento real sai; e a reentrega depois de desligar de novo devolve o mesmo resultado (idempotência antes da trava)
select dfp_integracao.fc_configurar('{"lancamento_real_habilitado": true}') \g /dev/null
create temp table d4 as select pg_temp.cancelar('doc_c7b', npb) as r from n;
select ok(r ->> 'evento' = 'ecidade.debito_cancelado' and not (r #>> '{dados,ja_existia}')::boolean, 'E3 com a trava religada o cancelamento real sai', r::text) from d4;
select dfp_integracao.fc_configurar('{"lancamento_real_habilitado": false}') \g /dev/null
create temp table d5 as select pg_temp.cancelar('doc_c7b', npb) as r from n;
select ok(r ->> 'evento' = 'ecidade.debito_cancelado' and (r #>> '{dados,ja_existia}')::boolean
          and (r #>> '{dados,cancdebitos}') = (select r #>> '{dados,cancdebitos}' from d4),
          'F6 reentrega do cancelamento já feito, com a trava desligada depois: mesmo resultado (ja_existia)', r::text) from d5;
rollback;
