-- =====================================================================
-- Testes 2.14 — B: COBRANÇA DO AUTO (jurídico + e-Cidade). Roda depois do 17 (Niterói com os usuários dos testes anteriores;
-- Manaus no plano Gestão, sem os módulos de integração).
-- Tudo roda numa ÚNICA transação desfeita no fim: o teste 19 recebe o banco exatamente como o 17 o deixou.
--   1. Migração reaplicada 2x com dados; catálogos; segurança (SECURITY DEFINER + search_path, privilégios, RLS, sandbox)
--   2. Utilitários: parâmetros jurídicos (J1/J2/A8), dias úteis, saneamento Latin-1 (E7), máquina de estados (§2.10)
--   3. Situação processual (§3.1): B5, J1 (carência e postagem), B-02 (conhecimento), A1 (ciência da decisão + prazo recursal),
--      PARCIAL sem valor (A4), recurso = comparecimento, 2ª instância, reexame (B-03), agravamento (B-04), termo de revelia,
--      instância única, impedimentos e assinatura (B-05)
--   4. Constituição definitiva (C-09): gravação única, valor (EXTRAIDO_TEXTO → confirmação), vencimento (J2, modo B), data-base
--   5. Payload do auto.definitivo (§2.6): lista fechada (L-01/L-08), sujeito (C-01/B-13/DV), domicílio do ato (J3), de-para
--      vigente (§4.2), origem CGM (E4), texto da CDA (E7/E16), data local (E15), exercício
--   6. Rotina e E3 (17-x): simulação não consome a chave; homologa → lançamento real da mesma entidade; janela; reconciliação
--   7. Lançamento manual (§3.4): sem conector (B3), modo MANUAL (guia), conectores do tributário da 2.13.1 (multa.definitiva)
--   8. Retornos (§2.9/§3.5): débito lançado, situação (B-09, B-11, E8, E9, E4, E5, protesto, suspensão), antigo/duplicado,
--      retenção L-09, rejeição + CGM informado + Regerar (E17), contribuinte, vínculo manual, diagnóstico × de-para (E5)
--   9. Cancelamento/retificação/recurso procedente/decisão parcial/revisão (§3.6, E12) e defesa tardia/ciência renovada
--  10. Registro manual (A5): integração automática, constituição, B-09, B-11, transições
--  11. Painel (A8), parâmetros, de-para pela RPC, detalhe, sandbox, RLS e isolamento entre municípios
-- =====================================================================
\set ON_ERROR_STOP 1
\set uid_admin '11111111-1111-1111-1111-111111111111'
\set uid_coord '22222222-2222-2222-2222-222222222222'
\set uid_fa    '33333333-3333-3333-3333-333333333333'
\set uid_fb    '44444444-4444-4444-4444-444444444444'
\set uid_dir   'd1d1d1d1-0000-4000-8000-000000000006'
\set uid_m_adm '66666666-6666-6666-6666-666666666666'

reset role;
select set_config('request.jwt.claim.sub', '', false);
select auth_user_id as uid_sbx from public.dfp_servidores where id = 'u_sandbox_mplaranja' \gset
select set_config('teste.cobranca18', coalesce(settings->'cobranca', 'null'::jsonb)::text, false) from public.tenants where slug = 'niteroi-rj';
begin;

-- ------------------------------------------------------------------ 0. preparação (desfeita no fim)
create or replace function teste.mod18(p_slug text, p_key text, p_on boolean) returns void language sql security definer set search_path = '' as $$
  insert into public.tenant_feature_overrides (tenant_id, feature_key, enabled, reason)
  select t.id, p_key, p_on, 'teste 18 da cobrança' from public.tenants t where t.slug = p_slug
  on conflict (tenant_id, feature_key) do update set enabled = excluded.enabled, expires_at = null $$;
select teste.mod18('niteroi-rj', k, true) from unnest(array['integracao_ecidade', 'integracao_sei', 'api_webhooks', 'campo_core', 'contencioso']) k;
select teste.mod18('manaus-am', k, false) from unnest(array['integracao_ecidade', 'integracao_sei', 'api_webhooks']) k;
-- asserção simples
create or replace function teste.v18(p boolean, p_msg text) returns void language plpgsql as $$
begin
  if p is distinct from true then raise exception 'FALHOU: %', p_msg; end if;
  raise notice 'ok: %', p_msg;
end $$;
grant usage on schema teste to service_role;
grant execute on function teste.v18(boolean, text) to authenticated, service_role;
grant execute on function teste.deve_falhar(text, text) to service_role;
-- CNPJ válido (inclusive alfanumérico: DV com ASCII - 48, IN RFB 2.229/2024)
create or replace function teste.cnpj18(p_base12 text) returns text language plpgsql immutable as $$
declare w1 int[] := array[5,4,3,2,9,8,7,6,5,4,3,2]; w2 int[] := array[6,5,4,3,2,9,8,7,6,5,4,3,2]; s int := 0; r int; d1 int; d2 int; i int; b text := upper(p_base12);
begin
  for i in 1..12 loop s := s + (ascii(substr(b, i, 1)) - 48) * w1[i]; end loop;
  r := s % 11; d1 := case when r < 2 then 0 else 11 - r end; s := 0;
  for i in 1..12 loop s := s + (ascii(substr(b, i, 1)) - 48) * w2[i]; end loop;
  s := s + d1 * w2[13]; r := s % 11; d2 := case when r < 2 then 0 else 11 - r end;
  return b || d1 || d2;
end $$;
-- auto de teste (sem gatilhos), assinado e validado, ciente há p_ciencia dias, prazo de defesa vencido há p_prazo dias
create or replace function teste.auto18(p_id text, p_seq integer, p_doc text, p_ciencia integer, p_prazo integer, p_payload jsonb default '{}'::jsonb,
  p_assinatura text default 'VALIDA', p_fiscal text default 'u_fa', p_tenant text default 'niteroi-rj') returns void language plpgsql as $$
declare h date := app.hoje(p_tenant);
begin
  perform set_config('session_replication_role', 'replica', true);
  insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome, razao_social, cnpj,
       inscricao, endereco, data_fato, emitido_em, payload, assinatura_meio, assinatura_status, entrega_situacao, ciencia_em, prazo_vencimento,
       pdf_path, hash_pdf_sha256, pdf_assinado_path, hash_pdf_assinado_sha256, fiscal_matricula, dispositivo_autuacao_id)
  values (p_id, p_tenant, 'AUTO DE INFRAÇÃO', 2026, p_seq, 'AI-2026-' || p_seq, 'COB18' || p_seq, 'ASSINADO', p_fiscal, 'FISCAL', 'Autuada Dezoito ' || p_seq || ' Ltda',
          p_doc, '1818-' || p_seq, 'Rua da Cobrança, ' || p_seq || ' - Centro', h - 120, now() - interval '120 days',
          '{"multa": "R$ 1.800,00", "multa_valor": 1800.00, "infringencia": "Art. 121 da Lei 2.624/2008", "sancao": "Art. 150 da Lei 2.624/2008", "baseLegal": "Lei 2.624/2008", "bairro": "Centro", "telefone": "21999990000", "email": "autuada@exemplo.test", "relato": "relato sigiloso"}'::jsonb || p_payload,
          'GOVBR', p_assinatura, case when p_ciencia is null then 'PRONTO_PARA_ENTREGA' else 'CIENTE' end,
          case when p_ciencia is not null then h - p_ciencia end, case when p_prazo is not null then h - p_prazo end,
          p_tenant || '/f18/' || p_seq || '.pdf', repeat('c', 64), p_tenant || '/f18/' || p_seq || '-assinado.pdf', repeat('d', 64), '1818',
          case when p_payload ? 'dispositivo' then (p_payload->>'dispositivo')::uuid end);
  perform set_config('session_replication_role', 'origin', true);
end $$;
-- envelope de retorno do agente (o corpo mente o município: o DFP usa o do conector)
create or replace function teste.env18(p_evento text, p_doc text, p_resp uuid, p_dados jsonb, p_vext bigint default null, p_uuid uuid default null) returns jsonb
language sql volatile set search_path = '' as $$
  select jsonb_strip_nulls(jsonb_build_object('versao', 2, 'evento_uuid', coalesce(p_uuid, gen_random_uuid()), 'em_resposta_a', p_resp, 'evento', p_evento,
    'ocorrido_em', '2026-12-01T10:00:00-03:00', 'tenant_id', 'manaus-am', 'versao_externa', p_vext,
    'entidade', case when p_doc is null then null else jsonb_build_object('tipo', 'documento', 'id', p_doc) end, 'dados', coalesce(p_dados, '{}'::jsonb))) $$;
grant execute on function teste.env18(text, text, uuid, jsonb, bigint, uuid) to service_role;
-- consulta com os direitos do dono do teste (fila e auditoria só o admin lê; o teste confere o efeito das RPCs da chefia)
create or replace function teste.sim18(p_sql text) returns boolean language plpgsql security definer set search_path = '' as $$
declare r boolean;
begin execute 'select exists (' || p_sql || ')' into r; return r; end $$;
grant execute on function teste.sim18(text) to authenticated, service_role;
create or replace function teste.evt18(p_doc text, p_tipo text) returns public.dfp_eventos_saida language sql security definer set search_path = '' as $$
  select e from public.dfp_eventos_saida e where e.entidade_id = p_doc and e.evento_tipo = p_tipo order by e.id desc limit 1 $$;
grant execute on function teste.evt18(text, text) to authenticated, service_role;
-- situação compatível e processual com "hoje" deslocado
create or replace function teste.sit18(p_id text, p_dias integer default 0) returns text language sql security definer set search_path = '' as $$
  select app.situacao_auto(d, app.hoje(d.tenant_id) + p_dias, 30) from public.dfp_documentos d where d.id = p_id $$;
create or replace function teste.proc18(p_id text, p_dias integer default 0) returns jsonb language sql security definer set search_path = '' as $$
  select app.auto_processo(d, app.hoje(d.tenant_id) + p_dias, null) from public.dfp_documentos d where d.id = p_id $$;
create or replace function teste.doc18(p_id text) returns public.dfp_documentos language sql security definer set search_path = '' as $$
  select d from public.dfp_documentos d where d.id = p_id $$;
grant execute on function teste.sit18(text, integer), teste.proc18(text, integer) to authenticated;

-- conectores existentes ficam desligados durante o teste (o teste cria os seus)
update public.dfp_conectores set ativo = false where tenant_id in ('niteroi-rj', 'manaus-am') and ativo;
-- parâmetros jurídicos de base de Niterói: lei dos encargos (J2) presente; sem lei de prescrição intercorrente
update public.tenants set settings = jsonb_set(settings, '{cobranca}', '{"fundamento": {"lei_encargos": "Lei Municipal 9.999/2026 (encargos de créditos não tributários)", "lei_posturas": "Lei 2.624/2008"}}'::jsonb)
 where slug = 'niteroi-rj';
select app.hoje('niteroi-rj') as hoje \gset

-- ------------------------------------------------------------------ 1. migração reaplicada; catálogos; segurança
select teste.auto18('t18_mig', 9801, teste.cnpj18('180000010001'), 60, 30);
set client_min_messages = warning;
\ir ../migrations/20261213000200_integracao_cobranca.sql
\ir ../migrations/20261213000200_integracao_cobranca.sql
reset client_min_messages;
do $$
declare v text; n integer;
begin
  if (select count(*) from public.dfp_integracao_eventos where evento in ('ecidade.vinculo_manual_solicitado', 'ecidade.vinculo_manual_rejeitado',
        'ecidade.situacao_rejeitada', 'ecidade.contribuinte_rejeitado', 'ecidade.reconciliacao_rejeitada')) <> 5
     or (select count(*) from public.dfp_integracao_pendencia_tipos where tipo in ('CANCELAR_NO_TRIBUTARIO', 'AUTO_NAO_CONSTITUIVEL', 'CGM_NAO_ENCONTRADO',
        'CGM_DIVERGENTE', 'MAPA_INCOMPATIVEL')) <> 5
     or (select count(*) from public.dfp_integracao_codigos where codigo in ('LANCAMENTO_REAL_DESABILITADO', 'VERSAO_ANTERIOR_ATIVA', 'CGM_NAO_ENCONTRADO',
        'DECISAO_PARCIAL_SEM_VALOR', 'NOME_LONGO')) <> 5 then raise exception 'FALHOU: catálogos acrescentados pela cobrança'; end if;
  -- valor e sujeito do auto antigo preenchidos uma vez só pela carga (reaplicar não duplica nem troca)
  if (select count(*) from public.dfp_auto_valor where documento_id = 't18_mig') <> 1 or (select origem from public.dfp_auto_valor where documento_id = 't18_mig') <> 'EMISSAO'
     or (select count(*) from public.dfp_auto_sujeito where documento_id = 't18_mig') <> 1 then raise exception 'FALHOU: carga dos autos já emitidos'; end if;
  -- todas as funções da migração: search_path vazio; SECURITY DEFINER nas que leem tabelas; nada para PUBLIC/anônimo
  select string_agg(p.oid::regprocedure::text, ', ') into v from pg_proc p join pg_namespace s on s.oid = p.pronamespace
   where s.nspname in ('app', 'public') and (p.proname ~ '^(dfp_contencioso_|dfp_auto_|dfp_cobranca_|dfp_ecidade_|dfp_admin_ecidade_mapa_|dfp_admin_salvar_cobranca|cobranca_|auto_|ecidade_|contencioso_|payload_|constituir_|cfg_cobranca|dias_uteis_apos|situacao_processual_auto|situacao_auto$|integracao_aplicar_ecidade|integracao_regerar_payload_ecidade|integracao_evento_descartado_ecidade|integracao_resolver_pendencia_ecidade|integracao_reenviar_pendencia_ecidade|validar_config_ecidade_extra)')
     and p.proname not in ('dfp_contencioso_painel_legado')
     and (not coalesce(p.proconfig @> array['search_path=""'], false)
          or (not p.prosecdef and p.provolatile <> 'i')
          or exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a where a.grantee = 0 and a.privilege_type = 'EXECUTE')
          or has_function_privilege('anon', p.oid, 'execute'));
  if v is not null then raise exception 'FALHOU: funções sem SECURITY DEFINER/search_path vazio ou com EXECUTE público: %', v; end if;
  select count(*) into n from pg_proc p join pg_namespace s on s.oid = p.pronamespace where s.nspname = 'app'
     and p.proname ~ '^(cobranca_|auto_|ecidade_|contencioso_|payload_|constituir_|cfg_cobranca|situacao_auto|integracao_aplicar_ecidade)' and has_function_privilege('authenticated', p.oid, 'execute');
  if n > 0 then raise exception 'FALHOU: % função(ões) internas executáveis pelo app', n; end if;
  if not has_function_privilege('authenticated', 'public.dfp_contencioso_decidir(uuid, text, text, numeric, text)', 'execute')
     or not has_function_privilege('authenticated', 'public.dfp_contencioso_decidir(uuid, text, text)', 'execute')
     or not has_function_privilege('authenticated', 'public.dfp_contencioso_registrar(text, text, date, date)', 'execute')
     or to_regprocedure('public.dfp_contencioso_registrar(text, text, date)') is not null
     or has_function_privilege('anon', 'public.dfp_cobranca_registrar(text, jsonb)', 'execute') then raise exception 'FALHOU: RPCs do app'; end if;
  if not exists (select 1 from information_schema.columns where table_name = 'dfp_contencioso' and column_name = 'ciencia_decisao_em') then
    raise exception 'FALHOU: coluna usada pelo teste 16 para detectar a 2.14'; end if;
  -- tabelas novas: RLS, nada gravável pelo app, trava do sandbox
  select count(*) into n from pg_class c join pg_namespace s on s.oid = c.relnamespace
   where s.nspname = 'public' and c.relname in ('dfp_auto_valor', 'dfp_auto_sujeito', 'dfp_auto_constituicao', 'dfp_auto_revelia', 'dfp_auto_impedimentos',
         'dfp_auto_revisoes', 'dfp_ecidade_mapa_infracao', 'dfp_ecidade_contribuinte')
     and c.relrowsecurity and exists (select 1 from pg_trigger t where t.tgrelid = c.oid and t.tgname = 'zz_trava_sandbox')
     and not has_table_privilege('authenticated', c.oid, 'insert') and not has_table_privilege('authenticated', c.oid, 'update')
     and not has_table_privilege('authenticated', c.oid, 'delete') and not has_table_privilege('anon', c.oid, 'select');
  if n <> 8 then raise exception 'FALHOU: RLS, privilégios e trava do sandbox nas 8 tabelas novas (%)', n; end if;
  raise notice 'ok: migração reaplicada 2x com dados (catálogos e carga sem duplicar); funções SECURITY DEFINER + search_path vazio; internas fora do app; RLS, sem escrita e com trava do sandbox nas tabelas novas';
end $$;
-- (só neste teste, desfeito no rollback, depois de conferidos os privilégios acima) as funções internas usadas para calcular o
-- esperado ficam executáveis nos blocos que rodam como usuário do app/agente
do $$
declare f text;
begin
  foreach f in array array['app.auto_lancado(text, text)', 'app.auto_valor_atual(public.dfp_documentos)', 'app.dias_uteis_apos(text, date, integer)',
      'app.prazo_inicio(text, date)', 'app.vencimento(text, date, integer)', 'app.constituir_definitivo_det(public.dfp_documentos, text, boolean)',
      'app.payload_auto_definitivo(public.dfp_documentos, smallint)', 'app.payload_contribuinte_verificar(public.dfp_documentos)',
      'app.integracao_enfileirar_conector(text, text, text, text, jsonb)', 'app.integracao_regerar_payload_ecidade(public.dfp_eventos_saida)',
      'app.cobranca_enviar(public.dfp_documentos, text, boolean)'] loop
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
end $$;

