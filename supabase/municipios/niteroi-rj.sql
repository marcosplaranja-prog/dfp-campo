-- =====================================================================
-- MUNICÍPIO: Niterói/RJ — SMF / FIPO (Departamento de Fiscalização de Posturas)
-- Rode DEPOIS de migrations/20261128000100_dfp_base.sql. Idempotente (pode rodar de novo).
-- Contém só dados públicos do órgão (nada de servidores). O diretório de servidores é carregado
-- à parte, pelo painel Administração ou por um arquivo CONFIDENCIAL que não vai para o repositório.
-- =====================================================================
begin;

insert into public.dfp_tenants (id, nome_municipio, uf, sigla_orgao, dominio_email, validation_base_url,
                                fuso_horario, numeracao, identidade, canais, geo_layers, territorio, demonstracao)
values ('niteroi-rj', 'Niterói', 'RJ', 'SMF / FIPO', 'fazenda.niteroi.rj.gov.br', 'https://dfp.niteroi.rj.gov.br/',
  'America/Sao_Paulo',
  '{"prefixos": {"AI": "AI", "INT": "INT"}, "digitos": 4, "talao_validade_dias": 45}',
  '{"nome_app": "DFP Campo", "subtitulo": "SMF / FIPO • Niterói",
    "cor_primaria": "#3d4146", "cor_secundaria": "#d9821b",
    "nome_prefeitura": "PREFEITURA MUNICIPAL DE NITERÓI",
    "nome_secretaria": "SECRETARIA MUNICIPAL DE FAZENDA (SMF)",
    "nome_departamento": "Departamento de Fiscalização de Posturas",
    "sigla_secretaria": "SMF",
    "brasao_url": "municipios/niteroi-rj/brasao.png",
    "brasao_alt": "Prefeitura de Niterói — Secretaria da Fazenda"}',
  '{"endereco_apresentacao": "Rua da Conceição nº 100 (SMF) ou e-mail: atendimento.fipo@fazenda.niteroi.rj.gov.br",
    "email_atendimento": "atendimento.fipo@fazenda.niteroi.rj.gov.br",
    "url_tabela_valores": "https://www.fazenda.niteroi.rj.gov.br/site/taxas-e-multas-valores/"}',
  '{"sigeo_wms": "https://sigeo.niteroi.rj.gov.br/"}',
  '{"centro": [-22.88333, -43.10361], "zoom": 13,
    "bairros": ["Centro", "Icaraí", "Santa Rosa", "Fonseca", "Ingá", "São Francisco", "Charitas", "Piratininga",
                "Itaipu", "Camboinhas", "Itacoatiara", "Pendotiba", "Barreto", "São Domingos", "Gragoatá",
                "Vital Brazil", "Jurujuba", "Largo da Batalha", "Badu", "Maria Paula", "Engenhoca", "Tenente Jardim",
                "Cubango", "Viçoso Jardim", "Cafubá", "Maravista", "Outro"]}',
  false)
-- Em reexecuções, o que o admin já ajustou no painel (Administração → Município) prevalece.
on conflict (id) do update set
  nome_municipio = excluded.nome_municipio, uf = excluded.uf, sigla_orgao = excluded.sigla_orgao,
  dominio_email = excluded.dominio_email,
  validation_base_url = coalesce(public.dfp_tenants.validation_base_url, excluded.validation_base_url),
  fuso_horario = excluded.fuso_horario,
  numeracao = excluded.numeracao || public.dfp_tenants.numeracao,   -- o que já foi ajustado no painel prevalece
  identidade = excluded.identidade || public.dfp_tenants.identidade,
  canais = excluded.canais || public.dfp_tenants.canais,
  geo_layers = excluded.geo_layers || public.dfp_tenants.geo_layers,
  territorio = excluded.territorio || public.dfp_tenants.territorio,
  updated_at = now();

insert into public.dfp_coordenacoes (tenant_id, nome, ordem)
select 'niteroi-rj', c.nome, c.ordem from (values
  ('Direção Geral', 1), ('Inteligência e Atendimento', 2), ('Administrativo', 3), ('Cartório Fiscal', 4),
  ('Licenciamento', 5), ('Publicidade', 6), ('Permissão de Uso / Solo', 7), ('Noturno e Fim de Semana', 8)
) as c(nome, ordem)
on conflict do nothing;

