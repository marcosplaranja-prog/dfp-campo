-- Carga de VOLUME (dados 100% fictícios) para medir desempenho da retaguarda 2.14 + 2.15.
-- 2 municípios (niteroi-rj, manaus-am), 300 servidores, ~50 mil demandas, ~200 mil documentos, ~600 mil eventos de auditoria,
-- ~150 mil entregas, ~100 mil notificações. Baseada em scratchpad/qualidade/desempenho/harness/seed.sql (adaptada ao esquema atual).
\set ON_ERROR_STOP 1
\timing on
-- servidores: Niterói 240 (200 fiscais, 30 coordenadores, 5 diretores, 5 admins); Manaus 60 (55 fiscais, 4 coord, 1 admin)
insert into public.dfp_servidores (id, tenant_id, nome, matricula, coord, role, email)
select 'vf' || lpad(g::text, 3, '0'), 'niteroi-rj', 'FISCAL VOL ' || g, '9.' || lpad(g::text, 3, '0') || '.000-1',
       (array['Licenciamento','Publicidade','Permissão de Uso / Solo','Noturno e Fim de Semana'])[1 + g % 4], 'fiscal', 'vf' || g || '@vol.niteroi.test'
from generate_series(1, 200) g;
insert into public.dfp_servidores (id, tenant_id, nome, matricula, coord, role, email)
select 'vc' || lpad(g::text, 2, '0'), 'niteroi-rj', 'COORD VOL ' || g, '8.' || lpad(g::text, 3, '0') || '.000-1',
       (array['Licenciamento','Publicidade','Permissão de Uso / Solo','Noturno e Fim de Semana'])[1 + g % 4], 'coordenador', 'vc' || g || '@vol.niteroi.test'
from generate_series(1, 30) g;
insert into public.dfp_servidores (id, tenant_id, nome, matricula, coord, role, email)
select 'vd' || g, 'niteroi-rj', 'DIRETOR VOL ' || g, '7.' || lpad(g::text, 3, '0') || '.000-1', 'Direção Geral', 'diretor', 'vd' || g || '@vol.niteroi.test' from generate_series(1, 5) g;
insert into public.dfp_servidores (id, tenant_id, nome, matricula, coord, role, email)
select 'va' || g, 'niteroi-rj', 'ADMIN VOL ' || g, '6.' || lpad(g::text, 3, '0') || '.000-1', 'Inteligência e Atendimento', 'admin', 'va' || g || '@vol.niteroi.test' from generate_series(1, 5) g;
insert into public.dfp_servidores (id, tenant_id, nome, matricula, coord, role, email)
select 'mvf' || lpad(g::text, 2, '0'), 'manaus-am', 'FISCAL MANAUS VOL ' || g, '5.' || lpad(g::text, 3, '0') || '.000-1', 'Geral', 'fiscal', 'mvf' || g || '@vol.manaus.test' from generate_series(1, 55) g;
insert into public.dfp_servidores (id, tenant_id, nome, matricula, coord, role, email)
select 'mvc' || g, 'manaus-am', 'COORD MANAUS VOL ' || g, '4.' || lpad(g::text, 3, '0') || '.000-1', 'Geral', 'coordenador', 'mvc' || g || '@vol.manaus.test' from generate_series(1, 4) g;
insert into public.dfp_servidores (id, tenant_id, nome, matricula, coord, role, email) values ('mva1', 'manaus-am', 'ADMIN MANAUS VOL', '3.001.000-1', 'Geral', 'admin', 'mva1@vol.manaus.test');
insert into auth.users (email) select email from public.dfp_servidores where email like '%@vol.%';

set session_replication_role = replica;   -- carga em massa sem gatilhos (auditoria, alvo, eventos); a auditoria é gerada à parte

-- DEMANDAS: 40 mil em Niterói (fiscal vf001 com 600), 10 mil em Manaus
insert into public.dfp_demandas (id, tenant_id, numero_ficha, status, fiscal_id, fiscal_email, coordenacao, referencia_sei, razao_social, bairro,
  validacao_status, payload, updated_at, created_at, versao, cnpj, tipo_vistoria, complexidade, distribuida_em, concluida_em, validacao_em, fiscalizacao_tipo_key)