-- ------------------------------------------------------------------ 2. utilitários
do $$
declare c jsonb := app.cfg_cobranca('niteroi-rj'); v text;
begin
  if (c->'prazos'->>'carencia_protocolo_dias_uteis')::int <> 10 or c->'prazos'->'pagamento_minimo_dias' <> 'null'::jsonb
     or (c->'prazos'->>'recurso_dias')::int <> 10 or c->'prazos'->'prescricao_intercorrente_dias' <> 'null'::jsonb
     or c->'fundamento'->>'lei_encargos' not like 'Lei Municipal 9.999%' or c->'autoridades'->'instancia_2' <> '["diretor", "admin"]'::jsonb then
    raise exception 'FALHOU: padrões jurídicos (J1 10 dias úteis, J2 sem prazo mínimo, A8 sem prescrição) %', c; end if;
  if app.dias_uteis_apos('niteroi-rj', date '2026-12-04', 1) <> date '2026-12-07' or app.dias_uteis_apos('niteroi-rj', date '2026-12-24', 1) <> date '2026-12-28'
     or app.dias_uteis_apos('niteroi-rj', date '2026-12-04', 0) <> date '2026-12-04' then raise exception 'FALHOU: dias úteis (fim de semana e Natal)'; end if;
  -- E7: barra invertida, aspas e emoji saem do texto livre; travessão vira hífen; apóstrofo só em nomes, entre letras
  v := app.ecidade_texto('AI nº 1/2026 — obs \'' ; DROP "x" 😀 ç', 200);
  if v ~ '[\\''"😀;]' and v ~ '[\\''"😀]' then raise exception 'FALHOU: saneamento do texto livre: %', v; end if;
  if v <> 'AI nº 1/2026 - obs ; DROP x ç' then raise exception 'FALHOU: texto saneado inesperado: [%]', v; end if;
  if app.ecidade_nome('D''ÁVILA & FILHOS \ "LTDA" ''', 100) <> 'D''ÁVILA & FILHOS LTDA' then raise exception 'FALHOU: nome saneado [%]', app.ecidade_nome('D''ÁVILA & FILHOS \ "LTDA" ''', 100); end if;
  if length(app.ecidade_texto(repeat('a', 300), 150)) <> 150 then raise exception 'FALHOU: limite do texto'; end if;
  raise notice 'ok: parâmetros jurídicos (J1 carência 10 dias úteis, J2 sem prazo mínimo de pagamento, A8 sem prescrição sem lei); dias úteis; saneamento Latin-1 por lista fechada (E7)';
end $$;
-- máquina de estados (§2.10): válidas, alcançáveis pulando leitura, e inválidas (regressão; terminais)
do $$
declare r record; n integer := 0;
begin
  for r in select * from (values
      ('AGUARDANDO', 'ENVIADO', null, true), ('ENVIADO', 'LANCADO', null, true), ('ENVIADO', 'AGUARDANDO', null, true),
      ('LANCADO', 'PAGO', null, true), ('LANCADO', 'PARCELADO', null, true), ('LANCADO', 'COBRANCA_ADMINISTRATIVA', null, true),
      ('LANCADO', 'DIVIDA_ATIVA', null, true), ('LANCADO', 'EXTINTO', null, true), ('LANCADO', 'SUSPENSO_JUDICIAL', null, true),
      ('COBRANCA_ADMINISTRATIVA', 'DIVIDA_ATIVA', null, true), ('DIVIDA_ATIVA', 'PROTESTADO', null, true), ('DIVIDA_ATIVA', 'EXECUCAO_FISCAL', null, true),
      ('PROTESTADO', 'EXECUCAO_FISCAL', null, true), ('EXECUCAO_FISCAL', 'PARCELADO', null, true), ('PARCELADO', 'DIVIDA_ATIVA', null, true),
      ('PARCELADO', 'PAGO', null, true), ('LANCADO', 'EXECUCAO_FISCAL', null, true),              -- pula a inscrição não lida
      ('PARCELADO', 'LANCADO', 'LANCADO', true), ('SUSPENSO_JUDICIAL', 'DIVIDA_ATIVA', 'DIVIDA_ATIVA', true),   -- rompido / fim da suspensão
      ('SUSPENSO_JUDICIAL', 'EXECUCAO_FISCAL', 'DIVIDA_ATIVA', true),
      ('DIVIDA_ATIVA', 'LANCADO', null, false), ('EXECUCAO_FISCAL', 'DIVIDA_ATIVA', null, false), ('PAGO', 'LANCADO', null, false),
      ('EXTINTO', 'LANCADO', null, false), ('PAGO', 'EXTINTO', null, false), ('LANCADO', 'AGUARDANDO', null, false), ('LANCADO', 'LANCADO', null, false),
      ('SUSPENSO_JUDICIAL', 'LANCADO', 'DIVIDA_ATIVA', false), ('PARCELADO', 'LANCADO', null, false), ('AGUARDANDO', 'SUSPENSO_JUDICIAL', null, true)) x(de, para, ant, ok) loop
    if app.cobranca_alcancavel(r.de, r.para, r.ant) is distinct from r.ok then raise exception 'FALHOU: transição % → % (anterior %) deveria ser %', r.de, r.para, r.ant, r.ok; end if;
    n := n + 1;
  end loop;
  raise notice 'ok: máquina de estados da cobrança — % transições válidas e inválidas conferidas (pula leitura perdida, nunca regride; PAGO/EXTINTO terminais; rompido e fim da suspensão voltam ao anterior)', n;
end $$;

-- ------------------------------------------------------------------ 3. situação processual (§3.1)
select teste.auto18('t18_sem_ciencia', 9802, teste.cnpj18('180000020001'), null, null);
select teste.auto18('t18_b5', 9803, teste.cnpj18('180000030001'), 5, -25);             -- emitido há 120 dias, ciente há 5
select teste.auto18('t18_car', 9804, teste.cnpj18('180000040001'), 35, 3);             -- prazo vencido há 3 dias
select teste.auto18('t18_rev', 9805, teste.cnpj18('180000050001'), 60, 30);            -- vencido há 30 dias (além da carência)
select teste.auto18('t18_post', 9806, teste.cnpj18('180000060001'), 40, 2);
select teste.auto18('t18_int', 9807, teste.cnpj18('180000070001'), 40, 5);
select teste.auto18('t18_imp', 9808, teste.cnpj18('180000080001'), 70, 40);
select teste.auto18('t18_parc', 9809, teste.cnpj18('180000090001'), 70, 40);
select teste.auto18('t18_rec', 9810, teste.cnpj18('180000100001'), 70, 40);
select teste.auto18('t18_proc', 9811, teste.cnpj18('180000110001'), 70, 40);
select teste.auto18('t18_ree', 9812, teste.cnpj18('180000120001'), 70, 40);
select teste.auto18('t18_agr', 9813, teste.cnpj18('180000130001'), 70, 40);
select teste.auto18('t18_ass', 9814, teste.cnpj18('180000140001'), 60, 30, '{}', 'INVALIDA');
select teste.auto18('t18_sus', 9815, teste.cnpj18('180000150001'), 60, 30);
do $$ begin
  update public.dfp_documentos set entrega_situacao = 'CIENCIA_A_RENOVAR' where id = 't18_rev' and false;   -- (sem efeito; só garante o tipo)
  perform teste.v18(teste.proc18('t18_sem_ciencia')->>'situacao' = 'AGUARDANDO_CIENCIA' and teste.sit18('t18_sem_ciencia', 400) = 'AGUARDANDO_CIENCIA',
    'sem ciência o auto nunca fica definitivo (G-01)');
  perform teste.v18(teste.proc18('t18_b5')->>'situacao' = 'EM_PRAZO_DE_DEFESA' and teste.sit18('t18_b5') = 'EM_PRAZO_DE_DEFESA'
                    and teste.proc18('t18_b5', 25)->>'situacao' = 'EM_PRAZO_DE_DEFESA' and teste.proc18('t18_b5', 26)->>'situacao' = 'CARENCIA_PROTOCOLO',
    'B5: prazo de defesa conta da ciência, não da emissão (emitido há 120 dias, ciente há 5: em prazo até o vencimento)');
  perform teste.v18(teste.proc18('t18_car')->>'situacao' = 'CARENCIA_PROTOCOLO' and teste.sit18('t18_car') = 'DEFINITIVO'
                    and (teste.proc18('t18_car')->>'carencia_ate')::date = app.dias_uteis_apos('niteroi-rj', app.hoje('niteroi-rj') - 3, 10)
                    and teste.proc18('t18_car', 30)->>'situacao' = 'DEFINITIVO',
    'J1: prazo vencido há 3 dias = carência de protocolo (10 dias úteis); a situação compatível da 2.13.1 continua DEFINITIVO');
  perform teste.v18((app.constituir_definitivo_det(teste.doc18('t18_car'), 'teste', true))->>'status' = 'NAO_DEFINITIVO'
                    and not exists (select 1 from public.dfp_auto_constituicao where documento_id = 't18_car'),
    'J1: nada é constituído durante a carência');
  perform teste.v18(teste.proc18('t18_rev')->>'situacao' = 'DEFINITIVO' and teste.proc18('t18_rev')->>'fundamento' = 'REVELIA'
                    and (teste.proc18('t18_rev')->>'data_constituicao')::date = app.hoje('niteroi-rj') - 29,
    'revelia depois da carência: DEFINITIVO, constituição no dia seguinte ao fim do prazo');
end $$;

select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb; v uuid; s jsonb;
begin
  -- J1: defesa postada no prazo (lei adota a postagem) e registrada depois: tempestiva, suspende
  perform teste.deve_falhar($q$select public.dfp_contencioso_registrar('t18_post', 'P-18/1', app.hoje('niteroi-rj'), app.hoje('niteroi-rj') + 1)$q$, 'posterior ao registro');
  r := public.dfp_contencioso_registrar('t18_post', 'P-18/1', app.hoje('niteroi-rj'), app.hoje('niteroi-rj') - 3);
  if (r->>'tempestiva')::boolean then raise exception 'FALHOU: sem a lei da postagem vale a data do protocolo %', r; end if;
  raise notice 'ok: sem tempestividade pela postagem, vale a data do protocolo (intempestiva)';
end $$;
reset role;
-- a lei do município adota a postagem: refaz no auto t18_int
update public.tenants set settings = jsonb_set(settings, '{cobranca,prazos}', '{"tempestividade_pela_postagem": true}') where slug = 'niteroi-rj';
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb; v uuid;
begin
  r := public.dfp_contencioso_registrar('t18_int', 'P-18/2', app.hoje('niteroi-rj'), app.hoje('niteroi-rj') - 6);
  perform teste.v18((r->>'tempestiva')::boolean and (r->>'exigibilidade_suspensa')::boolean and teste.proc18('t18_int')->>'situacao' = 'SUSPENSO',
    'J1: defesa postada antes do fim do prazo e registrada depois (dentro da carência) é tempestiva e suspende');
end $$;
reset role;
update public.tenants set settings = settings #- '{cobranca,prazos,tempestividade_pela_postagem}' where slug = 'niteroi-rj';
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare v uuid;
begin
  select id into v from public.dfp_contencioso where documento_id = 't18_post';
  perform teste.v18(teste.proc18('t18_post')->>'situacao' = 'PENDENTE_CONHECIMENTO' and teste.sit18('t18_post') = 'SUSPENSO'
                    and (select not suspende_exigibilidade and conhecida is null and tempestiva is false from public.dfp_contencioso where id = v),
    'B-02: defesa intempestiva não suspende: PENDENTE_CONHECIMENTO (a situação da 2.13.1 mostra SUSPENSO)');
  perform teste.deve_falhar(format($q$select public.dfp_contencioso_conhecimento(%L, false, 'curto')$q$, v), 'fundamentação');
  perform public.dfp_contencioso_conhecimento(v, false, 'Defesa intempestiva: protocolada depois do prazo, sem justa causa.');
  perform teste.v18((select status from public.dfp_contencioso where id = v) = 'NAO_CONHECIDO' and teste.proc18('t18_post', 30)->>'situacao' = 'DEFINITIVO'
                    and teste.proc18('t18_post', 30)->>'fundamento' = 'REVELIA',
    'defesa não conhecida = como se não houvesse defesa: revelia (sem esperar carência de novo)');
  perform teste.deve_falhar(format($q$select public.dfp_contencioso_conhecimento(%L, true, 'Conhecida de ofício para rever o ato.')$q$, v), 'não há juízo de conhecimento pendente');
end $$;

-- A1: decisão IMPROCEDENTE sem ciência nunca é definitiva; ciência → prazo recursal (1º dia útil seguinte, 10 dias) → carência → SEM_RECURSO
do $$
declare r jsonb; v uuid; p jsonb; v_prazo date;
begin
  r := public.dfp_contencioso_registrar('t18_imp', 'P-18/3', app.hoje('niteroi-rj') - 45);
  v := (r->>'id')::uuid;
  perform teste.v18((r->>'tempestiva')::boolean and teste.proc18('t18_imp')->>'situacao' = 'SUSPENSO', 'defesa tempestiva suspende');
  perform public.dfp_contencioso_decidir(v, 'IMPROCEDENTE', 'Defesa improcedente: infração comprovada por fotos e relatório.', null, 'NIT-0000001');
  perform teste.v18(teste.proc18('t18_imp', 400)->>'situacao' = 'DECIDIDO_1A' and teste.sit18('t18_imp', 400) = 'DECIDIDO_AGUARDANDO_CIENCIA',
    'A1: IMPROCEDENTE sem ciência da decisão nunca fica DEFINITIVO (nem 400 dias depois)');
  perform teste.deve_falhar($q$select public.dfp_contencioso_lancar('t18_imp')$q$, null);
  perform teste.deve_falhar(format($q$select public.dfp_contencioso_ciencia_decisao(%L, app.hoje('niteroi-rj') - 20, 'FAX')$q$, v), 'meio da ciência');
  perform teste.deve_falhar(format($q$select public.dfp_contencioso_ciencia_decisao(%L, app.hoje('niteroi-rj') + 1, 'AR')$q$, v), 'data da ciência');
  r := public.dfp_contencioso_ciencia_decisao(v, app.hoje('niteroi-rj'), 'AR');
  v_prazo := app.vencimento('niteroi-rj', app.prazo_inicio('niteroi-rj', app.hoje('niteroi-rj')) - 1, 10);
  perform teste.v18((r->>'prazo_recurso_vencimento')::date = v_prazo and teste.proc18('t18_imp')->>'situacao' = 'EM_PRAZO_DE_RECURSO'
                    and teste.sit18('t18_imp') = 'EM_PRAZO_DE_RECURSO',
    'G-02: ciência da decisão abre o prazo recursal (1º dia útil seguinte + 10 dias)');
  perform teste.deve_falhar(format($q$select public.dfp_contencioso_ciencia_decisao(%L, app.hoje('niteroi-rj'), 'AR')$q$, v), 'gravação única');
  p := teste.proc18('t18_imp', (v_prazo - app.hoje('niteroi-rj')) + 1);
  perform teste.v18(p->>'situacao' = 'CARENCIA_PROTOCOLO', 'J1: recurso em trânsito — carência depois do prazo recursal');
  p := teste.proc18('t18_imp', (app.dias_uteis_apos('niteroi-rj', v_prazo, 10) - app.hoje('niteroi-rj')) + 1);
  perform teste.v18(p->>'situacao' = 'DEFINITIVO' and p->>'fundamento' = 'SEM_RECURSO' and (p->>'data_constituicao')::date = v_prazo + 1,
    'SEM_RECURSO: definitivo depois do prazo recursal e da carência, constituído no dia seguinte ao prazo');
end $$;

-- A4: PARCIAL exige valor (v3); o app da 2.13 (3 argumentos) registra, mas a constituição fica impedida até o valor
do $$
declare v uuid; p jsonb;
begin
  v := (public.dfp_contencioso_registrar('t18_parc', 'P-18/4', app.hoje('niteroi-rj') - 45)->>'id')::uuid;
  perform teste.deve_falhar(format($q$select public.dfp_contencioso_decidir(%L, 'PARCIAL', 'Parcialmente procedente: multa reduzida.', null::numeric)$q$, v), 'valor resultante');
  perform teste.deve_falhar(format($q$select public.dfp_contencioso_decidir(%L, 'PARCIAL', 'Parcialmente procedente: multa reduzida.', 1800.00)$q$, v), 'IMPROCEDENTE');
  perform teste.deve_falhar(format($q$select public.dfp_contencioso_decidir(%L, 'PARCIAL', 'Parcialmente procedente: multa majorada.', 2500.00)$q$, v), 'agravamento');
  perform public.dfp_contencioso_decidir(v, 'PARCIAL', 'Parcialmente procedente: multa reduzida pela metade.');
  perform public.dfp_contencioso_ciencia_decisao(v, app.hoje('niteroi-rj'), 'PESSOAL');
  p := teste.proc18('t18_parc', 60);
  perform teste.v18(p->>'situacao' = 'DEFINITIVO' and p->'bloqueios' ? 'DECISAO_PARCIAL_SEM_VALOR'
                    and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_parc' and tipo = 'VALOR_A_CONFIRMAR' and status = 'ABERTA'),
    'A4: PARCIAL sem valor (app da 2.13) fica impedida de constituir, com pendência VALOR_A_CONFIRMAR');
  perform teste.deve_falhar($q$select public.dfp_contencioso_lancar('t18_parc')$q$, null);
end $$;
reset role;
select id as parc_id from public.dfp_contencioso where documento_id = 't18_parc' \gset
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar(format($q$select public.dfp_contencioso_valor_resultante(%L, 900.00, 'Decisão de 1ª instância nº 18/2026')$q$, :'parc_id'), 'autoridade julgadora');
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare v uuid := (select id from public.dfp_contencioso where documento_id = 't18_parc');
begin
  perform public.dfp_contencioso_valor_resultante(v, 900.00, 'Decisão de 1ª instância nº 18/2026, valor reduzido');
  perform teste.v18(not (teste.proc18('t18_parc', 60)->'bloqueios' ? 'DECISAO_PARCIAL_SEM_VALOR') and teste.proc18('t18_parc', 60)->>'situacao' = 'DEFINITIVO'
                    and (app.auto_valor_atual(teste.doc18('t18_parc'))->>'valor')::numeric = 900.00
                    and not exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_parc' and tipo = 'VALOR_A_CONFIRMAR' and status = 'ABERTA'),
    'valor resultante informado: o valor vigente do auto passa a ser o da decisão e a pendência fecha');
  perform teste.deve_falhar(format($q$select public.dfp_contencioso_valor_resultante(%L, 800.00, 'Decisão de novo, outro valor')$q$, v), 'sem valor');
end $$;

-- recurso antes da ciência formal = comparecimento; 2ª instância só pela direção; DECISAO_FINAL com a ciência (sem carência)
do $$
declare r jsonb; v1 uuid; v2 uuid;
begin
  v1 := (public.dfp_contencioso_registrar('t18_rec', 'P-18/5', app.hoje('niteroi-rj') - 45)->>'id')::uuid;
  perform public.dfp_contencioso_decidir(v1, 'IMPROCEDENTE', 'Defesa improcedente, mantida a autuação.', null, null);
  r := public.dfp_contencioso_registrar('t18_rec', 'R-18/5', app.hoje('niteroi-rj'));
  v2 := (r->>'id')::uuid;
  perform teste.v18(r->>'tipo' = 'RECURSO' and (r->>'tempestiva')::boolean
                    and (select ciencia_decisao_em = app.hoje('niteroi-rj') and ciencia_decisao_meio = 'COMPARECIMENTO' from public.dfp_contencioso where id = v1)
                    and teste.proc18('t18_rec')->>'situacao' = 'SUSPENSO',
    'recurso antes da ciência da decisão: o comparecimento supre a intimação (art. 26 §5º) e o recurso é tempestivo');
  perform teste.deve_falhar(format($q$select public.dfp_contencioso_decidir(%L, 'IMPROCEDENTE', 'Recurso improcedente pelo coordenador', null, null)$q$, v2), 'direção/conselho');
  perform set_config('teste.rec_v2', v2::text, false);
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_dir', false);
set role authenticated;
do $$
declare v2 uuid := current_setting('teste.rec_v2')::uuid; p jsonb;
begin
  perform public.dfp_contencioso_decidir(v2, 'IMPROCEDENTE', 'Recurso conhecido e não provido. Mantida a autuação.', null, 'NIT-0000002');
  perform teste.v18(teste.proc18('t18_rec', 400)->>'situacao' = 'DECIDIDO_2A', '2ª instância decidida sem ciência: aguarda a ciência (nunca definitiva)');
  perform public.dfp_contencioso_ciencia_decisao(v2, app.hoje('niteroi-rj'), 'ELETRONICO');
  p := teste.proc18('t18_rec');
  perform teste.v18(p->>'situacao' = 'DEFINITIVO' and p->>'fundamento' = 'DECISAO_FINAL' and (p->>'data_constituicao')::date = app.hoje('niteroi-rj')
                    and (select prazo_recurso_vencimento is null from public.dfp_contencioso where id = v2),
    'DECISAO_FINAL: decisão de última instância + ciência, sem prazo recursal');
  perform teste.deve_falhar($q$select public.dfp_contencioso_registrar('t18_rec', 'R-18/6', app.hoje('niteroi-rj'))$q$, 'não cabe nova instância');
end $$;
-- PROCEDENTE anula; recurso de ofício (B-03) segura até o reexame
reset role;
update public.tenants set settings = jsonb_set(settings, '{cobranca,prazos}', '{"recurso_oficio": true, "recurso_oficio_valor_minimo": 100}') where slug = 'niteroi-rj';
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare v uuid; r jsonb;
begin
  v := (public.dfp_contencioso_registrar('t18_proc', 'P-18/7', app.hoje('niteroi-rj') - 45)->>'id')::uuid;
  r := public.dfp_contencioso_decidir(v, 'PROCEDENTE', 'Procedente: o estabelecimento estava licenciado na data.', null, null);
  perform teste.v18((r->>'reexame_pendente')::boolean and teste.proc18('t18_proc')->>'situacao' = 'AGUARDANDO_REEXAME',
    'B-03: decisão favorável acima do limite aguarda o reexame necessário');
  perform teste.deve_falhar(format($q$select public.dfp_contencioso_reexame(%L, true, 'Confirmada pela autoridade.')$q$, v), 'autoridade superior');
  perform set_config('teste.proc_v', v::text, false);
  v := (public.dfp_contencioso_registrar('t18_ree', 'P-18/8', app.hoje('niteroi-rj') - 45)->>'id')::uuid;
  r := public.dfp_contencioso_decidir(v, 'PARCIAL', 'Parcialmente procedente: reduz a multa.', 1000.00, null);
  perform set_config('teste.ree_v', v::text, false);
end $$;
reset role;
update public.tenants set settings = settings #- '{cobranca,prazos,recurso_oficio}' #- '{cobranca,prazos,recurso_oficio_valor_minimo}' where slug = 'niteroi-rj';
select set_config('request.jwt.claim.sub', :'uid_dir', false);
set role authenticated;
do $$
declare v uuid := current_setting('teste.proc_v')::uuid; w uuid := current_setting('teste.ree_v')::uuid; p jsonb;
begin
  perform public.dfp_contencioso_reexame(v, true, 'Reexame: confirmada a nulidade do auto.');
  perform teste.v18(teste.proc18('t18_proc')->>'situacao' = 'ANULADO' and teste.sit18('t18_proc', 400) = 'ANULADO', 'reexame confirma a procedência: auto ANULADO');
  perform public.dfp_contencioso_reexame(w, false, 'Reexame: reformada, mantém a multa integral.', null);
  p := teste.proc18('t18_ree');
  perform teste.v18(p->>'situacao' = 'DECIDIDO_1A' and (select status = 'IMPROCEDENTE' and decisao_final and ciencia_decisao_em is null from public.dfp_contencioso where id = w),
    'reexame reforma a decisão favorável: vira decisão final e precisa de nova ciência');
  perform public.dfp_contencioso_ciencia_decisao(w, app.hoje('niteroi-rj'), 'PESSOAL');
  p := teste.proc18('t18_ree');
  perform teste.v18(p->>'situacao' = 'DEFINITIVO' and p->>'fundamento' = 'DECISAO_FINAL', 'reforma no reexame + ciência = DECISAO_FINAL');
end $$;
reset role;
-- B-04: agravamento só com ciência prévia para alegações
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare v uuid;
begin
  v := (public.dfp_contencioso_registrar('t18_agr', 'P-18/9', app.hoje('niteroi-rj') - 45)->>'id')::uuid;
  perform teste.deve_falhar(format($q$select public.dfp_contencioso_decidir(%L, 'PARCIAL', 'Agrava: reincidência comprovada.', 3600.00, null)$q$, v), 'ciência prévia');
  perform public.dfp_contencioso_cientificar_agravamento(v, app.hoje('niteroi-rj') - 1, 'Intimação para alegações nº 18/2026');
  perform teste.v18((public.dfp_contencioso_decidir(v, 'PARCIAL', 'Agrava: reincidência comprovada.', 3600.00, null)->>'valor_resultante')::numeric = 3600.00,
    'B-04: agravamento aceito só depois da ciência prévia ao recorrente');
end $$;
reset role;
-- B-05: assinatura não validada e suspensão judicial impedem a constituição (pendência AUTO_NAO_CONSTITUIVEL); encerrada, constitui
do $$
declare r jsonb;
begin
  r := app.constituir_definitivo_det(teste.doc18('t18_ass'), 'teste', true);
  perform teste.v18(r->>'status' = 'BLOQUEADO' and r->>'codigo' = 'ASSINATURA_NAO_VALIDA'
                    and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_ass' and tipo = 'AUTO_NAO_CONSTITUIVEL' and status = 'ABERTA'),
    'B-05: auto com assinatura não validada não constitui (pendência AUTO_NAO_CONSTITUIVEL)');
end $$;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_auto_impedimento('t18_sus', '{"tipo": "LIMINAR", "referencia": "Proc 1"}')$q$, 'tipo');
do $$
declare r jsonb;
begin
  r := public.dfp_auto_impedimento('t18_sus', jsonb_build_object('tipo', 'SUSPENSAO_JUDICIAL', 'referencia', 'Processo 0800001-18.2026.8.19.0002', 'data', app.hoje('niteroi-rj') - 1));
  perform teste.v18(teste.proc18('t18_sus')->'bloqueios' ? 'SUSPENSAO_JUDICIAL', 'suspensão judicial registrada vira impedimento da constituição');
  perform public.dfp_auto_impedimento('t18_sus', '{"acao": "ENCERRAR", "tipo": "SUSPENSAO_JUDICIAL", "texto": "Liminar revogada em agravo."}');
  perform teste.v18(not (teste.proc18('t18_sus')->'bloqueios' ? 'SUSPENSAO_JUDICIAL'), 'suspensão encerrada libera a constituição');
