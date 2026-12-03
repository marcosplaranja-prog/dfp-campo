-- =====================================================================
-- Testes 2.14 — A: BASE DA INTEGRAÇÃO (e-Cidade + SEI LESTE). Roda depois do 16 (Niterói com os usuários dos testes anteriores;
-- Manaus no plano Gestão, sem os módulos de integração).
-- Tudo roda numa ÚNICA transação desfeita no fim: os testes 18/19 recebem o banco exatamente como o 16 o deixou, e as funções
-- das migrações B/C que este teste troca por dublês (aplicadores, rotinas, ganchos) voltam ao original.
--   1. Migração reaplicada 2x com dados; B1 (PROCESSO_SEI → SEI) e conectores ativos duplicados; estrutura, RLS, sandbox,
--      SECURITY DEFINER + search_path, privilégios (anon, app, serviço; payload da fila fora da leitura do app)
--   2. Conectores v2 (RPC): sistema/modo/config, padrões seguros (E4, J3, simulação), validação (segredo em config, parecer,
--      contatos, janela, regex SEI, nível sigiloso), B2, B1 pela tela antiga, um ativo por sistema, travas de ativação
--   3. Segredos: rotação (anterior por 24 h), autenticação do serviço, chave do SEI no Vault (dublê) e fora do app
--   4. Fila v2: chave única, sequência por documento, MANUAL/sem conector/sem módulo não enfileira, catálogo, tenant da chave,
--      documento de outro município, tamanho; E3 (escrita só liberada; simulação não consome a chave do real)
--   5. E6: a reserva do push não toca PULL/DIRETO/MANUAL nem pausado; ordem por documento no push v2
--   6. Pull/ack/retorno: um por documento e em ordem; reserva expira; DEAD_LETTER após N entregas; ack idempotente e só do
--      próprio conector; ADIAR sem gastar entrega; retorno duplicado/antigo/de outro município/fora do contrato; evento de
--      origem CONCLUIDO/REJEITADO/INCERTO; pendência pelo código; reaplicação; município sempre do conector
--   7. E11: ENTREGUE vencido volta à fila (e-Cidade) ou vira INCERTO (SEI); prazo configurável
--   8. Diagnóstico (falhas, impressões digitais, relógio), reconciliação, SEI ACESSO pausa o conector
--   9. Nonce (repetição, formato, validade, contato), PDF só com evento em andamento
--  10. Rotina: ganchos B/C isolados, DEAD_LETTER sem reabrir, sem contato, expurgo LGPD com hash, ocupado (dblink)
--  11. Gatilho genérico v2 (só GENERICO, com chave)
--  12. Reprocessar / Regerar (E17) / Descartar; pendências (RLS, resolução, ganchos); vínculos (RLS, coerência)
--  13. Homologação, lei dos encargos, diagnóstico → lançamento real; SEI liberado só com contrato + hipótese + órgão
--  14. Painel (sem payload), detalhe do documento, sandbox e isolamento entre municípios
-- =====================================================================
\set ON_ERROR_STOP 1
\set uid_admin '11111111-1111-1111-1111-111111111111'
\set uid_coord '22222222-2222-2222-2222-222222222222'
\set uid_fa    '33333333-3333-3333-3333-333333333333'
\set uid_fb    '44444444-4444-4444-4444-444444444444'
\set uid_m_adm '66666666-6666-6666-6666-666666666666'

reset role;
select set_config('request.jwt.claim.sub', '', false);
select auth_user_id as uid_sbx from public.dfp_servidores where id = 'u_sandbox_mplaranja' \gset
begin;

-- ------------------------------------------------------------------ 0. preparação (desfeita no fim)
create or replace function teste.mod17(p_slug text, p_key text, p_on boolean) returns void language sql security definer set search_path = '' as $$
  insert into public.tenant_feature_overrides (tenant_id, feature_key, enabled, reason)
  select t.id, p_key, p_on, 'teste 17 da integração' from public.tenants t where t.slug = p_slug
  on conflict (tenant_id, feature_key) do update set enabled = excluded.enabled, expires_at = null $$;
select teste.mod17('niteroi-rj', k, true) from unnest(array['integracao_ecidade', 'integracao_sei', 'api_webhooks', 'campo_core']) k;
select teste.mod17('manaus-am', k, false) from unnest(array['integracao_ecidade', 'integracao_sei', 'api_webhooks']) k;

-- envelope de retorno do agente
create or replace function teste.env17(p_evento text, p_doc text, p_resp uuid, p_dados jsonb, p_uuid uuid default null) returns jsonb
language sql volatile set search_path = '' as $$
  select jsonb_build_object('versao', 2, 'evento_uuid', coalesce(p_uuid, gen_random_uuid()), 'em_resposta_a', p_resp, 'evento', p_evento,
    'ocorrido_em', '2026-12-01T10:00:00-03:00', 'tenant_id', 'manaus-am',   -- o corpo mente o município: o DFP usa o do conector
    'entidade', case when p_doc is null then null else jsonb_build_object('tipo', 'documento', 'id', p_doc) end, 'dados', coalesce(p_dados, '{}'::jsonb)) $$;
grant execute on function teste.env17(text, text, uuid, jsonb, uuid) to service_role;
grant usage on schema teste to service_role;
grant execute on function teste.deve_falhar(text, text) to service_role;
-- asserção simples (qualquer papel)
create or replace function teste.verdade(p boolean, p_msg text) returns void language plpgsql as $$
begin
  if p is distinct from true then raise exception 'FALHOU: %', p_msg; end if;
  raise notice 'ok: %', p_msg;
end $$;
grant execute on function teste.verdade(boolean, text) to authenticated, service_role;

-- dublê dos aplicadores das migrações B/C: registra a chamada e responde conforme teste.aplicar17
create table teste.t17_aplicados (n bigint generated always as identity, conector text, tipo text, entidade text, payload jsonb);
grant select on teste.t17_aplicados to service_role;
drop function if exists app.integracao_aplicar_ecidade(text, text, text, jsonb);   -- (a migração B pode ter nomeado os parâmetros de outro jeito)
drop function if exists app.integracao_aplicar_sei(text, text, text, jsonb);
create function app.integracao_aplicar_ecidade(p_conector text, p_tipo text, p_entidade text, p_payload jsonb) returns text
language plpgsql security definer set search_path = '' as $$
declare m text := coalesce(nullif(current_setting('teste.aplicar17', true), ''), 'APLICADO');
begin
  insert into teste.t17_aplicados (conector, tipo, entidade, payload) values (p_conector, p_tipo, p_entidade, p_payload);
  if m = 'ERRO' then raise exception 'DFP: falha simulada do aplicador'; end if;
  return m;
end $$;
create function app.integracao_aplicar_sei(p_conector text, p_tipo text, p_entidade text, p_payload jsonb) returns text
language plpgsql security definer set search_path = '' as $$
begin
  insert into teste.t17_aplicados (conector, tipo, entidade, payload) values (p_conector, p_tipo, p_entidade, p_payload);
  return 'APLICADO';
end $$;
-- ganchos opcionais das migrações B/C ficam fora deste teste (dublês criados onde preciso)
drop function if exists app.integracao_regerar_payload_ecidade(public.dfp_eventos_saida);
drop function if exists app.integracao_regerar_payload_sei(public.dfp_eventos_saida);
drop function if exists app.integracao_evento_descartado_ecidade(public.dfp_eventos_saida, text);
drop function if exists app.integracao_resolver_pendencia_ecidade(public.dfp_integracao_pendencias, text, jsonb);
drop function if exists app.integracao_reenviar_pendencia_ecidade(public.dfp_integracao_pendencias);
drop function if exists app.integracao_resolver_pendencia_sei(public.dfp_integracao_pendencias, text, jsonb);
drop function if exists app.validar_config_ecidade_extra(jsonb);
drop function if exists app.validar_config_sei_extra(jsonb);

-- conectores ECIDADE/SEI que já existam (ex.: criados pelo arquivo do município) ficam desligados durante o teste
update public.dfp_conectores set ativo = false where tenant_id in ('niteroi-rj', 'manaus-am') and sistema in ('ECIDADE', 'SEI') and ativo;

-- documentos de teste (sem gatilhos: nada das migrações B/C reage a eles)
set session_replication_role = replica;
insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome, razao_social, cnpj,
                                   inscricao, endereco, data_fato, emitido_em, payload, assinatura_meio, entrega_situacao, ciencia_em, prazo_vencimento,
                                   pdf_path, hash_pdf_sha256, pdf_assinado_path, hash_pdf_assinado_sha256)
select x.id, x.t, 'AUTO DE INFRAÇÃO', 2026, x.seq, x.num, 'INTEG' || x.seq, x.st, x.f, 'FISCAL', x.razao, '17.000.001/0001-' || (x.seq % 100), '',
       'Rua da Integração, ' || x.seq, current_date - 45, now() - interval '45 days', '{"multa": "R$ 1.700,00"}', 'GOVBR', 'CIENTE',
       current_date - 40, current_date - 10, x.t || '/f17/' || x.num || '.pdf', repeat('a', 64),
       case when x.ass then x.t || '/f17/' || x.num || '-assinado.pdf' end, case when x.ass then repeat('b', 64) end
  from (values ('t17_a1', 'niteroi-rj', 9971, 'AI-2026-9971', 'u_fa', 'Integração Um Ltda', true, 'ASSINADO'),
               ('t17_a2', 'niteroi-rj', 9972, 'AI-2026-9972', 'u_fa', 'Integração Dois Ltda', false, 'ASSINADO'),
               ('t17_a3', 'niteroi-rj', 9973, 'AI-2026-9973', 'u_fa', 'Integração Três Ltda', true, 'ASSINADO'),
               ('t17_g1', 'niteroi-rj', 9974, 'AI-2026-9974', 'u_fa', 'Integração Genérica Ltda', true, 'EMITIDO'),
               ('t17_b1', 'niteroi-rj', 9975, 'AI-2026-9975', 'u_fb', 'Integração Fiscal B Ltda', true, 'ASSINADO'),
               ('t17_m1', 'manaus-am', 9976, 'AI-2026-9976', 'm_fis', 'Manaus Integração Ltda', true, 'ASSINADO')) as x(id, t, seq, num, f, razao, ass, st);
set session_replication_role = origin;

-- rotina concorrente (pg_cron sobreposto): outra sessão segura a trava → "ocupado" (antes de qualquer rotina nesta transação)
\if `psql -tAqc "select count(*) from pg_available_extensions where name = 'dblink'" -d postgres 2>/dev/null | grep -q '^1$' && echo 1 || echo 0`
create extension if not exists dblink schema teste;
select teste.dblink_connect('t17', 'dbname=' || current_database() || ' port=' || current_setting('port')
  || ' host=' || split_part(current_setting('unix_socket_directories'), ',', 1) || ' user=' || current_user);
select teste.verdade((select x from teste.dblink('t17', 'select pg_try_advisory_lock(hashtext(''dfp:integracao:rotina''))') as t(x boolean)),
  'outra sessão segura a trava da rotina');
set role service_role;
do $$ begin
  if not coalesce((public.dfp_srv_integracao_rotina()->>'ocupado')::boolean, false) then raise exception 'FALHOU: rotina concorrente'; end if;
  raise notice 'ok: rotina não roda em paralelo consigo mesma (trava consultiva: "ocupado")';
end $$;
reset role;
select teste.dblink_disconnect('t17');
\else
\echo '  (dblink indisponível: concorrência da rotina não testada)'
\endif

-- ------------------------------------------------------------------ 1. migração reaplicada com dados; B1; estrutura e segurança
-- conectores SEI da 2.13 (tela: PROCESSO_SEI; à mão: SEI), os dois ativos — a reaplicação converte e deixa só um ativo
insert into public.dfp_conectores (id, tenant_id, tipo, nome, endpoint_url, eventos, ativo, updated_at) values
  ('con_t17_leg1', 'niteroi-rj', 'PROCESSO_SEI', 'SEI legado (tela)', 'https://sei-middleware.exemplo.test/dfp', array['documento.*'], true, now() - interval '2 days'),
  ('con_t17_leg2', 'niteroi-rj', 'SEI', 'SEI legado (manual)', 'https://sei-middleware2.exemplo.test/dfp', array['documento.*'], true, now() - interval '1 day');
\ir ../migrations/20261213000100_integracao_base.sql
\ir ../migrations/20261213000100_integracao_base.sql
do $$
declare v text; n integer;
begin
  if (select string_agg(id || ':' || sistema || ':' || modo || ':' || ativo || ':' || versao_contrato, ',' order by id) from public.dfp_conectores where id like 'con_t17_leg%')
     <> 'con_t17_leg1:SEI:PUSH:false:1,con_t17_leg2:SEI:PUSH:true:1' then
    raise exception 'FALHOU: B1/duplicados (%)', (select string_agg(id || ':' || sistema || ':' || ativo, ',') from public.dfp_conectores where id like 'con_t17_leg%');
  end if;
  if not exists (select 1 from public.dfp_auditoria where acao = 'CONECTOR_DESATIVADO_DUPLICADO' and entidade_id = 'con_t17_leg1') then
    raise exception 'FALHOU: desativação do duplicado auditada'; end if;
  if (select count(*) from public.dfp_auditoria where acao = 'CONECTOR_DESATIVADO_DUPLICADO' and entidade_id = 'con_t17_leg1') <> 1 then
    raise exception 'FALHOU: reaplicação auditou de novo'; end if;
  -- catálogos sem duplicar e módulos no plano enterprise
  if (select count(*) from public.features where key in ('integracao_ecidade', 'integracao_sei') and category = 'enterprise') <> 2
     or (select count(*) from public.plan_features where plan_id = 'enterprise' and feature_key in ('integracao_ecidade', 'integracao_sei') and enabled) <> 2 then
    raise exception 'FALHOU: módulos da integração'; end if;
  if (select count(*) from public.dfp_integracao_eventos) < 40 or (select count(*) from public.dfp_integracao_pendencia_tipos) < 30
     or (select count(*) from public.dfp_integracao_codigos) < 35 then raise exception 'FALHOU: catálogos'; end if;
  if (select count(*) from pg_constraint where conrelid = 'public.dfp_conectores'::regclass and conname in ('dfp_conectores_sistema_ck', 'dfp_conectores_modo_ck',
        'dfp_conectores_endpoint_ck', 'dfp_conectores_config_ck', 'dfp_conectores_versao_ck', 'dfp_conectores_pausa_ck')) <> 6
     or exists (select 1 from pg_constraint where conrelid = 'public.dfp_conectores'::regclass and conname = 'dfp_conectores_endpoint_url_check') then
    raise exception 'FALHOU: restrições dos conectores'; end if;
  -- funções da migração A (lista explícita): search_path vazio em todas; SECURITY DEFINER em todas que leem tabelas; nada para PUBLIC
  create temp table t17_funcs (f regprocedure, pura boolean, papel text) on commit drop;
  insert into t17_funcs select x.f::regprocedure, x.pura, x.papel from (values
    ('app.integracao_modulo(text)', true, 'interna'), ('app.integracao_modulo_nome(text)', true, 'interna'), ('app.integracao_bool(jsonb, text)', true, 'interna'),
    ('app.integracao_json_inteiro(jsonb, bigint, bigint)', true, 'interna'), ('app.integracao_chaves_proibidas(jsonb, text)', true, 'interna'),
    ('app.integracao_dry_run(public.dfp_conectores)', true, 'interna'), ('app.integracao_tem_modulo(text, text)', false, 'interna'),
    ('app.iso_tz(timestamptz, text)', false, 'interna'), ('app.integracao_codigo(text)', false, 'interna'), ('app.conectores_normalizar()', false, 'interna'),
    ('app.vault_disponivel()', false, 'interna'), ('app.sei_chave(text)', false, 'interna'), ('app.eventos_saida_v2()', false, 'interna'),
    ('app.eventos_entrada_imutavel()', false, 'interna'), ('app.integracao_coerencia()', false, 'interna'),
    ('app.integracao_pendencia_abrir(text, text, text, text, text, bigint, text, jsonb)', false, 'interna'),
    ('app.integracao_pendencia_resolver(text, text, text, text, text, jsonb)', false, 'interna'),
    ('app.integracao_pendencias_evento_fechar(bigint, text, text, jsonb)', false, 'interna'), ('app.integracao_pendencia_do_codigo(text, text)', false, 'interna'),
    ('app.integracao_bloqueios_ativacao(public.dfp_conectores)', false, 'interna'), ('app.integracao_bloqueios_operacao(text)', false, 'interna'),
    ('app.integracao_liberado_escrita(text)', false, 'interna'), ('app.validar_config_conector(text, jsonb, text)', false, 'interna'),
    ('app.integracao_envelope(public.dfp_eventos_saida)', false, 'interna'), ('app.integracao_enfileirar_conector(text, text, text, text, jsonb)', false, 'interna'),
    ('app.integracao_enfileirar(text, text, text, text, text, jsonb)', false, 'interna'), ('app.integracao_pausar(text, text, text, boolean)', false, 'interna'),
    ('app.integracao_registrar_diagnostico(public.dfp_conectores, jsonb, bigint)', false, 'interna'),
    ('app.integracao_registrar_reconciliacao(public.dfp_conectores, jsonb, bigint)', false, 'interna'),
    ('app.integracao_processar_entrada(bigint, text)', false, 'interna'), ('app.integracao_acoes_evento(public.dfp_eventos_saida)', false, 'interna'),
    ('app.documentos_enfileirar_eventos()', false, 'interna'), ('app.integracao_conector_do_admin(public.dfp_servidores, text, boolean)', false, 'interna'),
    ('public.dfp_srv_integracao_autenticar(text)', false, 'servico'), ('public.dfp_srv_nonce_registrar(text, text)', false, 'servico'),
    ('public.dfp_srv_fila_pull(text, integer)', false, 'servico'), ('public.dfp_srv_fila_ack(text, jsonb)', false, 'servico'),
    ('public.dfp_srv_integracao_retorno(text, jsonb)', false, 'servico'), ('public.dfp_srv_integracao_pdf(text, text, text)', false, 'servico'),
    ('public.dfp_srv_integracao_diagnostico(text, jsonb)', false, 'servico'), ('public.dfp_srv_integracao_envelope(bigint)', false, 'servico'),
    ('public.dfp_srv_sei_chave(text)', false, 'servico'), ('public.dfp_srv_conector_pausar(text, text)', false, 'servico'),
    ('public.dfp_srv_integracao_relogio(text, integer)', false, 'servico'), ('public.dfp_srv_integracao_rotina()', false, 'servico'),
    ('public.dfp_fila_reservar_eventos(integer)', false, 'servico'),
    ('public.dfp_admin_salvar_conector(jsonb, text)', false, 'app'), ('public.dfp_admin_rotacionar_segredo(text)', false, 'app'),
    ('public.dfp_admin_salvar_chave_sei(text, text)', false, 'app'), ('public.dfp_admin_integracao_painel(text)', false, 'app'),
    ('public.dfp_admin_reprocessar_evento(bigint)', false, 'app'), ('public.dfp_admin_regerar_evento(bigint)', false, 'app'),
    ('public.dfp_admin_descartar_evento(bigint, text)', false, 'app'), ('public.dfp_admin_reaplicar_retorno(bigint)', false, 'app'),
    ('public.dfp_admin_resolver_pendencia(bigint, text, jsonb)', false, 'app'), ('public.dfp_admin_solicitar_diagnostico(text)', false, 'app'),
    ('public.dfp_admin_homologar_conector(text, jsonb)', false, 'app'), ('public.dfp_admin_aprovar_fingerprints(text, text)', false, 'app'),
    ('public.dfp_admin_retomar_conector(text)', false, 'app'), ('public.dfp_documento_integracoes(text)', false, 'app')) as x(f, pura, papel);
  select string_agg(t.f::text, ', ') into v from t17_funcs t join pg_proc p on p.oid = t.f
   where not coalesce(p.proconfig @> array['search_path=""'], false) or (not t.pura and not p.prosecdef);
  if v is not null then raise exception 'FALHOU: funções sem SECURITY DEFINER/search_path vazio: %', v; end if;
  select string_agg(t.f::text, ', ') into v from t17_funcs t join pg_proc p on p.oid = t.f
   where exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a where a.grantee = 0 and a.privilege_type = 'EXECUTE')
      or has_function_privilege('anon', t.f, 'execute')
      or (t.papel <> 'app' and has_function_privilege('authenticated', t.f, 'execute'))
      or (t.papel = 'app' and not has_function_privilege('authenticated', t.f, 'execute'))
      or (t.papel in ('servico', 'app') and not has_function_privilege('service_role', t.f, 'execute'));
  if v is not null then raise exception 'FALHOU: privilégios de execução: %', v; end if;
  if (select count(*) from t17_funcs) <> 60 then raise exception 'FALHOU: lista de funções (%)', (select count(*) from t17_funcs); end if;
  if has_function_privilege('authenticated', 'public.dfp_srv_fila_pull(text, integer)', 'execute')
     or has_function_privilege('authenticated', 'public.dfp_srv_integracao_retorno(text, jsonb)', 'execute')
     or has_function_privilege('authenticated', 'public.dfp_srv_integracao_autenticar(text)', 'execute')
     or has_function_privilege('authenticated', 'public.dfp_srv_sei_chave(text)', 'execute')
     or has_function_privilege('authenticated', 'public.dfp_srv_integracao_rotina()', 'execute')
     or has_function_privilege('authenticated', 'app.integracao_enfileirar(text, text, text, text, text, jsonb)', 'execute')
     or has_function_privilege('anon', 'public.dfp_admin_integracao_painel(text)', 'execute')
     or not has_function_privilege('authenticated', 'public.dfp_admin_integracao_painel(text)', 'execute')
     or not has_function_privilege('service_role', 'public.dfp_srv_fila_pull(text, integer)', 'execute') then
    raise exception 'FALHOU: privilégios de execução'; end if;
  if has_table_privilege('authenticated', 'public.dfp_eventos_entrada', 'select') or has_table_privilege('authenticated', 'public.dfp_integracao_nonces', 'select')
     or has_table_privilege('authenticated', 'public.dfp_integracao_diagnosticos', 'select') or has_table_privilege('authenticated', 'public.dfp_integracao_reconciliacoes', 'select')
     or has_table_privilege('authenticated', 'public.dfp_conectores_segredos', 'select') or has_table_privilege('anon', 'public.dfp_integracao_pendencias', 'select')
     or has_table_privilege('authenticated', 'public.dfp_integracao_pendencias', 'insert') or has_table_privilege('authenticated', 'public.dfp_integracao_vinculos', 'update')
     or has_column_privilege('authenticated', 'public.dfp_eventos_saida', 'payload', 'select') or has_column_privilege('authenticated', 'public.dfp_eventos_saida', 'resposta', 'select')
     or not has_column_privilege('authenticated', 'public.dfp_eventos_saida', 'status', 'select')
     or has_sequence_privilege('authenticated', pg_get_serial_sequence('public.dfp_eventos_entrada', 'id'), 'usage')
     or has_sequence_privilege('anon', pg_get_serial_sequence('public.dfp_integracao_pendencias', 'id'), 'usage') then
    raise exception 'FALHOU: privilégios de tabela/coluna/sequência'; end if;
  select count(*) into n from pg_class c join pg_namespace s on s.oid = c.relnamespace
   where s.nspname = 'public' and c.relname in ('dfp_eventos_entrada', 'dfp_integracao_vinculos', 'dfp_integracao_pendencias', 'dfp_integracao_nonces',
         'dfp_integracao_reconciliacoes', 'dfp_integracao_diagnosticos', 'dfp_integracao_eventos', 'dfp_integracao_pendencia_tipos', 'dfp_integracao_codigos')
     and c.relrowsecurity and exists (select 1 from pg_trigger t where t.tgrelid = c.oid and t.tgname = 'zz_trava_sandbox');
  if n <> 9 then raise exception 'FALHOU: RLS + trava do sandbox nas 9 tabelas novas (%)', n; end if;
  raise notice 'ok: migração reaplicada 2x com dados sem duplicar; B1 (PROCESSO_SEI/SEI → sistema SEI) e só um conector ativo por sistema (duplicado desativado e auditado uma vez)';
  raise notice 'ok: funções SECURITY DEFINER com search_path vazio, nada para PUBLIC/anônimo, serviço só service_role; app sem payload da fila, caixa de entrada, nonces, diagnósticos, segredos; RLS e trava do sandbox nas tabelas novas';
