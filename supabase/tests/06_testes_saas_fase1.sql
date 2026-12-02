-- =====================================================================
-- Testes da FASE 1 (SaaS) — planos, módulos com precedência fail-closed, Niterói no plano Personalizado
-- (Sem Cobrança), avaliação vencida/suspensão, painel da plataforma, multi-fiscalizações, legislação
-- municipal (upload, aprovação, busca textual, isolamento) e trilha comercial imutável. Roda depois de 05.
-- =====================================================================
\set ON_ERROR_STOP 1
\set uid_admin '11111111-1111-1111-1111-111111111111'
\set uid_coord '22222222-2222-2222-2222-222222222222'
\set uid_fa    '33333333-3333-3333-3333-333333333333'
\set uid_m_adm '66666666-6666-6666-6666-666666666666'
\set uid_m_fis '77777777-7777-7777-7777-777777777777'
\set uid_plat  '99999999-9999-9999-9999-999999999999'

reset role;
select set_config('request.jwt.claim.sub', '', false);

-- ---------------------------------------------------------------- 1. Catálogo
do $$ begin
  if (select count(*) from public.plans) <> 4 or (select count(*) from public.features where key not in ('integracao_ecidade', 'integracao_sei')) <> 12 then raise exception 'FALHOU: catálogo'; end if;
  if (select count(*) from public.plan_features where plan_id = 'essencial') <> 1
     or (select count(*) from public.plan_features where plan_id = 'gestao') <> 5
     or (select count(*) from public.plan_features where plan_id = 'enterprise' and feature_key not in ('integracao_ecidade', 'integracao_sei')) <> 10
     or exists (select 1 from public.plan_features where plan_id = 'personalizado_cortesia') then raise exception 'FALHOU: matriz dos planos'; end if;
  if exists (select 1 from public.plan_features pf join public.features f on f.key = pf.feature_key where f.category = 'addon') then
    raise exception 'FALHOU: add-on dentro de plano'; end if;
  if (select is_billable from public.plans where id = 'personalizado_cortesia') or not (select is_customizable from public.plans where id = 'personalizado_cortesia') then
    raise exception 'FALHOU: plano Sem Cobrança'; end if;
  if (select status from public.fiscalizacao_tipos where key = 'tributos') <> 'a_desenvolver'
     or (select count(*) from public.fiscalizacao_tipos where status = 'disponivel') <> 4
     or (select key from public.fiscalizacao_tipos where is_default) <> 'posturas' then raise exception 'FALHOU: tipos de fiscalização'; end if;
  raise notice 'ok: 4 planos (Essencial 1, Gestão 5, Enterprise 10 módulos; Personalizado só por overrides), 2 add-ons fora dos planos, 5 fiscalizações (Tributos a desenvolver)';
end $$;

-- ---------------------------------------------------------------- 2. Niterói: Personalizado (Sem Cobrança) com tudo
do $$ declare v uuid := (select id from public.tenants where slug = 'niteroi-rj'); f record; begin
  if (select plan_id from public.tenants where id = v) <> 'personalizado_cortesia' or (select status from public.tenants where id = v) <> 'active'
     or (select ibge_code from public.tenants where id = v) <> '3303302' then raise exception 'FALHOU: Niterói no plano personalizado'; end if;
  for f in select key from public.features loop
    if not coalesce((app.modulo_efetivo(v, f.key)->>'enabled')::boolean, false) or app.modulo_efetivo(v, f.key)->>'origem' <> 'personalizado' then
      raise exception 'FALHOU: módulo % não liberado para Niterói', f.key; end if;
  end loop;
  if not exists (select 1 from public.tenant_fiscalizacoes where tenant_id = v and tipo_key = 'posturas' and ativo and secretaria_vinculada = 'SMF / FIPO') then
    raise exception 'FALHOU: Posturas ativa em Niterói'; end if;
  if (select settings->>'base_juridica_url' from public.tenants where id = v) is null then raise exception 'FALHOU: settings do município'; end if;
  raise notice 'ok: Niterói = Personalizado (Sem Cobrança), ativo, IBGE 3303302, os 12 módulos liberados (origem Personalizado), Posturas ativa';