end $$;
reset role;
-- J1: petição no SEI a conferir impede a constituição (a pendência é do SEI: nada de AUTO_NAO_CONSTITUIVEL); conferida, constitui
select teste.auto18('t18_pet', 9842, teste.cnpj18('180000420001'), 60, 30);
select teste.auto18('t18_pet2', 9843, teste.cnpj18('180000430001'), 60, 30);
do $$
declare r jsonb;
begin
  perform app.integracao_pendencia_abrir('niteroi-rj', 'VERIFICAR_PETICAO', 'Há 1 documento de usuário externo no processo depois da ciência', null, 't18_pet', null, null, '{}'::jsonb);
  r := app.constituir_definitivo_det(teste.doc18('t18_pet'), 'teste', true);
  perform teste.v18(r->>'status' = 'BLOQUEADO' and r->>'codigo' = 'VERIFICAR_PETICAO' and teste.proc18('t18_pet')->>'situacao' = 'DEFINITIVO'
                    and not exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_pet' and tipo = 'AUTO_NAO_CONSTITUIVEL')
                    and not exists (select 1 from public.dfp_auto_constituicao where documento_id = 't18_pet'),
    'J1: petição no SEI depois da ciência a conferir — o auto revel não é constituído');
  perform app.integracao_pendencia_resolver('niteroi-rj', 'VERIFICAR_PETICAO', null, 't18_pet', 'teste', '{"conferida": "sem defesa a registrar"}'::jsonb);
  perform teste.v18((app.constituir_definitivo_det(teste.doc18('t18_pet'), 'teste', true))->>'status' = 'CONSTITUIDO', 'petição conferida (nada a registrar): constitui');
  -- com a migração do SEI: verificação de petição ainda em curso também segura (app.sei_peticao_pendente)
  if to_regprocedure('app.sei_peticao_pendente(public.dfp_documentos)') is null then
    raise notice 'ok: (sem a migração do SEI a verificação de petição em curso não se aplica)';
    return;
  end if;
  insert into public.dfp_conectores (id, tenant_id, tipo, nome, sistema, modo, ativo, config) values ('con_t18_sei', 'niteroi-rj', 'SEI', 'SEI (teste 18)', 'SEI', 'PULL', false, '{}');
  insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, payload, status, chave_idempotencia)
  values ('niteroi-rj', 'con_t18_sei', 'sei.processo_verificar', '{"motivo": "PETICAO", "documento_id": "t18_pet2"}', 'PENDENTE', 'niteroi-rj::t18:peticao');
  r := app.constituir_definitivo_det(teste.doc18('t18_pet2'), 'teste', true);
  perform teste.v18(r->>'status' = 'BLOQUEADO' and r->>'codigo' = 'VERIFICAR_PETICAO', 'J1 com o SEI: verificação de petição ainda em curso segura a constituição por revelia');
  update public.dfp_eventos_saida set status = 'CONCLUIDO', concluido_em = now() where chave_idempotencia = 'niteroi-rj::t18:peticao';
  perform teste.v18((app.constituir_definitivo_det(teste.doc18('t18_pet2'), 'teste', true))->>'status' = 'CONSTITUIDO', 'verificação concluída sem petição: constitui');
end $$;
-- termo de revelia exigido pela lei local; instância única
update public.tenants set settings = jsonb_set(settings, '{cobranca,prazos}', '{"termo_revelia": true}') where slug = 'niteroi-rj';
select teste.auto18('t18_termo', 9816, teste.cnpj18('180000160001'), 60, 30);
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare p jsonb;
begin
  perform teste.v18(teste.proc18('t18_termo')->>'situacao' = 'AGUARDANDO_TERMO_REVELIA', 'lei exige termo de revelia: aguarda o termo');
  perform teste.deve_falhar($q$select public.dfp_auto_registrar_revelia('t18_termo', app.hoje('niteroi-rj') - 40, 'Termo 1/2026')$q$, 'depois do prazo');
  perform public.dfp_auto_registrar_revelia('t18_termo', app.hoje('niteroi-rj') - 10, 'Termo de revelia nº 1/2026');
  p := teste.proc18('t18_termo');
  perform teste.v18(p->>'situacao' = 'DEFINITIVO' and (p->>'data_constituicao')::date = app.hoje('niteroi-rj') - 10, 'termo registrado: definitivo na data do termo');
  perform teste.deve_falhar($q$select public.dfp_auto_registrar_revelia('t18_termo', app.hoje('niteroi-rj') - 9, 'Termo 2/2026')$q$, 'gravação única');
end $$;
reset role;
update public.tenants set settings = jsonb_set(settings #- '{cobranca,prazos,termo_revelia}', '{cobranca,prazos}', '{"instancias": 1}') where slug = 'niteroi-rj';
select teste.auto18('t18_unica', 9817, teste.cnpj18('180000170001'), 70, 40);
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare v uuid; p jsonb;
begin
  v := (public.dfp_contencioso_registrar('t18_unica', 'P-18/10', app.hoje('niteroi-rj') - 45)->>'id')::uuid;
  perform public.dfp_contencioso_decidir(v, 'IMPROCEDENTE', 'Improcedente em instância única.', null, null);
  perform teste.deve_falhar($q$select public.dfp_contencioso_registrar('t18_unica', 'R-1', app.hoje('niteroi-rj'))$q$, 'instância única');
  perform public.dfp_contencioso_ciencia_decisao(v, app.hoje('niteroi-rj'), 'AR');
  p := teste.proc18('t18_unica');
  perform teste.v18(p->>'situacao' = 'DEFINITIVO' and p->>'fundamento' = 'DECISAO_FINAL', 'instância única: a decisão de 1ª instância é final (com a ciência)');
end $$;
reset role;
update public.tenants set settings = settings #- '{cobranca,prazos,instancias}' where slug = 'niteroi-rj';

-- ------------------------------------------------------------------ 4. constituição definitiva (C-09) e vencimento (§3.3, J2)
select teste.auto18('t18_txt', 9818, teste.cnpj18('180000180001'), 60, 30, '{"multa": "Referência M2 — R$ 457,25", "multa_valor": null}');
do $$
declare r jsonb; k public.dfp_auto_constituicao;
begin
  r := app.constituir_definitivo_det(teste.doc18('t18_rev'), 'teste', true);
  select * into k from public.dfp_auto_constituicao where documento_id = 't18_rev';
  perform teste.v18(r->>'status' = 'CONSTITUIDO' and k.versao = 1 and k.fundamento = 'REVELIA' and k.valor_definitivo = 1800.00
                    and k.vencimento_pagamento = app.hoje('niteroi-rj') - 30 and k.data_constituicao = app.hoje('niteroi-rj') - 29
                    and k.exercicio = extract(year from app.hoje('niteroi-rj') - 29) and k.data_base_valor = k.data_constituicao
                    and (select situacao from public.dfp_auto_cobranca where documento_id = 't18_rev') = 'AGUARDANDO',
    'constituição: REVELIA, valor da emissão, vencimento = fim do prazo de defesa (J2: sem prazo mínimo inventado), cobrança AGUARDANDO');
  perform teste.v18((app.constituir_definitivo_det(teste.doc18('t18_rev'), 'teste', true))->>'status' = 'JA_CONSTITUIDO'
                    and (select count(*) from public.dfp_auto_constituicao where documento_id = 't18_rev') = 1, 'C-09: constituir de novo devolve a mesma (uma vez por versão)');
  begin update public.dfp_auto_constituicao set valor_definitivo = 1 where documento_id = 't18_rev'; raise exception 'FALHOU: alterou a constituição';
  exception when others then if sqlerrm not like '%gravação única%' then raise exception 'FALHOU: alteração da constituição: %', sqlerrm; end if; end;
  begin delete from public.dfp_auto_constituicao where documento_id = 't18_rev'; raise exception 'FALHOU: apagou a constituição';
  exception when others then if sqlerrm not like '%gravação única%' then raise exception 'FALHOU: exclusão da constituição: %', sqlerrm; end if; end;
  raise notice 'ok: constituição é gravação única (não muda nem se apaga)';
  -- valor extraído do texto: não constitui; pendência VALOR_A_CONFIRMAR
  r := app.constituir_definitivo_det(teste.doc18('t18_txt'), 'teste', true);
  perform teste.v18(r->>'status' = 'PENDENCIA' and r->>'codigo' = 'VALOR_A_CONFIRMAR' and (select origem from public.dfp_auto_valor where documento_id = 't18_txt') = 'EXTRAIDO_TEXTO'
                    and (select valor_originario from public.dfp_auto_valor where documento_id = 't18_txt') = 457.25
                    and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_txt' and tipo = 'VALOR_A_CONFIRMAR' and status = 'ABERTA'),
    'C-05: valor tirado do texto do auto (1º valor em reais) exige confirmação da chefia: nada constituído');
end $$;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_auto_valor_confirmar('t18_txt', 4572.50, '{}')$q$, 'chefia');
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_auto_valor_confirmar('t18_txt', 45.725, '{}')$q$, 'valor inválido');
select teste.deve_falhar($q$select public.dfp_auto_valor_confirmar('t18_rev', 2000.00, '{}')$q$, 'já foi constituído');
do $$
declare r jsonb;
begin
  r := public.dfp_auto_valor_confirmar('t18_txt', 4572.50, '{"unidade": "UFM", "quantidade": 200, "valor_unidade": 22.8625, "data_conversao": "2026-08-01"}');
  perform teste.v18(r->>'constituicao' = 'CONSTITUIDO' and (select valor_definitivo from public.dfp_auto_constituicao where documento_id = 't18_txt') = 4572.50
                    and not exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_txt' and tipo = 'VALOR_A_CONFIRMAR' and status = 'ABERTA'),
    'valor confirmado pela chefia: constitui com o valor confirmado e fecha a pendência');
end $$;
reset role;
-- modo B (notificação para pagar em 15 dias) e data-base pela conversão; prazo mínimo só quando configurado (J2)
update public.tenants set settings = jsonb_set(jsonb_set(settings, '{cobranca,prazos}', '{"pagamento_modo": "B", "pagamento_dias": 15}'), '{cobranca,data_base_valor}', '"CONVERSAO"')
 where slug = 'niteroi-rj';
select teste.auto18('t18_modob', 9819, teste.cnpj18('180000190001'), 60, 30, '{"multa_memoria": {"unidade": "UFM", "data_conversao": "2026-07-15"}}');
select teste.auto18('t18_min', 9820, teste.cnpj18('180000200001'), 60, 30);
do $$
declare k public.dfp_auto_constituicao;
begin
  perform app.constituir_definitivo_det(teste.doc18('t18_modob'), 'teste', true);
  select * into k from public.dfp_auto_constituicao where documento_id = 't18_modob';
  perform teste.v18(k.vencimento_pagamento = app.vencimento('niteroi-rj', k.data_constituicao, 15) and k.data_base_valor = date '2026-07-15',
    'modo B: vencimento N dias depois da constituição (dias do município); data-base da conversão (memória de cálculo)');
  update public.tenants set settings = jsonb_set(settings, '{cobranca,prazos}', '{"pagamento_modo": "A", "pagamento_minimo_dias": 10}') where slug = 'niteroi-rj';
  perform app.constituir_definitivo_det(teste.doc18('t18_min'), 'teste', true);
  select * into k from public.dfp_auto_constituicao where documento_id = 't18_min';
  perform teste.v18(k.vencimento_pagamento = app.vencimento('niteroi-rj', app.hoje('niteroi-rj'), 10),
    'J2: com pagamento_minimo_dias configurado pela Procuradoria, o débito não nasce vencido');
