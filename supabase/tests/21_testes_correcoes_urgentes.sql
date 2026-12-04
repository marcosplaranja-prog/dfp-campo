-- =====================================================================
-- Testes 2.14.1 — CORREÇÕES URGENTES (Fase 0.5, parte de banco): migração 20261215000100_correcoes_urgentes.sql.
-- Roda depois do 20 (usuários dos testes anteriores). Inclui os casos da revisão de segurança independente (M1, M3, B2, B3, B4).
-- PARTE 1 — numa ÚNICA transação desfeita no fim (o banco volta como estava):
--   A. APP-CONF-1: ficha não referencia fiscal, coordenação ou autor de outro município (ou inexistentes) — pela RPC
--      dfp_salvar_demanda E pela gravação DIRETA na tabela (API REST, papel authenticated) [M3]; os caminhos legítimos
--      continuam (mesmo município, ficha antiga, fiscal de ofício, rotina interna sem sessão); apreensão e lacre não
--      vinculam ficha/documento de outro município e respondem igual para id de outro município e id inexistente (sem
--      oráculo); o vínculo pendente é feito quando a ficha/documento chega ao MESMO município [B3]
--   A2. Reconferência de segurança: [N1] id de ficha/documento só no formato ^[A-Za-z0-9_.:-]{1,120}$ em qualquer gravação
--      nova (REST direto do fiscal e da chefia, RPC, rotina sem sessão; ids legítimos e fichas antigas continuam), número da
--      ficha e referência sem controle/quebra de linha e com tamanho limitado, referência pendente de apreensão no formato;
--      [B8 novo / N3] só a chefia muda a coordenação de ficha existente (RPC e REST); ficha nova do fiscal recebe a dele;
--      redistribuição pela chefia, rotina sem sessão, ficha antiga e ficha sem coordenação continuam.
--      3ª reconferência: [A1] latitude/longitude da ficha só como número (JSON ou texto numérico) na faixa, por RPC, REST e rotina
--      sem sessão; dado antigo continua editável; [I4] a recusa ao fiscal diz quem leva a ficha para outra coordenação (direção ou
--      administração — o coordenador não, pela RLS); [B2] a migração AVISA quantos dados antigos estão fora do formato (ids, número
--      da ficha, referência e coordenadas); [B1/M1] "agendar-webhooks.sh basico" testado numa cópia em diretório temporário
--      (supabase/tests/21_agendar_basico.sh: marcador, cópia do crontab, erro de leitura, linhas de terceiros, caminho com espaço)
--   B. SRV-1: índice dfp_documentos(demanda_id) presente (o tempo com volume fica no relatório da fase)
--   C. SRV-2 (na transação): evento de auditoria fica pendente até o commit; imutabilidade; ninguém preenche o elo à mão —
--      nem o papel de serviço (com ou sem a variável de sessão), nem um usuário logado, nem o dono numa sessão comum, nem um
--      gatilho com elo diferente do que o mecanismo calcularia [B2]; verificação ignora só os pendentes; encadeamento
--      (forçado com SET CONSTRAINTS ... IMMEDIATE) liga ao último elo confirmado
--   D. Telemetria de erros do cliente: RLS/privilégios, mascaramento (CPF, CNPJ, e-mail, telefone, tokens, URL e, da revisão,
--      nomes prováveis, endereço, CPF/CNPJ com espaços, RG, placa, coordenadas, CEP, sequências longas [B4]), limites de
--      tamanho, hora plausível, taxa por servidor, agrupamento por hash, isolamento entre municípios, plataforma, sandbox,
--      expurgo (e o agendamento diário dele [B4] — em TODA instalação [N8]: agendamento básico da nuvem e do servidor próprio,
--      a própria migração com pg_cron, sem job duplicado)
--   E. Migração reaplicada 2x com dados (e com um pg_cron simulado: um único job do expurgo)
-- PARTE 2 — concorrência REAL (dblink, sessões separadas): os dados precisam ser confirmados para as outras sessões os verem.
--   Ficam com prefixo t21c_ e são apagados no fim; os eventos de auditoria ficam (trilha append-only, como nos testes 02/03).
--   C4: chefia redistribui 40 fichas × fiscal sincroniza uma delas (10 rodadas) → 0 deadlock; C5: fiscal de outra coordenação
--   não espera transação longa da chefia; 20 gravações simultâneas; cadeia íntegra (elos e hashes) no trecho gravado.
-- PARTE 3 — [M1] a REVERSÃO e a MIGRAÇÃO aplicadas COMANDO A COMANDO (como o deploy/atualizar.sh: cada comando confirmado
--   sozinho) com o app em uso: a cada comando, uma transação aberta grava auditoria antes e depois dele, e outra sessão grava e
--   confirma em seguida. Nenhum evento confirmado pode ficar sem elo; a cadeia continua íntegra; o estado final é igual ao de
--   antes. Evento deixado sem elo por transação encerrada (gatilho desligado à força) não vira "violada" e é encadeado no
--   próximo commit do município (reparo automático).
-- =====================================================================
\set ON_ERROR_STOP 1
\set uid_admin '11111111-1111-1111-1111-111111111111'
\set uid_coord '22222222-2222-2222-2222-222222222222'
\set uid_fa    '33333333-3333-3333-3333-333333333333'
\set uid_fb    '44444444-4444-4444-4444-444444444444'
\set uid_m_adm '66666666-6666-6666-6666-666666666666'
\set uid_m_fis '77777777-7777-7777-7777-777777777777'
\set uid_plat  '99999999-9999-9999-9999-999999999999'
-- raiz do pacote (o rodar_testes.sh roda de supabase/tests; também funciona da raiz)
\set t21_raiz `for d in ../.. . .. ../../..; do if [ -f "$d/supabase/migrations/20261215000100_correcoes_urgentes.sql" ]; then echo "$d"; break; fi; done`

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

-- [M3] a mesma regra na gravação DIRETA na tabela (POST/PATCH /rest/v1/dfp_demandas = SQL como authenticated, com RLS)
select teste.ent21('u_coord');
select teste.falha21($q$insert into public.dfp_demandas (id, tenant_id, fiscal_id, coordenacao, status, payload)
  values ('t21_rest1', 'niteroi-rj', 'm_fis', 'Licenciamento', 'Cadastrada', '{"fiscalId":"m_fis","coord":"Licenciamento"}')$q$,
  '22023', 'o fiscal indicado na ficha não pertence ao seu município', 'M3: POST direto (REST) com fiscal de Manaus é recusado, com a mesma mensagem da RPC');
select teste.falha21($q$insert into public.dfp_demandas (id, tenant_id, fiscal_id, coordenacao, status, payload)
  values ('t21_rest2', 'niteroi-rj', 'u_nao_existe', 'Licenciamento', 'Cadastrada', '{}')$q$,
  '22023', 'o fiscal indicado na ficha não pertence ao seu município', 'M3: POST direto com fiscal inexistente: mesma resposta (sem oráculo)');
select teste.falha21($q$insert into public.dfp_demandas (id, tenant_id, fiscal_id, coordenacao, status, payload)
  values ('t21_rest3', 'niteroi-rj', 'u_fa', 'Licenciamento', 'Cadastrada', '{"fiscalId":"m_fis","coord":"Licenciamento"}')$q$,
  '22023', 'o fiscal indicado na ficha não pertence ao seu município', 'M3: fiscal de outro município só no payload (o que o app mostra) também é recusado');
select teste.falha21($q$insert into public.dfp_demandas (id, tenant_id, fiscal_id, coordenacao, status, payload)
  values ('t21_rest4', 'niteroi-rj', 'u_fa', 'COORD-QUALQUER', 'Cadastrada', '{"fiscalId":"u_fa"}')$q$,
  '22023', 'a coordenação "COORD-QUALQUER" não está cadastrada no seu município', 'M3: POST direto com coordenação inventada é recusado');
select teste.falha21($q$insert into public.dfp_demandas (id, tenant_id, fiscal_id, coordenacao, status, payload)
  values ('t21_rest5', 'niteroi-rj', 'u_fa', 'Licenciamento', 'Cadastrada', '{"fiscalId":"u_fa","criadoPor":"m_admin"}')$q$,
  '22023', 'o autor indicado na ficha não pertence ao seu município', 'M3: POST direto com autor (criadoPor) de Manaus é recusado');
select teste.falha21($q$update public.dfp_demandas set fiscal_id = 'm_fis', coordenacao = 'COORD-QUALQUER',
  payload = payload || '{"fiscalId":"m_fis","coord":"COORD-QUALQUER"}' where id = 't21_redist'$q$,
  '22023', 'o fiscal indicado na ficha não pertence ao seu município', 'M3: PATCH direto redistribuindo para fiscal de Manaus é recusado (cenário da revisão)');
select teste.falha21($q$update public.dfp_demandas set coordenacao = 'COORD-QUALQUER' where id = 't21_redist'$q$,
  '22023', 'não está cadastrada', 'M3: PATCH direto com coordenação inventada (só a coluna) é recusado');
select teste.falha21($q$update public.dfp_demandas set payload = payload || '{"coord":"COORD-QUALQUER"}' where id = 't21_redist'$q$,
  '22023', 'não está cadastrada', 'M3: PATCH direto com coordenação inventada (só o payload) é recusado');
select teste.falha21($q$update public.dfp_demandas set payload = payload || '{"criado_por":"m_fis"}' where id = 't21_redist'$q$,
  '22023', 'o autor indicado na ficha não pertence', 'M3: PATCH direto com autor de Manaus é recusado');
do $$ declare n integer; begin
  insert into public.dfp_demandas (id, tenant_id, fiscal_id, coordenacao, status, payload)
  values ('t21_rest_ok', 'niteroi-rj', 'u_fa', 'Licenciamento', 'Cadastrada', '{"fiscalId":"u_fa","coord":"Licenciamento","razaoSocial":"Loja REST"}');
  update public.dfp_demandas set fiscal_id = 'u_fb', coordenacao = 'Publicidade', payload = payload || '{"fiscalId":"u_fb","coord":"Publicidade"}'
   where id = 't21_rest_ok';
  get diagnostics n = row_count;
  perform teste.v21(n = 1 and (select fiscal_id || '/' || coordenacao from public.dfp_demandas where id = 't21_rest_ok') = 'u_fb/Publicidade',
    'M3: gravação direta dentro do município (fiscal e coordenação da equipe) continua aceita');
end $$;
select teste.ent21('u_admin');
do $$ declare n integer; begin
  update public.dfp_demandas set razao_social = 'Loja Legada (REST)', payload = payload || '{"razaoSocial":"Loja Legada (REST)"}' where id = 't21_legado';
  get diagnostics n = row_count;
  perform teste.v21(n = 1, 'M3: ficha antiga com fiscal/coordenação fora do cadastro continua editável também pela gravação direta');
end $$;
reset role;
select set_config('request.jwt.claim.sub', '', false);
-- rotina interna / migração v1 / agendador (sem sessão de usuário): não confere, como app.demandas_antes_gravar
insert into public.dfp_demandas (id, tenant_id, status, fiscal_id, coordenacao, razao_social, payload)
values ('t21_rotina', 'niteroi-rj', 'Cadastrada', 'u_legado_v2', 'Coordenação da v1', 'Carga legada', '{"fiscalId":"u_legado_v2","coord":"Coordenação da v1"}');
do $$ begin
  perform teste.v21(exists (select 1 from public.dfp_demandas where id = 't21_rotina'), 'M3: rotina interna sem sessão de usuário (migração v1, agendador) continua gravando dados antigos');
  perform teste.v21((select fiscal_id from public.dfp_demandas where id = 't21_redist') = 'u_fa'
    and (select coordenacao from public.dfp_demandas where id = 't21_redist') = 'Licenciamento'
    and (select payload->>'coord' from public.dfp_demandas where id = 't21_redist') = 'Licenciamento'
    and (select versao from public.dfp_demandas where id = 't21_redist') = 1, 'ficha recusada na redistribuição (RPC e REST) ficou como estava');
  perform teste.v21(exists (select 1 from pg_trigger where tgrelid = 'public.dfp_demandas'::regclass and tgname = 'dfp_demandas_municipio_ref'
                              and tgfoid = 'app.demandas_referencias_municipio()'::regprocedure)
    and not has_function_privilege('authenticated', 'app.demandas_referencias_municipio()', 'execute')
    and not has_function_privilege('service_role', 'app.demandas_referencias_municipio()', 'execute')
    and not has_function_privilege('anon', 'public.dfp_salvar_demanda(jsonb, integer)', 'execute')
    and (select prosecdef from pg_proc where oid = 'public.dfp_salvar_demanda(jsonb, integer)'::regprocedure) = false,
    'M3: a regra mora no gatilho de dfp_demandas (vale para qualquer caminho); dfp_salvar_demanda segue security invoker (RLS)');
