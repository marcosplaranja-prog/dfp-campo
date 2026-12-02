-- =====================================================================
-- DEMONSTRAÇÃO: Niterói/RJ e São Paulo/SP com DADOS FICTÍCIOS (somente o projeto de demonstração).
-- NUNCA rode no banco de uma prefeitura.
--
-- Pré-requisitos: migrations até a Fase 3, municipios/niteroi-rj.sql e a base jurídica de Niterói
-- (scripts/importar-base-juridica.py --municipio niteroi-rj).
--
-- O que faz (idempotente):
--   • Niterói: mantém o pacote público, mas marca como DEMONSTRAÇÃO (marca d'água nos PDFs) e libera
--     qualquer domínio de e-mail — os logins fictícios usam o domínio reservado .test, nunca o da prefeitura.
--   • São Paulo: município de DEMONSTRAÇÃO — tabela de valores FICTÍCIA e SEM base jurídica
--     (carregue pela Central de Legislação, se quiser testar a IA com normas reais).
--   • Servidores, empresas, CNPJs (dígito válido, inexistentes) e endereços FICTÍCIOS.
--   • Os logins nascem com senha aleatória desconhecida: troque depois com a consulta do final do
--     LEIA-ME (senhas aleatórias), que mostra as senhas só no resultado.
-- =====================================================================
begin;

-- ---------------------------------------------------------------- Niterói (demonstração)
update public.dfp_tenants
   set demonstracao = true, dominio_email = null, validation_base_url = null,
       identidade = identidade || '{"subtitulo": "SMF / FIPO • Niterói — DEMONSTRAÇÃO (dados fictícios)"}',
       updated_at = now()
 where id = 'niteroi-rj';

-- ---------------------------------------------------------------- São Paulo (demonstração)
insert into public.dfp_tenants (id, nome_municipio, uf, sigla_orgao, dominio_email, validation_base_url,
                                fuso_horario, numeracao, identidade, canais, geo_layers, territorio, demonstracao)
values ('sao-paulo-sp', 'São Paulo', 'SP', 'Fiscalização de Posturas (demonstração)', null, null,
  'America/Sao_Paulo',
  '{"prefixos": {"AI": "AI", "INT": "INT"}, "digitos": 4, "talao_validade_dias": 45}',
  '{"nome_app": "DFP Campo", "subtitulo": "São Paulo — DEMONSTRAÇÃO (dados fictícios)",
    "cor_primaria": "#1e3a5f", "cor_secundaria": "#c2410c",
    "nome_prefeitura": "MUNICÍPIO DE SÃO PAULO (DEMONSTRAÇÃO)",
    "nome_secretaria": "FISCALIZAÇÃO DE POSTURAS (AMBIENTE DE DEMONSTRAÇÃO)",
    "nome_departamento": "Departamento de Fiscalização de Posturas (fictício)",
    "sigla_secretaria": "DEMO",
    "brasao_url": "",
    "brasao_alt": "São Paulo — demonstração"}',
  '{"endereco_apresentacao": "Rua Fictícia da Demonstração, 100 — Sé (endereço fictício)",
    "email_atendimento": "atendimento@sao-paulo.dfp-demo.test",
    "horario_atendimento": "seg. a sex., 9h às 16h (demonstração)", "protocolo_digital": "",
    "prazo_defesa_intimacao": "10", "prazo_pagamento_auto": "30", "prazo_recurso_auto": "30",
    "url_tabela_valores": ""}',
  '{}',
  '{"centro": [-23.55052, -46.63331], "zoom": 13,
    "bairros": ["Sé", "República", "Bela Vista", "Consolação", "Liberdade", "Pinheiros", "Vila Mariana",
                "Mooca", "Santana", "Lapa", "Butantã", "Itaquera", "Santo Amaro", "Penha", "Outro"]}',
  true)
on conflict (id) do update set identidade = excluded.identidade, canais = excluded.canais,
  territorio = excluded.territorio, demonstracao = true, dominio_email = null, updated_at = now();

insert into public.dfp_coordenacoes (tenant_id, nome, ordem)
select 'sao-paulo-sp', c.nome, c.ordem from (values
  ('Direção Geral', 1), ('Inteligência e Atendimento', 2), ('Licenciamento', 3), ('Publicidade', 4),
  ('Comércio Ambulante', 5), ('Noturno e Fim de Semana', 6)
) as c(nome, ordem)
on conflict do nothing;

-- Tabela de valores FICTÍCIA (não corresponde a nenhuma norma de São Paulo)
insert into public.dfp_tabela_valores (tenant_id, codigo, faixa, vigencia_inicio, vigencia_fim, valor, norma)
select 'sao-paulo-sp', v.codigo, null, date '2026-01-01', date '2027-12-31', v.valor, 'Tabela FICTÍCIA de demonstração'
  from (values ('M0', 150.00), ('M1', 300.00), ('M2', 600.00), ('M3', 900.00), ('M5', 1500.00), ('M10', 3000.00))
       as v(codigo, valor)
on conflict (tenant_id, codigo, vigencia_inicio) do nothing;