end $$;
update public.tenants set settings = jsonb_set(settings #- '{cobranca,data_base_valor}', '{cobranca,prazos}', '{}') where slug = 'niteroi-rj';

-- ------------------------------------------------------------------ 5. conector e-Cidade, de-para e payload (§2.6)
insert into public.dfp_conectores (id, tenant_id, tipo, nome, sistema, modo, ativo, config)
values ('con_t18_ec', 'niteroi-rj', 'ECIDADE', 'e-Cidade Niterói (teste 18)', 'ECIDADE', 'PULL', true,
        '{"instit": 1, "usuario_integracao": {"id_usuario": 4321, "login": "dfp.integracao"}, "coddepto": 55, "modo_lancamento": "DIVERSOS",
          "origem_preferida": "CGM", "cgm": {"criar_se_ausente": true, "desempate": "MANUAL", "enviar_contatos": false, "tipo_empresa_pf": 31, "tipo_empresa_pj": 36},
          "dry_run": true, "lancamento_automatico": true, "verificar_contribuinte_na_emissao": true, "reconciliacao_hora": "23:59",
          "fiscal": {"historico_arrehist": 400}}');
insert into public.dfp_conectores_segredos (conector_id, hmac_secret) values ('con_t18_ec', repeat('e', 64));
insert into public.dfp_ecidade_mapa_infracao (tenant_id, conector_id, chave_infracao, descricao, procdiver, receita_esperada, tipo_debito_esperado, historico_esperado, proced_divida_esperada, vigencia_inicio)
values ('niteroi-rj', 'con_t18_ec', '*', 'Padrão posturas', 9901, 9901, 9901, 9901, 9901, date '2000-01-01');
select teste.auto18('t18_pay', 9821, teste.cnpj18('180000210001'), 60, 30,
  '{"sujeito": {"cpf_cnpj": "XX", "nome": "Comércio Dezoito — Filial 😀 \\ \"Centro\" Ltda", "domicilio": {"logradouro": "Rua do Domicílio", "numero": "10", "bairro": "Centro", "municipio_ibge": "3303302", "uf": "RJ", "cep": "24020-070", "origem": "DECLARADO_AUTUADO"}}}');
select teste.auto18('t18_nodoc', 9822, '', 60, 30);
select teste.auto18('t18_dv', 9823, '11.222.333/0001-80', 60, 30);
select teste.auto18('t18_alfa', 9824, '12.ABC.345/01DE-35', 60, 30);
select teste.auto18('t18_ato', 9825, teste.cnpj18('180000250001'), 60, 30);
do $$
declare p jsonb; k text; v_proib text[] := array['telefone', 'email', 'whatsapp', 'recebedor', 'ip', 'geo', 'fotos', 'relato', 'latitude', 'longitude'];
begin
  perform app.constituir_definitivo_det(teste.doc18('t18_pay'), 'teste', true);
  p := app.payload_auto_definitivo(teste.doc18('t18_pay'), 1::smallint);
  -- lista fechada: nenhuma chave proibida em nível algum (L-01/L-08)
  if exists (with recursive t(j) as (select p union all select v.value from t, jsonb_each(case when jsonb_typeof(t.j) = 'object' then t.j else '{}'::jsonb end) v)
             select 1 from t, jsonb_object_keys(case when jsonb_typeof(t.j) = 'object' then t.j else '{}'::jsonb end) kk where kk = any (v_proib)) then
    raise exception 'FALHOU: dado proibido no payload do lançamento %', p; end if;
  if p->>'schema' <> 'dfp.auto.definitivo/2' or (p->>'versao_constituicao')::int <> 1 or p->'valor'->>'definitivo' <> '1800.00'
     or p->'sujeito_passivo'->>'cpf_cnpj' <> teste.cnpj18('180000210001') or p->'sujeito_passivo'->>'natureza' <> 'PJ'
     or p->'ecidade'->>'origem_preferida' <> 'CGM' or (p->'ecidade'->>'dry_run')::boolean is not true or (p->'ecidade'->>'procdiver')::int <> 9901
     or (p->'ecidade'->'cgm'->>'criar_se_ausente')::boolean is not true or (p->'ecidade'->'cgm'->>'enviar_contatos')::boolean
     or p->'cobranca'->>'data_lancamento' <> app.hoje('niteroi-rj')::text or (p->'cobranca'->>'exercicio')::int <> extract(year from app.hoje('niteroi-rj') - 29)
     or p->'processo'->>'fundamento_constituicao' <> 'REVELIA' or p->'fundamento'->>'dispositivo_infringido' not like 'Art. 121%' then
    raise exception 'FALHOU: payload do auto.definitivo %', p; end if;
  if p->'sujeito_passivo'->>'nome' ~ '[\\"😀—]' or p->'sujeito_passivo'->'domicilio'->>'cep' <> '24020070'
     or length(p->'ecidade'->>'texto_obs') > 150 or p->'ecidade'->>'texto_obs' !~ '^AI nº 2026-9821 .*\[DFP:t18_pay\]$' then
    raise exception 'FALHOU: saneamento do nome/CEP e texto de origem para a CDA (≤ 150, marcador por último): % | %', p->'sujeito_passivo'->>'nome', p->'ecidade'->>'texto_obs'; end if;
  raise notice 'ok: payload do lançamento: lista fechada (sem telefone, e-mail, relato…), CGM como origem (E4), simulação vigente, data local, exercício, nome saneado, texto da CDA ≤ 150 com o marcador por último (E7/E16)';
  -- C-01 / DV / B-13
  perform app.constituir_definitivo_det(teste.doc18(x), 'teste', true) from unnest(array['t18_nodoc', 't18_dv', 't18_alfa', 't18_ato']) x;
  perform teste.deve_falhar($q$select app.payload_auto_definitivo(teste.doc18('t18_nodoc'), 1::smallint)$q$, 'DADOS_INCOMPLETOS');
  perform teste.deve_falhar($q$select app.payload_auto_definitivo(teste.doc18('t18_dv'), 1::smallint)$q$, 'DOCUMENTO_INVALIDO');
  perform teste.deve_falhar($q$select app.payload_auto_definitivo(teste.doc18('t18_alfa'), 1::smallint)$q$, 'CNPJ_ALFANUMERICO_SEM_SUPORTE_ECIDADE');
  update public.dfp_conectores set config = config || '{"aceita_cnpj_alfanumerico": true}' where id = 'con_t18_ec';
  perform teste.v18(app.payload_auto_definitivo(teste.doc18('t18_alfa'), 1::smallint)->'sujeito_passivo'->>'cpf_cnpj' = '12ABC34501DE35',
    'B-13: CNPJ alfanumérico só segue quando o conector declara suporte (testado na homologação)');
  update public.dfp_conectores set config = config - 'aceita_cnpj_alfanumerico' where id = 'con_t18_ec';
  -- J3: domicílio do local da infração nunca cria CGM, mesmo com criar_se_ausente
  p := app.payload_auto_definitivo(teste.doc18('t18_ato'), 1::smallint);
  perform teste.v18(p->'sujeito_passivo'->'domicilio'->>'origem' = 'ATO' and (p->'ecidade'->'cgm'->>'criar_se_ausente')::boolean is false
                    and p->'sujeito_passivo'->'domicilio'->>'municipio_ibge' = '3303302',
    'J3: domicílio tirado do ato (local da infração) vai como ATO e nunca cria CGM');
end $$;
-- J3 (revisão da 2.14): a origem do domicílio escrita pelo APARELHO na emissão não vale como confirmação. CHEFIA, CADASTRO_MOBILIARIO,
-- BRASILAPI e ECIDADE vindos do payload viram ATO (não criam CGM); só a chefia (dfp_auto_sujeito_confirmar) libera a criação.
select teste.auto18('t18_j3_' || lower(o.og), 9850 + o.n::int, teste.cnpj18('1800005' || o.n || '0001'), 60, 30,
  jsonb_build_object('sujeito', jsonb_build_object('domicilio', jsonb_build_object('logradouro', 'Praça da Infração', 'numero', '1', 'bairro', 'Centro',
    'municipio_ibge', '3303302', 'uf', 'RJ', 'cep', '24020070', 'origem', o.og))))
  from unnest(array['CHEFIA', 'CADASTRO_MOBILIARIO', 'BRASILAPI', 'ECIDADE']) with ordinality o(og, n);
do $$
declare p jsonb; og text; v_id text;
begin
  foreach og in array array['CHEFIA', 'CADASTRO_MOBILIARIO', 'BRASILAPI', 'ECIDADE'] loop
    v_id := 't18_j3_' || lower(og);
    perform app.constituir_definitivo_det(teste.doc18(v_id), 'teste', true);
    p := app.payload_auto_definitivo(teste.doc18(v_id), 1::smallint);
    if p->'sujeito_passivo'->'domicilio'->>'origem' <> 'ATO' or (p->'ecidade'->'cgm'->>'criar_se_ausente')::boolean is not false
       or p->'sujeito_passivo'->'domicilio' ? 'origem_informada'
       or (select domicilio->>'origem' <> 'ATO' or domicilio->>'origem_informada' <> og or origem <> 'EMISSAO' from public.dfp_auto_sujeito where documento_id = v_id) then
      raise exception 'FALHOU: J3 — origem % escrita pelo aparelho criaria CGM sem confirmação da chefia: %', og, p->'sujeito_passivo'->'domicilio'; end if;
  end loop;
  if not (select (config->'cgm'->>'criar_se_ausente')::boolean from public.dfp_conectores where id = 'con_t18_ec') then
    raise exception 'FALHOU: cenário — o conector do teste deveria permitir criar CGM'; end if;
  raise notice 'ok: J3 — origem do domicílio escrita pelo aparelho na emissão (CHEFIA, CADASTRO_MOBILIARIO, BRASILAPI, ECIDADE) vira ATO e não cria CGM; o que foi informado fica em origem_informada, fora do payload do e-Cidade';
end $$;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_auto_sujeito_confirmar('t18_j3_chefia', '{"domicilio": {"logradouro": "Rua do Domicílio", "numero": "5", "bairro": "Centro", "municipio_ibge": "3303302", "uf": "RJ", "cep": "24020070", "origem": "CHEFIA"}}')$q$, 'confirmado pela chefia');
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.v18((public.dfp_auto_sujeito_confirmar('t18_j3_chefia', '{"domicilio": {"logradouro": "Rua do Domicílio", "numero": "5", "bairro": "Centro", "municipio_ibge": "3303302", "uf": "RJ", "cep": "24020070", "origem": "CHEFIA"}}')->>'status') = 'ok',
  'J3: o fiscal não confirma o domicílio; a chefia confirma (auditado)');
reset role;
do $$
declare p jsonb := app.payload_auto_definitivo(teste.doc18('t18_j3_chefia'), 1::smallint);
begin
  perform teste.v18(p->'sujeito_passivo'->'domicilio'->>'origem' = 'CHEFIA' and p->'sujeito_passivo'->'domicilio'->>'logradouro' = 'Rua do Domicílio'
                    and (p->'ecidade'->'cgm'->>'criar_se_ausente')::boolean is true
                    and (select origem = 'CHEFIA' and confirmado_por = 'u_coord' from public.dfp_auto_sujeito where documento_id = 't18_j3_chefia')
                    and exists (select 1 from public.dfp_auditoria a where a.acao = 'AUTO_SUJEITO_CONFIRMADO' and a.entidade_id = 't18_j3_chefia'),
    'J3: só depois da confirmação da chefia o domicílio vale para criar o CGM (criar_se_ausente = true no payload)');
end $$;
-- §4.3/E4: CGM é a origem padrão; inscrição só com parecer da Procuradoria registrado (e o agente confere a titularidade)
do $$
declare p jsonb;
begin
  update public.dfp_conectores set config = config || '{"origem_preferida": "INSCRICAO_SE_TITULAR"}' where id = 'con_t18_ec';
  p := app.payload_auto_definitivo(teste.doc18('t18_pay'), 1::smallint);
  perform teste.v18(p->'ecidade'->>'origem_preferida' = 'CGM', 'E4: inscrição como origem sem parecer da Procuradoria registrado → o lançamento vai pelo CGM do autuado');
  update public.dfp_conectores set config = config || '{"parecer_origem": {"numero": "Parecer PGM 18/2026", "data": "2026-11-10"}}' where id = 'con_t18_ec';
  p := app.payload_auto_definitivo(teste.doc18('t18_pay'), 1::smallint);
  perform teste.v18(p->'ecidade'->>'origem_preferida' = 'INSCRICAO_SE_TITULAR', '§4.3: com o parecer registrado, inscrição só se o autuado for o titular (senão o agente devolve TITULAR_ALTERADO)');
  update public.dfp_conectores set config = config - 'origem_preferida' - 'parecer_origem' where id = 'con_t18_ec';
end $$;
-- de-para: chave específica vigente na data da constituição; sem linha → MAPA_AUSENTE
do $$
declare p jsonb; v_disp uuid;
begin
  select d.id into v_disp from public.tenant_lei_dispositivos d join public.tenants t on t.id = d.tenant_id where t.slug = 'niteroi-rj' limit 1;
  perform set_config('teste.disp', v_disp::text, false);
  perform teste.auto18('t18_mapa', 9826, teste.cnpj18('180000260001'), 60, 30, jsonb_build_object('dispositivo', v_disp));
  perform app.constituir_definitivo_det(teste.doc18('t18_mapa'), 'teste', true);
  insert into public.dfp_ecidade_mapa_infracao (tenant_id, conector_id, chave_infracao, procdiver, vigencia_inicio, vigencia_fim)
  values ('niteroi-rj', 'con_t18_ec', v_disp::text, 9902, date '2000-01-01', app.hoje('niteroi-rj') - 100),
         ('niteroi-rj', 'con_t18_ec', v_disp::text, 9903, app.hoje('niteroi-rj') - 99, null);
  p := app.payload_auto_definitivo(teste.doc18('t18_mapa'), 1::smallint);
  perform teste.v18((p->'ecidade'->>'procdiver')::int = 9903 and p->'fundamento'->>'chave_infracao' = v_disp::text,
    '§4.2: de-para da infração vigente na data da constituição (troca de receita entre exercícios) tem precedência sobre o padrão');
  update public.dfp_ecidade_mapa_infracao set ativo = false where conector_id = 'con_t18_ec';
  perform teste.deve_falhar($q$select app.payload_auto_definitivo(teste.doc18('t18_mapa'), 1::smallint)$q$, 'MAPA_AUSENTE');
  -- o envio sem de-para (como a rotina o registra) abre a pendência MAPA_AUSENTE, sem evento na fila
  perform teste.deve_falhar($q$select app.cobranca_enviar(teste.doc18('t18_mapa'), 'teste', true)$q$, 'MAPA_AUSENTE');
  perform app.integracao_pendencia_abrir('niteroi-rj', 'MAPA_AUSENTE', 'infração sem de-para vigente', 'con_t18_ec', 't18_mapa', null, 'MAPA_AUSENTE', '{"etapa": "payload"}'::jsonb);
  if not exists (select 1 from public.dfp_integracao_pendencias where tipo = 'MAPA_AUSENTE' and documento_id = 't18_mapa' and status = 'ABERTA' and evento_saida_id is null) then
    raise exception 'FALHOU: cenário — envio sem de-para deveria abrir MAPA_AUSENTE sem evento'; end if;
end $$;
-- "Reenviar" na pendência sem evento (pedido do lote B à base): sem o de-para continua aberta; com o de-para, envia e fecha
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb; v bigint := (select id from public.dfp_integracao_pendencias where tipo = 'MAPA_AUSENTE' and documento_id = 't18_mapa' and status = 'ABERTA');
begin
  r := public.dfp_admin_resolver_pendencia(v, 'REENVIAR', '{}');
  if r->>'status' <> 'ABERTA' or not (r->'resultado'->>'manter_aberta')::boolean or r->'resultado'->>'codigo' <> 'MAPA_AUSENTE' then raise exception 'FALHOU: reenviar sem de-para deveria manter a pendência aberta: %', r; end if;
end $$;
reset role;
update public.dfp_ecidade_mapa_infracao set ativo = true where conector_id = 'con_t18_ec' and chave_infracao = '*';
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb; v bigint := (select id from public.dfp_integracao_pendencias where tipo = 'MAPA_AUSENTE' and documento_id = 't18_mapa' and status = 'ABERTA');
begin
  r := public.dfp_admin_resolver_pendencia(v, 'REENVIAR', '{}');
  perform teste.v18(r->>'status' = 'RESOLVIDA' and r->'resultado'->>'status' in ('SIMULACAO', 'ENVIADO')
                    and teste.sim18($s$select 1 from public.dfp_integracao_pendencias where tipo = 'MAPA_AUSENTE' and documento_id = 't18_mapa' and status = 'ABERTA'$s$) is false
                    and teste.sim18($s$select 1 from public.dfp_eventos_saida where entidade_id = 't18_mapa' and evento_tipo in ('auto.simular', 'auto.definitivo')$s$),
    'Reenviar em pendência sem evento (MAPA_AUSENTE): sem o de-para continua aberta; cadastrado o de-para, reconstitui, envia e fecha a pendência');
end $$;
reset role;
-- E15: a data do lançamento é a do MUNICÍPIO (fuso), não a do servidor
do $$
declare v_fuso text := case when extract(hour from now() at time zone 'America/Sao_Paulo') >= 7 then 'Pacific/Kiritimati' else 'Pacific/Pago_Pago' end; p jsonb;
begin
  update public.dfp_tenants set fuso_horario = v_fuso where id = 'niteroi-rj';
  p := app.payload_auto_definitivo(teste.doc18('t18_pay'), 1::smallint);
  perform teste.v18((p->'cobranca'->>'data_lancamento')::date = (now() at time zone v_fuso)::date
                    and (p->'cobranca'->>'data_lancamento')::date <> (now() at time zone 'America/Sao_Paulo')::date,
    'E15: data do lançamento pela data local do município (fuso ' || v_fuso || '), diferente da data do servidor');
  update public.dfp_tenants set fuso_horario = 'America/Sao_Paulo' where id = 'niteroi-rj';
end $$;

-- ------------------------------------------------------------------ 6. rotina e E3 (simulação × lançamento real)
do $$
declare r jsonb; e public.dfp_eventos_saida; n integer;
begin
  r := app.cobranca_rotina('niteroi-rj');
  select * into e from public.dfp_eventos_saida where conector_id = 'con_t18_ec' and entidade_id = 't18_rev' and evento_tipo = 'auto.simular';
  perform teste.v18(e.id is not null and e.chave_idempotencia like 'niteroi-rj:t18_rev:auto.simular:%' and e.sequencia_entidade is null
                    and (e.payload->'ecidade'->>'dry_run')::boolean
                    and not teste.sim18($s$select 1 from public.dfp_eventos_saida where conector_id = 'con_t18_ec' and evento_tipo = 'auto.definitivo'$s$)
                    and (select situacao from public.dfp_auto_cobranca where documento_id = 't18_rev') = 'AGUARDANDO',
    'E3: conector em simulação — a rotina envia só auto.simular (chave própria, fora da ordem do documento); nenhum auto.definitivo');
  perform teste.v18(exists (select 1 from public.dfp_auto_constituicao where documento_id = 't18_car') is false
                    and (r->>'constituidos')::int >= 1, 'rotina constitui os definitivos e respeita a carência');
  select count(*) into n from public.dfp_eventos_saida where conector_id = 'con_t18_ec' and evento_tipo = 'auto.simular';
  perform app.cobranca_rotina('niteroi-rj');
  perform teste.v18((select count(*) from public.dfp_eventos_saida where conector_id = 'con_t18_ec' and evento_tipo = 'auto.simular') = n,
    'rotina de novo: a mesma simulação não se repete (uma por conteúdo)');
  -- pendências de dados aparecem na rotina (DADOS_INCOMPLETOS, DOCUMENTO_INVALIDO → DADOS_INCOMPLETOS, CNPJ alfanumérico)
  perform teste.v18(exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_nodoc' and tipo = 'DADOS_INCOMPLETOS' and status = 'ABERTA')
                    and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_dv' and tipo = 'DADOS_INCOMPLETOS' and codigo = 'DOCUMENTO_INVALIDO')
                    and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_alfa' and tipo = 'CNPJ_ALFANUMERICO' and status = 'ABERTA'),
    'rotina abre as pendências de dados (C-01, DV, B-13) sem parar os outros autos');
end $$;
-- o agente puxa a simulação e devolve o resultado: registra, não muda a cobrança nem cria vínculo
set role service_role;
do $$
declare e jsonb; r jsonb;
begin
  select x into e from public.dfp_srv_fila_pull('con_t18_ec', 100) x where x->'entidade'->>'id' = 't18_rev';
  if e->>'evento' <> 'auto.simular' or (e->>'dry_run')::boolean is not true then raise exception 'FALHOU: pull da simulação %', e; end if;
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.lancamento_simulado', 't18_rev', (e->>'evento_uuid')::uuid,
         '{"modo": "DIVERSOS", "numpre": 777001, "numcgm": 5001, "origem": "CGM", "valor_lancado": 1800.00, "simulado": true, "avisos": []}'));
  perform teste.v18(r->>'resultado' = 'APLICADO' and (select simulacao->>'situacao' = 'OK' and situacao = 'AGUARDANDO' from public.dfp_auto_cobranca where documento_id = 't18_rev')
                    and not exists (select 1 from public.dfp_integracao_vinculos where documento_id = 't18_rev')
                    and (select status from public.dfp_eventos_saida where evento_uuid = (e->>'evento_uuid')::uuid) = 'CONCLUIDO',
    'retorno da simulação: registrado na cobrança, sem vínculo e sem mudar a situação (E3)');
end $$;
reset role;
-- homologação (diagnóstico sem falhas + ata) e dry_run desligado → lançamento REAL da mesma entidade (17-x)
insert into public.dfp_integracao_diagnosticos (tenant_id, conector_id, ok, resultado) values ('niteroi-rj', 'con_t18_ec', true, '{"ok": true}');
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$
declare r jsonb;
begin
  perform teste.deve_falhar($q$select public.dfp_admin_salvar_conector(jsonb_build_object('id', 'con_t18_ec', 'config',
            (select config from public.dfp_conectores where id = 'con_t18_ec') || '{"origem_preferida": "INSCRICAO_SE_TITULAR"}'))$q$, 'parecer');
  r := public.dfp_admin_homologar_conector('con_t18_ec', jsonb_build_object('referencia', 'Ata de homologação 1/2026', 'data', (app.hoje('niteroi-rj') - 1)::text,
          'participantes', 'Fazenda, Procuradoria, TI'));
  r := public.dfp_admin_salvar_conector(jsonb_build_object('id', 'con_t18_ec', 'config', (select config - 'homologado_em' - 'homologacao' from public.dfp_conectores where id = 'con_t18_ec') || '{"dry_run": false}'));
  perform teste.v18(jsonb_array_length(r->'bloqueios_operacao') = 0, 'conector homologado, lei dos encargos e diagnóstico ok: lançamento real liberado');