end $$;

-- ---------------------------------------------------------------- 3. Município novo nasce no Essencial em avaliação
do $$ declare v uuid := (select id from public.tenants where slug = 'manaus-am'); begin
  if v is null then raise exception 'FALHOU: Manaus sem tenant comercial'; end if;
  if (select plan_id from public.tenants where id = v) <> 'essencial' or (select status from public.tenants where id = v) <> 'trial'
     or (select trial_ends_at from public.tenants where id = v) not between now() + interval '29 days' and now() + interval '31 days' then
    raise exception 'FALHOU: Manaus deveria estar no Essencial em avaliação de 30 dias'; end if;
  if not public.tenant_has_feature(v, 'campo_core') or public.tenant_has_feature(v, 'painel_gestor') or public.tenant_has_feature(v, 'api_webhooks') then
    raise exception 'FALHOU: módulos do Essencial'; end if;
  if (select count(*) from public.tenant_fiscalizacoes where tenant_id = v and ativo) <> 1 then raise exception 'FALHOU: Posturas automática'; end if;
  if (select role from public.tenant_users where user_id = '66666666-6666-6666-6666-666666666666') <> 'admin_municipio'
     or (select tenant_id from public.tenant_users where user_id = '77777777-7777-7777-7777-777777777777') <> v then raise exception 'FALHOU: usuários sincronizados'; end if;
  raise notice 'ok: município novo nasce no Essencial, avaliação de 30 dias, só o núcleo de campo, Posturas ativa e usuários sincronizados (admin → admin_municipio)';
end $$;
insert into public.dfp_tenants (id, nome_municipio, uf, sigla_orgao, demonstracao) values ('demo-teste', 'Cidade Demonstração', 'SP', 'DEMO', true);
do $$ declare v uuid := (select id from public.tenants where slug = 'demo-teste'); begin
  if (select plan_id from public.tenants where id = v) <> 'personalizado_cortesia'
     or (select count(*) from public.tenant_feature_overrides where tenant_id = v and enabled) <> (select count(*) from public.features) then raise exception 'FALHOU: demonstração com todos os módulos'; end if;
  update public.dfp_tenants set nome_municipio = 'Cidade Demonstração II' where id = 'demo-teste';
  if (select name from public.tenants where id = v) <> 'Cidade Demonstração II' then raise exception 'FALHOU: nome sincronizado'; end if;
  raise notice 'ok: ambiente de demonstração nasce com todos os módulos; nome do município fica sincronizado';
end $$;

-- ---------------------------------------------------------------- 4. Precedência: status → override vigente → plano → false
do $$ declare v uuid := (select id from public.tenants where slug = 'manaus-am'); begin
  insert into public.tenant_feature_overrides (tenant_id, feature_key, enabled, reason, expires_at)
  values (v, 'painel_gestor', true, 'Degustação do painel por 7 dias', now() + interval '7 days');
  if app.modulo_efetivo(v, 'painel_gestor')->>'origem' <> 'personalizado' or not public.tenant_has_feature(v, 'painel_gestor') then raise exception 'FALHOU: override liga'; end if;
  insert into public.tenant_feature_overrides (tenant_id, feature_key, enabled, reason) values (v, 'campo_core', false, 'Bloqueio de teste do núcleo');
  if public.tenant_has_feature(v, 'campo_core') then raise exception 'FALHOU: override desliga módulo do plano'; end if;
  delete from public.tenant_feature_overrides where tenant_id = v and feature_key = 'campo_core';
  -- override vencido deixa de valer (o gatilho impede gravar vencido; aqui o tempo "passa")
  set local session_replication_role = replica;
  update public.tenant_feature_overrides set expires_at = now() - interval '1 minute' where tenant_id = v and feature_key = 'painel_gestor';
  set local session_replication_role = origin;
  if public.tenant_has_feature(v, 'painel_gestor') or app.modulo_efetivo(v, 'painel_gestor')->>'origem' <> 'fora_do_plano' then raise exception 'FALHOU: override vencido'; end if;
  if public.tenant_has_feature(v, 'modulo_que_nao_existe') then raise exception 'FALHOU: módulo inexistente'; end if;
  raise notice 'ok: override vigente liga/desliga acima do plano; override vencido e módulo inexistente = desligado';
