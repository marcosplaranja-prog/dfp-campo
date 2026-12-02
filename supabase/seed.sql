-- =====================================================================
-- SEED DE DEMONSTRAÇÃO — "Município de Demonstração" (id: demo)
-- SOMENTE para o protótipo (supabase db reset local, ou um projeto Supabase só de demonstração).
-- NUNCA rode no banco de uma prefeitura: cria logins com senha conhecida.
--
-- Tudo aqui é FICTÍCIO: servidores, matrículas, e-mails (domínio reservado .test), empresas,
-- CNPJs (válidos no dígito, inexistentes na Receita) e endereços. A tabela de valores e a base
-- jurídica de exemplo são as normas PÚBLICAS de Niterói, usadas só como referência realista.
--
-- Logins (senha de todos: Demo-DFP-2026):
--   admin.demo@dfp-demo.test      administrador
--   direcao.demo@dfp-demo.test    diretor(a)
--   coord.demo@dfp-demo.test      coordenador(a) — Licenciamento
--   fiscal.ana@dfp-demo.test      fiscal — Licenciamento
--   fiscal.bruno@dfp-demo.test    fiscal — Publicidade
--   fiscal.carla@dfp-demo.test    fiscal — Noturno e Fim de Semana
-- Para testar o "Primeiro acesso" com código por e-mail, o admin cadastra um e-mail real do testador
-- (o município de demonstração aceita qualquer domínio).
-- =====================================================================
begin;

insert into public.dfp_tenants (id, nome_municipio, uf, sigla_orgao, dominio_email, validation_base_url,
                                fuso_horario, numeracao, identidade, canais, geo_layers, territorio, demonstracao)
values ('demo', 'Município de Demonstração', 'RJ', 'SMF / DFP (demonstração)', null, null,
  'America/Sao_Paulo',
  '{"prefixos": {"AI": "AI", "INT": "INT"}, "digitos": 4, "talao_validade_dias": 45}',
  '{"nome_app": "DFP Campo", "subtitulo": "DEMONSTRAÇÃO • dados fictícios",
    "cor_primaria": "#334155", "cor_secundaria": "#0e7490",
    "nome_prefeitura": "PREFEITURA MUNICIPAL DE DEMONSTRAÇÃO",
    "nome_secretaria": "SECRETARIA MUNICIPAL DE FAZENDA (DEMONSTRAÇÃO)",
    "nome_departamento": "Departamento de Fiscalização de Posturas",
    "sigla_secretaria": "SMF",
    "brasao_url": "",
    "brasao_alt": "Município de Demonstração"}',
  '{"endereco_apresentacao": "Rua Fictícia, 100 — Centro (endereço de demonstração)",
    "email_atendimento": "atendimento@dfp-demo.test",
    "horario_atendimento": "seg. a sex., 9h às 16h (demonstração)", "protocolo_digital": "",
    "prazo_defesa_intimacao": "10", "prazo_pagamento_auto": "30", "prazo_recurso_auto": "30",
    "url_tabela_valores": ""}',
  '{}',
  '{"centro": [-22.88333, -43.10361], "zoom": 13,
    "bairros": ["Centro", "Jardim das Flores", "Vila Nova", "Bairro Alto", "Porto", "Distrito Industrial", "Beira-Mar", "Outro"]}',
  true)
on conflict (id) do update set identidade = excluded.identidade, canais = excluded.canais, territorio = excluded.territorio,
  demonstracao = true, updated_at = now();

insert into public.dfp_coordenacoes (tenant_id, nome, ordem)
select 'demo', c.nome, c.ordem from (values
  ('Direção Geral', 1), ('Inteligência e Atendimento', 2), ('Licenciamento', 3), ('Publicidade', 4),
  ('Permissão de Uso / Solo', 5), ('Noturno e Fim de Semana', 6)
) as c(nome, ordem)
on conflict do nothing;