end $$;
reset role;
do $$
declare r jsonb; e public.dfp_eventos_saida;
begin
  r := app.cobranca_rotina('niteroi-rj');
  select * into e from public.dfp_eventos_saida where conector_id = 'con_t18_ec' and entidade_id = 't18_rev' and evento_tipo = 'auto.definitivo';
  perform teste.v18(e.id is not null and e.chave_idempotencia = 'niteroi-rj:t18_rev:auto.definitivo:v1' and e.status = 'PENDENTE' and e.sequencia_entidade = 1
                    and (e.payload->'ecidade'->>'dry_run')::boolean is false
                    and (select situacao from public.dfp_auto_cobranca where documento_id = 't18_rev') = 'ENVIADO'
                    and (select payload_sha256 from public.dfp_auto_constituicao where documento_id = 't18_rev') = e.payload_sha256
                    and teste.sim18($s$select 1 from public.dfp_auditoria where acao = 'LANCAMENTO_SOLICITADO' and entidade_id = 't18_rev'$s$),
    '17-x: homologado e fora da simulação, a MESMA entidade simulada antes recebe o auto.definitivo v1 (a simulação não consumiu a chave); cobrança ENVIADO');
  perform teste.v18((app.cobranca_enviar(teste.doc18('t18_rev'), 'teste', false))->>'status' = 'JA_ENVIADO'
                    and (select count(*) from public.dfp_eventos_saida where entidade_id = 't18_rev' and evento_tipo = 'auto.definitivo') = 1,
    'reenviar o que está na fila não duplica');
  -- E15: envio ainda não entregue recebe a data de hoje (a do enfileiramento ficaria velha)
  update public.dfp_eventos_saida set payload = jsonb_set(payload, '{cobranca,data_lancamento}', '"2026-01-02"') where id = e.id;
  perform app.cobranca_rotina('niteroi-rj');
  perform teste.v18((select payload->'cobranca'->>'data_lancamento' from public.dfp_eventos_saida where id = e.id) = app.hoje('niteroi-rj')::text,
    'E15: data do lançamento atualizada enquanto o evento não foi entregue');
end $$;
-- janela de lançamento fechada: nada sai; lançamento automático desligado: só a chefia lança
select teste.auto18('t18_jan', 9827, teste.cnpj18('180000270001'), 60, 30);
do $$
begin
  update public.dfp_conectores set config = config || jsonb_build_object('janela_lancamento', jsonb_build_object('dias',
    jsonb_build_array(((extract(isodow from now() at time zone 'America/Sao_Paulo')::int % 7) + 1)), 'inicio', '00:00', 'fim', '23:59')) where id = 'con_t18_ec';
  perform app.cobranca_rotina('niteroi-rj');
  perform teste.v18(not teste.sim18($s$select 1 from public.dfp_eventos_saida where entidade_id = 't18_jan' and evento_tipo = 'auto.definitivo'$s$)
                    and exists (select 1 from public.dfp_auto_constituicao where documento_id = 't18_jan'),
    'fora da janela de lançamento: constitui, mas não envia');
  update public.dfp_conectores set config = (config - 'janela_lancamento') || '{"lancamento_automatico": false}' where id = 'con_t18_ec';
  perform app.cobranca_rotina('niteroi-rj');
  perform teste.v18(not teste.sim18($s$select 1 from public.dfp_eventos_saida where entidade_id = 't18_jan' and evento_tipo in ('auto.definitivo', 'auto.simular')$s$),
    'lançamento automático desligado: a rotina não lança (a chefia lança pelo botão)');
end $$;
-- reconciliação diária: depois da hora configurada, uma vez por dia
do $$
declare n integer;
begin
  update public.dfp_conectores set config = config || '{"reconciliacao_hora": "00:00"}' where id = 'con_t18_ec';
  perform app.cobranca_rotina('niteroi-rj');
  perform app.cobranca_rotina('niteroi-rj');
  select count(*) into n from public.dfp_eventos_saida where conector_id = 'con_t18_ec' and evento_tipo = 'ecidade.reconciliacao_solicitada';
  perform teste.v18(n = 1 and (select chave_idempotencia from public.dfp_eventos_saida where conector_id = 'con_t18_ec' and evento_tipo = 'ecidade.reconciliacao_solicitada')
                       = 'niteroi-rj::ecidade.reconciliacao:' || app.hoje('niteroi-rj') || ':1',
    'reconciliação diária enfileirada uma vez por dia, depois da hora configurada');
  update public.dfp_conectores set config = config || '{"reconciliacao_hora": "23:59"}' where id = 'con_t18_ec';
end $$;

-- ------------------------------------------------------------------ 7. lançamento manual (§3.4) e conectores da 2.13.1
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb;
begin
  perform teste.deve_falhar($q$select public.dfp_contencioso_lancar('t18_car')$q$, 'carência de protocolo');
  perform teste.deve_falhar($q$select public.dfp_contencioso_lancar('t18_rev')$q$, 'já enviado');
  r := public.dfp_contencioso_lancar('t18_jan');
  perform teste.v18(r->>'status' = 'ENVIADO' and (r->>'eventos')::int = 1 and r->>'situacao' = 'ENVIADO' and teste.sit18('t18_jan') = 'ENVIADO'
                    and app.auto_lancado('t18_jan', 'niteroi-rj')
                    and teste.sim18($s$select 1 from public.dfp_eventos_saida where entidade_id = 't18_jan' and evento_tipo = 'auto.definitivo' and chave_idempotencia like '%:v1'$s$),
    '§3.4: a chefia lança o auto constituído (auto.definitivo v1); a cobrança fica ENVIADO até o retorno (B-07)');
end $$;
reset role;
-- sem conector nenhum: recusa e nada muda (B3/E0)
update public.dfp_conectores set ativo = false where id = 'con_t18_ec';
select teste.auto18('t18_semcon', 9828, teste.cnpj18('180000280001'), 60, 30);
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ begin
  perform teste.deve_falhar($q$select public.dfp_contencioso_lancar('t18_semcon')$q$, 'conector');
  perform teste.v18(not teste.sim18($s$select 1 from public.dfp_auditoria where acao = 'MULTA_LANCADA' and entidade_id = 't18_semcon'$s$)
                    and not exists (select 1 from public.dfp_auto_constituicao where documento_id = 't18_semcon')
                    and teste.sit18('t18_semcon') = 'DEFINITIVO' and not app.auto_lancado('t18_semcon', 'niteroi-rj'),
    'B3: sem conector do tributário o lançamento é recusado — nada constituído, nada "lançado"');
end $$;
reset role;
-- conector do tributário da 2.13.1 (tipo TRIBUTARIO com multa.definitiva, criado pela tela): reconhecido; vai a ENVIADO
insert into public.dfp_conectores (id, tenant_id, tipo, nome, endpoint_url, eventos, ativo) values
  ('con_t18_trib', 'niteroi-rj', 'TRIBUTARIO', 'Sistema tributário (teste 18)', 'https://tributos.exemplo.test/multas', array['multa.definitiva'], true),
  ('con_t18_gen', 'niteroi-rj', 'WEBHOOK_GENERICO', 'Genérico (teste 18)', 'https://generico.exemplo.test/hook', array['multa.*', 'documento.*'], true);
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.dfp_contencioso_lancar('t18_semcon');
  perform teste.v18((r->>'eventos')::int = 1 and r->>'situacao' = 'ENVIADO' and teste.sit18('t18_semcon') = 'ENVIADO' and app.auto_lancado('t18_semcon', 'niteroi-rj')
                    and teste.sim18($s$select 1 from public.dfp_auditoria where acao = 'MULTA_LANCADA' and entidade_id = 't18_semcon' and detalhes->>'conectores' = '1'$s$),
    'conector TRIBUTARIO da 2.13.1: multa.definitiva v1, MULTA_LANCADA (critério da 0050 mantido) e cobrança ENVIADO');
  perform teste.deve_falhar($q$select public.dfp_contencioso_lancar('t18_semcon')$q$, 'já enviado');
end $$;
reset role;
do $$ begin
  perform teste.v18((select count(*) from public.dfp_eventos_saida where entidade_id = 't18_semcon' and evento_tipo = 'multa.definitiva' and conector_id = 'con_t18_trib'
                       and chave_idempotencia = 'niteroi-rj:t18_semcon:multa.definitiva:v1' and (payload->>'valor_definitivo')::numeric = 1800.00) = 1
                    and not teste.sim18($s$select 1 from public.dfp_eventos_saida where evento_tipo = 'multa.definitiva' and conector_id = 'con_t18_gen'$s$),
    'a multa vai só ao conector do tributário (com valor definitivo e versão); o genérico não recebe');
  perform teste.v18((select payload->>'documento_fiscal' = teste.cnpj18('180000280001') and payload->>'contribuinte' = 'Autuada Dezoito 9828 Ltda'
                       from public.dfp_eventos_saida where entidade_id = 't18_semcon' and evento_tipo = 'multa.definitiva'),
    'payload da 2.13 mantido para o tributário (CNPJ e razão social do autuado)');
  perform teste.v18(app.conector_tributario('TRIBUTARIO') and app.conector_tributario('CADASTRO_BIC_REGIN', array['multa.*'])
                    and not app.conector_tributario('CADASTRO_BIC_REGIN', array['documento.*']), 'as duas assinaturas de app.conector_tributario continuam');
end $$;
update public.dfp_conectores set ativo = false where id in ('con_t18_trib', 'con_t18_gen');
-- "Cadastro BIC / REGIN / e-Cidade" da 2.13.1 que assina multa.definitiva conta como tributário; o mesmo tipo só com documento.* não
-- (o caminho de lançamento com sucesso que o teste 16 pula quando a 2.14 está presente)
insert into public.dfp_conectores (id, tenant_id, tipo, nome, endpoint_url, eventos, ativo) values
  ('con_t18_bic', 'niteroi-rj', 'CADASTRO_BIC_REGIN', 'e-Cidade 2.13 (teste 18)', 'https://ecidade.exemplo.test/multas', array['multa.definitiva'], true),
  ('con_t18_bicdoc', 'niteroi-rj', 'CADASTRO_BIC_REGIN', 'Cadastro BIC (teste 18)', 'https://bic.exemplo.test/docs', array['documento.*'], true);
select teste.auto18('t18_bic', 9841, teste.cnpj18('180000410001'), 60, 30);
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb; s text;
begin
  r := public.dfp_contencioso_lancar('t18_bic');
  select x->>'situacao' into s from jsonb_array_elements(public.dfp_contencioso_painel()->'autos') x where x->>'documento_id' = 't18_bic';
  perform teste.v18((r->>'eventos')::int = 1 and s = 'ENVIADO' and app.auto_lancado('t18_bic', 'niteroi-rj'),
    'conector Cadastro BIC/REGIN/e-Cidade com multa.definitiva recebe o lançamento; o painel mostra ENVIADO (aguarda o retorno)');
  perform teste.deve_falhar($q$select public.dfp_contencioso_lancar('t18_bic')$q$, 'já enviado');
end $$;
reset role;
do $$ begin
  perform teste.v18((select string_agg(conector_id, ',' order by conector_id) from public.dfp_eventos_saida where entidade_id = 't18_bic' and evento_tipo = 'multa.definitiva') = 'con_t18_bic',
    'a multa vai só ao Cadastro BIC que assina multa.definitiva (o de documento.* não recebe)');
end $$;
update public.dfp_conectores set ativo = false where id in ('con_t18_bic', 'con_t18_bicdoc');
-- e-Cidade em modo MANUAL: lançar devolve a guia; o numpre informado vira vínculo e LANCADO
insert into public.dfp_conectores (id, tenant_id, tipo, nome, sistema, modo, ativo, config)
values ('con_t18_man', 'niteroi-rj', 'ECIDADE', 'e-Cidade manual (teste 18)', 'ECIDADE', 'MANUAL', true, '{"instit": 1, "usuario_integracao": {"id_usuario": 4321}}');
insert into public.dfp_ecidade_mapa_infracao (tenant_id, conector_id, chave_infracao, procdiver) values ('niteroi-rj', 'con_t18_man', '*', 9901);
select teste.auto18('t18_man', 9829, teste.cnpj18('180000290001'), 60, 30);
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb; g jsonb;
begin
  r := public.dfp_contencioso_lancar('t18_man');
  perform teste.v18(r->>'status' = 'MANUAL' and (select situacao from public.dfp_auto_cobranca where documento_id = 't18_man') = 'AGUARDANDO',
    'modo MANUAL: o lançamento devolve a orientação da guia; nada vai à fila');
  g := public.dfp_ecidade_guia_implantacao(null);
  perform teste.v18(exists (select 1 from jsonb_array_elements(g->'itens') i where i->>'documento_id' = 't18_man' and (i->>'procdiver')::int = 9901
                               and i->>'observacao' like '%[DFP:t18_man]' and (i->>'valor')::numeric = 1800.00),
    'guia de implantação: CPF/CNPJ, procedência, valor, vencimento e observação com o marcador (F10)');
  perform teste.deve_falhar($q$select public.dfp_cobranca_registrar('t18_man', '{"situacao": "LANCADO", "processo": "SEM NUMPRE"}')$q$, 'numpre');
  r := public.dfp_cobranca_registrar('t18_man', '{"situacao": "LANCADO", "numpre": 880001}');
  perform teste.v18((select situacao = 'LANCADO' and numpre = 880001 from public.dfp_auto_cobranca where documento_id = 't18_man')
                    and exists (select 1 from public.dfp_integracao_vinculos where documento_id = 't18_man' and sistema = 'ECIDADE' and chave_externa = '880001' and conector_id = 'con_t18_man'),
    'modo MANUAL: o numpre informado cria o vínculo e a cobrança fica LANCADO (G-05)');
end $$;
reset role;
update public.dfp_conectores set ativo = false where id = 'con_t18_man';
update public.dfp_conectores set ativo = true where id = 'con_t18_ec';

-- ------------------------------------------------------------------ 8. retornos do e-Cidade (§2.9/§2.10/§3.5)
-- partes de PII do auto (retenção L-09)
set session_replication_role = replica;
insert into public.dfp_entregas (id, tenant_id, documento_id, meio, evento, registrado_por, hash_sha256)
values ('18181818-0000-4000-8000-000000000001', 'niteroi-rj', 't18_rev', 'PRESENCIAL', 'RECEBEDOR_IDENTIFICADO', 'u_fa', repeat('e', 64));
insert into public.dfp_entrega_pii (entrega_id, tenant_id, anonimizar_apos) values ('18181818-0000-4000-8000-000000000001', 'niteroi-rj', current_date + 10);
set session_replication_role = origin;
set role service_role;
do $$
declare e jsonb; r jsonb; v_u uuid;
begin
  select x into e from public.dfp_srv_fila_pull('con_t18_ec', 100) x where x->'entidade'->>'id' = 't18_rev';
  if e->>'evento' <> 'auto.definitivo' or (e->>'dry_run')::boolean then raise exception 'FALHOU: pull do lançamento real %', e; end if;
  perform public.dfp_srv_fila_ack('con_t18_ec', jsonb_build_array(jsonb_build_object('evento_uuid', e->>'evento_uuid', 'status', 'ENTREGUE')));
  v_u := gen_random_uuid();
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.debito_lancado', 't18_rev', (e->>'evento_uuid')::uuid,
         ('{"modo": "DIVERSOS", "numpre": 900001, "numpar": [1], "numtot": 1, "coddiver": 4001, "numcgm": 5001, "origem": "CGM", "receita": 9901, "tipo_debito": 9901, "historico": 9901, "valor_lancado": 1800.00, "vencimento": "' || (app.hoje('niteroi-rj') - 30) || '", "data_lancamento": "' || app.hoje('niteroi-rj') || '", "ja_existia": false, "cgm_criado": false, "avisos": []}')::jsonb, 1, v_u));
  perform teste.v18(r->>'resultado' = 'APLICADO'
                    and (select situacao = 'LANCADO' and numpre = 900001 and valor_lancado = 1800.00 and versao_constituicao = 1 and origem_atualizacao = 'INTEGRACAO'
                          from public.dfp_auto_cobranca where documento_id = 't18_rev')
                    and exists (select 1 from public.dfp_integracao_vinculos where documento_id = 't18_rev' and sistema = 'ECIDADE' and versao = 1 and chave_externa = '900001'
                                  and ativo and (dados->>'coddiver')::int = 4001)
                    and (select status from public.dfp_eventos_saida where evento_uuid = (e->>'evento_uuid')::uuid) = 'CONCLUIDO'
                    and (select numcgm = 5001 and situacao = 'VINCULADO' from public.dfp_ecidade_contribuinte where documento = teste.cnpj18('180000050001'))
                    and teste.sim18($s$select 1 from public.dfp_auditoria where acao = 'INTEGRACAO_RETORNO' and entidade_tipo = 'documento' and entidade_id = 't18_rev'$s$)
                    and teste.sim18($s$select 1 from public.dfp_auditoria where acao = 'COBRANCA_TRANSICAO' and entidade_id = 't18_rev' and detalhes->>'para' = 'LANCADO'$s$),
    'débito lançado: vínculo ECIDADE (numpre, coddiver), cobrança LANCADO com origem INTEGRACAO, evento CONCLUIDO, CGM no cache; auditorias pelo id do documento (B16)');
  perform teste.v18((select retencao_suspensa from public.dfp_entrega_pii where entrega_id = '18181818-0000-4000-8000-000000000001'),
    'L-09: com a cobrança em curso a retenção dos dados pessoais fica suspensa');
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.debito_lancado', 't18_rev', (e->>'evento_uuid')::uuid, '{"numpre": 900001}', 1, v_u));
  perform teste.v18(r->>'resultado' = 'IGNORADO_DUPLICADO', 'retorno repetido (mesmo evento_uuid) é ignorado');
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.debito_lancado', 't18_rev', (e->>'evento_uuid')::uuid, '{"numpre": 900002, "valor_lancado": 1800.00}', 2));
  perform teste.v18(r->>'resultado' = 'PENDENCIA' and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_rev' and tipo = 'DUPLICIDADE_SUSPEITA' and status = 'ABERTA')
                    and (select numpre from public.dfp_auto_cobranca where documento_id = 't18_rev') = 900001,
    'segundo numpre para a mesma versão: pendência DUPLICIDADE_SUSPEITA, nada trocado');
