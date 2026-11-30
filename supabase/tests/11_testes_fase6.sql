-- =====================================================================
-- Testes da FASE 6 — férias com CI de dupla assinatura: fiscal → coordenador, coordenador → diretor,
-- indeferimento justificado, bloqueio por alta demanda, trava de lotação com quebra justificada,
-- calendário, notificações e avisos D-1 (simulação + geração deduplicada). Roda depois de 10.
-- =====================================================================
\set ON_ERROR_STOP 1
\set uid_admin '11111111-1111-1111-1111-111111111111'
\set uid_coord '22222222-2222-2222-2222-222222222222'
\set uid_fa    '33333333-3333-3333-3333-333333333333'
\set uid_dir   'd1d1d1d1-0000-4000-8000-000000000006'
\set uid_fc    'c1c1c1c1-0000-4000-8000-000000000007'

reset role;
select set_config('request.jwt.claim.sub', '', false);
update public.tenant_feature_overrides o set enabled = true from public.tenants t where t.id = o.tenant_id and t.slug = 'niteroi-rj';
insert into public.dfp_servidores (id, tenant_id, nome, matricula, coord, role, email) values
  ('u_dir', 'niteroi-rj', 'DIRETORA TESTE', '1.000.000-9', 'Direção Geral', 'diretor', 'diretora.teste@fazenda.niteroi.rj.gov.br'),
  ('u_fc', 'niteroi-rj', 'FISCAL C', '1.000.000-7', 'Licenciamento', 'fiscal', 'fiscal.c@fazenda.niteroi.rj.gov.br')
on conflict (id) do nothing;
insert into auth.users (id, email) values (:'uid_dir', 'diretora.teste@fazenda.niteroi.rj.gov.br'), (:'uid_fc', 'fiscal.c@fazenda.niteroi.rj.gov.br')
on conflict do nothing;
-- limpa férias/limites de testes anteriores (Fase 4)
update public.dfp_ferias set status = 'CANCELADA', cancelada = true;
update public.tenants set settings = settings - 'ferias_limites' where slug = 'niteroi-rj';

-- ---------------------------------------------------------------- 1. fiscal → coordenador
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_ferias_solicitar(app.hoje('niteroi-rj') + 10, app.hoje('niteroi-rj') + 11)$q$, '5 a 30 dias');
do $$
declare r jsonb; h date := app.hoje('niteroi-rj');
begin
  r := public.dfp_ferias_solicitar(h + 10, h + 19);
  if r->>'status' <> 'PENDENTE_CONFIRMACAO' or r->>'aprovador_papel' <> 'coordenador' or r->>'ci_numero' !~ '^CI-\d{4}-\d{4}$' then raise exception 'FALHOU: pedido do fiscal %', r; end if;
  perform set_config('teste.ci_fa', r->>'id', false);
  raise notice 'ok: fiscal solicita férias → CI % pendente para a chefia imediata (coordenador)', r->>'ci_numero';
end $$;
reset role;
do $$ begin
  if (select length(ci_hash_solicitante) from public.dfp_ferias where id = current_setting('teste.ci_fa')::uuid) <> 64 then raise exception 'FALHOU: assinatura do solicitante'; end if;
  if not exists (select 1 from public.dfp_notificacoes where servidor_id = 'u_coord' and tipo = 'CI_PENDENTE' and referencia_id = current_setting('teste.ci_fa')) then
    raise exception 'FALHOU: coordenador não foi notificado'; end if;
end $$;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_ferias_decidir(current_setting('teste.ci_fa')::uuid, true)$q$, 'chefia imediata');
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb := public.dfp_ferias_decidir(current_setting('teste.ci_fa')::uuid, true);
begin
  if r->>'status' <> 'APROVADA' or length(r->>'ci_codigo') <> 10 then raise exception 'FALHOU: confirmação do coordenador %', r; end if;
  raise notice 'ok: coordenador confirma (2ª assinatura + código verificador)';
end $$;
reset role;
do $$ begin
  if (select length(ci_hash_aprovador) from public.dfp_ferias where id = current_setting('teste.ci_fa')::uuid) <> 64 then raise exception 'FALHOU: assinatura da chefia'; end if;
  if not exists (select 1 from public.dfp_notificacoes where servidor_id = 'u_fa' and tipo = 'CI_APROVADA') then raise exception 'FALHOU: servidor não notificado'; end if;
  raise notice 'ok: CI com dupla assinatura (SHA-256 do solicitante e da chefia) e notificação ao servidor';
end $$;

-- ---------------------------------------------------------------- 2. coordenador → diretor
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb := public.dfp_ferias_solicitar(app.hoje('niteroi-rj') + 40, app.hoje('niteroi-rj') + 49);
begin
  if r->>'aprovador_papel' <> 'diretor' then raise exception 'FALHOU: pedido do coordenador vai para a direção %', r; end if;
  perform set_config('teste.ci_coord', r->>'id', false);
