-- =====================================================================
-- MODELO DE MUNICÍPIO — copie para supabase/municipios/<id>.sql e preencha.
--   <id>: minúsculas, sem acento, com a UF.  Ex.: campos-dos-goytacazes-rj, manaus-am
-- Rode DEPOIS de migrations/20261128000100_dfp_base.sql. Idempotente.
-- Só dados PÚBLICOS do órgão. Servidores: deploy/primeiro-admin.sh e, depois, pelo próprio app.
-- Guia: docs/NOVO-MUNICIPIO.md
-- =====================================================================
begin;

insert into public.dfp_tenants (id, nome_municipio, uf, sigla_orgao, dominio_email, validation_base_url,
                                fuso_horario, numeracao, identidade, canais, geo_layers, territorio, demonstracao)
values ('meu-municipio-uf',                    -- id (igual ao nome do arquivo)
  'Nome do Município', 'UF',                   -- nome e UF
  'SIGLA DO ÓRGÃO',                            -- ex.: 'SMF / DFP', 'SEMEF'
  'prefeitura.uf.gov.br',                      -- domínio do e-mail institucional (null = qualquer)
  'https://dfp.prefeitura.uf.gov.br/',         -- endereço oficial do app (vai no QR Code)
  'America/Sao_Paulo',                         -- fuso IANA: America/Manaus, America/Cuiaba, America/Rio_Branco, America/Noronha…
  '{"prefixos": {"AI": "AI", "INT": "INT"},     "digitos": 4, "talao_validade_dias": 45}',
  --  prefixos: como a lei/portaria do município numera Auto de Infração (AI) e Intimação (INT) — 1 a 6 letras;
  --  NÃO podem mudar depois do 1º documento emitido.
  '{"nome_app": "DFP Campo", "subtitulo": "SIGLA • Município",
    "cor_primaria": "#3d4146", "cor_secundaria": "#d9821b",
    "nome_prefeitura": "PREFEITURA MUNICIPAL DE …",
    "nome_secretaria": "SECRETARIA MUNICIPAL DE …",
    "nome_departamento": "Departamento de Fiscalização de Posturas",
    "sigla_secretaria": "SMF",
    "brasao_url": "municipios/meu-municipio-uf/brasao.png",
    "brasao_alt": "Brasão do Município"}',
  '{"endereco_apresentacao": "Endereço/canal onde o contribuinte apresenta documentos",
    "email_atendimento": "atendimento@prefeitura.uf.gov.br",
    "horario_atendimento": "seg. a sex., 9h às 16h", "protocolo_digital": "",
    "prazo_defesa_intimacao": "10", "prazo_pagamento_auto": "30", "prazo_recurso_auto": "30",
    "url_tabela_valores": "https://… (página oficial da tabela de multas, opcional)"}',
  '{}',                                        -- camadas de mapa (opcional): {"sigeo_wms": "https://…"}
  '{"centro": [-15.7801, -47.9292], "zoom": 13,
    "bairros": ["Centro", "Outro"]}',          -- centro do mapa [lat, lng] e lista de bairros
  false)
on conflict (id) do update set
  nome_municipio = excluded.nome_municipio, uf = excluded.uf, sigla_orgao = excluded.sigla_orgao,
  dominio_email = excluded.dominio_email,
  validation_base_url = coalesce(public.dfp_tenants.validation_base_url, excluded.validation_base_url),
  fuso_horario = excluded.fuso_horario,
  numeracao = excluded.numeracao || public.dfp_tenants.numeracao,
  identidade = excluded.identidade || public.dfp_tenants.identidade,
  canais = excluded.canais || public.dfp_tenants.canais,
  geo_layers = excluded.geo_layers || public.dfp_tenants.geo_layers,
  territorio = excluded.territorio || public.dfp_tenants.territorio,
  updated_at = now();

insert into public.dfp_coordenacoes (tenant_id, nome, ordem)
select 'meu-municipio-uf', c.nome, c.ordem from (values
  ('Direção Geral', 1), ('Licenciamento', 2), ('Publicidade', 3), ('Permissão de Uso / Solo', 4)
) as c(nome, ordem)
on conflict do nothing;

-- Tabela de valores por VIGÊNCIA (o app e a IA usam a vigência que cobre a DATA DO FATO).
-- Ano novo = linhas novas com a nova vigência; nunca altere as antigas.
insert into public.dfp_tabela_valores (tenant_id, codigo, faixa, vigencia_inicio, vigencia_fim, valor, norma)
values
  ('meu-municipio-uf', 'M1', null, '2026-01-01', '2026-12-31', 100.00, 'Decreto/Resolução nº …/2025'),
  ('meu-municipio-uf', 'M2', null, '2026-01-01', '2026-12-31', 200.00, 'Decreto/Resolução nº …/2025')
on conflict (tenant_id, codigo, vigencia_inicio) do nothing;

-- Sugestões de pesquisa da aba Leis (opcional; o admin também edita em Administração → Leis)
-- update public.dfp_tenants set sugestoes_legislacao = '{"consulta": ["Pergunta frequente 1"], "multas": ["infração frequente 1"]}'::jsonb
--  where id = 'meu-municipio-uf' and sugestoes_legislacao = '{}'::jsonb;

-- Camada comercial (SaaS): o município nasce no plano Essencial, em avaliação por 30 dias, com Posturas ativa.
-- Plano, módulos e fiscalizações são definidos depois no Painel da Plataforma. Aqui só os dados públicos:
-- código IBGE (7 dígitos) e preferências de tela: canais de denúncia (até 6), exemplo do nº do processo e
-- o pacote da base jurídica do município (app/municipios/<id>/base-juridica.json), se houver.
-- update public.tenants set ibge_code = '0000000',
--        settings = '{"canais_denuncia": ["Processo", "Ouvidoria", "Fisc. de Ofício", "Outros"],
--                     "processo_placeholder": "Ex.: 1234/2026",
--                     "base_juridica_url": "municipios/meu-municipio-uf/base-juridica.json"}'::jsonb || settings
--  where slug = 'meu-municipio-uf';

commit;
