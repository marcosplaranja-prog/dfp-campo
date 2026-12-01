-- =====================================================================
-- Testes v2.13.1 — DEPARTAMENTO DO FISCAL e CORREÇÃO DO "DEFINITIVO" (hotfix E0 da revisão da integração).
--   Departamento: vínculo do servidor, gatilho da demanda (segue o fiscal designado; payload ignorado), leitura restrita
--   do fiscal (política, histórico do contribuinte, dossiê), alteração só pela chefia/admin com auditoria, redistribuição
--   e município sem multi-fiscalização ou com uma fiscalização (comportamento da 2.13).
--   Definitivo: decisão IMPROCEDENTE/PARCIAL sem ciência não é definitiva; lançar com 0 conectores do tributário falha;
--   multa.definitiva não vai a conector genérico; LANCADO só com lançamento que chegou a um conector.
--   Revisão independente da 2.13.1: o fiscal vê e corrige as PRÓPRIAS concluídas/devolvidas de outro departamento; remanejar
--   o fiscal não muda a versão das fichas (sem "conflito" no aparelho); validar a concluída mantém o departamento da época;
--   servidor de fiscalização desativada continua editável; dossiê mostra documento de outro departamento só com o mínimo;
--   "Cadastro BIC/REGIN/e-Cidade" que assina multa.definitiva conta como tributário; eventos PENDENTE e ENVIANDO do genérico
--   saem da fila e o auto lançado só para o genérico volta a DEFINITIVO; renovação da ciência e relatório usam o mesmo
--   critério de "lançado".
-- Roda depois do 15 (Niterói com Posturas + Obras ativas e o módulo Multi-Fiscalizações; usuários dos testes anteriores).
-- Ao final devolve o estado (departamentos, fiscalizações, conectores) e apaga os dados próprios deste teste.
-- =====================================================================
\set ON_ERROR_STOP 1
\set uid_admin '11111111-1111-1111-1111-111111111111'
\set uid_coord '22222222-2222-2222-2222-222222222222'
\set uid_fa    '33333333-3333-3333-3333-333333333333'
\set uid_fb    '44444444-4444-4444-4444-444444444444'
\set uid_dir   'd1d1d1d1-0000-4000-8000-000000000006'
\set uid_fc    'c1c1c1c1-0000-4000-8000-000000000007'
\set uid_m_fis '77777777-7777-7777-7777-777777777777'
\set uid_fo    '16161616-0000-4000-8000-000000000016'

reset role;
select set_config('request.jwt.claim.sub', '', false);
-- estado conhecido: módulos usados aqui ligados em Niterói; Obras ativa ao lado de Posturas
select teste.modulo(k, true) from unnest(array['multi_fiscalizacoes', 'painel_gestor', 'dossie_reincidencia', 'contencioso']) k;
insert into public.tenant_fiscalizacoes (tenant_id, tipo_key, nome_exibicao, ativo)
select t.id, 'obras', 'Fiscalização de Obras', true from public.tenants t where t.slug = 'niteroi-rj'
on conflict (tenant_id, tipo_key) do update set ativo = true;
-- 2.14 presente? (a migração de cobrança troca a situação do auto e o lançamento pelas versões completas)
select exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'dfp_contencioso'
               and column_name = 'ciencia_decisao_em') as v214 \gset
select set_config('teste.v214', :'v214', false);
-- simula, dentro do usuário da sessão, um caminho SECURITY DEFINER qualquer tentando trocar o departamento
create or replace function teste.forcar_departamento(p_id text, p_key text) returns void language sql security definer set search_path = '' as $$
  update public.dfp_servidores set fiscalizacao_tipo_key = p_key where id = p_id $$;
grant execute on function teste.forcar_departamento(text, text) to authenticated;
-- situação do auto (app.situacao_auto é interna) para as asserções feitas na sessão da chefia
create or replace function teste.sit16(p_id text, p_dias integer default 0) returns text language sql security definer set search_path = '' as $$
  select app.situacao_auto(d, current_date + p_dias, 30) from public.dfp_documentos d where d.id = p_id $$;
grant execute on function teste.sit16(text, integer) to authenticated;

-- ------------------------------------------------------------------ 1. vínculo do servidor (coluna, carga, regra)
do $$ begin
  if exists (select 1 from public.dfp_servidores where coalesce(fiscalizacao_tipo_key, '') = '') then raise exception 'FALHOU: servidor sem departamento'; end if;
  if (select fiscalizacao_tipo_key from public.dfp_servidores where id = 'u_fa') <> 'posturas' then raise exception 'FALHOU: departamento padrão (Posturas)'; end if;
  if not app.departamento_restrito('niteroi-rj') then raise exception 'FALHOU: Niterói (módulo + 2 fiscalizações) restringe por departamento'; end if;
  if app.departamento_restrito('manaus-am') then raise exception 'FALHOU: Manaus (sem o módulo) não restringe'; end if;
  -- cadastro direto com departamento inexistente no município recebe a fiscalização padrão (subtransação desfeita)
  begin
    insert into public.dfp_servidores (id, tenant_id, nome, role, email, fiscalizacao_tipo_key)
    values ('u_t16_tmp', 'niteroi-rj', 'TEMP', 'fiscal', 'temp16@niteroi.rj.gov.br', 'meio_ambiente');
    if (select fiscalizacao_tipo_key from public.dfp_servidores where id = 'u_t16_tmp') <> 'posturas' then raise exception 'FALHOU: cadastro com fiscalização inativa'; end if;
    raise exception 'desfazer';
  exception when others then if sqlerrm <> 'desfazer' then raise; end if;
  end;
  raise notice 'ok: todo servidor tem departamento (padrão Posturas); Niterói restringe, Manaus não; cadastro com fiscalização inativa vai para a padrão';
end $$;

-- admin cadastra o fiscal de Obras (campo "fiscalizacao" no cadastro); só fiscalização ativa
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_salvar_servidor('{"nome": "Fiscal Tributos", "email": "trib16@niteroi.rj.gov.br", "role": "fiscal", "fiscalizacao": "tributos"}')$q$, 'fiscalização ativa');
select teste.deve_falhar($q$select public.dfp_admin_salvar_servidor('{"nome": "Fiscal X", "email": "x16@niteroi.rj.gov.br", "role": "fiscal", "fiscalizacao": "xyz"}')$q$, 'fiscalização ativa');
do $$ declare r jsonb; begin
  r := public.dfp_admin_salvar_servidor('{"id": "u_f16o", "nome": "Fiscal Obras Dezesseis", "matricula": "1616", "email": "fiscal.obras16@niteroi.rj.gov.br", "coord": "Licenciamento", "role": "fiscal", "fiscalizacao": "obras"}');
  if r->>'fiscalizacao' <> 'obras' then raise exception 'FALHOU: cadastro com departamento %', r; end if;
  -- o app atual não manda o campo: editar o cadastro mantém o departamento
  r := public.dfp_admin_salvar_servidor('{"id": "u_f16o", "nome": "Fiscal Obras Dezesseis", "matricula": "1616", "email": "fiscal.obras16@niteroi.rj.gov.br", "coord": "Licenciamento", "role": "fiscal"}');
  if r->>'fiscalizacao' <> 'obras' then raise exception 'FALHOU: edição sem o campo trocou o departamento %', r; end if;
  raise notice 'ok: admin cadastra o fiscal de Obras (só fiscalização ativa); editar sem o campo mantém o departamento';
end $$;
reset role;
insert into auth.users (id, email) values (:'uid_fo', 'fiscal.obras16@niteroi.rj.gov.br') on conflict (id) do nothing;

