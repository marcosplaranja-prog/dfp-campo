-- =====================================================================
-- Testes 2.14.1 — CORREÇÕES URGENTES (Fase 0.5, parte de banco): migração 20261215000100_correcoes_urgentes.sql.
-- Roda depois do 20 (usuários dos testes anteriores).
-- PARTE 1 — numa ÚNICA transação desfeita no fim (o banco volta como estava):
--   A. APP-CONF-1: dfp_salvar_demanda recusa fiscal, coordenação e autor de outro município (ou inexistentes) e aceita os do
--      mesmo município; ficha antiga com fiscal/coordenação fora do cadastro continua editável; apreensão e lacre não
--      referenciam ficha/documento de outro município
--   B. SRV-1: índice dfp_documentos(demanda_id) presente (o tempo com volume fica no relatório da fase)
--   C. SRV-2 (na transação): evento de auditoria fica pendente até o commit; imutabilidade; verificação ignora só os pendentes
--      da própria transação; encadeamento (forçado com SET CONSTRAINTS ... IMMEDIATE) liga ao último elo confirmado
--   D. Telemetria de erros do cliente: RLS/privilégios, mascaramento (CPF, CNPJ, e-mail, telefone, tokens, URL), limites de
--      tamanho, hora plausível, taxa por servidor, agrupamento por hash, isolamento entre municípios, plataforma, sandbox, expurgo
--   E. Migração reaplicada 2x com dados
-- PARTE 2 — concorrência REAL (dblink, sessões separadas): os dados precisam ser confirmados para as outras sessões os verem.
--   Ficam com prefixo t21c_ e são apagados no fim; os eventos de auditoria ficam (trilha append-only, como nos testes 02/03).
--   C4: chefia redistribui 40 fichas × fiscal sincroniza uma delas (10 rodadas) → 0 deadlock; C5: fiscal de outra coordenação
--   não espera transação longa da chefia; 20 gravações simultâneas; cadeia íntegra (elos e hashes) no trecho gravado.
-- =====================================================================
\set ON_ERROR_STOP 1
\set uid_admin '11111111-1111-1111-1111-111111111111'
\set uid_coord '22222222-2222-2222-2222-222222222222'
\set uid_fa    '33333333-3333-3333-3333-333333333333'
\set uid_fb    '44444444-4444-4444-4444-444444444444'
\set uid_m_adm '66666666-6666-6666-6666-666666666666'
\set uid_m_fis '77777777-7777-7777-7777-777777777777'
\set uid_plat  '99999999-9999-9999-9999-999999999999'

reset role;
select set_config('request.jwt.claim.sub', '', false);

-- ------------------------------------------------------------------ utilitários (ficam no esquema teste, como os do 20)
create or replace function teste.v21(p boolean, p_msg text) returns void language plpgsql as $$
begin
  if p is distinct from true then raise exception 'FALHOU: %', p_msg; end if;
  raise notice 'ok: %', p_msg;
end $$;
-- troca o usuário da sessão (o papel continua o mesmo)
create or replace function teste.ent21(p_id text) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform set_config('request.jwt.claim.sub', coalesce((select s.auth_user_id::text from public.dfp_servidores s where s.id = p_id), ''), false);
end $$;
-- a chamada TEM de falhar com o SQLSTATE e o trecho de mensagem esperados
create or replace function teste.falha21(p_sql text, p_estado text, p_contem text, p_msg text) returns void language plpgsql as $$
declare st text; m text;
begin
  begin
    execute p_sql;
  exception when others then
    get stacked diagnostics st = returned_sqlstate, m = message_text;
    if st is distinct from p_estado or position(lower(p_contem) in lower(m)) = 0 then
      raise exception 'FALHOU: % — erro inesperado [%] %', p_msg, st, m;
    end if;
    raise notice 'ok: % [% %]', p_msg, st, left(m, 70);
    return;
  end;
  raise exception 'FALHOU: % — deveria ter sido recusado: %', p_msg, p_sql;
end $$;
-- elos e hashes da cadeia de um município a partir de um ponto (0 = íntegro)
create or replace function teste.cadeia21(p_tenant text, p_desde_seq bigint) returns integer language plpgsql security definer set search_path = '' as $$
declare r public.dfp_auditoria; v_prev text; n integer := 0;
begin
  select a.hash into v_prev from public.dfp_auditoria a where a.tenant_id = p_tenant and a.seq_cadeia > 0 and a.seq_cadeia <= p_desde_seq
   order by a.seq_cadeia desc limit 1;
  for r in select * from public.dfp_auditoria a where a.tenant_id = p_tenant and a.seq_cadeia > p_desde_seq order by a.seq_cadeia loop
    if r.hash_anterior is distinct from v_prev or r.hash <> app.auditoria_hash(r) then n := n + 1; end if;
    v_prev := r.hash;
  end loop;
  return n;
end $$;
create or replace function teste.doc21(p_tenant text) returns table (id text) language sql security definer set search_path = '' as $$
  select d.id from public.dfp_documentos d where d.tenant_id = p_tenant order by d.id limit 1 $$;
create or replace function teste.erros21() returns setof public.dfp_erros_cliente language sql security definer set search_path = '' as $$
  select * from public.dfp_erros_cliente $$;
grant execute on function teste.v21(boolean, text), teste.ent21(text), teste.falha21(text, text, text, text), teste.erros21(), teste.doc21(text)
  to authenticated, service_role, anon;
grant usage on schema teste to service_role;

-- =====================================================================================================================
-- PARTE 1 — transação desfeita
-- =====================================================================================================================
begin;
create temp table t21_ini as select (select max(id) from public.dfp_auditoria) as id_max,
  (select max(seq_cadeia) from public.dfp_auditoria where tenant_id = 'manaus-am') as seq_m,
  (select max(seq_cadeia) from public.dfp_auditoria where tenant_id = 'niteroi-rj') as seq_n;
grant select on t21_ini to authenticated;

-- ------------------------------------------------------------------ A. APP-CONF-1 (servidor)
-- ficha antiga (carga da v1 / dado legado) com fiscal e coordenação que não estão no cadastro
insert into public.dfp_demandas (id, tenant_id, status, fiscal_id, coordenacao, razao_social, payload)
values ('t21_legado', 'niteroi-rj', 'Em atendimento', 'u_legado_v1', 'Coordenação Antiga', 'Loja Legada',
        '{"id":"t21_legado","fiscalId":"u_legado_v1","coord":"Coordenação Antiga","razaoSocial":"Loja Legada","status":"Em atendimento"}'),
       ('t21_redist', 'niteroi-rj', 'Cadastrada', 'u_fa', 'Licenciamento', 'Loja Redistribuir',
        '{"id":"t21_redist","fiscalId":"u_fa","coord":"Licenciamento","razaoSocial":"Loja Redistribuir","status":"Cadastrada"}');