end $$;
-- situação: B-09, B-11, antigo, pulo de leitura, regressão, E9, E4, E5, parcelamento rompido (E8), suspensão, protesto, pago (L-09)
do $$
declare r jsonb; s text;
begin
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.situacao_atualizada', 't18_rev', null, '{"numpre": 900001, "situacao": "DIVIDA_ATIVA", "divida": {"exercicio": 2026}}', 2));
  perform teste.v18(r->>'resultado' = 'REJEITADO' and r->>'erro' like '%B-09%' and (select situacao from public.dfp_auto_cobranca where documento_id = 't18_rev') = 'LANCADO'
                    and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_rev' and tipo = 'RETORNO_REJEITADO' and status = 'ABERTA'),
    'B-09: dívida ativa sem número e data da inscrição é recusada (retorno guardado para reaplicar)');
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.situacao_atualizada', 't18_rev', null,
         '{"numpre": 900001, "situacao": "DIVIDA_ATIVA", "divida": {"coddiv": 7001, "exercicio": 2026, "dtinsc": "2026-11-20", "livro": 3, "folha": 12, "numpre": 910001, "proced": 9901}, "cda": {"numero": 55001, "data_emissao": "2026-11-21"}, "valor_atualizado": {"data": "2026-11-30", "total": 1950.55}, "avisos": [], "pendencias": [], "bloqueado": false}', 3));
  perform teste.v18(r->>'resultado' = 'APLICADO'
                    and (select situacao = 'DIVIDA_ATIVA' and (divida->>'coddiv')::int = 7001 and numero_cda = '55001' and data_cda = date '2026-11-21'
                                and valor_atualizado = 1950.55 and versao_externa = 3 from public.dfp_auto_cobranca where documento_id = 't18_rev')
                    and (select situacao_externa = 'DIVIDA_ATIVA' and versao_externa = 3 from public.dfp_integracao_vinculos where documento_id = 't18_rev'),
    'dívida ativa com inscrição e CDA: cobrança e vínculo atualizados (versão externa 3)');
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.situacao_atualizada', 't18_rev', null, '{"numpre": 900001, "situacao": "LANCADO"}', 2));
  perform teste.v18(r->>'resultado' = 'IGNORADO_ANTIGO', 'retorno com versão externa antiga é descartado (IGNORADO_ANTIGO)');
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.situacao_atualizada', 't18_rev', null,
         '{"numpre": 900001, "situacao": "EXECUCAO_FISCAL", "divida": {"coddiv": 7001, "dtinsc": "2026-11-20"}, "cda": {"numero": 55001}, "execucao": {"inicial": 801}}', 4));
  perform teste.v18(r->>'resultado' = 'REJEITADO' and r->>'erro' like '%B-11%', 'B-11: execução fiscal sem o processo judicial é recusada');
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.situacao_atualizada', 't18_rev', null,
         '{"numpre": 900001, "situacao": "EXECUCAO_FISCAL", "divida": {"coddiv": 7001, "dtinsc": "2026-11-20"}, "cda": {"numero": 55001}, "execucao": {"inicial": 801, "processo_foro": "0801234-55.2026.8.19.0002"}, "avisos": [{"codigo": "CALCULO_INDISPONIVEL_9"}], "pendencias": [{"codigo": "TITULAR_ALTERADO", "numcgm_autuado": 5001, "numcgm_atual": 6001}, {"codigo": "PROCEDENCIA_DIVIDA_INCOMPATIVEL", "proced": 18, "v03_tributaria": 1}]}', 5));
  perform teste.v18(r->>'resultado' = 'APLICADO'
                    and (select situacao = 'EXECUCAO_FISCAL' and execucao->>'processo_foro' = '0801234-55.2026.8.19.0002' and processo = '0801234-55.2026.8.19.0002'
                                and valor_atualizado is null from public.dfp_auto_cobranca where documento_id = 't18_rev')
                    and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_rev' and tipo = 'CALCULO_INDISPONIVEL' and status = 'ABERTA')
                    and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_rev' and tipo = 'TITULAR_ALTERADO' and status = 'ABERTA')
                    and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_rev' and tipo = 'PROCEDENCIA_DIVIDA_INCOMPATIVEL' and mensagem like 'Ofício à Procuradoria%'),
    'execução fiscal com processo: E9 cálculo indisponível zera o valor atualizado com pendência; E4 TITULAR_ALTERADO; E5 procedência tributária → ofício');
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.situacao_atualizada', 't18_rev', null, '{"numpre": 900001, "situacao": "DIVIDA_ATIVA", "divida": {"coddiv": 7001, "dtinsc": "2026-11-20"}}', 6));
  perform teste.v18(r->>'resultado' = 'REJEITADO' and r->>'erro' like '%transição%', 'regressão (execução → dívida ativa) é recusada');
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.situacao_atualizada', 't18_rev', null,
         '{"numpre": 900001, "situacao": "PARCELADO", "parcelamento": {"termo": 301, "situacao": "ATIVO", "parcelas": 10, "parcelas_pagas": 0}, "valor_atualizado": {"data": "2026-11-30", "total": 1999.99}}', 7));
  perform teste.v18(r->>'resultado' = 'APLICADO' and (select situacao = 'PARCELADO' and situacao_anterior = 'EXECUCAO_FISCAL' and valor_atualizado = 1999.99
                                                     from public.dfp_auto_cobranca where documento_id = 't18_rev')
                    and not exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_rev' and tipo = 'CALCULO_INDISPONIVEL' and status = 'ABERTA'),
    'E8: parcelamento da execução (situação anterior guardada); cálculo válido fecha a pendência do E9');
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.situacao_atualizada', 't18_rev', null,
         '{"numpre": 900001, "situacao": "EXECUCAO_FISCAL", "divida": {"coddiv": 7001, "dtinsc": "2026-11-20"}, "cda": {"numero": 55001}, "execucao": {"inicial": 801, "processo_foro": "0801234-55.2026.8.19.0002"}, "avisos": [{"codigo": "PARCELAMENTO_ROMPIDO", "termo": 301}]}', 8));
  perform teste.v18(r->>'resultado' = 'APLICADO' and (select situacao from public.dfp_auto_cobranca where documento_id = 't18_rev') = 'EXECUCAO_FISCAL',
    'E8: parcelamento anulado (rompido) volta à execução fiscal');
end $$;
reset role;
-- protesto e suspensão registrados pela Procuradoria (atos manuais permitidos com o e-Cidade integrado); o e-Cidade não os desfaz
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ begin
  perform teste.deve_falhar($q$select public.dfp_cobranca_registrar('t18_rev', '{"situacao": "PAGO", "data_referencia": "2026-11-30"}')$q$, 'vem do e-Cidade');
  perform public.dfp_cobranca_registrar('t18_rev', '{"situacao": "SUSPENSO_JUDICIAL", "processo": "0800999-00.2026.8.19.0002"}');
end $$;
reset role;
set role service_role;
do $$
declare r jsonb;
begin
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.situacao_atualizada', 't18_rev', null,
         '{"numpre": 900001, "situacao": "EXECUCAO_FISCAL", "divida": {"coddiv": 7001, "dtinsc": "2026-11-20"}, "cda": {"numero": 55001}, "execucao": {"inicial": 801, "processo_foro": "0801234-55.2026.8.19.0002"}}', 9));
  perform teste.v18(r->>'resultado' = 'APLICADO' and (select situacao = 'SUSPENSO_JUDICIAL' and suspensao_origem = 'MANUAL' and situacao_anterior = 'EXECUCAO_FISCAL'
                                                     from public.dfp_auto_cobranca where documento_id = 't18_rev'),
    'suspensão judicial registrada pela Procuradoria não é desfeita pela leitura do e-Cidade (que não a conhece)');
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.situacao_atualizada', 't18_rev', null,
         '{"numpre": 900001, "situacao": "PAGO", "motivo_extincao": "PAGAMENTO", "pagamento": {"data": "2026-11-30", "valor_total": 2010.10}}', 10));
  perform teste.v18(r->>'resultado' = 'APLICADO' and (select situacao = 'PAGO' and (pagamento->>'valor_total')::numeric = 2010.10 from public.dfp_auto_cobranca where documento_id = 't18_rev')
                    and (select not retencao_suspensa and anonimizar_apos >= (app.hoje('niteroi-rj') + interval '5 years')::date
                           from public.dfp_entrega_pii where entrega_id = '18181818-0000-4000-8000-000000000001'),
    'pagamento: PAGO (terminal) e a retenção dos dados volta a correr por 5 anos (L-09)');
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.situacao_atualizada', 't18_rev', null, '{"numpre": 900001, "situacao": "LANCADO"}', 11));
  perform teste.v18(r->>'resultado' = 'REJEITADO' and (select situacao from public.dfp_auto_cobranca where documento_id = 't18_rev') = 'PAGO',
    'PAGO é terminal: estorno/reabertura não entra pela leitura (fase 2)');
end $$;
reset role;
-- rejeição do lançamento (CGM ambíguo) → cobrança volta a AGUARDANDO; o admin informa o CGM e o lançamento é remontado (E17)
set role service_role;
do $$
declare e jsonb; r jsonb;
begin
  -- o evento já foi entregue ao agente na leitura anterior da fila (RESERVADO)
  select jsonb_build_object('evento_uuid', x.evento_uuid, 'status', x.status) into e from public.dfp_eventos_saida x
   where x.entidade_id = 't18_jan' and x.evento_tipo = 'auto.definitivo';
  if e->>'status' <> 'RESERVADO' then raise exception 'FALHOU: o lançamento deveria estar com o agente: %', e; end if;
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.lancamento_rejeitado', 't18_jan', (e->>'evento_uuid')::uuid,
         '{"codigo": "CGM_AMBIGUO", "mensagem": "2 CGM para o documento", "definitivo": true}'));
  perform teste.v18((select status from public.dfp_eventos_saida where evento_uuid = (e->>'evento_uuid')::uuid) = 'REJEITADO'
                    and (select situacao = 'AGUARDANDO' and ultimo_erro like 'CGM_AMBIGUO%' from public.dfp_auto_cobranca where documento_id = 't18_jan')
                    and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_jan' and tipo = 'CGM_AMBIGUO' and status = 'ABERTA'),
    'lançamento recusado (CGM ambíguo): evento REJEITADO, pendência pelo código e a cobrança volta a AGUARDANDO');
  perform set_config('teste.jan_uuid', e->>'evento_uuid', false);
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare p bigint := (select id from public.dfp_integracao_pendencias where documento_id = 't18_jan' and tipo = 'CGM_AMBIGUO' and status = 'ABERTA'); r jsonb;
begin
  r := public.dfp_admin_resolver_pendencia(p, 'INFORMAR_NUMCGM', '{"numcgm": 5099}');
  perform teste.v18(r->>'status' = 'ABERTA' and (select numcgm = 5099 and origem = 'CHEFIA' from public.dfp_ecidade_contribuinte where documento = teste.cnpj18('180000270001')),
    'chefia informa o CGM: fica gravado; o reenvio (remontagem) é do administrador');
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$
declare p bigint := (select id from public.dfp_integracao_pendencias where documento_id = 't18_jan' and tipo = 'CGM_AMBIGUO' and status = 'ABERTA'); r jsonb;
        e public.dfp_eventos_saida;
begin
  r := public.dfp_admin_resolver_pendencia(p, 'INFORMAR_NUMCGM', '{"numcgm": 5099}');
  e := teste.evt18('t18_jan', 'auto.definitivo');
  perform teste.v18(r->>'status' = 'RESOLVIDA' and e.status = 'PENDENTE' and e.evento_uuid <> current_setting('teste.jan_uuid')::uuid
                    and e.chave_idempotencia = 'niteroi-rj:t18_jan:auto.definitivo:v1' and (e.payload->'sujeito_passivo'->>'ecidade_numcgm_conhecido')::int = 5099
                    and (select situacao from public.dfp_auto_cobranca where documento_id = 't18_jan') = 'ENVIADO'
                    and e.regerado_em is not null and teste.sim18($s$select 1 from public.dfp_auditoria where acao = 'PAYLOAD_REGERADO' and entidade_id = 't18_jan'$s$),
    'E17: Regerar remonta o payload com o CGM informado — novo evento_uuid, mesma chave, auditado; a cobrança volta a ENVIADO');
end $$;
reset role;
-- contribuinte verificado (AMBÍGUO → pendência; ENCONTRADO → cache), diagnóstico × de-para (E5), vínculo manual (F10)
set role service_role;
do $$
declare r jsonb; v_id bigint;
begin
  v_id := app.integracao_enfileirar_conector('con_t18_ec', 'contribuinte.verificar', 't18_mapa', 'niteroi-rj:t18_mapa:contribuinte.verificar:v1',
            app.payload_contribuinte_verificar(teste.doc18('t18_mapa')));
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.contribuinte_verificado', 't18_mapa', (select evento_uuid from public.dfp_eventos_saida where id = v_id),
         '{"situacao": "AMBIGUO", "candidatos": [{"numcgm": 11, "nome": "A"}, {"numcgm": 12, "nome": "B"}], "inscricoes_ativas": []}'));
  perform teste.v18(r->>'resultado' = 'APLICADO' and (select situacao from public.dfp_ecidade_contribuinte where documento = teste.cnpj18('180000260001')) = 'AMBIGUO'
                    and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_mapa' and tipo = 'CGM_AMBIGUO' and status = 'ABERTA')
                    and not (app.payload_contribuinte_verificar(teste.doc18('t18_mapa'))->'sujeito_passivo' ?| array['domicilio', 'telefone', 'email']),
    'verificação do contribuinte: AMBIGUO vai ao cache com pendência; o pedido só leva a identificação (sem contatos)');
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.diagnostico', null, null,
         '{"ok": true, "versao_pacote": "1.0.0", "falhas": [], "avisos": [{"codigo": "PROCEDENCIA_DIVIDA_MANUAL"}], "procdivers_autorizadas": [{"procdiver": 9901, "ok": true}], "procdivers": [{"dv09_procdiver": 9901, "dv09_receit": 9901, "dv09_tipo": 9901, "dv09_hist": 9901, "dv09_proced": 9901, "k03_tipo": 7, "v03_tributaria": 1, "dv09_cobranca": false}, {"dv09_procdiver": 31, "dv09_receit": 1205, "k03_tipo": 7, "v03_tributaria": 2}]}'));
  perform teste.v18(r->>'resultado' = 'APLICADO' and exists (select 1 from public.dfp_integracao_pendencias where conector_id = 'con_t18_ec' and tipo = 'MAPA_INCOMPATIVEL'
                         and status = 'ABERTA' and mensagem like '%tributária%')
                    and exists (select 1 from public.dfp_integracao_pendencias where conector_id = 'con_t18_ec' and tipo = 'PROCEDENCIA_DIVIDA_MANUAL' and status = 'ABERTA'),
    'E5: diagnóstico mostra a procdiver do de-para com procedência tributária → MAPA_INCOMPATIVEL; sem vínculo receita × procedência → aviso');
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.diagnostico', null, null,
         '{"ok": true, "falhas": [], "procdivers_autorizadas": [{"procdiver": 9901, "ok": true}], "procdivers": [{"dv09_procdiver": 9901, "dv09_receit": 9901, "dv09_tipo": 9901, "dv09_hist": 9901, "dv09_proced": 9901, "k03_tipo": 7, "v03_tributaria": 2, "dv09_cobranca": false}]}'));
  perform teste.v18(not exists (select 1 from public.dfp_integracao_pendencias where conector_id = 'con_t18_ec' and tipo = 'MAPA_INCOMPATIVEL' and status = 'ABERTA'),
    'de-para conferido sem problemas fecha a pendência');
end $$;
reset role;
select teste.auto18('t18_vman', 9830, teste.cnpj18('180000300001'), 60, 30);
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb;
begin
  perform teste.deve_falhar($q$select public.dfp_cobranca_registrar('t18_vman', '{"situacao": "LANCADO", "numpre": 930001}')$q$, 'vem do e-Cidade');
  perform public.dfp_contencioso_lancar('t18_vman');   -- constitui e envia
  perform teste.v18(app.auto_lancado('t18_vman', 'niteroi-rj'), 'auto enviado conta como lançado (renovação da ciência e relatório)');
end $$;
reset role;
-- vínculo manual com o agente: a Fazenda lançou à mão; o numpre informado é conferido pelo agente
select teste.auto18('t18_vm2', 9831, teste.cnpj18('180000310001'), 60, 30);
select app.constituir_definitivo_det(teste.doc18('t18_vm2'), 'teste', true) is not null;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.dfp_cobranca_registrar('t18_vm2', '{"situacao": "LANCADO", "numpre": 930002}');
  perform teste.v18(r->>'status' = 'VINCULO_SOLICITADO' and teste.sim18($s$select 1 from public.dfp_eventos_saida where entidade_id = 't18_vm2'
                       and evento_tipo = 'ecidade.vinculo_manual_solicitado' and (payload->>'numpre')::int = 930002$s$),
    'PULL: o numpre lançado à mão vira pedido de vínculo ao agente (não muda a cobrança sozinho)');
end $$;
reset role;
set role service_role;
do $$
declare e jsonb; r jsonb;
begin
  select x into e from public.dfp_srv_fila_pull('con_t18_ec', 100) x where x->'entidade'->>'id' = 't18_vm2';
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.situacao_atualizada', 't18_vm2', (e->>'evento_uuid')::uuid,
         '{"numpre": 930002, "situacao": "LANCADO", "bloqueado": false}', 1));
  perform teste.v18(r->>'resultado' = 'APLICADO' and (select situacao = 'LANCADO' and numpre = 930002 from public.dfp_auto_cobranca where documento_id = 't18_vm2')
                    and exists (select 1 from public.dfp_integracao_vinculos where documento_id = 't18_vm2' and chave_externa = '930002' and dados->>'modo' = 'MANUAL'),
    'retorno do vínculo manual cria o vínculo e a cobrança LANCADO');
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.situacao_atualizada', 't18_vm2', null, '{"numpre": 999999, "situacao": "PAGO"}', 9));
  perform teste.v18(r->>'resultado' = 'REJEITADO' and r->>'erro' like '%sem vínculo%', 'situação de numpre sem vínculo no DFP é recusada');
end $$;
reset role;
-- DEFEITO-J-2 (ponta a ponta): o lançamento automático foi recusado porque o pacote achou o débito lançado à mão (diverso com o marcador
-- e sem vínculo: DUPLICIDADE_SUSPEITA, com o numpre achado no detalhe). A chefia informa o numpre, o agente confere o marcador e
-- confirma o vínculo → a recusa fica superada: pendência resolvida e o auto.definitivo recusado sai dos problemas (DESCARTADO).
-- Vínculo de OUTRO numpre (não o que o pacote achou) não supera nada.
select teste.auto18('t18_j2', 9861, teste.cnpj18('180000610001'), 60, 30);
select teste.auto18('t18_j2b', 9862, teste.cnpj18('180000620001'), 60, 30);
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ begin
  perform public.dfp_contencioso_lancar('t18_j2');
  perform public.dfp_contencioso_lancar('t18_j2b');
end $$;
reset role;
set role service_role;
do $$
declare e jsonb; r jsonb; n integer := 0;
begin
  for e in select x from public.dfp_srv_fila_pull('con_t18_ec', 100) x where x->'entidade'->>'id' in ('t18_j2', 't18_j2b') loop
    if e->>'evento' <> 'auto.definitivo' then raise exception 'FALHOU: J-2 — esperava o lançamento, veio %', e->>'evento'; end if;
    perform public.dfp_srv_fila_ack('con_t18_ec', jsonb_build_array(jsonb_build_object('evento_uuid', e->>'evento_uuid', 'tentativa', (e->>'tentativa')::int, 'status', 'ENTREGUE')));
    r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.lancamento_rejeitado', e->'entidade'->>'id', (e->>'evento_uuid')::uuid,
           jsonb_build_object('codigo', 'DUPLICIDADE_SUSPEITA', 'mensagem', 'já existe diverso com o marcador deste documento e sem vínculo (lançamento manual?)',
             'definitivo', true, 'detalhe', jsonb_build_object('coddiver', 41, 'numpre', case e->'entidade'->>'id' when 't18_j2' then 930101 else 930201 end))));
    n := n + 1;
  end loop;
  perform teste.v18(n = 2 and (select count(*) from public.dfp_eventos_saida where entidade_id in ('t18_j2', 't18_j2b') and evento_tipo = 'auto.definitivo' and status = 'REJEITADO') = 2
    and (select count(*) from public.dfp_integracao_pendencias where documento_id in ('t18_j2', 't18_j2b') and tipo = 'DUPLICIDADE_SUSPEITA' and status = 'ABERTA') = 2,
    'J-2: o pacote achou o débito lançado à mão (marcador): lançamento recusado com DUPLICIDADE_SUSPEITA, nada duplicado');
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ begin
  perform teste.v18((public.dfp_cobranca_registrar('t18_j2', '{"situacao": "LANCADO", "numpre": 930101}')->>'status') = 'VINCULO_SOLICITADO'
                    and (public.dfp_cobranca_registrar('t18_j2b', '{"situacao": "LANCADO", "numpre": 930202}')->>'status') = 'VINCULO_SOLICITADO',
    'J-2: a chefia informa o numpre do lançamento à mão → pedido de vínculo ao agente');