end $$;
select teste.deve_falhar($q$insert into public.tenant_feature_overrides (tenant_id, feature_key, enabled, reason, expires_at) select id, 'contencioso', true, 'teste', now() - interval '1 day' from public.tenants where slug = 'manaus-am'$q$, 'expiração');

-- avaliação vencida e suspensão desligam tudo, inclusive as operações (fail-closed)
update public.tenants set trial_ends_at = now() - interval '1 hour' where slug = 'manaus-am';
select set_config('request.jwt.claim.sub', :'uid_m_fis', false);
set role authenticated;
do $$ begin
  if public.current_tenant_has_feature('campo_core') then raise exception 'FALHOU: avaliação vencida ainda opera'; end if;
  if (public.get_my_entitlements()->'tenant'->>'ativo')::boolean then raise exception 'FALHOU: direitos com avaliação vencida'; end if;
  raise notice 'ok: avaliação vencida desliga todos os módulos; o app ainda lê os direitos para avisar o usuário';
end $$;
select teste.deve_falhar($q$select public.dfp_meu_perfil()$q$, 'sem contrato ativo');
select teste.deve_falhar($q$select public.dfp_salvar_demanda('{"id":"d_man_x","fiscalId":"m_fis","status":"Cadastrada"}'::jsonb)$q$, 'sem contrato ativo');
reset role;
update public.tenants set status = 'suspended', trial_ends_at = now() + interval '10 days' where slug = 'manaus-am';
select set_config('request.jwt.claim.sub', :'uid_m_adm', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_meu_perfil()$q$, 'sem contrato ativo');
do $$ begin
  if exists (select 1 from public.dfp_demandas) or exists (select 1 from public.dfp_documentos) then raise exception 'FALHOU: município suspenso lê fichas'; end if;
  raise notice 'ok: município suspenso não lê fichas nem documentos (política restritiva por módulo)';
end $$;
reset role;
update public.tenants set status = 'trial' where slug = 'manaus-am';
select set_config('request.jwt.claim.sub', :'uid_m_fis', false);
set role authenticated;
do $$ begin
  perform public.dfp_meu_perfil();
  if not public.current_tenant_has_feature('campo_core') then raise exception 'FALHOU: reativação'; end if;
  raise notice 'ok: reativado o contrato, o município volta a operar';
end $$;
reset role;

-- ---------------------------------------------------------------- 5. Quem pode ver e mudar o comercial
select set_config('request.jwt.claim.sub', :'uid_admin', false);   -- admin de Niterói (não é da plataforma)
set role authenticated;
do $$ declare e jsonb := public.get_my_entitlements(); begin
  if (e->>'is_platform_admin')::boolean or e->>'role' <> 'admin_municipio' or e->'tenant'->>'slug' <> 'niteroi-rj'
     or e->'tenant'->>'plan_id' <> 'personalizado_cortesia' or (e->'tenant'->>'is_billable')::boolean
     or not (e->'features'->'contencioso'->>'enabled')::boolean or jsonb_array_length(e->'fiscalizacoes') < 1 then
    raise exception 'FALHOU: direitos do admin municipal: %', e; end if;
  if exists (select 1 from public.plans) or exists (select 1 from public.tenants) or exists (select 1 from public.tenant_feature_overrides)
     or exists (select 1 from public.feature_audit_log) then raise exception 'FALHOU: admin municipal vê tabelas comerciais'; end if;
  update public.tenants set plan_id = 'enterprise';
  if public.tenant_has_feature((select t.id from public.tenants t where t.slug = 'manaus-am'), 'campo_core') then raise exception 'FALHOU: consulta de outro município'; end if;
  raise notice 'ok: admin municipal lê só os próprios direitos (get_my_entitlements); não vê nem altera plano, módulos ou trilha';