set role authenticated;
-- chefia de Manaus sincroniza no mesmo aparelho a ficha pendente de um fiscal de Niterói (cenário do APP-CONF-1)
select teste.ent21('m_admin');
select teste.falha21($q$select public.dfp_salvar_demanda('{"id":"t21_conf1","fiscalId":"u_fa","coord":"Licenciamento","razaoSocial":"Padaria Sigilosa Ficticia Ltda","cnpj":"12.ABC.345/01DE-35","status":"Cadastrada"}'::jsonb)$q$,
  '22023', 'não pertence ao seu município', 'APP-CONF-1: chefia de Manaus não grava ficha com fiscal de Niterói');
select teste.falha21($q$select public.dfp_salvar_demanda('{"id":"t21_conf1b","fiscalId":"u_fa","coord":"Geral","razaoSocial":"X","status":"Cadastrada"}'::jsonb)$q$,
  '22023', 'não pertence ao seu município', 'fiscal de Niterói recusado mesmo com coordenação válida em Manaus');
select teste.falha21($q$select public.dfp_salvar_demanda('{"id":"t21_inex","fiscalId":"u_nao_existe","razaoSocial":"X","status":"Cadastrada"}'::jsonb)$q$,
  '22023', 'não pertence ao seu município', 'fiscal inexistente: mesma resposta que o de outro município (não revela o que existe lá)');
select teste.falha21($q$select public.dfp_salvar_demanda('{"id":"t21_coord","fiscalId":"m_fis","coord":"Licenciamento","razaoSocial":"X","status":"Cadastrada"}'::jsonb)$q$,
  '22023', 'coordenação "Licenciamento" não está cadastrada no seu município', 'coordenação de outro município é recusada');
select teste.falha21($q$select public.dfp_salvar_demanda('{"id":"t21_autor","fiscalId":"m_fis","coord":"Geral","criadoPor":"u_fa","razaoSocial":"X","status":"Cadastrada"}'::jsonb)$q$,
  '22023', 'autor indicado na ficha não pertence', 'autor (criadoPor) de outro município é recusado');
select teste.falha21($q$select public.dfp_salvar_demanda('{"id":"t21_autor2","fiscalId":"m_fis","coord":"Geral","criado_por":"u_coord","razaoSocial":"X","status":"Cadastrada"}'::jsonb)$q$,
  '22023', 'autor indicado na ficha não pertence', 'autor (criado_por) de outro município é recusado');
do $$ declare r jsonb; begin
  r := public.dfp_salvar_demanda('{"id":"t21_ok_m","fiscalId":"m_fis","coord":"Geral","criadoPor":"m_admin","razaoSocial":"Loja de Manaus","status":"Cadastrada"}'::jsonb);
  perform teste.v21(r->>'status' = 'ok' and r->'demanda'->>'fiscalId' = 'm_fis' and r->'demanda'->>'coord' = 'Geral',
    'mesmo município: fiscal, coordenação (do servidor) e autor de Manaus são aceitos');
  r := public.dfp_salvar_demanda('{"id":"t21_ok_m2","fiscalId":"m_fis","razaoSocial":"Loja de Manaus 2","status":"Cadastrada"}'::jsonb);
  perform teste.v21(r->>'status' = 'ok' and r->'demanda'->>'coord' = 'Geral', 'sem coordenação no payload: vem a do fiscal (mesmo município)');
  r := public.dfp_salvar_demanda('{"id":"t21_fila_m","fiscalId":"","razaoSocial":"Loja na fila geral","status":"Cadastrada"}'::jsonb);
  perform teste.v21(r->>'status' = 'ok' and coalesce(r->'demanda'->>'fiscalId', '') = '', 'fila geral (sem fiscal) continua aceita');
end $$;
reset role;
do $$ begin
  perform teste.v21(not exists (select 1 from public.dfp_demandas where id in ('t21_conf1', 't21_inex', 't21_coord', 't21_autor', 't21_autor2'))
    and not exists (select 1 from public.dfp_demandas where tenant_id = 'manaus-am' and (fiscal_id like 'u\_%' or coordenacao = 'Licenciamento'))
    and not exists (select 1 from public.dfp_auditoria where tenant_id = 'manaus-am' and entidade_id in ('t21_conf1', 't21_inex', 't21_coord', 't21_autor')),
    'nada das tentativas recusadas foi gravado (nem ficha, nem auditoria) em Manaus');
end $$;

set role authenticated;
select teste.ent21('u_coord');
do $$ declare r jsonb; begin
  r := public.dfp_salvar_demanda('{"id":"t21_ok_n","fiscalId":"u_fa","coord":"Licenciamento","razaoSocial":"Loja de Niterói","status":"Cadastrada"}'::jsonb);
  perform teste.v21(r->>'status' = 'ok', 'Niterói: coordenador cria ficha para fiscal e coordenação do próprio município');
  r := public.dfp_salvar_demanda('{"id":"t21_ok_n2","fiscalId":"u_fb","coord":"Publicidade","razaoSocial":"Loja de Niterói 2","status":"Cadastrada"}'::jsonb);
  perform teste.v21(r->>'status' = 'ok' and r->'demanda'->>'fiscalId' = 'u_fb', 'mesmo município, outra coordenação cadastrada: aceito (regra da chefia inalterada)');
end $$;
select teste.falha21($q$select public.dfp_salvar_demanda('{"id":"t21_redist","fiscalId":"m_fis","razaoSocial":"Loja Redistribuir","status":"Cadastrada"}'::jsonb, 1)$q$,
  '22023', 'não pertence ao seu município', 'redistribuição de ficha existente para fiscal de Manaus é recusada');
select teste.falha21($q$select public.dfp_salvar_demanda('{"id":"t21_redist","coord":"Coordenação Inventada","razaoSocial":"Loja Redistribuir","status":"Cadastrada"}'::jsonb, 1)$q$,
  '22023', 'não está cadastrada', 'troca para coordenação inexistente no município é recusada');
select teste.ent21('u_admin');
do $$ declare r jsonb; begin
  r := public.dfp_salvar_demanda('{"id":"t21_legado","razaoSocial":"Loja Legada (editada)","status":"Em atendimento"}'::jsonb, 1);
  perform teste.v21(r->>'status' = 'ok' and r->'demanda'->>'fiscalId' = 'u_legado_v1' and r->'demanda'->>'coord' = 'Coordenação Antiga',
    'ficha antiga com fiscal/coordenação fora do cadastro continua editável (o que não muda não é reconferido)');