end $$;
reset role;
set role service_role;
do $$
declare e jsonb; r jsonb; n integer := 0;
begin
  for e in select x from public.dfp_srv_fila_pull('con_t18_ec', 100) x
            where x->'entidade'->>'id' in ('t18_j2', 't18_j2b') and x->>'evento' = 'ecidade.vinculo_manual_solicitado' loop
    r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.situacao_atualizada', e->'entidade'->>'id', (e->>'evento_uuid')::uuid,
           jsonb_build_object('numpre', (e->'dados'->>'numpre')::int, 'situacao', 'LANCADO', 'bloqueado', false), 1));
    if r->>'resultado' <> 'APLICADO' then raise exception 'FALHOU: J-2 — vínculo manual não aplicado %', r; end if;
    n := n + 1;
  end loop;
  if n <> 2 then raise exception 'FALHOU: J-2 — pedidos de vínculo (%)', n; end if;
end $$;
reset role;
do $$ begin
  perform teste.v18((select situacao = 'LANCADO' and numpre = 930101 from public.dfp_auto_cobranca where documento_id = 't18_j2')
    and (select status = 'DESCARTADO' and ultimo_erro like 'superado: débito lançado à mão e vinculado (numpre 930101)%' and resposta->>'superado_por' = 'VINCULO_MANUAL'
           from public.dfp_eventos_saida where entidade_id = 't18_j2' and evento_tipo = 'auto.definitivo')
    and not exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_j2' and status = 'ABERTA')
    and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_j2' and tipo = 'DUPLICIDADE_SUSPEITA' and status = 'RESOLVIDA'
                  and (resolucao->>'automatica')::boolean and resolucao->>'numpre' = '930101')
    and exists (select 1 from public.dfp_auditoria where acao = 'INTEGRACAO_RECUSA_SUPERADA' and entidade_id = 't18_j2'),
    'DEFEITO-J-2: vínculo do débito lançado à mão confirmado pelo agente → DUPLICIDADE_SUSPEITA resolvida e o auto.definitivo recusado marcado como superado (DESCARTADO, fora dos problemas)');
  perform teste.v18((select status from public.dfp_eventos_saida where entidade_id = 't18_j2b' and evento_tipo = 'auto.definitivo') = 'REJEITADO'
    and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_j2b' and tipo = 'DUPLICIDADE_SUSPEITA' and status = 'ABERTA'),
    'J-2: vínculo de OUTRO numpre (o pacote achou 930201, a chefia vinculou 930202) não supera a recusa: a pendência continua');
end $$;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$ declare r jsonb := public.dfp_admin_integracao_painel(); begin
  perform teste.v18(not exists (select 1 from jsonb_array_elements(r->'problemas') x where x->>'documento_id' = 't18_j2')
                    and exists (select 1 from jsonb_array_elements(r->'problemas') x where x->>'documento_id' = 't18_j2b' and x->>'status' = 'REJEITADO'),
    'J-2: o painel de problemas não mostra mais a recusa superada (o outro caso continua)');
end $$;
reset role;
-- pedido do app: o nome do município do domicílio declarado (outro município vai sem IBGE) vai para dfp_auto_sujeito — só exibição e
-- conferência pela chefia; o payload do e-Cidade (lista fechada) não o leva
select teste.auto18('t18_mun', 9863, teste.cnpj18('180000630001'), 60, 30,
  '{"sujeito": {"domicilio": {"logradouro": "Rua Declarada", "numero": "9", "bairro": "Alcântara", "municipio_ibge": "", "municipio_nome": " São  Gonçalo ", "uf": "RJ", "cep": "24450-000", "origem": "DECLARADO_AUTUADO"}}}');
do $$ begin
  perform app.auto_sujeito_garantir(teste.doc18('t18_mun'));
  perform teste.v18((select domicilio->>'municipio_nome' = 'São Gonçalo' and domicilio->>'origem' = 'DECLARADO_AUTUADO' and domicilio->>'municipio_ibge' = ''
                       from public.dfp_auto_sujeito where documento_id = 't18_mun'),
    'pedido do app: app.auto_sujeito_garantir copia municipio_nome do domicílio declarado para dfp_auto_sujeito');
end $$;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ begin
  perform teste.v18(public.dfp_auto_situacao('t18_mun')->'sujeito'->'domicilio'->>'municipio_nome' = 'São Gonçalo', 'a chefia vê o município declarado no detalhe do auto');
  perform public.dfp_auto_sujeito_confirmar('t18_mun', '{"domicilio": {"logradouro": "Rua Declarada", "numero": "9", "bairro": "Alcântara", "municipio_ibge": "3304904", "municipio_nome": "São Gonçalo", "uf": "RJ", "cep": "24450000", "origem": "DECLARADO_AUTUADO"}}');
  perform public.dfp_auto_sujeito_confirmar('t18_mun', '{"domicilio": {"logradouro": "Rua Declarada", "numero": "9-A", "bairro": "Alcântara", "municipio_ibge": "3304904", "uf": "RJ", "cep": "24450000", "origem": "DECLARADO_AUTUADO"}}');
end $$;
reset role;
do $$ declare p jsonb; begin
  perform app.constituir_definitivo_det(teste.doc18('t18_mun'), 'teste', true);
  p := app.payload_auto_definitivo(teste.doc18('t18_mun'), 1::smallint);
  perform teste.v18((select domicilio->>'municipio_nome' = 'São Gonçalo' and domicilio->>'numero' = '9-A' from public.dfp_auto_sujeito where documento_id = 't18_mun')
                    and p->'sujeito_passivo'->'domicilio'->>'municipio_ibge' = '3304904' and not (p->'sujeito_passivo'->'domicilio' ? 'municipio_nome'),
    'confirmação da chefia guarda o nome (e o mantém se o IBGE não mudar); o payload do e-Cidade não leva municipio_nome (lista fechada)');
end $$;

-- ------------------------------------------------------------------ 9. cancelamento, decisão depois do lançamento, revisão (§3.6, E12)
select teste.auto18('t18_c1', 9832, teste.cnpj18('180000320001'), 60, 30);
select teste.auto18('t18_c2', 9833, teste.cnpj18('180000330001'), 60, 30);
select teste.auto18('t18_c3', 9834, teste.cnpj18('180000340001'), 60, 30);
select teste.auto18('t18_c4', 9835, teste.cnpj18('180000350001'), 60, 30);
-- (a) constituído e não enviado + auto cancelado no DFP: descarta, anula a constituição, EXTINTO (anulação administrativa)
do $$ begin
  perform app.constituir_definitivo_det(teste.doc18('t18_c1'), 'teste', true);
end $$;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select public.dfp_cancelar_documento('t18_c1', 'Auto lavrado contra o estabelecimento errado (vício)') is not null;
reset role;
do $$ begin
  perform teste.v18((select anulada_em is not null from public.dfp_auto_constituicao where documento_id = 't18_c1')
                    and (select situacao = 'EXTINTO' and extinto_motivo = 'ANULACAO_ADMINISTRATIVA' from public.dfp_auto_cobranca where documento_id = 't18_c1'),
    '§3.6: auto cancelado antes do envio — constituição anulada e cobrança EXTINTO sem passar pelo e-Cidade');
end $$;
-- (b) lançamento entregue ao agente + recurso procedente (conhecido de ofício): espera o retorno, cancela com o numpre (sequência 2)
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select (public.dfp_contencioso_lancar('t18_c2'))->>'status' = 'ENVIADO';
reset role;
set role service_role;
select count(*) >= 1 from public.dfp_srv_fila_pull('con_t18_ec', 100) x where x->'entidade'->>'id' = 't18_c2';
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare v uuid; r jsonb;
begin
  v := (public.dfp_contencioso_registrar('t18_c2', 'R-18/c2', app.hoje('niteroi-rj'))->>'id')::uuid;   -- intempestiva (depois da constituição)
  perform teste.v18((select tempestiva is false from public.dfp_contencioso where id = v)
                    and (select situacao from public.dfp_auto_cobranca where documento_id = 't18_c2') = 'ENVIADO',
    'defesa depois do lançamento é intempestiva por construção: não reabre a cobrança');
  r := public.dfp_contencioso_decidir(v, 'PROCEDENTE', 'Conhecida de ofício: auto nulo por erro de enquadramento.', null, 'NIT-0000009');
  perform teste.v18(r->'cobranca'->>'acao' = 'AGUARDA_RETORNO' and (select cancelamento->>'estado' from public.dfp_auto_cobranca where documento_id = 't18_c2') = 'AGUARDANDO_RETORNO',
    'recurso procedente com o lançamento no agente: o cancelamento espera o retorno do lançamento');
end $$;
reset role;
set role service_role;
do $$
declare e public.dfp_eventos_saida; r jsonb; c public.dfp_eventos_saida;
begin
  select * into e from public.dfp_eventos_saida where entidade_id = 't18_c2' and evento_tipo = 'auto.definitivo';
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.debito_lancado', 't18_c2', e.evento_uuid,
         '{"numpre": 900032, "coddiver": 4032, "numcgm": 5032, "origem": "CGM", "valor_lancado": 1800.00, "avisos": []}', 1));
  select * into c from public.dfp_eventos_saida where entidade_id = 't18_c2' and evento_tipo = 'auto.cancelamento_solicitado';
  perform teste.v18(r->>'resultado' = 'APLICADO' and c.id is not null and c.sequencia_entidade = 2 and (c.payload->'vinculo'->>'numpre')::int = 900032
                    and (c.payload->'ecidade'->>'cancdebitostipo')::int = 1 and c.payload->>'motivo' = 'RECURSO_PROCEDENTE'
                    and length(c.payload->>'descricao_curta') <= 50 and c.payload->>'descricao_curta' !~ '[^ -~À-ÿ]'
                    and (select situacao = 'LANCADO' and cancelamento->>'estado' = 'SOLICITADO' from public.dfp_auto_cobranca where documento_id = 't18_c2'),
    'E12: lançado o débito, o cancelamento sai com o numpre, tipo 1 (nunca renúncia), texto curto ≤ 50 Latin-1, depois do lançamento na ordem do documento');
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.debito_cancelado', 't18_c2', c.evento_uuid,
         '{"numpre": 900032, "cancdebitos": 66001, "data": "2026-12-01", "motivo": "RECURSO_PROCEDENTE", "versao_constituicao": 1}', 2));
  perform teste.v18(r->>'resultado' = 'APLICADO' and (select situacao = 'EXTINTO' and extinto_motivo = 'CANCELADO' and cancelamento->>'estado' = 'CONCLUIDO'
                                                     from public.dfp_auto_cobranca where documento_id = 't18_c2')
                    and (select not ativo from public.dfp_integracao_vinculos where documento_id = 't18_c2')
                    and (select anulada_em is not null from public.dfp_auto_constituicao where documento_id = 't18_c2'),
    'débito cancelado: EXTINTO (CANCELADO), vínculo inativo e constituição anulada');
end $$;
reset role;
-- (c) decisão PARCIAL depois do lançamento: cancelamento + nova versão com o valor reduzido (§3.6)
set role service_role;
do $$
declare e jsonb;
begin
  perform public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.debito_lancado', 't18_vman',
            (select evento_uuid from public.dfp_eventos_saida where entidade_id = 't18_vman' and evento_tipo = 'auto.definitivo'),
            '{"numpre": 900030, "coddiver": 4030, "numcgm": 5030, "origem": "CGM", "valor_lancado": 1800.00, "avisos": []}', 1));
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_dir', false);
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.dfp_auto_revisar('t18_vman', 'REDUZIR', 1200.00, 'Revisão de ofício (art. 65): fato novo reduz a multa.', 'NIT-0000020');
  perform teste.v18(r->'cobranca'->>'acao' = 'SOLICITADO'
                    and teste.sim18($s$select 1 from public.dfp_eventos_saida where entidade_id = 't18_vman' and evento_tipo = 'auto.cancelamento_solicitado'
                                  and payload->>'motivo' = 'SUBSTITUICAO_VALOR'$s$),
    'revisão (art. 65) que reduz depois do lançamento: pede o cancelamento por substituição');
  perform teste.deve_falhar($q$select public.dfp_auto_revisar('t18_vman', 'REDUZIR', 5000.00, 'Revisão que agravaria a multa.', null)$q$, 'sem agravamento');
end $$;
reset role;
set role service_role;
do $$
declare c public.dfp_eventos_saida; r jsonb; n public.dfp_eventos_saida;
begin
  select * into c from public.dfp_eventos_saida where entidade_id = 't18_vman' and evento_tipo = 'auto.cancelamento_solicitado';
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.debito_cancelado', 't18_vman', c.evento_uuid,
         '{"numpre": 900030, "cancdebitos": 66002, "data": "2026-12-01", "motivo": "SUBSTITUICAO_VALOR", "versao_constituicao": 1}', 2));
  select * into n from public.dfp_eventos_saida where entidade_id = 't18_vman' and evento_tipo = 'auto.definitivo' and chave_idempotencia = 'niteroi-rj:t18_vman:auto.definitivo:v2';
  perform teste.v18(r->>'resultado' = 'APLICADO' and n.id is not null and (n.payload->'valor'->>'definitivo')::numeric = 1200.00 and (n.payload->>'versao_constituicao')::int = 2
                    and (select substitui_versao = 1 and valor_definitivo = 1200.00 from public.dfp_auto_constituicao where documento_id = 't18_vman' and versao = 2)
                    and (select anulada_em is not null from public.dfp_auto_constituicao where documento_id = 't18_vman' and versao = 1)
                    and (select situacao = 'ENVIADO' and versao_constituicao = 2 from public.dfp_auto_cobranca where documento_id = 't18_vman')
                    and (select not ativo from public.dfp_integracao_vinculos where documento_id = 't18_vman' and versao = 1),
    'redução: débito antigo cancelado, versão 2 (substitui a 1) com o valor novo enviada (auto.definitivo v2)');
end $$;
reset role;
-- (d) pago → bloqueado (restituição); dívida ativa → ofício à Procuradoria; nada vai ao e-Cidade
do $$
declare r jsonb;
begin
  r := app.cobranca_cancelar(teste.doc18('t18_rev'), 'RECURSO_PROCEDENTE', null, 'teste', null, 'teste');
  perform teste.v18(r->>'acao' = 'BLOQUEADO_PAGO' and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_rev' and tipo = 'CANCELAMENTO_BLOQUEADO'),
    'anulação depois do pagamento: pendência (restituição é rito próprio), nada enviado');
  update public.dfp_auto_cobranca set situacao = 'DIVIDA_ATIVA', divida = '{"coddiv": 7099}' where documento_id = 't18_vm2';
  r := app.cobranca_cancelar(teste.doc18('t18_vm2'), 'DECISAO_JUDICIAL', null, 'Sentença anulou o auto', 'NIT-77', 'teste');
  perform teste.v18(r->>'acao' = 'PROCURADORIA' and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_vm2' and tipo = 'REQUER_ATO_PROCURADORIA'
                       and mensagem like 'Ofício à Procuradoria%dívida 7099%')
                    and not teste.sim18($s$select 1 from public.dfp_eventos_saida where entidade_id = 't18_vm2' and evento_tipo = 'auto.cancelamento_solicitado'$s$),
    'anulação com débito inscrito: ofício à Procuradoria (anular inscrição é ato do órgão), nada enviado');
end $$;
-- (e) cancelamento recusado por boleto registrado (E12) → pendência; Regerar remonta o pedido
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select (public.dfp_contencioso_lancar('t18_c3'))->>'status' = 'ENVIADO';
reset role;
set role service_role;
do $$
declare e public.dfp_eventos_saida; c public.dfp_eventos_saida; r jsonb;
begin
  select * into e from public.dfp_eventos_saida where entidade_id = 't18_c3' and evento_tipo = 'auto.definitivo';
  perform public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.debito_lancado', 't18_c3', e.evento_uuid,
            '{"numpre": 900034, "coddiver": 4034, "numcgm": 5034, "origem": "CGM", "valor_lancado": 1800.00, "avisos": []}', 1));
  r := app.cobranca_cancelar(teste.doc18('t18_c3'), 'ERRO_MATERIAL', null, 'Erro material no enquadramento — reemitir', null, 'teste');
  select * into c from public.dfp_eventos_saida where entidade_id = 't18_c3' and evento_tipo = 'auto.cancelamento_solicitado';
  r := public.dfp_srv_integracao_retorno('con_t18_ec', teste.env18('ecidade.cancelamento_rejeitado', 't18_c3', c.evento_uuid,
         '{"codigo": "CANCELAMENTO_REQUER_BAIXA_BOLETO", "mensagem": "boleto registrado", "definitivo": true}'));
  perform teste.v18((select status from public.dfp_eventos_saida where id = c.id) = 'REJEITADO'
                    and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't18_c3' and tipo = 'CANCELAMENTO_REQUER_BAIXA_BOLETO' and status = 'ABERTA')
                    and (select cancelamento->>'estado' = 'RECUSADO' and situacao = 'LANCADO' from public.dfp_auto_cobranca where documento_id = 't18_c3')
                    and (app.integracao_regerar_payload_ecidade((select x from public.dfp_eventos_saida x where x.id = c.id))->'vinculo'->>'numpre')::int = 900034,
    'E12: cancelamento recusado por boleto/PIX registrado → pendência para a Fazenda baixar; Regerar remonta o pedido (E17)');
end $$;
reset role;
-- (f) defesa tempestiva que chega depois da constituição (não enviada): desfaz; depois julgada improcedente, nova constituição
select teste.auto18('t18_tarde', 9836, teste.cnpj18('180000360001'), 60, 30);
update public.tenants set settings = jsonb_set(settings, '{cobranca,prazos}', '{"tempestividade_pela_postagem": true}') where slug = 'niteroi-rj';
do $$ begin perform app.constituir_definitivo_det(teste.doc18('t18_tarde'), 'teste', true); end $$;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb; v uuid;
begin
  r := public.dfp_contencioso_registrar('t18_tarde', 'P-18/tarde', app.hoje('niteroi-rj'), app.hoje('niteroi-rj') - 31);
  v := (r->>'id')::uuid;
  perform teste.v18((r->>'tempestiva')::boolean and r->'constituicao'->>'acao' = 'DESCONSTITUIDO'
                    and (select anulada_em is not null from public.dfp_auto_constituicao where documento_id = 't18_tarde' and versao = 1)
                    and not exists (select 1 from public.dfp_auto_cobranca where documento_id = 't18_tarde')
                    and teste.proc18('t18_tarde')->>'situacao' = 'SUSPENSO',
    'defesa postada no prazo que chega depois da constituição: a constituição é desfeita (nada tinha ido ao e-Cidade) e o auto fica SUSPENSO');
  perform public.dfp_contencioso_decidir(v, 'IMPROCEDENTE', 'Defesa improcedente, mantida a autuação.', null, null);
end $$;
reset role;
update public.tenants set settings = settings #- '{cobranca,prazos,tempestividade_pela_postagem}' where slug = 'niteroi-rj';
update public.dfp_contencioso set decidido_em = now() - interval '40 days' where documento_id = 't18_tarde';   -- decisão antiga
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select public.dfp_contencioso_ciencia_decisao((select id from public.dfp_contencioso where documento_id = 't18_tarde'), app.hoje('niteroi-rj') - 35, 'PESSOAL') is not null;
reset role;
do $$
declare r jsonb;
begin
  r := app.constituir_definitivo_det(teste.doc18('t18_tarde'), 'teste', true);
  perform teste.v18(r->>'status' = 'CONSTITUIDO' and (r->'constituicao'->>'versao')::int = 2 and r->'constituicao'->>'fundamento' = 'SEM_RECURSO'
                    and (select situacao from public.dfp_auto_cobranca where documento_id = 't18_tarde') = 'AGUARDANDO',
    'julgada improcedente, com ciência e prazo recursal vencido: nova constituição (versão 2, SEM_RECURSO)');