end $$;

-- [B3] apreensão e lacre: id de ficha/documento de OUTRO município e id INEXISTENTE têm a mesma resposta e nenhum é vinculado
-- (fica como vínculo pendente de conferência); o vínculo é feito quando a ficha/documento chega ao MESMO município
create temp table t21_b3 (caso text primary key, resposta jsonb);
grant select, insert on t21_b3 to authenticated;
select teste.ent21('m_admin');
set role authenticated;
do $$
declare v_doc_n text := (select id from teste.doc21('niteroi-rj'));
        v_ap constant text := '{"deposito":"Depósito de Manaus","itens":[{"descricao":"Mesa","quantidade":1}]}';
begin
  insert into t21_b3 select 'ap_outro', public.dfp_apreensao_registrar(v_ap::jsonb || '{"demanda_id":"t21_redist"}');
  insert into t21_b3 select 'ap_inex', public.dfp_apreensao_registrar(v_ap::jsonb || '{"demanda_id":"d_1700000000000"}');
  insert into t21_b3 select 'ap_doc_outro', public.dfp_apreensao_registrar(v_ap::jsonb || jsonb_build_object('documento_id', v_doc_n));
  insert into t21_b3 select 'ap_doc_inex', public.dfp_apreensao_registrar(v_ap::jsonb || '{"documento_id":"t21_doc_inexistente"}');
  insert into t21_b3 select 'la_outro', public.dfp_lacre_registrar('{"numero":"LT21-1","tipo":"EMBARGO","demanda_id":"t21_redist"}');
  insert into t21_b3 select 'la_inex', public.dfp_lacre_registrar('{"numero":"LT21-2","tipo":"EMBARGO","demanda_id":"d_1700000000000"}');
  insert into t21_b3 select 'ap_proprio', public.dfp_apreensao_registrar(v_ap::jsonb || '{"demanda_id":"t21_ok_m"}');
  insert into t21_b3 select 'ap_depois', public.dfp_apreensao_registrar(v_ap::jsonb || '{"demanda_id":"t21_sync_depois"}');
  insert into t21_b3 select 'la_depois', public.dfp_lacre_registrar('{"numero":"LT21-3","tipo":"INTERDICAO","demanda_id":"t21_sync_depois"}');
  insert into t21_b3 select 'ap_doc_depois', public.dfp_apreensao_registrar(v_ap::jsonb || '{"documento_id":"t21_doc_depois"}');
  insert into t21_b3 select 'ap_corrida', public.dfp_apreensao_registrar(v_ap::jsonb || '{"demanda_id":"t21_corrida"}');
  perform teste.v21((select array_agg(k order by k) from t21_b3, jsonb_object_keys(resposta) k where caso = 'ap_outro')
                    = (select array_agg(k order by k) from t21_b3, jsonb_object_keys(resposta) k where caso = 'ap_inex')
    and (select array_agg(k order by k) from t21_b3, jsonb_object_keys(resposta) k where caso = 'ap_doc_outro')
                    = (select array_agg(k order by k) from t21_b3, jsonb_object_keys(resposta) k where caso = 'ap_doc_inex')
    and (select array_agg(k order by k) from t21_b3, jsonb_object_keys(resposta) k where caso = 'la_outro')
                    = (select array_agg(k order by k) from t21_b3, jsonb_object_keys(resposta) k where caso = 'la_inex'),
    'B3: apreensão e lacre com ficha/documento de outro município e com id inexistente: a MESMA resposta (aceitos; sem oráculo)');
  -- a ficha que ainda não tinha sincronizado chega (sincronização do app) e o vínculo pendente é feito
  perform public.dfp_salvar_demanda('{"id":"t21_sync_depois","fiscalId":"m_fis","coord":"Geral","razaoSocial":"Ficha que chegou depois","status":"Em atendimento"}'::jsonb);
end $$;
select teste.ent21('u_coord');
do $$ begin
  -- Niterói grava uma ficha com o MESMO id que a apreensão de Manaus cita: não vincula nada entre municípios
  perform public.dfp_salvar_demanda('{"id":"t21_corrida","fiscalId":"u_fa","coord":"Licenciamento","razaoSocial":"Ficha de Niterói","status":"Cadastrada"}'::jsonb);
end $$;
reset role;
select set_config('request.jwt.claim.sub', '', false);
-- o documento que a apreensão citava é gravado no município (fila de documentos sincronizada)
insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome, razao_social, cnpj,
                                   endereco, data_fato, emitido_em, payload)
values ('t21_doc_depois', 'manaus-am', 'NOTIFICAÇÃO', 2026, 9921, 'NOT-2026-9921', 'T21DOCDEPOIS', 'EMITIDO', 'm_fis', 'FISCAL M', 'Loja T21', '',
        'Rua Um, 1', current_date, now(), '{}');
-- gravação direta com a chave de serviço (outro caminho): também não vincula ficha de outro município
set role service_role;
insert into public.dfp_lacres (tenant_id, numero, tipo, demanda_id, aplicado_por) values ('manaus-am', 'LT21-SR', 'EMBARGO', 't21_redist', 'm_admin');
reset role;
do $$
declare r record;
begin
  for r in select b.caso, coalesce(a.demanda_id, l.demanda_id) as dem, coalesce(a.demanda_ref_pendente, l.demanda_ref_pendente) as dem_pend,
                  a.documento_id as doc, a.documento_ref_pendente as doc_pend
             from t21_b3 b left join public.dfp_apreensoes a on a.id = (b.resposta->>'id')::uuid left join public.dfp_lacres l on l.id = (b.resposta->>'id')::uuid loop
    perform teste.v21(case r.caso
        when 'ap_outro' then r.dem is null and r.dem_pend = 't21_redist'
        when 'ap_inex' then r.dem is null and r.dem_pend = 'd_1700000000000'
        when 'ap_doc_outro' then r.doc is null and r.doc_pend = (select id from teste.doc21('niteroi-rj'))
        when 'ap_doc_inex' then r.doc is null and r.doc_pend = 't21_doc_inexistente'
        when 'la_outro' then r.dem is null and r.dem_pend = 't21_redist'
        when 'la_inex' then r.dem is null and r.dem_pend = 'd_1700000000000'
        when 'ap_proprio' then r.dem = 't21_ok_m' and r.dem_pend is null
        when 'ap_depois' then r.dem = 't21_sync_depois' and r.dem_pend is null
        when 'la_depois' then r.dem = 't21_sync_depois' and r.dem_pend is null
        when 'ap_doc_depois' then r.doc = 't21_doc_depois' and r.doc_pend is null
        when 'ap_corrida' then r.dem is null and r.dem_pend = 't21_corrida' end,
      'B3: ' || case r.caso
        when 'ap_outro' then 'apreensão com ficha de Niterói: aceita SEM vínculo, referência guardada como pendente de conferência'
        when 'ap_inex' then 'apreensão com ficha inexistente: igual (sem vínculo, pendente de conferência)'
        when 'ap_doc_outro' then 'apreensão com documento de Niterói: sem vínculo, pendente'
        when 'ap_doc_inex' then 'apreensão com documento inexistente: igual'
        when 'la_outro' then 'lacre com ficha de Niterói: sem vínculo, pendente'
        when 'la_inex' then 'lacre com ficha inexistente: igual'
        when 'ap_proprio' then 'apreensão com ficha do próprio município: vinculada na hora'
        when 'ap_depois' then 'ficha ainda não sincronizada: o vínculo é feito quando ela chega ao município (apreensão)'
        when 'la_depois' then 'ficha ainda não sincronizada: o vínculo é feito quando ela chega ao município (lacre)'
        when 'ap_doc_depois' then 'documento ainda não sincronizado: o vínculo é feito quando ele chega ao município'
        when 'ap_corrida' then 'ficha de MESMO id gravada em OUTRO município não é vinculada' end);
  end loop;
  perform teste.v21((select demanda_id is null and demanda_ref_pendente = 't21_redist' from public.dfp_lacres where numero = 'LT21-SR'),
    'B3: gravação direta com a chave de serviço também não vincula ficha de outro município');
  perform teste.v21((select count(*) from public.dfp_auditoria x, t21_b3 b where x.entidade_id = b.resposta->>'id'
                      and b.caso in ('ap_outro', 'ap_inex', 'la_outro', 'la_inex')
                      and x.acao in ('APREENSAO_REGISTRADA', 'LACRE_APLICADO')) = 4,
    'B3: as sondas que "acertam" e as que "erram" deixam o mesmo rastro na trilha (um evento cada)');
  perform teste.v21(not exists (select 1 from public.dfp_apreensoes a join public.dfp_demandas d on d.id = a.demanda_id where d.tenant_id <> a.tenant_id)
    and not exists (select 1 from public.dfp_lacres a join public.dfp_demandas d on d.id = a.demanda_id where d.tenant_id <> a.tenant_id)
    and not exists (select 1 from public.dfp_apreensoes a join public.dfp_documentos d on d.id = a.documento_id where d.tenant_id <> a.tenant_id)
    and not exists (select 1 from public.dfp_lacres a join public.dfp_documentos d on d.id = a.documento_id where d.tenant_id <> a.tenant_id),
    'B3: nenhuma apreensão ou lacre vinculado a ficha/documento de outro município');
  perform teste.v21(not has_function_privilege('service_role', 'app.referencias_do_municipio()', 'execute')
    and not has_function_privilege('authenticated', 'app.vincular_referencias_pendentes()', 'execute')
    and exists (select 1 from pg_trigger where tgrelid = 'public.dfp_demandas'::regclass and tgname = 'dfp_demandas_vincular_pendentes')
    and exists (select 1 from pg_trigger where tgrelid = 'public.dfp_documentos'::regclass and tgname = 'dfp_documentos_vincular_pendentes'),
    'B3: gatilhos do vínculo pendente instalados; funções de gatilho só para o dono');
end $$;

-- ------------------------------------------------------------------ A2. Reconferência de segurança: N1 (formato do id) e B8 novo
-- [N1] o id da ficha vai para atributos HTML no app (data-open-ficha="…"): o fiscal gravava DIRETO (REST) uma ficha com
-- id 'x"><img onerror=…>' e o script rodava na Distribuição do administrador (e16b da reconferência)
set role authenticated;
select teste.ent21('u_fa');
select teste.falha21($q$insert into public.dfp_demandas (id, tenant_id, fiscal_id, coordenacao, status, razao_social, payload)
  values ('x"><img src=x onerror="window.__xss=(window.__xss||0)+1">', 'niteroi-rj', 'u_fa', 'Licenciamento', 'Cadastrada', 'Loja Teste XSS',
          '{"fiscalId":"u_fa","coord":"Licenciamento","razaoSocial":"Loja Teste XSS"}')$q$,
  '22023', 'identificador da ficha inválido', 'N1: POST direto (REST) do FISCAL com id malicioso é recusado (cenário e16b da reconferência)');
select teste.falha21($q$insert into public.dfp_demandas (id, tenant_id, fiscal_id, coordenacao, status, payload)
  values ('t21 com espaço', 'niteroi-rj', 'u_fa', 'Licenciamento', 'Cadastrada', '{"fiscalId":"u_fa"}')$q$,
  '22023', 'identificador da ficha inválido', 'N1: id com espaço é recusado');