end $$;
delete from public.dfp_conectores where id like 'con_t17_leg%';

-- ------------------------------------------------------------------ 2. conectores v2 pela RPC
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$
declare r jsonb; c public.dfp_conectores;
begin
  r := public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "sistema": "ECIDADE", "modo": "PULL", "nome": "e-Cidade Niterói (teste 17)", "eventos": ["documento.*"],
          "endpoint_url": "https://nao-usado.exemplo.test",
          "config": {"instit": 1, "usuario_integracao": {"id_usuario": 4321, "login": "dfp.integracao"}, "coddepto": 55, "procdiver_padrao": 31,
                     "homologado_em": "2026-01-01T00:00:00-03:00", "fingerprints_aprovados": {"fc_x": "forjado"}}}');
  if r->>'status' <> 'ok' or (r->>'ativo')::boolean then raise exception 'FALHOU: criar conector e-Cidade %', r; end if;
  raise notice 'ok: admin cria conector e-Cidade PULL (inativo) pela RPC v2';
end $$;
reset role;
do $$ declare c public.dfp_conectores; begin
  select * into c from public.dfp_conectores where id = 'con_t17_ec';
  if c.sistema <> 'ECIDADE' or c.modo <> 'PULL' or c.endpoint_url is not null or c.eventos <> '{}'::text[] or c.versao_contrato <> 2
     or (c.config->>'dry_run')::boolean is distinct from true or c.config->>'origem_preferida' <> 'CGM'
     or (c.config->'cgm'->>'criar_se_ausente')::boolean is distinct from false or (c.config->'cgm'->>'enviar_contatos')::boolean is distinct from false
     or c.config ? 'homologado_em' or c.config ? 'fingerprints_aprovados' then
    raise exception 'FALHOU: padrões do conector e-Cidade %', row_to_json(c); end if;
  raise notice 'ok: e-Cidade nasce em simulação, débito no CGM do autuado (E4), sem criar CGM sozinho (J3), sem contatos; eventos ignorados (B2); homologação e impressões digitais não vêm da tela';
end $$;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "config": {"instit": 1, "segredo": "abc"}}')$q$, 'segredo não pode ficar');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "config": {"usuario_integracao": {"id_usuario": 1, "senha": "x"}}}')$q$, 'usuario_integracao.senha');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "config": {"origem_preferida": "INSCRICAO_SE_TITULAR"}}')$q$, 'parecer da Procuradoria');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "config": {"cgm": {"enviar_contatos": true}}}')$q$, 'enviar_contatos deve ser falso');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "config": {"janela_lancamento": {"dias": [1, 8], "inicio": "07:00", "fim": "19:00"}}}')$q$, 'janela_lancamento');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "config": {"janela_lancamento": {"dias": [1], "inicio": "19:00", "fim": "07:00"}}}')$q$, 'janela_lancamento');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "config": {"modo_lancamento": "AUTO_FISCAL_NOVO"}}')$q$, 'fase 2');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "config": {"instit": -1}}')$q$, 'inteiro positivo');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "config": {"dry_run": "talvez"}}')$q$, 'verdadeiro ou falso');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "modo": "DIRETO"}')$q$, 'não serve ao sistema');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "sistema": "SEI"}')$q$, 'não muda depois de criado');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "ativo": true}')$q$, 'Rotacionar segredo');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_gx", "tipo": "WEBHOOK_GENERICO", "endpoint_url": "http://inseguro.test/x"}')$q$, 'HTTPS');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_gx", "tipo": "WEBHOOK_GENERICO", "endpoint_url": "https://ok.test/x", "eventos": ["DROP TABLE"]}')$q$, 'eventos inválidos');
do $$
declare r jsonb;
begin
  -- parecer da Procuradoria libera a origem pela inscrição; volta ao padrão em seguida
  r := public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "config": {"instit": 1, "origem_preferida": "INSCRICAO_SE_TITULAR", "parecer_origem": "Parecer PGM 12/2026"}}');
  r := public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "config": {"instit": 1, "usuario_integracao": {"id_usuario": 4321, "login": "dfp.integracao"}, "coddepto": 55, "procdiver_padrao": 31, "dry_run": "true"}}');
  if (select jsonb_typeof(config->'dry_run') from public.dfp_conectores where id = 'con_t17_ec') <> 'boolean' then raise exception 'FALHOU: booleano normalizado'; end if;
  -- genérico (tela antiga): eventos mantidos, sem config
  r := public.dfp_admin_salvar_conector('{"id": "con_t17_gen", "tipo": "WEBHOOK_GENERICO", "nome": "Genérico 17", "endpoint_url": "https://generico17.exemplo.test/hook", "eventos": ["documento.*"], "ativo": true}', repeat('g', 32));
  if r->>'sistema' <> 'GENERICO' or r->>'modo' <> 'PUSH' then raise exception 'FALHOU: genérico %', r; end if;
  -- B1 pela tela antiga: PROCESSO_SEI com endpoint = middleware SEI em PUSH (legado), eventos ignorados
  r := public.dfp_admin_salvar_conector('{"id": "con_t17_seileg", "tipo": "PROCESSO_SEI", "nome": "SEI middleware", "endpoint_url": "https://sei-mw.exemplo.test/dfp", "eventos": ["documento.*"], "ativo": false}');
  if r->>'sistema' <> 'SEI' or r->>'modo' <> 'PUSH' then raise exception 'FALHOU: B1 pela tela antiga %', r; end if;
  -- SEI no agente (PULL): nasce sem contrato verificado
  r := public.dfp_admin_salvar_conector('{"id": "con_t17_sei", "sistema": "SEI", "modo": "PULL", "nome": "SEI LESTE (teste 17)",
          "config": {"instancia_nome": "SEI LESTE", "preset": "SEI_LESTE", "orgao": {"sigla": "NIT"}, "url_ws": "https://sei.exemplo.test/sei/ws/SeiWS.php",
                     "numeracao": {"regex": "^NIT-[0-9]{6}/[0-9]{6}/[0-9]{4}$", "exemplo": "NIT-050133/000334/2026"}, "contrato_verificado_em": "2026-01-01"}}');
  if (select config ? 'contrato_verificado_em' from public.dfp_conectores where id = 'con_t17_sei') then raise exception 'FALHOU: contrato do WSDL forjado pela tela'; end if;
  raise notice 'ok: origem por inscrição só com parecer; booleano gravado como booleano; genérico mantém eventos; tela antiga com PROCESSO_SEI vira SEI/PUSH legado (B1); contrato do WSDL não vem da tela';
end $$;
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_sx", "sistema": "SEI", "modo": "DIRETO", "config": {"url_ws": "http://sei.test/ws"}}')$q$, 'HTTPS');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_sx", "sistema": "SEI", "config": {"nivel_acesso": "2"}}')$q$, 'sigiloso nunca');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_sx", "sistema": "SEI", "config": {"numeracao": {"regex": "^NIT-([0-9"}}}')$q$, 'regex inválida');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_sx", "sistema": "SEI", "config": {"numeracao": {"regex": "^NIT-[0-9]{6}$", "exemplo": "SEI-1"}}}')$q$, 'exemplo não confere');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_sx", "sistema": "SEI", "config": {"granularidade_processo": "por_capricho"}}')$q$, 'granularidade_processo');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_sx", "sistema": "SEI", "modo": "MANUAL", "ativo": true}')$q$, 'numeração da instância');
reset role;
-- outros papéis e município sem o módulo
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "ativo": false}')$q$, 'apenas administradores');
select teste.deve_falhar($q$select public.dfp_admin_rotacionar_segredo('con_t17_ec')$q$, 'apenas administradores');
reset role;
select set_config('request.jwt.claim.sub', :'uid_m_adm', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_mx", "sistema": "ECIDADE", "modo": "PULL"}')$q$, 'não incluído no plano');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "nome": "sequestro"}')$q$, 'outro município');
select teste.deve_falhar($q$select public.dfp_admin_rotacionar_segredo('con_t17_ec')$q$, 'não encontrado');
reset role;

-- ------------------------------------------------------------------ 3. segredos
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$
declare r1 jsonb; r2 jsonb; r jsonb;
begin
  r1 := public.dfp_admin_rotacionar_segredo('con_t17_ec');
  if coalesce(r1->>'segredo', '') !~ '^[0-9a-f]{64}$' or r1->>'anterior_valido_ate' is not null then raise exception 'FALHOU: 1ª rotação %', r1; end if;
  r2 := public.dfp_admin_rotacionar_segredo('con_t17_ec');
  if r2->>'segredo' = r1->>'segredo' or (r2->>'anterior_valido_ate')::timestamptz not between now() + interval '23 hours' and now() + interval '25 hours' then
    raise exception 'FALHOU: 2ª rotação %', r2; end if;
  perform set_config('teste.seg1', r1->>'segredo', false);
  perform set_config('teste.seg2', r2->>'segredo', false);
  r := public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "ativo": true}');
  if not (r->>'ativo')::boolean or jsonb_array_length(r->'bloqueios_operacao') = 0 then raise exception 'FALHOU: ativar em simulação %', r; end if;
  perform public.dfp_admin_rotacionar_segredo('con_t17_sei');
  perform public.dfp_admin_salvar_conector('{"id": "con_t17_sei", "ativo": true}');
  -- um ativo por sistema
  begin
    perform public.dfp_admin_salvar_conector('{"id": "con_t17_sei2", "sistema": "SEI", "modo": "MANUAL", "ativo": true, "config": {"preset": "SEI_LESTE"}}');
    raise exception 'FALHOU: segundo conector SEI ativo';
  exception when others then if sqlerrm not like '%já existe outro conector ATIVO%' then raise; end if;
  end;
  -- lançamento real sem homologação/lei/diagnóstico: recusado com os motivos
  begin
    perform public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "config": {"instit": 1, "dry_run": false}}');
    raise exception 'FALHOU: lançamento real sem homologação';
  exception when others then
    if sqlerrm not like '%dry_run = false%homologação%encargos%diagnóstico%' then raise exception 'FALHOU: motivos do lançamento real: %', sqlerrm; end if;
  end;
  raise notice 'ok: segredo gerado e devolvido uma vez (64 hex); rotação mantém o anterior por 24 h; ativa em simulação; 1 ativo por sistema; lançamento real recusado sem homologação, lei dos encargos e diagnóstico (B-00/J2)';
end $$;
select teste.deve_falhar($q$select * from public.dfp_conectores_segredos$q$, 'permission denied');
select teste.deve_falhar($q$select payload from public.dfp_eventos_saida$q$, 'permission denied');
reset role;
set role service_role;
do $$
declare a jsonb;
begin
  a := public.dfp_srv_integracao_autenticar('con_t17_ec');
  if a->>'segredo' <> current_setting('teste.seg2') or a->>'segredo_anterior' <> current_setting('teste.seg1') or not (a->>'ativo')::boolean
     or a->>'tenant_id' <> 'niteroi-rj' or a->>'sistema' <> 'ECIDADE' or a->>'modo' <> 'PULL' or not (a->>'modulo_ativo')::boolean
     or (a->>'janela_s')::int <> 300 or (a->>'nonce_ttl_s')::int <> 600 then raise exception 'FALHOU: autenticar %', a; end if;
  if (select ultimo_contato_em from public.dfp_conectores where id = 'con_t17_ec') is not null then
    raise exception 'FALHOU: autenticar marcou contato antes do HMAC validado (E18)'; end if;
  if (public.dfp_srv_integracao_autenticar('con_inexistente_17')->>'existe')::boolean then raise exception 'FALHOU: conector inexistente'; end if;
  update public.dfp_conectores_segredos set anterior_expira_em = now() - interval '1 minute' where conector_id = 'con_t17_ec';
  a := public.dfp_srv_integracao_autenticar('con_t17_ec');
  if a->>'segredo_anterior' is not null then raise exception 'FALHOU: segredo anterior vencido continua aceito'; end if;
  raise notice 'ok: serviço autentica com o segredo atual e o anterior (só até expirar); não marca contato antes do HMAC; janela 300 s e nonce por 600 s';
end $$;
reset role;
-- chave do SEI: sem Vault fica em coluna sem GRANT; com Vault (dublê), só a referência
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.verdade((public.dfp_admin_salvar_chave_sei('con_t17_sei', 'chave-ficticia-sem-vault-0001')->>'armazenamento') = 'banco',
  'sem Vault a chave do SEI fica em coluna sem nenhum GRANT ao app');
select teste.deve_falhar($q$select public.dfp_admin_salvar_chave_sei('con_t17_ec', 'chave-ficticia-0002')$q$, 'só para conector do SEI');
select teste.deve_falhar($q$select public.dfp_admin_salvar_chave_sei('con_t17_sei', 'com espaço inválida')$q$, 'chave de acesso inválida');
reset role;
create schema vault;
create table vault.secrets (id uuid primary key default gen_random_uuid(), name text unique, description text, secret text);
create function vault.create_secret(new_secret text, new_name text default null, new_description text default '') returns uuid language sql as $$
  insert into vault.secrets (secret, name, description) values (new_secret, new_name, new_description) returning id $$;
create function vault.update_secret(secret_id uuid, new_secret text default null, new_name text default null, new_description text default null) returns void language sql as $$
  update vault.secrets set secret = coalesce(new_secret, secret) where id = secret_id $$;
create view vault.decrypted_secrets as select id, name, secret as decrypted_secret from vault.secrets;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_admin_salvar_chave_sei('con_t17_sei', 'chave-ficticia-no-vault-0003');
  if r->>'armazenamento' <> 'vault' then raise exception 'FALHOU: Vault %', r; end if;
  r := public.dfp_admin_salvar_chave_sei('con_t17_sei', 'chave-ficticia-no-vault-0004');
end $$;
reset role;
do $$ begin
  if (select sei_chave_acesso is not null or sei_chave_vault_id is null from public.dfp_conectores_segredos where conector_id = 'con_t17_sei')
     or (select count(*) from vault.secrets) <> 1 or app.sei_chave('con_t17_sei') <> 'chave-ficticia-no-vault-0004' then
    raise exception 'FALHOU: chave no Vault (só a referência no banco; atualização reaproveita o segredo)'; end if;
end $$;
set role service_role;
select teste.deve_falhar($q$select public.dfp_srv_sei_chave('con_t17_sei')$q$, 'modo direto');
reset role;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$ declare r jsonb; begin
  -- modo direto: exige a chave gravada e URL HTTPS; o serviço então lê a chave
  r := public.dfp_admin_salvar_conector('{"id": "con_t17_sei", "modo": "DIRETO", "config": {"instancia_nome": "SEI LESTE", "preset": "SEI_LESTE", "orgao": {"sigla": "NIT"},
          "url_ws": "https://sei.exemplo.test/sei/ws/SeiWS.php", "numeracao": {"regex": "^NIT-[0-9]{6}/[0-9]{6}/[0-9]{4}$", "exemplo": "NIT-050133/000334/2026"}}}');
  if r->>'modo' <> 'DIRETO' then raise exception 'FALHOU: modo direto %', r; end if;
end $$;
reset role;
set role service_role;
do $$ begin
  if public.dfp_srv_sei_chave('con_t17_sei') <> 'chave-ficticia-no-vault-0004' then raise exception 'FALHOU: chave para o sei-direto'; end if;
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
-- o conector direto ativo depende da chave: não se remove sem trocar o modo
select teste.deve_falhar($q$select public.dfp_admin_salvar_chave_sei('con_t17_sei', null)$q$, 'grave a chave de acesso');
reset role;
do $$ begin raise notice 'ok: chave do SEI fora do app (sem Vault em coluna sem GRANT; com Vault só a referência, atualização reaproveita o segredo); sei-direto lê a chave só em modo direto'; end $$;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_admin_salvar_conector('{"id": "con_t17_sei", "modo": "PULL"}');
  r := public.dfp_admin_salvar_chave_sei('con_t17_sei', null);
  if r->>'armazenamento' <> 'removida' then raise exception 'FALHOU: remover a chave %', r; end if;
end $$;
-- sem a chave, o modo direto não ativa
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_sei", "modo": "DIRETO"}')$q$, 'grave a chave de acesso do serviço');
reset role;
do $$ begin
  if exists (select 1 from vault.secrets) or (select sei_chave_vault_id from public.dfp_conectores_segredos where conector_id = 'con_t17_sei') is not null then
    raise exception 'FALHOU: chave removida do Vault'; end if;
  raise notice 'ok: chave do SEI removida também do Vault; modo direto sem chave não ativa';
end $$;
drop schema vault cascade;

-- ------------------------------------------------------------------ 4. fila v2 (app.integracao_enfileirar) e E3
do $$
declare n integer; u uuid;
begin
  n := app.integracao_enfileirar('niteroi-rj', 'ECIDADE', 'contribuinte.verificar', 't17_a1', 'niteroi-rj:t17_a1:contribuinte.verificar:v1', '{"marcador": "PII-17-A1"}');
  if n <> 1 then raise exception 'FALHOU: enfileirar (%)', n; end if;
  n := app.integracao_enfileirar('niteroi-rj', 'ECIDADE', 'contribuinte.verificar', 't17_a1', 'niteroi-rj:t17_a1:contribuinte.verificar:v1', '{"outro": true}');
  if n <> 0 then raise exception 'FALHOU: chave de idempotência repetida enfileirou'; end if;
  perform app.integracao_enfileirar('niteroi-rj', 'ECIDADE', 'ecidade.situacao_solicitada', 't17_a1', 'niteroi-rj:t17_a1:ecidade.situacao_solicitada:2026120110', '{}');
  -- E3: com o conector em simulação o lançamento real não entra (a chave não é consumida); a simulação usa auto.simular
  n := app.integracao_enfileirar('niteroi-rj', 'ECIDADE', 'auto.definitivo', 't17_a1', 'niteroi-rj:t17_a1:auto.definitivo:v1', '{"schema": "dfp.auto.definitivo/2"}');
  if n <> 0 then raise exception 'FALHOU: auto.definitivo entrou com o conector em simulação (E3)'; end if;
  u := gen_random_uuid();
  n := app.integracao_enfileirar('niteroi-rj', 'ECIDADE', 'auto.simular', 't17_a1', 'niteroi-rj:t17_a1:auto.simular:' || u, '{"schema": "dfp.auto.definitivo/2", "simulacao": true}');
  if n <> 1 then raise exception 'FALHOU: simulação'; end if;
  perform app.integracao_enfileirar('niteroi-rj', 'ECIDADE', 'contribuinte.verificar', 't17_a2', 'niteroi-rj:t17_a2:contribuinte.verificar:v1', '{}');
  if (select string_agg(entidade_id || '#' || coalesce(sequencia_entidade::text, '-') || ':' || evento_tipo, ',' order by id) from public.dfp_eventos_saida where conector_id = 'con_t17_ec')
     <> 't17_a1#1:contribuinte.verificar,t17_a1#2:ecidade.situacao_solicitada,t17_a1#-:auto.simular,t17_a2#1:contribuinte.verificar' then
    raise exception 'FALHOU: sequência por documento (%)', (select string_agg(entidade_id || '#' || coalesce(sequencia_entidade::text, '-'), ',' order by id) from public.dfp_eventos_saida where conector_id = 'con_t17_ec');
  end if;
  if exists (select 1 from public.dfp_eventos_saida where conector_id = 'con_t17_ec' and (versao <> 2 or status <> 'PENDENTE'
             or payload_sha256 <> encode(sha256(convert_to(payload::text, 'UTF8')), 'hex'))) then raise exception 'FALHOU: versão/estado/hash do evento'; end if;
  -- sem conector ativo, sem módulo e modo MANUAL: não enfileira
  if app.integracao_enfileirar('manaus-am', 'ECIDADE', 'contribuinte.verificar', 't17_m1', 'manaus-am:t17_m1:contribuinte.verificar:v1', '{}') <> 0 then
    raise exception 'FALHOU: município sem conector'; end if;
  perform teste.mod17('niteroi-rj', 'integracao_ecidade', false);
  if app.integracao_enfileirar('niteroi-rj', 'ECIDADE', 'contribuinte.verificar', 't17_a3', 'niteroi-rj:t17_a3:contribuinte.verificar:v1', '{}') <> 0 then
    raise exception 'FALHOU: enfileirou sem o módulo'; end if;
  perform teste.mod17('niteroi-rj', 'integracao_ecidade', true);
  update public.dfp_conectores set modo = 'MANUAL' where id = 'con_t17_ec';
  if app.integracao_enfileirar('niteroi-rj', 'ECIDADE', 'contribuinte.verificar', 't17_a3', 'niteroi-rj:t17_a3:contribuinte.verificar:v1', '{}') <> 0 then
    raise exception 'FALHOU: modo MANUAL enfileirou'; end if;
  update public.dfp_conectores set modo = 'PULL' where id = 'con_t17_ec';
  raise notice 'ok: fila v2 — chave única por conector, sequência por documento, hash do payload, versão 2; MANUAL, sem conector ou sem módulo não enfileiram';
  raise notice 'ok: E3 — com o e-Cidade em simulação o auto.definitivo não entra na fila (a chave não é consumida); a simulação é auto.simular com chave própria e fora da ordem do documento (não segura nada)';