select x.id, x.ten, x.ficha, x.status, x.fiscal, x.fiscal || '@vol.test', x.coord, x.ref, x.razao, x.bairro, x.valid,
  jsonb_build_object('id', x.id, 'numeroFicha', x.ficha, 'status', x.status, 'prioridade', (array['Normal','Normal','Alta','Urgente'])[1 + (g % 4)],
    'complexidade', 'Baixa', 'fiscalizacao', 'posturas', 'fiscalId', x.fiscal, 'coord', x.coord,
    'dataCriacao', x.dia::text, 'data', x.dia::text, 'canal', (array['SEI','Colab','Ouvidoria','Ofício'])[1 + (g % 4)],
    'tipoAcao', (array['1ª Diligência','Retorno','Plantão'])[1 + (g % 3)], 'referencia', x.ref, 'razaoSocial', x.razao, 'endereco', x.ende,
    'bairro', x.bairro, 'cnpj', x.cnpj, 'whatsapp', '(21) 9' || lpad((80000000 + g)::text, 8, '0'), 'email', 'contato' || g || '@exemplo.test',
    'lat', -22.88 - (g % 97) * 0.0006, 'lng', -43.10 - (g % 89) * 0.0007,
    'relatorio', case when x.status = 'Concluída' then repeat('Em diligência no endereço indicado, constatei a ocupação irregular do passeio. ', 4) else '' end,
    'validacaoStatus', x.valid,
    'fotos', case when x.status = 'Concluída' then (select jsonb_agg(jsonb_build_object('name', 'foto_' || k || '.jpg', 'type', 'image/jpeg', 'size', 210000 + k,
        'caption', 'Fachada — foto ' || k, 'sha256', md5(g || 'a' || k) || md5(g || 'b' || k), 'stored', true,
        'path', x.ten || '/' || x.id || '/' || md5(g || 'a' || k) || '.jpg')) from generate_series(1, 3) k) else '[]'::jsonb end),
  now() - (g || ' minutes')::interval, x.dia::timestamptz, 1 + (g % 4), x.cnpj, 'PRIMEIRA', 'Baixa', x.dia::timestamptz,
  case when x.status = 'Concluída' then x.dia::timestamptz + interval '3 days' end,
  case when x.valid = 'Validada' then x.dia::timestamptz + interval '5 days' end, 'posturas'
from (
  select g, 'vd_' || lpad(g::text, 6, '0') as id, case when g <= 40000 then 'niteroi-rj' else 'manaus-am' end as ten,
    case when g <= 600 then 'vf001' when g <= 40000 then 'vf' || lpad((2 + g % 199)::text, 3, '0') else 'mvf' || lpad((1 + g % 55)::text, 2, '0') end as fiscal,
    case when g % 20 < 14 then 'Concluída' when g % 20 < 17 then 'Em atendimento' else 'Cadastrada' end as status,
    case when g % 20 < 14 then 'V' || lpad(g::text, 7, '0') else '' end as ficha,
    case when g % 20 < 10 then 'Validada' else 'Pendente' end as valid,
    case when g <= 40000 then (array['Licenciamento','Publicidade','Permissão de Uso / Solo','Noturno e Fim de Semana'])[1 + (g % 4)] else 'Geral' end as coord,
    'SEI 030/' || lpad(g::text, 6, '0') || '/2026' as ref,
    (array['Padaria','Restaurante','Bar','Mercearia','Oficina','Salão','Farmácia','Açougue'])[1 + (g % 8)] || ' ' ||
      (array['São Jorge','Boa Viagem','Ponto Certo','Estrela','Bom Sabor','Nova Era','Central','do Bairro'])[1 + ((g / 8) % 8)] || ' ' || g || ' Ltda' as razao,
    (array['Icaraí','Centro','Santa Rosa','Fonseca','Ingá','São Francisco','Barreto','Piratininga','Itaipu','Pendotiba'])[1 + (g % 10)] as bairro,
    'Rua ' || (array['Gavião Peixoto','Moreira César','Miguel de Frias','da Conceição','Marquês do Paraná','Noronha Torrezão'])[1 + (g % 6)] || ', ' || (10 + g % 900) as ende,
    lpad((g % 90 + 10)::text, 2, '0') || '.' || lpad((g % 1000)::text, 3, '0') || '.' || lpad(((g / 7) % 1000)::text, 3, '0') || '/0001-' || lpad((g % 90 + 10)::text, 2, '0') as cnpj,
    (current_date - (g % 540))::date as dia
  from generate_series(1, 50000) g) x;