select teste.falha21($q$insert into public.dfp_demandas (id, tenant_id, fiscal_id, coordenacao, status, payload)
  values (repeat('a', 121), 'niteroi-rj', 'u_fa', 'Licenciamento', 'Cadastrada', '{"fiscalId":"u_fa"}')$q$,
  '22023', 'identificador da ficha inválido', 'N1: id com mais de 120 caracteres é recusado');
select teste.falha21($q$insert into public.dfp_demandas (id, tenant_id, fiscal_id, coordenacao, status, payload)
  values ('d_1733270400000ç', 'niteroi-rj', 'u_fa', 'Licenciamento', 'Cadastrada', '{"fiscalId":"u_fa"}')$q$,
  '22023', 'identificador da ficha inválido', 'N1: id com letra acentuada é recusado');
select teste.falha21($q$select public.dfp_salvar_demanda('{"id":"x\"><b>","razaoSocial":"X"}'::jsonb)$q$,
  '22023', 'identificador de demanda inválido', 'N1: a RPC continua recusando o id fora do formato (como antes)');
select teste.ent21('u_coord');
select teste.falha21($q$insert into public.dfp_demandas (id, tenant_id, fiscal_id, coordenacao, status, payload)
  values ('x''><svg onload=alert(1)>', 'niteroi-rj', 'u_fa', 'Licenciamento', 'Cadastrada', '{"fiscalId":"u_fa","coord":"Licenciamento"}')$q$,
  '22023', 'identificador da ficha inválido', 'N1: POST direto da CHEFIA com id malicioso (cenário e16: vítima o fiscal designado) é recusado');
do $$ declare k text; n integer := 0; begin
  foreach k in array array['d_1733270400000', 'd_test_1733270400000_1', 'd_xlsx_1733270400000_3', 'd_ret_1733270400000',
                           'camp_' || replace(gen_random_uuid()::text, '-', '') || '_1', 'camp_' || gen_random_uuid()::text || '_2',
                           'nit_demo_99', 'rev05_direto_1', 't21.id:com-pontos', repeat('b', 120)] loop
    insert into public.dfp_demandas (id, tenant_id, fiscal_id, coordenacao, status, payload)
    values (k, 'niteroi-rj', 'u_fa', 'Licenciamento', 'Cadastrada', jsonb_build_object('fiscalId', 'u_fa', 'coord', 'Licenciamento'));
    n := n + 1;
  end loop;
  perform teste.v21(n = 10, 'N1: ids legítimos (app d_<ms>, planilha, retorno, campanha, demonstração, testes, "." ":" "-", 120 caracteres) continuam aceitos');
end $$;
reset role;
select set_config('request.jwt.claim.sub', '', false);
select teste.falha21($q$insert into public.dfp_demandas (id, tenant_id, status, payload) values ('<script>alert(1)</script>', 'niteroi-rj', 'Cadastrada', '{}')$q$,
  '22023', 'identificador da ficha inválido', 'N1: rotina interna sem sessão (chave de serviço, importação) também não grava id fora do formato');
select teste.falha21($q$insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, payload)
  values ('doc"><img src=x onerror=alert(1)>', 'manaus-am', 'NOTIFICAÇÃO', 2026, 9931, 'NOT-2026-9931', 'T21DOCXSS', 'EMITIDO', 'm_fis', '{}')$q$,
  '22023', 'identificador do documento inválido', 'N1: documento com id fora do formato é recusado (segunda barreira; a RPC de emissão já conferia)');
-- ficha ANTIGA (de antes da regra) com id e número fora do padrão: continua editável; a consulta de conferência da migração a acha
alter table public.dfp_demandas disable trigger dfp_demandas_formato;
insert into public.dfp_demandas (id, tenant_id, status, fiscal_id, coordenacao, numero_ficha, payload)
values ('t21 antiga/v1', 'niteroi-rj', 'Em atendimento', 'u_fa', 'Licenciamento', E'12\n34',
        jsonb_build_object('fiscalId', 'u_fa', 'coord', 'Licenciamento', 'numeroFicha', E'12\n34', 'razaoSocial', 'Antiga'));
alter table public.dfp_demandas enable trigger dfp_demandas_formato;
set role authenticated;
select teste.ent21('u_admin');
do $$ declare n integer; begin
  update public.dfp_demandas set razao_social = 'Antiga (editada)', payload = payload || '{"razaoSocial":"Antiga (editada)"}' where id = 't21 antiga/v1';
  get diagnostics n = row_count;
  perform teste.v21(n = 1, 'N1: ficha ANTIGA com id e número fora do padrão continua editável (o que não muda não é reconferido)');
end $$;
reset role;
select set_config('request.jwt.claim.sub', '', false);
do $$ begin
  perform teste.v21((select array_agg(x.id order by x.id) from (
      select 'ficha' as tipo, tenant_id, id from public.dfp_demandas where id !~ '^[A-Za-z0-9_.:-]{1,120}$'
      union all select 'documento', tenant_id, id from public.dfp_documentos where id !~ '^[A-Za-z0-9_.:-]{1,120}$') x) = array['t21 antiga/v1'],
    'N1: a consulta de conferência da migração lista os ids antigos fora do padrão (só a ficha antiga do teste)');
end $$;
-- número da ficha e referência: vão para a mensagem do despacho (WhatsApp), PDF e listas
set role authenticated;
select teste.ent21('u_fa');
select teste.falha21($q$insert into public.dfp_demandas (id, tenant_id, fiscal_id, coordenacao, status, numero_ficha, payload)
  values ('t21_num1', 'niteroi-rj', 'u_fa', 'Licenciamento', 'Cadastrada', E'123*\nAutuado: *Sim', '{"fiscalId":"u_fa"}')$q$,
  '22023', 'número da ficha inválido', 'N1: número da ficha com quebra de linha (forjaria linhas na mensagem do despacho) é recusado');
select teste.falha21(format($q$select public.dfp_salvar_demanda('{"id":"t21_num2","numeroFicha":"%s","razaoSocial":"X"}'::jsonb)$q$, repeat('9', 61)),
  '22023', 'número da ficha inválido', 'N1: número da ficha com mais de 60 caracteres é recusado (RPC)');
select teste.falha21($q$select public.dfp_salvar_demanda('{"id":"t21_ref1","referencia":"Processo 12\u202Efdp.exe","razaoSocial":"X"}'::jsonb)$q$,
  '22023', 'referência (processo ou chamado) inválida', 'N1: referência com caractere de direção (U+202E) é recusada');
select teste.falha21(format($q$update public.dfp_demandas set payload = payload || '{"referencia":"%s"}' where id = 't21_oficio'$q$, repeat('r', 201)),
  '22023', 'referência (processo ou chamado) inválida', 'N1: referência com mais de 200 caracteres é recusada (PATCH direto)');
do $$ declare r jsonb; begin
  r := public.dfp_salvar_demanda('{"id":"t21_num_ok","numeroFicha":"PROV-LZ3K9Q","referencia":"SEI 9900.000123/2026-11 (Colab #00001) – São José, nº 12","razaoSocial":"X"}'::jsonb);
  perform teste.v21(r->>'status' = 'ok' and r->>'numero_ficha' = 'PROV-LZ3K9Q', 'N1: número e referência reais (PROV-…, processo SEI com acentos e sinais) continuam aceitos');
end $$;
-- [A1 da 3ª reconferência] latitude/longitude: o fiscal gravava pela RPC (payload livre) lat = '-22.9<img onerror=…>' e o "Validar /
-- Ver" da chefia montava o texto sem escape — o script rodava na sessão do administrador (e19 da reconferência). Só número.
select teste.falha21($q$select public.dfp_salvar_demanda('{"id":"t21_lat1","razaoSocial":"Loja Coordenadas","status":"Concluída","lat":"-22.9<img src=x onerror=\"window.__roubo=1\">","lng":"-43.1","geoInfo":"GPS"}'::jsonb)$q$,
  '22023', 'coordenada da ficha inválida', 'A1: o FISCAL não grava lat com marcação pela RPC (cenário e19 da 3ª reconferência)');
select teste.falha21($q$insert into public.dfp_demandas (id, tenant_id, fiscal_id, coordenacao, status, payload)
  values ('t21_lat2', 'niteroi-rj', 'u_fa', 'Licenciamento', 'Cadastrada', '{"fiscalId":"u_fa","coord":"Licenciamento","lat":-22.9,"lng":"-43.1\"><svg onload=alert(1)>"}')$q$,
  '22023', 'coordenada da ficha inválida', 'A1: POST direto (REST) do fiscal com lng malicioso é recusado');
select teste.falha21($q$update public.dfp_demandas set payload = payload || '{"lat":{"x":"<b>"}}' where id = 't21_oficio'$q$,
  '22023', 'coordenada da ficha inválida', 'A1: PATCH direto com lat que não é número (objeto) é recusado');
select teste.falha21($q$update public.dfp_demandas set payload = payload || '{"lat":true,"lng":-43.1}' where id = 't21_oficio'$q$,
  '22023', 'coordenada da ficha inválida', 'A1: lat booleano é recusado');
select teste.falha21($q$select public.dfp_salvar_demanda('{"id":"t21_lat3","razaoSocial":"X","lat":91,"lng":-43.1}'::jsonb)$q$,
  '22023', 'coordenada da ficha inválida', 'A1: latitude fora da faixa (91) é recusada');
select teste.falha21($q$select public.dfp_salvar_demanda('{"id":"t21_lat4","razaoSocial":"X","lat":"-22.9","lng":"-180.5"}'::jsonb)$q$,
  '22023', 'coordenada da ficha inválida', 'A1: longitude fora da faixa (-180,5, em texto) é recusada');
select teste.falha21($q$select public.dfp_salvar_demanda('{"id":"t21_lat5","razaoSocial":"X","lat":"-22,9","lng":"-43.1"}'::jsonb)$q$,
  '22023', 'coordenada da ficha inválida', 'A1: texto que não é número no formato do app (vírgula, espaço, expoente…) é recusado');
do $$ declare r jsonb; n integer := 0; c jsonb; begin
  -- o que o app grava (número do GPS/endereço localizado; null), e texto numérico de aparelho antigo: aceitos
  foreach c in array array['{"lat":-22.903412,"lng":-43.110987}', '{"lat":null,"lng":null}', '{}', '{"lat":"-22.903400","lng":"-43.110900"}',
                           '{"lat":"","lng":""}', '{"lat":90,"lng":-180}', '{"lat":-0.000001,"lng":179.999999999999}']::jsonb[] loop
    n := n + 1;
    r := public.dfp_salvar_demanda(jsonb_build_object('id', 't21_lat_ok' || n, 'razaoSocial', 'Coordenada ' || n) || c);
    perform teste.v21(r->>'status' = 'ok', 'A1: coordenada legítima aceita: ' || c::text);
  end loop;
  update public.dfp_demandas set payload = payload || '{"lat":-22.88,"lng":-43.09}' where id = 't21_lat_ok2';
  get diagnostics n = row_count;
  perform teste.v21(n = 1 and (select lat from public.dfp_demandas where id = 't21_lat_ok2') = -22.88,
    'A1: PATCH direto com número na faixa continua aceito (e a coluna gerada lat acompanha)');
end $$;
reset role;
select set_config('request.jwt.claim.sub', '', false);
select teste.falha21($q$insert into public.dfp_demandas (id, tenant_id, status, payload) values ('t21_lat6', 'niteroi-rj', 'Cadastrada', '{"lat":"1<i>","lng":2}')$q$,
  '22023', 'coordenada da ficha inválida', 'A1: rotina interna sem sessão também não grava coordenada que não é número');
-- ficha ANTIGA (de antes da regra) com lat malicioso: continua editável; a coordenada só é conferida quando muda
alter table public.dfp_demandas disable trigger dfp_demandas_formato;
insert into public.dfp_demandas (id, tenant_id, status, fiscal_id, coordenacao, payload)
values ('t21_lat_antiga', 'niteroi-rj', 'Concluída', 'u_fa', 'Licenciamento',
        '{"fiscalId":"u_fa","coord":"Licenciamento","razaoSocial":"Antiga com GPS estranho","lat":"-22.9<img src=x onerror=alert(1)>","lng":"-43.1"}');