end $$;
select teste.deve_falhar($q$select app.integracao_enfileirar('niteroi-rj', 'ECIDADE', 'auto.lancar', 't17_a1', 'niteroi-rj:x', '{}')$q$, 'fora do catálogo');
select teste.deve_falhar($q$select app.integracao_enfileirar('niteroi-rj', 'ECIDADE', 'sei.andamento_lancar', 't17_a1', 'niteroi-rj:x', '{}')$q$, 'fora do catálogo');
select teste.deve_falhar($q$select app.integracao_enfileirar('niteroi-rj', 'ECIDADE', 'contribuinte.verificar', 't17_a1', 'manaus-am:t17_a1:x', '{}')$q$, 'chave de idempotência');
select teste.deve_falhar($q$select app.integracao_enfileirar('niteroi-rj', 'ECIDADE', 'contribuinte.verificar', 't17_m1', 'niteroi-rj:t17_m1:x', '{}')$q$, 'não pertence ao município');
select teste.deve_falhar($q$select app.integracao_enfileirar('niteroi-rj', 'ECIDADE', 'contribuinte.verificar', 't17_a1', 'niteroi-rj:t17_a1:y', '[1]')$q$, 'objeto JSON');
select teste.deve_falhar(format($q$select app.integracao_enfileirar('niteroi-rj', 'ECIDADE', 'contribuinte.verificar', 't17_a1', 'niteroi-rj:t17_a1:z', '{"x": "%s"}')$q$, repeat('x', 62000)), '60 KB');
select teste.deve_falhar($q$select app.integracao_enfileirar('niteroi-rj', 'GENERICO', 'documento.emitido', 't17_a1', 'niteroi-rj:t17_a1:w', '{}')$q$, 'sistema de integração inválido');

-- ------------------------------------------------------------------ 5. E6: reserva do push
insert into public.dfp_conectores (id, tenant_id, tipo, nome, endpoint_url, eventos, ativo, pausado_motivo)
values ('con_t17_gpaus', 'niteroi-rj', 'WEBHOOK_GENERICO', 'Genérico pausado', 'https://pausado.exemplo.test/x', array['documento.*'], true, 'HTTP 401 no destino');
-- SEI em modo direto e manual (inativos: a reserva do push não olha "ativo", olha o modo)
insert into public.dfp_conectores (id, tenant_id, tipo, nome, sistema, modo, ativo) values
  ('con_t17_sdir', 'niteroi-rj', 'SEI', 'SEI direto (teste 17)', 'SEI', 'DIRETO', false),
  ('con_t17_sman', 'niteroi-rj', 'SEI', 'SEI manual (teste 17)', 'SEI', 'MANUAL', false);
insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload) values
  ('niteroi-rj', 'con_t17_gen', 'documento.emitido', 't17_g1', '{"n": 1}'),
  ('niteroi-rj', 'con_t17_gpaus', 'documento.emitido', 't17_g1', '{"n": 2}'),
  ('niteroi-rj', 'con_t17_sdir', 'sei.processo_verificar', 't17_g1', '{"n": 3}'),
  ('niteroi-rj', 'con_t17_sman', 'sei.processo_verificar', 't17_g1', '{"n": 4}');
-- isolamento já na gravação da fila: conector de outro município ou documento de outro município (evento v2)
select teste.deve_falhar($q$insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload) values ('manaus-am', 'con_t17_gen', 'documento.emitido', 't17_m1', '{}')$q$, 'conector de outro município');
select teste.deve_falhar($q$insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload, versao) values ('niteroi-rj', 'con_t17_ec', 'contribuinte.verificar', 't17_m1', '{}', 2)$q$, 'documento de outro município');
set role service_role;
do $$
declare v text;
begin
  select string_agg(r.conector_id, ',' order by r.conector_id) into v from public.dfp_fila_reservar_eventos(100) r where r.conector_id like 'con_t17%';
  if v is distinct from 'con_t17_gen' then raise exception 'FALHOU: reserva do push pegou % (E6)', v; end if;
  if exists (select 1 from public.dfp_eventos_saida where conector_id in ('con_t17_ec', 'con_t17_gpaus', 'con_t17_sdir', 'con_t17_sman') and status <> 'PENDENTE') then
    raise exception 'FALHOU: evento de conector PULL/DIRETO/MANUAL ou pausado mudou de estado pela reserva do push'; end if;
  raise notice 'ok: E6 — a reserva do push só pega conector PUSH não pausado; eventos de PULL, DIRETO e MANUAL ficam intactos';
end $$;
reset role;
-- push v2 respeita a ordem por documento (SEI legado em PUSH; desfeito em seguida)
do $$
declare v text;
begin
  update public.dfp_conectores set ativo = false where id = 'con_t17_sei';
  update public.dfp_conectores set ativo = true where id = 'con_t17_seileg';
  perform app.integracao_enfileirar('niteroi-rj', 'SEI', 'sei.andamento_lancar', 't17_a2', 'niteroi-rj:t17_a2:sei.andamento:ciencia:1', '{"texto": "um"}');
  perform app.integracao_enfileirar('niteroi-rj', 'SEI', 'sei.andamento_lancar', 't17_a2', 'niteroi-rj:t17_a2:sei.andamento:ciencia:2', '{"texto": "dois"}');
  select string_agg(r.chave_idempotencia, ',') into v from public.dfp_fila_reservar_eventos(100) r where r.conector_id = 'con_t17_seileg';
  if v is distinct from 'niteroi-rj:t17_a2:sei.andamento:ciencia:1' then raise exception 'FALHOU: push v2 fora de ordem (%)', v; end if;
  update public.dfp_eventos_saida set status = 'SUCESSO' where conector_id = 'con_t17_seileg' and sequencia_entidade = 1;
  select string_agg(r.chave_idempotencia, ',') into v from public.dfp_fila_reservar_eventos(100) r where r.conector_id = 'con_t17_seileg';
  if v is distinct from 'niteroi-rj:t17_a2:sei.andamento:ciencia:2' then raise exception 'FALHOU: push v2 depois do primeiro (%)', v; end if;
  delete from public.dfp_eventos_saida where conector_id = 'con_t17_seileg';
  update public.dfp_conectores set ativo = false where id = 'con_t17_seileg';
  update public.dfp_conectores set ativo = true where id = 'con_t17_sei';
  raise notice 'ok: push v2 entrega um evento por documento, na ordem da sequência';
end $$;

-- ------------------------------------------------------------------ 6. pull, ack e retorno
set role service_role;
do $$
declare e jsonb; n integer; u1 text; u2 text; us text;
begin
  n := 0;
  for e in select x from public.dfp_srv_fila_pull('con_t17_ec', 10) x loop
    n := n + 1;
    if e->>'evento' = 'auto.simular' then
      us := e->>'evento_uuid';
      if e ? 'sequencia_entidade' and jsonb_typeof(e->'sequencia_entidade') <> 'null' then raise exception 'FALHOU: simulação sem sequência %', e; end if;
    elsif e->'entidade'->>'id' = 't17_a1' then
      u1 := e->>'evento_uuid';
      if (e->>'versao')::int <> 2 or e->>'evento' <> 'contribuinte.verificar' or (e->>'sequencia_entidade')::int <> 1 or e->'entidade'->>'numero' <> 'AI-2026-9971'
         or e->>'chave_idempotencia' <> 'niteroi-rj:t17_a1:contribuinte.verificar:v1' or e->>'tenant_id' <> 'niteroi-rj' or e->>'conector_id' <> 'con_t17_ec'
         or e->'dados'->>'marcador' <> 'PII-17-A1' or not (e->>'dry_run')::boolean or (e->>'tentativa')::int <> 1
         or e->>'ocorrido_em' !~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}-03:00$' then raise exception 'FALHOU: envelope v2 %', e; end if;
    else u2 := e->>'evento_uuid';
    end if;
  end loop;
  if n <> 3 or u1 is null or u2 is null or us is null then raise exception 'FALHOU: pull deveria entregar 1 evento por documento (2) + a simulação, entregou %', n; end if;
  perform set_config('teste.u1', u1, false); perform set_config('teste.u2', u2, false); perform set_config('teste.u_sim', us, false);
  if (select count(*) from public.dfp_srv_fila_pull('con_t17_ec', 10)) <> 0 then raise exception 'FALHOU: pull entregou o 2º evento com o 1º reservado'; end if;
  if (select ultimo_contato_em from public.dfp_conectores where id = 'con_t17_ec') is null then raise exception 'FALHOU: pull marca contato'; end if;
  -- ack idempotente
  e := public.dfp_srv_fila_ack('con_t17_ec', jsonb_build_array(jsonb_build_object('evento_uuid', u1, 'status', 'ENTREGUE'), jsonb_build_object('evento_uuid', u2, 'status', 'ENTREGUE')));
  if (e->>'aplicados')::int <> 2 then raise exception 'FALHOU: ack %', e; end if;
  e := public.dfp_srv_fila_ack('con_t17_ec', jsonb_build_array(jsonb_build_object('evento_uuid', u1, 'status', 'ENTREGUE')));
  if e->'itens'->0->>'resultado' <> 'JA_REGISTRADO' then raise exception 'FALHOU: ack repetido %', e; end if;
  if (select count(*) from public.dfp_srv_fila_pull('con_t17_ec', 10)) <> 0 then raise exception 'FALHOU: ENTREGUE (não terminal) liberou o próximo'; end if;
  raise notice 'ok: pull entrega 1 evento por documento (o de menor sequência) e a simulação à parte; envelope v2 completo (fuso do município, simulação vigente, tentativa); ack ENTREGUE idempotente; o próximo só sai depois da conclusão';
end $$;
-- retorno conclui o evento de origem; o município vem do conector (o corpo dizia manaus-am)
do $$
declare r jsonb; e jsonb;
begin
  r := public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.contribuinte_verificado', 't17_a1', current_setting('teste.u1')::uuid,
         '{"situacao": "ENCONTRADO", "numcgm": 19}', '17171717-0000-4000-8000-000000000001'));
  if r->>'resultado' <> 'APLICADO' or r->'evento_origem'->>'status' <> 'CONCLUIDO' then raise exception 'FALHOU: retorno %', r; end if;
  if (select status || ':' || (concluido_em is not null) from public.dfp_eventos_saida where evento_uuid = current_setting('teste.u1')::uuid) <> 'CONCLUIDO:true' then
    raise exception 'FALHOU: evento de origem concluído'; end if;
  if (select tenant_id from public.dfp_eventos_entrada where evento_uuid = '17171717-0000-4000-8000-000000000001') <> 'niteroi-rj' then
    raise exception 'FALHOU: município da caixa de entrada veio do corpo'; end if;
  if (select count(*) from teste.t17_aplicados where tipo = 'ecidade.contribuinte_verificado' and entidade = 't17_a1' and conector = 'con_t17_ec'
        and payload->'dados'->>'numcgm' = '19' and payload->>'em_resposta_a' = current_setting('teste.u1')) <> 1 then
    raise exception 'FALHOU: o aplicador recebe o envelope completo'; end if;
  if not exists (select 1 from public.dfp_auditoria a where a.acao = 'INTEGRACAO_RETORNO' and a.entidade_tipo = 'documento' and a.entidade_id = 't17_a1'
                  and a.tenant_id = 'niteroi-rj') then raise exception 'FALHOU: auditoria do retorno com o id do documento (B16)'; end if;
  -- duplicado: não reaplica; conteúdo diferente com o mesmo UUID é sinalizado
  r := public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.contribuinte_verificado', 't17_a1', current_setting('teste.u1')::uuid,
         '{"situacao": "ENCONTRADO", "numcgm": 19}', '17171717-0000-4000-8000-000000000001'));
  if r->>'resultado' <> 'IGNORADO_DUPLICADO' or r->>'resultado_original' <> 'APLICADO' or r ? 'payload_divergente' then raise exception 'FALHOU: duplicado %', r; end if;
  r := public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.contribuinte_verificado', 't17_a1', null, '{"numcgm": 99}', '17171717-0000-4000-8000-000000000001'));
  if r->>'resultado' <> 'IGNORADO_DUPLICADO' or not (r->>'payload_divergente')::boolean then raise exception 'FALHOU: duplicado divergente %', r; end if;
  if (select count(*) from teste.t17_aplicados where tipo = 'ecidade.contribuinte_verificado') <> 1 then raise exception 'FALHOU: duplicado reaplicado'; end if;
  -- com o 1º concluído, o 2º do documento sai
  select x into e from public.dfp_srv_fila_pull('con_t17_ec', 10) x;
  if e->>'evento' <> 'ecidade.situacao_solicitada' or (e->>'sequencia_entidade')::int <> 2 then raise exception 'FALHOU: próximo da sequência %', e; end if;
  perform set_config('teste.u3', e->>'evento_uuid', false);
  raise notice 'ok: retorno conclui o evento de origem, município sempre do conector (o do corpo é ignorado), aplicador recebe o envelope, auditoria com o id do documento (B16); duplicado não reaplica e conteúdo divergente é sinalizado';