-- perfil: o app sabe o departamento e se ele restringe
select set_config('request.jwt.claim.sub', :'uid_fo', false);
set role authenticated;
do $$ declare r jsonb := public.dfp_meu_perfil(); begin
  if r->'servidor'->>'fiscalizacao' <> 'obras' or not (r->>'departamento_restrito')::boolean or coalesce(r->'servidor'->>'fiscalizacao_nome', '') = '' then
    raise exception 'FALHOU: perfil com o departamento %', r; end if;
  raise notice 'ok: perfil traz o departamento do fiscal (Obras) e que ele restringe (o app esconde chips e seletor)';
end $$;

-- ------------------------------------------------------------------ 2. o fiscal não altera o próprio departamento
select teste.deve_falhar($q$select public.dfp_servidor_definir_departamento('u_f16o', 'posturas')$q$, 'definido pela chefia');
select teste.deve_falhar($q$update public.dfp_servidores set fiscalizacao_tipo_key = 'posturas' where id = 'u_f16o'$q$, 'permission denied');
select teste.deve_falhar($q$select public.dfp_admin_salvar_servidor('{"id": "u_f16o", "email": "fiscal.obras16@niteroi.rj.gov.br", "fiscalizacao": "posturas"}')$q$, 'apenas administradores');
select teste.deve_falhar($q$select teste.forcar_departamento('u_f16o', 'posturas')$q$, 'definido pela chefia');
reset role;
do $$ begin
  if (select fiscalizacao_tipo_key from public.dfp_servidores where id = 'u_f16o') <> 'obras' then raise exception 'FALHOU: departamento mudou'; end if;
  raise notice 'ok: o fiscal não troca o próprio departamento (RPC, tabela, cadastro do admin nem função de terceiros)';
end $$;

-- ------------------------------------------------------------------ 3. demanda criada pelo fiscal herda o departamento; payload ignorado
select set_config('request.jwt.claim.sub', :'uid_fo', false);
set role authenticated;
do $$ declare r jsonb; v integer; begin
  r := public.dfp_salvar_demanda('{"id": "d16_o1", "fiscalId": "u_f16o", "status": "Cadastrada", "razaoSocial": "Obra Dezesseis Ltda", "cnpj": "16.000.001/0001-16", "bairro": "Bairro Dezesseis", "endereco": "Rua Dezesseis, 16", "fiscalizacao": "posturas"}', null);
  if r->>'status' <> 'ok' or r->'demanda'->>'fiscalizacao' <> 'obras' then raise exception 'FALHOU: ficha do fiscal de Obras %', r; end if;
  if (select fiscalizacao_tipo_key from public.dfp_demandas where id = 'd16_o1') <> 'obras' then raise exception 'FALHOU: coluna do departamento'; end if;
  select versao into v from public.dfp_demandas where id = 'd16_o1';
  r := public.dfp_salvar_demanda('{"id": "d16_o1", "fiscalId": "u_f16o", "status": "Em atendimento", "razaoSocial": "Obra Dezesseis Ltda", "cnpj": "16.000.001/0001-16", "bairro": "Bairro Dezesseis", "endereco": "Rua Dezesseis, 16", "fiscalizacao": "posturas"}', v);
  if (select fiscalizacao_tipo_key || '/' || (payload->>'fiscalizacao') from public.dfp_demandas where id = 'd16_o1') <> 'obras/obras' then
    raise exception 'FALHOU: atualização com outra fiscalização no payload'; end if;
  raise notice 'ok: ficha criada pelo fiscal de Obras fica em Obras; "fiscalizacao" diferente no payload é ignorada (criação e atualização)';
end $$;
reset role;

-- a direção põe o coordenador em Obras (para a regra "fila geral sem informação = departamento da chefia")
select set_config('request.jwt.claim.sub', :'uid_dir', false);
set role authenticated;
select (public.dfp_servidor_definir_departamento('u_coord', 'obras', 'Coordenação também responde por Obras')->>'alterado')::boolean as coord_em_obras;
reset role;
-- a chefia designa ao fiscal de Posturas: vale o departamento do fiscal, não o payload
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_salvar_demanda('{"id": "d16_p1", "fiscalId": "u_fa", "status": "Cadastrada", "razaoSocial": "Bar Dezesseis", "cnpj": "16.000.001/0001-16", "bairro": "Bairro Dezesseis", "endereco": "Rua Dezesseis, 160", "fiscalizacao": "obras"}', null);
  if (select fiscalizacao_tipo_key from public.dfp_demandas where id = 'd16_p1') <> 'posturas' or r->'demanda'->>'fiscalizacao' <> 'posturas' then
    raise exception 'FALHOU: demanda designada ao fiscal de Posturas %', r; end if;
  -- fila geral (sem fiscal): vale o informado pela chefia; sem informação, o departamento de quem cria (coordenador em Obras)
  perform public.dfp_salvar_demanda('{"id": "d16_fila_inf", "status": "Cadastrada", "razaoSocial": "Fila Informada", "bairro": "Bairro Dezesseis", "fiscalizacao": "posturas"}', null);
  perform public.dfp_salvar_demanda('{"id": "d16_fila_chefia", "status": "Cadastrada", "razaoSocial": "Fila Chefia", "bairro": "Bairro Dezesseis"}', null);
  if (select string_agg(fiscalizacao_tipo_key, ',' order by id) from public.dfp_demandas where id in ('d16_fila_chefia', 'd16_fila_inf')) <> 'obras,posturas' then
    raise exception 'FALHOU: fila geral (informado pela chefia / departamento da chefia)'; end if;
  raise notice 'ok: chefia designa ao fiscal de Posturas → Posturas (payload ignorado); fila geral: o informado pela chefia, senão o da chefia';
end $$;
select teste.deve_falhar($q$select public.dfp_salvar_demanda('{"id": "d16_fila_x", "status": "Cadastrada", "razaoSocial": "Fila Inativa", "fiscalizacao": "meio_ambiente"}', null)$q$, 'inválida ou inativa');
reset role;

-- ------------------------------------------------------------------ 4. fiscal de Obras não lê demanda de Posturas
select set_config('request.jwt.claim.sub', :'uid_fo', false);
set role authenticated;
do $$ declare r jsonb; begin
  if (select count(*) from public.dfp_demandas where id in ('d16_p1', 'd16_fila_inf')) <> 0 then raise exception 'FALHOU: fiscal de Obras leu demanda de Posturas'; end if;
  if (select count(*) from public.dfp_demandas where id = 'd16_o1') <> 1 then raise exception 'FALHOU: fiscal não vê a própria demanda'; end if;
  r := public.dfp_historico_contribuinte('16.000.001/0001-16');
  if not exists (select 1 from jsonb_array_elements(r) x where x->>'id' = 'd16_o1') or exists (select 1 from jsonb_array_elements(r) x where x->>'id' = 'd16_p1') then
    raise exception 'FALHOU: histórico do contribuinte do fiscal de Obras %', r; end if;
  r := public.dfp_dossie(null, '16.000.001/0001-16');
  if not exists (select 1 from jsonb_array_elements(r->'linha_tempo') x where x->>'id' = 'd16_o1')
     or exists (select 1 from jsonb_array_elements(r->'linha_tempo') x where x->>'id' = 'd16_p1') then
    raise exception 'FALHOU: dossiê do fiscal de Obras mostra demanda de Posturas %', r->'linha_tempo'; end if;
  raise notice 'ok: fiscal de Obras não lê demanda de Posturas (tabela, histórico do contribuinte e dossiê)';
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fb', false);   -- fiscal de Posturas de outra coordenação
set role authenticated;
do $$ declare r jsonb := public.dfp_historico_contribuinte('16.000.001/0001-16'); begin
  if not exists (select 1 from jsonb_array_elements(r) x where x->>'id' = 'd16_p1') or exists (select 1 from jsonb_array_elements(r) x where x->>'id' = 'd16_o1') then
    raise exception 'FALHOU: histórico do fiscal de Posturas %', r; end if;
  raise notice 'ok: fiscal de Posturas vê no histórico só as demandas de Posturas do contribuinte';
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ declare r jsonb := public.dfp_historico_contribuinte('16.000.001/0001-16'); begin
  if (select count(*) from jsonb_array_elements(r) x where x->>'id' in ('d16_o1', 'd16_p1')) <> 2 then raise exception 'FALHOU: chefia vê todos os departamentos %', r; end if;
  r := public.dfp_dossie(null, '16.000.001/0001-16');
  if (select count(*) from jsonb_array_elements(r->'linha_tempo') x where x->>'id' in ('d16_o1', 'd16_p1')) <> 2 then raise exception 'FALHOU: dossiê da chefia'; end if;
  raise notice 'ok: a chefia continua vendo todos os departamentos (histórico e dossiê)';