-- Tabela de valores de exemplo (normas públicas de Niterói, Res. SMF 16/25 e 20/26)
insert into public.dfp_tabela_valores (tenant_id, codigo, faixa, vigencia_inicio, vigencia_fim, valor, norma)
select 'demo', v.codigo, v.faixa, v.vigencia_inicio, v.vigencia_fim, v.valor, v.norma || ' (exemplo)'
  from (values
    ('M0', null::text, date '2026-01-01', date '2026-12-31', 114.30, 'Res. SMF 16/25'), ('M0', null, date '2027-01-01', date '2027-12-31', 119.53, 'Res. SMF 20/26'),
    ('M1', null, date '2026-01-01', date '2026-12-31', 228.62, 'Res. SMF 16/25'), ('M1', null, date '2027-01-01', date '2027-12-31', 239.09, 'Res. SMF 20/26'),
    ('M2', null, date '2026-01-01', date '2026-12-31', 457.25, 'Res. SMF 16/25'), ('M2', null, date '2027-01-01', date '2027-12-31', 478.19, 'Res. SMF 20/26'),
    ('M3', null, date '2026-01-01', date '2026-12-31', 685.91, 'Res. SMF 16/25'), ('M3', null, date '2027-01-01', date '2027-12-31', 717.32, 'Res. SMF 20/26'),
    ('M5', null, date '2026-01-01', date '2026-12-31', 1143.13, 'Res. SMF 16/25'), ('M5', null, date '2027-01-01', date '2027-12-31', 1195.49, 'Res. SMF 20/26'),
    ('M10', null, date '2026-01-01', date '2026-12-31', 2286.32, 'Res. SMF 16/25'), ('M10', null, date '2027-01-01', date '2027-12-31', 2391.03, 'Res. SMF 20/26')
  ) as v(codigo, faixa, vigencia_inicio, vigencia_fim, valor, norma)
on conflict (tenant_id, codigo, vigencia_inicio) do nothing;

-- Servidores fictícios (antes dos logins: o gatilho do Auth só aceita e-mails cadastrados aqui)
insert into public.dfp_servidores (id, tenant_id, nome, matricula, coord, role, email) values
  ('u_demo_admin', 'demo', 'ADMINISTRADOR DEMONSTRAÇÃO', '9.000.000-1', 'Inteligência e Atendimento', 'admin', 'admin.demo@dfp-demo.test'),
  ('u_demo_dir', 'demo', 'DIREÇÃO DEMONSTRAÇÃO', '9.000.000-2', 'Direção Geral', 'diretor', 'direcao.demo@dfp-demo.test'),
  ('u_demo_coord', 'demo', 'COORDENAÇÃO DEMONSTRAÇÃO', '9.000.000-3', 'Licenciamento', 'coordenador', 'coord.demo@dfp-demo.test'),
  ('u_demo_ana', 'demo', 'ANA FICTÍCIA', '9.000.001-0', 'Licenciamento', 'fiscal', 'fiscal.ana@dfp-demo.test'),
  ('u_demo_bruno', 'demo', 'BRUNO FICTÍCIO', '9.000.002-0', 'Publicidade', 'fiscal', 'fiscal.bruno@dfp-demo.test'),
  ('u_demo_carla', 'demo', 'CARLA FICTÍCIA', '9.000.003-0', 'Noturno e Fim de Semana', 'fiscal', 'fiscal.carla@dfp-demo.test')
on conflict (id) do nothing;