end $$;
select teste.deve_falhar($q$select public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.debito_lancado', 't17_m1', null, '{}'))$q$, 'não pertence ao município');
select teste.deve_falhar($q$select public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('sei.documento_registrado', 't17_a1', null, '{}'))$q$, 'não é retorno do sistema');
select teste.deve_falhar($q$select public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.debito_lancado', 't17_a1', null, '{}') || '{"versao": 1}')$q$, 'CONTRATO_VERSAO_NAO_SUPORTADA');
select teste.deve_falhar($q$select public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.debito_lancado', 't17_a1', null, '{}') - 'evento_uuid')$q$, 'evento_uuid');
select teste.deve_falhar(format($q$select public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.diagnostico', null, null, '{"x": "%s"}'))$q$, repeat('y', 263000)), '256 KB');
select teste.deve_falhar($q$select public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.debito_lancado', 't17_a1', null, '[]'))$q$, 'dados deve ser objeto');
select teste.deve_falhar($q$select public.dfp_srv_integracao_retorno('con_t17_gen', teste.env17('ecidade.debito_lancado', 't17_a1', null, '{}'))$q$, 'sem retorno automático');
reset role;
-- evento de outro conector como em_resposta_a: recusado; UUID desconhecido: aceito sem marcar nada
insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload, evento_uuid)
values ('niteroi-rj', 'con_t17_gen', 'documento.assinado', 't17_a1', '{}', '17171717-0000-4000-8000-0000000000aa');
set role service_role;
select teste.deve_falhar($q$select public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.situacao_atualizada', 't17_a1', '17171717-0000-4000-8000-0000000000aa', '{}'))$q$, 'outro conector');
do $$
declare r jsonb;
begin
  r := public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.situacao_atualizada', 't17_a1', gen_random_uuid(), '{"situacao": "LANCADO"}'));
  if r->>'resultado' <> 'APLICADO' or r ? 'evento_origem' then raise exception 'FALHOU: em_resposta_a desconhecido %', r; end if;
  -- evento desconhecido: guardado e recusado (não 400), com pendência para reaplicar depois de atualizar o DFP
  r := public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.coisa_nova', 't17_a1', null, '{}', '17171717-0000-4000-8000-000000000002'));
  if r->>'resultado' <> 'REJEITADO' or r->>'erro' not like '%desconhecido%' then raise exception 'FALHOU: evento desconhecido %', r; end if;
  if not exists (select 1 from public.dfp_integracao_pendencias where tipo = 'RETORNO_REJEITADO' and documento_id = 't17_a1' and status = 'ABERTA') then
    raise exception 'FALHOU: pendência do retorno recusado'; end if;
  -- aplicador que falha: retorno guardado como REJEITADO, evento de origem concluído mesmo assim (o destino fez a parte dele)
  perform set_config('teste.aplicar17', 'ERRO', false);
  r := public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.situacao_atualizada', 't17_a1', current_setting('teste.u3')::uuid, '{"situacao": "PAGO"}',
         '17171717-0000-4000-8000-000000000003'));
  if r->>'resultado' <> 'REJEITADO' or r->>'erro' not like '%falha simulada%' or r->'evento_origem'->>'status' <> 'CONCLUIDO' then raise exception 'FALHOU: aplicador com erro %', r; end if;
  -- aplicador que devolve PENDENCIA (ex.: migração B ausente) e valor inválido
  perform set_config('teste.aplicar17', 'PENDENCIA', false);
  r := public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.situacao_atualizada', 't17_a2', null, '{"situacao": "LANCADO"}', '17171717-0000-4000-8000-000000000004'));
  if r->>'resultado' <> 'PENDENCIA' then raise exception 'FALHOU: aplicador PENDENCIA %', r; end if;
  perform set_config('teste.aplicar17', 'QUALQUER', false);
  r := public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.situacao_atualizada', 't17_a2', null, '{}', '17171717-0000-4000-8000-000000000005'));
  if r->>'resultado' <> 'REJEITADO' or r->>'erro' not like '%resultado inválido%' then raise exception 'FALHOU: resultado inválido do aplicador %', r; end if;
  perform set_config('teste.aplicar17', '', false);
  raise notice 'ok: em_resposta_a de outro conector recusado; desconhecido aceito sem marcar; evento fora do catálogo e falha do aplicador ficam guardados como REJEITADO com pendência; PENDENCIA e resultado inválido tratados';
end $$;
reset role;
-- caixa de entrada é somente acréscimo
select teste.deve_falhar($q$update public.dfp_eventos_entrada set payload = '{}' where evento_uuid = '17171717-0000-4000-8000-000000000001'$q$, 'só é apagado pelo expurgo');
select teste.deve_falhar($q$update public.dfp_eventos_entrada set resultado = 'REJEITADO' where evento_uuid = '17171717-0000-4000-8000-000000000001'$q$, 'já foi registrado');
select teste.deve_falhar($q$update public.dfp_eventos_entrada set tenant_id = 'manaus-am' where evento_uuid = '17171717-0000-4000-8000-000000000001'$q$, 'imutável');
select teste.deve_falhar($q$delete from public.dfp_eventos_entrada where evento_uuid = '17171717-0000-4000-8000-000000000001'$q$, 'somente acréscimo');
-- reaplicar: PENDENCIA → APLICADO (uma vez); APLICADO não se reaplica. A tela acha os ids no painel (retornos não aplicados)
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb; v_id bigint; v_e4 bigint; v_e3 bigint;
begin
  r := public.dfp_admin_integracao_painel();
  select (x->>'id')::bigint into v_e4 from jsonb_array_elements(r->'retornos_nao_aplicados') x where x->>'resultado' = 'PENDENCIA' and x->>'documento_id' = 't17_a2';
  select (x->>'id')::bigint into v_e3 from jsonb_array_elements(r->'retornos_nao_aplicados') x where x->>'resultado' = 'REJEITADO' and x->>'erro' like '%falha simulada%';
  if v_e4 is null or v_e3 is null or r::text like '%"payload"%' then raise exception 'FALHOU: retornos não aplicados no painel %', r->'retornos_nao_aplicados'; end if;
  r := public.dfp_admin_reaplicar_retorno(v_e4);
  if r->>'resultado' <> 'APLICADO' then raise exception 'FALHOU: reaplicar %', r; end if;
  begin
    perform public.dfp_admin_reaplicar_retorno(v_e4);
    raise exception 'FALHOU: reaplicou retorno já aplicado';
  exception when others then if sqlerrm not like '%só se reaplica%' then raise; end if;
  end;
  -- pendência do retorno que falhou: "Reenviar" reaplica e fecha
  select id into v_id from public.dfp_integracao_pendencias where tipo = 'RETORNO_REJEITADO' and status = 'ABERTA' and detalhe->>'entrada_id' = v_e3::text;
  r := public.dfp_admin_resolver_pendencia(v_id, 'REENVIAR', '{}');
  if r->>'status' <> 'RESOLVIDA' or r->'resultado'->>'resultado' <> 'APLICADO' then raise exception 'FALHOU: reenviar retorno pela pendência %', r; end if;
  raise notice 'ok: caixa de entrada imutável (conteúdo, resultado, município; exclusão só no expurgo); reaplicar só o que não foi aplicado; a pendência do retorno reaplica e fecha';
end $$;
reset role;
select teste.verdade((select reaplicacoes from public.dfp_eventos_entrada where evento_uuid = '17171717-0000-4000-8000-000000000004') = 1
  and exists (select 1 from public.dfp_auditoria where acao = 'INTEGRACAO_RETORNO_REAPLICADO' and detalhes->>'evento_uuid' = '17171717-0000-4000-8000-000000000004'),
  'reaplicação contada e auditada (INTEGRACAO_RETORNO_REAPLICADO)');

-- rejeições: ack (agente) e retorno (e-Cidade) → REJEITADO + pendência pelo código; ADIAR; isolamento do ack
set role service_role;
do $$
declare e jsonb; r jsonb; v_u text; v_id bigint;
begin
  -- a2#1 (ENTREGUE): o e-Cidade recusa com CGM_AMBIGUO
  r := public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.lancamento_rejeitado', 't17_a2', current_setting('teste.u2')::uuid,
         '{"codigo": "CGM_AMBIGUO", "mensagem": "2 CGM para o CNPJ", "definitivo": true}'));
  if r->'evento_origem'->>'status' <> 'REJEITADO' then raise exception 'FALHOU: rejeição pelo retorno %', r; end if;
  if (select resposta->>'codigo' || ':' || (resposta->>'definitivo') from public.dfp_eventos_saida where evento_uuid = current_setting('teste.u2')::uuid) <> 'CGM_AMBIGUO:true'
     or not exists (select 1 from public.dfp_integracao_pendencias where tipo = 'CGM_AMBIGUO' and documento_id = 't17_a2' and codigo = 'CGM_AMBIGUO' and status = 'ABERTA') then
    raise exception 'FALHOU: pendência CGM_AMBIGUO pelo código'; end if;
  -- a1#2 (RESERVADO): GERAARRECAD_9 (prefixo) → LANCAMENTO_REJEITADO, não definitivo
  r := public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.lancamento_rejeitado', 't17_a1', current_setting('teste.u3')::uuid, '{"codigo": "GERAARRECAD_9"}'));
  -- (u3 já estava CONCLUIDO pelo retorno anterior: um retorno tardio não muda evento terminal)
  if (select status from public.dfp_eventos_saida where evento_uuid = current_setting('teste.u3')::uuid) <> 'CONCLUIDO' then raise exception 'FALHOU: retorno tardio mudou evento terminal'; end if;
  -- a simulação (reservada no 1º pull) é recusada pelo agente no ack (contrato desconhecido) → REJEITADO + pendência genérica
  select jsonb_build_object('evento_uuid', x.evento_uuid) into e from public.dfp_eventos_saida x where x.evento_uuid = current_setting('teste.u_sim')::uuid and x.status = 'RESERVADO';
  if e is null then raise exception 'FALHOU: simulação reservada'; end if;
  r := public.dfp_srv_fila_ack('con_t17_ec', jsonb_build_array(jsonb_build_object('evento_uuid', e->>'evento_uuid', 'status', 'REJEITADO',
         'codigo', 'CONTRATO_VERSAO_NAO_SUPORTADA', 'motivo', 'schema desconhecido')));
  if r->'itens'->0->>'resultado' <> 'REJEITADO' or r->'itens'->0->>'status' <> 'REJEITADO' then raise exception 'FALHOU: ack REJEITADO %', r; end if;
  if not exists (select 1 from public.dfp_integracao_pendencias where tipo = 'LANCAMENTO_REJEITADO' and documento_id = 't17_a1' and codigo = 'CONTRATO_VERSAO_NAO_SUPORTADA') then
    raise exception 'FALHOU: pendência do ack REJEITADO'; end if;
  -- ADIAR (impressões digitais divergentes): volta à fila sem gastar entrega e não sai antes do prazo
  perform app.integracao_enfileirar('niteroi-rj', 'ECIDADE', 'contribuinte.verificar', 't17_a3', 'niteroi-rj:t17_a3:contribuinte.verificar:v1', '{}');
  select x into e from public.dfp_srv_fila_pull('con_t17_ec', 10) x;
  v_u := e->>'evento_uuid';
  r := public.dfp_srv_fila_ack('con_t17_ec', jsonb_build_array(jsonb_build_object('evento_uuid', v_u, 'status', 'ADIAR', 'codigo', 'FINGERPRINT_DIVERGENTE', 'adiar_segundos', 3600)));
  if r->'itens'->0->>'resultado' <> 'ADIADO'
     or (select status || ':' || entregas || ':' || adiamentos || ':' || (proxima_tentativa_em > now() + interval '59 minutes') from public.dfp_eventos_saida where evento_uuid = v_u::uuid) <> 'PENDENTE:0:1:true' then
    raise exception 'FALHOU: ADIAR %', r; end if;
  if (select count(*) from public.dfp_srv_fila_pull('con_t17_ec', 10)) <> 0 then raise exception 'FALHOU: adiado saiu antes do prazo'; end if;
  -- ack: UUID de evento de outro conector, nunca entregue, inválido; lote grande
  r := public.dfp_srv_fila_ack('con_t17_ec', jsonb_build_array(jsonb_build_object('evento_uuid', '17171717-0000-4000-8000-0000000000aa', 'status', 'ENTREGUE'),
         jsonb_build_object('evento_uuid', 'nao-e-uuid', 'status', 'ENTREGUE'), jsonb_build_object('evento_uuid', v_u, 'status', 'ENTREGUE')));
  if r->'itens'->0->>'resultado' <> 'NAO_ENCONTRADO' or r->'itens'->1->>'resultado' <> 'INVALIDO' or r->'itens'->2->>'resultado' <> 'IGNORADO' then
    raise exception 'FALHOU: ack de terceiro/inválido/nunca entregue %', r; end if;
  if (select status from public.dfp_eventos_saida where evento_uuid = '17171717-0000-4000-8000-0000000000aa') <> 'PENDENTE' then
    raise exception 'FALHOU: ack mexeu em evento de outro conector'; end if;
  raise notice 'ok: recusa do e-Cidade (retorno) e do agente (ack) → REJEITADO com pendência pelo código (CGM_AMBIGUO; genérica); retorno tardio não mexe em evento terminal';
  raise notice 'ok: ADIAR volta à fila sem gastar entrega e respeita o prazo; ack só vale para eventos do próprio conector (outro → NAO_ENCONTRADO), inválido e nunca entregue ignorados';
end $$;
select teste.deve_falhar(format($q$select public.dfp_srv_fila_ack('con_t17_ec', '%s')$q$, (select jsonb_agg(jsonb_build_object('evento_uuid', gen_random_uuid(), 'status', 'ENTREGUE')) from generate_series(1, 101))), 'no máximo 100');
reset role;
-- reserva expirada (10 min) e DEAD_LETTER após N entregas
select teste.verdade(app.integracao_enfileirar_conector('con_t17_ec', 'ecidade.situacao_solicitada', 't17_b1', 'niteroi-rj:t17_b1:ecidade.situacao_solicitada:1', '{}') is not null
  and app.integracao_enfileirar_conector('con_t17_ec', 'ecidade.situacao_solicitada', 't17_b1', 'niteroi-rj:t17_b1:ecidade.situacao_solicitada:1', '{}') is null,
  'enfileirar pelo conector devolve o id e nulo na chave repetida');
set role service_role;
do $$
declare e jsonb;
begin
  select x into e from public.dfp_srv_fila_pull('con_t17_ec', 10) x where x->'entidade'->>'id' = 't17_b1';
  if e is null then raise exception 'FALHOU: evento do t17_b1'; end if;
  perform set_config('teste.u_b1', e->>'evento_uuid', false);
end $$;
reset role;
update public.dfp_eventos_saida set reservado_em = now() - interval '11 minutes' where evento_uuid = current_setting('teste.u_b1')::uuid;
set role service_role;
do $$
declare e jsonb;
begin
  select x into e from public.dfp_srv_fila_pull('con_t17_ec', 10) x where x->'entidade'->>'id' = 't17_b1';
  if e->>'evento_uuid' <> current_setting('teste.u_b1') or (e->>'tentativa')::int <> 2 then raise exception 'FALHOU: reserva expirada volta à fila (%)', e; end if;
end $$;
reset role;
update public.dfp_eventos_saida set status = 'PENDENTE', reservado_em = null, entregas = 10 where evento_uuid = current_setting('teste.u_b1')::uuid;
set role service_role;
do $$
begin
  if exists (select 1 from public.dfp_srv_fila_pull('con_t17_ec', 10) x where x->'entidade'->>'id' = 't17_b1') then raise exception 'FALHOU: entregue 10x saiu de novo'; end if;
  if (select status from public.dfp_eventos_saida where evento_uuid = current_setting('teste.u_b1')::uuid) <> 'DEAD_LETTER'
     or not exists (select 1 from public.dfp_integracao_pendencias where tipo = 'DEAD_LETTER' and documento_id = 't17_b1' and codigo = 'ENTREGAS_ESGOTADAS') then
    raise exception 'FALHOU: DEAD_LETTER + pendência após 10 entregas'; end if;
  raise notice 'ok: reserva sem ack há mais de 10 min volta à fila (mesmo UUID, tentativa 2); 10 entregas sem conclusão → DEAD_LETTER com pendência';
end $$;
select teste.deve_falhar($q$select public.dfp_srv_fila_pull('con_t17_gen', 10)$q$, 'fora do modo PULL/DIRETO');
reset role;
update public.dfp_conectores set ativo = false where id = 'con_t17_ec';
set role service_role;
select teste.deve_falhar($q$select public.dfp_srv_fila_pull('con_t17_ec', 10)$q$, 'inativo');
reset role;
update public.dfp_conectores set ativo = true where id = 'con_t17_ec';
select teste.mod17('niteroi-rj', 'integracao_ecidade', false);
set role service_role;
select teste.deve_falhar($q$select public.dfp_srv_fila_pull('con_t17_ec', 10)$q$, 'inativo no município');
select teste.deve_falhar($q$select public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.diagnostico', null, null, '{}'))$q$, 'inativo no município');
reset role;
select teste.mod17('niteroi-rj', 'integracao_ecidade', true);

-- ------------------------------------------------------------------ 7. E11: ENTREGUE sem retorno
do $$
declare v_ec bigint; v_ec2 bigint; v_sei bigint;
begin
  v_ec := app.integracao_enfileirar_conector('con_t17_ec', 'ecidade.situacao_solicitada', 't17_a3', 'niteroi-rj:t17_a3:ecidade.situacao_solicitada:e11', '{}');
  v_ec2 := app.integracao_enfileirar_conector('con_t17_ec', 'ecidade.situacao_solicitada', 't17_b1', 'niteroi-rj:t17_b1:ecidade.situacao_solicitada:e11', '{}');
  v_sei := app.integracao_enfileirar_conector('con_t17_sei', 'sei.processo_verificar', 't17_a3', 'niteroi-rj:t17_a3:sei.processo_verificar:NIT-050133/000334/2026', '{"protocolo": "NIT-050133/000334/2026"}');
  if v_ec is null or v_ec2 is null or v_sei is null then raise exception 'FALHOU: preparação E11'; end if;
  update public.dfp_eventos_saida set status = 'ENTREGUE', entregas = 1, entregue_em = now() - interval '27 hours' where id in (v_ec, v_sei);
  update public.dfp_eventos_saida set status = 'ENTREGUE', entregas = 1, entregue_em = now() - interval '25 hours' where id = v_ec2;
  perform set_config('teste.e11', v_ec || ',' || v_ec2 || ',' || v_sei, false);
end $$;
-- ganchos B/C trocados por dublês nesta transação (um falha: a rotina continua)
create table teste.t17_rotinas (n bigint generated always as identity, nome text);
drop function if exists app.cobranca_rotina(text);
drop function if exists app.sei_rotina(text);
create function app.cobranca_rotina(p_tenant text default null) returns jsonb language plpgsql security definer set search_path = '' as $$
begin insert into teste.t17_rotinas (nome) values ('cobranca'); raise exception 'falha simulada da cobrança'; end $$;
create function app.sei_rotina(p_tenant text default null) returns jsonb language plpgsql security definer set search_path = '' as $$
begin insert into teste.t17_rotinas (nome) values ('sei'); return '{"ok": true}'; end $$;
set role service_role;
do $$
declare r jsonb; ids bigint[] := string_to_array(current_setting('teste.e11'), ',')::bigint[];
begin
  r := public.dfp_srv_integracao_rotina();
  if (select status || ':' || (entregue_em is null) from public.dfp_eventos_saida where id = ids[1]) <> 'PENDENTE:true'
     or (select status from public.dfp_eventos_saida where id = ids[2]) <> 'ENTREGUE'
     or (select status from public.dfp_eventos_saida where id = ids[3]) <> 'INCERTO'
     or not exists (select 1 from public.dfp_integracao_pendencias where tipo = 'SEI_INCERTO' and evento_saida_id = ids[3] and status = 'ABERTA') then
    raise exception 'FALHOU: E11 (%)', r; end if;
  if (r->>'entregues_vencidos')::int < 2 then raise exception 'FALHOU: contagem E11 %', r; end if;
  -- ganchos: o da cobrança falhou (registrado), o do SEI rodou; a rotina terminou (o resto foi feito)
  if jsonb_array_length(r->'erros') <> 1 or r->'erros'->0->>'etapa' <> 'cobranca_rotina' or r->'sei_rotina'->>'ok' <> 'true' then
    raise exception 'FALHOU: ganchos isolados %', r; end if;
  raise notice 'ok: E11 — ENTREGUE sem retorno há mais de 26 h: e-Cidade volta à fila (idempotente), SEI vira INCERTO com pendência; 25 h ainda aguarda';
  raise notice 'ok: rotina chama a cobrança (B) e o SEI (C) isolados: a falha de um não desfaz o resto';
end $$;
reset role;
do $$ begin
  if (select count(*) from teste.t17_rotinas) <> 1 then raise exception 'FALHOU: ganchos chamados (a falha da cobrança desfaz só a parte dela)'; end if;
end $$;
-- prazo configurável (entregue_max_horas = 2)
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.verdade((public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "config": {"instit": 1, "entregue_max_horas": 2}}')->>'status') = 'ok', 'prazo do ENTREGUE configurado (2 h)');
reset role;
update public.dfp_eventos_saida set status = 'ENTREGUE', entregue_em = now() - interval '3 hours' where id = (string_to_array(current_setting('teste.e11'), ','))[2]::bigint;
set role service_role;
do $$ begin
  perform public.dfp_srv_integracao_rotina();
  if (select status from public.dfp_eventos_saida where id = (string_to_array(current_setting('teste.e11'), ','))[2]::bigint) <> 'PENDENTE' then
    raise exception 'FALHOU: entregue_max_horas do conector'; end if;
  raise notice 'ok: prazo do ENTREGUE configurável por conector (entregue_max_horas)';
end $$;
reset role;

-- ------------------------------------------------------------------ 8. diagnóstico, reconciliação e SEI acesso negado
-- (revisão da 2.14) pendência CONFIG_INVALIDA aberta pela rejeição de um EVENTO (tem documento): o diagnóstico ok não pode fechá-la
select app.integracao_pendencia_abrir('niteroi-rj', 'CONFIG_INVALIDA', 'O DBA ainda não habilitou lançamentos reais', 'con_t17_ec', 't17_a3', null,
  'LANCAMENTO_REAL_DESABILITADO', '{"evento": "auto.definitivo", "definitivo": false}'::jsonb);
set role service_role;
do $$
declare r jsonb;
begin
  r := public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.diagnostico', null, null,
         ('{"ok": false, "versao_pacote": "1.0.0", "falhas": ["tg_arrecad_inc desabilitado"], "desvio_relogio_s": 400,
           "fingerprints": {"fc_geraarrecad(integer,integer,boolean,integer,boolean)": "' || repeat('1', 64) || '"}}')::jsonb));
  if not exists (select 1 from public.dfp_integracao_diagnosticos where conector_id = 'con_t17_ec' and not ok and versao_pacote = '1.0.0' and desvio_relogio_s = 400
                  and falhas = array['tg_arrecad_inc desabilitado'])
     or not exists (select 1 from public.dfp_integracao_pendencias where conector_id = 'con_t17_ec' and tipo = 'CONFIG_INVALIDA' and status = 'ABERTA')
     or not exists (select 1 from public.dfp_integracao_pendencias where conector_id = 'con_t17_ec' and tipo = 'RELOGIO_DESSINCRONIZADO' and status = 'ABERTA')
     or (select desvio_relogio_s from public.dfp_conectores where id = 'con_t17_ec') <> 400 then raise exception 'FALHOU: diagnóstico com falhas'; end if;
  r := public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.diagnostico', null, null,
         ('{"ok": true, "versao_pacote": "1.0.0", "desvio_relogio_s": 3, "fingerprints": {"fc_geraarrecad(integer,integer,boolean,integer,boolean)": "' || repeat('1', 64) || '"}}')::jsonb));
  if exists (select 1 from public.dfp_integracao_pendencias where conector_id = 'con_t17_ec' and tipo in ('CONFIG_INVALIDA', 'RELOGIO_DESSINCRONIZADO') and status = 'ABERTA'
              and documento_id is null) then
    raise exception 'FALHOU: diagnóstico ok fecha as pendências'; end if;
  raise notice 'ok: diagnóstico com falhas abre CONFIG_INVALIDA; desvio de relógio > 120 s abre RELOGIO_DESSINCRONIZADO; diagnóstico ok fecha as duas (E18)';
  if not exists (select 1 from public.dfp_integracao_pendencias where conector_id = 'con_t17_ec' and tipo = 'CONFIG_INVALIDA' and documento_id = 't17_a3'
                  and codigo = 'LANCAMENTO_REAL_DESABILITADO' and status = 'ABERTA') then
    raise exception 'FALHOU: diagnóstico ok fechou a pendência da rejeição de um evento (o auto ficaria sem lançamento e sem aviso)'; end if;
  -- o caminho fora do envelope (dfp_srv_integracao_diagnostico) segue a mesma regra
  perform public.dfp_srv_integracao_diagnostico('con_t17_ec', '{"ok": true, "versao_pacote": "1.0.0"}');
  if not exists (select 1 from public.dfp_integracao_pendencias where conector_id = 'con_t17_ec' and tipo = 'CONFIG_INVALIDA' and documento_id = 't17_a3' and status = 'ABERTA') then
    raise exception 'FALHOU: diagnóstico ok (fora do envelope) fechou a pendência da rejeição de um evento'; end if;
  raise notice 'ok: diagnóstico ok fecha só as pendências do próprio diagnóstico; a CONFIG_INVALIDA de rejeição de evento (com documento) continua aberta até o reenvio';
end $$;
reset role;
select teste.verdade(app.integracao_pendencia_resolver('niteroi-rj', 'CONFIG_INVALIDA', 'con_t17_ec', 't17_a3', 'teste', '{}') = 1, 'pendência do evento fechada pelo próprio teste (limpeza)');
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_aprovar_fingerprints('con_t17_ec', 'curta')$q$, 'mínimo 15');
select teste.verdade((public.dfp_admin_aprovar_fingerprints('con_t17_ec', 'Bateria E01-E37 executada na homologação de 01/12/2026')->'aprovados') is not null,
  'impressões digitais do último diagnóstico aprovadas pelo admin (com justificativa)');
reset role;
set role service_role;
do $$
declare r jsonb;
begin
  r := public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.diagnostico', null, null,
         ('{"ok": true, "fingerprints": {"fc_geraarrecad(integer,integer,boolean,integer,boolean)": "' || repeat('2', 64) || '"}}')::jsonb));
  if not exists (select 1 from public.dfp_integracao_pendencias where conector_id = 'con_t17_ec' and tipo = 'FINGERPRINT_DIVERGENTE' and status = 'ABERTA')
     or (select ok from public.dfp_integracao_diagnosticos where conector_id = 'con_t17_ec' order by id desc limit 1) then
    raise exception 'FALHOU: impressão digital divergente do aprovado'; end if;
  if not exists (select 1 from unnest(app.integracao_bloqueios_operacao('con_t17_ec')) b where b like '%impressões digitais%') then
    raise exception 'FALHOU: divergência bloqueia o lançamento real'; end if;
  -- reconciliação: resumo + pendências por documento; TITULAR_ALTERADO próprio; sem documento agregada; tipo desconhecido ignorado
  r := public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.reconciliacao_resultado', null, null,
         '{"data": "2026-12-01", "total": 3, "divergencias": [{"tipo": "SITUACAO_DIFERENTE", "documento_id": "t17_a1", "numpre": 1, "detalhe": "PAGO no e-Cidade"},
            {"tipo": "TITULAR_ALTERADO", "documento_id": "t17_a2", "numpre": 2}, {"tipo": "SO_NO_ECIDADE", "numpre": 9},
            {"tipo": "SO_NO_ECIDADE", "documento_id": "t17_m1", "numpre": 8}, {"tipo": "INVENTADO", "documento_id": "t17_a3"}]}'));
  if (select divergentes || ':' || total || ':' || data_referencia from public.dfp_integracao_reconciliacoes where conector_id = 'con_t17_ec' order by id desc limit 1) <> '5:3:2026-12-01'
     or not exists (select 1 from public.dfp_integracao_pendencias where tipo = 'DIVERGENCIA_RECONCILIACAO' and documento_id = 't17_a1' and codigo = 'SITUACAO_DIFERENTE')
     or not exists (select 1 from public.dfp_integracao_pendencias where tipo = 'TITULAR_ALTERADO' and documento_id = 't17_a2')
     or (select jsonb_array_length(detalhe->'itens') from public.dfp_integracao_pendencias where tipo = 'DIVERGENCIA_RECONCILIACAO' and documento_id is null
           and conector_id = 'con_t17_ec' and status = 'ABERTA') <> 2
     or exists (select 1 from public.dfp_integracao_pendencias where documento_id in ('t17_a3', 't17_m1') and tipo in ('DIVERGENCIA_RECONCILIACAO', 'TITULAR_ALTERADO')) then
    raise exception 'FALHOU: reconciliação'; end if;
  raise notice 'ok: impressão digital diferente da aprovada abre FINGERPRINT_DIVERGENTE e bloqueia o lançamento real';
  raise notice 'ok: reconciliação registrada; pendência por documento (TITULAR_ALTERADO à parte: E4); sem documento (ou de outro município) agregada; tipo desconhecido ignorado';
