-- =============================================================================
-- Esquema de TESTE dfp_integracao_teste - NUNCA instalar em produção.
-- Arquivo: agente/testes/ecidade/simulacoes.sql
--
-- (1) Auxiliares da bateria: ok(), agente() (executa como o papel dfp_agente),
--     envelope() (monta um auto.definitivo válido), mesclar() (JSON profundo).
-- (2) Simulações dos atos da Fazenda/Procuradoria (SINTESE §8.1), reproduzindo
--     as tabelas que as rotinas oficiais gravam e, quando possível, chamando a
--     PL real do e-Cidade (fc_geraarrecad para dívida e cobrança administrativa).
-- Rodar como superusuário na cópia descartável.
-- =============================================================================
\set ON_ERROR_STOP 1
drop schema if exists dfp_integracao_teste cascade;
create schema dfp_integracao_teste;
set search_path to dfp_integracao_teste, public, caixa, diversos, divida, juridico, arrecadacao, protocolo, configuracoes, issqn, cadastro, fiscal;

-- ---------------------------------------------------------------- asserções
create function dfp_integracao_teste.ok(p_cond boolean, p_nome text, p_detalhe text default null)
returns text language plpgsql as $f$
begin
  if p_cond is distinct from true then
    raise exception 'FALHA - % %', p_nome, coalesce('(' || p_detalhe || ')', '');
  end if;
  return 'ok - ' || p_nome;
end $f$;

-- executa um SELECT que devolve jsonb com o papel do agente (dfp_agente)
create function dfp_integracao_teste.agente(p_sql text)
returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform set_config('role', 'dfp_agente', true);
  begin
    execute p_sql into r;
  exception when others then
    perform set_config('role', 'none', true);
    raise;
  end;
  perform set_config('role', 'none', true);
  return r;
end $f$;

-- mescla JSON profundamente (b sobrescreve a; null apaga a chave)
create function dfp_integracao_teste.mesclar(a jsonb, b jsonb)
returns jsonb language sql immutable as $f$
  select case
    when jsonb_typeof(a) = 'object' and jsonb_typeof(b) = 'object' then
      (select coalesce(jsonb_object_agg(k,
                case when b ? k and jsonb_typeof(b -> k) = 'object' and jsonb_typeof(a -> k) = 'object'
                     then dfp_integracao_teste.mesclar(a -> k, b -> k)
                     when b ? k then b -> k else a -> k end), '{}'::jsonb)
         from (select jsonb_object_keys(a) k union select jsonb_object_keys(b)) ks)
    else b end
$f$;

-- envelope auto.definitivo válido (dados fictícios) + sobreposições
create function dfp_integracao_teste.envelope(p_doc text, p_extra jsonb default '{}'::jsonb, p_versao integer default 1)
returns jsonb language sql volatile as $f$
  select jsonb_strip_nulls(dfp_integracao_teste.mesclar(jsonb_build_object(
    'versao', 2, 'evento_uuid', gen_random_uuid(), 'evento', 'auto.definitivo', 'tenant_id', 'niteroi-rj',
    'conector_id', 'con_teste', 'entidade', jsonb_build_object('tipo', 'documento', 'id', p_doc), 'sequencia_entidade', 1,
    'chave_idempotencia', 'niteroi-rj:' || p_doc || ':auto.definitivo:v' || p_versao,
    'dados', jsonb_build_object(
      'schema', 'dfp.auto.definitivo/2', 'versao_constituicao', p_versao,
      'auto', jsonb_build_object('documento_id', p_doc, 'numero', 'AI 000123/2026', 'ano', 2026, 'seq_num', 123,
                                 'data_fato', '2026-11-03', 'emitido_em', '2026-11-03T10:12:00-03:00'),
      'sujeito_passivo', jsonb_build_object('natureza', 'PF', 'nome', 'Joana Ficticia da Silva', 'cpf_cnpj', '990.000.001-30',
                                 'inscricao_municipal', null, 'matricula_imovel', null,
                                 'domicilio', jsonb_build_object('logradouro', 'Rua das Palmeiras Ficticias', 'numero', '10',
                                                                 'complemento', '', 'bairro', 'Icarai', 'municipio_ibge', '3303302',
                                                                 'uf', 'RJ', 'cep', '24230000', 'origem', 'CADASTRO_MOBILIARIO')),
      'fundamento', jsonb_build_object('lei', 'Lei ficticia 1/2000', 'dispositivo_infringido', 'art. 1', 'chave_infracao', '*'),
      'valor', jsonb_build_object('originario', 2286.32, 'definitivo', 2286.32, 'moeda', 'BRL'),
      'processo', jsonb_build_object('processo_sei', 'NIT-050133/000334/2026', 'data_constituicao_definitiva', '2026-11-30',
                                     'fundamento_constituicao', 'REVELIA'),
      'cobranca', jsonb_build_object('vencimento_pagamento', '2027-01-05', 'data_base_valor', '2026-11-30', 'exercicio', 2026,
                                     'data_lancamento', to_char((now() at time zone 'America/Sao_Paulo')::date, 'YYYY-MM-DD')),
      'ecidade', jsonb_build_object('instit', 1, 'id_usuario', 9901, 'coddepto', 9901, 'login', 'dfp.integracao',
                                    'modo_lancamento', 'DIVERSOS', 'procdiver', 9901, 'receita_esperada', 9901,
                                    'tipo_debito_esperado', 9901, 'historico_esperado', 9901, 'origem_preferida', 'CGM',
                                    'cgm', jsonb_build_object('criar_se_ausente', false, 'desempate', 'MANUAL'),
                                    'dry_run', false))), p_extra))
