-- =============================================================================
-- Sessão, codificação e transação (§6.5; CRITICA E14): 100 eventos seguidos na
-- MESMA conexão, sessão "suja", standard_conforming_strings=on no cliente e
-- leitura em transação somente leitura. Este arquivo GRAVA (cópia descartável):
-- cada lançamento é uma transação, como o agente faz.
-- =============================================================================
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
select set_config('search_path', 'dfp_integracao_teste, ' || current_setting('search_path'), false) \g /dev/null

-- 100 eventos na mesma conexão; depois de cada um, a sessão do e-Cidade está limpa
select format($q$select dfp_integracao_teste.ok((dfp_integracao_teste.implantar(dfp_integracao_teste.envelope(%L)) ->> 'ok') = 'true'
                     and coalesce(current_setting('ecidade.db_instit', true), '') = '' and coalesce(current_setting('ecidade.db_id_usuario', true), '') = '',
                     %L)$q$, 'doc_f12_' || g, 'F12 evento ' || g)
  from generate_series(1, 100) g \gexec
select ok((select count(*) from dfp_integracao.vinculo where documento_id like 'doc_f12_%') = 100
          and (select count(distinct numpre) from dfp_integracao.vinculo where documento_id like 'doc_f12_%') = 100,
          'F12/E14 100 eventos seguidos na mesma conexão: 100 débitos distintos, sessão limpa após cada um');
select ok((select count(*) from diversos.diversos where strpos(dv05_obs, '[DFP:doc_f12_') > 0) = 100, 'F12 sem duplicidade');

-- sessão "suja" deixada por outro código na mesma conexão (fc_putsession vale para a sessão)
select fc_startsession(), fc_putsession('DB_instit', '2'), fc_putsession('DB_id_usuario', '1'), fc_putsession('DB_habilita_trigger_endereco', 'false') \g /dev/null
create temp table s1 as select implantar(envelope('doc_f12_sujo', '{"dados":{"sujeito_passivo":{"cpf_cnpj":"99000000726","nome":"Pessoa Sessao Suja","domicilio":{"origem":"CHEFIA"}},"ecidade":{"cgm":{"criar_se_ausente":true}}}}')) as r;
select ok(r ->> 'ok' = 'true' and exists (select 1 from caixa.arreinstit where k00_numpre = (r #>> '{dados,numpre}')::int and k00_instit = 1)
          and exists (select 1 from dfp_integracao.vinculo where documento_id = 'doc_f12_sujo' and instit = 1),
          'E14 sessão herdada com DB_instit=2: o pacote regrava a sessão inteira com os parâmetros do DBA (instituição 1)', r::text) from s1;
select ok(exists (select 1 from patrimonio.cgmendereco where z07_numcgm = (select (r #>> '{dados,numcgm}')::int from s1)),
          'E14 DB_habilita_trigger_endereco religado: CGM criado com endereço estruturado mesmo após sessão que o desligou');

-- cliente com standard_conforming_strings = on (as PLs do e-Cidade quebrariam)
set standard_conforming_strings = on;
create temp table s2 as select implantar(envelope('doc_f12_scs')) as r;
select ok(r ->> 'ok' = 'true', 'E14 cliente com standard_conforming_strings=on: o pacote fixa off por função e lança', r::text) from s2;
select ok((situacao((select (r #>> '{dados,numpre}')::int from s2)) #>> '{dados,situacao}') = 'LANCADO',
          'E14 leitura de situação (fc_statusdebitos usa barra invertida) funciona com o cliente em scs=on');
set standard_conforming_strings = off;

-- leitura em transação somente leitura (a situação não grava nada)
create temp table np as select numpre from dfp_integracao.vinculo where documento_id = 'doc_f12_1';
begin transaction read only;
select ok((situacao((select numpre from np)) #>> '{dados,situacao}') = 'LANCADO', 'leitura de situação em transação READ ONLY');
rollback;