end $$;
reset role;
-- SEI: Fault de ACESSO pausa o conector (S06); incerto aguarda 1 h antes de reenviar
do $$ declare v_id bigint; begin
  v_id := app.integracao_enfileirar_conector('con_t17_sei', 'sei.processo_verificar', 't17_b1', 'niteroi-rj:t17_b1:sei.processo_verificar:NIT-050133/000001/2026', '{"protocolo": "NIT-050133/000001/2026"}');
  if v_id is null then raise exception 'FALHOU: leitura no SEI antes da liberação de escrita'; end if;
  v_id := app.integracao_enfileirar_conector('con_t17_sei', 'sei.processo_verificar', 't17_a2', 'niteroi-rj:t17_a2:sei.processo_verificar:NIT-050133/000002/2026', '{"protocolo": "NIT-050133/000002/2026"}');
  if v_id is null then raise exception 'FALHOU: segunda leitura no SEI'; end if;
end $$;
set role service_role;
do $$
declare e jsonb; r jsonb;
begin
  select x into e from public.dfp_srv_fila_pull('con_t17_sei', 10) x where x->'entidade'->>'id' = 't17_b1';
  if e ? 'dry_run' then raise exception 'FALHOU: envelope SEI com dry_run'; end if;
  r := public.dfp_srv_integracao_retorno('con_t17_sei', teste.env17('sei.operacao_rejeitada', 't17_b1', (e->>'evento_uuid')::uuid,
         '{"operacao": "consultarProcedimento", "fault_code": "SOAP-ENV:Server", "fault_string": "Acesso negado ao serviço", "classe": "ACESSO"}'));
  if (select pausado_motivo from public.dfp_conectores where id = 'con_t17_sei') not like 'SEI recusou o acesso%'
     or not exists (select 1 from public.dfp_integracao_pendencias where conector_id = 'con_t17_sei' and tipo = 'CONFIG_INVALIDA' and codigo = 'SEI_ACESSO_NEGADO')
     or (select status from public.dfp_eventos_saida where evento_uuid = (e->>'evento_uuid')::uuid) <> 'REJEITADO' then
    raise exception 'FALHOU: acesso negado no SEI pausa o conector'; end if;
  if (select count(*) from public.dfp_srv_fila_pull('con_t17_sei', 10)) <> 0 then raise exception 'FALHOU: conector pausado entregou eventos'; end if;
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.verdade((public.dfp_admin_retomar_conector('con_t17_sei')->>'pausado')::boolean = false, 'admin retoma o conector pausado');
reset role;
set role service_role;
do $$
declare e jsonb; r jsonb;
begin
  -- operação incerta (timeout depois do envio) → INCERTO + SEI_INCERTO; o PDF NÃO sai por causa de leitura nem de evento incerto
  -- (o pull anterior já reservou o evento do t17_a2 junto com o do t17_b1: um por documento, todos os documentos)
  select jsonb_build_object('evento_uuid', x.evento_uuid, 'status', x.status) into e from public.dfp_eventos_saida x
   where x.conector_id = 'con_t17_sei' and x.entidade_id = 't17_a2' and x.evento_tipo = 'sei.processo_verificar';
  if e->>'status' <> 'RESERVADO' then raise exception 'FALHOU: leitura do t17_a2 reservada no pull anterior (%)', e; end if;
  r := public.dfp_srv_integracao_retorno('con_t17_sei', teste.env17('sei.operacao_incerta', 't17_a2', (e->>'evento_uuid')::uuid,
         '{"operacao": "consultarProcedimento", "enviado_em": "2026-12-01T10:00:00-03:00", "marcador": "[DFP tenant=niteroi-rj doc=t17_a2]"}'));
  if (select status from public.dfp_eventos_saida where evento_uuid = (e->>'evento_uuid')::uuid) <> 'INCERTO'
     or not exists (select 1 from public.dfp_integracao_pendencias where tipo = 'SEI_INCERTO' and documento_id = 't17_a2' and codigo = 'SEI_TIMEOUT_APOS_ENVIO' and status = 'ABERTA') then
    raise exception 'FALHOU: operação incerta'; end if;
  if not exists (select 1 from public.dfp_integracao_pendencias where tipo = 'SEI_INCERTO' and documento_id = 't17_a2' and status = 'ABERTA'
                  and mensagem like '%procure no SEI pelo marcador [DFP tenant=niteroi-rj doc=t17_a2]%' and detalhe->>'marcador' = '[DFP tenant=niteroi-rj doc=t17_a2]') then
    raise exception 'FALHOU: a pendência SEI_INCERTO não mostra o marcador para a chefia procurar no SEI'; end if;
  perform teste.deve_falhar($q$select public.dfp_srv_integracao_pdf('con_t17_sei', 't17_a2')$q$, 'em andamento');
  perform set_config('teste.u_inc', e->>'evento_uuid', false);
  raise notice 'ok: SEI — acesso negado pausa o conector com pendência (S06) e nada sai até Retomar; operação incerta vira INCERTO com pendência (sem repetição automática)';
end $$;
reset role;

-- ------------------------------------------------------------------ 9. nonce e PDF
set role service_role;
do $$
begin
  update public.dfp_conectores set ultimo_contato_em = null where id = 'con_t17_ec';
  insert into public.dfp_integracao_nonces (conector_id, nonce, visto_em) values ('con_t17_ec', 'nonce-antigo-0000000017', now() - interval '25 minutes');
  if not public.dfp_srv_nonce_registrar('con_t17_ec', 'nonce-17-aaaaaaaaaaaaaaaa') then raise exception 'FALHOU: nonce novo'; end if;
  if public.dfp_srv_nonce_registrar('con_t17_ec', 'nonce-17-aaaaaaaaaaaaaaaa') then raise exception 'FALHOU: nonce repetido aceito (replay)'; end if;
  if public.dfp_srv_nonce_registrar('con_t17_ec', 'curto') or public.dfp_srv_nonce_registrar('con_t17_ec', 'nonce com espaço 1234567890')
     or public.dfp_srv_nonce_registrar('con_inexistente_17', 'nonce-17-bbbbbbbbbbbbbbbb') then raise exception 'FALHOU: nonce inválido aceito'; end if;
  if exists (select 1 from public.dfp_integracao_nonces where nonce = 'nonce-antigo-0000000017') then raise exception 'FALHOU: nonce vencido não apagado'; end if;
  if public.dfp_srv_nonce_registrar('con_t17_sei', 'nonce-17-aaaaaaaaaaaaaaaa') is distinct from true then raise exception 'FALHOU: nonce é por conector'; end if;
  if (select ultimo_contato_em from public.dfp_conectores where id = 'con_t17_ec') is null then raise exception 'FALHOU: nonce válido marca contato'; end if;
  raise notice 'ok: nonce — repetido recusado (replay), formato/conector inválidos recusados, vencidos apagados, por conector; o nonce válido (pós-HMAC) marca o contato';
end $$;
-- PDF (B10 + revisão da 2.14): nunca para o conector do e-Cidade nem para o genérico, mesmo com evento do documento em andamento
reset role;
do $$ declare v bigint; begin
  v := app.integracao_enfileirar_conector('con_t17_ec', 'contribuinte.verificar', 't17_g1', 'niteroi-rj:t17_g1:contribuinte.verificar:pdf17', '{}');
  if v is null then raise exception 'FALHOU: cenário — evento do e-Cidade para o teste do PDF'; end if;
  update public.dfp_eventos_saida set status = 'RESERVADO', reservado_em = now() where id = v;
  perform teste.deve_falhar($q$select public.dfp_srv_integracao_pdf('con_t17_ec', 't17_g1')$q$, 'só para o conector do SEI');
  update public.dfp_eventos_saida set status = 'ENTREGUE', entregue_em = now() where id = v;
  perform teste.deve_falhar($q$select public.dfp_srv_integracao_pdf('con_t17_ec', 't17_g1', 'COMPROVANTE_CIENCIA')$q$, 'só para o conector do SEI');
  delete from public.dfp_eventos_saida where id = v;   -- não deixa rastro na sequência do documento (o E3 adiante conta com ela)
end $$;
set role service_role;
select teste.deve_falhar($q$select public.dfp_srv_integracao_pdf('con_t17_ec', 't17_g1')$q$, 'só para o conector do SEI');
select teste.deve_falhar($q$select public.dfp_srv_integracao_pdf('con_t17_gen', 't17_a1')$q$, 'inexistente ou inativo');
select teste.deve_falhar($q$select public.dfp_srv_integracao_pdf('con_t17_sei', 't17_a3', 'OUTRO')$q$, 'papel do arquivo');
select teste.deve_falhar($q$select public.dfp_srv_integracao_pdf('con_t17_sei', 't17_a3')$q$, 'em andamento');
select teste.deve_falhar($q$select public.dfp_srv_integracao_pdf('con_t17_sei', 't17_m1')$q$, 'em andamento');
select teste.verdade(true, 'PDF negado ao conector do e-Cidade (mesmo com evento do documento em andamento), ao genérico, a papel inválido, a documento sem envio de arquivo e a documento de outro município');
reset role;

-- ------------------------------------------------------------------ 10. rotina: sem contato, DEAD_LETTER, expurgo, ocupado
update public.dfp_conectores set ultimo_contato_em = now() - interval '3 hours' where id = 'con_t17_sei';
insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload, status, ultimo_erro, evento_uuid)
values ('niteroi-rj', 'con_t17_gen', 'documento.cancelado', 't17_g1', '{}', 'DEAD_LETTER', 'HTTP 410', '17171717-0000-4000-8000-0000000000dd');
-- expurgo: concluído há 40 dias (sai), recusado há 40 dias (fica: 3× a retenção), recusado há 100 dias (sai), retorno processado há 40 dias (sai)
insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload, status, concluido_em, atualizado_em, evento_uuid) values
  ('niteroi-rj', 'con_t17_ec', 'contribuinte.verificar', 't17_g1', '{"cpf": "PII-ANTIGA"}', 'CONCLUIDO', now() - interval '40 days', now() - interval '40 days', '17171717-0000-4000-8000-0000000000e1'),
  ('niteroi-rj', 'con_t17_ec', 'contribuinte.verificar', 't17_g1', '{"cpf": "PII-REJ-40"}', 'REJEITADO', now() - interval '40 days', now() - interval '40 days', '17171717-0000-4000-8000-0000000000e2'),
  ('niteroi-rj', 'con_t17_ec', 'contribuinte.verificar', 't17_g1', '{"cpf": "PII-REJ-100"}', 'REJEITADO', now() - interval '100 days', now() - interval '100 days', '17171717-0000-4000-8000-0000000000e3');
update public.dfp_eventos_saida set atualizado_em = now() - interval '40 days' where evento_uuid = '17171717-0000-4000-8000-0000000000e1';
update public.dfp_eventos_saida set atualizado_em = now() - interval '100 days' where evento_uuid = '17171717-0000-4000-8000-0000000000e3';
insert into public.dfp_eventos_entrada (tenant_id, conector_id, evento_uuid, evento_tipo, entidade_id, payload, payload_sha256, recebido_em, processado_em, resultado)
values ('niteroi-rj', 'con_t17_ec', '17171717-0000-4000-8000-0000000000e4', 'ecidade.contribuinte_verificado', 't17_g1', '{"dados": {"nome": "PII-ENTRADA"}}',
        encode(sha256(convert_to('{"dados": {"nome": "PII-ENTRADA"}}'::jsonb::text, 'UTF8')), 'hex'), now() - interval '41 days', now() - interval '40 days', 'APLICADO');
select set_config('teste.sha_e1', (select payload_sha256 from public.dfp_eventos_saida where evento_uuid = '17171717-0000-4000-8000-0000000000e1'), false);
set role service_role;
do $$
declare r jsonb;
begin
  r := public.dfp_srv_integracao_rotina();
  if not exists (select 1 from public.dfp_integracao_pendencias where tipo = 'CONECTOR_SEM_CONTATO' and conector_id = 'con_t17_sei' and status = 'ABERTA') then
    raise exception 'FALHOU: conector sem contato há 3 h (%)', r; end if;
  if not exists (select 1 from public.dfp_integracao_pendencias p join public.dfp_eventos_saida e on e.id = p.evento_saida_id
                  where p.tipo = 'DEAD_LETTER' and e.evento_uuid = '17171717-0000-4000-8000-0000000000dd' and p.status = 'ABERTA') then
    raise exception 'FALHOU: DEAD_LETTER do push vira pendência'; end if;
  if (select payload::text || ':' || payload_sha256 || ':' || (expurgado_em is not null) from public.dfp_eventos_saida where evento_uuid = '17171717-0000-4000-8000-0000000000e1')
     <> '{"expurgado": true}:' || current_setting('teste.sha_e1') || ':true'
     or (select payload->>'cpf' from public.dfp_eventos_saida where evento_uuid = '17171717-0000-4000-8000-0000000000e2') <> 'PII-REJ-40'
     or (select payload::text from public.dfp_eventos_saida where evento_uuid = '17171717-0000-4000-8000-0000000000e3') <> '{"expurgado": true}'
     or (select payload::text from public.dfp_eventos_entrada where evento_uuid = '17171717-0000-4000-8000-0000000000e4') <> '{"expurgado": true}'
     or (select payload_sha256 from public.dfp_eventos_entrada where evento_uuid = '17171717-0000-4000-8000-0000000000e4')
        <> encode(sha256(convert_to('{"dados": {"nome": "PII-ENTRADA"}}'::jsonb::text, 'UTF8')), 'hex') then
    raise exception 'FALHOU: expurgo LGPD (%)', r; end if;
  raise notice 'ok: rotina — conector PULL sem contato há mais de 2 h abre pendência; DEAD_LETTER (inclusive do push) vira pendência';
  raise notice 'ok: expurgo LGPD (L-02) — concluído após a retenção (30 dias), recusado após 3× a retenção, retorno processado; hash preservado';
end $$;
reset role;
-- a pendência do DEAD_LETTER resolvida não reabre; o contato retomado fecha a do agente
select set_config('teste.pend_dd', (select p.id::text from public.dfp_integracao_pendencias p join public.dfp_eventos_saida e on e.id = p.evento_saida_id
          where e.evento_uuid = '17171717-0000-4000-8000-0000000000dd' and p.status = 'ABERTA'), false);
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.verdade((public.dfp_admin_resolver_pendencia(current_setting('teste.pend_dd')::bigint, 'MARCAR_RESOLVIDA',
          '{"justificativa": "Webhook genérico desativado pelo município"}')->>'status') = 'RESOLVIDA', 'chefia resolve a pendência do DEAD_LETTER com justificativa');
reset role;
set role service_role;
do $$ begin
  perform public.dfp_srv_integracao_rotina();
  if exists (select 1 from public.dfp_integracao_pendencias p where p.tipo = 'DEAD_LETTER' and p.status = 'ABERTA' and p.detalhe->'eventos' @>
              to_jsonb((select id from public.dfp_eventos_saida where evento_uuid = '17171717-0000-4000-8000-0000000000dd'))) then
    raise exception 'FALHOU: pendência de DEAD_LETTER resolvida foi reaberta'; end if;
  perform public.dfp_srv_nonce_registrar('con_t17_sei', 'nonce-17-cccccccccccccccc');
  if exists (select 1 from public.dfp_integracao_pendencias where tipo = 'CONECTOR_SEM_CONTATO' and conector_id = 'con_t17_sei' and status = 'ABERTA') then
    raise exception 'FALHOU: contato retomado fecha a pendência'; end if;
  raise notice 'ok: pendência resolvida de DEAD_LETTER não reabre; contato retomado fecha CONECTOR_SEM_CONTATO sozinho';
end $$;
reset role;

-- ------------------------------------------------------------------ 11. gatilho genérico v2
update public.dfp_conectores set eventos = array['documento.*'] where id in ('con_t17_ec', 'con_t17_sei');   -- mesmo assinando, sistemas não recebem
-- só o gatilho da migração A dispara (os das migrações B/C ficam de fora desta verificação)
alter table public.dfp_documentos enable always trigger dfp_documentos_eventos;
set session_replication_role = replica;
update public.dfp_documentos set status_doc = 'ASSINADO' where id = 't17_g1';
update public.dfp_documentos set status_doc = 'ENVIADO' where id = 't17_g1';
set session_replication_role = origin;
alter table public.dfp_documentos enable trigger dfp_documentos_eventos;
do $$ begin
  if (select string_agg(evento_tipo || '@' || chave_idempotencia, ',' order by id) from public.dfp_eventos_saida where conector_id = 'con_t17_gen' and evento_tipo in ('documento.assinado', 'documento.enviado')
        and entidade_id = 't17_g1' and versao = 1) <> 'documento.assinado@niteroi-rj:t17_g1:documento.assinado:v1,documento.enviado@niteroi-rj:t17_g1:documento.enviado:v1' then
    raise exception 'FALHOU: genérico recebe documento.* com chave'; end if;
  if exists (select 1 from public.dfp_eventos_saida e join public.dfp_conectores c on c.id = e.conector_id where e.entidade_id = 't17_g1' and e.evento_tipo like 'documento.%'
              and c.sistema <> 'GENERICO') then raise exception 'FALHOU: documento.* foi a conector de sistema (L-01)'; end if;
  raise notice 'ok: gatilho de documentos v2 só alimenta conectores GENERICO (com chave de idempotência por status); e-Cidade/SEI nunca recebem documento.* (L-01)';
end $$;
update public.dfp_conectores set eventos = '{}' where id in ('con_t17_ec', 'con_t17_sei');

-- ------------------------------------------------------------------ 12. reprocessar, regerar (E17), descartar; pendências; vínculos
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$
declare r jsonb; v_id bigint; v_u uuid;
begin
  -- DEAD_LETTER: reenviar com o MESMO UUID (o agente devolve o resultado guardado, sem duplicar) e entregas zeradas
  select id, evento_uuid into v_id, v_u from public.dfp_eventos_saida where evento_uuid = current_setting('teste.u_b1')::uuid;
  r := public.dfp_admin_reprocessar_evento(v_id);
  if r->>'status' <> 'PENDENTE' or (r->>'evento_uuid')::uuid <> v_u
     or (select status || ':' || entregas from public.dfp_eventos_saida where id = v_id) <> 'PENDENTE:0'
     or exists (select 1 from public.dfp_integracao_pendencias where tipo = 'DEAD_LETTER' and evento_saida_id = v_id and status = 'ABERTA') then
    raise exception 'FALHOU: reprocessar DEAD_LETTER %', r; end if;
  -- INCERTO há menos de 1 h: ainda não
  begin
    perform public.dfp_admin_reprocessar_evento((select id from public.dfp_eventos_saida where evento_uuid = current_setting('teste.u_inc')::uuid));
    raise exception 'FALHOU: reenviou INCERTO antes de 1 h';
  exception when others then if sqlerrm not like '%aguarde 1 hora%' then raise; end if;
  end;
  -- REJEITADO definitivo de tipo regerável (auto.simular) sem o gancho da migração B: nem reenviar igual, nem regerar
  begin
    perform public.dfp_admin_reprocessar_evento((select id from public.dfp_eventos_saida where evento_uuid = current_setting('teste.u_sim')::uuid));
    raise exception 'FALHOU: reenviou recusa definitiva sem regerar (E17)';
  exception when others then if sqlerrm not like '%Regerar%' then raise; end if;
  end;
  begin
    perform public.dfp_admin_regerar_evento((select id from public.dfp_eventos_saida where evento_uuid = current_setting('teste.u_sim')::uuid));
    raise exception 'FALHOU: regerou sem o gancho';
  exception when others then if sqlerrm not like '%não pode ser regerado%' then raise; end if;
  end;
  raise notice 'ok: reprocessar DEAD_LETTER com o mesmo UUID (sem duplicar no destino); INCERTO só depois de 1 h; recusa definitiva de evento regerável exige Regerar (E17)';
end $$;
reset role;
update public.dfp_eventos_saida set atualizado_em = now() - interval '2 hours' where evento_uuid = current_setting('teste.u_inc')::uuid;
-- gancho de regeração (dublê da migração B): remonta os dados atuais
create function app.integracao_regerar_payload_ecidade(p_evento public.dfp_eventos_saida) returns jsonb language sql security definer set search_path = '' as $$
  select p_evento.payload || jsonb_build_object('regerado', true, 'valor', 1234.56) $$;
create table teste.t17_descartes (evento text, motivo text);
grant select on teste.t17_descartes to authenticated;
create function app.integracao_evento_descartado_ecidade(p_evento public.dfp_eventos_saida, p_motivo text) returns void language sql security definer set search_path = '' as $$
  insert into teste.t17_descartes values (p_evento.evento_tipo, p_motivo) $$;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$