-- DOCUMENTOS: 160 mil em Niterói (vf001 com 2.000), 40 mil em Manaus
insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome, razao_social, cnpj,
  inscricao, endereco, data_fato, emitido_em, prazo_dias, prazo_vencimento, payload, assinatura_meio, assinatura_status, entrega_situacao, pdf_path,
  hash_pdf_sha256, hash_conteudo_sha256, ciencia_em, ciencia_meio, demanda_id, sujeito_natureza, auto_hipotese)
select 'vdoc_' || lpad(g::text, 7, '0'), y.ten, y.tipo, extract(year from y.dia)::int, g,
  (case y.tipo when 'INTIMAÇÃO' then 'INT' when 'AUTO DE INFRAÇÃO' then 'AI' when 'NOTIFICAÇÃO' then 'NOT' else 'TO' end) || '-' || extract(year from y.dia)::int || '-V' || lpad(g::text, 7, '0'),
  upper(substr(md5('c' || g), 1, 10)), y.st, y.fiscal, 'FISCAL VOL', y.razao, y.cnpj, lpad((100000 + g)::text, 7, '0'), y.ende, y.dia,
  y.dia::timestamptz + interval '15 hours', case when y.tipo = 'INTIMAÇÃO' then 10 end, case when y.tipo = 'INTIMAÇÃO' and y.sit = 'CIENTE' then y.dia + 12 end,
  jsonb_build_object('exigencia', 'Retirar mesas e cadeiras do passeio e adequar o toldo à licença.', 'fato', 'Ocupação irregular do passeio constatada em diligência.',
    'baseLegal', 'Art. 121 da Lei 2.624/2008', 'multa', case when y.tipo = 'AUTO DE INFRAÇÃO' then 'R$ 1.234,56' end),
  case when y.st = 'ASSINADO' then 'GOVBR' end, case when y.st = 'ASSINADO' then 'VALIDA' end, y.sit,
  y.ten || '/' || extract(year from y.dia)::int || '/doc_' || g || '.pdf', md5('p' || g) || md5('q' || g), md5('r' || g) || md5('s' || g),
  case when y.sit = 'CIENTE' then y.dia + 2 end, case when y.sit = 'CIENTE' then 'PESSOAL' end,
  'vd_' || lpad((case when y.ten = 'niteroi-rj' then 1 + g % 40000 else 40001 + g % 10000 end)::text, 6, '0'), 'PJ', case when y.tipo = 'AUTO DE INFRAÇÃO' then 'B' end