end $$;
select teste.ent21('u_fa');
do $$ declare r jsonb; begin
  r := public.dfp_salvar_demanda('{"id":"t21_oficio","razaoSocial":"Ficha de ofício","status":"Em atendimento"}'::jsonb);
  perform teste.v21(r->>'status' = 'ok' and r->'demanda'->>'fiscalId' = 'u_fa' and r->'demanda'->>'coord' = 'Licenciamento',
    'fiscal cria ficha de ofício como antes (fiscal e coordenação dele)');
end $$;
select teste.falha21($q$select public.dfp_salvar_demanda('{"id":"t21_oficio2","fiscalId":"u_fb","razaoSocial":"X"}'::jsonb)$q$,
  '42501', 'demandas próprias', 'fiscal continua sem poder criar ficha para outro fiscal');
-- levantamento das outras RPCs: apreensão e lacre não referenciam ficha/documento de outro município
select teste.ent21('m_admin');
select teste.falha21($q$select public.dfp_apreensao_registrar('{"deposito":"Depósito de Manaus","itens":[{"descricao":"Mesa","quantidade":1}],"demanda_id":"t21_redist"}'::jsonb)$q$,
  '22023', 'ficha indicada não pertence ao seu município', 'apreensão de Manaus não referencia ficha de Niterói');
select teste.falha21(format($q$select public.dfp_apreensao_registrar('{"deposito":"Depósito de Manaus","itens":[{"descricao":"Mesa","quantidade":1}],"documento_id":"%s"}'::jsonb)$q$,
  (select id from teste.doc21('niteroi-rj'))), '22023', 'documento indicado não pertence ao seu município', 'apreensão de Manaus não referencia documento de Niterói');
select teste.falha21($q$select public.dfp_lacre_registrar('{"numero":"LT21-1","tipo":"EMBARGO","demanda_id":"t21_redist"}'::jsonb)$q$,
  '22023', 'ficha indicada não pertence ao seu município', 'lacre de Manaus não referencia ficha de Niterói');
do $$ declare r jsonb; begin
  r := public.dfp_apreensao_registrar('{"deposito":"Depósito de Manaus","itens":[{"descricao":"Mesa","quantidade":1}],"demanda_id":"t21_ok_m"}'::jsonb);
  perform teste.v21(r ? 'numero', 'apreensão com ficha do próprio município: aceita');
  r := public.dfp_apreensao_registrar('{"deposito":"Depósito de Manaus","itens":[{"descricao":"Cadeira","quantidade":2}],"demanda_id":"t21_ainda_nao_sincronizada"}'::jsonb);
  perform teste.v21(r ? 'numero', 'apreensão de ficha ainda não sincronizada (id que não existe em lugar nenhum): aceita, como antes');
end $$;
reset role;
do $$ begin
  perform teste.v21((select fiscal_id from public.dfp_demandas where id = 't21_redist') = 'u_fa'
    and (select coordenacao from public.dfp_demandas where id = 't21_redist') = 'Licenciamento'
    and (select versao from public.dfp_demandas where id = 't21_redist') = 1, 'ficha recusada na redistribuição ficou como estava');
  perform teste.v21(has_function_privilege('authenticated', 'app.servidor_do_meu_municipio(text)', 'execute')
    and not has_function_privilege('anon', 'app.servidor_do_meu_municipio(text)', 'execute')
    and not has_function_privilege('anon', 'public.dfp_salvar_demanda(jsonb, integer)', 'execute')
    and (select prosecdef from pg_proc where oid = 'public.dfp_salvar_demanda(jsonb, integer)'::regprocedure) = false,
    'dfp_salvar_demanda segue security invoker (RLS); auxiliares só para usuários logados');
end $$;

-- ------------------------------------------------------------------ B. SRV-1 (índice)
do $$ begin
  perform teste.v21(exists (select 1 from pg_indexes where schemaname = 'public' and tablename = 'dfp_documentos' and indexname = 'dfp_documentos_demanda_idx'
                              and indexdef like '%(demanda_id) WHERE (demanda_id IS NOT NULL)%'),
    'SRV-1: índice dfp_documentos(demanda_id) presente (painel do gestor: > 60 s → < 1 s com 160 mil documentos; ver relatório)');
end $$;

-- ------------------------------------------------------------------ C. SRV-2 na transação
do $$ begin
  perform teste.v21((select count(*) from public.dfp_auditoria a, t21_ini i where a.id > i.id_max) >= 8
    and not exists (select 1 from public.dfp_auditoria a, t21_ini i where a.id > i.id_max and (a.seq_cadeia <> 0 or a.hash <> '' or a.hash_anterior is not null))
    and not exists (select 1 from public.dfp_auditoria a where a.entidade_id like 't21\_%' and (a.seq_cadeia <> 0 or a.hash <> '' or a.hash_anterior is not null)),
    'SRV-2: eventos gravados nesta transação ficam pendentes (sem elo) até o commit — nenhuma trava da cadeia no meio do negócio');
  perform teste.v21(not exists (select 1 from pg_locks l, (values ('manaus-am'), ('niteroi-rj')) t(x)
                               where l.locktype = 'advisory' and l.pid = pg_backend_pid() and l.objsubid = 1
                                 and l.classid::text::bigint = ((hashtext('dfp_auditoria:' || t.x)::bigint >> 32) & 4294967295)
                                 and l.objid::text::bigint = (hashtext('dfp_auditoria:' || t.x)::bigint & 4294967295)),
    'SRV-2: a transação que já auditou várias fichas não segura trava consultiva da cadeia');
end $$;
set role authenticated;
select teste.ent21('m_admin');
do $$ declare r jsonb; begin
  r := public.dfp_verificar_cadeia_auditoria();
  perform teste.v21(r->>'status' = 'integra' and (r->>'pendentes_desta_transacao')::int >= 3,
    'verificação (Manaus): cadeia íntegra; os eventos pendentes DESTA transação são ignorados e contados (' || r::text || ')');
end $$;
reset role;
-- imutabilidade: nada muda fora do preenchimento único do elo, nem com a marca de sessão
select teste.falha21($q$update public.dfp_auditoria set detalhes = '{"x":1}' where entidade_id = 't21_ok_m'$q$, '42501', 'append-only', 'evento pendente não pode ser alterado');
select set_config('dfp.auditoria_encadeando', 'sim', true);
select teste.falha21($q$update public.dfp_auditoria set detalhes = '{"x":1}' where entidade_id = 't21_ok_m'$q$,
  '42501', 'append-only', 'nem com a marca de encadeamento: mudar outra coluna do evento pendente é proibido');
select teste.falha21($q$update public.dfp_auditoria set hash = repeat('a', 64), seq_cadeia = seq_cadeia + 1 where id = (select min(id) from public.dfp_auditoria where tenant_id = 'manaus-am')$q$,
  '42501', 'append-only', 'evento já encadeado não pode ser reescrito, nem com a marca de encadeamento');