end $$;
select teste.deve_falhar($q$select public.dfp_ferias_decidir(current_setting('teste.ci_coord')::uuid, true)$q$, 'direção');
reset role;
select set_config('request.jwt.claim.sub', :'uid_dir', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_ferias_decidir(current_setting('teste.ci_coord')::uuid, false, 'curto')$q$, 'justificativa');
do $$ begin
  if public.dfp_ferias_decidir(current_setting('teste.ci_coord')::uuid, true)->>'status' <> 'APROVADA' then raise exception 'FALHOU: diretor confirma o coordenador'; end if;
  raise notice 'ok: pedido do coordenador confirmado obrigatoriamente pela diretora (o próprio coordenador não pode)';
end $$;
reset role;

-- ---------------------------------------------------------------- 3. bloqueio por alta demanda
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select (public.dfp_ferias_bloquear(app.hoje('niteroi-rj') + 60, app.hoje('niteroi-rj') + 70, 'Operação Réveillon')->>'id') is not null;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_ferias_solicitar(app.hoje('niteroi-rj') + 62, app.hoje('niteroi-rj') + 70)$q$, 'Operação Réveillon');
reset role;

-- ---------------------------------------------------------------- 4. trava de lotação (absoluto) e quebra justificada
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select (public.dfp_ferias_definir_limite('Licenciamento', 1, null)->>'limite')::int = 1;
select teste.deve_falhar($q$select public.dfp_ferias_definir_limite('Publicidade', 3, null)$q$, 'própria equipe');
reset role;
select set_config('request.jwt.claim.sub', :'uid_fc', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_ferias_solicitar(app.hoje('niteroi-rj') + 12, app.hoje('niteroi-rj') + 20)$q$, 'lotação');
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select (public.dfp_ferias_definir_limite('Licenciamento', 2, null)->>'limite')::int = 2;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fc', false);
set role authenticated;
select set_config('teste.ci_fc', public.dfp_ferias_solicitar(app.hoje('niteroi-rj') + 12, app.hoje('niteroi-rj') + 20)->>'id', false);
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select (public.dfp_ferias_definir_limite('Licenciamento', 1, null)->>'limite')::int = 1;
select teste.deve_falhar($q$select public.dfp_ferias_decidir(current_setting('teste.ci_fc')::uuid, true)$q$, 'justificativa da quebra');
do $$
declare r jsonb; c jsonb;
begin
  c := public.dfp_ferias_calendario(app.hoje('niteroi-rj'), app.hoje('niteroi-rj') + 75);
  if (select (x->>'ocupacao')::int from jsonb_array_elements(c->'dias') x where (x->>'dia')::date = app.hoje('niteroi-rj') + 15) <> 2 then raise exception 'FALHOU: ocupação no calendário'; end if;
  if (select x->>'bloqueio' from jsonb_array_elements(c->'dias') x where (x->>'dia')::date = app.hoje('niteroi-rj') + 65) not like 'Operação Réveillon%' then raise exception 'FALHOU: bloqueio no calendário'; end if;
  if (select x->>'alerta' from jsonb_array_elements(c->'para_aprovar') x where x->>'id' = current_setting('teste.ci_fc')) <> 'lotação atingida' then raise exception 'FALHOU: alerta de lotação para a chefia %', c->'para_aprovar'; end if;
  r := public.dfp_ferias_decidir(current_setting('teste.ci_fc')::uuid, true, '', 'Servidora com saldo vencido: quebra autorizada pela coordenação');
  if r->>'status' <> 'APROVADA' or r->>'quebra' not like 'lotação atingida%' then raise exception 'FALHOU: quebra justificada %', r; end if;
  raise notice 'ok: trava de lotação (limite 1) bloqueia o pedido; calendário mostra ocupação/bloqueio; aprovação só com justificativa de quebra';
end $$;
reset role;

-- ---------------------------------------------------------------- 5. notificações e avisos D-1
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare s jsonb; h date := app.hoje('niteroi-rj');
begin
  s := public.dfp_ferias_alertas_simular(h + 9);        -- véspera do início das férias do fiscal A (h+10)
  if not exists (select 1 from jsonb_array_elements(s) x where x->>'tipo' = 'FERIAS_INICIO_D1' and x->>'destinatario' = 'FISCAL A')
     or not exists (select 1 from jsonb_array_elements(s) x where x->>'tipo' = 'FERIAS_INICIO_D1' and x->>'destinatario' = 'COORD TESTE') then
    raise exception 'FALHOU: simulação D-1 início (servidor + gestor) %', s; end if;
  s := public.dfp_ferias_alertas_simular(h + 18);       -- véspera do término (h+19)
  if not exists (select 1 from jsonb_array_elements(s) x where x->>'tipo' = 'FERIAS_FIM_D1' and x->>'destinatario' = 'FISCAL A') then raise exception 'FALHOU: simulação D-1 término %', s; end if;
  if exists (select 1 from public.dfp_notificacoes where tipo like 'FERIAS_%') then raise exception 'FALHOU: a simulação não pode gravar'; end if;
  raise notice 'ok: dry-run dos avisos D-1 (início e término, para o servidor e o gestor) sem gravar nada';