$f$;

-- envelope de cancelamento
create function dfp_integracao_teste.envelope_cancelamento(p_doc text, p_numpre integer, p_extra jsonb default '{}'::jsonb, p_versao integer default 1)
returns jsonb language sql volatile as $f$
  select dfp_integracao_teste.mesclar(jsonb_build_object(
    'versao', 2, 'evento_uuid', gen_random_uuid(), 'evento', 'auto.cancelamento_solicitado', 'tenant_id', 'niteroi-rj',
    'entidade', jsonb_build_object('tipo', 'documento', 'id', p_doc), 'sequencia_entidade', 2,
    'chave_idempotencia', 'niteroi-rj:' || p_doc || ':auto.cancelamento_solicitado:v' || p_versao,
    'dados', jsonb_build_object('schema', 'dfp.auto.cancelamento/2', 'versao_constituicao', p_versao,
      'motivo', 'RECURSO_PROCEDENTE', 'fundamento_texto', 'Decisão de 2ª instância nº 12/2027 (documento SEI 0001234), de 10/01/2027',
      'processo_sei', 'NIT-050133/000334/2026', 'documento_sei_decisao', '0001234',
      'vinculo', jsonb_build_object('numpre', p_numpre, 'coddiver', null, 'codauto', null),
      'ecidade', jsonb_build_object('instit', 1, 'id_usuario', 9901, 'coddepto', 9901, 'cancdebitostipo', 1))), p_extra)
$f$;

create function dfp_integracao_teste.implantar(p jsonb)
returns jsonb language sql as $f$
  select dfp_integracao_teste.agente(format('select dfp_integracao.fc_implantar_documento(%L::jsonb)', p::text))
$f$;

create function dfp_integracao_teste.situacao(p_numpre integer)
returns jsonb language sql as $f$
  select dfp_integracao_teste.agente(format('select dfp_integracao.fc_situacao_debito(%s, null, null)', p_numpre))
$f$;

-- sessão do e-Cidade para as simulações (usuário 1, instituição 1)
create function dfp_integracao_teste.sessao()
returns void language plpgsql as $f$
begin
  perform fc_startsession();
  perform fc_putsession('DB_instit', '1');
  perform fc_putsession('DB_id_usuario', '1');
  perform fc_putsession('DB_coddepto', '1');
  perform fc_putsession('DB_anousu', to_char(current_date, 'YYYY'));
  perform fc_putsession('DB_datausu', to_char(current_date, 'YYYY-MM-DD'));
  perform fc_putsession('DB_login', 'dbseller');
end $f$;