-- Logins com senha conhecida (só demonstração). Formato aceito pelo Supabase Auth (GoTrue).
do $$
declare r record; v_uid uuid;
begin
  for r in select s.email from public.dfp_servidores s where s.tenant_id = 'demo' loop
    select u.id into v_uid from auth.users u where lower(u.email) = lower(r.email);
    if v_uid is null then
      v_uid := gen_random_uuid();
      insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
                              raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
                              confirmation_token, recovery_token, email_change_token_new, email_change)
      values ('00000000-0000-0000-0000-000000000000', v_uid, 'authenticated', 'authenticated', r.email,
              extensions.crypt('Demo-DFP-2026', extensions.gen_salt('bf')), now(),
              '{"provider": "email", "providers": ["email"]}', '{}', now(), now(), '', '', '', '');
      insert into auth.identities (id, user_id, provider_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
      values (gen_random_uuid(), v_uid, v_uid::text,
              jsonb_build_object('sub', v_uid::text, 'email', r.email, 'email_verified', true), 'email', now(), now(), now());
    end if;
  end loop;
end $$;

-- Fichas de exemplo (empresas e endereços fictícios)
insert into public.dfp_demandas (id, tenant_id, numero_ficha, status, fiscal_id, fiscal_email, coordenacao, referencia_sei,
                                 razao_social, bairro, cnpj, prazo_limite, validacao_status, payload)
select d.id, 'demo', '', d.status, coalesce(d.fiscal, ''), coalesce(s.email, ''), coalesce(s.coord, 'Inteligência e Atendimento'), d.ref, d.razao, d.bairro,
       regexp_replace(d.cnpj, '[^0-9]', '', 'g'), d.prazo, 'Pendente',
       jsonb_build_object(
         'id', d.id, 'numeroFicha', '', 'status', d.status, 'prioridade', d.prioridade, 'fiscalId', coalesce(d.fiscal, ''), 'coord', coalesce(s.coord, 'Inteligência e Atendimento'),
         'obsCoord', d.orientacao, 'dataCriacao', to_char(now() - make_interval(days => d.dias), 'YYYY-MM-DD'),
         'data', to_char(now() - make_interval(days => d.dias), 'YYYY-MM-DD'), 'horario', '09:00',
         'canal', d.canal, 'tipoAcao', d.tipo_acao, 'referencia', d.ref, 'razaoSocial', d.razao,
         'endereco', d.endereco, 'bairro', d.bairro, 'inscricaoMunicipal', d.im, 'cnpj', d.cnpj,
         'lat', d.lat, 'lng', d.lng, 'geoInfo', 'Endereço fictício (demonstração)',
         'alvara', d.alvara, 'letreiro', d.letreiro, 'letreiroAuth', '', 'modulos', d.modulos, 'modulosAuth', '',
         'faixa', 'Não', 'pta', 'Não', 'restricoes', '', 'irregularidades', d.irregularidades,
         'notificado', false, 'notificadoNum', '', 'intimado', false, 'intimadoNum', '', 'autuado', false, 'autuadoNum', '',
         'recebedor', '', 'relatorio', '', 'docsFiscais', '[]'::jsonb, 'fotos', '[]'::jsonb,
         'validacaoStatus', 'Pendente', 'validacaoParecer', '', 'validacaoData', '', 'validacaoAutor', '', 'prazoLimite', d.prazo)
  from (values
    ('demo_d01', 'Cadastrada', 'u_demo_ana', 'DEM-000000/000101/2026', 'Padaria Pão Fictício Ltda', 'Centro', '90.000.001/0001-29',
      null::date, 'Alta', 'Processo', '1ª Diligência', 'Rua Fictícia das Padarias, 12', '100.001-1', -22.8945, -43.1240,
      'Não', 'Sim', 'Não', '', 'Verificar alvará e letreiro (denúncia de exemplo)', 3),
    ('demo_d02', 'Em atendimento', 'u_demo_ana', 'DEM-000000/000102/2026', 'Bar Esquina Inventada ME', 'Vila Nova', '90.000.002/0001-73',
      (current_date + 10), 'Normal', 'Colab', '1ª Diligência', 'Av. Imaginária, 450', '100.002-2', -22.9031, -43.1102,
      'Sim', 'Não', 'Sim', 'Mesas e cadeiras na calçada sem autorização (exemplo)', 'Conferir permissão de uso do passeio', 6),
    ('demo_d03', 'Cadastrada', 'u_demo_bruno', 'DEM-000000/000103/2026', 'Loja Modelo de Roupas Ltda', 'Jardim das Flores', '90.000.003/0001-18',
      null, 'Normal', 'Processo', '1ª Diligência', 'Rua das Margaridas Fictícias, 88', '100.003-3', -22.9104, -43.0967,
      'Sim', 'Sim', 'Não', '', 'Painel luminoso possivelmente acima do limite (exemplo)', 2),
    ('demo_d04', 'Em atendimento', 'u_demo_bruno', 'Ofício', 'Oficina Exemplo Auto Center', 'Distrito Industrial', '90.000.004/0001-62',
      (current_date + 5), 'Alta', 'Ofício', 'Retorno', 'Estrada Imaginária, km 3', '100.004-4', -22.8812, -43.0855,
      'Não', 'Sim', 'Não', 'Atividade sem alvará (exemplo)', 'Retorno após intimação de exemplo', 15),
    ('demo_d05', 'Cadastrada', 'u_demo_carla', 'DEM-000000/000105/2026', 'Casa de Shows Fictícia Eventos', 'Beira-Mar', '90.000.005/0001-07',
      null, 'Alta', 'Colab', '1ª Diligência', 'Orla Fictícia, 1000', '100.005-5', -22.9178, -43.1189,
      'Sim', 'Não', 'Não', '', 'Reclamação de som alto à noite (exemplo)', 1),
    ('demo_d06', 'Cadastrada', null, 'DEM-000000/000106/2026', 'Mercadinho Demonstração Ltda', 'Porto', '90.000.006/0001-51',
      null, 'Normal', 'Processo', '1ª Diligência', 'Rua do Porto Inventado, 7', '100.006-6', -22.8899, -43.1301,
      '', '', '', '', 'Demanda ainda sem fiscal — distribuir', 0),
    ('demo_d07', 'Cadastrada', null, 'DEM-000000/000107/2026', 'Restaurante Sabor de Mentira', 'Bairro Alto', '90.000.007/0001-04',
      null, 'Normal', 'Colab', '1ª Diligência', 'Ladeira Fictícia, 300', '100.007-7', -22.8987, -43.1050,
      '', '', '', '', 'Demanda ainda sem fiscal — distribuir', 0)
  ) as d(id, status, fiscal, ref, razao, bairro, cnpj, prazo, prioridade, canal, tipo_acao, endereco, im, lat, lng,
         alvara, letreiro, modulos, irregularidades, orientacao, dias)
  left join public.dfp_servidores s on s.id = d.fiscal
on conflict (id) do nothing;

-- Sugestões de pesquisa da aba Leis (um toque). O admin pode trocar em Administração → Leis;
-- esta carga só preenche se ainda estiver vazio (não apaga o que o município já ajustou).
update public.dfp_tenants set sugestoes_legislacao = '{"consulta": ["Quando cabe auto de infração sem intimação prévia?", "Regras para mesas e cadeiras no passeio", "Letreiro ou publicidade sem licença: o que exigir?", "Obra ou ocupação do passeio sem licença"], "multas": ["mesas e cadeiras no passeio sem autorização", "funcionamento sem alvará", "letreiro sem licença", "som acima do limite permitido", "mercadorias expostas no passeio"]}'::jsonb
 where id = 'demo' and sugestoes_legislacao = '{}'::jsonb;

-- Fase 1 (SaaS): a demonstração nasce no plano Personalizado (Sem Cobrança) com todos os módulos (gatilho do banco).
-- Preferências de tela e base jurídica de EXEMPLO (normas públicas do pacote de Niterói, só para demonstrar).
do $$ begin
  if to_regclass('public.tenants') is null then return; end if;
  update public.tenants set settings = jsonb_build_object(
           'canais_denuncia', jsonb_build_array('Processo', 'Colab', 'Fisc. de Ofício', 'Outros'),
           'processo_placeholder', 'Ex.: 000123/2026',
           'base_juridica_url', 'municipios/niteroi-rj/base-juridica.json') || settings
   where slug = 'demo';
end $$;

commit;
