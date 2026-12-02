-- =============================================================================
-- Seed de HOMOLOGAÇÃO do pacote dfp_integracao (dados 100% FICTÍCIOS).
-- Arquivo: agente/testes/ecidade/seed_homologacao.sql
--
-- Monta, sobre a CÓPIA do dump oficial, a configuração que um município teria
-- para receber as multas do DFP (SINTESE §8.1). Códigos 9901+ e CGM 990001+
-- para não colidir com o dump. CPF/CNPJ com dígitos válidos, mas inventados.
-- Rodar como superusuário, numa cópia descartável (preparar_banco.sh).
-- =============================================================================
\set ON_ERROR_STOP 1
begin;
select fc_startsession();
select fc_putsession('DB_instit', '1'), fc_putsession('DB_id_usuario', '1'), fc_putsession('DB_coddepto', '1'),
       fc_putsession('DB_anousu', to_char(current_date, 'YYYY')), fc_putsession('DB_datausu', to_char(current_date, 'YYYY-MM-DD')),
       fc_putsession('DB_login', 'dbseller'), fc_putsession('DB_habilita_trigger_endereco', '');

-- usuário técnico e departamento da fiscalização
insert into configuracoes.db_usuarios (id_usuario, nome, login, senha, usuarioativo, email, usuext, administrador, datatoken, liberalotacao)
values (9901, 'DFP INTEGRACAO (TESTE)', 'dfp.integracao', 'senha-ficticia-nao-usada', 1, '', 0, 0, current_date, 0);
insert into configuracoes.db_depart (coddepto, descrdepto, instit) values (9901, 'FISCALIZACAO POSTURAS (TESTE)', 1);

-- histórico, receitas e regras de juros/multa
insert into caixa.histcalc (k01_codigo, k01_descr, k01_tipo) values (9901, 'MULTA POSTURAS DFP', null);
insert into caixa.tabrec (k02_codigo, k02_tipo, k02_descr, k02_drecei, k02_codjm, k02_recjur, k02_recmul, k02_tabrectipo)
values (9901, 'O', 'MULTA POSTURAS', 'MULTA DE POSTURAS (DFP TESTE)', 61, 8, 8, 1),
       (9902, 'O', 'COB ADM POSTUR', 'COBRANCA ADM MULTA POSTURAS (TESTE)', 61, 8, 8, 1),
       (9903, 'O', 'PARC MULTA POS', 'PARCELAMENTO MULTA POSTURAS (TESTE)', 61, 8, 8, 1),
       (9904, 'O', 'DIV MULTA POST', 'DIVIDA MULTA POSTURAS (TESTE)', 61, 8, 8, 1),
       (9905, 'O', 'MULTA AUTO POS', 'MULTA AUTO FISCAL POSTURAS (TESTE)', 61, 8, 8, 1),
       (9906, 'O', 'TAXA TRIB TEST', 'TAXA TRIBUTARIA (TESTE)', 61, 8, 8, 1);
insert into caixa.tabrecregrasjm (k04_sequencial, k04_receit, k04_codjm, k04_dtini, k04_dtfim)
select 9900 + g, 9900 + g, 61, date '1900-01-01', date '2099-12-31' from generate_series(1, 6) g;

-- tipos de débito (cópias dos tipos do dump, mesmo grupo cadtipo)
insert into caixa.arretipo
select (jsonb_populate_record(null::caixa.arretipo, to_jsonb(a) || jsonb_build_object('k00_tipo', n.tipo, 'k00_descr', n.descr))).*
  from (values (25, 9901, 'MULTA POSTURAS DFP'),            -- DIVERSOS (k03_tipo 7)
               (13, 9902, 'COB ADM MULTA POSTURAS'),        -- COBRANÇA ADM (k03_tipo 7)
               (28, 9903, 'PARCELAMENTO MULTA POSTURAS'),   -- PARCELAMENTO DE DIVERSOS (k03_tipo 16)
               (5,  9905, 'DIVIDA MULTA POSTURAS'),         -- DÍVIDA ATIVA (k03_tipo 5)
               (22, 9906, 'AUTO INFRACAO POSTURAS'))        -- AUTO DE INFRAÇÃO (k03_tipo 11)
       n(origem, tipo, descr)
  join caixa.arretipo a on a.k00_tipo = n.origem;

-- procedências de dívida: 9901 NÃO tributária (multa), 9902 tributária (para os casos negativos)
insert into divida.proced (v03_codigo, v03_descr, v03_dcomp, v03_receit, k00_hist, v03_instit, v03_tributaria)
values (9901, 'MULTA POSTURAS', 'MULTA DE POSTURAS - NAO TRIBUTARIA', 9904, 9901, 1, 2),
       (9902, 'TAXA TESTE', 'TAXA - TRIBUTARIA (TESTE)', 9906, 9901, 1, 1);
insert into divida.procedparag (v80_proced, v80_docum, v80_docmetcalculo)
select 9901, v04_docum, v04_docum from divida.pardiv where v04_instit = 1 limit 1;

-- procedências de diversos
insert into diversos.procdiver (dv09_procdiver, dv09_descra, dv09_descr, dv09_receit, dv09_hist, dv09_proced, dv09_tipo, dv09_instit, dv09_dtlimite, dv09_cobranca)
values (9901, 'MULTA POSTURAS', 'MULTA DE POSTURAS (DFP TESTE)', 9901, 9901, 9901, 9901, 1, null, false),
       (9902, 'COB ADM POSTURAS', 'COBRANCA ADM MULTA POSTURAS (TESTE)', 9902, 9901, 9901, 9902, 1, null, true);