-- ---------------------------------------------------------------- atos da Fazenda
-- Baixa bancária (M21963): arrepaga (principal e, se houver, juros com hist 991),
-- arrecant e remoção do arrecad.
create function dfp_integracao_teste.fc_teste_pagar(p_numpre integer, p_data date default current_date, p_juros numeric default 0)
returns void language plpgsql as $f$
declare r record;
begin
  perform dfp_integracao_teste.sessao();
  for r in select * from caixa.arrecad where k00_numpre = p_numpre loop
    insert into caixa.arrepaga (k00_numcgm, k00_dtoper, k00_receit, k00_hist, k00_valor, k00_dtvenc, k00_numpre, k00_numpar,
                                k00_numtot, k00_numdig, k00_conta, k00_dtpaga)
    values (r.k00_numcgm, r.k00_dtoper, r.k00_receit, r.k00_hist, r.k00_valor, r.k00_dtvenc, r.k00_numpre, r.k00_numpar,
            r.k00_numtot, r.k00_numdig, 1, p_data);
    if p_juros > 0 then
      insert into caixa.arrepaga (k00_numcgm, k00_dtoper, k00_receit, k00_hist, k00_valor, k00_dtvenc, k00_numpre, k00_numpar,
                                  k00_numtot, k00_numdig, k00_conta, k00_dtpaga)
      values (r.k00_numcgm, r.k00_dtoper, (select k02_recjur from caixa.tabrec where k02_codigo = r.k00_receit), 991, p_juros,
              r.k00_dtvenc, r.k00_numpre, r.k00_numpar, r.k00_numtot, r.k00_numdig, 1, p_data);
    end if;
  end loop;
  insert into caixa.arrecant select * from caixa.arrecad where k00_numpre = p_numpre;
  delete from caixa.arrecad where k00_numpre = p_numpre;
end $f$;

-- Pagamento parcial (uma parcela de um parcelamento, por exemplo)
create function dfp_integracao_teste.fc_teste_pagar_parcela(p_numpre integer, p_numpar integer, p_data date default current_date)
returns void language plpgsql as $f$
begin
  perform dfp_integracao_teste.sessao();
  insert into caixa.arrepaga (k00_numcgm, k00_dtoper, k00_receit, k00_hist, k00_valor, k00_dtvenc, k00_numpre, k00_numpar,
                              k00_numtot, k00_numdig, k00_conta, k00_dtpaga)
  select k00_numcgm, k00_dtoper, k00_receit, k00_hist, k00_valor, k00_dtvenc, k00_numpre, k00_numpar, k00_numtot, k00_numdig, 1, p_data
    from caixa.arrecad where k00_numpre = p_numpre and k00_numpar = p_numpar;
  insert into caixa.arrecant select * from caixa.arrecad where k00_numpre = p_numpre and k00_numpar = p_numpar;
  delete from caixa.arrecad where k00_numpre = p_numpre and k00_numpar = p_numpar;
end $f$;

-- Inscrição em dívida (div4_importadivida044.php:236,405-417,441-445,473): divida
-- com numpre novo, divold, origem em arreold, arrecad novo pela PL oficial
-- fc_geraarrecad (ramo de dívida, k03_tipo 5). A procedência vem do vínculo
-- receita->procedência (2024) ou é a escolhida pelo operador (p_proced).
create function dfp_integracao_teste.fc_teste_inscrever_divida(p_numpre integer, p_data date default current_date,
                                                               p_livro integer default 7, p_folha integer default 70,
                                                               p_proced integer default null)
returns integer language plpgsql as $f$
declare
  r record;
  v_cod integer;
  v_np integer;
  v_proced integer;
  v_ret text;
  v_obs text;