-- Tabela de valores por vigência (Res. SMF 16/25 para 2026; Res. SMF 20/26 para 2027).
-- Novo ano = novas linhas com a nova vigência (nunca altere as antigas: documentos emitidos dependem delas).
insert into public.dfp_tabela_valores (tenant_id, codigo, faixa, vigencia_inicio, vigencia_fim, valor, norma)
select 'niteroi-rj', v.codigo, v.faixa, v.ini::date, v.fim::date, v.valor, v.norma from (values
  ('M0', null, '2026-01-01', '2026-12-31', 114.30, 'Res. SMF 16/25'), ('M0', null, '2027-01-01', '2027-12-31', 119.53, 'Res. SMF 20/26'),
  ('M1', null, '2026-01-01', '2026-12-31', 228.62, 'Res. SMF 16/25'), ('M1', null, '2027-01-01', '2027-12-31', 239.09, 'Res. SMF 20/26'),
  ('M2', null, '2026-01-01', '2026-12-31', 457.25, 'Res. SMF 16/25'), ('M2', null, '2027-01-01', '2027-12-31', 478.19, 'Res. SMF 20/26'),
  ('M3', null, '2026-01-01', '2026-12-31', 685.91, 'Res. SMF 16/25'), ('M3', null, '2027-01-01', '2027-12-31', 717.32, 'Res. SMF 20/26'),
  ('M4', null, '2026-01-01', '2026-12-31', 914.53, 'Res. SMF 16/25'), ('M4', null, '2027-01-01', '2027-12-31', 956.42, 'Res. SMF 20/26'),
  ('M5', null, '2026-01-01', '2026-12-31', 1143.13, 'Res. SMF 16/25'), ('M5', null, '2027-01-01', '2027-12-31', 1195.49, 'Res. SMF 20/26'),
  ('M10', null, '2026-01-01', '2026-12-31', 2286.32, 'Res. SMF 16/25'), ('M10', null, '2027-01-01', '2027-12-31', 2391.03, 'Res. SMF 20/26'),
  ('M20', null, '2026-01-01', '2026-12-31', 4572.67, 'Res. SMF 16/25'), ('M20', null, '2027-01-01', '2027-12-31', 4782.10, 'Res. SMF 20/26'),
  ('MA10', 'Até 05 dB(A)', '2026-01-01', '2026-12-31', 2286.32, 'Res. SMF 16/25'), ('MA10', 'Até 05 dB(A)', '2027-01-01', '2027-12-31', 2391.03, 'Res. SMF 20/26'),
  ('MA20', '> 05 a 10 dB(A)', '2026-01-01', '2026-12-31', 4572.67, 'Res. SMF 16/25'), ('MA20', '> 05 a 10 dB(A)', '2027-01-01', '2027-12-31', 4782.10, 'Res. SMF 20/26'),
  ('MA40', '> 10 a 15 dB(A)', '2026-01-01', '2026-12-31', 9145.34, 'Res. SMF 16/25'), ('MA40', '> 10 a 15 dB(A)', '2027-01-01', '2027-12-31', 9564.20, 'Res. SMF 20/26'),
  ('MA80', '> 15 a 20 dB(A)', '2026-01-01', '2026-12-31', 18290.68, 'Res. SMF 16/25'), ('MA80', '> 15 a 20 dB(A)', '2027-01-01', '2027-12-31', 19128.40, 'Res. SMF 20/26'),
  ('MA120', '> 20 a 25 dB(A)', '2026-01-01', '2026-12-31', 27436.02, 'Res. SMF 16/25'), ('MA120', '> 20 a 25 dB(A)', '2027-01-01', '2027-12-31', 28692.60, 'Res. SMF 20/26'),
  ('MA160', '> 25 a 30 dB(A)', '2026-01-01', '2026-12-31', 36581.36, 'Res. SMF 16/25'), ('MA160', '> 25 a 30 dB(A)', '2027-01-01', '2027-12-31', 38256.80, 'Res. SMF 20/26'),
  ('MA200', '> 30 a 35 dB(A)', '2026-01-01', '2026-12-31', 45726.70, 'Res. SMF 16/25'), ('MA200', '> 30 a 35 dB(A)', '2027-01-01', '2027-12-31', 47821.00, 'Res. SMF 20/26'),
  ('MA240', '> 35 a 40 dB(A)', '2026-01-01', '2026-12-31', 54872.04, 'Res. SMF 16/25'), ('MA240', '> 35 a 40 dB(A)', '2027-01-01', '2027-12-31', 57385.20, 'Res. SMF 20/26'),
  ('MA300', 'Acima de 40 dB(A)', '2026-01-01', '2026-12-31', 68590.05, 'Res. SMF 16/25'), ('MA300', 'Acima de 40 dB(A)', '2027-01-01', '2027-12-31', 71731.50, 'Res. SMF 20/26')
) as v(codigo, faixa, ini, fim, valor, norma)
on conflict (tenant_id, codigo, vigencia_inicio) do nothing;