end $$;
-- (g) ciência renovada (vício formal) depois da constituição não enviada: desfaz; depois do envio, a renovação é recusada
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ begin
  perform public.dfp_ciencia_abrir_renovacao('t18_c4', 'Vício formal da ciência: recebedor sem identificação adequada no termo de entrega');
end $$;
reset role;
do $$ begin
  perform teste.v18(not exists (select 1 from public.dfp_auto_constituicao where documento_id = 't18_c4' and anulada_em is null)
                    and teste.proc18('t18_c4')->>'situacao' = 'CIENCIA_A_RENOVAR', 'ciência renovada: o auto deixa de ser definitivo (nada constituído)');
end $$;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_ciencia_abrir_renovacao('t18_jan', 'Vício formal da ciência: recebedor sem identificação adequada no termo')$q$, 'já lançado');
reset role;
-- (h) descarte do envio pelo administrador: a cobrança volta a aguardar; a chefia relança numa versão nova
select teste.auto18('t18_desc', 9837, teste.cnpj18('180000370001'), 60, 30);
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select (public.dfp_contencioso_lancar('t18_desc'))->>'status' = 'ENVIADO';
reset role;
update public.dfp_eventos_saida set status = 'DEAD_LETTER' where entidade_id = 't18_desc' and evento_tipo = 'auto.definitivo';
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select public.dfp_admin_descartar_evento((teste.evt18('t18_desc', 'auto.definitivo')).id, 'Agente reinstalado; relançar pela chefia') is not null;
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb;
begin
  perform teste.v18((select situacao from public.dfp_auto_cobranca where documento_id = 't18_desc') = 'AGUARDANDO', 'envio descartado: a cobrança volta a AGUARDANDO');
  r := public.dfp_contencioso_lancar('t18_desc');
  perform teste.v18(r->>'status' = 'ENVIADO' and (r->>'versao')::int = 2
                    and teste.sim18($s$select 1 from public.dfp_eventos_saida where entidade_id = 't18_desc' and chave_idempotencia = 'niteroi-rj:t18_desc:auto.definitivo:v2'$s$),
    'relançamento depois do descarte sai numa versão nova (a chave da anterior não se reusa)');
end $$;
reset role;

-- ------------------------------------------------------------------ 10. registro manual (A5) sem integração automática
update public.dfp_conectores set ativo = false where id = 'con_t18_ec';
select teste.auto18('t18_rm', 9838, teste.cnpj18('180000380001'), 60, 30);
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ begin
  perform teste.deve_falhar($q$select public.dfp_cobranca_registrar('t18_b5', '{"situacao": "LANCADO", "processo": "LANC-1"}')$q$, 'só auto definitivo');
  perform teste.deve_falhar($q$select public.dfp_cobranca_registrar('t18_rm', '{"situacao": "AGUARDANDO"}')$q$, 'situação da cobrança inválida');
  perform teste.deve_falhar($q$select public.dfp_cobranca_registrar('t18_rm', '{"situacao": "LANCADO"}')$q$, 'número do lançamento');
  perform public.dfp_cobranca_registrar('t18_rm', '{"situacao": "LANCADO", "processo": "LANC-2026/18"}');
  perform teste.deve_falhar($q$select public.dfp_cobranca_registrar('t18_rm', '{"situacao": "DIVIDA_ATIVA", "processo": "PA-18"}')$q$, 'inscrição');
  perform teste.deve_falhar($q$select public.dfp_cobranca_registrar('t18_rm', '{"situacao": "EXECUCAO_FISCAL", "processo": "PJ-18", "numero_inscricao": "1", "data_inscricao": "2026-11-01"}')$q$, 'CDA');
  perform teste.deve_falhar($q$select public.dfp_cobranca_registrar('t18_rm', '{"situacao": "PAGO"}')$q$, 'data do pagamento');
  perform teste.deve_falhar($q$select public.dfp_cobranca_registrar('t18_rm', '{"situacao": "EXTINTO"}')$q$, 'motivo da extinção');
  perform public.dfp_cobranca_registrar('t18_rm', '{"situacao": "PAGO", "data_referencia": "2026-11-30", "valor": "1.800,00"}');
  perform teste.deve_falhar($q$select public.dfp_cobranca_registrar('t18_rm', '{"situacao": "LANCADO", "processo": "LANC-2026/18"}')$q$, 'transição');
  perform teste.v18((select situacao = 'PAGO' and (pagamento->>'data')::date = date '2026-11-30' and origem_atualizacao = 'MANUAL' from public.dfp_auto_cobranca where documento_id = 't18_rm')
                    and teste.sim18($s$select 1 from public.dfp_auditoria where acao = 'COBRANCA_ATUALIZADA' and entidade_id = 'AI-2026-9838' and detalhes->>'documento_id' = 't18_rm'$s$),
    'A5: registro manual só de auto definitivo, pela máquina de estados (B-09, B-11, pagamento com data, extinção com motivo); auditado como na 2.13');
end $$;
reset role;
-- pedido do app: o detalhe do documento traz fiscal_id e o resumo da cobrança v3 (inscrição em dívida — B-09 —, CDA, numpre), com a
-- MESMA visibilidade de antes (chefia ou fiscal autor; a de dfp_auto_situacao, que já devolve a cobrança inteira)
select teste.auto18('t18_det', 9864, teste.cnpj18('180000640001'), 60, 30);
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ declare r jsonb; begin
  perform public.dfp_cobranca_registrar('t18_det', '{"situacao": "LANCADO", "processo": "LANC-2026/44"}');
  perform public.dfp_cobranca_registrar('t18_det', jsonb_build_object('situacao', 'DIVIDA_ATIVA', 'processo', 'PA-2026/0451', 'numero_inscricao', 'DA-2026/000451',
            'data_inscricao', app.hoje('niteroi-rj') - 1));
  r := public.dfp_documento_detalhe('t18_det');
  perform teste.v18(r->>'fiscal_id' = 'u_fa' and r->'cobranca'->>'situacao' = 'DIVIDA_ATIVA' and r->'cobranca'->>'numero_inscricao' = 'DA-2026/000451'
                    and r->'cobranca'->>'data_inscricao' = (app.hoje('niteroi-rj') - 1)::text and r->'cobranca'->>'processo' = 'PA-2026/0451'
                    and r->'cobranca'->>'origem_atualizacao' = 'MANUAL' and r->>'numero' = 'AI-2026-9864' and (r->>'pode_registrar')::boolean,
    'pedido do app: dfp_documento_detalhe devolve fiscal_id e o resumo da cobrança (número e data da inscrição em dívida)');
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ declare r jsonb := public.dfp_documento_detalhe('t18_det'); begin
  perform teste.v18(r->>'fiscal_id' = 'u_fa' and r->'cobranca'->>'numero_inscricao' = 'DA-2026/000451' and not (r->>'pode_registrar')::boolean,
    'o fiscal autor vê o mesmo resumo (como em dfp_auto_situacao), sem poder registrar');
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fb', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_documento_detalhe('t18_det')$q$, 'documento não encontrado');
reset role;

-- ------------------------------------------------------------------ 11. painel (A8), parâmetros, de-para, detalhe, sandbox, RLS e isolamento
update public.dfp_contencioso set ultima_movimentacao = now() - interval '1100 days' where documento_id = 't18_int';
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare v text; a jsonb;
begin
  select y->>'prescricao' into v from jsonb_array_elements(public.dfp_contencioso_painel()->'autos') x, jsonb_array_elements(x->'processos') y where x->>'documento_id' = 't18_int';
  perform teste.v18(v = 'ALERTA_RAZOAVEL_DURACAO', 'A8: sem lei municipal de prescrição intercorrente o painel nunca diz PRESCRITO (alerta de razoável duração)');
  select x into a from jsonb_array_elements(public.dfp_contencioso_painel()->'autos') x where x->>'documento_id' = 't18_imp';
  perform teste.v18(a->>'situacao' = 'EM_PRAZO_DE_RECURSO' and a->'processo'->>'situacao' = 'EM_PRAZO_DE_RECURSO' and (a->'processos'->0->>'tempestiva')::boolean,
    'painel v3: situação compatível + processual + tempestividade');
end $$;
reset role;
update public.tenants set settings = jsonb_set(settings, '{cobranca,fundamento,lei_prescricao_intercorrente}', '"Lei Municipal 1/2020, art. 5º"') where slug = 'niteroi-rj';
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare v text; p jsonb;
begin
  select y->>'prescricao' into v from jsonb_array_elements(public.dfp_contencioso_painel()->'autos') x, jsonb_array_elements(x->'processos') y where x->>'documento_id' = 't18_int';
  perform teste.v18(v = 'PRESCRITO', 'A8: com a lei municipal cadastrada, o processo parado além do prazo aparece como PRESCRITO');
  p := public.dfp_cobranca_parametros();
  perform teste.v18(p ? 'pendencias_configuracao' and p->'fundamento'->>'lei_prescricao_intercorrente' like 'Lei Municipal 1/2020%', 'chefia lê os parâmetros efetivos e o que falta configurar');
  perform teste.deve_falhar($q$select public.dfp_admin_salvar_cobranca('{"prazos": {"recurso_dias": 15}}')$q$, 'administradores');
  -- detalhe do auto: o fiscal autor vê a situação, sem o sujeito; a chefia vê o sujeito
  perform teste.v18((public.dfp_auto_situacao('t18_rev')->'sujeito'->>'cpf_cnpj') = teste.cnpj18('180000050001'), 'detalhe do auto: chefia vê o sujeito estruturado');
end $$;
reset role;
update public.dfp_conectores set ativo = true where id = 'con_t18_ec';
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_salvar_cobranca('{"desconhecida": 1}')$q$, 'chave desconhecida');
select teste.deve_falhar($q$select public.dfp_admin_salvar_cobranca('{"prazos": {"pagamento_modo": "C"}}')$q$, 'pagamento_modo');
select teste.deve_falhar($q$select public.dfp_admin_salvar_cobranca('{"prazos": {"carencia_protocolo_dias_uteis": 99}}')$q$, 'prazo inválido');
select teste.deve_falhar($q$select public.dfp_admin_salvar_cobranca('{"fundamento": {"lei_prescricao_intercorrente": ""}, "prazos": {"prescricao_intercorrente_dias": 1825}}')$q$, 'só com a lei');
do $$
declare r jsonb; v_id bigint;
begin
  r := public.dfp_admin_salvar_cobranca('{"prazos": {"recurso_dias": 15, "carencia_protocolo_dias_uteis": 5}, "autoridades": {"instancia_1": ["diretor", "admin"]}}');
  perform teste.v18((r->'prazos'->>'recurso_dias')::int = 15 and (r->'prazos'->>'carencia_protocolo_dias_uteis')::int = 5
                    and r->'fundamento'->>'lei_encargos' like 'Lei Municipal 9.999%'
                    and teste.sim18($s$select 1 from public.dfp_auditoria where acao = 'COBRANCA_PARAMETROS_SALVOS' and entidade_id = 'niteroi-rj'$s$),
    'admin salva os parâmetros jurídicos (fundidos com os existentes) e audita');
  -- de-para pela RPC: dispositivo do próprio município; sobreposição recusada; desativar com motivo
  r := public.dfp_admin_ecidade_mapa_salvar(jsonb_build_object('conector_id', 'con_t18_ec', 'chave_infracao', current_setting('teste.disp'), 'procdiver', 9904,
         'vigencia_inicio', '2030-01-01', 'descricao', 'Infração de teste'));
  v_id := (r->>'id')::bigint;
  perform teste.deve_falhar(format($q$select public.dfp_admin_ecidade_mapa_salvar(%L)$q$, jsonb_build_object('conector_id', 'con_t18_ec', 'chave_infracao',
            current_setting('teste.disp'), 'procdiver', 9905, 'vigencia_inicio', '2031-01-01')), 'sobreposta');
  perform teste.deve_falhar($q$select public.dfp_admin_ecidade_mapa_salvar('{"chave_infracao": "00000000-0000-4000-8000-000000000000", "procdiver": 1}')$q$, 'catálogo normativo');
  perform teste.deve_falhar($q$select public.dfp_admin_ecidade_mapa_salvar('{"chave_infracao": "*", "modo_lancamento": "DIVERSOS"}')$q$, 'procedência');
  perform teste.deve_falhar(format($q$select public.dfp_admin_ecidade_mapa_remover(%s, 'curto')$q$, v_id), 'motivo');
  perform public.dfp_admin_ecidade_mapa_remover(v_id, 'Lançado por engano no de-para');
  perform teste.v18(exists (select 1 from jsonb_array_elements(public.dfp_admin_ecidade_mapa_listar(null)) m where (m->>'id')::bigint = v_id and not (m->>'ativo')::boolean),
    'de-para pela RPC do admin: dispositivo do município, sem vigências sobrepostas, desativação com motivo; lista para a tela');
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_ecidade_mapa_salvar('{"chave_infracao": "*", "procdiver": 1}')$q$, 'administradores');
reset role;
-- RLS: o fiscal autor lê a constituição e o valor dos seus autos, nunca o sujeito, o cache de CGM nem o de-para; outro fiscal nada
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ begin
  perform teste.v18((select count(*) from public.dfp_auto_constituicao where documento_id = 't18_rev') = 1
                    and (select count(*) from public.dfp_auto_valor where documento_id = 't18_rev') = 1
                    and (select count(*) from public.dfp_auto_sujeito) = 0 and (select count(*) from public.dfp_ecidade_contribuinte) = 0
                    and (select count(*) from public.dfp_ecidade_mapa_infracao) = 0 and (select count(*) from public.dfp_auto_impedimentos) = 0
                    and public.dfp_auto_situacao('t18_rev')->'sujeito' = 'null'::jsonb,
    'RLS: fiscal autor lê constituição e valor dos seus autos; sujeito, CGM, de-para e impedimentos só a chefia');
  perform teste.deve_falhar($q$insert into public.dfp_auto_constituicao (documento_id, tenant_id, data_constituicao, fundamento, valor_definitivo, vencimento_pagamento, data_base_valor, exercicio, criado_por) values ('t18_b5', 'niteroi-rj', current_date, 'REVELIA', 1, current_date, current_date, 2026, 'x')$q$, 'permission denied');
  perform teste.deve_falhar($q$select public.dfp_contencioso_lancar('t18_b5')$q$, 'chefia');
  perform teste.deve_falhar($q$select public.dfp_contencioso_ciencia_decisao((select id from public.dfp_contencioso where documento_id = 't18_imp'), current_date, 'AR')$q$, null);
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fb', false);
set role authenticated;
do $$ begin
  perform teste.v18((select count(*) from public.dfp_auto_constituicao where documento_id like 't18%') = 0, 'outro fiscal não lê a constituição dos autos alheios');
  perform teste.deve_falhar($q$select public.dfp_auto_situacao('t18_rev')$q$, 'não encontrado');
end $$;
reset role;
-- ambiente de testes (sandbox): não chama as RPCs nem lê as tabelas novas
select set_config('request.jwt.claim.sub', :'uid_sbx', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_contencioso_painel()$q$, 'sandbox');
select teste.deve_falhar($q$select public.dfp_cobranca_registrar('t18_rev', '{"situacao": "PAGO"}')$q$, 'sandbox');
do $$ begin
  perform teste.v18((select count(*) from public.dfp_auto_constituicao) = 0 and (select count(*) from public.dfp_auto_valor) = 0,
    'sandbox: RPCs da cobrança bloqueadas e tabelas novas invisíveis');
end $$;
reset role;
-- isolamento: Manaus não vê nem age sobre autos de Niterói
select set_config('request.jwt.claim.sub', :'uid_m_adm', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_auto_situacao('t18_rev')$q$, 'não encontrado');
select teste.deve_falhar($q$select public.dfp_cobranca_registrar('t18_rev', '{"situacao": "PAGO", "data_referencia": "2026-11-30"}')$q$, 'não encontrado');
select teste.deve_falhar($q$select public.dfp_contencioso_lancar('t18_rev')$q$, null);
select teste.deve_falhar($q$select public.dfp_admin_ecidade_mapa_salvar('{"chave_infracao": "*", "procdiver": 1}')$q$, 'não incluído');
do $$ begin
  perform teste.v18((select count(*) from public.dfp_auto_constituicao) = 0 and (select count(*) from public.dfp_auto_cobranca where documento_id like 't18%') = 0,
    'isolamento: o município vizinho não lê nem altera a cobrança de Niterói');
end $$;
reset role;
-- o gatilho da emissão estrutura valor e sujeito e pede a verificação do contribuinte (sem bloquear a emissão)
do $$
declare v_id text := 't18_emit';
begin
  insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome, razao_social, cnpj,
                                     inscricao, endereco, data_fato, emitido_em, payload)
  values (v_id, 'niteroi-rj', 'AUTO DE INFRAÇÃO', 2026, 9839, 'AI-2026-9839', 'COB189839', 'EMITIDO', 'u_fa', 'FISCAL A', 'Emissão Dezoito Ltda',
          teste.cnpj18('180000390001'), '', 'Rua da Emissão, 39', app.hoje('niteroi-rj'), now(),
          '{"multa": "R$ 950,00", "multa_valor": 950.00, "multa_memoria": {"unidade": "UFM", "quantidade": 10}, "sujeito": {"natureza": "PJ", "nome": "Emissão Dezoito Ltda", "domicilio": {"logradouro": "Av. Brasil", "numero": "1", "municipio_ibge": "3304557", "uf": "RJ", "cep": "20000000", "origem": "BRASILAPI"}}}');
  perform teste.v18((select origem = 'EMISSAO' and valor_originario = 950.00 and memoria->>'unidade' = 'UFM' from public.dfp_auto_valor where documento_id = v_id)
                    and (select domicilio->>'origem' = 'ATO' and domicilio->>'origem_informada' = 'BRASILAPI' and domicilio->>'municipio_ibge' = '3304557'
                           from public.dfp_auto_sujeito where documento_id = v_id)
                    and teste.sim18($s$select 1 from public.dfp_eventos_saida where entidade_id = 't18_emit' and evento_tipo = 'contribuinte.verificar'
                                  and chave_idempotencia = 'niteroi-rj:t18_emit:contribuinte.verificar:v1' and not (payload->'sujeito_passivo' ? 'domicilio')$s$),
    'emissão do auto: valor numérico (EMISSAO) e sujeito com domicílio estruturado; verificação do contribuinte pedida ao e-Cidade');
  insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome, razao_social, cnpj,
                                     inscricao, endereco, data_fato, emitido_em, payload)
  values ('t18_emit2', 'niteroi-rj', 'AUTO DE INFRAÇÃO', 2026, 9840, 'AI-2026-9840', 'COB189840', 'EMITIDO', 'u_fa', 'FISCAL A', 'X', 'abc', '', 'Rua', app.hoje('niteroi-rj'), now(),
          '{"sujeito": "não é objeto", "multa_valor": "abc"}');
  perform teste.v18(exists (select 1 from public.dfp_documentos where id = 't18_emit2') and not exists (select 1 from public.dfp_auto_sujeito where documento_id = 't18_emit2'),
    'dados ruins na emissão nunca impedem a emissão do auto (o lançamento é que fica pendente)');
end $$;

rollback;
do $$ begin
  if exists (select 1 from public.dfp_documentos where id like 't18\_%') or exists (select 1 from public.dfp_conectores where id like 'con_t18%')
     or to_regprocedure('teste.auto18(text, integer, text, integer, integer, jsonb, text, text, text)') is not null
     or (select coalesce(settings->'cobranca', 'null'::jsonb) from public.tenants where slug = 'niteroi-rj') <> current_setting('teste.cobranca18')::jsonb
     or exists (select 1 from public.dfp_conectores where tenant_id in ('niteroi-rj', 'manaus-am') and ativo is false and id = 'con_trib') then
    raise exception 'FALHOU: o teste 18 deixou dados'; end if;
  raise notice 'ok: teste 18 desfeito por inteiro (banco devolvido como o 17 deixou)';
end $$;