end $$;
reset role;

-- documentos do mesmo alvo (dossiê): o de Posturas aparece ao fiscal de Obras só com o mínimo (sem o texto da exigência) e a
-- intimação vencida de Posturas não vira "Lavrar Auto (hipótese A)" para ele; a chefia vê tudo (revisão independente 2.13.1)
set session_replication_role = replica;
insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome, razao_social, cnpj,
                                   inscricao, endereco, data_fato, emitido_em, payload, demanda_id, alvo_id, prazo_vencimento)
select x.id, 'niteroi-rj', 'INTIMAÇÃO', 2026, x.seq, x.num, x.cod, 'ASSINADO', x.fiscal, x.nome, 'Bar Dezesseis', '16000001000116', '', 'Rua Dezesseis, 160',
       current_date - 30, now() - interval '30 days', jsonb_build_object('exigencia', x.exig), x.dem,
       (select d.alvo_id from public.dfp_demandas d where d.id = 'd16_p1'), current_date - 5
  from (values ('t16_dos_post', 9951, 'INT-2026-9951', 'DOSSIE9951', 'u_fa', 'FISCAL A', 'Retirar as mesas do passeio (sigilo de Posturas)', 'd16_p1'),
               ('t16_dos_obra', 9952, 'INT-2026-9952', 'DOSSIE9952', 'u_f16o', 'FISCAL OBRAS', 'Apresentar o alvará da obra', 'd16_o1')) as x(id, seq, num, cod, fiscal, nome, exig, dem)
on conflict (id) do nothing;
set session_replication_role = origin;
select set_config('request.jwt.claim.sub', :'uid_fo', false);
set role authenticated;
do $$ declare r jsonb; x jsonb; begin
  r := public.dfp_dossie(null, '16.000.001/0001-16');
  select e into x from jsonb_array_elements(r->'linha_tempo') e where e->>'id' = 't16_dos_post';
  if x is null or x ? 'detalhe' or coalesce((x->>'outro_departamento')::boolean, false) is not true or x->>'departamento' <> 'posturas' then
    raise exception 'FALHOU: documento de Posturas no dossiê do fiscal de Obras (%)', x; end if;
  if r::text like '%sigilo de Posturas%' then raise exception 'FALHOU: texto da exigência de Posturas chegou ao fiscal de Obras'; end if;
  if exists (select 1 from jsonb_array_elements(r->'alertas'->'intimacoes_vencidas') e where e->>'id' = 't16_dos_post') then
    raise exception 'FALHOU: intimação vencida de Posturas oferecida ao fiscal de Obras'; end if;
  if not exists (select 1 from jsonb_array_elements(r->'alertas'->'intimacoes_vencidas') e where e->>'id' = 't16_dos_obra' and e->>'exigencia' like 'Apresentar%')
     or not exists (select 1 from jsonb_array_elements(r->'linha_tempo') e where e->>'id' = 't16_dos_obra' and e->>'detalhe' like 'Apresentar%') then
    raise exception 'FALHOU: documento do próprio departamento no dossiê %', r; end if;
  if not (r->'alertas'->>'reincidente')::boolean then raise exception 'FALHOU: reincidência entre departamentos'; end if;
  raise notice 'ok: dossiê do fiscal de Obras: documento de Posturas só com o mínimo (sem a exigência) e sem "hipótese A"; o de Obras completo; reincidência continua';
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ declare r jsonb := public.dfp_dossie(null, '16.000.001/0001-16'); begin
  if not exists (select 1 from jsonb_array_elements(r->'linha_tempo') e where e->>'id' = 't16_dos_post' and e->>'detalhe' like 'Retirar%')
     or not exists (select 1 from jsonb_array_elements(r->'alertas'->'intimacoes_vencidas') e where e->>'id' = 't16_dos_post') then
    raise exception 'FALHOU: dossiê da chefia com o documento de Posturas %', r; end if;
  raise notice 'ok: a chefia vê no dossiê os documentos de todos os departamentos, completos';
end $$;
reset role;

-- registro com departamento antigo: o fiscal continua vendo as PRÓPRIAS demandas de outro departamento (concluídas inclusive:
-- devolvidas pela chefia esperam correção dele) — revisão independente 2.13.1; as de outros fiscais seguem invisíveis
set session_replication_role = replica;
insert into public.dfp_demandas (id, tenant_id, fiscal_id, razao_social, bairro, status, fiscalizacao_tipo_key, payload) values
  ('d16_leg_aberta', 'niteroi-rj', 'u_f16o', 'Legado Aberta', 'Bairro Dezesseis', 'Cadastrada', 'posturas', '{"fiscalizacao": "posturas"}'),
  ('d16_leg_concl', 'niteroi-rj', 'u_f16o', 'Legado Concluída', 'Bairro Dezesseis', 'Concluída', 'posturas', '{"fiscalizacao": "posturas"}')
on conflict (id) do nothing;
set session_replication_role = origin;
select set_config('request.jwt.claim.sub', :'uid_fo', false);
set role authenticated;
do $$ begin
  if (select count(*) from public.dfp_demandas where id = 'd16_leg_concl') <> 1 then raise exception 'FALHOU: concluída do próprio fiscal (outro departamento) sumiu da tela dele'; end if;
  if (select count(*) from public.dfp_demandas where id = 'd16_leg_aberta') <> 1 then raise exception 'FALHOU: demanda em aberto designada sumiu'; end if;
  if (select count(*) from public.dfp_demandas where id = 'd16_p1') <> 0 then raise exception 'FALHOU: demanda de outro fiscal visível'; end if;
  raise notice 'ok: o fiscal vê as próprias demandas de outro departamento (em aberto e concluídas); as de outros fiscais não';
end $$;
reset role;
select set_config('request.jwt.claim.sub', '', false);
do $$ declare n integer; v integer := (select versao from public.dfp_demandas where id = 'd16_leg_aberta'); begin
  n := app.departamento_alinhar('niteroi-rj');
  if n < 1 or (select fiscalizacao_tipo_key from public.dfp_demandas where id = 'd16_leg_aberta') <> 'obras'
     or (select fiscalizacao_tipo_key from public.dfp_demandas where id = 'd16_leg_concl') <> 'posturas' then
    raise exception 'FALHOU: alinhamento das demandas em aberto (%)', n; end if;
  if (select versao from public.dfp_demandas where id = 'd16_leg_aberta') <> v then
    raise exception 'FALHOU: alinhamento (carga inicial) mudou a versão da ficha — o fiscal sem sinal teria conflito'; end if;
  if app.departamento_alinhar('niteroi-rj') <> 0 then raise exception 'FALHOU: alinhamento não é idempotente'; end if;
  raise notice 'ok: alinhamento leva as em aberto para o departamento do fiscal sem mudar a versão (concluídas guardam o da época); 2ª vez não muda nada';