-- Sugestões de pesquisa da aba Leis (um toque). O admin pode trocar em Administração → Leis;
-- esta carga só preenche se ainda estiver vazio (não apaga o que o município já ajustou).
update public.dfp_tenants set sugestoes_legislacao = '{"consulta": ["Comparar poluição sonora: Posturas x Decreto 14.367 x Ambiental", "Quando cabe autuação imediata sem intimação (Art. 482)?", "Regras de mesas, cadeiras e faixa amarela no passeio", "Obra sem licença e passeio danificado (Posturas x Urbanística)"], "multas": ["módulos irregulares no passeio", "música ao vivo acima do limite dB", "funcionamento sem alvará", "empachamento de calçada / mercadorias", "ar-condicionado pingando"]}'::jsonb
 where id = 'niteroi-rj' and sugestoes_legislacao = '{}'::jsonb;

-- Camada comercial (SaaS, Fase 1): Niterói = plano Personalizado (Sem Cobrança) com TODOS os módulos liberados.
-- Na reexecução só preenche o que faltar: mudanças feitas no Painel da Plataforma prevalecem.
do $$
declare v_t uuid;
begin
  if to_regclass('public.tenants') is null then return; end if;   -- banco ainda sem a Fase 1
  select id into v_t from public.tenants where slug = 'niteroi-rj';
  if v_t is null then return; end if;
  update public.tenants set ibge_code = coalesce(ibge_code, '3303302'),
         plan_id = 'personalizado_cortesia', status = 'active', trial_ends_at = null
   where id = v_t and plan_id = 'essencial' and status = 'trial';       -- só na primeira carga
  update public.tenants set settings = jsonb_build_object(
           'canais_denuncia', jsonb_build_array('Processo', 'Colab', 'Fisc. de Ofício', 'Outros'),
           'processo_placeholder', 'Ex.: NIT-050133/000123/2026 (SEI-Niterói) ou Colab #12345',
           'base_juridica_url', 'municipios/niteroi-rj/base-juridica.json') || settings
   where id = v_t;
  -- 2.14: o exemplo antigo (SEI-180/…) não é o formato do SEI-Niterói; corrige só se ainda for o texto antigo da carga
  update public.tenants set settings = jsonb_set(settings, '{processo_placeholder}', '"Ex.: NIT-050133/000123/2026 (SEI-Niterói) ou Colab #12345"')
   where id = v_t and settings->>'processo_placeholder' = 'Ex.: SEI-180/000123/2026 ou Colab #12345';
  -- 2.14: numeração do SEI LESTE (SEI Municípios RJ, Leste Fluminense; Niterói = órgão NIT) — sem IDs da instância (vêm do
  -- "Testar e descobrir" do conector). Vale para validar números mesmo sem conector; o conector SEI, quando existir, prevalece.
  update public.tenants set settings = settings || jsonb_build_object('sei_numeracao', jsonb_build_object(
           'preset', 'SEI_LESTE', 'orgao_sigla', 'NIT', 'instancia_nome', 'SEI LESTE (SEI-Niterói)', 'exemplo', 'NIT-050133/000334/2026',
           'legados', jsonb_build_array(jsonb_build_object('preset', 'E_CIGA_NITEROI',
                        'observacao', 'e-CIGA: processos antigos (só consulta desde 02/01/2027); nunca recebem documentos do SEI'))))
   where id = v_t and not (settings ? 'sei_numeracao');
  insert into public.tenant_feature_overrides (tenant_id, feature_key, enabled, reason)
  select v_t, f.key, true, 'Município parceiro: plano personalizado sem cobrança com todos os módulos'
    from public.features f
  on conflict (tenant_id, feature_key) do nothing;
  update public.tenant_fiscalizacoes set secretaria_vinculada = 'SMF / FIPO'
   where tenant_id = v_t and tipo_key = 'posturas' and secretaria_vinculada = '';
end $$;

commit;