alter table public.dfp_demandas enable trigger dfp_demandas_formato;
set role authenticated;
select teste.ent21('u_fa');
do $$ declare r jsonb; p jsonb; begin
  select payload into p from public.dfp_demandas where id = 't21_lat_antiga';
  r := public.dfp_salvar_demanda(p || '{"id":"t21_lat_antiga","relatorio":"Editada sem mexer no GPS"}');
  perform teste.v21(r->>'status' = 'ok', 'A1: ficha ANTIGA com lat fora do formato continua editável (a coordenada que não muda não é reconferida)');
  r := public.dfp_salvar_demanda(p || jsonb_build_object('id', 't21_lat_antiga', 'lat', -22.9, 'lng', -43.1));
  perform teste.v21(r->>'status' = 'ok' and (select payload->'lat' from public.dfp_demandas where id = 't21_lat_antiga') = '-22.9'::jsonb,
    'A1: ao editar, o app grava a coordenada antiga como número (o que o app faz ao salvar a ficha) — aceito');
end $$;
select teste.falha21($q$update public.dfp_demandas set payload = payload || '{"lat":"-22.9<b>"}' where id = 't21_lat_antiga'$q$,
  '22023', 'coordenada da ficha inválida', 'A1: depois de corrigida, a ficha não volta a receber coordenada com marcação');
select teste.ent21('u_fa');
-- apreensão/lacre: a referência pendente (vai para o painel de custódia) também tem de estar no formato
select teste.ent21('m_admin');
select teste.falha21($q$select public.dfp_apreensao_registrar('{"deposito":"Depósito de Manaus","itens":[{"descricao":"Mesa","quantidade":1}],"demanda_id":"x\"><img src=x onerror=alert(1)>"}'::jsonb)$q$,
  '22023', 'identificador da ficha inválido', 'N1: apreensão citando id de ficha fora do formato é recusada (não vira "vínculo pendente" com script)');
select teste.falha21($q$select public.dfp_lacre_registrar('{"numero":"LT21-X1","tipo":"EMBARGO","documento_id":"doc\"><b>"}'::jsonb)$q$,
  '22023', 'identificador do documento inválido', 'N1: lacre citando id de documento fora do formato é recusado');
reset role;
do $$ begin
  perform teste.v21(exists (select 1 from pg_trigger where tgrelid = 'public.dfp_demandas'::regclass and tgname = 'dfp_demandas_formato'
                              and tgfoid = 'app.registros_formato()'::regprocedure)
    and exists (select 1 from pg_trigger where tgrelid = 'public.dfp_documentos'::regclass and tgname = 'dfp_documentos_formato'
                  and tgfoid = 'app.registros_formato()'::regprocedure)
    and not has_function_privilege('authenticated', 'app.registros_formato()', 'execute')
    and not has_function_privilege('service_role', 'app.registros_formato()', 'execute')
    and not has_function_privilege('authenticated', 'app.coordenada_ok(jsonb, numeric)', 'execute')
    and not has_function_privilege('anon', 'app.linha_ok(text, integer)', 'execute')
    and not has_function_privilege('authenticated', 'app.registros_fora_do_padrao()', 'execute')
    and not has_function_privilege('service_role', 'app.registros_fora_do_padrao()', 'execute'),
    'N1/A1: gatilhos de formato em dfp_demandas e dfp_documentos; funções de gatilho e de conferência (linha, coordenada, contagem) só para o dono');
end $$;

-- [B8 novo / N3] o fiscal tirava a ficha da visão do próprio coordenador trocando a coordenação (e14 da reconferência):
-- só a chefia muda a coordenação de ficha existente; a ficha nova do fiscal recebe a coordenação dele
set role authenticated;
select teste.ent21('u_fa');
do $$ declare r jsonb; begin
  r := public.dfp_salvar_demanda('{"id":"t21_b8","coord":"Publicidade","razaoSocial":"Loja B8","status":"Em atendimento"}'::jsonb);
  perform teste.v21(r->>'status' = 'ok' and r->'demanda'->>'coord' = 'Licenciamento' and (select coordenacao from public.dfp_demandas where id = 't21_b8') = 'Licenciamento',
    'B8: ficha NOVA do fiscal recebe a coordenação dele (a "Publicidade" do pedido vira "Licenciamento")');
  insert into public.dfp_demandas (id, tenant_id, fiscal_id, coordenacao, status, payload)
  values ('t21_b8_rest', 'niteroi-rj', 'u_fa', 'Publicidade', 'Cadastrada', '{"fiscalId":"u_fa","coord":"Publicidade"}');
  perform teste.v21((select coordenacao || '/' || (payload->>'coord') from public.dfp_demandas where id = 't21_b8_rest') = 'Licenciamento/Licenciamento',
    'B8: POST direto do fiscal com outra coordenação: a ficha nova também fica na coordenação dele');
end $$;
select teste.falha21($q$select public.dfp_salvar_demanda('{"id":"t21_b8","coord":"Publicidade","razaoSocial":"Loja B8","status":"Em atendimento"}'::jsonb, 1)$q$,
  '42501', 'o fiscal não muda a coordenação de uma ficha', 'B8: o FISCAL não muda a coordenação da ficha pela RPC (cenário e14 da reconferência)');
select teste.falha21($q$update public.dfp_demandas set coordenacao = 'Publicidade', payload = payload || '{"coord":"Publicidade"}' where id = 't21_b8'$q$,
  '42501', 'o fiscal não muda a coordenação de uma ficha', 'B8: … nem pelo PATCH direto (coluna e payload)');
select teste.falha21($q$update public.dfp_demandas set coordenacao = 'Publicidade' where id = 't21_b8'$q$, '42501', 'o fiscal não muda a coordenação de uma ficha', 'B8: … nem só a coluna');
select teste.falha21($q$update public.dfp_demandas set payload = payload || '{"coord":"Publicidade"}' where id = 't21_b8'$q$, '42501', 'o fiscal não muda a coordenação de uma ficha', 'B8: … nem só o payload');
select teste.falha21($q$select public.dfp_salvar_demanda('{"id":"t21_b8","coord":"Licenciamento Antiga","razaoSocial":"Loja B8"}'::jsonb, 1)$q$,
  '22023', 'não está cadastrada', 'B8: coordenação que não existe (nome antigo de coordenação renomeada) mantém a mensagem que o app já trata');
do $$ declare r jsonb; begin
  r := public.dfp_salvar_demanda('{"id":"t21_b8","coord":"Licenciamento","razaoSocial":"Loja B8 (editada)","status":"Em atendimento"}'::jsonb, 1);
  perform teste.v21(r->>'status' = 'ok' and r->'demanda'->>'coord' = 'Licenciamento', 'B8: o fiscal continua editando a ficha com a coordenação que ela tem');
  update public.dfp_demandas set coordenacao = '' where id = 't21_b8';
  update public.dfp_demandas set payload = payload - 'coord' where id = 't21_b8';
  perform teste.v21((select coordenacao || '/' || (payload->>'coord') from public.dfp_demandas where id = 't21_b8') = 'Licenciamento/Licenciamento',
    'B8: PATCH direto do fiscal esvaziando a coordenação não tira a ficha da coordenação (fica a que tinha)');
end $$;
select teste.ent21('u_coord');
do $$ begin
  perform teste.v21((select count(*) from public.dfp_demandas where id in ('t21_b8', 't21_b8_rest')) = 2,
    'B8: o coordenador de Licenciamento continua vendo as fichas do fiscal (antes: 0 depois da troca)');
end $$;
-- ficha antiga sem "coord" no payload, coluna de OUTRA coordenação; ficha sem coordenação (rotina sem sessão)
reset role;
select set_config('request.jwt.claim.sub', '', false);
insert into public.dfp_demandas (id, tenant_id, status, fiscal_id, coordenacao, payload) values
  ('t21_b8_leg', 'niteroi-rj', 'Em atendimento', 'u_fb', 'Licenciamento', '{"fiscalId":"u_fb","razaoSocial":"Ficha antiga sem coord"}'),
  ('t21_b8_sem', 'niteroi-rj', 'Cadastrada', 'u_fb', '', '{"fiscalId":"u_fb","coord":""}'),
  ('t21_b8_sem2', 'niteroi-rj', 'Cadastrada', 'u_fb', '', '{"fiscalId":"u_fb","coord":""}');
set role authenticated;
select teste.ent21('u_fb');
do $$ declare r jsonb; begin
  r := public.dfp_salvar_demanda('{"id":"t21_b8_leg","fiscalId":"u_fb","razaoSocial":"Ficha antiga (editada pelo fiscal B)","status":"Em atendimento"}'::jsonb, 1);
  perform teste.v21(r->>'status' = 'ok' and r->'demanda'->>'coord' = 'Licenciamento' and (select coordenacao from public.dfp_demandas where id = 't21_b8_leg') = 'Licenciamento',
    'B8: ficha antiga sem "coord" no payload: o fiscal de outra coordenação edita e ela fica na coordenação que tinha (antes ia para a do fiscal)');
  r := public.dfp_salvar_demanda('{"id":"t21_b8_sem","razaoSocial":"Sem coordenação","status":"Em atendimento"}'::jsonb, 1);
  perform teste.v21(r->>'status' = 'ok' and r->'demanda'->>'coord' = 'Publicidade' and (select coordenacao from public.dfp_demandas where id = 't21_b8_sem') = 'Publicidade',
    'B8: ficha sem coordenação recebe a do fiscal designado (como a ficha nova)');
end $$;
select teste.falha21($q$select public.dfp_salvar_demanda('{"id":"t21_b8_sem2","coord":"Licenciamento","razaoSocial":"X","status":"Em atendimento"}'::jsonb, 1)$q$,
  '42501', 'o fiscal não muda a coordenação de uma ficha', 'B8: … mas o fiscal não põe nela a coordenação de outro');
-- a chefia continua mudando (redistribuição), pela RPC e pela gravação direta; rotina sem sessão também
select teste.ent21('u_coord');
do $$ declare r jsonb; begin
  -- (a ficha que ele criou para o fiscal B, na Publicidade, vem para a coordenação dele)
  r := public.dfp_salvar_demanda('{"id":"t21_ok_n2","coord":"Licenciamento","razaoSocial":"Loja de Niterói 2","status":"Cadastrada"}'::jsonb, null);
  perform teste.v21(r->>'status' = 'ok' and (select coordenacao from public.dfp_demandas where id = 't21_ok_n2') = 'Licenciamento',
    'B8: o COORDENADOR muda a coordenação da ficha (redistribuição) pela RPC');
end $$;
-- [I4 da 3ª reconferência] por isso a mensagem ao fiscal fala em direção/administração: o coordenador não leva para OUTRA coordenação a
-- ficha da coordenação dele que ele não criou (RLS) — a regra não mudou, só a mensagem ficou precisa
select teste.falha21($q$select public.dfp_salvar_demanda('{"id":"t21_b8_rest","fiscalId":"u_fa","coord":"Publicidade","razaoSocial":"Loja B8 REST","status":"Cadastrada"}'::jsonb, null)$q$,
  '42501', 'row-level security', 'I4: o COORDENADOR não leva para outra coordenação a ficha de fiscal da coordenação dele (RLS); a mensagem ao fiscal diz "direção ou administração"');
select teste.v21((select count(*) from pg_proc where proname = 'demandas_referencias_municipio' and prosrc like '%o fiscal não muda a coordenação de uma ficha%'
                  and prosrc like '%é com a direção ou a administração%' and prosrc not like '%só a chefia (coordenação, direção ou administração) muda%') = 1,
  'I4: a mensagem da recusa não diz mais que a coordenação (coordenador) muda a coordenação da ficha');