select teste.falha21($q$delete from public.dfp_auditoria where entidade_id = 't21_ok_m'$q$, '42501', 'append-only', 'evento não pode ser apagado');
select set_config('dfp.auditoria_encadeando', '', true);
-- quem insere não escolhe o elo
insert into public.dfp_auditoria (tenant_id, acao, entidade_tipo, entidade_id, seq_cadeia, hash_anterior, hash)
values ('manaus-am', 'TESTE_ELO_FORJADO', 'teste', 't21_forjado', 999999999, 'forjado', repeat('f', 64));
do $$ begin
  perform teste.v21((select seq_cadeia = 0 and hash = '' and hash_anterior is null from public.dfp_auditoria where entidade_id = 't21_forjado'),
    'elo enviado por quem insere é ignorado (o evento entra pendente)');
end $$;
-- encadear agora (o que o commit faz): liga ao último elo confirmado, na ordem de gravação, com a mesma fórmula de hash
set constraints public.dfp_auditoria_encadear_commit immediate;
do $$ begin
  perform teste.v21(not exists (select 1 from public.dfp_auditoria where seq_cadeia = 0 or hash = ''),
    'SET CONSTRAINTS IMMEDIATE: todos os eventos pendentes recebem elo');
  perform teste.v21(teste.cadeia21('manaus-am', (select seq_m from t21_ini)) = 0 and teste.cadeia21('niteroi-rj', (select seq_n from t21_ini)) = 0,
    'elos novos ligados ao último elo confirmado de cada município; hash confere (app.auditoria_hash)');
  perform teste.v21((select bool_and(ordem_id = ordem_seq) from (
      select row_number() over (order by a.id) as ordem_id, row_number() over (order by a.seq_cadeia) as ordem_seq
        from public.dfp_auditoria a, t21_ini i where a.id > i.id_max and a.tenant_id = 'manaus-am') x),
    'eventos de uma transação entram na cadeia na ordem em que foram gravados');
end $$;
set constraints public.dfp_auditoria_encadear_commit deferred;
set role authenticated;
select teste.ent21('m_admin');
do $$ declare r jsonb; begin
  r := public.dfp_verificar_cadeia_auditoria();
  perform teste.v21(r->>'status' = 'integra' and not (r ? 'pendentes_desta_transacao'), 'verificação (Manaus) depois do encadeamento: íntegra, sem pendentes');
end $$;
reset role;

-- ------------------------------------------------------------------ D. Telemetria de erros do cliente
do $$ begin
  perform teste.v21((select relrowsecurity from pg_class where oid = 'public.dfp_erros_cliente'::regclass)
    and not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'dfp_erros_cliente')
    and not has_table_privilege('authenticated', 'public.dfp_erros_cliente', 'select')
    and not has_table_privilege('authenticated', 'public.dfp_erros_cliente', 'insert')
    and not has_table_privilege('authenticated', 'public.dfp_erros_cliente', 'update')
    and not has_table_privilege('authenticated', 'public.dfp_erros_cliente', 'delete')
    and not has_table_privilege('anon', 'public.dfp_erros_cliente', 'select')
    and not has_table_privilege('anon', 'public.dfp_erros_cliente', 'insert')
    and not has_sequence_privilege('authenticated', pg_get_serial_sequence('public.dfp_erros_cliente', 'id'), 'usage'),
    'telemetria: RLS ligada, sem política e sem privilégio de tabela/sequência para authenticated e anon');
  perform teste.v21(has_function_privilege('authenticated', 'public.dfp_registrar_erro_cliente(jsonb)', 'execute')
    and has_function_privilege('authenticated', 'public.dfp_admin_erros_cliente(integer)', 'execute')
    and not has_function_privilege('anon', 'public.dfp_registrar_erro_cliente(jsonb)', 'execute')
    and not has_function_privilege('anon', 'public.dfp_admin_erros_cliente(integer)', 'execute')
    and not has_function_privilege('authenticated', 'public.dfp_srv_erros_cliente_expurgar()', 'execute')
    and has_function_privilege('service_role', 'public.dfp_srv_erros_cliente_expurgar()', 'execute')
    and not has_function_privilege('authenticated', 'app.erro_cliente_sanear(text, integer)', 'execute')
    and exists (select 1 from pg_trigger where tgrelid = 'public.dfp_erros_cliente'::regclass and tgname = 'zz_trava_sandbox'),
    'telemetria: RPCs para usuários logados (anon não), expurgo só para service_role; trava do sandbox na tabela');
end $$;
set role anon;
select teste.falha21($q$select public.dfp_registrar_erro_cliente('{"mensagem":"x"}'::jsonb)$q$, '42501', 'permission denied', 'anon não registra erro');
select teste.falha21($q$select public.dfp_admin_erros_cliente(7)$q$, '42501', 'permission denied', 'anon não lê o painel');
select teste.falha21($q$select * from public.dfp_erros_cliente$q$, '42501', 'permission denied', 'anon não lê a tabela');
reset role;

set role authenticated;
select teste.ent21('u_fa');
select teste.falha21($q$select * from public.dfp_erros_cliente$q$, '42501', 'permission denied', 'usuário logado não lê a tabela direto');
select teste.falha21($q$insert into public.dfp_erros_cliente (tenant_id, ocorrido_em, hash) values ('niteroi-rj', now(), repeat('a', 64))$q$, '42501', 'permission denied',
  'usuário logado não grava na tabela direto');