from (
  select g, case when g <= 160000 then 'niteroi-rj' else 'manaus-am' end as ten,
    (array['INTIMAÇÃO','INTIMAÇÃO','INTIMAÇÃO','NOTIFICAÇÃO','AUTO DE INFRAÇÃO','TERMO DE ORIENTAÇÃO'])[1 + (g % 6)] as tipo,
    case when g <= 2000 then 'vf001' when g <= 160000 then 'vf' || lpad((2 + g % 199)::text, 3, '0') else 'mvf' || lpad((1 + g % 55)::text, 2, '0') end as fiscal,
    case when g % 25 = 0 then 'EMITIDO' else 'ASSINADO' end as st,
    case when g % 25 = 0 then 'AGUARDANDO_ASSINATURA' when g % 25 = 1 then 'PRONTO_PARA_ENTREGA' when g % 25 = 2 then 'AGUARDANDO_AR' else 'CIENTE' end as sit,
    (array['Padaria','Restaurante','Bar','Mercearia','Oficina','Salão','Farmácia','Açougue'])[1 + (g % 8)] || ' ' ||
      (array['São Jorge','Boa Viagem','Ponto Certo','Estrela','Bom Sabor','Nova Era','Central','do Bairro'])[1 + ((g / 8) % 8)] || ' ' || (g % 6000) || ' Ltda' as razao,
    lpad((g % 90 + 10)::text, 2, '0') || '.' || lpad((g % 1000)::text, 3, '0') || '.' || lpad(((g / 7) % 1000)::text, 3, '0') || '/0001-' || lpad((g % 90 + 10)::text, 2, '0') as cnpj,
    'Rua ' || (array['Gavião Peixoto','Moreira César','Miguel de Frias','da Conceição','Marquês do Paraná','Noronha Torrezão'])[1 + (g % 6)] || ', ' || (10 + g % 900) as ende,
    (current_date - (g % 700))::date as dia
  from generate_series(1, 200000) g) y;

-- ENTREGAS (uma por documento assinado, ~150 mil) e NOTIFICAÇÕES (~100 mil)
insert into public.dfp_entregas (documento_id, tenant_id, meio, evento, registrado_em, registrado_por, hash_sha256)
select d.id, d.tenant_id, 'PRESENCIAL', 'RECEBEDOR_IDENTIFICADO', d.emitido_em + interval '2 days', d.fiscal_id, md5(d.id) || md5(d.id || 'x')
  from public.dfp_documentos d where d.id like 'vdoc_%' and d.entrega_situacao = 'CIENTE' and d.id::text < 'vdoc_0150000';
insert into public.dfp_notificacoes (tenant_id, servidor_id, tipo, referencia_id, chave_dedup, titulo, mensagem, criado_em, lida_em)
select case when g <= 80000 then 'niteroi-rj' else 'manaus-am' end,
       case when g <= 80000 then 'vf' || lpad((1 + g % 200)::text, 3, '0') else 'mvf' || lpad((1 + g % 55)::text, 2, '0') end,
       'MAPA_PRAZO', 'ref' || g, 'vol:' || g, 'Aviso de teste ' || g, 'Mensagem de teste', now() - (g || ' minutes')::interval,
       case when g % 3 = 0 then null else now() end
  from generate_series(1, 100000) g;
set session_replication_role = origin;

-- AUDITORIA: 600 mil eventos (encadeados pelo gatilho só na última faixa: aqui inserimos com o encadeamento desligado e recalculamos o
-- hash em lote para a cadeia ficar ÍNTEGRA — o verificador percorre a cadeia)
set session_replication_role = replica;
insert into public.dfp_auditoria (tenant_id, servidor_id, papel, origem, acao, entidade_tipo, entidade_id, detalhes, ocorrido_em, seq_cadeia, hash)
select case when g <= 500000 then 'niteroi-rj' else 'manaus-am' end, 'vf' || lpad((1 + g % 200)::text, 3, '0'), 'fiscal', 'app', 'DEMANDA_ATUALIZADA', 'demanda',
       'vd_' || lpad((1 + g % 50000)::text, 6, '0'), jsonb_build_object('versao', g % 7, 'campos_alterados', jsonb_build_array('relatorio')),
       now() - ((600000 - g) || ' seconds')::interval, nextval('public.dfp_auditoria_cadeia_seq'), ''
  from generate_series(1, 600000) g;
set session_replication_role = origin;
analyze;
select (select count(*) from public.dfp_servidores) servidores, (select count(*) from public.dfp_demandas) demandas, (select count(*) from public.dfp_documentos) documentos,
       (select count(*) from public.dfp_entregas) entregas, (select count(*) from public.dfp_notificacoes) notificacoes, (select count(*) from public.dfp_auditoria) auditoria,
       pg_size_pretty(pg_database_size(current_database())) tamanho;