select teste.ent21('u_dir');
do $$ declare r jsonb; begin
  r := public.dfp_salvar_demanda('{"id":"t21_b8","coord":"Publicidade","razaoSocial":"Loja B8 (editada)","status":"Em atendimento"}'::jsonb, null);
  perform teste.v21(r->>'status' = 'ok' and (select coordenacao from public.dfp_demandas where id = 't21_b8') = 'Publicidade',
    'B8: a DIREÇÃO muda a coordenação da ficha pela RPC');
end $$;
select teste.ent21('u_fa');
select teste.falha21($q$select public.dfp_salvar_demanda('{"id":"t21_b8","coord":"Licenciamento","razaoSocial":"Loja B8 (aparelho)","status":"Em atendimento"}'::jsonb, null)$q$,
  '42501', 'Mantenha a coordenação "Publicidade"', 'B8: a edição atrasada do fiscal (coordenação antiga no aparelho) não desfaz a decisão da chefia');
do $$ declare r jsonb; begin
  r := public.dfp_salvar_demanda('{"id":"t21_b8","coord":"Publicidade","razaoSocial":"Loja B8 (aparelho, reenviada)","status":"Em atendimento"}'::jsonb, null);
  perform teste.v21(r->>'status' = 'ok', 'B8: reenviada com a coordenação do servidor, a edição do fiscal é aceita');
end $$;
select teste.ent21('u_admin');
do $$ declare n integer; begin
  update public.dfp_demandas set coordenacao = 'Licenciamento', payload = payload || '{"coord":"Licenciamento"}' where id = 't21_b8';
  get diagnostics n = row_count;
  perform teste.v21(n = 1 and (select coordenacao from public.dfp_demandas where id = 't21_b8') = 'Licenciamento',
    'B8: a ADMINISTRAÇÃO muda a coordenação pela gravação direta');
end $$;
reset role;
select set_config('request.jwt.claim.sub', '', false);
do $$ begin
  update public.dfp_demandas set coordenacao = 'Publicidade', payload = payload || '{"coord":"Publicidade"}' where id = 't21_b8';
  perform teste.v21((select coordenacao from public.dfp_demandas where id = 't21_b8') = 'Publicidade',
    'B8: rotina interna sem sessão (migração v1, agendador) continua mudando a coordenação');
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

-- [B2] ninguém preenche o elo À MÃO: só o gatilho do commit. O elo "certo" (o que o mecanismo calcularia) é preparado aqui
-- para provar que nem ele é aceito fora do mecanismo.
insert into public.dfp_auditoria (tenant_id, origem, acao, entidade_tipo, entidade_id) values ('manaus-am', 'sistema', 'TESTE_ELO_B2', 'teste', 't21_b2');
create temp table t21_elo (id bigint, seq_cadeia bigint, hash_anterior text, hash text);
grant select on t21_elo to service_role, authenticated;
do $$ declare a public.dfp_auditoria; begin
  select * into a from public.dfp_auditoria x where x.entidade_id = 't21_b2';
  a.hash_anterior := (select x.hash from public.dfp_auditoria x where x.tenant_id = 'manaus-am' and x.seq_cadeia > 0 order by x.seq_cadeia desc limit 1);
  a.seq_cadeia := nextval('public.dfp_auditoria_cadeia_seq');
  a.hash := app.auditoria_hash(a);
  insert into t21_elo values (a.id, a.seq_cadeia, a.hash_anterior, a.hash);
end $$;
set role service_role;
set local dfp.auditoria_encadeando = 'sim';     -- a variável de sessão que bastava na 1ª versão
select teste.falha21($q$update public.dfp_auditoria set seq_cadeia = 999999999, hash = repeat('0', 64) where entidade_id = 't21_b2'$q$,
  '42501', 'permission denied', 'B2: papel de serviço com a variável de sessão não forja o elo de um evento pendente (cenário da revisão)');
select teste.falha21($q$update public.dfp_auditoria x set seq_cadeia = e.seq_cadeia, hash_anterior = e.hash_anterior, hash = e.hash from t21_elo e where x.id = e.id$q$,
  '42501', 'permission denied', 'B2: papel de serviço não preenche nem o elo certo à mão');
select teste.falha21($q$truncate public.dfp_auditoria$q$, '42501', 'permission denied', 'papel de serviço não esvazia a trilha (TRUNCATE não passa pelos gatilhos)');
select teste.falha21($q$create trigger t21_gatilho_servico after insert on public.dfp_auditoria for each row execute function app.auditoria_encadear_commit()$q$,
  '42501', 'permission denied', 'B2: papel de serviço não monta gatilho na trilha nem usa a função de encadeamento');
reset role;
-- mesmo que alguém devolva o UPDATE ao papel de serviço, o gatilho recusa (não depende de variável de sessão)
grant update on public.dfp_auditoria to service_role;
set role service_role;
select teste.falha21($q$update public.dfp_auditoria x set seq_cadeia = e.seq_cadeia, hash_anterior = e.hash_anterior, hash = e.hash from t21_elo e where x.id = e.id$q$,
  '42501', 'append-only', 'B2: com UPDATE concedido de novo ao papel de serviço, o gatilho recusa o elo feito à mão (mesmo o certo, mesmo com a variável)');
select teste.falha21($q$update public.dfp_auditoria set seq_cadeia = 999999999, hash = repeat('0', 64) where entidade_id = 't21_b2'$q$,
  '42501', 'append-only', 'B2: … e recusa o elo forjado');
reset role;
revoke update on public.dfp_auditoria from service_role;
set local dfp.auditoria_encadeando = '';
set role authenticated;
select teste.ent21('m_admin');
select teste.falha21($q$update public.dfp_auditoria x set seq_cadeia = e.seq_cadeia, hash_anterior = e.hash_anterior, hash = e.hash from t21_elo e where x.id = e.id$q$,
  '42501', 'permission denied', 'B2: usuário logado não preenche o elo');
reset role;
select set_config('request.jwt.claim.sub', '', false);
select set_config('dfp.auditoria_encadeando', 'sim', true);
select teste.falha21($q$update public.dfp_auditoria x set seq_cadeia = e.seq_cadeia, hash_anterior = e.hash_anterior, hash = e.hash from t21_elo e where x.id = e.id$q$,
  '42501', 'append-only', 'B2: nem o dono da tabela preenche o elo numa sessão comum (fora do gatilho do commit)');
select set_config('dfp.auditoria_encadeando', '', true);
-- de dentro de um gatilho, como dono: só o elo que o mecanismo calcularia passaria — elo com anterior ou hash errados é recusado
create temp table t21_disparo (caso text);
create or replace function teste.forjar21() returns trigger language plpgsql as $$
declare e record; a public.dfp_auditoria;
begin
  select * into e from t21_elo;
  select * into a from public.dfp_auditoria y where y.id = e.id;
  a.seq_cadeia := e.seq_cadeia;
  if new.caso = 'anterior_errado' then a.hash_anterior := null; a.hash := app.auditoria_hash(a);   -- hash coerente, mas não liga ao último elo
  else a.hash_anterior := e.hash_anterior; a.hash := repeat('0', 64); end if;                    -- liga ao último elo, hash forjado
  update public.dfp_auditoria x set seq_cadeia = a.seq_cadeia, hash_anterior = a.hash_anterior, hash = a.hash where x.id = a.id;
  return null;
end $$;
create trigger t21_forjar after insert on t21_disparo for each row execute function teste.forjar21();
select teste.falha21($q$insert into t21_disparo values ('anterior_errado')$q$, '42501', 'append-only',
  'B2: de dentro de um gatilho, como dono, elo que não liga ao último elo do município é recusado');
select teste.falha21($q$insert into t21_disparo values ('hash_forjado')$q$, '42501', 'append-only',
  'B2: de dentro de um gatilho, como dono, elo com hash que não confere é recusado');
drop trigger t21_forjar on t21_disparo;
drop function teste.forjar21();
do $$ begin
  perform teste.v21((select seq_cadeia = 0 and hash = '' from public.dfp_auditoria where entidade_id = 't21_b2'), 'B2: o evento continua pendente depois de todas as tentativas');
  perform teste.v21(not has_function_privilege('service_role', 'app.auditoria_encadear_commit()', 'execute')
    and not has_function_privilege('authenticated', 'app.auditoria_encadear_commit()', 'execute')
    and not has_table_privilege('service_role', 'public.dfp_auditoria', 'update') and not has_table_privilege('service_role', 'public.dfp_auditoria', 'delete')
    and not has_table_privilege('service_role', 'public.dfp_auditoria', 'truncate') and not has_table_privilege('service_role', 'public.dfp_auditoria', 'trigger')
    and has_table_privilege('service_role', 'public.dfp_auditoria', 'insert') and has_table_privilege('service_role', 'public.dfp_auditoria', 'select')
    and not exists (select 1 from pg_proc where oid = 'app.auditoria_imutavel()'::regprocedure and prosrc like '%auditoria_encadeando%'),
    'B2: só o dono executa a função de encadeamento; papel de serviço só insere e lê a trilha; a imutabilidade não depende de variável de sessão');
end $$;
-- encadear agora (o que o commit faz): liga ao último elo confirmado, na ordem de gravação, com a mesma fórmula de hash
set constraints public.dfp_auditoria_encadear_commit immediate;
do $$ begin
  perform teste.v21(not exists (select 1 from public.dfp_auditoria where seq_cadeia = 0 or hash = ''),
    'SET CONSTRAINTS IMMEDIATE: todos os eventos pendentes recebem elo (pelo gatilho do commit — o único que pode preencher)');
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
  perform teste.v21(r->>'status' = 'integra' and not (r ? 'pendentes_desta_transacao') and not (r ? 'pendentes_sem_elo'),
    'verificação (Manaus) depois do encadeamento: íntegra, sem pendentes');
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
  -- [B4] o que a revisão viu passar, pela RPC (ponta a ponta)
  r := public.dfp_registrar_erro_cliente(jsonb_build_object('codigo', 'B4_RPC',
    'mensagem', 'contribuinte MARIA APARECIDA DOS SANTOS, Rua das Flores 12; CPF 123 456 789 09; RG 12.345.678-9; placa ABC1D23; -22.9035,-43.2095',
    'pilha', E'Error: reading \'JOÃO DA SILVA PEREIRA\'\n    at https://x.test/rest/v1/dfp_servidores/joao.silva%40fazenda.niteroi.rj.gov.br:10:5'));
  select * into e from teste.erros21() x where x.codigo = 'B4_RPC';
  v_tudo := e.mensagem || ' ' || e.pilha;
  perform teste.v21(v_tudo !~ 'MARIA|APARECIDA|SANTOS|Flores|123 456|12\.345|ABC1D23|22\.9035|43\.2095|JOÃO|SILVA|PEREIRA|joao'
    and v_tudo like '%[nome]%' and v_tudo like '%[endereco]%' and v_tudo like '%[cpf]%' and v_tudo like '%[rg]%' and v_tudo like '%[placa]%'
    and v_tudo like '%[coord]%' and v_tudo like '%[email]%' and v_tudo like '%[texto]%',
    'B4: pela RPC, nome, endereço, CPF com espaços, RG, placa, coordenadas, e-mail codificado e nome entre aspas chegam mascarados: ' || e.mensagem);