end $$;

-- ------------------------------------------------------------------ 5. redistribuição muda o departamento (auditado)
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_rebalancear_demandas(array['d16_p1'], 'u_f16o', 'Demanda é de obra irregular');
  if (r->>'movidas')::int <> 1 then raise exception 'FALHOU: rebalancear %', r; end if;
  if (select fiscalizacao_tipo_key || '/' || (payload->>'fiscalizacao') from public.dfp_demandas where id = 'd16_p1') <> 'obras/obras' then
    raise exception 'FALHOU: redistribuição para o fiscal de Obras não mudou o departamento'; end if;
  -- de volta pela ficha (dfp_salvar_demanda) ao fiscal de Posturas
  r := public.dfp_salvar_demanda('{"id": "d16_p1", "fiscalId": "u_fa", "status": "Cadastrada", "razaoSocial": "Bar Dezesseis", "cnpj": "16.000.001/0001-16", "bairro": "Bairro Dezesseis", "endereco": "Rua Dezesseis, 160", "fiscalizacao": "obras"}', null);
  if (select fiscalizacao_tipo_key from public.dfp_demandas where id = 'd16_p1') <> 'posturas' then raise exception 'FALHOU: redistribuição pela ficha'; end if;
  raise notice 'ok: redistribuir para fiscal de outro departamento muda o departamento da demanda (lote e ficha)';
end $$;
reset role;
do $$ begin
  if (select count(*) from public.dfp_auditoria a where a.acao = 'DEMANDA_DEPARTAMENTO_ALTERADO' and a.entidade_id = 'd16_p1' and a.servidor_id = 'u_coord'
        and ((a.detalhes->>'de' = 'posturas' and a.detalhes->>'para' = 'obras' and a.detalhes->>'fiscal' = 'u_f16o')
          or (a.detalhes->>'de' = 'obras' and a.detalhes->>'para' = 'posturas' and a.detalhes->>'fiscal' = 'u_fa'))) <> 2 then
    raise exception 'FALHOU: auditoria da mudança de departamento da demanda'; end if;
  raise notice 'ok: mudança de departamento da demanda auditada (de, para, fiscal, quem fez)';
end $$;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ begin
  if (select count(*) from public.dfp_demandas where id = 'd16_p1') <> 1 then raise exception 'FALHOU: fiscal de Posturas recebeu de volta e não vê'; end if;
  raise notice 'ok: o fiscal de Posturas volta a ver a demanda devolvida a ele';
end $$;
reset role;

-- ------------------------------------------------------------------ 6. chefia altera o departamento (auditado); demandas em aberto acompanham
set session_replication_role = replica;
insert into public.dfp_demandas (id, tenant_id, fiscal_id, razao_social, bairro, status, fiscalizacao_tipo_key, payload) values
  ('d16_c_aberta', 'niteroi-rj', 'u_fc', 'Fiscal C Aberta', 'Bairro Dezesseis', 'Em atendimento', 'posturas', '{"fiscalizacao": "posturas"}'),
  ('d16_c_concl', 'niteroi-rj', 'u_fc', 'Fiscal C Concluída', 'Bairro Dezesseis', 'Concluída', 'posturas', '{"fiscalizacao": "posturas"}')
on conflict (id) do nothing;
set session_replication_role = origin;
-- antes do remanejamento: ficha concluída pelo fiscal C e devolvida pela chefia como "Não Validada" (espera correção dele)
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select (public.dfp_salvar_demanda('{"id": "d16_c_nv", "fiscalId": "u_fc", "status": "Cadastrada", "razaoSocial": "Fiscal C Devolvida", "bairro": "Bairro Dezesseis"}', null)->>'status') as nv_criada;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fc', false);
set role authenticated;
select (public.dfp_salvar_demanda('{"id": "d16_c_nv", "fiscalId": "u_fc", "status": "Concluída", "razaoSocial": "Fiscal C Devolvida", "bairro": "Bairro Dezesseis"}', null)->>'status') as nv_concluida;
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select (public.dfp_salvar_demanda('{"id": "d16_c_nv", "fiscalId": "u_fc", "status": "Concluída", "razaoSocial": "Fiscal C Devolvida", "bairro": "Bairro Dezesseis", "validacaoStatus": "Não Validada", "validacaoParecer": "Faltou a foto da fachada"}', null)->>'status') as nv_devolvida;
reset role;
-- versão antes do remanejamento (o fiscal pode estar editando sem sinal sobre ela)
select set_config('teste.versao_c_aberta', (select versao::text from public.dfp_demandas where id = 'd16_c_aberta'), false);
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_servidor_definir_departamento('u_fb', 'obras', 'teste')$q$, 'própria coordenação');
select teste.deve_falhar($q$select public.dfp_servidor_definir_departamento('u_fc', 'tributos', 'teste')$q$, 'fiscalização ativa');
do $$ declare r jsonb; begin
  r := public.dfp_servidor_definir_departamento('u_fc', 'obras', 'Remanejado para a equipe de Obras');
  if not (r->>'alterado')::boolean or (r->>'demandas_movidas')::int < 1 or r->>'de' <> 'posturas' then raise exception 'FALHOU: chefia altera %', r; end if;
  perform set_config('teste.movidas_fc', r->>'demandas_movidas', false);
  if (select fiscalizacao_tipo_key from public.dfp_demandas where id = 'd16_c_aberta') <> 'obras'
     or (select fiscalizacao_tipo_key from public.dfp_demandas where id = 'd16_c_concl') <> 'posturas'
     or (select fiscalizacao_tipo_key from public.dfp_demandas where id = 'd16_c_nv') <> 'posturas' then
    raise exception 'FALHOU: em aberto acompanha / concluída guarda o departamento da época'; end if;
  r := public.dfp_servidor_definir_departamento('u_fc', 'obras');
  if (r->>'alterado')::boolean then raise exception 'FALHOU: mesmo departamento não altera'; end if;
  raise notice 'ok: coordenador muda o departamento do fiscal da equipe (não o de outra coordenação; só fiscalização ativa); a em aberto acompanha';
end $$;
reset role;
do $$ begin
  -- o departamento que acompanha o fiscal é ajuste do sistema: não muda a versão (o aparelho do fiscal não vê "conflito")
  if (select versao::text from public.dfp_demandas where id = 'd16_c_aberta') <> current_setting('teste.versao_c_aberta') then
    raise exception 'FALHOU: remanejar o fiscal mudou a versão da ficha em aberto (o fiscal sem sinal teria conflito)'; end if;
  raise notice 'ok: remanejar o fiscal não muda a versão das fichas em aberto dele';