do $$ declare r jsonb; e public.dfp_erros_cliente; v_tudo text; begin
  r := public.dfp_registrar_erro_cliente(jsonb_build_object(
    'versao_app', '2.14.1', 'tela', 'Minhas demandas?id=d_123&token=abc#importar=XYZ', 'codigo', 'TypeError',
    'mensagem', 'Falha ao gravar a ficha de JOAO (CPF 529.982.247-25, 52998224725) e-mail fulano.silva@gmail.com tel (21) 99876-5432 ' ||
                'CNPJ 12.ABC.345/01DE-35 e 12ABC34501DE35 token=SEGREDO123 Bearer abcdefghijk123456 jwt eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjMifQ.c2lnbmF0dXJh ' ||
                'url https://dfp.exemplo.gov.br/app/?token=SEGREDO456&cpf=52998224725#importar=XYZ987',
    'pilha', E'TypeError: Cannot read properties of undefined\n    at salvar (https://dfp.exemplo.gov.br/index.html?v=2.14.1:15441:23)\n    at https://dfp.exemplo.gov.br/index.html:9764:5',
    'user_agent', 'Mozilla/5.0 (Linux; Android 14; SM-S918B) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.6778.135 Mobile Safari/537.36',
    'ocorrido_em', to_char(now() - interval '2 hours', 'YYYY-MM-DD"T"HH24:MI:SS.MSOF'),
    'tenant_id', 'manaus-am', 'servidor_id', 'm_fis', 'conteudo_ficha', 'relato completo do contribuinte'));
  perform teste.v21(r = '{"ok": true}'::jsonb, 'registro devolve exatamente {"ok": true}');
  select * into e from teste.erros21() x where x.codigo = 'TypeError' order by x.id desc limit 1;
  v_tudo := e.mensagem || ' ' || e.pilha || ' ' || e.tela || ' ' || e.user_agent;
  perform teste.v21(e.tenant_id = 'niteroi-rj' and e.servidor_id = 'u_fa', 'município e servidor vêm da sessão (os do payload são ignorados)');
  perform teste.v21(v_tudo !~ '529\.?982\.?247-?25|52998224725' and e.mensagem like '%[cpf]%', 'CPF (com e sem máscara) mascarado');
  perform teste.v21(v_tudo !~ 'fulano|gmail' and e.mensagem like '%[email]%', 'e-mail mascarado');
  perform teste.v21(v_tudo !~ '99876|5432' and e.mensagem like '%[telefone]%', 'telefone mascarado');
  perform teste.v21(v_tudo !~ '12\.?ABC\.?345|01DE' and e.mensagem like '%[cnpj]%', 'CNPJ alfanumérico (com e sem máscara) mascarado');
  perform teste.v21(v_tudo !~ 'SEGREDO|XYZ|abcdefghijk|eyJhbGciOiJ|c2lnbmF0dXJh', 'tokens, Bearer, JWT, query string e fragmento da URL mascarados');
  perform teste.v21(e.pilha like '%index.html?[...]:15441:23%' and e.pilha like '%index.html:9764:5%', 'pilha mantém arquivo:linha:coluna');
  perform teste.v21(e.tela = 'Minhas demandas', 'tela sem query string nem fragmento');
  perform teste.v21(e.user_agent = 'Chrome 131 / Android', 'navegador resumido (sem modelo do aparelho nem versão completa): ' || e.user_agent);
  perform teste.v21(e.versao_app = '2.14.1' and e.ocorrido_em between now() - interval '2 hours 1 minute' and now() - interval '1 hour 59 minutes'
    and e.recebido_em = now() and e.hash ~ '^[0-9a-f]{64}$', 'versão, hora do aparelho (plausível) e hash gravados');
  perform teste.v21(v_tudo !~ 'relato completo' and to_jsonb(e)::text !~ 'manaus|m_fis|conteudo', 'chaves fora do contrato nunca são gravadas');
end $$;
-- limites
select teste.falha21($q$select public.dfp_registrar_erro_cliente(jsonb_build_object('mensagem', repeat('x', 20000)))$q$, '22023', 'grande demais', 'registro > 16 KB recusado');
select teste.falha21($q$select public.dfp_registrar_erro_cliente('["x"]'::jsonb)$q$, '22023', 'esperado um objeto', 'registro que não é objeto recusado');
select teste.falha21($q$select public.dfp_registrar_erro_cliente('{"tela":"Fila"}'::jsonb)$q$, '22023', 'mensagem ou o código', 'registro sem mensagem nem código recusado');
do $$ declare e public.dfp_erros_cliente; begin
  perform public.dfp_registrar_erro_cliente(jsonb_build_object('codigo', 'LIMITE', 'mensagem', repeat('m', 5000), 'pilha', repeat('p', 9000),
    'tela', repeat('t', 500), 'versao_app', repeat('9', 100), 'ocorrido_em', '2031-01-01T00:00:00Z'));
  select * into e from teste.erros21() x where x.codigo = 'LIMITE';
  perform teste.v21(length(e.mensagem) = 300 and length(e.pilha) = 2000 and length(e.tela) = 60 and length(e.versao_app) = 30,
    'mensagem ≤ 300, pilha ≤ 2000, tela ≤ 60 e versão ≤ 30 (cortados)');
  perform teste.v21(e.ocorrido_em = now(), 'hora do aparelho no futuro é trocada pela do servidor');
  perform public.dfp_registrar_erro_cliente('{"codigo":"DATA_RUIM","mensagem":"x","ocorrido_em":"2026-99-99"}'::jsonb);
  perform public.dfp_registrar_erro_cliente(jsonb_build_object('codigo', 'DATA_VELHA', 'mensagem', 'x', 'ocorrido_em', (now() - interval '45 days')::text));
  perform teste.v21((select bool_and(x.ocorrido_em = now()) from teste.erros21() x where x.codigo in ('DATA_RUIM', 'DATA_VELHA')),
    'hora inválida ou de mais de 30 dias é trocada pela do servidor');
end $$;
-- agrupamento: a mesma falha com números diferentes, de dois fiscais
do $$ begin
  perform public.dfp_registrar_erro_cliente(jsonb_build_object('versao_app', '2.14.0', 'tela', 'Fila', 'codigo', 'SYNC_500',
    'mensagem', 'Falha ao sincronizar a ficha 123', 'pilha', E'Error: x\n    at sync (https://h/index.html:100:1)', 'ocorrido_em', (now() - interval '3 hours')::text));
  perform public.dfp_registrar_erro_cliente(jsonb_build_object('versao_app', '2.14.1', 'tela', 'Fila', 'codigo', 'SYNC_500',
    'mensagem', 'Falha ao sincronizar a ficha 456', 'pilha', E'Error: x\n    at sync (https://h/index.html:120:9)', 'ocorrido_em', (now() - interval '1 hour')::text));
end $$;
select teste.ent21('u_fc');
do $$ begin
  perform public.dfp_registrar_erro_cliente(jsonb_build_object('versao_app', '2.14.0', 'tela', 'Fila', 'codigo', 'SYNC_500',
    'mensagem', 'Falha ao sincronizar a ficha 789', 'pilha', E'Error: x\n    at sync (https://h/index.html:100:1)', 'ocorrido_em', (now() - interval '2 hours')::text));
  perform public.dfp_registrar_erro_cliente('{"tela":"Fila","codigo":"OUTRO","mensagem":"Outra falha"}'::jsonb);
end $$;
-- taxa: 70 envios do mesmo servidor numa hora → 60 gravados, todos respondem ok
select teste.ent21('u_fb');
do $$ declare k integer; r jsonb; v_ok integer := 0; begin
  for k in 1..70 loop
    r := public.dfp_registrar_erro_cliente(jsonb_build_object('codigo', 'RAJADA', 'mensagem', 'erro em rajada ' || k));
    if r = '{"ok": true}'::jsonb then v_ok := v_ok + 1; end if;
  end loop;
  perform teste.v21(v_ok = 70 and (select count(*) from teste.erros21() x where x.servidor_id = 'u_fb') = 60,
    'limite de 60 registros por servidor por hora (os 10 excedentes descartados, resposta ok)');