end $$;
reset role;
-- [B4] saneamento no servidor, caso a caso (os exemplos da revisão e outros formatos)
do $$ declare r record; v text; begin
  for r in select * from (values
    ('TypeError: Cannot read properties of undefined (reading ''JOÃO DA SILVA PEREIRA'')', 'JOÃO|SILVA|PEREIRA', '[texto]'),
    ('Falha: contribuinte MARIA APARECIDA DOS SANTOS, Rua das Flores 12, Icaraí', 'MARIA|APARECIDA|SANTOS|Flores|12', '[endereco]'),
    ('contribuinte Maria Aparecida, Av. Brasil, 1500 apto 3', 'Maria|Aparecida|Brasil|1500', '[nome]'),
    ('Sr. José Carlos da Silva e Fulano de Tal pediram vista', 'José|Carlos|Silva|Fulano|Tal', '[nome]'),
    ('nome: Fulano de Tal; mae: Beltrana', 'Fulano|Beltrana', '[oculto]'),
    ('Unexpected token ''o'', "José Carl"... is not valid JSON', 'José|Carl', '[texto]'),
    ('CPF 123 456 789 09 inválido', '123|456|789', '[cpf]'),
    ('CPF 123-456-789/09 e 123.456.789 09', '123|456|789', '[cpf]'),
    ('CNPJ 12 345 678 0001 95 e 12.345.678 0001-95', '345|678|0001', '[cnpj]'),
    ('RG 12.345.678-9 do autuado; rg: MG1234567', '12\.345|678|MG1234567', '[rg]'),
    ('placa ABC1D23 apreendida; placas antigas ABC-1234 e XYZ 9876', 'ABC1D23|ABC-1234|XYZ 9876', '[placa]'),
    ('posição -22.9035,-43.2095 sem endereço; lat -22.903', '22\.903|43\.2095', '[coord]'),
    ('CEP 24020-005 e 24.020-005', '24020|24\.020|005', '[cep]'),
    ('https://x.test/rest/v1/dfp_servidores/joao.silva%40fazenda.niteroi.rj.gov.br', 'joao|silva|fazenda', '[email]'),
    ('telefone 99999-9999 / 2722-1234', '9999|2722|1234', '[telefone]'),
    ('Travessa São José nº 45, fundos', 'São José|45', '[endereco]'),
    ('R. das Palmeiras, 99', 'Palmeiras|99', '[endereco]'),
    ('chassi 9BWZZZ377VT004251 protocolo AB12CD34EF56', '9BWZZZ|AB12CD', '[id]'),
    ('Key (razao_social)=(Padaria Sigilosa) already exists.', 'Padaria|Sigilosa', '[oculto]')
  ) x(entrada, proibido, marcador) loop
    v := app.erro_cliente_sanear(r.entrada, 2000);
    perform teste.v21(v !~ r.proibido and position(r.marcador in v) > 0, format('B4: «%s» → «%s»', r.entrada, v));
  end loop;
  v := app.erro_cliente_sanear(E'TypeError: Cannot read properties of undefined (reading \'length\')\n    at salvar (https://dfp.exemplo.gov.br/index.html:15441:23) '
                               || 'PGRST301 duplicate key value violates unique constraint "dfp_demandas_pkey" versão 2.14.1 SYNC_500 Falha ao sincronizar a ficha 123', 2000);
  perform teste.v21(v like '%(reading ''length'')%' and v like '%index.html:15441:23%' and v like '%PGRST301%' and v like '%"dfp_demandas_pkey"%'
    and v like '%2.14.1%' and v like '%SYNC_500%' and v like '%Falha ao sincronizar a ficha 123%',
    'B4: o que é técnico continua legível (propriedade, arquivo:linha:coluna, códigos, restrição, versão): ' || v);
end $$;
-- [B4/N8] expurgo de 90 dias agendado (não só "quando chega um erro novo") em TODA instalação — não só onde se rodam os arquivos
-- da integração: o mesmo job (dfp-erros-cliente-expurgo, 03:17 UTC) no agendamento básico da nuvem e no do servidor próprio
\set t21_cron_int `grep -c "cron.schedule('dfp-erros-cliente-expurgo', '17 3 \* \* \*', \$\$select public.dfp_srv_erros_cliente_expurgar()\$\$)" :'t21_raiz'/supabase/sql/agendar_integracao.sql`
\set t21_cron_wh `grep -c "cron.schedule('dfp-erros-cliente-expurgo', '17 3 \* \* \*', \$\$select public.dfp_srv_erros_cliente_expurgar()\$\$)" :'t21_raiz'/supabase/sql/agendar_webhooks.sql`
\set t21_cron_v211 `grep -c "cron.schedule('dfp-erros-cliente-expurgo', '17 3 \* \* \*', \$\$select public.dfp_srv_erros_cliente_expurgar()\$\$)" :'t21_raiz'/supabase/nuvem/agendar-eletronico-sem-confirmacao.sql`
\set t21_uns `cat :'t21_raiz'/supabase/sql/agendar_webhooks.sql :'t21_raiz'/supabase/nuvem/agendar-eletronico-sem-confirmacao.sql | grep -c "cron.unschedule(jobid) from cron.job where jobname = 'dfp-erros-cliente-expurgo'"`
select teste.v21(:'t21_cron_int'::int = 1 and :'t21_cron_wh'::int = 1 and :'t21_cron_v211'::int = 1 and :'t21_uns'::int = 2,
  'N8: nuvem — o expurgo diário é agendado no agendamento obrigatório (supabase/nuvem/agendar-eletronico-sem-confirmacao.sql), em supabase/sql/agendar_webhooks.sql e em agendar_integracao.sql, com o mesmo nome e removendo o anterior (nunca duplica)');
\set t21_sh_wh `bash :'t21_raiz'/deploy/agendar-webhooks.sh 2>/dev/null | grep -c '^17 3 \* \* \* flock -n /tmp/dfp-erros-expurgo-[0-9]*[.]lock bash ".*/agendar-webhooks.sh" expurgo-erros 2>&1 | logger -t dfp-webhooks # dfp[:]expurgo-erros /.*$'`
\set t21_sh_int `bash :'t21_raiz'/deploy/agendar-integracao.sh 2>/dev/null | grep -v '^#' | grep -c "expurgo-erros"`
\set t21_sh_fn `grep -c 'sql_db "select public.dfp_srv_erros_cliente_expurgar()"' :'t21_raiz'/deploy/agendar-webhooks.sh`
\set t21_inst `grep -c '^bash "\$AQUI/agendar-webhooks.sh" basico' :'t21_raiz'/deploy/instalar.sh`
select teste.v21(:'t21_sh_wh'::int = 1 and :'t21_sh_int'::int = 0 and :'t21_sh_fn'::int = 1 and :'t21_inst'::int = 1,
  'N8: servidor próprio — deploy/agendar-webhooks.sh imprime e executa o expurgo; deploy/instalar.sh instala o agendamento básico; a integração não repete a linha');
-- [B3/I10 da 4ª reconferência] o marcador leva a pasta da instalação (duas instalações no mesmo crontab mantêm cada uma a sua linha,
-- com trava própria); o instalar.sh/atualizar.sh repetem o AVISO do basico no fim; a linha para colar à mão leva \% (casos M, N, O)
-- "basico" com crontab e docker SIMULADOS, numa CÓPIA do script num diretório temporário com deploy/supabase/ criado ali (o
-- diretório real é ignorado pelo git e só existe em produção — o teste roda igual num clone limpo ou num "git archive") [M1 da
-- 3ª revisão]. Casos A–I da revisão + marcador, cópia do crontab anterior (600) e erro de leitura do crontab [B1 da 3ª revisão]:
-- usuário sem crontab, crontab vazio, só comentários, linha de terceiros com "expurgo-erros" (fica), "crontab -l" com outro erro
-- (aborta sem escrever), 2x com as linhas antigas (troca; a 2ª não escreve), pg_cron com o job (nada no crontab), última linha
-- sem quebra e com %, pasta com espaço (a linha executa) — supabase/tests/21_agendar_basico.sh
\set t21_basico `bash :'t21_raiz'/supabase/tests/21_agendar_basico.sh :'t21_raiz' 2>&1 | tail -1`
select teste.v21(coalesce(substring(:'t21_basico' from '^ok ([0-9]+)/\1$')::int, 0) >= 23,
  'N8/B1/M1/B3/I10: "agendar-webhooks.sh basico" (crontab e docker simulados, cópia do script em diretório temporário): só a linha DESTA instalação (marcador # dfp:expurgo-erros <pasta>; linha antiga desta pasta reconhecida; a de outra instalação do DFP, terceiros e comentários intactos), cópia 600 do crontab anterior, aborta em erro de leitura, idempotente, pg_cron, caminho com espaço; instalar/atualizar repetem o AVISO no fim; linha para colar à mão com \% (' || :'t21_basico' || ')');
-- [I12 da 4ª reconferência] .dockerignore da raiz: o contexto do "docker compose build app" (a raiz do pacote) leva tudo o que o
-- deploy/app/Dockerfile copia e nunca os segredos (.env, deploy/supabase/, *.CONFIDENCIAL.*), as cópias (deploy/backups/) nem build/,
-- node_modules/ e .git/ — conferido sem Docker, com a regra de casamento do Docker (supabase/tests/21_dockerignore.py; só nomes)
\set t21_dockerignore `python3 -I :'t21_raiz'/supabase/tests/21_dockerignore.py :'t21_raiz' 2>&1 | tail -1`
select teste.v21(coalesce(substring(:'t21_dockerignore' from '^ok ([0-9]+)/\1$')::int, 0) >= 5,
  'I12: .dockerignore — o build do app leva só o que o Dockerfile copia; segredos, cópias, build/, node_modules/ e .git/ ficam fora (' || :'t21_dockerignore' || ')');
set role authenticated;
select teste.ent21('u_fa');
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
       (select count(*) from pg_indexes where tablename = 'dfp_documentos') i,
       (select count(*) from public.dfp_apreensoes where demanda_ref_pendente is not null or documento_ref_pendente is not null) p;
-- evento pendente nesta transação: a reaplicação não pode esbarrar em "pending trigger events"
insert into public.dfp_auditoria (tenant_id, acao, entidade_tipo, entidade_id) values ('manaus-am', 'TESTE_REAPLICAR', 'teste', 't21_reaplicar');
select set_config('request.jwt.claim.sub', '', false);
-- [N8] pg_cron SIMULADO (o banco de testes não tem a extensão; o esquema some no rollback): a migração agenda o expurgo sozinha
-- onde há pg_cron. Já existe um job de mesmo nome com outro horário (de um agendamento antigo) e um job alheio.
create schema cron;
create table cron.job (jobid bigserial primary key, schedule text not null, command text not null, jobname text, active boolean not null default true);
create function cron.schedule(job_name text, schedule text, command text) returns bigint language sql as $$
  insert into cron.job (jobname, schedule, command) values (job_name, schedule, command) returning jobid $$;   -- sem "upsert": duplicaria
create function cron.unschedule(job_id bigint) returns boolean language sql as $$ delete from cron.job where jobid = job_id returning true $$;
insert into cron.job (jobname, schedule, command) values ('dfp-erros-cliente-expurgo', '0 0 * * *', 'select 1'), ('dfp-outro-job', '7 4 1 * *', 'select 2');
set client_min_messages = warning;
\ir ../migrations/20261215000100_correcoes_urgentes.sql
\ir ../migrations/20261215000100_correcoes_urgentes.sql
reset client_min_messages;
do $$ begin
  perform teste.v21((select (e, d, a, g, i, p) = ((select count(*) from public.dfp_erros_cliente), (select count(*) from public.dfp_demandas),
          (select count(*) from public.dfp_auditoria) - 1, (select count(*) from pg_trigger where tgrelid = 'public.dfp_auditoria'::regclass),
          (select count(*) from pg_indexes where tablename = 'dfp_documentos'),
          (select count(*) from public.dfp_apreensoes where demanda_ref_pendente is not null or documento_ref_pendente is not null)) from t21_antes),
    'migração 2.14.1 reaplicada 2x com dados (e com evento de auditoria pendente): nada duplica nem se perde');
  perform teste.v21((select array_agg(jobname || '|' || schedule || '|' || command order by jobname) from cron.job)
                    = array['dfp-erros-cliente-expurgo|17 3 * * *|select public.dfp_srv_erros_cliente_expurgar()', 'dfp-outro-job|7 4 1 * *|select 2'],
    'N8: onde há pg_cron, a própria migração agenda o expurgo diário — UM job (o antigo de mesmo nome substituído, reaplicada 2x), os outros jobs intactos');
end $$;
drop schema cron cascade;