begin
  perform dfp_integracao_teste.sessao();
  select * into r from caixa.arrecad where k00_numpre = p_numpre order by k00_numpar limit 1;
  if not found then raise exception 'fc_teste_inscrever_divida: numpre % sem arrecad', p_numpre; end if;
  v_proced := p_proced;
  if v_proced is null and to_regclass('caixa.vinculoreceitaprocedencia') is not null then
    execute 'select k202_proced from caixa.vinculoreceitaprocedencia where k202_receita = $1 and k202_proced is not null' into v_proced using r.k00_receit;
  end if;
  v_proced := coalesce(v_proced, 9901);
  select ' - ' || coalesce(dv05_obs, '') || ' - ' into v_obs from diversos.diversos where dv05_numpre = p_numpre;
  v_cod := nextval('divida.divida_v01_coddiv_seq');
  v_np := nextval('caixa.numpref_k03_numpre_seq');
  insert into divida.divida (v01_coddiv, v01_numcgm, v01_dtinsc, v01_exerc, v01_numpre, v01_numpar, v01_numtot, v01_vlrhis,
                             v01_proced, v01_livro, v01_folha, v01_dtvenc, v01_dtoper, v01_valor, v01_obs, v01_numdig,
                             v01_instit, v01_dtinclusao)
  values (v_cod, r.k00_numcgm, p_data, extract(year from r.k00_dtoper)::int, v_np, 1, 1, r.k00_valor, v_proced, p_livro, p_folha,
          r.k00_dtvenc, r.k00_dtoper, r.k00_valor, v_obs, 0, 1, p_data);
  insert into divida.divold (k10_sequencial, k10_coddiv, k10_numpre, k10_numpar, k10_receita)
  select nextval('divida.divold_k10_sequencial_seq'), v_cod, k00_numpre, k00_numpar, k00_receit from caixa.arrecad where k00_numpre = p_numpre;
  insert into caixa.arreold select * from caixa.arrecad where k00_numpre = p_numpre;
  delete from caixa.arrecad where k00_numpre = p_numpre;
  v_ret := fc_geraarrecad(9905, v_np, true, 1);
  if left(v_ret, 1) <> '9' then raise exception 'fc_teste_inscrever_divida: fc_geraarrecad devolveu %', v_ret; end if;
  return v_cod;
end $f$;

-- A mesma inscrição, mas montando o INSERT como o PHP oficial faz
-- (ImportacaoDividaAtiva.php:1483,1569: str_replace("'", "\'", " - {obs} - ")
-- interpolado em '...'), com standard_conforming_strings = off. Serve para
-- provar que o texto saneado pelo pacote não quebra a rotina oficial (E7/E30).
create function dfp_integracao_teste.fc_teste_inscrever_divida_php(p_numpre integer, p_obs_bruto text default null)
returns integer language plpgsql set standard_conforming_strings = off as $f$
declare
  r record;
  v_cod integer;
  v_obs text;
  v_sql text;