end $$;
select teste.deve_falhar($q$select * from public.platform_admins$q$, 'permission denied');
select teste.deve_falhar($q$insert into public.platform_admins values ('11111111-1111-1111-1111-111111111111')$q$, 'permission denied');
select teste.deve_falhar($q$select public.plataforma_municipios()$q$, 'exclusivo');
select teste.deve_falhar($q$insert into public.tenant_feature_overrides (tenant_id, feature_key, enabled, reason) values (public.get_my_tenant_id(), 'api_webhooks', true, 'quero de graça')$q$, 'row-level security');
select teste.deve_falhar($q$select public.dfp_srv_tem_modulo('niteroi-rj', 'campo_core')$q$, 'permission denied');
reset role;
do $$ begin
  if (select plan_id from public.tenants where slug = 'niteroi-rj') <> 'personalizado_cortesia' then raise exception 'FALHOU: plano alterado por admin municipal'; end if;
end $$;
set role anon;
select teste.deve_falhar($q$select public.get_my_entitlements()$q$, 'permission denied');
select teste.deve_falhar($q$select * from public.tenant_leis$q$, 'permission denied');
reset role;
set role service_role;
do $$ begin
  if not public.dfp_srv_tem_modulo('niteroi-rj', 'ia_enquadramento') or public.dfp_srv_tem_modulo('manaus-am', 'ia_enquadramento')
     or public.dfp_srv_tem_modulo('nao-existe', 'campo_core') then raise exception 'FALHOU: checagem das Edge Functions'; end if;
  raise notice 'ok: Edge Functions (service_role) conferem o módulo pelo município; município inexistente = desligado';
end $$;
reset role;

-- administrador da plataforma (cadastrado só por SQL/service_role)
insert into public.platform_admins (user_id) values (:'uid_plat') on conflict do nothing;
select set_config('request.jwt.claim.sub', :'uid_plat', false);
set role authenticated;
do $$ declare l jsonb; m jsonb; v uuid; begin
  if not public.is_platform_admin() then raise exception 'FALHOU: is_platform_admin'; end if;
  l := public.plataforma_municipios();
  if jsonb_array_length(l) < 3 or not exists (select 1 from jsonb_array_elements(l) x where x->>'slug' = 'niteroi-rj' and not (x->>'is_billable')::boolean) then
    raise exception 'FALHOU: lista de municípios: %', l; end if;
  v := (select id from public.tenants where slug = 'manaus-am');
  update public.tenants set plan_id = 'gestao', status = 'active', trial_ends_at = null where id = v;
  if not public.tenant_has_feature(v, 'painel_gestor') or public.tenant_has_feature(v, 'contencioso') then raise exception 'FALHOU: troca de plano'; end if;
  insert into public.tenant_feature_overrides (tenant_id, feature_key, enabled, reason, expires_at)
  values (v, 'apreensao_deposito', true, 'Add-on contratado: apreensão e depósito', now() + interval '1 year');
  m := public.plataforma_modulos(v);
  if not exists (select 1 from jsonb_array_elements(m) x where x->>'key' = 'apreensao_deposito' and x->'efetivo'->>'origem' = 'personalizado')
     or not exists (select 1 from jsonb_array_elements(m) x where x->>'key' = 'painel_gestor' and (x->>'no_plano')::boolean and x->'efetivo'->>'origem' = 'plano') then
    raise exception 'FALHOU: matriz de módulos do painel: %', m; end if;
  if (select updated_by from public.tenant_feature_overrides where tenant_id = v and feature_key = 'apreensao_deposito') <> '99999999-9999-9999-9999-999999999999' then
    raise exception 'FALHOU: autor do override'; end if;
  raise notice 'ok: plataforma lista municípios (Sem Cobrança destacado), troca plano, contrata add-on com validade e vê a origem de cada módulo';
