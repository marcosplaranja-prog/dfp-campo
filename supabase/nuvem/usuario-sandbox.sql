-- =====================================================================
-- USUÁRIO DE TESTES (SANDBOX) — Fase 2. Rode no SQL Editor DEPOIS das migrações (inclui a da Fase 2).
-- Cria/atualiza o login curto do ambiente de testes de um município: o app aceita "mplaranja" (sem domínio)
-- e resolve para mplaranja@sandbox.dfp-campo.test. Papel fiscal, is_sandbox = true.
-- O banco BLOQUEIA qualquer gravação, leitura de dados operacionais/pessoais e uso do armazenamento por esse
-- usuário; o app simula tudo no aparelho (barra "AMBIENTE DE TESTES" + "Resetar Simulação").
-- A senha de testes fica só aqui (servidor), nunca no código do app. Idempotente.
-- Para outro município ou outro login, troque as três linhas marcadas.
-- =====================================================================
do $$
declare
  v_tenant text := 'niteroi-rj';          -- <== município
  v_login  text := 'mplaranja';           -- <== login curto (sem domínio)
  v_senha  text := 'cloud7';              -- <== senha do ambiente de testes
  v_email  text; v_uid uuid; v_coord text;
begin
  v_email := v_login || '@sandbox.dfp-campo.test';
  if not exists (select 1 from public.dfp_tenants where id = v_tenant) then
    raise exception 'DFP: município % não cadastrado neste banco', v_tenant;
  end if;
  select c.nome into v_coord from public.dfp_coordenacoes c where c.tenant_id = v_tenant order by c.ordem, c.nome limit 1;
  insert into public.dfp_servidores (id, tenant_id, nome, matricula, coord, role, email, sandbox)
  values ('u_sandbox_' || v_login, v_tenant, 'FISCAL DE TESTES (' || upper(v_login) || ')', 'TESTE', coalesce(v_coord, ''), 'fiscal', v_email, true)
  on conflict (id) do update set sandbox = true, role = 'fiscal', ativo = true, tenant_id = excluded.tenant_id;

  select u.id into v_uid from auth.users u where lower(u.email) = v_email;
  if v_uid is null then
    v_uid := gen_random_uuid();
    insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
                            raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
                            confirmation_token, recovery_token, email_change_token_new, email_change)
    values ('00000000-0000-0000-0000-000000000000', v_uid, 'authenticated', 'authenticated', v_email,
            extensions.crypt(v_senha, extensions.gen_salt('bf')), now(),
            '{"provider": "email", "providers": ["email"]}', '{"sandbox": true}', now(), now(), '', '', '', '');
    insert into auth.identities (id, user_id, provider_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
    values (gen_random_uuid(), v_uid, v_uid::text,
            jsonb_build_object('sub', v_uid::text, 'email', v_email, 'email_verified', true), 'email', now(), now(), now());
  else
    update auth.users set encrypted_password = extensions.crypt(v_senha, extensions.gen_salt('bf')), updated_at = now() where id = v_uid;
    update public.dfp_servidores set auth_user_id = v_uid where id = 'u_sandbox_' || v_login and auth_user_id is distinct from v_uid;
  end if;
  update public.tenant_users set is_sandbox = true where user_id = v_uid;
  raise notice 'ok: login % (sandbox) no município %', v_login, v_tenant;
end $$;