end $$;
select set_config('request.jwt.claim.sub', :'uid_dir', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_servidor_definir_departamento('u_fb', 'obras', 'Apoio temporário a Obras');
  if not (r->>'alterado')::boolean then raise exception 'FALHOU: direção altera qualquer servidor %', r; end if;
  r := public.dfp_servidor_definir_departamento('u_fb', 'posturas', 'Fim do apoio');
  raise notice 'ok: a direção altera o departamento de servidor de qualquer coordenação';
end $$;
reset role;
do $$ begin
  if not exists (select 1 from public.dfp_auditoria a where a.acao = 'SERVIDOR_DEPARTAMENTO_ALTERADO' and a.entidade_id = 'u_fc' and a.servidor_id = 'u_coord'
                  and a.detalhes->>'de' = 'posturas' and a.detalhes->>'para' = 'obras' and a.detalhes->>'motivo' = 'Remanejado para a equipe de Obras'
                  and a.detalhes->>'demandas_movidas' = current_setting('teste.movidas_fc')) then raise exception 'FALHOU: auditoria da alteração pela chefia'; end if;
  if (select count(*) from public.dfp_auditoria a where a.acao = 'SERVIDOR_DEPARTAMENTO_ALTERADO' and a.entidade_id = 'u_fb' and a.servidor_id = 'u_dir') <> 2 then
    raise exception 'FALHOU: auditoria da direção'; end if;
  if exists (select 1 from public.dfp_auditoria a where a.acao = 'SERVIDOR_DEPARTAMENTO_ALTERADO' and a.servidor_id in ('u_fa', 'u_f16o')) then
    raise exception 'FALHOU: há alteração de departamento feita por fiscal'; end if;
  raise notice 'ok: SERVIDOR_DEPARTAMENTO_ALTERADO auditado (de, para, motivo, demandas movidas, quem fez)';
end $$;
-- o fiscal remanejado vê a demanda que o acompanhou E as próprias concluídas de Posturas; corrige a devolvida e sincroniza
-- a edição feita sem sinal sobre a versão anterior ao remanejamento (revisão independente 2.13.1)
select set_config('request.jwt.claim.sub', :'uid_fc', false);
set role authenticated;
do $$ declare r jsonb; begin
  if (select count(*) from public.dfp_demandas where id in ('d16_c_aberta', 'd16_c_concl', 'd16_c_nv')) <> 3 then
    raise exception 'FALHOU: visão do fiscal remanejado (em aberto, concluída e devolvida)'; end if;
  r := public.dfp_salvar_demanda('{"id": "d16_c_nv", "fiscalId": "u_fc", "status": "Concluída", "razaoSocial": "Fiscal C Devolvida", "bairro": "Bairro Dezesseis", "obsFiscal": "Foto da fachada incluída"}',
                                 (select versao from public.dfp_demandas where id = 'd16_c_nv'));
  if r->>'status' <> 'ok' or r->>'validacao_status' <> 'Pendente' then raise exception 'FALHOU: correção da devolvida pelo fiscal remanejado %', r; end if;
  if (select fiscalizacao_tipo_key from public.dfp_demandas where id = 'd16_c_nv') <> 'posturas' then
    raise exception 'FALHOU: a correção da devolvida mudou o departamento da época'; end if;
  r := public.dfp_salvar_demanda('{"id": "d16_c_aberta", "fiscalId": "u_fc", "status": "Em atendimento", "razaoSocial": "Fiscal C Aberta (editada sem sinal)", "bairro": "Bairro Dezesseis", "fiscalizacao": "posturas"}',
                                 current_setting('teste.versao_c_aberta')::integer);
  if r->>'status' <> 'ok' or (select fiscalizacao_tipo_key from public.dfp_demandas where id = 'd16_c_aberta') <> 'obras' then
    raise exception 'FALHOU: edição sem sinal anterior ao remanejamento virou conflito %', r; end if;
  raise notice 'ok: o fiscal remanejado vê a em aberto, a concluída e a devolvida de Posturas; corrige a devolvida (fica em Posturas) e sincroniza a edição feita sem sinal';
end $$;
reset role;
-- validar a concluída de fiscal remanejado não move o histórico para o departamento novo
select set_config('request.jwt.claim.sub', :'uid_dir', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_salvar_demanda('{"id": "d16_c_concl", "fiscalId": "u_fc", "status": "Concluída", "razaoSocial": "Fiscal C Concluída", "bairro": "Bairro Dezesseis", "validacaoStatus": "Validada"}', null);
  if r->>'status' <> 'ok' or (select validacao_status from public.dfp_demandas where id = 'd16_c_concl') <> 'Validada' then raise exception 'FALHOU: validação %', r; end if;
  if (select fiscalizacao_tipo_key from public.dfp_demandas where id = 'd16_c_concl') <> 'posturas' then
    raise exception 'FALHOU: validar a concluída moveu o departamento da época'; end if;
  raise notice 'ok: validar a concluída do fiscal remanejado mantém o departamento da época';
end $$;
reset role;
do $$ begin
  if exists (select 1 from public.dfp_auditoria a where a.acao = 'DEMANDA_DEPARTAMENTO_ALTERADO' and a.entidade_id in ('d16_c_concl', 'd16_c_nv')) then
    raise exception 'FALHOU: concluída de fiscal remanejado registrou mudança de departamento'; end if;
  raise notice 'ok: nenhuma concluída do fiscal remanejado mudou de departamento (auditoria)';
end $$;

-- ------------------------------------------------------------------ 7. sem multi-fiscalização ou com UMA fiscalização: igual à 2.13
select set_config('request.jwt.claim.sub', :'uid_m_fis', false);   -- Manaus: plano sem o módulo
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_salvar_demanda('{"id": "d16_m1", "fiscalId": "m_fis", "status": "Cadastrada", "razaoSocial": "Manaus Dezesseis", "fiscalizacao": "obras"}', null);
  if (select fiscalizacao_tipo_key from public.dfp_demandas where id = 'd16_m1') <> 'obras' or r->'demanda'->>'fiscalizacao' <> 'obras' then
    raise exception 'FALHOU: Manaus mudou de comportamento %', r; end if;
  if (public.dfp_meu_perfil()->>'departamento_restrito')::boolean then raise exception 'FALHOU: perfil de Manaus restrito'; end if;
  if (select count(*) from public.dfp_demandas where id = 'd16_m1') <> 1 then raise exception 'FALHOU: fiscal de Manaus não lê a própria demanda'; end if;
  raise notice 'ok: município sem o módulo Multi-Fiscalizações: tudo como na 2.13 (payload define a fiscalização; nada restringe)';
end $$;
reset role;
select set_config('request.jwt.claim.sub', '', false);
update public.tenant_fiscalizacoes f set ativo = false from public.tenants t where t.id = f.tenant_id and t.slug = 'niteroi-rj' and f.tipo_key = 'obras';
select set_config('request.jwt.claim.sub', :'uid_fo', false);   -- fiscal de Obras com Obras desativada: Niterói fica com UMA fiscalização
set role authenticated;
do $$ declare r jsonb; begin
  if (public.dfp_meu_perfil()->>'departamento_restrito')::boolean then raise exception 'FALHOU: uma fiscalização ativa não restringe'; end if;
  r := public.dfp_salvar_demanda('{"id": "d16_uma", "fiscalId": "u_f16o", "status": "Cadastrada", "razaoSocial": "Uma Fiscalização", "bairro": "Bairro Dezesseis"}', null);
  if (select fiscalizacao_tipo_key from public.dfp_demandas where id = 'd16_uma') <> 'posturas' then raise exception 'FALHOU: com uma fiscalização vale a regra da 2.13'; end if;
  if (select count(*) from public.dfp_demandas where id = 'd16_leg_concl') <> 1 then raise exception 'FALHOU: com uma fiscalização nada fica oculto'; end if;
  raise notice 'ok: com UMA fiscalização ativa: regra da 2.13 (Posturas padrão) e nada fica oculto';
end $$;
reset role;
-- servidor cujo departamento foi DESATIVADO continua editável na Equipe (o app manda o departamento atual junto)
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_admin_salvar_servidor('{"id": "u_f16o", "nome": "Fiscal Obras Dezesseis", "matricula": "1616", "email": "fiscal.obras16@niteroi.rj.gov.br", "coord": "Publicidade", "role": "fiscal", "fiscalizacao_tipo_key": "obras"}');
  if r->>'status' <> 'ok' or r->>'fiscalizacao' <> 'obras' or (select coord from public.dfp_servidores where id = 'u_f16o') <> 'Publicidade' then
    raise exception 'FALHOU: editar a coordenação de servidor com departamento desativado %', r; end if;
  r := public.dfp_admin_salvar_servidor('{"id": "u_f16o", "nome": "Fiscal Obras Dezesseis", "matricula": "1616", "email": "fiscal.obras16@niteroi.rj.gov.br", "coord": "Licenciamento", "role": "fiscal", "fiscalizacao": "obras"}');
  if r->>'status' <> 'ok' then raise exception 'FALHOU: editar de novo %', r; end if;
  raise notice 'ok: servidor com departamento desativado continua editável (o mesmo departamento não é revalidado)';
end $$;
select teste.deve_falhar($q$select public.dfp_admin_salvar_servidor('{"id": "u_f16o", "email": "fiscal.obras16@niteroi.rj.gov.br", "role": "fiscal", "fiscalizacao": "meio_ambiente"}')$q$, 'fiscalização ativa');
reset role;
select set_config('request.jwt.claim.sub', '', false);
update public.tenant_fiscalizacoes f set ativo = true from public.tenants t where t.id = f.tenant_id and t.slug = 'niteroi-rj' and f.tipo_key = 'obras';
select set_config('request.jwt.claim.sub', :'uid_fo', false);   -- Obras reativada: a ficha em aberto dele continua visível e se alinha ao salvar
set role authenticated;
do $$ declare v integer; begin
  if (select count(*) from public.dfp_demandas where id = 'd16_uma') <> 1 then raise exception 'FALHOU: ficha em aberto sumiu ao reativar Obras'; end if;
  select versao into v from public.dfp_demandas where id = 'd16_uma';
  perform public.dfp_salvar_demanda('{"id": "d16_uma", "fiscalId": "u_f16o", "status": "Em atendimento", "razaoSocial": "Uma Fiscalização", "bairro": "Bairro Dezesseis"}', v);
  if (select fiscalizacao_tipo_key from public.dfp_demandas where id = 'd16_uma') <> 'obras' then raise exception 'FALHOU: alinhamento ao salvar'; end if;
  raise notice 'ok: ao voltar a 2 fiscalizações, a ficha em aberto do fiscal continua na tela e vai para o departamento dele ao salvar';
end $$;
reset role;

-- ------------------------------------------------------------------ 8. hotfix E0: definitivo só com ciência da decisão; lançamento
-- autos assinados e cientes há 40 dias (prazo de defesa vencido há 10)
set session_replication_role = replica;
insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome, razao_social, cnpj,
                                   inscricao, endereco, data_fato, emitido_em, payload, assinatura_meio, entrega_situacao, ciencia_em, prazo_vencimento)
select x.id, 'niteroi-rj', x.tipo, 2026, x.seq, x.num, x.cod, x.st, 'u_fa', 'FISCAL A', x.razao, '16.000.002/0001-' || x.seq % 100, '', 'Rua do Hotfix, ' || x.seq,
       current_date - 45, now() - interval '45 days', '{"multa": "R$ 1.600,00"}', 'GOVBR', 'CIENTE', current_date - 40, current_date - 10
  from (values ('t16_auto_imp', 'AUTO DE INFRAÇÃO', 9961, 'AI-2026-9961', 'HOTFIX9961', 'ASSINADO', 'Autuada Improcedente Ltda'),
               ('t16_auto_parc', 'AUTO DE INFRAÇÃO', 9962, 'AI-2026-9962', 'HOTFIX9962', 'ASSINADO', 'Autuada Parcial Ltda'),
               ('t16_auto_rev', 'AUTO DE INFRAÇÃO', 9963, 'AI-2026-9963', 'HOTFIX9963', 'ASSINADO', 'Autuada Revel Ltda'),
               ('t16_auto_leg', 'AUTO DE INFRAÇÃO', 9964, 'AI-2026-9964', 'HOTFIX9964', 'ASSINADO', 'Autuada Legado Ltda'),
               ('t16_auto_canc', 'AUTO DE INFRAÇÃO', 9965, 'AI-2026-9965', 'HOTFIX9965', 'CANCELADO', 'Autuada Cancelada Ltda'),
               ('t16_auto_gen', 'AUTO DE INFRAÇÃO', 9967, 'AI-2026-9967', 'HOTFIX9967', 'ASSINADO', 'Lancada Generico Ltda'),
               ('t16_auto_env', 'AUTO DE INFRAÇÃO', 9968, 'AI-2026-9968', 'HOTFIX9968', 'ASSINADO', 'Enviando Generico Ltda'),
               ('t16_auto_bic', 'AUTO DE INFRAÇÃO', 9969, 'AI-2026-9969', 'HOTFIX9969', 'ASSINADO', 'Conector Ecidade Ltda'),
               ('t16_int', 'INTIMAÇÃO', 9966, 'INT-2026-9966', 'HOTFIX9966', 'ASSINADO', 'Intimada Ltda')) as x(id, tipo, seq, num, cod, st, razao)
on conflict (id) do nothing;
set session_replication_role = origin;
-- conectores: os do tributário de testes anteriores ficam desligados durante o teste; um genérico assinando multa.*
create table if not exists teste.t16_conectores_religar (id text primary key);
insert into teste.t16_conectores_religar select c.id from public.dfp_conectores c
 where c.tenant_id = 'niteroi-rj' and c.ativo and app.conector_tributario(c.tipo) on conflict do nothing;
update public.dfp_conectores set ativo = false where id in (select id from teste.t16_conectores_religar);
insert into public.dfp_conectores (id, tenant_id, tipo, nome, endpoint_url, eventos, ativo)
values ('con_t16_gen', 'niteroi-rj', 'WEBHOOK_GENERICO', 'Webhook genérico (teste 16)', 'https://generico.exemplo.test/hook', array['multa.*', 'documento.*'], true)
on conflict (id) do update set ativo = true;

select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb; v uuid; s text; v214 boolean := current_setting('teste.v214')::boolean;
begin
  -- decisão IMPROCEDENTE sem ciência da decisão: NÃO é definitivo (regressão do A1/E0)
  r := public.dfp_contencioso_registrar('t16_auto_imp', 'PROT-16/001', current_date - 5);
  v := (r->>'id')::uuid;
  if teste.sit16('t16_auto_imp') <> 'SUSPENSO' then raise exception 'FALHOU: defesa suspende'; end if;
  perform public.dfp_contencioso_decidir(v, 'IMPROCEDENTE', 'Defesa improcedente: infração comprovada por fotos e relatório.');
  s := teste.sit16('t16_auto_imp', 400);
  if s = 'DEFINITIVO' then raise exception 'FALHOU: decisão IMPROCEDENTE sem ciência virou DEFINITIVO'; end if;
  if not v214 and s <> 'DECIDIDO_AGUARDANDO_CIENCIA' then raise exception 'FALHOU: situação após a decisão (%)', s; end if;
  select x->>'situacao' into s from jsonb_array_elements(public.dfp_contencioso_painel()->'autos') x where x->>'documento_id' = 't16_auto_imp';
  if s = 'DEFINITIVO' or (not v214 and s <> 'DECIDIDO_AGUARDANDO_CIENCIA') then raise exception 'FALHOU: painel do contencioso (%)', s; end if;
  begin perform public.dfp_contencioso_lancar('t16_auto_imp'); raise exception 'FALHOU: lançou auto decidido sem ciência da decisão';
  exception when others then if sqlerrm like 'FALHOU%' then raise; end if; end;
  -- PARCIAL também aguarda a ciência; recurso (2ª instância) continua possível
  r := public.dfp_contencioso_registrar('t16_auto_parc', 'PROT-16/002', current_date - 5);
  perform public.dfp_contencioso_decidir((r->>'id')::uuid, 'PARCIAL', 'Parcialmente procedente: multa reduzida pela metade.');
  s := teste.sit16('t16_auto_parc', 400);
  if s = 'DEFINITIVO' or (not v214 and s <> 'DECIDIDO_AGUARDANDO_CIENCIA') then raise exception 'FALHOU: PARCIAL sem ciência (%)', s; end if;
  if not v214 then
    r := public.dfp_contencioso_registrar('t16_auto_parc', 'PROT-16/003', current_date);
    if (r->>'instancia')::int <> 2 then raise exception 'FALHOU: recurso após decisão parcial %', r; end if;
    if teste.sit16('t16_auto_parc') <> 'SUSPENSO' then raise exception 'FALHOU: recurso suspende'; end if;
  end if;
  raise notice 'ok: decisão IMPROCEDENTE ou PARCIAL sem ciência da decisão NÃO é definitiva (aguarda a ciência) e não é lançada; recurso segue possível';
end $$;

do $$
declare r jsonb; s text;
begin
  -- revelia (ciência vigente, prazo vencido, sem defesa) é definitivo — mas sem conector do tributário o lançamento FALHA
  if teste.sit16('t16_auto_rev') <> 'DEFINITIVO' then raise exception 'FALHOU: revelia'; end if;
  begin perform public.dfp_contencioso_lancar('t16_auto_rev'); raise exception 'FALHOU: lançou com 0 conectores do tributário';
  exception when others then if sqlerrm like 'FALHOU%' then raise; end if;
    if sqlerrm not like '%conector%' then raise exception 'FALHOU: mensagem da recusa sem conector: %', sqlerrm; end if;
  end;
  if exists (select 1 from public.dfp_eventos_saida e where e.entidade_id = 't16_auto_rev' and e.evento_tipo = 'multa.definitiva') then
    raise exception 'FALHOU: multa.definitiva foi ao conector genérico'; end if;
  if teste.sit16('t16_auto_rev') <> 'DEFINITIVO' then
    raise exception 'FALHOU: recusa sem conector marcou o auto como lançado'; end if;
  -- documento que não é auto e auto cancelado não são lançados
  begin perform public.dfp_contencioso_lancar('t16_int'); raise exception 'FALHOU: lançou intimação';
  exception when others then if sqlerrm like 'FALHOU%' then raise; end if; end;
  begin perform public.dfp_contencioso_lancar('t16_auto_canc'); raise exception 'FALHOU: lançou auto cancelado';
  exception when others then if sqlerrm like 'FALHOU%' then raise; end if; end;
  raise notice 'ok: revelia é definitiva; lançar com 0 conectores do tributário falha (nada enfileirado, nada marcado); intimação e auto cancelado não lançam';
end $$;
reset role;

-- LANCADO antigo com 0 conectores (antes da correção) não conta como lançado
select set_config('request.jwt.claim.sub', '', false);
select app.auditar('MULTA_LANCADA', 'documento', 't16_auto_leg', '{"conectores": 0}', 'niteroi-rj');
do $$ begin
  if teste.sit16('t16_auto_leg') <> 'DEFINITIVO' then
    raise exception 'FALHOU: "lançado" com 0 conectores continua aparecendo como LANCADO'; end if;
  raise notice 'ok: registro antigo de lançamento com 0 conectores não marca o auto como lançado';
end $$;
-- o mesmo critério na renovação da ciência e no relatório da chefia (antes: "auto já lançado" para um auto DEFINITIVO)
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ declare r jsonb; begin
  begin
    r := public.dfp_ciencia_abrir_renovacao('t16_auto_leg', 'Vício formal da ciência: recebedor sem identificação adequada no termo');
    if r->>'situacao' <> 'CIENCIA_A_RENOVAR' then raise exception 'FALHOU: renovação %', r; end if;
    raise exception 'desfazer';
  exception when others then if sqlerrm <> 'desfazer' then raise exception 'FALHOU: renovação da ciência de auto não lançado: %', sqlerrm; end if;
  end;
  r := public.dfp_ciencia_relatorio_nao_vigentes();
  if exists (select 1 from jsonb_array_elements(r->'lancados_com_ciencia_nao_vigente') x where x->>'id' = 't16_auto_leg') then
    raise exception 'FALHOU: relatório lista como lançado o auto com 0 conectores'; end if;
  raise notice 'ok: renovação da ciência e relatório da chefia usam o mesmo critério de "lançado" (0 conectores não conta)';
end $$;
reset role;
select set_config('request.jwt.claim.sub', '', false);

-- com o conector do tributário: lança; o genérico não recebe a multa (só o tributário, com os dados do autuado)
\if :v214
\echo '  (2.14 presente: o caminho de lançamento com sucesso é coberto pelos testes da integração)'
\else
insert into public.dfp_conectores (id, tenant_id, tipo, nome, endpoint_url, eventos, ativo)
values ('con_t16_trib', 'niteroi-rj', 'TRIBUTARIO', 'Sistema tributário (teste 16)', 'https://tributos.exemplo.test/multas', array['multa.definitiva'], true)
on conflict (id) do update set ativo = true;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ declare r jsonb; s text; begin
  r := public.dfp_contencioso_lancar('t16_auto_rev');
  if (r->>'eventos')::int <> 1 then raise exception 'FALHOU: lançamento no tributário %', r; end if;
  select x->>'situacao' into s from jsonb_array_elements(public.dfp_contencioso_painel()->'autos') x where x->>'documento_id' = 't16_auto_rev';
  if s <> 'LANCADO' then raise exception 'FALHOU: situação após lançar (%)', s; end if;
  begin perform public.dfp_contencioso_lancar('t16_auto_rev'); raise exception 'FALHOU: lançou duas vezes';
  exception when others then if sqlerrm like 'FALHOU%' then raise; end if; end;
  raise notice 'ok: com conector do tributário o auto definitivo é lançado uma vez só (LANCADO)';
end $$;
reset role;
select set_config('request.jwt.claim.sub', '', false);
do $$ begin
  if (select count(*) from public.dfp_eventos_saida e where e.entidade_id = 't16_auto_rev' and e.evento_tipo = 'multa.definitiva' and e.conector_id = 'con_t16_trib'
        and e.payload->>'documento_fiscal' is not null and e.payload->>'contribuinte' = 'Autuada Revel Ltda') <> 1
     or exists (select 1 from public.dfp_eventos_saida e where e.evento_tipo = 'multa.definitiva' and e.conector_id = 'con_t16_gen') then
    raise exception 'FALHOU: multa.definitiva só para o tributário'; end if;
  raise notice 'ok: multa.definitiva (com CNPJ/razão social) foi só ao conector do tributário; o genérico não recebeu';
end $$;
-- o e-Cidade cadastrado pela tela como "Cadastro BIC / REGIN / e-Cidade" que assina multa.definitiva conta como tributário;
-- o mesmo tipo só com documento.* não recebe a multa (revisão independente 2.13.1)
insert into public.dfp_conectores (id, tenant_id, tipo, nome, endpoint_url, eventos, ativo) values
  ('con_t16_bic', 'niteroi-rj', 'CADASTRO_BIC_REGIN', 'e-Cidade (teste 16)', 'https://ecidade.exemplo.test/multas', array['multa.definitiva'], true),
  ('con_t16_bicdoc', 'niteroi-rj', 'CADASTRO_BIC_REGIN', 'Cadastro BIC (teste 16)', 'https://bic.exemplo.test/docs', array['documento.*'], true)
on conflict (id) do update set ativo = true;
update public.dfp_conectores set ativo = false where id = 'con_t16_trib';
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_contencioso_lancar('t16_auto_bic');
  if (r->>'eventos')::int <> 1 then raise exception 'FALHOU: lançamento no e-Cidade (Cadastro BIC/REGIN com multa.definitiva) %', r; end if;
  raise notice 'ok: conector "Cadastro BIC / REGIN / e-Cidade" que assina multa.definitiva recebe o lançamento';
end $$;
reset role;
select set_config('request.jwt.claim.sub', '', false);
do $$ begin
  if (select string_agg(e.conector_id, ',' order by e.conector_id) from public.dfp_eventos_saida e where e.entidade_id = 't16_auto_bic' and e.evento_tipo = 'multa.definitiva') <> 'con_t16_bic' then
    raise exception 'FALHOU: multa do auto t16_auto_bic foi a conector que não a assina'; end if;
end $$;
update public.dfp_conectores set ativo = false where id in ('con_t16_bic', 'con_t16_bicdoc');
update public.dfp_conectores set ativo = true where id = 'con_t16_trib';
-- eventos antigos na fila de um conector genérico: a correção os retira (sem os dados do autuado), PENDENTE e ENVIANDO
-- (despacho interrompido, que voltaria à fila em 5 minutos); o auto "lançado" só para o genérico volta a DEFINITIVO
select app.auditar('MULTA_LANCADA', 'documento', 't16_auto_gen', '{"conectores": 1}', 'niteroi-rj');
insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload, status, reservado_em) values
  ('niteroi-rj', 'con_t16_gen', 'multa.definitiva', 't16_auto_leg', '{"evento": "multa.definitiva", "contribuinte": "Autuada Legado Ltda", "documento_fiscal": "16000002000164", "inscricao": "1", "numero": "AI-2026-9964"}', 'PENDENTE', null),
  ('niteroi-rj', 'con_t16_gen', 'multa.definitiva', 't16_auto_gen', '{"evento": "multa.definitiva", "contribuinte": "Lancada Generico Ltda", "documento_fiscal": "16000002000167", "numero": "AI-2026-9967"}', 'PENDENTE', null),
  ('niteroi-rj', 'con_t16_gen', 'multa.definitiva', 't16_auto_env', '{"evento": "multa.definitiva", "contribuinte": "Enviando Generico Ltda", "documento_fiscal": "16000002000168", "numero": "AI-2026-9968"}', 'ENVIANDO', now() - interval '10 minutes');