end $$;
select teste.deve_falhar($q$select public.dfp_srv_ferias_alertas(null)$q$, 'permission denied');
reset role;
set role service_role;
do $$
declare r jsonb; h date := app.hoje('niteroi-rj');
begin
  r := public.dfp_srv_ferias_alertas(h + 9);
  if (r->>'geradas')::int < 2 then raise exception 'FALHOU: geração D-1 %', r; end if;
  r := public.dfp_srv_ferias_alertas(h + 9);
  if (r->>'geradas')::int <> 0 then raise exception 'FALHOU: deduplicação dos avisos D-1 %', r; end if;
  if jsonb_array_length(r->'emails_pendentes') < 2 then raise exception 'FALHOU: fila de e-mails dos avisos'; end if;
  perform public.dfp_srv_notificacao_email((r->'emails_pendentes'->0->>'id')::uuid, 'SIMULADO');
  r := public.dfp_srv_ferias_ci(current_setting('teste.ci_fa')::uuid);
  if length(r->'solicitante'->>'hash') <> 64 or length(r->'aprovador'->>'hash') <> 64 or r->>'notificacao_id' is null then raise exception 'FALHOU: dados da CI para o PDF %', r; end if;
  perform public.dfp_srv_ferias_ci_pdf(current_setting('teste.ci_fa')::uuid, 'niteroi-rj/ci/' || (r->>'ci_numero') || '.pdf', repeat('a', 64));
  raise notice 'ok: avisos D-1 gerados uma única vez (deduplicação) e fila de e-mail; dados da CI com as duas assinaturas para o PDF';
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$
declare n jsonb := public.dfp_notificacoes_minhas();
begin
  if (n->>'nao_lidas')::int < 2 then raise exception 'FALHOU: notificações do servidor %', n; end if;
  perform public.dfp_notificacoes_marcar_lidas();
  if (public.dfp_notificacoes_minhas()->>'nao_lidas')::int <> 0 then raise exception 'FALHOU: marcar como lidas'; end if;
  if (select count(*) from public.dfp_notificacoes) = 0 or exists (select 1 from public.dfp_notificacoes where servidor_id <> 'u_fa') then raise exception 'FALHOU: RLS das notificações'; end if;
  raise notice 'ok: notificações no app — o servidor vê só as suas e marca como lidas';
end $$;
reset role;

-- ---------------------------------------------------------------- 6. status operacional e módulo desligado
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare st text;
begin
  select x->>'status_operacional' into st from jsonb_array_elements(public.dfp_painel_fiscais('{}')->'fiscais') x where x->>'servidor_id' = 'u_fa';
  if st is distinct from 'Em Campo' and st is distinct from 'Indisponível' then raise exception 'FALHOU: férias daqui a 10 dias ainda não aparecem (%)', st; end if;
end $$;
reset role;
set session_replication_role = replica;
update public.dfp_ferias set inicio = app.hoje('niteroi-rj') + 1 where id = current_setting('teste.ci_fa')::uuid;
set session_replication_role = origin;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare st text;
begin
  select x->>'status_operacional' into st from jsonb_array_elements(public.dfp_painel_fiscais('{}')->'fiscais') x where x->>'servidor_id' = 'u_fa';
  if st <> 'Férias a Iniciar' then raise exception 'FALHOU: badge Férias a Iniciar no painel (%)', st; end if;
  raise notice 'ok: cartão do fiscal em Demandas por Fiscal mostra "Férias a Iniciar"';
end $$;
reset role;
update public.tenant_feature_overrides o set enabled = false from public.tenants t where t.id = o.tenant_id and t.slug = 'niteroi-rj' and o.feature_key = 'escalas_ferias';
select set_config('request.jwt.claim.sub', :'uid_fc', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_ferias_solicitar(app.hoje('niteroi-rj') + 100, app.hoje('niteroi-rj') + 110)$q$, 'não incluído');
do $$ begin
  if (select count(*) from public.dfp_ferias_bloqueios) <> 0 then raise exception 'FALHOU: bloqueios visíveis sem o módulo'; end if;
  raise notice 'ok: sem o módulo escalas_ferias o pedido é recusado e as tabelas ficam fechadas';
end $$;
reset role;
update public.tenant_feature_overrides o set enabled = true from public.tenants t where t.id = o.tenant_id and t.slug = 'niteroi-rj';
select set_config('request.jwt.claim.sub', '', false);
\echo 'ok: FASE 6 — férias, CI com dupla assinatura, bloqueios, lotação, notificações e D-1'