end $$;
select teste.deve_falhar($q$insert into public.tenant_feature_overrides (tenant_id, feature_key, enabled, reason) select id, 'contencioso', true, 'ok' from public.tenants where slug = 'manaus-am'$q$, 'justificativa');
reset role;

-- ---------------------------------------------------------------- 6. Multi-fiscalizações
select set_config('request.jwt.claim.sub', :'uid_plat', false);
set role authenticated;
-- Manaus (Gestão) não tem multi_fiscalizacoes: uma segunda ativa é recusada; desativada pode
select teste.deve_falhar($q$insert into public.tenant_fiscalizacoes (tenant_id, tipo_key, nome_exibicao) select id, 'obras', '' from public.tenants where slug = 'manaus-am'$q$, 'Multi-Fiscalizações');
select teste.deve_falhar($q$insert into public.tenant_fiscalizacoes (tenant_id, tipo_key, nome_exibicao, ativo) select id, 'tributos', '', true from public.tenants where slug = 'niteroi-rj'$q$, 'a desenvolver');
select teste.deve_falhar($q$update public.tenant_fiscalizacoes set ativo = false where tipo_key = 'posturas' and tenant_id = (select id from public.tenants where slug = 'manaus-am')$q$, 'pelo menos uma');
do $$ declare n uuid := (select id from public.tenants where slug = 'niteroi-rj'); m uuid := (select id from public.tenants where slug = 'manaus-am'); begin
  insert into public.tenant_fiscalizacoes (tenant_id, tipo_key, nome_exibicao, ativo) values (m, 'obras', '', false);
  insert into public.tenant_fiscalizacoes (tenant_id, tipo_key, nome_exibicao, secretaria_vinculada) values
    (n, 'obras', 'Fiscalização de Obras e Edificações', 'SEURB'), (n, 'meio_ambiente', '', 'SMARHS');
  insert into public.tenant_fiscalizacoes (tenant_id, tipo_key, nome_exibicao, ativo) values (n, 'tributos', '', false);
  if (select count(*) from public.tenant_fiscalizacoes where tenant_id = n and ativo) <> 3 then raise exception 'FALHOU: Niterói com 3 fiscalizações'; end if;
  if (select nome_exibicao from public.tenant_fiscalizacoes where tenant_id = n and tipo_key = 'meio_ambiente') <> 'Fiscalização de Meio Ambiente' then
    raise exception 'FALHOU: nome padrão da fiscalização'; end if;
  update public.tenant_fiscalizacoes set ativo = false where tenant_id = n and tipo_key = 'meio_ambiente';
  raise notice 'ok: Niterói (com o módulo) ativa Obras e Meio Ambiente; Manaus só cadastra desativada; Tributos entra preparada e desativada';
end $$;
reset role;

-- ---------------------------------------------------------------- 7. Trilha comercial imutável
do $$ declare n integer; begin
  if not exists (select 1 from public.feature_audit_log where evento = 'PLANO_ALTERADO' and alvo = 'manaus-am' and depois->>'plan_id' = 'gestao' and ator = '99999999-9999-9999-9999-999999999999')
     or not exists (select 1 from public.feature_audit_log where evento = 'MODULO_PERSONALIZADO' and alvo = 'apreensao_deposito' and motivo like 'Add-on%')
     or not exists (select 1 from public.feature_audit_log where evento = 'FISCALIZACAO_ADICIONADA' and alvo = 'obras')
     or not exists (select 1 from public.feature_audit_log where evento = 'FISCALIZACAO_DESATIVADA' and alvo = 'meio_ambiente')
     or not exists (select 1 from public.feature_audit_log where evento = 'STATUS_ALTERADO' and depois->>'status' = 'suspended')
     or not exists (select 1 from public.feature_audit_log where evento = 'MODULO_PERSONALIZACAO_REMOVIDA' and alvo = 'campo_core') then
    raise exception 'FALHOU: eventos da trilha comercial'; end if;
  select count(*) into n from public.feature_audit_log where hash_sha256 !~ '^[0-9a-f]{64}$';
  if n > 0 then raise exception 'FALHOU: hash da trilha'; end if;
  raise notice 'ok: plano, status, módulos personalizados e fiscalizações ficam na trilha comercial (com autor e hash encadeado)';