update public.dfp_tenants set sugestoes_legislacao = '{"consulta": ["Quando cabe auto de infração sem intimação prévia?", "Mesas e cadeiras no passeio: o que verificar?", "Publicidade sem licença: o que exigir?"]}'::jsonb
 where id = 'sao-paulo-sp' and sugestoes_legislacao = '{}'::jsonb;

do $$ begin
  update public.tenants set ibge_code = coalesce(ibge_code, '3550308'),
         settings = jsonb_build_object(
           'canais_denuncia', jsonb_build_array('Processo', 'Denúncia', 'Fisc. de Ofício', 'Outros'),
           'processo_placeholder', 'Ex.: 0000.2026/0000123-4 (fictício)') || settings
   where slug = 'sao-paulo-sp';
end $$;

-- ---------------------------------------------------------------- Servidores fictícios
insert into public.dfp_servidores (id, tenant_id, nome, matricula, coord, role, email) values
  ('u_nit_admin', 'niteroi-rj', 'ADMINISTRADORA FICTÍCIA NITERÓI', '8.100.000-1', 'Inteligência e Atendimento', 'admin', 'admin@niteroi.dfp-demo.test'),
  ('u_nit_coord', 'niteroi-rj', 'COORDENADOR FICTÍCIO NITERÓI', '8.100.000-2', 'Licenciamento', 'coordenador', 'coord@niteroi.dfp-demo.test'),
  ('u_nit_fiscal1', 'niteroi-rj', 'DANIELA FICTÍCIA', '8.100.001-0', 'Licenciamento', 'fiscal', 'fiscal.daniela@niteroi.dfp-demo.test'),
  ('u_nit_fiscal2', 'niteroi-rj', 'EDUARDO FICTÍCIO', '8.100.002-0', 'Publicidade', 'fiscal', 'fiscal.eduardo@niteroi.dfp-demo.test'),
  ('u_sp_admin', 'sao-paulo-sp', 'ADMINISTRADOR FICTÍCIO SÃO PAULO', '8.200.000-1', 'Inteligência e Atendimento', 'admin', 'admin@sao-paulo.dfp-demo.test'),
  ('u_sp_coord', 'sao-paulo-sp', 'COORDENADORA FICTÍCIA SÃO PAULO', '8.200.000-2', 'Licenciamento', 'coordenador', 'coord@sao-paulo.dfp-demo.test'),
  ('u_sp_fiscal1', 'sao-paulo-sp', 'FERNANDA FICTÍCIA', '8.200.001-0', 'Licenciamento', 'fiscal', 'fiscal.fernanda@sao-paulo.dfp-demo.test'),
  ('u_sp_fiscal2', 'sao-paulo-sp', 'GUSTAVO FICTÍCIO', '8.200.002-0', 'Comércio Ambulante', 'fiscal', 'fiscal.gustavo@sao-paulo.dfp-demo.test')
on conflict (id) do nothing;