-- vínculo receita -> procedência de dívida (só existe a partir de nov/2024: variante 2024)
do $v$
begin
  if to_regclass('caixa.vinculoreceitaprocedencia') is not null then
    execute 'insert into caixa.vinculoreceitaprocedencia (k202_receita, k202_proced) values (9901, 9901)';
    execute 'insert into caixa.vinculoreceitaprocedencia (k202_receita, k202_procdiver) values (9902, 9902)';
  end if;
end $v$;

-- contribuintes fictícios
insert into protocolo.cgm (z01_numcgm, z01_nome, z01_nomecomple, z01_cgccpf, z01_ender, z01_numero, z01_bairro, z01_munic, z01_uf, z01_cep, z01_cadast, z01_login)
values (990001, 'COMERCIO DE TESTE DFP LTDA', 'COMERCIO DE TESTE DFP LTDA', '99000001000101', 'RUA DO TESTE', 100, 'CENTRO', 'NITERÓI', 'RJ', '24020000', current_date, 1),
       (990002, 'JOANA FICTICIA DA SILVA', 'JOANA FICTICIA DA SILVA', '99000000130', 'RUA DAS PALMEIRAS FICTICIAS', 10, 'ICARAI', 'NITERÓI', 'RJ', '24230000', current_date, 1),
       (990003, 'DUPLICADO UM FICTICIO', 'DUPLICADO UM FICTICIO', '99000000211', 'RUA A', 1, 'CENTRO', 'NITERÓI', 'RJ', '24020000', current_date, 1),
       (990004, 'DUPLICADO DOIS FICTICIO', 'DUPLICADO DOIS FICTICIO', '99000000211', 'RUA B', 2, 'CENTRO', 'NITERÓI', 'RJ', '24020000', current_date, 1),
       (990005, 'OUTRA EMPRESA FICTICIA SA', 'OUTRA EMPRESA FICTICIA SA', '99000002000148', 'AVENIDA FICTICIA', 500, 'CENTRO', 'NITERÓI', 'RJ', '24020000', current_date, 1);
insert into protocolo.db_cgmcgc (z01_numcgm, z01_cgc) values (990001, '99000001000101'), (990005, '99000002000148');
insert into protocolo.db_cgmcpf (z01_numcgm, z01_cpf) values (990002, '99000000130'), (990003, '99000000211'), (990004, '99000000211');
-- inscrições municipais (titulares 990001 e 990005)
insert into issqn.issbase (q02_inscr, q02_numcgm, q02_tiplic, q02_inscmu, q02_dtcada, q02_dtinic, q02_capit)
values (99001, 990001, 'N', '99001-0', current_date, current_date, 0),
       (99002, 990005, 'N', '99002-0', current_date, current_date, 0);
-- unificação de CGM (E25): 990099 foi unificado em 990002
insert into protocolo.cgmcorreto (z10_codigo, z10_numcgm, z10_data, z10_hora, z10_login, z10_proc, z10_instit)
values (99001, 990002, current_date - 30, '10:00', 1, true, 1);
insert into protocolo.cgmerrado (z11_codigo, z11_numcgm, z11_nome) values (99001, 990099, 'JOANA FICTICIA (CADASTRO ANTIGO)');

-- módulo Fiscal (modo AUTO_FISCAL_LEGADO)
insert into fiscal.tipofiscaliza (y27_codtipo, y27_descr, y27_instit) values (9901, 'POSTURAS (TESTE DFP)', 1);
insert into cadastro.ruas (j14_codigo, j14_nome, j14_tipo) values (9901, 'NAO INFORMADO', null);
insert into cadastro.bairro (j13_codi, j13_descr) values (9901, 'NAO INFORMADO');
insert into fiscal.tipoandam (y41_codtipo, y41_descr, y41_obs, y41_permcalc, y41_instit) values (9901, 'LAVRATURA DFP', 'DFP', true, 1);
insert into fiscal.fiscalproc (y29_codtipo, y29_descr, y29_coddepto, y29_tipoandam, y29_descr_obs, y29_dias, y29_tipoproced, y29_tipofisc)
values (9901, 'MULTA POSTURAS DFP', 9901, 9901, 'Lei de posturas (ficticia), art. 1', 30, 'A', 9901);
insert into fiscal.fiscalprocrec (y45_codtipo, y45_receit, y45_valor, y45_descr, y45_vlrfixo, y45_hist, y45_tipo, y45_percentual)
values (9901, 9905, 0, 'MULTA POSTURAS', false, 9901, null, false);
update fiscal.parfiscal set y32_tipo = 9906, y32_hist = 9901 where y32_instit = 1;
-- inflator do exercício corrente e do próximo (fc_autodeinfracao exige)
insert into issqn.cissqn (q04_anousu, q04_inflat, q04_proced)
select a, 'URM', 1 from generate_series(extract(year from current_date)::int, extract(year from current_date)::int + 1) a
 where not exists (select 1 from issqn.cissqn where q04_anousu = a);
insert into inflatores.infla (i02_codigo, i02_data, i02_valor)
select 'URM', make_date(a, 1, 1), 1 from generate_series(extract(year from current_date)::int, extract(year from current_date)::int + 1) a
 where not exists (select 1 from inflatores.infla where i02_codigo = 'URM' and i02_data = make_date(a, 1, 1));

select fc_putsession('DB_instit', ''), fc_putsession('DB_id_usuario', '');
commit;