do $$ begin
  if teste.sit16('t16_auto_gen') <> 'LANCADO' then raise exception 'FALHOU: pré-condição (auto lançado na 2.13 só para o genérico)'; end if;
end $$;
\ir ../migrations/20261213000050_correcao_definitivo.sql
\ir ../migrations/20261213000050_correcao_definitivo.sql
do $$ declare n integer; begin
  if (select count(*) from public.dfp_eventos_saida e where e.conector_id = 'con_t16_gen' and e.evento_tipo = 'multa.definitiva' and e.status = 'DEAD_LETTER'
       and not (e.payload ? 'contribuinte') and not (e.payload ? 'documento_fiscal') and e.payload->>'numero' in ('AI-2026-9964', 'AI-2026-9967', 'AI-2026-9968')) <> 3 then
    raise exception 'FALHOU: eventos PENDENTE/ENVIANDO para conector genérico não foram retirados da fila'; end if;
  if exists (select 1 from public.dfp_eventos_saida e where e.conector_id = 'con_t16_trib' and e.status = 'DEAD_LETTER') then
    raise exception 'FALHOU: a correção mexeu no evento do tributário'; end if;
  if teste.sit16('t16_auto_gen') <> 'DEFINITIVO' then raise exception 'FALHOU: auto lançado só para o genérico continua LANCADO'; end if;
  if (select count(*) from public.dfp_auditoria a where a.acao = 'MULTA_LANCAMENTO_RETIRADO' and a.entidade_id = 't16_auto_gen') <> 1 then
    raise exception 'FALHOU: retirada do lançamento registrada uma vez (correção reaplicada)'; end if;
  if teste.sit16('t16_auto_rev') <> 'LANCADO' or exists (select 1 from public.dfp_auditoria a where a.acao = 'MULTA_LANCAMENTO_RETIRADO' and a.entidade_id = 't16_auto_rev') then
    raise exception 'FALHOU: a correção desfez lançamento que foi ao tributário'; end if;
  -- o despacho não devolve à fila nada do genérico (subtransação desfeita: não mexe nos eventos de outros testes)
  begin
    select count(*) into n from public.dfp_fila_reservar_eventos(100) r where r.conector_id = 'con_t16_gen';
    if n <> 0 then raise exception 'FALHOU: % evento(s) do genérico voltaram ao despacho', n; end if;
    raise exception 'desfazer';
  exception when others then if sqlerrm <> 'desfazer' then raise; end if;
  end;
  raise notice 'ok: multa.definitiva PENDENTE ou ENVIANDO para conector genérico sai da fila sem CNPJ/razão social; o auto lançado só para o genérico volta a DEFINITIVO (correção reaplicada sem efeito colateral)';