end $$;
-- Manaus
select teste.ent21('m_fis');
select public.dfp_registrar_erro_cliente('{"tela":"Mapa","codigo":"MANAUS_ERRO","mensagem":"Falha só de Manaus"}'::jsonb) is not null;
-- sandbox: nada gravado
select teste.ent21('u_sandbox_mplaranja');
do $$ begin
  perform teste.v21(public.dfp_registrar_erro_cliente('{"codigo":"SANDBOX","mensagem":"erro no sandbox"}'::jsonb) = '{"ok": true}'::jsonb
    and not exists (select 1 from teste.erros21() x where x.codigo = 'SANDBOX'), 'usuário do ambiente de testes (sandbox): responde ok e nada é gravado');
end $$;
-- painel do admin
reset role;
select set_config('request.jwt.claim.sub', '', false);
insert into public.dfp_erros_cliente (tenant_id, servidor_id, codigo, mensagem, ocorrido_em, recebido_em, hash) values
  ('niteroi-rj', 'u_fa', 'ANTIGO_20D', 'erro de 20 dias', now() - interval '20 days', now() - interval '20 days', app.sha256_hex('t21_antigo_20d'));
set role authenticated;
select teste.ent21('u_admin');
do $$ declare r jsonb; i jsonb; begin
  r := public.dfp_admin_erros_cliente();
  perform teste.v21(jsonb_typeof(r->'itens') = 'array' and (select array_agg(k order by k) from jsonb_object_keys(r) k) = array['itens'],
    'painel: devolve {itens: [...]}');
  select x into i from jsonb_array_elements(r->'itens') x where x->>'codigo' = 'SYNC_500';
  perform teste.v21((select array_agg(k order by k) from jsonb_object_keys(i) k)
                    = array['codigo', 'hash', 'mensagem', 'ocorrencias', 'primeiro_em', 'servidores', 'tela', 'ultimo_em', 'versao_app'],
    'item do painel com exatamente as chaves do contrato');
  perform teste.v21((i->>'ocorrencias')::int = 3 and (i->>'servidores')::int = 2 and i->>'versao_app' = '2.14.1'
    and i->>'mensagem' = 'Falha ao sincronizar a ficha 456' and i->>'tela' = 'Fila'
    and (i->>'primeiro_em')::timestamptz < (i->>'ultimo_em')::timestamptz,
    'agrupamento por hash: mesma falha com números diferentes = 1 item (3 ocorrências, 2 servidores, versão e mensagem mais recentes)');
  perform teste.v21((select (x->>'ocorrencias')::int from jsonb_array_elements(r->'itens') x where x->>'codigo' = 'RAJADA') = 60
    and (select (x->>'servidores')::int from jsonb_array_elements(r->'itens') x where x->>'codigo' = 'RAJADA') = 1,
    'rajada (números diferentes na mensagem) agrupada num item: 60 ocorrências de 1 servidor');
  perform teste.v21(not exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'codigo' in ('MANAUS_ERRO', 'ANTIGO_20D')),
    'admin de Niterói não vê erro de Manaus; janela padrão de 7 dias não traz o de 20 dias');
  r := public.dfp_admin_erros_cliente(30);
  perform teste.v21(exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'codigo' = 'ANTIGO_20D'), 'p_dias = 30 traz o de 20 dias');
  r := public.dfp_admin_erros_cliente(100000);
  perform teste.v21(jsonb_typeof(r->'itens') = 'array', 'p_dias fora da faixa é limitado (1 a 90)');
end $$;
select teste.ent21('m_admin');
do $$ declare r jsonb := public.dfp_admin_erros_cliente(7); begin
  perform teste.v21(jsonb_array_length(r->'itens') = 1 and r->'itens'->0->>'codigo' = 'MANAUS_ERRO', 'admin de Manaus vê só os erros de Manaus');
end $$;
select teste.ent21('u_coord');
select teste.falha21($q$select public.dfp_admin_erros_cliente(7)$q$, '42501', 'apenas o administrador', 'coordenador não vê o painel de erros');
select teste.ent21('u_fa');
select teste.falha21($q$select public.dfp_admin_erros_cliente(7)$q$, '42501', 'apenas o administrador', 'fiscal não vê o painel de erros');
reset role;
insert into public.platform_admins (user_id) values (:'uid_plat') on conflict do nothing;
select set_config('request.jwt.claim.sub', :'uid_plat', false);
set role authenticated;
do $$ declare r jsonb := public.dfp_admin_erros_cliente(7); begin
  perform teste.v21(exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'codigo' = 'MANAUS_ERRO')
    and exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'codigo' = 'SYNC_500')
    and r::text !~ '(niteroi-rj|manaus-am|u_fa|m_fis)', 'administrador da plataforma: todos os municípios agrupados, sem identificar município nem servidor');
end $$;
reset role;
select set_config('request.jwt.claim.sub', '', false);
-- expurgo de 90 dias: no próprio registro (sem agendador) e pela função do agendador
insert into public.dfp_erros_cliente (tenant_id, servidor_id, codigo, mensagem, ocorrido_em, recebido_em, hash) values
  ('niteroi-rj', 'u_fc', 'VELHO_91D', 'erro de 91 dias', now() - interval '91 days', now() - interval '91 days', app.sha256_hex('t21_91')),
  ('manaus-am', 'm_fis', 'VELHO_91D_M', 'erro de 91 dias', now() - interval '91 days', now() - interval '91 days', app.sha256_hex('t21_91m')),
  ('niteroi-rj', 'u_fc', 'VELHO_89D', 'erro de 89 dias', now() - interval '89 days', now() - interval '89 days', app.sha256_hex('t21_89'));
set role authenticated;
select teste.ent21('u_coord');
select public.dfp_registrar_erro_cliente('{"codigo":"GATILHO_EXPURGO","mensagem":"x"}'::jsonb) is not null;
reset role;
select set_config('request.jwt.claim.sub', '', false);
do $$ begin
  perform teste.v21(not exists (select 1 from public.dfp_erros_cliente where codigo like 'VELHO\_91D%')
    and exists (select 1 from public.dfp_erros_cliente where codigo = 'VELHO_89D'),
    'expurgo automático: o registro de um erro apaga os de mais de 90 dias (de qualquer município) e mantém os de 89');
end $$;
insert into public.dfp_erros_cliente (tenant_id, servidor_id, codigo, mensagem, ocorrido_em, recebido_em, hash) values
  ('niteroi-rj', 'u_fc', 'VELHO_120D', 'erro de 120 dias', now() - interval '120 days', now() - interval '120 days', app.sha256_hex('t21_120'));
set role service_role;
do $$ declare r jsonb := public.dfp_srv_erros_cliente_expurgar(); begin
  perform teste.v21((r->>'removidos')::int = 1 and exists (select 1 from teste.erros21() x where x.codigo = 'VELHO_89D'),
    'dfp_srv_erros_cliente_expurgar (agendador): remove só o que passou de 90 dias');