declare r jsonb; v_id bigint; v_sha text; v_chave text; v_u uuid;
begin
  select id, payload_sha256, chave_idempotencia, evento_uuid into v_id, v_sha, v_chave, v_u from public.dfp_eventos_saida where evento_uuid = current_setting('teste.u_sim')::uuid;
  r := public.dfp_admin_regerar_evento(v_id);
  if r->>'status' <> 'PENDENTE' or (r->>'evento_uuid')::uuid = v_u or r->>'payload_sha256' = v_sha
     or (select chave_idempotencia || ':' || status || ':' || (regerado_em is not null) from public.dfp_eventos_saida where id = v_id)
        <> v_chave || ':PENDENTE:true'
     or not exists (select 1 from public.dfp_auditoria where acao = 'PAYLOAD_REGERADO' and entidade_id = 't17_a1' and detalhes->>'sha256_anterior' = v_sha
                     and detalhes->>'sha256' = r->>'payload_sha256') then raise exception 'FALHOU: regerar %', r; end if;
  begin
    perform public.dfp_admin_regerar_evento(v_id);
    raise exception 'FALHOU: regerou evento pendente';
  exception when others then if sqlerrm not like '%não pode ser regerado%' then raise; end if;
  end;
  -- INCERTO depois de 1 h: reenviar com NOVO UUID (mesma chave)
  select id, evento_uuid into v_id, v_u from public.dfp_eventos_saida where evento_uuid = current_setting('teste.u_inc')::uuid;
  r := public.dfp_admin_reprocessar_evento(v_id);
  if (r->>'evento_uuid')::uuid = v_u or (select status from public.dfp_eventos_saida where id = v_id) <> 'PENDENTE'
     or exists (select 1 from public.dfp_integracao_pendencias where tipo = 'SEI_INCERTO' and evento_saida_id = v_id and status = 'ABERTA') then
    raise exception 'FALHOU: reenviar INCERTO depois de 1 h %', r; end if;
  -- descartar: motivo obrigatório; gancho do sistema avisado; pendências do evento descartadas
  select id into v_id from public.dfp_eventos_saida where evento_uuid = current_setting('teste.u2')::uuid;   -- REJEITADO (CGM_AMBIGUO)
  begin perform public.dfp_admin_descartar_evento(v_id, 'curto'); raise exception 'FALHOU: descartou sem motivo';
  exception when others then if sqlerrm not like '%motivo do descarte%' then raise; end if; end;
  r := public.dfp_admin_descartar_evento(v_id, 'Lançado à mão pela Fazenda (processo 123)');
  if r->>'status' <> 'DESCARTADO' or (select count(*) from teste.t17_descartes where evento = 'contribuinte.verificar') <> 1 then raise exception 'FALHOU: descartar %', r; end if;
  begin perform public.dfp_admin_descartar_evento(v_id, 'de novo, já descartado'); raise exception 'FALHOU: descartou duas vezes';
  exception when others then if sqlerrm not like '%só se descarta%' then raise; end if; end;
  perform set_config('teste.id_sim', v_id::text, false);
  raise notice 'ok: E17 — Regerar remonta os dados atuais (gancho do sistema), novo UUID com a mesma chave, novo hash, auditado (PAYLOAD_REGERADO); só depois de recusa';
  raise notice 'ok: INCERTO reenviado depois de 1 h com novo UUID; descartar exige motivo, avisa o sistema (gancho) e não repete';
end $$;
reset role;
select teste.verdade((select (payload->>'regerado')::boolean and payload_sha256 = encode(sha256(convert_to(payload::text, 'UTF8')), 'hex')
                        from public.dfp_eventos_saida where evento_uuid = (select evento_uuid from public.dfp_eventos_saida where chave_idempotencia like 'niteroi-rj:t17_a1:auto.simular:%')),
  'payload regerado gravado com o hash recalculado pelo banco');
select set_config('teste.id_dd', (select id::text from public.dfp_eventos_saida where evento_uuid = '17171717-0000-4000-8000-0000000000dd'), false);
select set_config('teste.pend_nit', (select id::text from public.dfp_integracao_pendencias where tenant_id = 'niteroi-rj' and status = 'ABERTA' order by id limit 1), false);
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.deve_falhar(format($q$select public.dfp_admin_reprocessar_evento(%s)$q$, current_setting('teste.id_dd')), 'apenas administradores');
reset role;
select set_config('request.jwt.claim.sub', :'uid_m_adm', false);
set role authenticated;
select teste.deve_falhar(format($q$select public.dfp_admin_reprocessar_evento(%s)$q$, current_setting('teste.id_dd')), 'evento não encontrado');
select teste.deve_falhar(format($q$select public.dfp_admin_resolver_pendencia(%s, 'MARCAR_RESOLVIDA', '{"justificativa": "tentativa de outro município"}')$q$,
  current_setting('teste.pend_nit')), 'não encontrada');
reset role;
-- pendências: abertura acumulada, RLS, ações, ganchos
do $$
declare a bigint; b bigint;
begin
  a := app.integracao_pendencia_abrir('niteroi-rj', 'MAPA_AUSENTE', 'Infração sem de-para', 'con_t17_ec', 't17_g1', null, 'MAPA_AUSENTE', '{"chave_infracao": "art-1"}');
  b := app.integracao_pendencia_abrir('niteroi-rj', 'MAPA_AUSENTE', 'Infração sem de-para (2)', 'con_t17_ec', 't17_g1',
         (select id from public.dfp_eventos_saida where evento_uuid = '17171717-0000-4000-8000-0000000000e1'), 'MAPA_AUSENTE', '{}');
  if a <> b or (select ocorrencias || ':' || mensagem || ':' || jsonb_array_length(detalhe->'eventos') || ':' || (detalhe->>'chave_infracao')
                 from public.dfp_integracao_pendencias where id = a) <> '2:Infração sem de-para (2):1:art-1' then raise exception 'FALHOU: pendência acumulada'; end if;
  perform set_config('teste.pend', a::text, false);
  begin perform app.integracao_pendencia_abrir('niteroi-rj', 'MAPA_AUSENTE', 'x', 'con_t17_ec', 't17_m1'); raise exception 'FALHOU: pendência com documento de outro município';
  exception when others then if sqlerrm not like '%outro município%' then raise; end if; end;
  begin perform app.integracao_pendencia_abrir('manaus-am', 'MAPA_AUSENTE', 'x', 'con_t17_ec'); raise exception 'FALHOU: pendência com conector de outro município';
  exception when others then if sqlerrm not like '%outro município%' then raise; end if; end;
  begin perform app.integracao_pendencia_abrir('niteroi-rj', 'TIPO_INVENTADO', 'x'); raise exception 'FALHOU: tipo fora do catálogo';
  exception when foreign_key_violation then null; end;
  raise notice 'ok: pendência aberta de novo acumula (ocorrências, eventos, detalhe) em vez de duplicar; isolamento por município; tipo só do catálogo';
end $$;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ begin
  if (select count(*) from public.dfp_integracao_pendencias) <> 0 then raise exception 'FALHOU: fiscal lê pendências da integração'; end if;
end $$;
select teste.deve_falhar(format($q$select public.dfp_admin_resolver_pendencia(%s, 'MARCAR_RESOLVIDA', '{"justificativa": "fiscal tentando resolver"}')$q$, current_setting('teste.pend')), 'chefia');
reset role;
select set_config('request.jwt.claim.sub', :'uid_m_adm', false);
set role authenticated;
do $$ begin
  if exists (select 1 from public.dfp_integracao_pendencias where tenant_id = 'niteroi-rj') then raise exception 'FALHOU: Manaus lê pendências de Niterói'; end if;
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_sbx', false);
set role authenticated;
do $$ begin
  if (select count(*) from public.dfp_integracao_pendencias) <> 0 or (select count(*) from public.dfp_integracao_vinculos) <> 0 then
    raise exception 'FALHOU: sandbox lê pendências/vínculos'; end if;
end $$;
select teste.deve_falhar($q$select public.dfp_admin_integracao_painel()$q$, 'sandbox');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t17_sbx", "tipo": "WEBHOOK_GENERICO", "endpoint_url": "https://x.test"}')$q$, 'sandbox');
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb; v bigint := current_setting('teste.pend')::bigint;
begin
  if not exists (select 1 from public.dfp_integracao_pendencias where id = v) then raise exception 'FALHOU: chefia lê as pendências do município'; end if;
  begin perform public.dfp_admin_resolver_pendencia(v, 'INFORMAR_NUMCGM', '{"numcgm": 19}'); raise exception 'FALHOU: ação fora do tipo';
  exception when others then if sqlerrm not like '%não se aplica%' then raise; end if; end;
  begin perform public.dfp_admin_resolver_pendencia(v, 'MARCAR_RESOLVIDA', '{"justificativa": "curta"}'); raise exception 'FALHOU: resolver sem justificativa';
  exception when others then if sqlerrm not like '%mínimo 15%' then raise; end if; end;
  -- ação de domínio sem a migração B: recusada com orientação
  begin perform public.dfp_admin_resolver_pendencia((select id from public.dfp_integracao_pendencias where tipo = 'CGM_AMBIGUO' and documento_id = 't17_a2' and status = 'ABERTA'),
                  'INFORMAR_NUMCGM', '{"numcgm": 19}'); raise exception 'FALHOU: ação de domínio sem o gancho';
  exception when others then if sqlerrm not like '%depende da migração%' then raise; end if; end;
  r := public.dfp_admin_resolver_pendencia(v, 'MARCAR_RESOLVIDA', '{"justificativa": "De-para cadastrado pela Fazenda em 01/12"}');
  if r->>'status' <> 'RESOLVIDA' or not exists (select 1 from public.dfp_auditoria where acao = 'INTEGRACAO_PENDENCIA_RESOLVIDA' and entidade_id = 't17_g1') then
    raise exception 'FALHOU: resolver %', r; end if;
  begin perform public.dfp_admin_resolver_pendencia(v, 'DESCARTAR', '{"justificativa": "de novo, já resolvida"}'); raise exception 'FALHOU: resolveu duas vezes';
  exception when others then if sqlerrm not like '%já tratada%' then raise; end if; end;
  raise notice 'ok: chefia lê e resolve pendências (ação do tipo, justificativa, auditoria); fiscal, outro município e sandbox não leem nem resolvem; ação de domínio sem a migração B recusada';
end $$;
reset role;
-- gancho de domínio (dublê da migração B): mantém aberta ou resolve
create function app.integracao_resolver_pendencia_ecidade(p public.dfp_integracao_pendencias, p_acao text, p_dados jsonb) returns jsonb language sql security definer set search_path = '' as $$
  select case when (p_dados->>'numcgm')::int = 0 then '{"manter_aberta": true, "motivo": "CGM inexistente"}'::jsonb else jsonb_build_object('numcgm', p_dados->'numcgm') end $$;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb; v bigint := (select id from public.dfp_integracao_pendencias where tipo = 'CGM_AMBIGUO' and documento_id = 't17_a2' and status = 'ABERTA');
begin
  r := public.dfp_admin_resolver_pendencia(v, 'INFORMAR_NUMCGM', '{"numcgm": 0}');
  if r->>'status' <> 'ABERTA' then raise exception 'FALHOU: gancho manteve aberta %', r; end if;
  r := public.dfp_admin_resolver_pendencia(v, 'INFORMAR_NUMCGM', '{"numcgm": 19}');
  if r->>'status' <> 'RESOLVIDA' or r->'resultado'->>'numcgm' <> '19' then raise exception 'FALHOU: gancho resolveu %', r; end if;
  raise notice 'ok: ações de domínio vão ao gancho do sistema (mantém aberta ou resolve)';
end $$;
reset role;
-- "Reenviar" numa pendência de dados do lançamento SEM evento (MAPA_AUSENTE…): sem a migração B é recusado com orientação; com o
-- gancho da B (dublê aqui) reconstitui e envia — {manter_aberta: true} deixa a pendência aberta (pedido do lote B)
select set_config('teste.p_reenviar17', app.integracao_pendencia_abrir('niteroi-rj', 'MAPA_AUSENTE', 'Infração sem de-para', 'con_t17_ec', 't17_g1', null, 'MAPA_AUSENTE', '{}'::jsonb)::text, false);
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.deve_falhar(format($q$select public.dfp_admin_resolver_pendencia(%s, 'REENVIAR', '{}')$q$, current_setting('teste.p_reenviar17')), 'sem evento para reenviar');
reset role;
create function app.integracao_reenviar_pendencia_ecidade(p public.dfp_integracao_pendencias) returns jsonb language sql security definer set search_path = '' as $$
  select case when coalesce(current_setting('teste.reenviar17', true), '') = 'ok' then jsonb_build_object('status', 'ENVIADO', 'documento', p.documento_id, 'manter_aberta', false)
              else jsonb_build_object('status', 'PENDENCIA', 'codigo', 'MAPA_AUSENTE', 'manter_aberta', true) end $$;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb; v bigint := current_setting('teste.p_reenviar17')::bigint;
begin
  r := public.dfp_admin_resolver_pendencia(v, 'REENVIAR', '{}');
  if r->>'status' <> 'ABERTA' or r->'resultado'->>'codigo' <> 'MAPA_AUSENTE' or (select status from public.dfp_integracao_pendencias where id = v) <> 'ABERTA' then
    raise exception 'FALHOU: reenviar sem sucesso deveria manter a pendência aberta %', r; end if;
  if not exists (select 1 from public.dfp_auditoria a where a.acao = 'INTEGRACAO_PENDENCIA_TRATADA' and a.entidade_id = 't17_g1' and a.detalhes->>'acao' = 'REENVIAR') then
    raise exception 'FALHOU: tentativa de reenvio sem auditoria'; end if;
  perform set_config('teste.reenviar17', 'ok', false);
  r := public.dfp_admin_resolver_pendencia(v, 'REENVIAR', '{}');
  if r->>'status' <> 'RESOLVIDA' or r->'resultado'->>'status' <> 'ENVIADO' or (select status from public.dfp_integracao_pendencias where id = v) <> 'RESOLVIDA' then
    raise exception 'FALHOU: reenviar com sucesso deveria resolver a pendência %', r; end if;
  raise notice 'ok: Reenviar em pendência sem evento (MAPA_AUSENTE…) — recusado sem a migração da cobrança; com ela reconstitui e envia (mantém aberta quando ainda não dá; resolve quando envia)';
end $$;
reset role;
-- vínculos: coerência e leitura
insert into public.dfp_integracao_vinculos (tenant_id, conector_id, documento_id, sistema, chave_externa, dados, situacao_externa)
values ('niteroi-rj', 'con_t17_ec', 't17_a1', 'ECIDADE', '424242', '{"numpar": [1], "numcgm": 19}', 'LANCADO');
select teste.deve_falhar($q$insert into public.dfp_integracao_vinculos (tenant_id, conector_id, documento_id, sistema, chave_externa) values ('niteroi-rj', 'con_t17_ec', 't17_a2', 'ECIDADE', '424242')$q$, 'duplicate key');
select teste.deve_falhar($q$insert into public.dfp_integracao_vinculos (tenant_id, conector_id, documento_id, sistema) values ('niteroi-rj', 'con_t17_ec', 't17_m1', 'ECIDADE')$q$, 'outro município');
select teste.deve_falhar($q$insert into public.dfp_integracao_vinculos (tenant_id, conector_id, documento_id, sistema) values ('niteroi-rj', 'con_t17_ec', 't17_a2', 'SEI')$q$, 'conector do sistema');
select teste.deve_falhar($q$insert into public.dfp_integracao_vinculos (tenant_id, conector_id, documento_id, sistema) values ('manaus-am', 'con_t17_ec', 't17_m1', 'ECIDADE')$q$, 'outro município');
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ begin
  if (select count(*) from public.dfp_integracao_vinculos where documento_id = 't17_a1') <> 1 then raise exception 'FALHOU: chefia lê o vínculo'; end if;
end $$;
reset role;
select teste.mod17('niteroi-rj', 'integracao_ecidade', false);
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ begin
  if (select count(*) from public.dfp_integracao_vinculos where documento_id = 't17_a1') <> 0 then raise exception 'FALHOU: vínculo visível sem o módulo'; end if;
end $$;
reset role;
select teste.mod17('niteroi-rj', 'integracao_ecidade', true);
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ begin
  if (select count(*) from public.dfp_integracao_vinculos) <> 0 then raise exception 'FALHOU: fiscal lê vínculos pela tabela'; end if;
  raise notice 'ok: vínculos — numpre único por município, coerência município/conector/sistema/documento; chefia lê (com o módulo), fiscal não';
end $$;
reset role;

-- ------------------------------------------------------------------ 13. homologação → lançamento real (E3, B-00, J2); SEI liberado
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.dfp_admin_solicitar_diagnostico('con_t17_ec');
  if r->>'status' <> 'PENDENTE' or (r->>'ja_pendente')::boolean
     or not exists (select 1 from public.dfp_eventos_saida where evento_uuid = (r->>'evento_uuid')::uuid and evento_tipo = 'ecidade.diagnostico_solicitado'
                     and chave_idempotencia like 'niteroi-rj::ecidade.diagnostico:%' and entidade_id is null) then raise exception 'FALHOU: pedir diagnóstico %', r; end if;
  if not (public.dfp_admin_solicitar_diagnostico('con_t17_ec')->>'ja_pendente')::boolean then raise exception 'FALHOU: diagnóstico repetido enfileirou outro'; end if;
  if (public.dfp_admin_solicitar_diagnostico('con_t17_sei')->>'status') <> 'PENDENTE' then raise exception 'FALHOU: descoberta do SEI'; end if;
  -- homologação exige diagnóstico sem falhas (o último tem impressão digital divergente)
  begin perform public.dfp_admin_homologar_conector('con_t17_ec', '{"referencia": "Ata 1/2026", "data": "2026-11-30"}'); raise exception 'FALHOU: homologou com diagnóstico com falhas';
  exception when others then if sqlerrm not like '%diagnóstico do agente sem falhas%' then raise; end if; end;
  perform public.dfp_admin_aprovar_fingerprints('con_t17_ec', 'Bateria E01-E37 refeita na versão nova do e-Cidade');
end $$;
reset role;
set role service_role;
select teste.verdade((public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.diagnostico', null, null,
          ('{"ok": true, "fingerprints": {"fc_geraarrecad(integer,integer,boolean,integer,boolean)": "' || repeat('2', 64) || '"}}')::jsonb))->>'resultado') = 'APLICADO',
  'diagnóstico sem falhas com as impressões digitais aprovadas');
reset role;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_homologar_conector('con_t17_ec', '{"referencia": "Ata", "data": "2099-01-01"}')$q$, 'no futuro');
select teste.deve_falhar($q$select public.dfp_admin_homologar_conector('con_t17_ec', '{"data": "2026-11-30"}')$q$, 'ata da homologação');
do $$
declare r jsonb;
begin
  r := public.dfp_admin_homologar_conector('con_t17_ec', '{"referencia": "Ata 1/2026 SMF-PGM-TI", "data": "2026-11-30", "participantes": "Fazenda, Procuradoria, TI"}');
  if not (r->>'homologado')::boolean or not exists (select 1 from jsonb_array_elements_text(r->'bloqueios_operacao') b where b like '%simulação%')
     or not exists (select 1 from jsonb_array_elements_text(r->'bloqueios_operacao') b where b like '%encargos%') then raise exception 'FALHOU: homologar %', r; end if;
  begin perform public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "config": {"instit": 1, "dry_run": false}}'); raise exception 'FALHOU: real sem lei dos encargos';
  exception when others then if sqlerrm not like '%encargos%' or sqlerrm like '%homologação registrada%' then raise exception 'FALHOU: motivo (J2): %', sqlerrm; end if; end;
end $$;
reset role;
update public.tenants set settings = jsonb_set(settings, '{cobranca}', coalesce(settings->'cobranca', '{}'::jsonb)
  || '{"fundamento": {"lei_encargos": "Lei Municipal 1.234/2026, art. 10"}}'::jsonb) where slug = 'niteroi-rj';
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.dfp_admin_salvar_conector('{"id": "con_t17_ec", "config": {"instit": 1, "dry_run": false}}');
  if jsonb_array_length(r->'bloqueios_operacao') <> 0 then raise exception 'FALHOU: lançamento real liberado %', r; end if;
  raise notice 'ok: homologação exige ata (no passado) e diagnóstico sem falhas; lançamento real exige homologação + lei dos encargos (J2) + diagnóstico ok';
end $$;
reset role;
do $$
declare n integer; e public.dfp_eventos_saida;
begin
  -- E3: a mesma chave do auto.definitivo recusada em simulação agora entra (não foi consumida)
  n := app.integracao_enfileirar('niteroi-rj', 'ECIDADE', 'auto.definitivo', 't17_a1', 'niteroi-rj:t17_a1:auto.definitivo:v1', '{"schema": "dfp.auto.definitivo/2"}');
  if n <> 1 then raise exception 'FALHOU: E3 — lançamento real depois da homologação'; end if;
  select * into e from public.dfp_eventos_saida where chave_idempotencia = 'niteroi-rj:t17_a1:auto.definitivo:v1';
  if (app.integracao_envelope(e)->>'dry_run')::boolean then raise exception 'FALHOU: envelope do real com dry_run'; end if;
  -- um lançamento real que é o primeiro da fila do seu documento (t17_g1): com a homologação revogada não pode sair
  n := app.integracao_enfileirar('niteroi-rj', 'ECIDADE', 'auto.definitivo', 't17_g1', 'niteroi-rj:t17_g1:auto.definitivo:v1', '{"schema": "dfp.auto.definitivo/2"}');
  if n <> 1 then raise exception 'FALHOU: real do t17_g1'; end if;
  select * into e from public.dfp_eventos_saida where chave_idempotencia = 'niteroi-rj:t17_g1:auto.definitivo:v1';
  perform set_config('teste.e_real', e.evento_uuid::text, false);