rollback;
do $$ begin
  if exists (select 1 from public.dfp_demandas where id like 't21\_%') or exists (select 1 from public.dfp_erros_cliente)
     or exists (select 1 from public.dfp_auditoria where entidade_id like 't21\_%')
     or exists (select 1 from public.dfp_lacres where numero like 'LT21-%')
     or exists (select 1 from public.platform_admins where user_id = '99999999-9999-9999-9999-999999999999') then
    raise exception 'FALHOU: parte 1 do teste 21 deixou dados';
  end if;
  raise notice 'ok: parte 1 do teste 21 desfeita por inteiro (banco devolvido como estava)';
end $$;

-- [B2 da 3ª reconferência] o AVISO (WARNING) da migração conta TODO dado antigo fora do formato — ids, número da ficha, referência
-- e coordenadas (antes só os ids: a referência de várias linhas importada antes da 2.14.1 passava calada e o "Criar Retorno" era
-- recusado). Dados antigos semeados com os gatilhos suspensos (como se fossem de antes da regra); a migração é reaplicada por
-- OUTRA sessão numa transação desfeita (psql aninhado; esta sessão não tem transação aberta) e o aviso dela é comparado com a
-- contagem. Os dados semeados são apagados em seguida (também sem gatilhos: nada fica na trilha).
select app.registros_fora_do_padrao() as t21_fora0 \gset
set session_replication_role = replica;
insert into public.dfp_demandas (id, tenant_id, status, fiscal_id, coordenacao, numero_ficha, referencia_sei, payload) values
  ('t21a id antigo', 'niteroi-rj', 'Concluída', 'u_fa', 'Licenciamento', 'T21A-1', 'Processo 1', '{"razaoSocial":"Antiga 1","numeroFicha":"T21A-1","referencia":"Processo 1"}'),
  ('t21a_numero', 'niteroi-rj', 'Concluída', 'u_fa', 'Licenciamento', E'T21A\n2', 'Processo 2', '{"razaoSocial":"Antiga 2","numeroFicha":"T21A\n2","referencia":"Processo 2"}'),
  ('t21a_ref', 'niteroi-rj', 'Concluída', 'u_fa', 'Licenciamento', 'T21A-3', E'Processo 3\nlinha 2', '{"razaoSocial":"Antiga 3","numeroFicha":"T21A-3","referencia":"Processo 3\nlinha 2"}'),
  ('t21a_ref2', 'niteroi-rj', 'Concluída', 'u_fa', 'Licenciamento', 'T21A-4', 'Processo 4', '{"razaoSocial":"Antiga 4","numeroFicha":"T21A-4","referencia":"Processo 4‮exe"}'),
  ('t21a_geo', 'niteroi-rj', 'Concluída', 'u_fa', 'Licenciamento', 'T21A-5', 'Processo 5', '{"razaoSocial":"Antiga 5","lat":"-22.9<img src=x onerror=alert(1)>","lng":"-43.1"}'),
  ('t21a_geo2', 'niteroi-rj', 'Concluída', 'u_fa', 'Licenciamento', 'T21A-6', 'Processo 6', '{"razaoSocial":"Antiga 6","lat":-22.9,"lng":200}');
set session_replication_role = origin;
select app.registros_fora_do_padrao() as t21_fora \gset
\set t21_aviso `psql -X -q -d :'DBNAME' -c 'begin' -f :'t21_raiz'/supabase/migrations/20261215000100_correcoes_urgentes.sql -c 'rollback' 2>&1 | grep -o 'WARNING:  DFP: dados ANTIGOS fora do formato.*' | head -1`
set session_replication_role = replica;
delete from public.dfp_demandas where id like 't21a%';
set session_replication_role = origin;
select teste.v21((select (b->>'fichas_id')::int = (a->>'fichas_id')::int + 1 and b->>'documentos_id' = a->>'documentos_id'
                          and (b->>'numero_ficha')::int = (a->>'numero_ficha')::int + 1 and (b->>'referencia')::int = (a->>'referencia')::int + 2
                          and (b->>'coordenadas')::int = (a->>'coordenadas')::int + 2
                     from (select :'t21_fora0'::jsonb as a, :'t21_fora'::jsonb as b) x),
  'B2: app.registros_fora_do_padrao() conta os dados antigos fora do formato por tipo: id, número da ficha, referência (quebra de linha, U+202E) e coordenada (texto com marcação, fora da faixa) — ' || :'t21_fora');
select teste.v21(:'t21_aviso' = format('WARNING:  DFP: dados ANTIGOS fora do formato que esta versão passa a exigir nas gravações novas: %s ficha(s) e %s documento(s) com identificador fora do padrão; %s ficha(s) com número da ficha e %s com referência fora do padrão (quebra de linha, caractere de controle ou longo demais); %s ficha(s) com latitude/longitude que não é número. Continuam como estão e editáveis (só valor novo é conferido). Confira com  select app.registros_fora_do_padrao();  e as consultas da seção 1a de 20261215000100_correcoes_urgentes.sql.',
         :'t21_fora'::jsonb->>'fichas_id', :'t21_fora'::jsonb->>'documentos_id', :'t21_fora'::jsonb->>'numero_ficha', :'t21_fora'::jsonb->>'referencia',
         :'t21_fora'::jsonb->>'coordenadas'),
  'B2: a migração AVISA (WARNING) a contagem de ids, números da ficha, referências e coordenadas antigos fora do formato: ' || :'t21_aviso');
select teste.v21(not exists (select 1 from public.dfp_demandas where id like 't21a%'), 'B2: dados antigos do teste do aviso apagados');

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
-- conexão do dblink com o próprio banco
create or replace function teste.conexao21() returns text language sql as $$
  select format('dbname=%s user=%s port=%s host=%s', current_database(), current_user, current_setting('port'),
                coalesce(nullif(split_part(current_setting('unix_socket_directories'), ',', 1), ''), 'localhost')) $$;
-- N sessões reais (papel authenticated, cada uma como um usuário), liberadas juntas; ms = fim de cada uma (inclui o commit)
create or replace function teste.paralelo21(p jsonb) returns table (i integer, resultado text, ms numeric) language plpgsql as $$
declare k integer; n integer := jsonb_array_length(p); c text; t0 timestamptz; v_fim numeric[]; v_todos boolean; v_res text;
        v_con text := teste.conexao21();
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
do $$ begin
  if exists (select 1 from public.dfp_demandas where id like 't21c\_%') then raise exception 'FALHOU: parte 2 do teste 21 deixou fichas'; end if;
  raise notice 'ok: parte 2 do teste 21 limpa (fichas apagadas; trilha de auditoria preservada e íntegra)';
end $$;

-- =====================================================================================================================
-- PARTE 3 — [M1] reversão e migração aplicadas COMANDO A COMANDO com o app em uso (dados confirmados; a trilha fica)
-- =====================================================================================================================
-- comandos de nível superior de um arquivo SQL, como o psql os separa (respeita -- e /* */, '...', "..." e $tag$...$tag$)
create or replace function teste.achar21(b bytea, p bytea, s integer) returns integer language sql immutable as $$
  select case when k = 0 then -1 else s + k - 1 end from (select position(p in substring(b from s + 1)) as k) x $$;
create or replace function teste.comandos21(p_sql text) returns table (n integer, cmd text) language plpgsql as $$
declare
  b bytea := convert_to(p_sql, 'UTF8'); v_len integer := length(b); i integer := 0; v_ini integer := 0; c integer; j integer; k integer; v_tag bytea;
begin
  n := 0;
  while i <= v_len loop
    c := case when i < v_len then get_byte(b, i) else 59 end;                               -- fim do texto = ';'
    if c = 45 and i + 1 < v_len and get_byte(b, i + 1) = 45 then                           -- -- comentário de linha
      j := teste.achar21(b, '\x0a'::bytea, i + 2); i := case when j < 0 then v_len else j + 1 end;
    elsif c = 47 and i + 1 < v_len and get_byte(b, i + 1) = 42 then                        -- /* comentário */
      j := teste.achar21(b, '\x2a2f'::bytea, i + 2); i := case when j < 0 then v_len else j + 2 end;
    elsif c in (39, 34) then                                                                -- '...' / "..." (aspas dobradas)
      j := i + 1;
      loop
        k := teste.achar21(b, set_byte('\x00'::bytea, 0, c), j);
        if k < 0 then j := v_len; exit; end if;
        if k + 1 < v_len and get_byte(b, k + 1) = c then j := k + 2; else j := k + 1; exit; end if;
      end loop;
      i := j;
    elsif c = 36 and (i = 0 or not (get_byte(b, i - 1) between 48 and 57 or get_byte(b, i - 1) between 65 and 90 or get_byte(b, i - 1) between 97 and 122
                                    or get_byte(b, i - 1) = 95 or get_byte(b, i - 1) >= 128)) then   -- $tag$ ... $tag$
      k := i + 1;
      while k < v_len and (get_byte(b, k) between 65 and 90 or get_byte(b, k) between 97 and 122 or get_byte(b, k) = 95
                           or (k > i + 1 and get_byte(b, k) between 48 and 57)) loop k := k + 1; end loop;
      if k < v_len and get_byte(b, k) = 36 then
        v_tag := substring(b from i + 1 for k - i + 1);
        j := teste.achar21(b, v_tag, k + 1); i := case when j < 0 then v_len else j + length(v_tag) end;
      else i := i + 1; end if;
    elsif c = 59 then                                                                       -- ; fim do comando
      cmd := convert_from(substring(b from v_ini + 1 for least(i, v_len - 1) - v_ini + 1), 'UTF8');
      if btrim(regexp_replace(cmd, '--[^\n]*', '', 'g'), E' \t\r\n;') <> '' then n := n + 1; return next; end if;
      v_ini := i + 1; i := i + 1;
    else
      i := i + 1;
    end if;
  end loop;
end $$;
-- executa UM comando (a sessão que aplica está em modo autocommit: cada comando confirmado sozinho)
create or replace function teste.exec21(p text) returns text language plpgsql as $$
begin
  execute p;
  return 'ok';
exception when others then
  return 'ERRO ' || sqlstate || ' ' || sqlerrm;
end $$;
-- estado dos objetos da migração (para comparar antes da reversão × depois de reaplicar)
create or replace function teste.estado21() returns text language sql as $$
  select md5(
    coalesce((select string_agg(p.oid::regprocedure::text || pg_get_functiondef(p.oid) || coalesce(p.proacl::text, ''), '|' order by p.oid::regprocedure::text)
                from pg_proc p join pg_namespace s on s.oid = p.pronamespace
               where s.nspname in ('app', 'public') and p.proname in ('demandas_referencias_municipio', 'referencias_do_municipio', 'vincular_referencias_pendentes',
                     'auditoria_imutavel', 'auditoria_encadear_commit', 'auditoria_encadear', 'dfp_verificar_cadeia_auditoria', 'erro_cliente_sanear',
                     'erro_cliente_ua', 'dfp_registrar_erro_cliente', 'dfp_admin_erros_cliente', 'dfp_srv_erros_cliente_expurgar', 'dfp_salvar_demanda',
                     'registros_formato', 'registros_fora_do_padrao', 'linha_ok', 'coordenada_ok')), '') ||
    coalesce((select string_agg(t.tgrelid::regclass::text || pg_get_triggerdef(t.oid) || t.tgenabled::text, '|' order by t.tgrelid::regclass::text, t.tgname)
                from pg_trigger t where not t.tgisinternal and t.tgrelid in ('public.dfp_auditoria'::regclass, 'public.dfp_demandas'::regclass,
                     'public.dfp_documentos'::regclass, 'public.dfp_apreensoes'::regclass, 'public.dfp_lacres'::regclass)), '') ||
    coalesce((select string_agg(x.indexdef, '|' order by x.indexname) from pg_indexes x where x.schemaname = 'public'
               and x.tablename in ('dfp_auditoria', 'dfp_documentos', 'dfp_apreensoes', 'dfp_lacres', 'dfp_erros_cliente')), '') ||
    coalesce((select string_agg(c.relname || coalesce(c.relacl::text, ''), '|' order by c.relname) from pg_class c
               where c.oid = 'public.dfp_auditoria'::regclass or (c.relnamespace = 'public'::regnamespace and c.relname like 'dfp\_erros\_cliente%')), '') ||
    coalesce((select string_agg(a.attrelid::regclass::text || a.attname || format_type(a.atttypid, a.atttypmod), '|' order by a.attrelid::regclass::text, a.attnum)
                from pg_attribute a where a.attrelid in ('public.dfp_apreensoes'::regclass, 'public.dfp_lacres'::regclass) and a.attnum > 0 and not a.attisdropped), '')) $$;