-- Logins (senha aleatória desconhecida; troque com a consulta de senhas aleatórias)
do $$
declare r record; v_uid uuid;
begin
  for r in select s.email from public.dfp_servidores s
            where s.id like any (array['u_nit_%', 'u_sp_%']) and s.email like '%.dfp-demo.test' loop
    select u.id into v_uid from auth.users u where lower(u.email) = lower(r.email);
    if v_uid is null then
      v_uid := gen_random_uuid();
      insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
                              raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
                              confirmation_token, recovery_token, email_change_token_new, email_change)
      values ('00000000-0000-0000-0000-000000000000', v_uid, 'authenticated', 'authenticated', r.email,
              extensions.crypt(encode(extensions.gen_random_bytes(24), 'hex'), extensions.gen_salt('bf')), now(),
              '{"provider": "email", "providers": ["email"]}', '{}', now(), now(), '', '', '', '');
      insert into auth.identities (id, user_id, provider_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
      values (gen_random_uuid(), v_uid, v_uid::text,
              jsonb_build_object('sub', v_uid::text, 'email', r.email, 'email_verified', true), 'email', now(), now(), now());
    end if;
  end loop;
end $$;

-- ---------------------------------------------------------------- Fichas fictícias
insert into public.dfp_demandas (id, tenant_id, numero_ficha, status, fiscal_id, fiscal_email, coordenacao, referencia_sei,
                                 razao_social, bairro, cnpj, prazo_limite, validacao_status, payload)
select d.id, d.tenant, '', d.status, coalesce(d.fiscal, ''), coalesce(s.email, ''), coalesce(s.coord, 'Inteligência e Atendimento'), d.ref, d.razao, d.bairro,
       regexp_replace(d.cnpj, '[^0-9]', '', 'g'), null, 'Pendente',
       jsonb_build_object(
         'id', d.id, 'numeroFicha', '', 'status', d.status, 'prioridade', d.prioridade, 'fiscalId', coalesce(d.fiscal, ''), 'coord', coalesce(s.coord, 'Inteligência e Atendimento'),
         'obsCoord', d.orientacao, 'dataCriacao', to_char(now() - make_interval(days => d.dias), 'YYYY-MM-DD'),
         'data', to_char(now() - make_interval(days => d.dias), 'YYYY-MM-DD'), 'horario', '09:00',
         'canal', d.canal, 'tipoAcao', '1ª Diligência', 'referencia', d.ref, 'razaoSocial', d.razao,
         'endereco', d.endereco, 'bairro', d.bairro, 'inscricaoMunicipal', d.im, 'cnpj', d.cnpj,
         'lat', d.lat, 'lng', d.lng, 'geoInfo', 'Endereço fictício (demonstração)',
         'alvara', '', 'letreiro', '', 'letreiroAuth', '', 'modulos', '', 'modulosAuth', '',
         'faixa', 'Não', 'pta', 'Não', 'restricoes', '', 'irregularidades', '',
         'notificado', false, 'notificadoNum', '', 'intimado', false, 'intimadoNum', '', 'autuado', false, 'autuadoNum', '',
         'recebedor', '', 'relatorio', '', 'docsFiscais', '[]'::jsonb, 'fotos', '[]'::jsonb,
         'validacaoStatus', 'Pendente', 'validacaoParecer', '', 'validacaoData', '', 'validacaoAutor', '', 'prazoLimite', '')
  from (values
    ('nit_demo_01', 'niteroi-rj', 'Cadastrada', 'u_nit_fiscal1', 'NIT-000000/000201/2026 (fictício)', 'Café Exemplo de Icaraí Ltda', 'Icaraí', '91.000.001/0001-91',
      'Alta', 'Processo', 'Rua Fictícia do Café, 10', '200.001-1', -22.9050, -43.1100, 'Verificar alvará e mesas no passeio (exemplo)', 2),
    ('nit_demo_02', 'niteroi-rj', 'Cadastrada', 'u_nit_fiscal1', 'Colab #00001 (fictício)', 'Bar Imaginário do Ingá ME', 'Ingá', '91.000.002/0001-36',
      'Normal', 'Colab', 'Av. Inventada, 200', '200.002-2', -22.9020, -43.1250, 'Som alto à noite (denúncia de exemplo)', 1),
    ('nit_demo_03', 'niteroi-rj', 'Cadastrada', 'u_nit_fiscal2', 'NIT-000000/000203/2026 (fictício)', 'Loja Modelo Santa Rosa Ltda', 'Santa Rosa', '91.000.003/0001-80',
      'Normal', 'Processo', 'Rua das Placas Fictícias, 33', '200.003-3', -22.9000, -43.1000, 'Letreiro sem licença (exemplo)', 4),
    ('nit_demo_04', 'niteroi-rj', 'Cadastrada', null, 'NIT-000000/000204/2026 (fictício)', 'Mercearia Demonstração do Centro', 'Centro', '91.000.004/0001-25',
      'Normal', 'Processo', 'Rua do Exemplo, 7', '200.004-4', -22.8930, -43.1230, 'Demanda ainda sem fiscal — distribuir', 0),
    ('sp_demo_01', 'sao-paulo-sp', 'Cadastrada', 'u_sp_fiscal1', '0000.2026/0000101-1 (fictício)', 'Lanchonete Exemplo da República Ltda', 'República', '92.000.001/0001-54',
      'Alta', 'Processo', 'Rua Fictícia da República, 50', '300.001-1', -23.5430, -46.6420, 'Mesas e cadeiras na calçada sem autorização (exemplo)', 2),
    ('sp_demo_02', 'sao-paulo-sp', 'Cadastrada', 'u_sp_fiscal1', 'Denúncia 0001 (fictício)', 'Bar Inventado de Pinheiros ME', 'Pinheiros', '92.000.002/0001-07',
      'Normal', 'Denúncia', 'Rua Imaginária de Pinheiros, 300', '300.002-2', -23.5670, -46.6920, 'Som alto e funcionamento fora do horário (exemplo)', 1),
    ('sp_demo_03', 'sao-paulo-sp', 'Cadastrada', 'u_sp_fiscal2', '0000.2026/0000103-3 (fictício)', 'Banca Modelo da Liberdade', 'Liberdade', '92.000.003/0001-43',
      'Normal', 'Fisc. de Ofício', 'Praça Fictícia, s/n', '300.003-3', -23.5580, -46.6350, 'Comércio no passeio sem permissão (exemplo)', 3),
    ('sp_demo_04', 'sao-paulo-sp', 'Cadastrada', null, '0000.2026/0000104-4 (fictício)', 'Oficina Demonstração da Mooca', 'Mooca', '92.000.004/0001-98',
      'Normal', 'Processo', 'Rua do Exemplo da Mooca, 90', '300.004-4', -23.5500, -46.5990, 'Demanda ainda sem fiscal — distribuir', 0)
  ) as d(id, tenant, status, fiscal, ref, razao, bairro, cnpj, prioridade, canal, endereco, im, lat, lng, orientacao, dias)
  left join public.dfp_servidores s on s.id = d.fiscal
on conflict (id) do nothing;

commit;