end $$;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.verdade((public.dfp_admin_homologar_conector('con_t17_ec', null)->>'homologado')::boolean = false, 'homologação revogada (volta à simulação)');
reset role;
set role service_role;
do $$ begin
  if exists (select 1 from public.dfp_srv_fila_pull('con_t17_ec', 100) x where x->>'evento_uuid' = current_setting('teste.e_real')) then
    raise exception 'FALHOU: evento de escrita entregue com o conector em simulação'; end if;
  if (select sequencia_entidade from public.dfp_eventos_saida where evento_uuid = current_setting('teste.e_real')::uuid) <> 1 then
    raise exception 'FALHOU: o real retido era o primeiro da fila do documento'; end if;
  if (select status from public.dfp_eventos_saida where evento_uuid = current_setting('teste.e_real')::uuid) <> 'PENDENTE' then raise exception 'FALHOU: evento real retido'; end if;
  if app.integracao_enfileirar('niteroi-rj', 'ECIDADE', 'auto.definitivo', 't17_a2', 'niteroi-rj:t17_a2:auto.definitivo:v1', '{}') <> 0 then
    raise exception 'FALHOU: enfileirou real depois de revogar'; end if;
  raise notice 'ok: E3 — depois da homologação a mesma chave entra e o envelope vai sem dry_run; revogada, o real não entra nem sai (fica retido) e a simulação volta';
end $$;
reset role;
-- SEI: escrita só com contrato do WSDL verificado + hipótese legal + órgão + homologação (S1, S3, D1)
do $$
declare n integer;
begin
  n := app.integracao_enfileirar('niteroi-rj', 'SEI', 'sei.documento_registrar', 't17_a3', 'niteroi-rj:t17_a3:sei.documento_registrar:bbbbbbbbbbbbbbbb', '{"papel": "ATO"}');
  if n <> 0 then raise exception 'FALHOU: escrita no SEI sem contrato verificado (S1)'; end if;
  if not exists (select 1 from unnest(app.integracao_bloqueios_operacao('con_t17_sei')) b where b like '%contrato%')
     or not exists (select 1 from unnest(app.integracao_bloqueios_operacao('con_t17_sei')) b where b like '%Informação Pessoal%') then
    raise exception 'FALHOU: motivos do SEI bloqueado'; end if;
  -- a descoberta (migração C) grava o contrato verificado; a tela grava a hipótese; a homologação libera
  update public.dfp_conectores set config = config || jsonb_build_object('contrato_wsdl_sha256', repeat('d', 64), 'contrato_verificado_em', '2026-12-01T10:00:00-03:00',
         'id_hipotese_legal', '34') where id = 'con_t17_sei';
end $$;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.verdade((public.dfp_admin_homologar_conector('con_t17_sei', '{"referencia": "Ata SEI 1/2026", "data": "2026-11-30"}')->>'homologado')::boolean,
  'SEI homologado depois do contrato do WSDL verificado');
reset role;
do $$ begin
  if app.integracao_enfileirar('niteroi-rj', 'SEI', 'sei.documento_registrar', 't17_a3', 'niteroi-rj:t17_a3:sei.documento_registrar:bbbbbbbbbbbbbbbb', '{"papel": "ATO"}') <> 1 then
    raise exception 'FALHOU: SEI liberado para escrita'; end if;
  raise notice 'ok: SEI — escrita só com WSDL da instância verificado (S1), hipótese "Informação Pessoal" (S3), sigla do órgão (D1) e homologação; leitura/descoberta antes disso';
end $$;
-- S1 (revisão da 2.14): o envelope do SEI leva a impressão do WSDL homologado VIGENTE no conector (decidida no pull); o do e-Cidade não
do $$ declare e public.dfp_eventos_saida; begin
  select * into e from public.dfp_eventos_saida where chave_idempotencia = 'niteroi-rj:t17_a3:sei.documento_registrar:bbbbbbbbbbbbbbbb';
  if app.integracao_envelope(e)->>'contrato_wsdl_sha256' is distinct from repeat('d', 64) then
    raise exception 'FALHOU: envelope do SEI sem a impressão do WSDL homologado: %', app.integracao_envelope(e) - 'dados'; end if;
  update public.dfp_conectores set config = config || jsonb_build_object('contrato_wsdl_sha256', repeat('e', 64)) where id = 'con_t17_sei';
  if app.integracao_envelope(e)->>'contrato_wsdl_sha256' <> repeat('e', 64) then raise exception 'FALHOU: a impressão do envelope é a vigente no pull (não a do enfileiramento)'; end if;
  update public.dfp_conectores set config = config - 'contrato_wsdl_sha256' where id = 'con_t17_sei';
  if app.integracao_envelope(e) ? 'contrato_wsdl_sha256' then raise exception 'FALHOU: envelope com impressão sem contrato verificado'; end if;
  update public.dfp_conectores set config = config || jsonb_build_object('contrato_wsdl_sha256', repeat('d', 64)) where id = 'con_t17_sei';
  if exists (select 1 from public.dfp_eventos_saida x where x.conector_id = 'con_t17_ec' and app.integracao_envelope(x) ? 'contrato_wsdl_sha256') then
    raise exception 'FALHOU: envelope do e-Cidade com campo do SEI'; end if;
  raise notice 'ok: S1 — o envelope do SEI informa a impressão do WSDL homologado vigente no conector (o executor confere antes de gravar; o agente não depende do diário)';
end $$;
-- SSRF (revisão da 2.14): no modo DIRETO a URL do SEI não pode ser a própria máquina nem link-local (metadados da nuvem)
do $$ declare u text; begin
  foreach u in array array['https://169.254.169.254/sei/ws/SeiWS.php', 'https://127.0.0.1:8443/sei/ws/SeiWS.php', 'https://localhost/sei/ws/SeiWS.php',
                           'https://LOCALHOST:443/x', 'https://[::1]/sei/ws/SeiWS.php', 'https://x@127.0.0.1/sei', 'https://a.localhost/x', 'https://0.0.0.0/x'] loop
    if cardinality(app.validar_config_conector('SEI', jsonb_build_object('url_ws', u), 'DIRETO')) = 0
       or cardinality(app.validar_config_conector('SEI', jsonb_build_object('url_wsdl', u), 'DIRETO')) = 0 then
      raise exception 'FALHOU: modo direto aceitou URL local/link-local: %', u; end if;
  end loop;
  foreach u in array array['https://sei.niteroi.exemplo.test/sei/ws/SeiWS.php', 'https://127.0.0.1.nip.io/sei/ws/SeiWS.php', 'https://sei.exemplo.test/localhost/x',
                           'https://1270.0.0.1.exemplo.test/x'] loop
    if cardinality(app.validar_config_conector('SEI', jsonb_build_object('url_ws', u), 'DIRETO')) <> 0 then
      raise exception 'FALHOU: modo direto recusou URL pública: % (%)', u, app.validar_config_conector('SEI', jsonb_build_object('url_ws', u), 'DIRETO'); end if;
  end loop;
  -- o agente (PULL) fala com a rede interna: a regra é só do modo direto
  if cardinality(app.validar_config_conector('SEI', '{"url_ws": "https://127.0.0.1:8443/sei/ws/SeiWS.php"}'::jsonb, 'PULL')) <> 0 then
    raise exception 'FALHOU: a regra de SSRF é só do modo direto'; end if;
  raise notice 'ok: SSRF — modo direto recusa URL do SEI na própria máquina ou link-local (169.254.169.254); o agente (PULL) pode usar a rede interna';
end $$;
-- PDF (B10 + revisão da 2.14): só o arquivo do sei.documento_registrar em andamento (RESERVADO/ENTREGUE), do papel pedido
set session_replication_role = replica;
insert into public.dfp_ciencia_comprovantes (ciencia_id, tenant_id, documento_id, numero, path, sha256, modelo_versao)
values (gen_random_uuid(), 'niteroi-rj', 't17_a3', 'AI-2026-9973/CC', 'niteroi-rj/ciencia/t17_a3-cc.pdf', repeat('c', 64), 'CC_V1');
set session_replication_role = origin;
do $$
declare r jsonb; v_ato bigint; v_cc bigint; v_and bigint; v_cc2 bigint; v_modo text := (select modo from public.dfp_conectores where id = 'con_t17_sei');
begin
  select id into v_ato from public.dfp_eventos_saida where chave_idempotencia = 'niteroi-rj:t17_a3:sei.documento_registrar:bbbbbbbbbbbbbbbb';
  update public.dfp_eventos_saida set payload = payload || '{"arquivo": {"papel": "ATO", "nome": "AI-2026-9973.pdf"}}' where id = v_ato;
  -- ainda na fila (PENDENTE): nada
  perform teste.deve_falhar($q$select public.dfp_srv_integracao_pdf('con_t17_sei', 't17_a3')$q$, 'em andamento');
  -- andamento reservado do mesmo documento não libera arquivo nenhum (nem que o payload traga um bloco "arquivo": vale o TIPO do evento)
  v_and := app.integracao_enfileirar_conector('con_t17_sei', 'sei.andamento_lancar', 't17_a3', 'niteroi-rj:t17_a3:sei.andamento:pdf17:1',
             '{"texto": "andamento", "arquivo": {"papel": "ATO"}}');
  update public.dfp_eventos_saida set status = 'RESERVADO', reservado_em = now() where id = v_and;
  perform teste.deve_falhar($q$select public.dfp_srv_integracao_pdf('con_t17_sei', 't17_a3')$q$, 'em andamento');
  perform teste.deve_falhar($q$select public.dfp_srv_integracao_pdf('con_t17_sei', 't17_a3', 'COMPROVANTE_CIENCIA')$q$, 'em andamento');
  -- RESERVADO (pull) e ENTREGUE (ack antes de gravar): sai o ATO, não o comprovante
  update public.dfp_eventos_saida set status = 'RESERVADO', reservado_em = now() where id = v_ato;
  r := public.dfp_srv_integracao_pdf('con_t17_sei', 't17_a3');
  if (r->>'assinado')::boolean is distinct from true or r->>'sha256' <> repeat('b', 64) or r->>'nome' <> 'AI-2026-9973.pdf' or r->>'bucket' <> 'dfp-documentos' then
    raise exception 'FALHOU: PDF assinado %', r; end if;
  perform teste.deve_falhar($q$select public.dfp_srv_integracao_pdf('con_t17_sei', 't17_a3', 'COMPROVANTE_CIENCIA')$q$, 'em andamento');
  update public.dfp_eventos_saida set status = 'ENTREGUE', entregue_em = now() where id = v_ato;
  if (public.dfp_srv_integracao_pdf('con_t17_sei', 't17_a3', 'ato')->>'papel') <> 'ATO' then raise exception 'FALHOU: PDF com o evento ENTREGUE'; end if;
  -- ENVIANDO só vale para conector PUSH (o middleware busca o PDF enquanto atende o webhook)
  update public.dfp_eventos_saida set status = 'ENVIANDO' where id = v_ato;
  if v_modo = 'PUSH' then
    if (public.dfp_srv_integracao_pdf('con_t17_sei', 't17_a3')->>'papel') <> 'ATO' then raise exception 'FALHOU: PDF com o evento ENVIANDO (PUSH)'; end if;
  else
    perform teste.deve_falhar($q$select public.dfp_srv_integracao_pdf('con_t17_sei', 't17_a3')$q$, 'em andamento');
  end if;
  -- INCERTO, CONCLUIDO, REJEITADO e DESCARTADO: não sai mais
  update public.dfp_eventos_saida set status = 'INCERTO' where id = v_ato;
  perform teste.deve_falhar($q$select public.dfp_srv_integracao_pdf('con_t17_sei', 't17_a3')$q$, 'em andamento');
  update public.dfp_eventos_saida set status = 'CONCLUIDO', concluido_em = now() where id = v_ato;
  perform teste.deve_falhar($q$select public.dfp_srv_integracao_pdf('con_t17_sei', 't17_a3')$q$, 'em andamento');
  -- comprovante de ciência: só com o envio DO COMPROVANTE em andamento
  v_cc := app.integracao_enfileirar_conector('con_t17_sei', 'sei.documento_registrar', 't17_a3', 'niteroi-rj:t17_a3:sei.documento_registrar:cccccccccccccccc',
            '{"papel": "COMPROVANTE_CIENCIA", "arquivo": {"papel": "COMPROVANTE_CIENCIA", "nome": "AI-2026-9973-CC.pdf"}}');
  update public.dfp_eventos_saida set status = 'ENTREGUE', entregue_em = now() where id = v_cc;
  r := public.dfp_srv_integracao_pdf('con_t17_sei', 't17_a3', 'COMPROVANTE_CIENCIA');
  if r->>'path' <> 'niteroi-rj/ciencia/t17_a3-cc.pdf' or r->>'sha256' <> repeat('c', 64) or r->>'bucket' <> 'dfp-documentos' or (r->>'assinado')::boolean then
    raise exception 'FALHOU: PDF do comprovante %', r; end if;
  perform teste.deve_falhar($q$select public.dfp_srv_integracao_pdf('con_t17_sei', 't17_a3')$q$, 'em andamento');   -- o ATO já foi concluído
  -- documento sem comprovante gerado: erro próprio (não confunde com falta de permissão)
  v_cc2 := app.integracao_enfileirar_conector('con_t17_sei', 'sei.documento_registrar', 't17_a2', 'niteroi-rj:t17_a2:sei.documento_registrar:dddddddddddddddd',
            '{"papel": "COMPROVANTE_CIENCIA", "arquivo": {"papel": "COMPROVANTE_CIENCIA"}}');
  update public.dfp_eventos_saida set status = 'RESERVADO', reservado_em = now() where id = v_cc2;
  perform teste.deve_falhar($q$select public.dfp_srv_integracao_pdf('con_t17_sei', 't17_a2', 'COMPROVANTE_CIENCIA')$q$, 'sem comprovante');
  -- envio "gerado no SEI" (sem arquivo) não libera PDF
  update public.dfp_eventos_saida set payload = payload - 'arquivo' where id = v_cc2;
  perform teste.deve_falhar($q$select public.dfp_srv_integracao_pdf('con_t17_sei', 't17_a2', 'COMPROVANTE_CIENCIA')$q$, 'em andamento');
  -- limpeza: os eventos de apoio saem da frente do restante do teste
  update public.dfp_eventos_saida set status = 'DESCARTADO', concluido_em = now() where id in (v_and, v_cc, v_cc2);
  update public.dfp_eventos_saida set status = 'PENDENTE', concluido_em = null, entregue_em = null, reservado_em = null where id = v_ato;
  raise notice 'ok: PDF só do sei.documento_registrar em andamento (RESERVADO/ENTREGUE; ENVIANDO só no PUSH), do papel pedido e do município do conector; andamento, leitura, INCERTO e evento concluído não liberam; assinado preferido; comprovante de ciência (B10)';
end $$;
-- mudar a instância do SEI derruba o contrato e a homologação
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_admin_salvar_conector('{"id": "con_t17_sei", "config": {"instancia_nome": "SEI LESTE", "preset": "SEI_LESTE", "orgao": {"sigla": "NIT"}, "id_hipotese_legal": "34",
          "url_ws": "https://outra-instancia.exemplo.test/sei/ws/SeiWS.php", "numeracao": {"regex": "^NIT-[0-9]{6}/[0-9]{6}/[0-9]{4}$"}}}');
  if not exists (select 1 from jsonb_array_elements_text(r->'avisos') a where a like '%instância do SEI alterada%')
     or (select config ? 'contrato_verificado_em' or config ? 'homologado_em' from public.dfp_conectores where id = 'con_t17_sei') then
    raise exception 'FALHOU: troca de instância %', r; end if;
  raise notice 'ok: trocar a URL da instância do SEI exige novo teste de contrato e nova homologação';
end $$;
reset role;

-- ------------------------------------------------------------------ 14. painel, detalhe do documento, isolamento entre municípios
update public.dfp_eventos_saida set payload = payload || '{"marcador_pii": "PII-PAINEL-17"}' where evento_uuid = current_setting('teste.u2')::uuid;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$
declare r jsonb; c jsonb;
begin
  r := public.dfp_admin_integracao_painel();
  if not (r->>'pode_administrar')::boolean then raise exception 'FALHOU: admin administra'; end if;
  select x into c from jsonb_array_elements(r->'conectores') x where x->>'id' = 'con_t17_ec';
  if c is null or c->>'sistema' <> 'ECIDADE' or (c->'fila'->>'PENDENTE')::int < 1 or c->'ultimo_diagnostico'->>'ok' <> 'true' or not (c->>'tem_segredo')::boolean
     or c->'ultima_reconciliacao' is null then raise exception 'FALHOU: cartão do conector %', c; end if;
  if r::text like '%PII-PAINEL-17%' or r::text like '%PII-17-A1%' or r::text like '%"payload"%' then raise exception 'FALHOU: painel expõe payload'; end if;
  if not exists (select 1 from jsonb_array_elements(r->'problemas') x where x->>'status' = 'REJEITADO' and x->'acoes' ? 'descartar') then
    raise exception 'FALHOU: problemas com ações'; end if;
  if not exists (select 1 from jsonb_array_elements(r->'pendencias') x where x->>'titulo' is not null and x->'acoes' is not null) then
    raise exception 'FALHOU: pendências com título e ações do catálogo'; end if;
  r := public.dfp_admin_integracao_painel('con_t17_sei');
  if jsonb_array_length(r->'conectores') <> 1 or exists (select 1 from jsonb_array_elements(r->'problemas') x where x->>'conector_id' <> 'con_t17_sei') then
    raise exception 'FALHOU: painel filtrado por conector'; end if;
end $$;
select teste.deve_falhar($q$select public.dfp_admin_integracao_painel('con_m')$q$, 'conector não encontrado');
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ begin
  if (public.dfp_admin_integracao_painel()->>'pode_administrar')::boolean then raise exception 'FALHOU: coordenador não administra'; end if;
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_integracao_painel()$q$, 'restrito à chefia');
do $$ declare r jsonb; begin
  r := public.dfp_documento_integracoes('t17_a1');
  if jsonb_array_length(r->'saida') < 3 or jsonb_array_length(r->'entrada') < 1 or r::text like '%PII-17-A1%' or r::text like '%"payload"%' then
    raise exception 'FALHOU: detalhe do documento para o fiscal autor %', r; end if;
  raise notice 'ok: painel (admin administra; coordenador lê; fiscal não) com conectores, fila, diagnóstico, reconciliação, problemas com ações e pendências do catálogo — nunca o payload';
  raise notice 'ok: detalhe do documento › Integrações para o fiscal autor: vínculos e linha do tempo de saída e entrada, sem payload';
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fb', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_documento_integracoes('t17_a1')$q$, 'não encontrado');
reset role;
select set_config('request.jwt.claim.sub', :'uid_m_adm', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_integracao_painel()$q$, 'não incluído no plano');
select teste.deve_falhar($q$select public.dfp_documento_integracoes('t17_a1')$q$, 'não encontrado');
reset role;
-- dois municípios com o e-Cidade ligado: cada conector só vê, confirma e devolve o que é do seu município
select teste.mod17('manaus-am', 'integracao_ecidade', true);
insert into public.dfp_conectores (id, tenant_id, tipo, nome, sistema, modo, ativo, config)
values ('con_t17_mec', 'manaus-am', 'ECIDADE', 'e-Cidade Manaus (teste 17)', 'ECIDADE', 'PULL', true, '{"dry_run": true}');
insert into public.dfp_conectores_segredos (conector_id, hmac_secret) values ('con_t17_mec', repeat('m', 64));
select teste.verdade(app.integracao_enfileirar('manaus-am', 'ECIDADE', 'contribuinte.verificar', 't17_m1', 'manaus-am:t17_m1:contribuinte.verificar:v1', '{}') = 1,
  'Manaus com o módulo enfileira para o próprio conector');
set role service_role;
do $$
declare e jsonb;
begin
  if exists (select 1 from public.dfp_srv_fila_pull('con_t17_ec', 100) x where x->>'tenant_id' <> 'niteroi-rj') then raise exception 'FALHOU: Niterói puxou evento de Manaus'; end if;
  select x into e from public.dfp_srv_fila_pull('con_t17_mec', 100) x;
  if e->>'tenant_id' <> 'manaus-am' or e->'entidade'->>'id' <> 't17_m1' then raise exception 'FALHOU: Manaus puxa o seu %', e; end if;
  if (public.dfp_srv_fila_ack('con_t17_ec', jsonb_build_array(jsonb_build_object('evento_uuid', e->>'evento_uuid', 'status', 'REJEITADO')))->'itens'->0->>'resultado') <> 'NAO_ENCONTRADO'
     or (select status from public.dfp_eventos_saida where evento_uuid = (e->>'evento_uuid')::uuid) <> 'RESERVADO' then
    raise exception 'FALHOU: Niterói confirmou evento de Manaus'; end if;
  perform teste.deve_falhar($q$select public.dfp_srv_integracao_retorno('con_t17_mec', teste.env17('ecidade.debito_lancado', 't17_a1', null, '{}'))$q$, 'não pertence ao município');
  perform teste.deve_falhar($q$select public.dfp_srv_integracao_pdf('con_t17_mec', 't17_a1')$q$, 'só para o conector do SEI');
  perform teste.deve_falhar(format($q$select public.dfp_srv_integracao_retorno('con_t17_ec', teste.env17('ecidade.situacao_atualizada', 't17_a1', %L, '{}'))$q$, e->>'evento_uuid'), 'outro conector');
  raise notice 'ok: isolamento — cada conector só puxa, confirma, devolve e baixa PDF do próprio município (F9)';
end $$;
reset role;

-- ------------------------------------------------------------------ 15. correções do ponta a ponta (lote J) e textos para pessoas
-- (no fim do teste de propósito: os pulls abaixo não mexem na fila que as seções anteriores conferem)
-- DEFEITO-J-3: o ack é amarrado à ENTREGA pela tentativa do envelope. Dois agentes do mesmo conector: A recebe a entrega 1, some
-- (VM pausada) e a reserva vence; B recebe o MESMO evento (entrega 2). O ack atrasado de A não vale para a entrega de B.
select set_config('teste.j3', app.integracao_enfileirar_conector('con_t17_ec', 'ecidade.reconciliacao_solicitada', null,
  'niteroi-rj::ecidade.reconciliacao_solicitada:j3', '{"lote": 1, "itens": []}')::text, false);
