-- V4: coordenador grava (REST direto) demanda distribuída a um fiscal que não existe e a um fiscal de OUTRO município
begin; set local role authenticated; select set_config('request.jwt.claim.sub','22222222-2222-2222-2222-222222222222',true) \gset x
insert into public.dfp_demandas (id, tenant_id, fiscal_id, coordenacao, status, payload) values
  ('v4_orfa_1', 'niteroi-rj', 'fiscal_que_nao_existe', 'Licenciamento', 'Cadastrada', '{}'),
  ('v4_orfa_2', 'niteroi-rj', 'm_fis', 'Licenciamento', 'Cadastrada', '{}')
returning id, fiscal_id, fiscalizacao_tipo_key;
rollback;