end $$;
reset role;

-- ------------------------------------------------------------------ E. migração reaplicada 2x com dados
create temp table t21_antes as
select (select count(*) from public.dfp_erros_cliente) e, (select count(*) from public.dfp_demandas) d, (select count(*) from public.dfp_auditoria) a,
       (select count(*) from pg_trigger where tgrelid = 'public.dfp_auditoria'::regclass) g,
       (select count(*) from pg_indexes where tablename = 'dfp_documentos') i;
-- evento pendente nesta transação: a reaplicação não pode esbarrar em "pending trigger events"
insert into public.dfp_auditoria (tenant_id, acao, entidade_tipo, entidade_id) values ('manaus-am', 'TESTE_REAPLICAR', 'teste', 't21_reaplicar');
select set_config('request.jwt.claim.sub', '', false);
set client_min_messages = warning;
\ir ../migrations/20261215000100_correcoes_urgentes.sql
\ir ../migrations/20261215000100_correcoes_urgentes.sql
reset client_min_messages;
do $$ begin
  perform teste.v21((select (e, d, a, g, i) = ((select count(*) from public.dfp_erros_cliente), (select count(*) from public.dfp_demandas),
          (select count(*) from public.dfp_auditoria) - 1, (select count(*) from pg_trigger where tgrelid = 'public.dfp_auditoria'::regclass),
          (select count(*) from pg_indexes where tablename = 'dfp_documentos')) from t21_antes),
    'migração 2.14.1 reaplicada 2x com dados (e com evento de auditoria pendente): nada duplica nem se perde');
end $$;

rollback;
do $$ begin
  if exists (select 1 from public.dfp_demandas where id like 't21\_%') or exists (select 1 from public.dfp_erros_cliente)
     or exists (select 1 from public.dfp_auditoria where entidade_id like 't21\_%')
     or exists (select 1 from public.platform_admins where user_id = '99999999-9999-9999-9999-999999999999') then
    raise exception 'FALHOU: parte 1 do teste 21 deixou dados';
  end if;
  raise notice 'ok: parte 1 do teste 21 desfeita por inteiro (banco devolvido como estava)';
end $$;

-- =====================================================================================================================
-- PARTE 2 — concorrência real (SRV-2): sessões separadas via dblink, com dados confirmados (prefixo t21c_, apagados no fim)
-- =====================================================================================================================
do $$ begin
  if exists (select 1 from pg_extension where extname = 'dblink') then execute 'alter extension dblink set schema teste';
  else create extension dblink schema teste; end if;
end $$;
create or replace function teste.chamar21(p_sql text) returns text language plpgsql as $$
declare r text; st text; msg text;
begin
  perform pg_advisory_xact_lock_shared(hashtext('t21_barreira'));   -- barreira: espera a liberação pela sessão do teste
  execute p_sql into r;
  return 'OK ' || coalesce(left(r, 300), '<null>');
exception when others then
  get stacked diagnostics st = returned_sqlstate, msg = message_text;
  return 'ERRO ' || st || ' ' || left(msg, 300);
end $$;
grant execute on function teste.chamar21(text) to authenticated;
-- N sessões reais (papel authenticated, cada uma como um usuário), liberadas juntas; ms = fim de cada uma (inclui o commit)
create or replace function teste.paralelo21(p jsonb) returns table (i integer, resultado text, ms numeric) language plpgsql as $$
declare k integer; n integer := jsonb_array_length(p); c text; t0 timestamptz; v_fim numeric[]; v_todos boolean; v_res text;
        v_con text := format('dbname=%s user=%s port=%s host=%s', current_database(), current_user, current_setting('port'),
                             coalesce(nullif(split_part(current_setting('unix_socket_directories'), ',', 1), ''), 'localhost'));
begin
  perform teste.dblink_disconnect(x) from unnest(teste.dblink_get_connections()) x where x like 't21w%';
  perform pg_advisory_lock(hashtext('t21_barreira'));
  for k in 0..n-1 loop
    c := 't21w' || k;
    perform teste.dblink_connect(c, v_con);
    perform teste.dblink_exec(c, 'set timezone = ''America/Sao_Paulo''');
    perform teste.dblink_exec(c, 'set role authenticated');
    perform teste.dblink_exec(c, format('set request.jwt.claim.sub = %L', p->k->>'sub'));
    perform teste.dblink_send_query(c, format('select teste.chamar21(%L)', p->k->>'sql'));
  end loop;
  perform pg_sleep(0.3);
  t0 := clock_timestamp();
  perform pg_advisory_unlock(hashtext('t21_barreira'));
  v_fim := array_fill(null::numeric, array[n]);
  loop
    v_todos := true;
    for k in 0..n-1 loop
      if v_fim[k + 1] is null then
        if teste.dblink_is_busy('t21w' || k) = 0 then v_fim[k + 1] := round(extract(epoch from clock_timestamp() - t0) * 1000, 1);
        else v_todos := false; end if;
      end if;
    end loop;
    exit when v_todos or clock_timestamp() - t0 > interval '60 seconds';
    perform pg_sleep(0.005);
  end loop;
  for k in 0..n-1 loop
    c := 't21w' || k;
    v_res := null;
    select r into v_res from teste.dblink_get_result(c, false) as t(r text);
    if v_res is null then v_res := 'ERRO_COMMIT ' || coalesce(teste.dblink_error_message(c), '?'); end if;
    perform teste.dblink_get_result(c, false);
    perform teste.dblink_disconnect(c);
    i := k; resultado := v_res; ms := v_fim[k + 1];
    return next;
  end loop;
end $$;

create temp table t21c_ini as select (select max(seq_cadeia) from public.dfp_auditoria where tenant_id = 'niteroi-rj') as seq_n,
                                     (select max(id) from public.dfp_auditoria) as id_max;
create temp table t21c_res (caso text, rodada integer, i integer, resultado text, ms numeric);
-- C4: 10 rodadas — coordenador redistribui 40 fichas do fiscal A para o fiscal C × fiscal A sincroniza uma delas
insert into public.dfp_demandas (id, tenant_id, fiscal_id, fiscal_email, coordenacao, status, payload)
select 't21c_' || r || '_' || g, 'niteroi-rj', 'u_fa', 'fiscal.a@fazenda.niteroi.rj.gov.br', 'Licenciamento', 'Em atendimento',
       jsonb_build_object('razaoSocial', 'Loja T21C ' || g, 'coord', 'Licenciamento', 'fiscalId', 'u_fa', 'status', 'Em atendimento')
  from generate_series(1, 10) r, generate_series(1, 40) g;