set role service_role;
do $$
declare e jsonb; v_id bigint := current_setting('teste.j3')::bigint;
begin
  select x into e from public.dfp_srv_fila_pull('con_t17_ec', 100) x where x->>'evento_uuid' = (select evento_uuid::text from public.dfp_eventos_saida where id = v_id);
  if (e->>'tentativa')::int is distinct from 1 then raise exception 'FALHOU: 1ª entrega (tentativa 1) %', e; end if;
end $$;
reset role;
update public.dfp_eventos_saida set reservado_em = now() - interval '11 minutes' where id = current_setting('teste.j3')::bigint;
set role service_role;
do $$
declare e jsonb; r jsonb; v_id bigint := current_setting('teste.j3')::bigint; u text;
begin
  u := (select evento_uuid::text from public.dfp_eventos_saida where id = v_id);
  select x into e from public.dfp_srv_fila_pull('con_t17_ec', 100) x where x->>'evento_uuid' = u;
  if (e->>'tentativa')::int is distinct from 2 then raise exception 'FALHOU: reentrega ao agente B (tentativa 2) %', e; end if;
  -- (antes: ENTREGUE de A confirmava a entrega de B; REJEITADO/ADIAR de A a derrubavam)
  r := public.dfp_srv_fila_ack('con_t17_ec', jsonb_build_array(
         jsonb_build_object('evento_uuid', u, 'tentativa', 1, 'status', 'ENTREGUE'),
         jsonb_build_object('evento_uuid', u, 'tentativa', 1, 'status', 'REJEITADO', 'codigo', 'ESQUEMA_INVALIDO'),
         jsonb_build_object('evento_uuid', u, 'tentativa', 1, 'status', 'ADIAR', 'adiar_segundos', 30)));
  if (select string_agg(i->>'resultado' || '/' || coalesce(i->>'codigo', ''), ',') from jsonb_array_elements(r->'itens') i)
       is distinct from 'IGNORADO/ENTREGA_VENCIDA,IGNORADO/ENTREGA_VENCIDA,IGNORADO/ENTREGA_VENCIDA' or (r->>'aplicados')::int <> 0
     or (select status from public.dfp_eventos_saida where id = v_id) <> 'RESERVADO' then raise exception 'FALHOU: ack atrasado da entrega vencida %', r; end if;
  -- B confirma a sua; repetir (resposta perdida) = JA_REGISTRADO; sem tentativa (executor anterior, e-Cidade) também
  r := public.dfp_srv_fila_ack('con_t17_ec', jsonb_build_array(jsonb_build_object('evento_uuid', u, 'tentativa', 2, 'status', 'ENTREGUE')));
  if r->'itens'->0->>'resultado' is distinct from 'ENTREGUE' then raise exception 'FALHOU: ack de B %', r; end if;
  r := public.dfp_srv_fila_ack('con_t17_ec', jsonb_build_array(jsonb_build_object('evento_uuid', u, 'tentativa', 2, 'status', 'ENTREGUE'),
         jsonb_build_object('evento_uuid', u, 'status', 'ENTREGUE')));
  if (select string_agg(i->>'resultado', ',') from jsonb_array_elements(r->'itens') i) is distinct from 'JA_REGISTRADO,JA_REGISTRADO' then
    raise exception 'FALHOU: ack repetido da mesma entrega %', r; end if;
  -- REJEITADO/ADIAR atrasados SEM tentativa (agente anterior) não derrubam a entrega confirmada (J-3 i: antes virava REJEITADO + pendência)
  r := public.dfp_srv_fila_ack('con_t17_ec', jsonb_build_array(
         jsonb_build_object('evento_uuid', u, 'status', 'REJEITADO', 'codigo', 'ESQUEMA_INVALIDO', 'motivo', 'ack atrasado do agente A'),
         jsonb_build_object('evento_uuid', u, 'status', 'ADIAR', 'adiar_segundos', 30)));
  if (select string_agg(i->>'resultado' || '/' || coalesce(i->>'codigo', ''), ',') from jsonb_array_elements(r->'itens') i)
       is distinct from 'IGNORADO/TENTATIVA_AUSENTE,IGNORADO/TENTATIVA_AUSENTE'
     or (select status from public.dfp_eventos_saida where id = v_id) <> 'ENTREGUE'
     or exists (select 1 from public.dfp_integracao_pendencias p where p.evento_saida_id = v_id) then raise exception 'FALHOU: recusa atrasada sem tentativa %', r; end if;
  -- o dono da entrega 2 adia o que confirmou e não executou; o ADIAR repetido da entrega 2 e um ENTREGUE dela já não valem
  r := public.dfp_srv_fila_ack('con_t17_ec', jsonb_build_array(jsonb_build_object('evento_uuid', u, 'tentativa', 2, 'status', 'ADIAR', 'adiar_segundos', 30)));
  if r->'itens'->0->>'resultado' is distinct from 'ADIADO'
     or (select status || ':' || entregas || ':' || entrega_seq || ':' || adiamentos from public.dfp_eventos_saida where id = v_id) <> 'PENDENTE:1:2:1' then
    raise exception 'FALHOU: ADIAR do dono da entrega %', r; end if;
  r := public.dfp_srv_fila_ack('con_t17_ec', jsonb_build_array(jsonb_build_object('evento_uuid', u, 'tentativa', 2, 'status', 'ADIAR', 'adiar_segundos', 30),
         jsonb_build_object('evento_uuid', u, 'tentativa', 2, 'status', 'ENTREGUE'), jsonb_build_object('evento_uuid', u, 'tentativa', '2', 'status', 'ENTREGUE')));
  if (select string_agg(i->>'resultado' || '/' || coalesce(i->>'codigo', ''), ',') from jsonb_array_elements(r->'itens') i)
       is distinct from 'IGNORADO/ENTREGA_VENCIDA,IGNORADO/ENTREGA_VENCIDA,INVALIDO/TENTATIVA_INVALIDA'
     or (select status || ':' || adiamentos from public.dfp_eventos_saida where id = v_id) <> 'PENDENTE:1' then raise exception 'FALHOU: ack de entrega encerrada %', r; end if;
end $$;
reset role;
update public.dfp_eventos_saida set proxima_tentativa_em = now() where id = current_setting('teste.j3')::bigint;
set role service_role;
do $$
declare e jsonb; r jsonb; v_id bigint := current_setting('teste.j3')::bigint; u text;
begin
  u := (select evento_uuid::text from public.dfp_eventos_saida where id = v_id);
  select x into e from public.dfp_srv_fila_pull('con_t17_ec', 100) x where x->>'evento_uuid' = u;
  if (e->>'tentativa')::int is distinct from 3 then raise exception 'FALHOU: a tentativa só cresce (3 depois do ADIAR, que devolve "entregas") %', e; end if;
  r := public.dfp_srv_fila_ack('con_t17_ec', jsonb_build_array(jsonb_build_object('evento_uuid', u, 'tentativa', 3, 'status', 'REJEITADO',
         'codigo', 'CONTRATO_VERSAO_NAO_SUPORTADA', 'motivo', 'envelope fora do contrato v2: /dados/lote: valor inesperado')));
  if r->'itens'->0->>'resultado' is distinct from 'REJEITADO' then raise exception 'FALHOU: recusa da entrega atual %', r; end if;
end $$;
reset role;
-- escrita do SEI já confirmada pela entrega 2 (o agente B está gravando no SEI)
with i as (
  insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload, versao, chave_idempotencia, sequencia_entidade,
                                        status, entregas, entrega_seq, entregue_em)
  values ('niteroi-rj', 'con_t17_sei', 'sei.andamento_lancar', 't17_g1', '{"protocolo": "NIT-050133/000777/2026", "texto": "andamento de teste"}', 2,
          'niteroi-rj:t17_g1:sei.andamento_lancar:j3', 99, 'ENTREGUE', 2, 2, now())
  returning id)
select set_config('teste.j3sei', (select id from i)::text, false);
set role service_role;
do $$
declare r jsonb; v_id bigint := current_setting('teste.j3sei')::bigint; u text;
begin
  u := (select evento_uuid::text from public.dfp_eventos_saida where id = v_id);
  -- J-3 (iii) ENTREGUE atrasado de A: sem tentativa já não é JA_REGISTRADO (o executor antigo gravaria de novo); com a antiga, vencida
  r := public.dfp_srv_fila_ack('con_t17_sei', jsonb_build_array(jsonb_build_object('evento_uuid', u, 'status', 'ENTREGUE'),
         jsonb_build_object('evento_uuid', u, 'tentativa', 1, 'status', 'ENTREGUE')));
  if (select string_agg(i->>'resultado' || '/' || coalesce(i->>'codigo', ''), ',') from jsonb_array_elements(r->'itens') i)
       is distinct from 'IGNORADO/TENTATIVA_AUSENTE,IGNORADO/ENTREGA_VENCIDA' then raise exception 'FALHOU: ENTREGUE atrasado de escrita do SEI %', r; end if;
  -- J-3 (ii) ADIAR atrasado de A durante a gravação de B: ignorado (antes: a escrita voltava à fila e outro agente gravava de novo)
  r := public.dfp_srv_fila_ack('con_t17_sei', jsonb_build_array(jsonb_build_object('evento_uuid', u, 'status', 'ADIAR', 'codigo', 'SEI_ACESSO_NEGADO'),
         jsonb_build_object('evento_uuid', u, 'tentativa', 1, 'status', 'ADIAR', 'codigo', 'SEI_ACESSO_NEGADO')));
  if (select string_agg(i->>'resultado' || '/' || coalesce(i->>'codigo', ''), ',') from jsonb_array_elements(r->'itens') i)
       is distinct from 'IGNORADO/TENTATIVA_AUSENTE,IGNORADO/ENTREGA_VENCIDA'
     or (select status || ':' || entregas from public.dfp_eventos_saida where id = v_id) <> 'ENTREGUE:2' then raise exception 'FALHOU: ADIAR atrasado na escrita do SEI %', r; end if;
  -- a mesma entrega repetida (resposta perdida): JA_REGISTRADO — o agente 2.14 não executa escrita do SEI com ele
  r := public.dfp_srv_fila_ack('con_t17_sei', jsonb_build_array(jsonb_build_object('evento_uuid', u, 'tentativa', 2, 'status', 'ENTREGUE')));
  if r->'itens'->0->>'resultado' is distinct from 'JA_REGISTRADO' then raise exception 'FALHOU: ENTREGUE repetido da mesma entrega %', r; end if;
  -- o dono da entrega recusa o que confirmou e não gravou (comando fora do contrato): vale
  r := public.dfp_srv_fila_ack('con_t17_sei', jsonb_build_array(jsonb_build_object('evento_uuid', u, 'tentativa', 2, 'status', 'REJEITADO',
         'codigo', 'ESQUEMA_INVALIDO', 'motivo', 'campo obrigatório ausente ou inválido: sei.id_unidade')));
  if r->'itens'->0->>'resultado' is distinct from 'REJEITADO' then raise exception 'FALHOU: recusa do dono da entrega %', r; end if;
end $$;
reset role;
-- modo DIRETO (a sei-direto não manda tentativa): a recusa depois do ENTREGUE, na mesma execução da Edge Function, continua valendo
update public.dfp_conectores set modo = 'DIRETO' where id = 'con_t17_sei';
with i as (
  insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload, versao, chave_idempotencia, sequencia_entidade,
                                        status, entregas, entrega_seq, entregue_em)
  values ('niteroi-rj', 'con_t17_sei', 'sei.processo_concluir', 't17_a3', '{"protocolo": "NIT-050133/000778/2026"}', 2,
          'niteroi-rj:t17_a3:sei.processo_concluir:j3', 100, 'ENTREGUE', 1, 1, now())
  returning id)
select set_config('teste.j3dir', (select id from i)::text, false);
set role service_role;
do $$
declare r jsonb; u text := (select evento_uuid::text from public.dfp_eventos_saida where id = current_setting('teste.j3dir')::bigint);
begin
  r := public.dfp_srv_fila_ack('con_t17_sei', jsonb_build_array(jsonb_build_object('evento_uuid', u, 'status', 'REJEITADO', 'codigo', 'ESQUEMA_INVALIDO')));
  if r->'itens'->0->>'resultado' is distinct from 'REJEITADO' then raise exception 'FALHOU: recusa da sei-direto depois do ENTREGUE (DIRETO) %', r; end if;
end $$;
reset role;
update public.dfp_conectores set modo = 'PULL' where id = 'con_t17_sei';
do $$
declare p public.dfp_integracao_pendencias;
begin
  -- textos para pessoas: a recusa vira pendência com o que foi recusado; código e mensagem crua do agente em campos separados
  select * into p from public.dfp_integracao_pendencias where evento_saida_id = current_setting('teste.j3sei')::bigint and status = 'ABERTA';
  if p.id is null or p.tipo <> 'SEI_REJEITADO' or p.codigo <> 'ESQUEMA_INVALIDO' or p.mensagem not like 'O executor do SEI recusou o pedido (registro de andamento no SEI):%'
     or p.mensagem ~ '(sei[.]andamento_lancar|[(]ESQUEMA_INVALIDO[)]|id_unidade)' or p.detalhe->>'evento' <> 'sei.andamento_lancar'
     or p.detalhe->>'tecnico' not like 'campo obrigatório ausente%' then raise exception 'FALHOU: pendência da recusa em linguagem do usuário %', to_jsonb(p); end if;
  select * into p from public.dfp_integracao_pendencias where evento_saida_id = current_setting('teste.j3')::bigint and status = 'ABERTA';
  if p.id is null or p.mensagem not like 'O agente do município recusou o pedido (conferência diária com o e-Cidade):%'
     or p.mensagem ~ '(ecidade[.]|CONTRATO_VERSAO|/dados/)' or p.codigo <> 'CONTRATO_VERSAO_NAO_SUPORTADA' then raise exception 'FALHOU: pendência da recusa do agente %', to_jsonb(p); end if;
  raise notice 'ok: DEFEITO-J-3 — ack amarrado à entrega (tentativa = número da entrega, só cresce: 1, 2 e 3 depois do ADIAR): ENTREGUE/REJEITADO/ADIAR de entrega vencida → IGNORADO (ENTREGA_VENCIDA); sem tentativa, REJEITADO/ADIAR só da reserva e ENTREGUE repetido de escrita do SEI → IGNORADO (TENTATIVA_AUSENTE); o dono da entrega confirma de novo (JA_REGISTRADO), adia ou recusa; DIRETO compatível';
end $$;
-- DEFEITO-J-1: SEI_INCERTO aberto pela rotina (E11) com o marcador, o mesmo texto do retorno sei.operacao_incerta
with i as (
  insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload, versao, chave_idempotencia, sequencia_entidade,
                                        status, entregas, entrega_seq, entregue_em)
  values ('niteroi-rj', 'con_t17_sei', 'sei.documento_registrar', 't17_a1',
          '{"marcador": "[DFP tenant=niteroi-rj doc=t17_a1]", "arquivo": {"papel": "ATO"}, "processo": {"abrir": {"especificacao": "Auto de Infração AI-2026-9971", "observacao": "[DFP tenant=niteroi-rj doc=t17_a1]"}}}',
          2, 'niteroi-rj:t17_a1:sei.documento_registrar:j1', 98, 'ENTREGUE', 1, 1, now() - interval '27 hours')
  returning id)
select set_config('teste.j1', (select id from i)::text, false);
-- DEAD_LETTER do legado multa.definitiva (conector genérico) com erro cru do destino
with i as (
  insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload, versao, status, tentativas, ultimo_erro)
  values ('niteroi-rj', 'con_t17_gen', 'multa.definitiva', 't17_g1', '{}', 1, 'DEAD_LETTER', 8,
          'HTTP 500: ERROR: duplicate key value violates unique constraint "multas_pk" (SQLSTATE 23505)')
  returning id)
select set_config('teste.dl', (select id from i)::text, false);
-- e um DEAD_LETTER do pull (entregue 10 vezes sem conclusão)
with i as (
  insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload, versao, chave_idempotencia, status, entregas, entrega_seq)
  values ('niteroi-rj', 'con_t17_ec', 'ecidade.situacao_solicitada', null, '{}', 2, 'niteroi-rj::ecidade.situacao_solicitada:dl', 'PENDENTE', 10, 10)
  returning id)
select set_config('teste.dl2', (select id from i)::text, false);
set role service_role;
select public.dfp_srv_integracao_rotina() is not null;
select count(*) >= 0 from public.dfp_srv_fila_pull('con_t17_ec', 100);
reset role;
do $$
declare p public.dfp_integracao_pendencias;
begin
  select * into p from public.dfp_integracao_pendencias where tipo = 'SEI_INCERTO' and documento_id = 't17_a1' and status = 'ABERTA';
  if (select status from public.dfp_eventos_saida where id = current_setting('teste.j1')::bigint) <> 'INCERTO' or p.id is null
     or p.mensagem not like 'Abertura de processo no SEI para o AI-2026-9971 sem confirmação do SEI (o agente do município ficou 26 h sem responder): procure no SEI pelo marcador [DFP tenant=niteroi-rj doc=t17_a1] e informe o protocolo'
     or p.mensagem like '%sei.documento_registrar%' or p.detalhe->>'marcador' <> '[DFP tenant=niteroi-rj doc=t17_a1]' or p.detalhe->>'origem' <> 'rotina'
     or p.detalhe->>'operacao' <> 'gerarProcedimento' or p.detalhe->>'evento' <> 'sei.documento_registrar' or (p.detalhe->>'sem_retorno_horas')::int <> 26
     or p.codigo <> 'SEI_TIMEOUT_APOS_ENVIO' or p.evento_saida_id <> current_setting('teste.j1')::bigint then
    raise exception 'FALHOU: DEFEITO-J-1 — SEI_INCERTO da rotina %', to_jsonb(p); end if;
  raise notice 'ok: DEFEITO-J-1 — SEI_INCERTO aberto pela rotina (E11) com o marcador [DFP tenant=… doc=…] na mensagem e no detalhe (mesmo texto do retorno sei.operacao_incerta; operação e evento técnicos no detalhe)';
  select * into p from public.dfp_integracao_pendencias where tipo = 'DEAD_LETTER' and evento_saida_id = current_setting('teste.dl')::bigint and status = 'ABERTA';
  if p.id is null or p.mensagem not like 'Envio da multa definitiva ao sistema tributário do AI-2026-9974: não foi entregue%'
     or p.mensagem ~* '(multa[.]definitiva|sqlstate|23505|duplicate)' or p.detalhe->>'evento' <> 'multa.definitiva' or p.detalhe->>'tecnico' not like '%SQLSTATE 23505%' then
    raise exception 'FALHOU: DEAD_LETTER em linguagem do usuário %', to_jsonb(p); end if;
  select * into p from public.dfp_integracao_pendencias where tipo = 'DEAD_LETTER' and evento_saida_id = current_setting('teste.dl2')::bigint and status = 'ABERTA';
  if p.id is null or p.codigo <> 'ENTREGAS_ESGOTADAS'
     or p.mensagem not like 'Consulta da situação do débito no e-Cidade: o agente do município recebeu o pedido 10 vezes e não respondeu%'
     or p.mensagem ~ 'ecidade[.]' or p.detalhe->>'evento' <> 'ecidade.situacao_solicitada' then raise exception 'FALHOU: DEAD_LETTER do pull %', to_jsonb(p); end if;
  raise notice 'ok: pedido do app — pendências montadas pelo servidor em linguagem do usuário (DEAD_LETTER do push e do pull, recusa do agente/executor); nome do evento, código e erro cru em campos separados (codigo, detalhe.evento, detalhe.tecnico)';
end $$;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$
declare r jsonb; x jsonb;
begin
  r := public.dfp_admin_integracao_painel();
  for x in select y from jsonb_array_elements(r->'problemas') y where (y->>'id')::bigint in (current_setting('teste.j1')::bigint, current_setting('teste.dl')::bigint,
                                                                                         current_setting('teste.j3sei')::bigint) loop
    if coalesce(x->>'mensagem', '') = '' or x->>'mensagem' like '%' || (x->>'evento') || '%' or coalesce(x->>'rotulo', '') = '' then
      raise exception 'FALHOU: problema do painel sem texto para pessoas %', x; end if;
  end loop;
  if (select count(*) from jsonb_array_elements(r->'problemas') y where (y->>'id')::bigint in (current_setting('teste.j1')::bigint, current_setting('teste.dl')::bigint,
                                                                                         current_setting('teste.j3sei')::bigint)) <> 3 then
    raise exception 'FALHOU: problemas do painel %', r->'problemas'; end if;
  if not exists (select 1 from jsonb_array_elements(r->'problemas') y where (y->>'id')::bigint = current_setting('teste.j3sei')::bigint
                  and y->>'mensagem' = 'Registro de andamento no SEI: o executor do SEI recusou o pedido — Mensagem fora do esquema do contrato v2'
                  and y->>'evento' = 'sei.andamento_lancar' and y->>'codigo' = 'ESQUEMA_INVALIDO') then raise exception 'FALHOU: problema da recusa %', r->'problemas'; end if;
  raise notice 'ok: painel — cada problema traz "rotulo" e "mensagem" em linguagem do usuário; evento, código e último erro técnicos continuam nos seus campos';
end $$;
reset role;

rollback;
do $$ begin
  if exists (select 1 from public.dfp_conectores where id like 'con_t17%') or exists (select 1 from public.dfp_documentos where id like 't17\_%')
     or to_regclass('teste.t17_aplicados') is not null then raise exception 'FALHOU: o teste 17 deixou dados'; end if;
  raise notice 'ok: teste 17 desfeito por inteiro (banco devolvido como o 16 deixou; aplicadores e rotinas das migrações B/C restaurados)';
end $$;