-- aplica os comandos de p_sql um a um pela sessão t21m, com o app em uso: a cada comando, a transação aberta t21l grava um
-- evento ANTES dele, outro DEPOIS (ou enquanto ele espera a trava) e só então confirma; a sessão t21q grava e confirma em
-- seguida. Depois de cada passo, nenhum evento CONFIRMADO pode estar sem elo.
create or replace function teste.aplicar21(p_rotulo text, p_sql text) returns integer language plpgsql as $$
declare r record; v_res text; v_pend bigint; k integer := 0; t0 timestamptz;
        v_ev constant text := 'do $e$ begin perform app.auditar(%L, ''teste'', %L, ''{}''::jsonb, ''manaus-am'', ''sistema''); end $e$';
begin
  for r in select * from teste.comandos21(p_sql) order by n loop
    k := k + 1;
    perform teste.dblink_exec('t21l', 'begin');
    perform teste.dblink_exec('t21l', format(v_ev, 'T21M_TRANSACAO_ANTES', p_rotulo || ':' || k));
    perform teste.dblink_send_query('t21m', format('select teste.exec21(%L)', r.cmd));
    perform pg_sleep(0.01);
    perform teste.dblink_exec('t21l', format(v_ev, 'T21M_TRANSACAO_DEPOIS', p_rotulo || ':' || k));
    perform teste.dblink_exec('t21l', 'commit');
    t0 := clock_timestamp();
    while teste.dblink_is_busy('t21m') = 1 loop
      if clock_timestamp() - t0 > interval '60 seconds' then
        raise exception 'FALHOU: % — o comando % não terminou: %', p_rotulo, k, left(btrim(regexp_replace(regexp_replace(r.cmd, '--[^\n]*', '', 'g'), '\s+', ' ', 'g')), 120);
      end if;
      perform pg_sleep(0.005);
    end loop;
    select x into v_res from teste.dblink_get_result('t21m', false) as t(x text);
    perform teste.dblink_get_result('t21m', false);
    if v_res is distinct from 'ok' then
      raise exception 'FALHOU: % — o comando % falhou: % — %', p_rotulo, k, v_res, left(btrim(regexp_replace(regexp_replace(r.cmd, '--[^\n]*', '', 'g'), '\s+', ' ', 'g')), 120);
    end if;
    select x into v_pend from teste.dblink('t21q', 'select count(*) from public.dfp_auditoria where seq_cadeia = 0 or hash = ''''') as t(x bigint);
    if v_pend > 0 then
      raise exception 'FALHOU: % — depois do comando % («%»), % evento(s) confirmado(s) ficaram sem elo (pendentes para sempre)',
        p_rotulo, k, left(btrim(regexp_replace(regexp_replace(r.cmd, '--[^\n]*', '', 'g'), '\s+', ' ', 'g')), 100), v_pend;
    end if;
    perform teste.dblink_exec('t21q', format(v_ev, 'T21M_SESSAO_DEPOIS', p_rotulo || ':' || k));
    select x into v_pend from teste.dblink('t21q', 'select count(*) from public.dfp_auditoria where seq_cadeia = 0 or hash = ''''') as t(x bigint);
    if v_pend > 0 then
      raise exception 'FALHOU: % — evento gravado e confirmado depois do comando % («%») ficou sem elo',
        p_rotulo, k, left(btrim(regexp_replace(regexp_replace(r.cmd, '--[^\n]*', '', 'g'), '\s+', ' ', 'g')), 100);
    end if;
  end loop;
  return k;
end $$;

drop function teste.erros21();   -- (só a parte 1 usa; o tipo de retorno dela prenderia a tabela da telemetria na reversão)
\set t21_arquivo `cat :'t21_raiz'/supabase/migrations/20261215000100_correcoes_urgentes.sql`
create temp table t21m_arq as select :'t21_arquivo'::text as migracao;
alter table t21m_arq add column reversao text;
-- a reversão documentada no fim do arquivo (linhas "--   ..."), sem o comentário
update t21m_arq set reversao = (select string_agg(case when l ~ '^--   ' then substr(l, 6) else '' end, E'\n' order by o)
                                  from regexp_split_to_table(substring(migracao from '\n-- REVERSÃO[^\n]*\n(.*)$'), E'\n') with ordinality x(l, o));
create temp table t21m_ini as select (select max(seq_cadeia) from public.dfp_auditoria where tenant_id = 'manaus-am') as seq_m,
  (select max(id) from public.dfp_auditoria) as id_max, teste.estado21() as estado;
do $$ declare v_con text := teste.conexao21(); c text; begin
  foreach c in array array['t21m', 't21l', 't21q', 't21v'] loop
    if c = any (coalesce(teste.dblink_get_connections(), '{}')) then perform teste.dblink_disconnect(c); end if;
    perform teste.dblink_connect(c, v_con);
    perform teste.dblink_exec(c, 'set timezone = ''America/Sao_Paulo''');
  end loop;
  perform teste.dblink_exec('t21v', 'set role authenticated');
  perform teste.dblink_exec('t21v', 'set request.jwt.claim.sub = ''66666666-6666-6666-6666-666666666666''');   -- admin de Manaus
  perform teste.v21((select count(*) from teste.comandos21((select migracao from t21m_arq))) >= 20
    and (select count(*) from teste.comandos21((select reversao from t21m_arq))) >= 15
    and (select bool_and(cmd !~ '^\s*(begin|commit)\s*;') from teste.comandos21((select migracao from t21m_arq))),
    format('M1: migração (%s comandos) e reversão (%s comandos) lidas do arquivo e separadas comando a comando, sem begin/commit',
           (select count(*) from teste.comandos21((select migracao from t21m_arq))), (select count(*) from teste.comandos21((select reversao from t21m_arq)))));
end $$;
-- 1) REVERSÃO comando a comando
select teste.v21(teste.aplicar21('reversão', (select reversao from t21m_arq)) >= 15,
  'M1: reversão aplicada comando a comando com o app em uso: nenhum evento confirmado ficou sem elo em nenhum passo');
select teste.v21(not exists (select 1 from pg_trigger where tgrelid = 'public.dfp_auditoria'::regclass and tgname = 'dfp_auditoria_encadear_commit')
  and to_regclass('public.dfp_erros_cliente') is null and to_regprocedure('app.demandas_referencias_municipio()') is null
  and to_regprocedure('app.registros_formato()') is null and to_regprocedure('app.registros_fora_do_padrao()') is null
  and to_regprocedure('app.coordenada_ok(jsonb, numeric)') is null and to_regprocedure('app.linha_ok(text, integer)') is null
  and not exists (select 1 from pg_trigger where tgrelid in ('public.dfp_demandas'::regclass, 'public.dfp_documentos'::regclass) and tgname like '%\_formato')
  and (select x from teste.dblink('t21v', 'select public.dfp_verificar_cadeia_auditoria(200000)::text') as t(x text))::jsonb->>'status' = 'integra'
  and teste.cadeia21('manaus-am', (select seq_m from t21m_ini)) = 0,
  'M1: depois da reversão: comportamento da 2.14.0 (encadeia na hora), cadeia íntegra (elos e hashes) e verificação "íntegra"');
-- 2) MIGRAÇÃO comando a comando (como o deploy/atualizar.sh)
select teste.v21(teste.aplicar21('migração', (select migracao from t21m_arq)) >= 20,
  'M1: migração aplicada comando a comando com o app em uso: nenhum evento confirmado ficou sem elo em nenhum passo');
select teste.v21(teste.cadeia21('manaus-am', (select seq_m from t21m_ini)) = 0
  and (select x from teste.dblink('t21v', 'select public.dfp_verificar_cadeia_auditoria(200000)::text') as t(x text))::jsonb->>'status' = 'integra'
  and (select count(*) from public.dfp_auditoria where acao like 'T21M\_%' and id > (select id_max from t21m_ini)) >= 3 * ((select count(*) from teste.comandos21((select migracao from t21m_arq)))
                                                                              + (select count(*) from teste.comandos21((select reversao from t21m_arq)))),
  'M1: depois da migração: cadeia íntegra (elos e hashes de todos os eventos gravados durante as duas aplicações) e verificação "íntegra"');
select teste.v21(teste.estado21() = (select estado from t21m_ini),
  'M1: estado final (funções, gatilhos, índices, privilégios, colunas) igual ao de antes da reversão');
-- 3) evento que uma transação encerrada deixou sem elo (gatilho do commit desligado à força só para o teste): a verificação
--    não acusa "violada" e o próximo commit do município o encadeia (reparo automático)
select teste.dblink_exec('t21q', 'begin; alter table public.dfp_auditoria disable trigger dfp_auditoria_encadear_commit; '
  || 'do $e$ begin perform app.auditar(''T21M_SEM_ELO'', ''teste'', ''orfao'', ''{}''::jsonb, ''manaus-am'', ''sistema''); end $e$; '
  || 'alter table public.dfp_auditoria enable trigger dfp_auditoria_encadear_commit; commit;') is not null;
do $$ declare r jsonb := (select x from teste.dblink('t21v', 'select public.dfp_verificar_cadeia_auditoria(200000)::text') as t(x text))::jsonb; begin
  perform teste.v21((select count(*) from public.dfp_auditoria where seq_cadeia = 0 and hash = '' and acao = 'T21M_SEM_ELO' and id > (select id_max from t21m_ini)) = 1
    and r->>'status' = 'integra' and (r->>'pendentes_sem_elo')::int = 1,
    'M1: evento confirmado sem elo não faz a verificação acusar "violada" (fica contado à parte): ' || r::text);
end $$;
select teste.dblink_exec('t21q', format('do $e$ begin perform app.auditar(%L, ''teste'', ''orfao'', ''{}''::jsonb, ''manaus-am'', ''sistema''); end $e$', 'T21M_DEPOIS_SEM_ELO')) is not null;
do $$ declare r jsonb := (select x from teste.dblink('t21v', 'select public.dfp_verificar_cadeia_auditoria(200000)::text') as t(x text))::jsonb; begin
  perform teste.v21(not exists (select 1 from public.dfp_auditoria where seq_cadeia = 0 or hash = '')
    and (select a.seq_cadeia < b.seq_cadeia from public.dfp_auditoria a, public.dfp_auditoria b, t21m_ini i
          where a.acao = 'T21M_SEM_ELO' and b.acao = 'T21M_DEPOIS_SEM_ELO' and a.id > i.id_max and b.id > i.id_max)
    and teste.cadeia21('manaus-am', (select seq_m from t21m_ini)) = 0 and r->>'status' = 'integra' and not (r ? 'pendentes_sem_elo'),
    'M1: o próximo commit do município encadeia o evento que ficou sem elo, na ordem de gravação; cadeia íntegra: ' || r::text);
end $$;
do $$ declare c text; begin
  foreach c in array array['t21m', 't21l', 't21q', 't21v'] loop perform teste.dblink_disconnect(c); end loop;
end $$;
drop function teste.aplicar21(text, text);
drop function teste.exec21(text);
drop function teste.estado21();
drop function teste.comandos21(text);
drop function teste.achar21(bytea, bytea, integer);
drop function teste.conexao21();
drop extension dblink;
do $$ begin
  if exists (select 1 from public.dfp_auditoria where seq_cadeia = 0 or hash = '') then raise exception 'FALHOU: parte 3 do teste 21 deixou evento sem elo'; end if;
  raise notice 'ok: parte 3 do teste 21 concluída (migração aplicada como antes; trilha de auditoria preservada e íntegra)';
end $$;