begin
  perform dfp_integracao_teste.sessao();
  select * into r from caixa.arrecad where k00_numpre = p_numpre order by k00_numpar limit 1;
  select ' - ' || coalesce(p_obs_bruto, dv05_obs, '') || ' - LOTE' into v_obs from diversos.diversos where dv05_numpre = p_numpre;
  v_obs := replace(v_obs, '''', chr(92) || '''');       -- str_replace("'", "\'", ...)
  v_cod := nextval('divida.divida_v01_coddiv_seq');
  v_sql := 'insert into divida.divida (v01_coddiv, v01_numcgm, v01_dtinsc, v01_exerc, v01_numpre, v01_numpar, v01_numtot, v01_vlrhis, '
        || 'v01_proced, v01_dtvenc, v01_dtoper, v01_valor, v01_obs, v01_numdig, v01_instit) values ('
        || v_cod || ', ' || r.k00_numcgm || ', current_date, 2026, ' || nextval('caixa.numpref_k03_numpre_seq') || ', 1, 1, '
        || r.k00_valor || ', 9901, ''' || r.k00_dtvenc || ''', ''' || r.k00_dtoper || ''', ' || r.k00_valor
        || ', ''' || v_obs || ''', 0, 1)';
  execute v_sql;
  return v_cod;
end $f$;

-- CDA (certid + certdiv)
create function dfp_integracao_teste.fc_teste_emitir_cda(p_coddiv integer, p_data date default current_date)
returns integer language plpgsql as $f$
declare v integer;
begin
  perform dfp_integracao_teste.sessao();
  select coalesce(max(v13_certid), 0) + 1 into v from divida.certid;
  insert into divida.certid (v13_certid, v13_dtemis, v13_login, v13_instit) values (v, p_data, 1, 1);
  insert into divida.certdiv (v14_certid, v14_coddiv, v14_vlrhis, v14_vlrcor, v14_vlrjur, v14_vlrmul)
  select v, v01_coddiv, v01_vlrhis, v01_vlrhis, 0, 0 from divida.divida where v01_coddiv = p_coddiv;
  return v;
end $f$;

-- Ajuizamento: inicial, inicialnumpre/inicialcert, processoforo, processoforoinicial
create function dfp_integracao_teste.fc_teste_ajuizar(p_coddiv integer, p_codforo text, p_data date default current_date)
returns integer language plpgsql as $f$
declare v_ini integer; v_pf integer; v_np integer;
begin
  perform dfp_integracao_teste.sessao();
  select v01_numpre into v_np from divida.divida where v01_coddiv = p_coddiv;
  v_ini := nextval('juridico.inicial_v50_inicial_seq');
  insert into juridico.inicial (v50_inicial, v50_advog, v50_data, v50_id_login, v50_codlocal, v50_instit, v50_situacao)
  values (v_ini, (select min(v57_numcgm) from juridico.advog), p_data, 1, (select min(v54_codlocal) from juridico.localiza), 1, 1);
  insert into juridico.inicialnumpre (v59_inicial, v59_numpre) values (v_ini, v_np);
  insert into juridico.inicialcert (v51_inicial, v51_certidao) select v_ini, v14_certid from divida.certdiv where v14_coddiv = p_coddiv;
  v_pf := nextval('juridico.processoforo_v70_sequencial_seq');
  insert into juridico.processoforo (v70_sequencial, v70_codforo, v70_processoforomov, v70_id_usuario, v70_vara, v70_data, v70_anulado, v70_instit)
  values (v_pf, p_codforo, null, 1, (select min(v53_codvara) from juridico.vara), p_data, false, 1);
  insert into juridico.processoforoinicial (v71_sequencial, v71_id_usuario, v71_inicial, v71_processoforo, v71_data, v71_anulado)
  values (nextval('juridico.processoforoinicial_v71_sequencial_seq'), 1, v_ini, v_pf, p_data, false);
  return v_ini;
end $f$;

-- Termo de parcelamento genérico: move o débito de p_numpres para arreold e
-- cria o arrecad do termo (tipo 9903, k03_tipo 16).
create function dfp_integracao_teste.fc_teste_termo(p_numpres integer[], p_parcelas integer, p_numcgm integer)
returns integer language plpgsql as $f$
declare
  v_parcel integer;
  v_np integer;
  v_total numeric;
  i integer;
begin
  perform dfp_integracao_teste.sessao();
  select coalesce(sum(k00_valor), 0) into v_total from caixa.arrecad where k00_numpre = any (p_numpres);
  v_parcel := nextval('divida.termo_v07_parcel_seq');
  v_np := nextval('caixa.numpref_k03_numpre_seq');
  insert into divida.termo (v07_parcel, v07_dtlanc, v07_valor, v07_numpre, v07_totpar, v07_vlrpar, v07_dtvenc, v07_vlrent, v07_datpri,
                            v07_login, v07_numcgm, v07_desconto, v07_situacao, v07_instit, v07_vlrhis)
  values (v_parcel, current_date, v_total, v_np, p_parcelas, round(v_total / p_parcelas, 2), current_date + 30, 0, current_date + 30,
          1, p_numcgm, (select min(k40_codigo) from caixa.cadtipoparc), 1, 1, v_total);
  insert into caixa.arreold select * from caixa.arrecad where k00_numpre = any (p_numpres);
  delete from caixa.arrecad where k00_numpre = any (p_numpres);
  for i in 1..p_parcelas loop
    insert into caixa.arrecad (k00_numpre, k00_numpar, k00_numcgm, k00_dtoper, k00_receit, k00_hist, k00_valor, k00_dtvenc, k00_numtot,
                               k00_numdig, k00_tipo, k00_tipojm)
    values (v_np, i, p_numcgm, current_date, 9903, 9901, round(v_total / p_parcelas, 2), current_date + 30 * i, p_parcelas,
            fc_digito(v_np, i, p_parcelas), 9903, 0);
  end loop;
  return v_parcel;
end $f$;

-- Parcelamento do diverso (termodiver)
create function dfp_integracao_teste.fc_teste_parcelar(p_numpre integer, p_parcelas integer default 3)
returns integer language plpgsql as $f$
declare d record; v_parcel integer;
begin
  select * into d from diversos.diversos where dv05_numpre = p_numpre;
  v_parcel := dfp_integracao_teste.fc_teste_termo(array[p_numpre], p_parcelas, d.dv05_numcgm);
  insert into divida.termodiver (dv10_parcel, dv10_coddiver, dv10_valor, dv10_total, dv10_numpreant, dv10_perc)
  values (v_parcel, d.dv05_coddiver, d.dv05_vlrhis, d.dv05_vlrhis, p_numpre, 100);
  return v_parcel;
end $f$;

-- Parcelamento da dívida (termodiv)
create function dfp_integracao_teste.fc_teste_parcelar_divida(p_coddiv integer, p_parcelas integer default 3)
returns integer language plpgsql as $f$
declare d record; v_parcel integer;
begin
  select * into d from divida.divida where v01_coddiv = p_coddiv;
  v_parcel := dfp_integracao_teste.fc_teste_termo(array[d.v01_numpre], p_parcelas, d.v01_numcgm);
  insert into divida.termodiv (parcel, coddiv, valor, total, numpreant, v77_perc) values (v_parcel, p_coddiv, d.v01_vlrhis, d.v01_vlrhis, d.v01_numpre, 100);
  return v_parcel;
end $f$;

-- Parcelamento da execução (termoini)
create function dfp_integracao_teste.fc_teste_parcelar_inicial(p_inicial integer, p_parcelas integer default 3)
returns integer language plpgsql as $f$
declare v_nps integer[]; v_cgm integer; v_parcel integer;
begin
  v_nps := array(select v59_numpre from juridico.inicialnumpre where v59_inicial = p_inicial);
  select k00_numcgm into v_cgm from caixa.arrecad where k00_numpre = any (v_nps) limit 1;
  v_parcel := dfp_integracao_teste.fc_teste_termo(v_nps, p_parcelas, v_cgm);
  insert into divida.termoini (inicial, parcel, numpreant, valor, total, v61_perc) values (p_inicial, v_parcel, v_nps[1], 0, 0, 100);
  return v_parcel;
end $f$;

-- Reparcelamento: termo de origem vira situação 3 e termoreparc aponta o novo
create function dfp_integracao_teste.fc_teste_reparcelar(p_parcel integer, p_parcelas integer default 6)
returns integer language plpgsql as $f$
declare t record; v_novo integer;
begin
  select * into t from divida.termo where v07_parcel = p_parcel;
  v_novo := dfp_integracao_teste.fc_teste_termo(array[t.v07_numpre], p_parcelas, t.v07_numcgm);
  update divida.termo set v07_situacao = 3 where v07_parcel = p_parcel;
  insert into divida.termoreparc (v08_sequencial, v08_parcel, v08_parcelorigem) values (nextval('divida.termoreparc_v08_sequencial_seq'), v_novo, p_parcel);
  return v_novo;
end $f$;

-- Anulação do parcelamento (situação 2): o débito de origem volta ao arrecad
create function dfp_integracao_teste.fc_teste_anular_parcelamento(p_parcel integer)
returns void language plpgsql as $f$
declare t record; v_origem integer[];
begin
  perform dfp_integracao_teste.sessao();
  select * into t from divida.termo where v07_parcel = p_parcel;
  v_origem := array(select dv10_numpreant from divida.termodiver where dv10_parcel = p_parcel
                    union select numpreant from divida.termodiv where parcel = p_parcel);
  update divida.termo set v07_situacao = 2 where v07_parcel = p_parcel;
  insert into caixa.arreold select * from caixa.arrecad where k00_numpre = t.v07_numpre;
  delete from caixa.arrecad where k00_numpre = t.v07_numpre;
  insert into caixa.arrecad select * from caixa.arreold where k00_numpre = any (v_origem);
  delete from caixa.arreold where k00_numpre = any (v_origem);
end $f$;

-- Cobrança administrativa (ImportacaoDiversosCobrancaAdministrativa:269,350-362):
-- novo diverso com procdiver de cobrança (9902), diverimportaold e arreold.
create function dfp_integracao_teste.fc_teste_cobranca_adm(p_numpre integer)
returns integer language plpgsql as $f$
declare d record; v_cod integer; v_np integer; v_ret text;
begin
  perform dfp_integracao_teste.sessao();
  select * into d from diversos.diversos where dv05_numpre = p_numpre;
  v_cod := nextval('diversos.diversos_dv05_coddiver_seq');
  v_np := nextval('caixa.numpref_k03_numpre_seq');
  insert into diversos.diversos (dv05_coddiver, dv05_numcgm, dv05_dtinsc, dv05_exerc, dv05_numpre, dv05_vlrhis, dv05_procdiver, dv05_numtot,
                                 dv05_privenc, dv05_provenc, dv05_diaprox, dv05_oper, dv05_valor, dv05_obs, dv05_instit)
  values (v_cod, d.dv05_numcgm, current_date, d.dv05_exerc, v_np, d.dv05_vlrhis, 9902, 1, current_date + 30, current_date + 30,
          extract(day from current_date + 30)::int, current_date, d.dv05_vlrhis, 'COBRANCA ADMINISTRATIVA', 1);
  insert into diversos.diverimportaold (dv13_sequencial, dv13_diversos, dv13_numpre, dv13_numpar, dv13_receita)
  select nextval('diversos.diverimportaold_dv13_sequencial_seq'), v_cod, k00_numpre, k00_numpar, k00_receit from caixa.arrecad where k00_numpre = p_numpre;
  insert into caixa.arreold select * from caixa.arrecad where k00_numpre = p_numpre;
  delete from caixa.arrecad where k00_numpre = p_numpre;
  v_ret := fc_geraarrecad(7, v_np, true, 2);
  if left(v_ret, 1) <> '9' then raise exception 'fc_teste_cobranca_adm: %', v_ret; end if;
  return v_cod;
end $f$;

-- Prescrição: prescricao + arreprescr (k30_anulado = false), sai do arrecad
create function dfp_integracao_teste.fc_teste_prescrever(p_numpre integer)
returns void language plpgsql as $f$
declare v integer;
begin
  perform dfp_integracao_teste.sessao();
  v := nextval('caixa.prescricao_k31_codigo_seq');
  insert into caixa.prescricao (k31_codigo, k31_data, k31_hora, k31_usuario, k31_obs, k31_instit) values (v, current_date, '10:00', 1, 'TESTE', 1);
  insert into caixa.arreprescr (k30_sequencial, k30_numpre, k30_numpar, k30_numcgm, k30_dtoper, k30_receit, k30_hist, k30_valor, k30_dtvenc,
                                k30_numtot, k30_numdig, k30_tipo, k30_tipojm, k30_prescricao, k30_vlrcorr, k30_vlrjuros, k30_multa,
                                k30_desconto, k30_anulado)
  select nextval('caixa.arreprescr_k30_sequencial_seq'), k00_numpre, k00_numpar, k00_numcgm, k00_dtoper, k00_receit, k00_hist, k00_valor,
         k00_dtvenc, k00_numtot, k00_numdig, k00_tipo, k00_tipojm, v, k00_valor, 0, 0, 0, false
    from caixa.arrecad where k00_numpre = p_numpre;
  delete from caixa.arrecad where k00_numpre = p_numpre;
end $f$;

-- Suspensão judicial ativa (ar18_situacao = 1): arresusp
create function dfp_integracao_teste.fc_teste_suspender(p_numpre integer)
returns void language plpgsql as $f$
declare v integer;
begin
  perform dfp_integracao_teste.sessao();
  perform set_config('session_replication_role', 'replica', true);   -- só para dispensar o cadastro de processo jurídico
  v := nextval('arrecadacao.suspensao_ar18_sequencial_seq');
  insert into arrecadacao.suspensao (ar18_sequencial, ar18_procjur, ar18_instit, ar18_usuario, ar18_data, ar18_hora, ar18_obs, ar18_situacao)
  values (v, 0, 1, 1, current_date, '10:00', 'TESTE', 1);
  insert into arrecadacao.arresusp (k00_sequencial, k00_suspensao, k00_numpre, k00_numpar, k00_numcgm, k00_dtoper, k00_receit, k00_hist,
                                    k00_valor, k00_dtvenc, k00_numtot, k00_numdig, k00_tipo, k00_tipojm)
  select nextval('arrecadacao.arresusp_k00_sequencial_seq'), v, k00_numpre, k00_numpar, k00_numcgm, k00_dtoper, k00_receit, k00_hist,
         k00_valor, k00_dtvenc, k00_numtot, k00_numdig, k00_tipo, k00_tipojm
    from caixa.arrecad where k00_numpre = p_numpre;
  perform set_config('session_replication_role', 'origin', true);
  delete from caixa.arrecad where k00_numpre = p_numpre;
end $f$;

create function dfp_integracao_teste.fc_teste_bloquear(p_numpre integer)
returns void language sql as $f$
  insert into arrecadacao.numprebloqpag (ar22_sequencial, ar22_numpre, ar22_numpar)
  select nextval('arrecadacao.numprebloqpag_ar22_sequencial_seq'), k00_numpre, k00_numpar from caixa.arrecad where k00_numpre = p_numpre;
$f$;

-- Recibo emitido (recibopaga com numnov), boleto registrado e PIX (E12/E35)
create function dfp_integracao_teste.fc_teste_recibo(p_numpre integer, p_venc date default current_date + 5)
returns integer language plpgsql as $f$
declare v_nov integer := nextval('caixa.numpref_k03_numpre_seq');
begin
  perform dfp_integracao_teste.sessao();
  insert into caixa.recibopaga (k00_numcgm, k00_dtoper, k00_receit, k00_hist, k00_valor, k00_dtvenc, k00_numpre, k00_numpar, k00_numtot,
                                k00_numdig, k00_conta, k00_numnov)
  select k00_numcgm, k00_dtoper, k00_receit, k00_hist, k00_valor, p_venc, k00_numpre, k00_numpar, k00_numtot, k00_numdig, 0, v_nov
    from caixa.arrecad where k00_numpre = p_numpre;
  return v_nov;
end $f$;

create function dfp_integracao_teste.fc_teste_boleto_registrado(p_numpre integer)
returns void language plpgsql as $f$
declare v_nov integer;
begin
  v_nov := dfp_integracao_teste.fc_teste_recibo(p_numpre, current_date - 10);   -- recibo vencido, mas registrado no banco
  perform set_config('session_replication_role', 'replica', true);             -- dispensa o cadastro do convênio
  insert into caixa.reciboregistra (k146_numpre, k146_convenio) values (v_nov, 1);
  perform set_config('session_replication_role', 'origin', true);
end $f$;

create function dfp_integracao_teste.fc_teste_pix(p_numpre integer)
returns void language sql as $f$
  select dfp_integracao_teste.sessao();
  insert into caixa.recibobarpix (k00_numpre, k00_numpar, k00_codbar, k00_conciliacaosolicitante, k00_linkqrcode, k00_qrcode, k00_codban)
  values (p_numpre, 1, '00000000000000000000000000000000000000000000', 'TESTE', 'https://pix.exemplo.invalid/qr', 'QRFICTICIO', '001');
$f$;

-- Troca de titular da inscrição (dispara tg_issbase_numcgm_alt: o débito "migra")
create function dfp_integracao_teste.fc_teste_trocar_titular(p_inscr integer, p_numcgm integer)
returns void language plpgsql as $f$
begin
  perform dfp_integracao_teste.sessao();
  update issqn.issbase set q02_numcgm = p_numcgm where q02_inscr = p_inscr;
end $f$;

-- configuração padrão da bateria (fronteira de confiança)
create function dfp_integracao_teste.configurar_padrao()
returns void language sql as $f$
  select dfp_integracao.fc_configurar(jsonb_build_object(
    'tenant_id', 'niteroi-rj', 'instit', 1, 'id_usuario', 9901, 'coddepto', 9901,
    'procdiver_permitidas', jsonb_build_array(9901), 'fiscalproc_permitidas', jsonb_build_array(9901),
    'valor_maximo', 10000000, 'modos_permitidos', jsonb_build_array('DIVERSOS', 'AUTO_FISCAL_LEGADO'),
    'origens_permitidas', jsonb_build_array('CGM', 'INSCRICAO'), 'cgm_criar_permitido', true,
    'tipos_empresa_permitidos', jsonb_build_array(31, 32, 34, 36, 52), 'limite_consultas_hora', 500,
    'fuso', 'America/Sao_Paulo', 'lancamento_real_habilitado', true,
    'procedencia_divida_manual_aceita', to_regclass('caixa.vinculoreceitaprocedencia') is null,
    'gravar_db_acount', true, 'relogio_de_teste_permitido', true,
    'fiscal', jsonb_build_object('tipofiscaliza', 9901, 'rua_nao_informada', 9901, 'bairro_nao_informado', 9901,
                                 'historico_arrehist', 84)));
$f$;

select dfp_integracao_teste.configurar_padrao();
