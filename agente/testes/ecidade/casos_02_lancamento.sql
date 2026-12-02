-- =============================================================================
-- Casos de lançamento DIVERSOS: E01, E02, E04, E05, E10, E12, E13, E15, E16, E25
-- Tudo em transação com ROLLBACK (nada fica no banco).
-- =============================================================================
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
select set_config('search_path', 'dfp_integracao_teste, ' || current_setting('search_path'), false) \g /dev/null

-- ---------------------------------------------------------------- E01
begin;
create temp table e01 as select implantar(envelope('doc_e01')) as r;
select ok(r ->> 'ok' = 'true' and r ->> 'evento' = 'ecidade.debito_lancado', 'E01 lançamento DIVERSOS devolve debito_lancado', r::text) from e01;
create temp table e01n as select (r #>> '{dados,numpre}')::int as np, (r #>> '{dados,coddiver}')::int as cod from e01;
select ok((select count(*) from diversos.diversos d, e01n where d.dv05_numpre = e01n.np and d.dv05_coddiver = e01n.cod
            and strpos(d.dv05_obs, '[DFP:doc_e01]') > 0 and right(d.dv05_obs, length('[DFP:doc_e01]')) = '[DFP:doc_e01]'
            and d.dv05_numtot = 1 and d.dv05_privenc = '2027-01-05' and d.dv05_provenc = '2027-01-05' and d.dv05_diaprox = 5
            and d.dv05_oper = '2026-11-30' and d.dv05_exerc = 2026 and d.dv05_procdiver = 9901 and d.dv05_numcgm = 990002
            and d.dv05_instit = 1 and d.dv05_vlrhis = 2286.32 and d.dv05_valor = 2286.32) = 1,
          'E01 1 diverso com marcador por último, 1 parcela, vencimento, data-base e exercício');
select ok((select count(*) from caixa.arrecad a, e01n where a.k00_numpre = e01n.np) = 1, 'E01 exatamente 1 linha em arrecad');
select ok((select bool_and(a.k00_numpar = 1 and a.k00_numtot = 1 and a.k00_receit = 9901 and a.k00_hist = 9901 and a.k00_tipo = 9901
                           and a.k00_dtvenc = '2027-01-05' and a.k00_dtoper = '2026-11-30' and coalesce(a.k00_tipojm, 0) = 0
                           and a.k00_numcgm = 990002 and a.k00_numdig = fc_digito(a.k00_numpre, 1, 1)
                           and round(a.k00_valor::numeric, 2) = 2286.32)
             from caixa.arrecad a, e01n where a.k00_numpre = e01n.np),
          'E01 arrecad com receita, histórico, tipo, vencimento, tipojm 0, numdig = fc_digito e valor exato');
select ok(exists (select 1 from caixa.arreinstit i, e01n where i.k00_numpre = e01n.np and i.k00_instit = 1), 'E01 arreinstit criado pelo gatilho oficial');
select ok((select array_agg(n.k00_numcgm) from caixa.arrenumcgm n, e01n where n.k00_numpre = e01n.np) = array[990002], 'E01 arrenumcgm = {autuado}');
select ok(exists (select 1 from caixa.arrehist h, e01n where h.k00_numpre = e01n.np and h.k00_hist = 9901 and h.k00_id_usuario = 9901
                  and strpos(h.k00_histtxt, 'AI 000123/2026') > 0 and strpos(h.k00_histtxt, 'NIT-050133/000334/2026') > 0),
          'E01 arrehist com auto, processo SEI e usuário técnico');
select ok(not exists (select 1 from caixa.arreinscr i, e01n where i.k00_numpre = e01n.np)
          and not exists (select 1 from caixa.arrematric m, e01n where m.k00_numpre = e01n.np), 'E01 origem CGM: sem arreinscr nem arrematric');
select ok(exists (select 1 from dfp_integracao.vinculo v, e01n where v.numpre = e01n.np and v.documento_id = 'doc_e01' and v.versao = 1
                  and v.chave_idempotencia = 'niteroi-rj:doc_e01:auto.definitivo:v1' and v.origem = 'CGM' and v.ativo and v.valor = 2286.32),
          'E01 vínculo gravado com a chave de idempotência');
select ok(exists (select 1 from fc_statusdebitos((select np from e01n), null, null, null, false) where rtstatus = 'ABERTO'), 'E01/E14 fc_statusdebitos = ABERTO');
select ok(coalesce(current_setting('ecidade.db_instit', true), '') = '' and coalesce(current_setting('ecidade.db_id_usuario', true), '') = '',
          'E01 sessão do e-Cidade limpa ao final (E14)');
select ok(exists (select 1 from configuracoes.db_acount a, e01n where a.codarq = 372 and a.codcam = 3474 and a.contatu = e01n.np::text and a.id_usuario = 9901),
          'E01 trilha db_acount do diverso como o DAO oficial (E20)');
select ok((select count(*) from dfp_integracao.consulta_log where funcao = 'fc_implantar_documento' and resultado = 'OK' and documento_id = 'doc_e01') = 1,
          'E01 chamada registrada em consulta_log (E2)');

-- ---------------------------------------------------------------- E02 mesma chave
create temp table e02 as select implantar(envelope('doc_e01')) as r;
select ok((select (r #>> '{dados,ja_existia}')::boolean and (r #>> '{dados,numpre}')::int = (select np from e01n) from e02),
          'E02 mesma chave devolve o mesmo numpre com ja_existia=true');
select ok((select count(*) from diversos.diversos where strpos(dv05_obs, '[DFP:doc_e01]') > 0) = 1, 'E02 continua 1 diverso');
-- outro evento_uuid com a mesma chave (reentrega do agente sem diário): mesmo resultado
create temp table e02b as select implantar(envelope('doc_e01', '{"evento_uuid":"11111111-1111-4111-8111-111111111111"}')) as r;
select ok((select (r #>> '{dados,ja_existia}')::boolean from e02b), 'E02 reentrega com outro evento_uuid é idempotente pela chave');
-- F6: reentrega dias depois e com o lançamento real já desligado pelo DBA: devolve o gravado
set local dfp_integracao.agora_teste = '2026-12-09 10:00:00-03';
select dfp_integracao.fc_configurar('{"lancamento_real_habilitado": false}') \g /dev/null
create temp table e02c as select implantar(envelope('doc_e01')) as r;
select ok((select (r #>> '{dados,ja_existia}')::boolean and (r #>> '{dados,numpre}')::int = (select np from e01n) from e02c),
          'F6 reentrega 8 dias depois (agente caiu entre o commit e o retorno): mesmo numpre, ja_existia=true, sem revalidar datas');
-- a chave de OUTRO documento nunca devolve o vínculo alheio
create temp table e02d as select implantar(envelope('doc_outro', '{"chave_idempotencia":"niteroi-rj:doc_e01:auto.definitivo:v1"}')) as r;
select ok((select r #>> '{dados,codigo}' = 'ESQUEMA_INVALIDO' from e02d), 'E02 chave de outro documento: recusada (não vaza o vínculo alheio)');
rollback;

-- ---------------------------------------------------------------- E12 valores
begin;
create temp table e12 as
select v, implantar(envelope('doc_e12_' || replace(v::text, '.', '_'),
                    jsonb_build_object('dados', jsonb_build_object('valor', jsonb_build_object('definitivo', v), 'auto',
                                       jsonb_build_object('documento_id', 'doc_e12_' || replace(v::text, '.', '_'))))) ) as r
  from unnest(array[0.01, 12345.67, 9999999.99]::numeric[]) v;
select ok((select bool_and(r ->> 'ok' = 'true') from e12), 'E12 três valores lançados', (select string_agg(r::text, ' | ') from e12));
select ok((select bool_and((select round(sum(a.k00_valor)::numeric, 2) from caixa.arrecad a where a.k00_numpre = (r #>> '{dados,numpre}')::int) = v) from e12),
          'E12 round(k00_valor,2) exato para 0,01 / 12.345,67 / 9.999.999,99 (float8)');
rollback;

-- ---------------------------------------------------------------- E10 colunas da versão
begin;
create temp table e10 as select implantar(envelope('doc_e10')) as r;
select ok(r ->> 'ok' = 'true', 'E10 lançamento na variante ' || case when to_regclass('caixa.vinculoreceitaprocedencia') is null then '2022' else '2024' end) from e10;
select ok(case when exists (select 1 from information_schema.columns where table_schema = 'diversos' and table_name = 'diversos' and column_name = 'dv05_login')
               then (select (to_jsonb(d) ->> 'dv05_login')::int = 9901 and (to_jsonb(d) ->> 'dv05_depto')::int = 9901
                       from diversos.diversos d where d.dv05_numpre = (select (r #>> '{dados,numpre}')::int from e10))
               else true end,
          'E10 dv05_login/dv05_depto preenchidos quando a coluna existe (2024) e ausentes sem erro (2022)');
rollback;

-- ---------------------------------------------------------------- E25 CGM unificado
begin;
create temp table e25 as select implantar(envelope('doc_e25', '{"dados":{"sujeito_passivo":{"ecidade_numcgm_conhecido":990099}}}')) as r;
select ok((r #>> '{dados,numcgm}')::int = 990002 and r #> '{dados,avisos}' @> '[{"codigo":"CGM_UNIFICADO"}]', 'E25 CGM unificado: lança no numcgm correto (fc_cgmcorreto) com aviso', r::text) from e25;
create temp table e25b as select implantar(envelope('doc_e25b', '{"dados":{"sujeito_passivo":{"ecidade_numcgm_conhecido":990001}}}')) as r;
select ok(r #>> '{dados,codigo}' = 'CGM_DIVERGENTE', 'E25 CGM conhecido de outro documento é recusado (CGM_DIVERGENTE)', r::text) from e25b;
rollback;

-- ---------------------------------------------------------------- E13 CGM
begin;
-- ausente + domicílio confirmado + criar_se_ausente: cria
create temp table e13a as select implantar(envelope('doc_e13a', '{"dados":{"sujeito_passivo":{"natureza":"PJ","nome":"Empresa Nova Ficticia de Comercio e Servicos de Manutencao Limitada","cpf_cnpj":"99.000.003/0001-92","domicilio":{"logradouro":"Rua Nova Ficticia","numero":"120A","origem":"BRASILAPI"},"telefone":"21999999999","email":"nao@exemplo.invalid"},"ecidade":{"cgm":{"criar_se_ausente":true}}}}')) as r;
select ok(r ->> 'ok' = 'true' and (r #>> '{dados,cgm_criado}')::boolean, 'E13 CGM ausente é criado (domicílio confirmado, criação permitida)', r::text) from e13a;
select ok((select z01_cgccpf = '99000003000192' and length(z01_nome) <= 40 and z01_nome like '%LTDA%' and z01_nomecomple like 'EMPRESA NOVA%'
                  and z01_ender = 'RUA NOVA FICTICIA' and z01_numero = 120 and z01_munic = 'NITERÓI' and z01_uf = 'RJ'
                  and coalesce(z01_email, '') = '' and coalesce(z01_telef, '') = '' and coalesce(z01_telcel, '') = ''
             from protocolo.cgm where z01_numcgm = (select (r #>> '{dados,numcgm}')::int from e13a)),
          'E13 CGM criado: nome abreviado (LTDA) <= 40, completo em z01_nomecomple, município pelo IBGE, SEM telefone/e-mail (L-08)');
select ok(exists (select 1 from protocolo.db_cgmcgc where z01_cgc = '99000003000192')
          and exists (select 1 from protocolo.cgmjuridico where z08_numcgm = (select (r #>> '{dados,numcgm}')::int from e13a))
          and exists (select 1 from protocolo.cgmtipoempresa where z03_numcgm = (select (r #>> '{dados,numcgm}')::int from e13a) and z03_tipoempresa = 36),
          'E13 CGM jurídico completo (db_cgmcgc, cgmjuridico, tipo de empresa 36)');
-- ambíguo
create temp table e13b as select implantar(envelope('doc_e13b', '{"dados":{"sujeito_passivo":{"cpf_cnpj":"99000000211"}}}')) as r;
select ok(r #>> '{dados,codigo}' = 'CGM_AMBIGUO' and jsonb_array_length(r #> '{dados,detalhe,candidatos}') = 2, 'E13 CPF com 2 CGMs: CGM_AMBIGUO com candidatos', r::text) from e13b;
select ok(not exists (select 1 from diversos.diversos where strpos(dv05_obs, '[DFP:doc_e13b]') > 0), 'E13 ambíguo não grava nada');
-- desempate automático (configurado no conector)
create temp table e13b2 as select implantar(envelope('doc_e13b2', '{"dados":{"sujeito_passivo":{"cpf_cnpj":"99000000211"},"ecidade":{"cgm":{"desempate":"AUTOMATICO"}}}}')) as r;
select ok(r ->> 'ok' = 'true' and r #> '{dados,avisos}' @> '[{"codigo":"CGM_DESEMPATE_AUTOMATICO"}]', 'E13 desempate AUTOMATICO escolhe pela ordem testada com aviso', r::text) from e13b2;
-- CNPJ alfanumérico
create temp table e13c as select implantar(envelope('doc_e13c', '{"dados":{"sujeito_passivo":{"natureza":"PJ","cpf_cnpj":"12ABC34501DE35"}}}')) as r;
select ok(r #>> '{dados,codigo}' = 'CNPJ_ALFANUMERICO_SEM_SUPORTE_ECIDADE', 'E13 CNPJ alfanumérico recusado', r::text) from e13c;
-- município IBGE inexistente
create temp table e13d as select implantar(envelope('doc_e13d', '{"dados":{"sujeito_passivo":{"cpf_cnpj":"99000000483","domicilio":{"municipio_ibge":"9999999"}},"ecidade":{"cgm":{"criar_se_ausente":true}}}}')) as r;
select ok(r #>> '{dados,codigo}' = 'MUNICIPIO_IBGE_NAO_ENCONTRADO', 'E13 município IBGE inexistente', r::text) from e13d;
-- criar_se_ausente = false (padrão, J3)
create temp table e13e as select implantar(envelope('doc_e13e', '{"dados":{"sujeito_passivo":{"cpf_cnpj":"99000000483"}}}')) as r;
select ok(r #>> '{dados,codigo}' = 'CGM_NAO_ENCONTRADO', 'E13/J3 criar_se_ausente=false: não cria CGM', r::text) from e13e;
-- domicílio do local da infração (ATO) nunca cria CGM (J3)
create temp table e13f as select implantar(envelope('doc_e13f', '{"dados":{"sujeito_passivo":{"cpf_cnpj":"99000000483","domicilio":{"origem":"ATO"}},"ecidade":{"cgm":{"criar_se_ausente":true}}}}')) as r;
select ok(r #>> '{dados,codigo}' = 'DOMICILIO_NAO_CONFIRMADO', 'E13/J3 domicílio de origem ATO: DOMICILIO_NAO_CONFIRMADO', r::text) from e13f;
select ok(not exists (select 1 from protocolo.cgm where z01_cgccpf = '99000000483'), 'E13/J3 nenhum CGM criado para o CPF sem domicílio confirmado');
-- o DBA pode proibir a criação mesmo que o DFP peça
select dfp_integracao.fc_configurar('{"cgm_criar_permitido": false}') \g /dev/null
create temp table e13g as select implantar(envelope('doc_e13g', '{"dados":{"sujeito_passivo":{"cpf_cnpj":"99000000483"},"ecidade":{"cgm":{"criar_se_ausente":true}}}}')) as r;
select ok(r #>> '{dados,codigo}' = 'CGM_NAO_ENCONTRADO', 'E13/E2 cgm_criar_permitido=false no banco prevalece sobre o pedido do DFP', r::text) from e13g;
-- endereço de CGM existente nunca é alterado
select ok((select z01_ender from protocolo.cgm where z01_numcgm = 990002) = 'RUA DAS PALMEIRAS FICTICIAS', 'E13/J3 endereço do CGM existente não foi alterado');
-- documento inválido
create temp table e13h as select implantar(envelope('doc_e13h', '{"dados":{"sujeito_passivo":{"cpf_cnpj":"11111111111"}}}')) as r;
select ok(r #>> '{dados,codigo}' = 'DOCUMENTO_INVALIDO', 'E13 CPF inválido (repetido)', r::text) from e13h;
rollback;

-- ---------------------------------------------------------------- E04/E05 origem inscrição
begin;
create temp table e04 as select implantar(envelope('doc_e04', '{"dados":{"sujeito_passivo":{"natureza":"PJ","nome":"Comercio de Teste DFP Ltda","cpf_cnpj":"99000001000101","inscricao_municipal":"99001"},"ecidade":{"origem_preferida":"INSCRICAO_SE_TITULAR"}}}')) as r;
select ok(r #>> '{dados,origem}' = 'INSCRICAO' and (r #>> '{dados,inscr}')::int = 99001, 'E04 autuado titular da inscrição: origem INSCRICAO', r::text) from e04;
select ok(exists (select 1 from caixa.arreinscr where k00_numpre = (select (r #>> '{dados,numpre}')::int from e04) and k00_inscr = 99001 and k00_perc = 100),
          'E04 arreinscr 100% gravado antes do fc_geraarrecad');
select ok((select array_agg(k00_numcgm) from caixa.arrenumcgm where k00_numpre = (select (r #>> '{dados,numpre}')::int from e04)) = array[990001],
          'E04 arrenumcgm = titular');
-- inscrição de OUTRO titular: rebaixa para CGM
create temp table e05 as select implantar(envelope('doc_e05', '{"dados":{"sujeito_passivo":{"natureza":"PJ","nome":"Comercio de Teste DFP Ltda","cpf_cnpj":"99000001000101","inscricao_municipal":"99002"},"ecidade":{"origem_preferida":"INSCRICAO_SE_TITULAR"}}}')) as r;
select ok(r #>> '{dados,origem}' = 'CGM' and r #> '{dados,avisos}' @> '[{"codigo":"ORIGEM_REBAIXADA_PARA_CGM"}]', 'E05 inscrição de outro titular: rebaixa para CGM com aviso', r::text) from e05;
select ok(not exists (select 1 from caixa.arreinscr where k00_numpre = (select (r #>> '{dados,numpre}')::int from e05)), 'E05 sem arreinscr');
-- origem não autorizada pelo DBA (padrão é só CGM, E4)
select dfp_integracao.fc_configurar('{"origens_permitidas": ["CGM"]}') \g /dev/null
create temp table e05b as select implantar(envelope('doc_e05b', '{"dados":{"sujeito_passivo":{"natureza":"PJ","nome":"Comercio de Teste DFP Ltda","cpf_cnpj":"99000001000101","inscricao_municipal":"99001"},"ecidade":{"origem_preferida":"INSCRICAO_SE_TITULAR"}}}')) as r;
select ok(r #>> '{dados,origem}' = 'CGM' and r #> '{dados,avisos}' @> '[{"codigo":"ORIGEM_NAO_AUTORIZADA_NO_ECIDADE"}]', 'E04 origem INSCRICAO sem autorização do DBA vira CGM', r::text) from e05b;
rollback;

-- ---------------------------------------------------------------- E16 texto de origem na CDA
begin;
create temp table e16 as select implantar(envelope('doc_e16', jsonb_build_object('dados', jsonb_build_object('ecidade', jsonb_build_object('texto_obs',
         'AI nº 000123/2026 · Proc. SEI NIT-050133/000334/2026 · Lei ficticia nº 1/2000 art. 1 ' || repeat('texto longo de fundamentacao ', 20) || ' [DFP:outro_doc]'))))) as r;
select ok((select length(dv05_obs) <= 150 and right(dv05_obs, length('[DFP:doc_e16]')) = '[DFP:doc_e16]' and strpos(dv05_obs, 'outro_doc') = 0
                  and dv05_obs like 'AI nº 000123/2026 · Proc. SEI NIT-050133/000334/2026%'
             from diversos.diversos where dv05_numpre = (select (r #>> '{dados,numpre}')::int from e16)),
          'E16 dv05_obs <= 150 caracteres, AI e processo primeiro, marcador do documento por último (marcador forjado removido)');
rollback;

-- ---------------------------------------------------------------- E15 fuso e data local (22h30)
begin;
set local timezone = 'UTC';                                   -- servidor em UTC
set local dfp_integracao.agora_teste = '2026-12-01 22:30:00-03';   -- 01:30 UTC do dia 2
create temp table e15 as select implantar(envelope('doc_e15', '{"dados":{"cobranca":{"data_lancamento":"2026-12-01"}}}')) as r;
select ok(r ->> 'ok' = 'true', 'E15 às 22h30 locais (servidor em UTC) aceita data_lancamento do dia local', r::text) from e15;
select ok((select dv05_dtinsc = '2026-12-01' from diversos.diversos where dv05_numpre = (select (r #>> '{dados,numpre}')::int from e15)),
          'E15 dv05_dtinsc = data local (não a data UTC)');
select ok((select k00_hora = '22:30' and k00_dtoper = '2026-12-01' from caixa.arrehist where k00_numpre = (select (r #>> '{dados,numpre}')::int from e15)),
          'E15 arrehist com hora e data locais');
create temp table e15b as select implantar(envelope('doc_e15b', '{"dados":{"cobranca":{"data_lancamento":"2026-12-04"}}}')) as r;
select ok(r #>> '{dados,codigo}' = 'DATA_LANCAMENTO_DIVERGENTE', 'E15 data_lancamento no futuro (relógio/fuso errado) é recusada', r::text) from e15b;
create temp table e15c as select implantar(envelope('doc_e15c', '{"dados":{"cobranca":{"data_lancamento":"2026-11-20"}}}')) as r;
select ok(r ->> 'ok' = 'true' and r #> '{dados,avisos}' @> '[{"codigo":"DATA_LANCAMENTO_AJUSTADA"}]'
          and (select dv05_dtinsc = '2026-12-01' from diversos.diversos where dv05_numpre = (r #>> '{dados,numpre}')::int),
          'E15/F5 entrega atrasada (agente parado): lança com a data local de hoje e avisa', r::text) from e15c;
select ok(current_setting('timezone') = 'UTC', 'E15 o fuso da sessão do agente volta ao original depois da chamada');
rollback;