do $$ declare r integer; begin
  for r in 1..10 loop
    insert into t21c_res select 'C4', r, p.* from teste.paralelo21(jsonb_build_array(
      jsonb_build_object('sub', '22222222-2222-2222-2222-222222222222',
        'sql', format('select public.dfp_rebalancear_demandas(%L::text[], %L, %L)::text', array(select 't21c_' || r || '_' || g from generate_series(1, 40) g),
                      'u_fc', 'redistribuição do teste 21 (C4)')),
      jsonb_build_object('sub', '33333333-3333-3333-3333-333333333333',
        'sql', format('select public.dfp_salvar_demanda(%L::jsonb, null)::text',
                      jsonb_build_object('id', 't21c_' || r || '_' || (40 - r), 'razaoSocial', 'Loja T21C editada no aparelho', 'status', 'Em atendimento'))))) p;
  end loop;
end $$;
-- C5a: o coordenador grava uma ficha e a transação dele demora 2 s; um fiscal de OUTRA coordenação grava OUTRA ficha
insert into public.dfp_demandas (id, tenant_id, fiscal_id, fiscal_email, coordenacao, status, payload) values
  ('t21c_c5_coord', 'niteroi-rj', 'u_fa', 'fiscal.a@fazenda.niteroi.rj.gov.br', 'Licenciamento', 'Em atendimento', '{"razaoSocial":"Loja C5 coord","fiscalId":"u_fa","coord":"Licenciamento"}'),
  ('t21c_c5_fb', 'niteroi-rj', 'u_fb', 'fiscal.b@fazenda.niteroi.rj.gov.br', 'Publicidade', 'Em atendimento', '{"razaoSocial":"Loja C5 B","fiscalId":"u_fb","coord":"Publicidade"}');
insert into t21c_res select 'C5a', 1, p.* from teste.paralelo21(jsonb_build_array(
  jsonb_build_object('sub', '22222222-2222-2222-2222-222222222222', 'sql',
    'select (public.dfp_salvar_demanda(''{"id":"t21c_c5_coord","razaoSocial":"Loja C5 coord (chefia)"}''::jsonb, null)->>''status'') || pg_sleep(2)::text'),
  jsonb_build_object('sub', '44444444-4444-4444-4444-444444444444', 'sql',
    'select pg_sleep(0.2)::text || (public.dfp_salvar_demanda(''{"id":"t21c_c5_fb","razaoSocial":"Loja C5 B (fiscal B)"}''::jsonb, null)->>''status'')'))) p;
-- C5b: 20 gravações simultâneas de 20 fichas
insert into public.dfp_demandas (id, tenant_id, fiscal_id, fiscal_email, coordenacao, status, payload)
select 't21c_p_' || g, 'niteroi-rj', 'u_fa', 'fiscal.a@fazenda.niteroi.rj.gov.br', 'Licenciamento', 'Em atendimento', jsonb_build_object('razaoSocial', 'Loja P ' || g)
  from generate_series(1, 20) g;
insert into t21c_res select 'C5b', 1, p.* from teste.paralelo21((select jsonb_agg(jsonb_build_object('sub', '33333333-3333-3333-3333-333333333333',
  'sql', format('select public.dfp_salvar_demanda(%L::jsonb, null)::text', jsonb_build_object('id', 't21c_p_' || g, 'razaoSocial', 'Loja P ' || g || ' editada'))))
  from generate_series(1, 20) g)) p;

do $$
declare v_dl integer; v_outros integer; v_movidas integer;
begin
  select count(*) filter (where resultado like '%40P01%' or resultado ilike '%deadlock%'),
         count(*) filter (where resultado not like 'OK%' and resultado not like '%40P01%')
    into v_dl, v_outros from t21c_res where caso = 'C4';
  perform teste.v21(v_dl = 0, format('SRV-2/C4: 10 rodadas de redistribuição × sincronização sem deadlock (antes: 6 a 7 de 10) — outros erros: %s', v_outros));
  perform teste.v21(v_outros = (select count(*) from t21c_res where caso = 'C4' and resultado like 'ERRO 23505%'),
    'C4: nenhum erro além do já conhecido SRV-3 (ficha transferida antes do envio → 23505)');
  select count(*) into v_movidas from public.dfp_demandas where id like 't21c\_%\_%' and id not like 't21c\_c5%' and id not like 't21c\_p\_%' and fiscal_id = 'u_fc';
  perform teste.v21(v_movidas = 400, format('C4: as 400 fichas foram redistribuídas (%s)', v_movidas));
  perform teste.v21((select ms from t21c_res where caso = 'C5a' and i = 1) < 1000 and (select resultado from t21c_res where caso = 'C5a' and i = 1) like 'OK%ok',
    format('SRV-2/C5a: fiscal de outra coordenação não espera a transação longa da chefia (%s ms; antes: 3.000 ms)', (select ms from t21c_res where caso = 'C5a' and i = 1)));
  perform teste.v21((select count(*) from t21c_res where caso = 'C5b' and resultado like 'OK%') = 20,
    format('C5b: 20 gravações simultâneas, todas ok (última em %s ms)', (select max(ms) from t21c_res where caso = 'C5b')));
  perform teste.v21(not exists (select 1 from public.dfp_auditoria where seq_cadeia = 0 or hash = '')
    and teste.cadeia21('niteroi-rj', (select seq_n from t21c_ini)) = 0
    and (select count(distinct seq_cadeia) = count(*) from public.dfp_auditoria a, t21c_ini i where a.id > i.id_max),
    format('SRV-2: cadeia íntegra depois da concorrência (%s eventos novos encadeados, elos e hashes conferidos)',
           (select count(*) from public.dfp_auditoria a, t21c_ini i where a.id > i.id_max)));
  perform teste.v21((select count(*) from public.dfp_auditoria a, t21c_ini i where a.id > i.id_max and a.acao = 'DEMANDA_REDISTRIBUIDA' and a.entidade_id like 't21c\_%') = 400
    and (select count(*) from public.dfp_auditoria a, t21c_ini i where a.id > i.id_max and a.acao = 'DEMANDAS_REBALANCEADAS') = 10,
    'C4: cada redistribuição deixou seu evento na trilha (400 fichas + 10 lotes)');
end $$;

-- limpeza: fichas e avisos da parte 2 (a trilha de auditoria é append-only e fica)
delete from public.dfp_notificacoes where referencia_id like 't21c\_%';
delete from public.dfp_demandas where id like 't21c\_%';
drop function teste.paralelo21(jsonb);
drop function teste.chamar21(text);
drop extension dblink;
do $$ begin
  if exists (select 1 from public.dfp_demandas where id like 't21c\_%') then raise exception 'FALHOU: parte 2 do teste 21 deixou fichas'; end if;
  raise notice 'ok: parte 2 do teste 21 limpa (fichas apagadas; trilha de auditoria preservada e íntegra)';
end $$;