end $$;
select teste.deve_falhar($q$update public.feature_audit_log set motivo = 'apagar rastro'$q$, 'append-only');
select teste.deve_falhar($q$delete from public.feature_audit_log$q$, 'append-only');

-- ---------------------------------------------------------------- 8. Legislação municipal
select id as nit_id from public.tenants where slug = 'niteroi-rj' \gset
select set_config('request.jwt.claim.sub', :'uid_admin', false);   -- admin de Niterói
set role authenticated;
do $$ declare n uuid := public.get_my_tenant_id(); l uuid; l2 uuid; begin
  insert into public.tenant_leis (tenant_id, escopo, titulo, numero_lei, ano, origem, texto_extraido, sha256_hash, arquivo_url)
  values (n, 'geral_municipio', 'Código de Posturas (teste)', '9999', 2020, 'upload_manual', 'Art. 1º Fica proibido obstruir a calçada.', repeat('a', 64),
          'niteroi-rj/leis/codigo-teste.pdf') returning id into l;
  if (select criado_por from public.tenant_leis where id = l) <> '11111111-1111-1111-1111-111111111111' then raise exception 'FALHOU: autor da lei'; end if;
  insert into public.tenant_lei_dispositivos (lei_id, tipo, rotulo, texto, ordem, fiscalizacoes_relacionadas, admite_intimacao_previa, prazo_padrao_dias, penalidade_base, palavras_chave, classificado_por)
  values (l, 'artigo', 'Art. 1º', 'Fica proibido obstruir a calçada com mesas, cadeiras ou mercadorias.', 1, '{posturas}', true, 10, 'M2', '{calçada,passeio}', 'heuristica'),
         (l, 'artigo', 'Art. 2º', 'A obra sem licença será embargada.', 2, '{obras}', false, null, 'M5', '{obra,licença}', 'heuristica');
  if (select tenant_id from public.tenant_lei_dispositivos where lei_id = l and rotulo = 'Art. 1º') <> n then raise exception 'FALHOU: município do dispositivo'; end if;
  if (select count(*) from public.tenant_lei_dispositivos where busca @@ plainto_tsquery('portuguese', 'calçadas mercadoria')) <> 1 then raise exception 'FALHOU: busca textual'; end if;
  insert into public.tenant_leis (tenant_id, escopo, fiscalizacao_tipo_key, titulo, numero_lei, ano, origem, status_validacao)
  values (n, 'especifica_fiscalizacao', 'obras', 'Código de Obras (sugerido pela busca)', '1234', 2019, 'busca_automatica', 'pendente_revisao') returning id into l2;
  update public.tenant_leis set status_validacao = 'ativa' where id = l;
  update public.tenant_lei_dispositivos set status_validacao = 'ativo' where lei_id = l and rotulo = 'Art. 1º';
  if (select aprovado_por from public.tenant_leis where id = l) is null or (select aprovado_em from public.tenant_leis where id = l) is null then raise exception 'FALHOU: aprovação registrada'; end if;
  raise notice 'ok: admin envia lei geral e específica, dispositivos ganham busca textual, aprovação registra autor e data';
end $$;
select teste.deve_falhar($q$insert into public.tenant_leis (tenant_id, escopo, titulo, origem, sha256_hash) values (public.get_my_tenant_id(), 'geral_municipio', 'Cópia do mesmo PDF', 'upload_manual', repeat('a', 64))$q$, 'duplicate key');
select teste.deve_falhar($q$insert into public.tenant_leis (tenant_id, escopo, titulo, origem) values (public.get_my_tenant_id(), 'especifica_fiscalizacao', 'Sem fiscalização', 'upload_manual')$q$, 'check constraint');
do $$ begin
  delete from public.tenant_leis where status_validacao = 'ativa';   -- política: lei aprovada não se apaga (revoga-se)
  if not exists (select 1 from public.tenant_leis where status_validacao = 'ativa') then raise exception 'FALHOU: lei aprovada apagada'; end if;
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fa', false);   -- fiscal de Niterói
set role authenticated;
do $$ begin
  if (select count(*) from public.tenant_leis) <> 1 or (select count(*) from public.tenant_lei_dispositivos) <> 1 then
    raise exception 'FALHOU: fiscal deveria ver só a lei e o dispositivo aprovados'; end if;
  raise notice 'ok: fiscal vê só o que foi aprovado (pendentes ficam na fila do admin)';