end $$;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_contencioso_lancar('t16_auto_gen');
  if (r->>'eventos')::int <> 1 or teste.sit16('t16_auto_gen') <> 'LANCADO' then raise exception 'FALHOU: relançar no tributário %', r; end if;
  raise notice 'ok: o auto que só tinha ido ao genérico é lançado no tributário pela chefia (LANCADO)';
end $$;
reset role;
\endif

-- ------------------------------------------------------------------ 9. devolve o estado e apaga os dados deste teste
reset role;
select set_config('request.jwt.claim.sub', '', false);
update public.dfp_servidores set fiscalizacao_tipo_key = 'posturas' where id in ('u_fb', 'u_fc', 'u_coord') and fiscalizacao_tipo_key <> 'posturas';
update public.dfp_servidores set ativo = false where id = 'u_f16o';
update public.dfp_conectores set ativo = true where id in (select id from teste.t16_conectores_religar);
drop table teste.t16_conectores_religar;
delete from public.dfp_conectores where id in ('con_t16_gen', 'con_t16_trib', 'con_t16_bic', 'con_t16_bicdoc');
delete from public.dfp_contencioso where documento_id like 't16\_%';
set session_replication_role = replica;
delete from public.dfp_documentos where id like 't16\_%';
delete from public.dfp_demandas where id like 'd16\_%';
set session_replication_role = origin;
drop function teste.forcar_departamento(text, text);
drop function teste.sit16(text, integer);
do $$ begin
  if exists (select 1 from public.dfp_servidores where tenant_id = 'niteroi-rj' and ativo and fiscalizacao_tipo_key <> 'posturas') then
    raise exception 'FALHOU: estado final dos departamentos'; end if;
  raise notice 'ok: estado devolvido (departamentos, conectores) e dados do teste 16 apagados';
end $$;