end $$;
select teste.deve_falhar($q$insert into public.tenant_leis (tenant_id, escopo, titulo, origem) values (public.get_my_tenant_id(), 'geral_municipio', 'Lei do fiscal', 'upload_manual')$q$, 'apenas administradores');
do $$ begin
  update public.tenant_lei_dispositivos set penalidade_base = 'M0';   -- RLS: 0 linhas para o fiscal
  update public.tenant_leis set status_validacao = 'revogada';
  if exists (select 1 from public.tenant_lei_dispositivos where penalidade_base = 'M0') or not exists (select 1 from public.tenant_leis where status_validacao = 'ativa') then
    raise exception 'FALHOU: fiscal alterou legislação'; end if;
  raise notice 'ok: fiscal não altera nem revoga legislação';
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_m_adm', false);   -- admin de Manaus
set role authenticated;
do $$ begin
  if exists (select 1 from public.tenant_leis) or exists (select 1 from public.tenant_lei_dispositivos) then raise exception 'FALHOU: Manaus vê leis de Niterói'; end if;
  raise notice 'ok: leis de um município não aparecem para outro';
end $$;
select teste.deve_falhar(format($q$insert into public.tenant_leis (tenant_id, escopo, titulo, origem) values (%L, 'geral_municipio', 'Invasão', 'upload_manual')$q$, :'nit_id'), 'apenas administradores');
reset role;

-- arquivos das leis: pasta do município; só admin envia
reset role;
insert into storage.objects (bucket_id, name, owner_id) values ('dfp-leis', 'niteroi-rj/leis/codigo-teste.pdf', :'uid_admin') on conflict do nothing;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$insert into storage.objects (bucket_id, name) values ('dfp-leis', 'niteroi-rj/leis/do-fiscal.pdf')$q$, 'row-level security');
do $$ begin
  if not exists (select 1 from storage.objects where bucket_id = 'dfp-leis') then raise exception 'FALHOU: fiscal lê lei do município'; end if;
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_m_adm', false);
set role authenticated;
select teste.deve_falhar($q$insert into storage.objects (bucket_id, name) values ('dfp-leis', 'niteroi-rj/leis/invasao.pdf')$q$, 'row-level security');
do $$ begin
  if exists (select 1 from storage.objects where bucket_id = 'dfp-leis') then raise exception 'FALHOU: Manaus lê arquivos de leis de Niterói'; end if;
  insert into storage.objects (bucket_id, name) values ('dfp-leis', 'manaus-am/leis/codigo-manaus.pdf');
  raise notice 'ok: arquivos de leis ficam na pasta do município; só o admin envia; outro município não lê';
end $$;
reset role;

-- ---------------------------------------------------------------- 9. Usuários e sandbox
do $$ begin
  update public.dfp_servidores set ativo = false where id = 'm_fis';
  if (select active from public.tenant_users where user_id = '77777777-7777-7777-7777-777777777777') then raise exception 'FALHOU: desativação sincronizada'; end if;
  update public.dfp_servidores set ativo = true where id = 'm_fis';
  if exists (select 1 from public.tenant_users where is_sandbox) then raise exception 'FALHOU: sandbox padrão'; end if;
  raise notice 'ok: desativar servidor desativa o usuário comercial; ninguém nasce em sandbox';
end $$;
delete from public.platform_admins where user_id = :'uid_plat';
select set_config('request.jwt.claim.sub', '', false);
