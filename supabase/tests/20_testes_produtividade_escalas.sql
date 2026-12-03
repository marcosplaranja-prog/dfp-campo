-- =====================================================================
-- Testes 2.15 — PRODUTIVIDADE FISCAL (Decreto de Niterói nº 10.419/2008) e MÓDULO ESCALAS.
-- Roda depois do 19 (usuários dos testes anteriores). Tudo numa ÚNICA transação desfeita no fim (o banco volta como estava).
--   1. Tabela de pontos de Niterói (30 itens + arts. 7º/10), parâmetros [decidir] e sua validação
--   2. Calendário (feriado nacional, settings.prazos.feriados, ponto facultativo)
--   3. Cadeia: chefia imediata padrão, Diretor, Secretário opcional, etapas por cargo; acessos concedidos com trilha
--   4. Art. 6º: classificação do turno (diurno, noturno 18h–6h, cruza meia-noite = 1 dia, item 14/19 prevalece)
--   5. Escalas: cadastro por nível (coordenação × departamento, designado), alcance, alertas e bloqueios, publicação com aviso,
--      visibilidade (fiscal não vê outra coordenação), realizado, troca de turno (colega aceita, quem cadastrou aprova)
--   6. Apuração AUTO: retificação conta uma vez, fuso no fim do mês (sessão em UTC), lacres do mesmo ato, fichas/canais,
--      dados de teste fora, apreensão, revistoria, duas horas (relógio divergente), cancelados, idempotência
--   7. AGENDA (escalas realizadas) e DECLARADO (evidência, validação, dedicação exclusiva), art. 10 só pelo Diretor
--   8. Mapa: envio, decisões, cadeia sem Secretário termina no Diretor, autovalidação e mapa do superior proibidos, geração
--      do PDF só com cadeia completa e por quem pode, contestação, duas assinaturas (a do Diretor sobre o PDF do fiscal),
--      congelamento com hash, banco (crédito até o teto, desprezado, uso limitado ao saldo)
--   9. Ajustes no mês seguinte (fato tardio, estorno), devolução, cadeia com Secretário, art. 5º (decisão procedente,
--      exceções do parágrafo único, revisão sem classificação, cancelamento depois do mês travado, parcial e reexame)
--  10. Mapa do Diretor (Secretário / aguardando validador), férias do validador (nível seguinte, substituto do item 22)
--  11. Designações (integral art. 7º, mês parcial, item 26 em dias úteis, item 24 só na SMF), RPC antiga corrigida
--  12. Painel, pendências, exportação/remessa ao DP, rotina, validador público, isolamento, RLS/privilégios, reaplicação 2x
-- =====================================================================
\set ON_ERROR_STOP 1
\set uid_admin '11111111-1111-1111-1111-111111111111'
\set uid_coord '22222222-2222-2222-2222-222222222222'
\set uid_fa    '33333333-3333-3333-3333-333333333333'
\set uid_dir   'd1d1d1d1-0000-4000-8000-000000000006'
\set uid_m_adm '66666666-6666-6666-6666-666666666666'

reset role;
select set_config('request.jwt.claim.sub', '', false);
begin;

-- ------------------------------------------------------------------ 0. preparação (desfeita no fim)
create or replace function teste.v20(p boolean, p_msg text) returns void language plpgsql as $$
begin
  if p is distinct from true then raise exception 'FALHOU: %', p_msg; end if;
  raise notice 'ok: %', p_msg;
end $$;
-- troca o usuário da sessão (o papel continua o mesmo: authenticated)
create or replace function teste.ent20(p_id text) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform set_config('request.jwt.claim.sub', coalesce((select s.auth_user_id::text from public.dfp_servidores s where s.id = p_id), ''), false);
end $$;
create or replace function teste.mod20(p_slug text, p_key text, p_on boolean) returns void language sql security definer set search_path = '' as $$
  insert into public.tenant_feature_overrides (tenant_id, feature_key, enabled, reason)
  select t.id, p_key, p_on, 'teste 20 da produtividade' from public.tenants t where t.slug = p_slug
  on conflict (tenant_id, feature_key) do update set enabled = excluded.enabled, expires_at = null $$;
-- leituras internas usadas nas asserções feitas na sessão de um usuário
create or replace function teste.lanc20(p_srv text, p_comp text) returns setof public.dfp_prod_lancamentos language sql security definer set search_path = '' as $$
  select * from public.dfp_prod_lancamentos l where l.servidor_id = p_srv and l.competencia = (p_comp || '-01')::date $$;
create or replace function teste.mapa20(p_srv text, p_comp text) returns public.dfp_prod_mapas language sql security definer set search_path = '' as $$
  select m from public.dfp_prod_mapas m where m.servidor_id = p_srv and m.competencia = (p_comp || '-01')::date $$;
create or replace function teste.calc20(p_srv text, p_comp text) returns jsonb language sql security definer set search_path = '' as $$
  select case when m.hash_conteudo is not null then m.conteudo->'calculo' else app.prod_mapa_calcular(m) end
    from public.dfp_prod_mapas m where m.servidor_id = p_srv and m.competencia = (p_comp || '-01')::date $$;
create or replace function teste.pdf20(p_mapa uuid, p_sufixo text, p_dono text) returns text language plpgsql security definer set search_path = '' as $$
declare m public.dfp_prod_mapas; v text;
begin
  select * into m from public.dfp_prod_mapas x where x.id = p_mapa;
  v := app.prod_caminho(m, p_sufixo);
  insert into storage.objects (bucket_id, name, owner_id) values ('dfp-documentos', v, (select s.auth_user_id::text from public.dfp_servidores s where s.id = p_dono))
  on conflict (bucket_id, name) do nothing;
  return v;
end $$;
create or replace function teste.etapas20(p_srv text) returns text[] language sql security definer set search_path = '' as $$ select app.prod_etapas(p_srv) $$;
grant execute on function teste.etapas20(text) to authenticated;
grant execute on function teste.v20(boolean, text), teste.ent20(text), teste.lanc20(text, text), teste.mapa20(text, text), teste.calc20(text, text),
  teste.pdf20(uuid, text, text) to authenticated, service_role;
grant usage on schema teste to service_role;
grant execute on function teste.deve_falhar(text, text) to service_role;
select teste.mod20('niteroi-rj', k, true) from unnest(array['escalas_ferias', 'campo_core', 'contencioso', 'apreensao_deposito']) k;
select teste.mod20('manaus-am', 'escalas_ferias', false);
-- apuração no sistema desde setembro/2026 (a carga do município usa o mês da carga) e declarações antigas aceitas no teste
update public.dfp_prod_tabelas set parametros = parametros || '{"competencia_inicial": "2026-09-01", "declaracao_max_dias_atras": 3650}' where tenant_id = 'niteroi-rj';
-- servidores do teste (fictícios)
insert into public.dfp_servidores (id, tenant_id, nome, matricula, coord, role, email) values
  ('u20_f1', 'niteroi-rj', 'FISCAL VINTE UM', '2.000.000-1', 'Licenciamento', 'fiscal', 'f1.t20@fazenda.niteroi.rj.gov.br'),
  ('u20_f2', 'niteroi-rj', 'FISCAL VINTE DOIS', '2.000.000-2', 'Licenciamento', 'fiscal', 'f2.t20@fazenda.niteroi.rj.gov.br'),
  ('u20_f3', 'niteroi-rj', 'FISCAL VINTE TRES', '2.000.000-3', 'Publicidade', 'fiscal', 'f3.t20@fazenda.niteroi.rj.gov.br'),
  ('u20_sec', 'niteroi-rj', 'SECRETARIA VINTE', '2.000.000-4', 'Direção Geral', 'diretor', 'sec.t20@fazenda.niteroi.rj.gov.br');
insert into auth.users (id, email) values
  ('a2000000-0000-4000-8000-000000000001', 'f1.t20@fazenda.niteroi.rj.gov.br'), ('a2000000-0000-4000-8000-000000000002', 'f2.t20@fazenda.niteroi.rj.gov.br'),
  ('a2000000-0000-4000-8000-000000000003', 'f3.t20@fazenda.niteroi.rj.gov.br'), ('a2000000-0000-4000-8000-000000000004', 'sec.t20@fazenda.niteroi.rj.gov.br');
create temp table t20 (chave text primary key, valor text);
grant all on t20 to authenticated, service_role;

-- ------------------------------------------------------------------ 1. tabela de pontos e parâmetros
do $$
declare t public.dfp_prod_tabelas := app.prod_tabela('niteroi-rj', '2026-09-01'); v jsonb := app.prod_cfg('niteroi-rj', '2026-09-01');
begin
  perform teste.v20(t.id is not null and t.vigencia_inicio = '2008-11-27' and t.cota = 600 and t.teto_banco = 150 and t.prazo_envio_dia = 5 and t.prazo_remessa_dias = 5,
    'carga de Niterói: Decreto 10.419/2008 vigente desde 27/11/2008, cota 600, teto do banco 150, envio até o dia 5 e remessa em 5 dias');
  perform teste.v20((select count(*) from public.dfp_prod_itens i where i.tabela_id = t.id and i.numero between 1 and 30) = 30
    and (select count(distinct i.numero) from public.dfp_prod_itens i where i.tabela_id = t.id) = 30
    and (select pontos from public.dfp_prod_itens where tabela_id = t.id and numero = 14) = 100 and (select pontos from public.dfp_prod_itens where tabela_id = t.id and numero = 30) = 200
    and (select forma || '/' || regra_fonte from public.dfp_prod_itens where tabela_id = t.id and numero = 9) = 'AUTO/DOCUMENTO'
    and (select forma || '/' || unidade from public.dfp_prod_itens where tabela_id = t.id and numero = 13) = 'AGENDA/POR_DIA'
    and (select forma from public.dfp_prod_itens where tabela_id = t.id and numero = 20) = 'DECLARADO'
    and exists (select 1 from public.dfp_prod_itens where tabela_id = t.id and chave = 'CARGO_COMISSAO_ART7' and fonte_param->>'integral' = 'true')
    and exists (select 1 from public.dfp_prod_itens where tabela_id = t.id and regra_fonte = 'ART10' and pontos is null),
    'os 30 itens do Anexo I (pontos, unidade, forma e regra) mais o art. 7º (integral) e o art. 10 (variável, só o Diretor)');
  perform teste.v20(v->>'designacao_mes_parcial' = 'PROPORCIONAL' and v->>'tarefa_outro_orgao_dias' = 'UTEIS' and (v->>'desconta_decisao_parcial')::boolean = false
    and (v->>'integral_acumula_banco')::boolean = false and (v->>'retorno_conta_item1')::boolean and v->>'competencia_inicial' = '2026-09-01',
    'parâmetros [decidir] com os padrões propostos no documento (alteráveis sem nova versão)');
end $$;
-- a carga do município roda 2x nos cenários A e C do rodar_testes.sh (o arquivo tem begin/commit: não entra nesta transação)
select teste.v20((select count(*) from public.dfp_prod_tabelas where tenant_id = 'niteroi-rj') = 1 and (select count(*) from public.dfp_prod_itens where tenant_id = 'niteroi-rj') = 32
  and (select parametros->>'competencia_inicial' from public.dfp_prod_tabelas where tenant_id = 'niteroi-rj') = '2026-09-01',
  'arquivo do município reaplicado: nada duplica e o que foi ajustado prevalece');
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_prod_parametros('{"janela_offline_horas": 48}')$q$, 'apenas administradores');
reset role;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_prod_parametros('{"parametro_inventado": 1}')$q$, 'parâmetro desconhecido');
select teste.deve_falhar($q$select public.dfp_admin_prod_parametros('{"designacao_mes_parcial": "METADE"}')$q$, 'valor inválido');
do $$ declare r jsonb; begin
  r := public.dfp_admin_prod_parametros('{"tolerancia_relogio_minutos": 10}');
  perform teste.v20((r->>'tolerancia_relogio_minutos')::int = 10 and r->>'designacao_mes_parcial' = 'PROPORCIONAL', 'admin ajusta parâmetro [decidir] com validação');
  r := public.dfp_prod_config('2026-09');
  perform teste.v20((r->>'configurada')::boolean and r->>'inicio' = '2026-09' and jsonb_array_length(r->'tabela'->'itens') = 32 and r->'parametros' ? 'noturno_criterio',
    'configuração para as telas: tabela vigente, início da apuração e parâmetros efetivos');
end $$;

-- ------------------------------------------------------------------ 2. calendário (feriados + pontos facultativos)
select teste.deve_falhar($q$select public.dfp_admin_prod_calendario_salvar('2026-09-11', 'RECESSO', 'Recesso')$q$, 'tipo');
do $$ declare r jsonb; begin
  perform public.dfp_admin_prod_calendario_salvar('2026-09-11', 'PONTO_FACULTATIVO', 'Ponto facultativo (teste 20)', 'Decreto fictício nº 1/2026');
  r := public.dfp_prod_calendario(2026);
  perform teste.v20(exists (select 1 from jsonb_array_elements(r->'dias') d where d->>'data' = '2026-09-11' and d->>'tipo' = 'PONTO_FACULTATIVO' and d->>'origem' = 'CALENDARIO')
    and exists (select 1 from jsonb_array_elements(r->'dias') d where d->>'data' = '2026-09-07' and d->>'tipo' = 'FERIADO' and d->>'origem' = 'NACIONAL'),
    'calendário do município: ponto facultativo cadastrado e feriado nacional (7 de setembro)');
end $$;
reset role;
update public.tenants set settings = jsonb_set(settings, '{prazos,feriados}', coalesce(settings->'prazos'->'feriados', '[]'::jsonb) || '["2026-09-28"]') where slug = 'niteroi-rj';
select teste.v20(app.prod_dia_especial('niteroi-rj', '2026-09-28') = 'FERIADO' and app.prod_dia_especial('niteroi-rj', '2026-09-05') = 'SABADO'
  and app.prod_dia_especial('niteroi-rj', '2026-09-06') = 'DOMINGO' and app.prod_dia_especial('niteroi-rj', '2026-09-08') is null,
  'feriado municipal de settings.prazos.feriados (o mesmo dos prazos) também vale para o art. 6º; dia útil comum não é especial');

-- ------------------------------------------------------------------ 3. cadeia e acessos
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_prod_departamento('posturas', 'u_dir')$q$, 'apenas administradores');
reset role;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_prod_departamento('posturas', 'u_dir', 'u_dir')$q$, 'diferentes');
do $$ declare r jsonb; begin
  r := public.dfp_admin_prod_departamento('posturas', 'u_dir', null, 'Portaria fictícia 20/2026');
  perform teste.v20(r->>'diretor' = 'u_dir' and r->>'secretario' is null, 'admin cadastra o Diretor do departamento (sem Secretário)');
  r := public.dfp_admin_prod_servidor('u20_sec', '{"participa": false, "motivo": "Secretário não é fiscal de posturas"}');
  perform teste.v20(not (r->>'participa')::boolean, 'admin tira da produtividade quem não é fiscal de posturas');
end $$;
reset role;
do $$ begin
  perform teste.v20(app.prod_chefes('u20_f1') = array['u_coord'] and app.prod_etapas('u20_f1') = array['CHEFIA_IMEDIATA', 'DIRETOR'],
    'fiscal: chefia imediata padrão = coordenador da coordenação; sem Secretário a cadeia termina no Diretor');
  perform teste.v20(app.prod_etapas('u_coord') = array['DIRETOR'] and app.prod_etapas('u20_f3') = array['DIRETOR'] and app.prod_etapas('u_dir') = array['SECRETARIO'],
    'coordenador (e fiscal de coordenação sem coordenador) pula para o Diretor; o mapa do Diretor vai ao Secretário');
  perform teste.v20(app.prod_superiores('u20_f1') @> array['u_coord', 'u_dir'] and not ('u20_f1' = any(app.prod_superiores('u_coord')))
    and app.prod_participa((select s from public.dfp_servidores s where s.id = 'u_coord')) and app.prod_participa((select s from public.dfp_servidores s where s.id = 'u_dir'))
    and not app.prod_participa((select s from public.dfp_servidores s where s.id = 'u_admin')) and not app.prod_participa((select s from public.dfp_servidores s where s.id = 'u_sandbox_mplaranja')),
    'todo fiscal de posturas tem mapa, inclusive coordenador e Diretor; admin e usuário de testes (sandbox) ficam fora');
end $$;
-- acessos de cadastro: padrões e concessões (admin e Diretor), com trilha
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_prod_permissao_conceder('u20_f2', 'ESCALA_COORDENACAO')$q$, 'administrador ou pelo Diretor');
reset role;
select set_config('request.jwt.claim.sub', :'uid_dir', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_prod_permissao_conceder('u20_f3', 'ESCALA_COORDENACAO', 'Licenciamento')$q$, 'própria coordenação');
do $$ declare r jsonb; begin
  r := public.dfp_prod_permissao_conceder('u20_f2', 'ESCALA_COORDENACAO', null, 'OS fictícia 7/2026');
  insert into t20 values ('perm_f2', r->>'id');
  perform teste.v20(r->>'coordenacao' = 'Licenciamento' and r->>'departamento' = 'posturas', 'Diretor concede o cadastro da coordenação ao fiscal designado da própria equipe');
  r := public.dfp_prod_acessos();
  perform teste.v20(exists (select 1 from jsonb_array_elements(r->'concessoes') c where c->>'servidor_id' = 'u20_f2' and c->>'concedido_por' = 'DIRETORA TESTE'
      and c->>'ato' = 'OS fictícia 7/2026' and c->>'concedido_em' is not null),
    'trilha da concessão: quem concedeu, quando e o ato');
end $$;
select teste.deve_falhar($q$select public.dfp_prod_permissao_conceder('u20_f2', 'ESCALA_COORDENACAO')$q$, 'já tem');
reset role;

-- ------------------------------------------------------------------ 4. art. 6º: classificação do turno
do $$
declare r record;
begin
  select * into r from app.escala_classificar('niteroi-rj', 'PLANTAO_EXTERNO', '2026-09-01 08:00-03', '2026-09-01 14:00-03');
  perform teste.v20(r.classe = 'DIURNO' and r.item_chave = 'PLANTAO_EXTERNO_DIURNO' and r.pontos = 50, 'plantão externo de dia útil, 8h–14h: item 12 (50/dia)');
  select * into r from app.escala_classificar('niteroi-rj', 'PLANTAO_EXTERNO', '2026-09-02 20:00-03', '2026-09-03 02:00-03');
  perform teste.v20(r.classe = 'NOTURNO' and r.item_chave = 'PLANTAO_EXTERNO_NOTURNO' and r.dia_referencia = '2026-09-02' and r.horas = 6 and r.horas_noturnas = 6,
    'turno que cruza a meia-noite (20h–2h) é noturno e conta 1 dia, o do início (item 13)');
  select * into r from app.escala_classificar('niteroi-rj', 'PLANTAO_INTERNO', '2026-09-01 14:00-03', '2026-09-01 20:00-03');
  perform teste.v20(r.classe = 'DIURNO' and r.horas_noturnas = 2, 'noturno = maioria das horas entre 18h e 6h: 14h–20h é diurno (2 de 6 horas)');
  select * into r from app.escala_classificar('niteroi-rj', 'PLANTAO_INTERNO', '2026-09-01 16:00-03', '2026-09-01 22:00-03');
  perform teste.v20(r.classe = 'NOTURNO' and r.item_chave = 'PLANTAO_INTERNO_NOTURNO', '16h–22h é noturno (4 de 6 horas) — item 16');
  select * into r from app.escala_classificar('niteroi-rj', 'PLANTAO_EXTERNO', '2026-09-07 19:00-03', '2026-09-07 23:00-03');
  perform teste.v20(r.classe = 'ESPECIAL' and r.item_chave = 'PLANTAO_FDS_FERIADO' and r.especial = 'FERIADO' and r.pontos = 100,
    'plantão noturno em feriado: o item 14 (100) prevalece sobre o 13');
  select * into r from app.escala_classificar('niteroi-rj', 'PLANTAO_INTERNO', '2026-09-11 09:00-03', '2026-09-11 15:00-03');
  perform teste.v20(r.item_chave = 'PLANTAO_FDS_FERIADO' and r.especial = 'PONTO_FACULTATIVO', 'ponto facultativo do calendário também é item 14 (prevalece sobre o 15)');
  select * into r from app.escala_classificar('niteroi-rj', 'DIRIGIDA', '2026-09-20 09:00-03', '2026-09-20 13:00-03');
  perform teste.v20(r.item_chave = 'DIRIGIDA_FDS_FERIADO' and r.pontos = 75, 'fiscalização dirigida no domingo: item 19 (75)');
  select * into r from app.escala_classificar('niteroi-rj', 'FUNCAO_INTERNA', '2026-09-05 09:00-03', '2026-09-05 13:00-03');
  perform teste.v20(r.item_chave = 'FUNCAO_INTERNA' and r.classe = 'INTERNA', 'função fiscal interna é o item 27, sem classificação noturna/feriado');
  update public.dfp_prod_tabelas set parametros = parametros || '{"noturno_criterio": "QUALQUER"}' where tenant_id = 'niteroi-rj';
  select * into r from app.escala_classificar('niteroi-rj', 'PLANTAO_INTERNO', '2026-09-01 14:00-03', '2026-09-01 20:00-03');
  perform teste.v20(r.classe = 'NOTURNO', 'parâmetro noturno_criterio=QUALQUER: qualquer hora entre 18h e 6h faz o turno noturno');
  update public.dfp_prod_tabelas set parametros = parametros - 'noturno_criterio' where tenant_id = 'niteroi-rj';
end $$;

-- ------------------------------------------------------------------ 5. MÓDULO ESCALAS
-- histórico diário da disponibilidade (evidência para conferir a função interna)
insert into public.dfp_disponibilidade (servidor_id, tenant_id, status) values ('u20_f3', 'niteroi-rj', 'ATENDIMENTO')
on conflict (servidor_id) do update set status = excluded.status;
select teste.v20((select status from public.dfp_disponibilidade_dias where servidor_id = 'u20_f3' and data = app.hoje('niteroi-rj')) = 'ATENDIMENTO',
  'a disponibilidade do dia passa a ter histórico (dfp_disponibilidade_dias) para a conferência da função interna');
-- férias aprovadas e dedicação exclusiva declarada (para os alertas)
insert into public.dfp_ferias (tenant_id, servidor_id, inicio, fim, status) values ('niteroi-rj', 'u20_f1', '2026-09-14', '2026-09-15', 'APROVADA');
insert into public.dfp_prod_declaracoes (tenant_id, servidor_id, item_chave, data_inicio, data_fim, descricao, evidencia)
values ('niteroi-rj', 'u20_f1', 'GRUPO_TRABALHO', '2026-09-16', '2026-09-16', 'Comissão de revisão do Código de Posturas (teste)', '{"ato": "Convocação fictícia 3/2026"}');
set role authenticated;
-- cadastro: coordenador só a própria coordenação; departamento só o Diretor (ou designado); fiscal sem acesso
do $$ declare r jsonb; begin
  perform teste.ent20('u20_f1');
  perform teste.deve_falhar($q$select public.dfp_escala_criar('{"nivel": "COORDENACAO", "competencia": "2026-09", "titulo": "Escala do fiscal"}')$q$, 'sem acesso de cadastro');
  perform teste.ent20('u_coord');
  perform teste.deve_falhar($q$select public.dfp_escala_criar('{"nivel": "COORDENACAO", "coordenacao": "Publicidade", "competencia": "2026-09", "titulo": "Outra equipe"}')$q$, 'sem acesso de cadastro');
  perform teste.deve_falhar($q$select public.dfp_escala_criar('{"nivel": "DEPARTAMENTO", "competencia": "2026-09", "titulo": "Departamento"}')$q$, 'sem acesso de cadastro');
  r := public.dfp_escala_criar('{"nivel": "COORDENACAO", "competencia": "2026-09", "titulo": "Plantões de setembro (teste 20)"}');
  insert into t20 values ('esc_coord', r->>'id');
  perform teste.v20(r->>'base_cadastro' = 'PADRAO_COORDENADOR', 'coordenador cria a escala da PRÓPRIA coordenação (não a de outra nem a do departamento)');
  perform teste.ent20('u_dir');
  r := public.dfp_escala_criar('{"nivel": "DEPARTAMENTO", "competencia": "2026-09", "titulo": "Operações do departamento (teste 20)"}');
  insert into t20 values ('esc_dept', r->>'id');
  perform teste.v20(r->>'base_cadastro' = 'PADRAO_DIRETOR', 'Diretor cria a escala do departamento');
  perform teste.ent20('u20_f2');
  r := public.dfp_escala_criar('{"nivel": "COORDENACAO", "competencia": "2026-09", "titulo": "Rascunho do designado (teste 20)"}');
  insert into t20 values ('esc_desig', r->>'id');
  perform teste.v20(r->>'base_cadastro' like 'CONCESSAO:%', 'fiscal designado pelo Diretor cria a escala da coordenação (base = a concessão, na trilha)');
  perform teste.deve_falhar($q$select public.dfp_escala_criar('{"nivel": "DEPARTAMENTO", "competencia": "2026-09", "titulo": "Departamento X"}')$q$, 'sem acesso de cadastro');
end $$;
-- turnos (u20_f2 na equipe Licenciamento): simulação mostra a pontuação; alertas e bloqueios antes de gravar
do $$
declare e text := (select valor from t20 where chave = 'esc_coord'); r jsonb;
  function_turno text := 'select public.dfp_escala_turno_salvar(%L::jsonb)';
begin
  perform teste.ent20('u_coord');
  r := public.dfp_escala_turno_salvar(jsonb_build_object('escala_id', e, 'tipo', 'PLANTAO_EXTERNO', 'inicio', '2026-09-01 08:00', 'fim', '2026-09-01 14:00',
         'servidores', jsonb_build_array('u20_f2'), 'simular', true));
  perform teste.v20(r->>'status' = 'SIMULACAO' and r->'previsao'->>'item' = 'PLANTAO_EXTERNO_DIURNO' and (r->'previsao'->>'numero')::int = 12
    and (r->'previsao'->>'pontos_por_servidor')::numeric = 50 and not exists (select 1 from public.dfp_escala_turnos t where t.escala_id = e::uuid),
    'simulação: quem cadastra vê a pontuação que o turno vai gerar (item 12, 50) sem gravar nada');
  r := public.dfp_escala_turno_salvar(jsonb_build_object('escala_id', e, 'tipo', 'PLANTAO_EXTERNO', 'inicio', '2026-09-01 08:00', 'fim', '2026-09-01 14:00', 'servidores', jsonb_build_array('u20_f2')));
  perform teste.v20(r->>'status' = 'OK', 'turno gravado');
  perform teste.deve_falhar(format(function_turno, jsonb_build_object('escala_id', e, 'tipo', 'PLANTAO_INTERNO', 'inicio', '2026-09-01 10:00', 'fim', '2026-09-01 12:00',
    'servidores', jsonb_build_array('u20_f2'))), 'SOBREPOSICAO');
  perform teste.deve_falhar(format(function_turno, jsonb_build_object('escala_id', e, 'tipo', 'PLANTAO_EXTERNO', 'inicio', '2026-09-03 08:00', 'fim', '2026-09-03 12:00',
    'servidores', jsonb_build_array('u20_f3'))), 'FORA_DO_ALCANCE');
  perform teste.deve_falhar(format(function_turno, jsonb_build_object('escala_id', e, 'tipo', 'PLANTAO_EXTERNO', 'inicio', '2026-09-03 12:00', 'fim', '2026-09-03 08:00',
    'servidores', jsonb_build_array('u20_f2'))), 'FIM_ANTES_DO_INICIO');
  perform teste.deve_falhar(format(function_turno, jsonb_build_object('escala_id', e, 'tipo', 'PLANTAO_EXTERNO', 'inicio', '2026-09-03 08:00', 'fim', '2026-09-04 14:00',
    'servidores', jsonb_build_array('u20_f2'))), 'TURNO_LONGO');
  perform teste.deve_falhar(format(function_turno, jsonb_build_object('escala_id', e, 'tipo', 'PLANTAO_EXTERNO', 'inicio', '2026-09-03 08:00', 'fim', '2026-09-03 12:00',
    'servidores', '[]'::jsonb)), 'TURNO_SEM_SERVIDOR');
  perform teste.deve_falhar(format(function_turno, jsonb_build_object('escala_id', e, 'tipo', 'PLANTAO_EXTERNO', 'inicio', '2026-09-14 08:00', 'fim', '2026-09-14 12:00',
    'servidores', jsonb_build_array('u20_f1'))), 'FERIAS');
  perform teste.deve_falhar(format(function_turno, jsonb_build_object('escala_id', e, 'tipo', 'PLANTAO_EXTERNO', 'inicio', '2026-10-01 08:00', 'fim', '2026-10-01 12:00',
    'servidores', jsonb_build_array('u20_f2'))), 'FORA_DA_COMPETENCIA');
  r := public.dfp_escala_turno_salvar(jsonb_build_object('escala_id', e, 'tipo', 'PLANTAO_EXTERNO', 'inicio', '2026-09-16 08:00', 'fim', '2026-09-16 12:00',
         'servidores', jsonb_build_array('u20_f1')));
  perform teste.v20(r->>'status' = 'ALERTAS' and exists (select 1 from jsonb_array_elements(r->'alertas') a where a->>'codigo' = 'DEDICACAO_EXCLUSIVA' and a->>'nivel' = 'ALERTA')
    and not exists (select 1 from public.dfp_escala_alocacoes a where a.servidor_id = 'u20_f1'),
    'dedicação exclusiva (item 28) no dia: alerta e nada gravado sem a confirmação de quem cadastra');
  perform teste.v20(true, 'bloqueios antes de gravar: sobreposição, fora da equipe, fim antes do início, turno longo, sem servidor, férias aprovadas, fora do mês');
  -- os demais turnos de setembro de u20_f2 (classificação automática do art. 6º)
  perform public.dfp_escala_turno_salvar(jsonb_build_object('escala_id', e, 'tipo', x.tipo, 'inicio', x.ini, 'fim', x.fim, 'servidores', jsonb_build_array('u20_f2')))
     from (values ('PLANTAO_EXTERNO', '2026-09-02 20:00', '2026-09-03 02:00'), ('PLANTAO_INTERNO', '2026-09-05 09:00', '2026-09-05 15:00'),
                  ('PLANTAO_EXTERNO', '2026-09-07 19:00', '2026-09-07 23:00'), ('PLANTAO_INTERNO', '2026-09-11 09:00', '2026-09-11 15:00'),
                  ('DIRIGIDA', '2026-09-17 18:00', '2026-09-17 23:00'), ('DIRIGIDA', '2026-09-18 09:00', '2026-09-18 12:00'),
                  ('DIRIGIDA', '2026-09-20 09:00', '2026-09-20 13:00'), ('FUNCAO_INTERNA', '2026-09-22 09:00', '2026-09-22 17:00'),
                  ('PLANTAO_EXTERNO', '2026-09-23 08:00', '2026-09-23 12:00'), ('PLANTAO_INTERNO', '2026-09-24 08:00', '2026-09-24 12:00'),
                  ('PLANTAO_EXTERNO', '2026-09-25 08:00', '2026-09-25 12:00')) x(tipo, ini, fim);
  r := public.dfp_escala_turno_salvar(jsonb_build_object('escala_id', e, 'tipo', 'PLANTAO_EXTERNO', 'inicio', '2026-09-25 14:00', 'fim', '2026-09-25 18:00', 'servidores', jsonb_build_array('u20_f2')));
  perform teste.v20(r->>'status' = 'ALERTAS' and r->'alertas'->0->>'codigo' = 'DOIS_TURNOS_NO_DIA', 'dois turnos do mesmo servidor no mesmo dia: alerta');
  r := public.dfp_escala_turno_salvar(jsonb_build_object('escala_id', e, 'tipo', 'PLANTAO_EXTERNO', 'inicio', '2026-09-25 14:00', 'fim', '2026-09-25 18:00',
         'servidores', jsonb_build_array('u20_f2'), 'confirmar_alertas', true, 'justificativa', 'Reforço no evento do bairro'));
  perform teste.v20(r->>'status' = 'OK' and (select count(*) from public.dfp_escala_turnos t where t.escala_id = e::uuid and t.cancelado_em is null) = 13,
    'alerta confirmado por quem cadastra (com justificativa na trilha): 13 turnos de setembro');
  -- departamento: a sobreposição vale entre a escala do departamento e a da coordenação
  perform teste.ent20('u_dir');
  perform teste.deve_falhar(format(function_turno, jsonb_build_object('escala_id', (select valor from t20 where chave = 'esc_dept'), 'tipo', 'DIRIGIDA',
    'inicio', '2026-09-01 10:00', 'fim', '2026-09-01 12:00', 'servidores', jsonb_build_array('u20_f2'))), 'SOBREPOSICAO');
  r := public.dfp_escala_turno_salvar(jsonb_build_object('escala_id', (select valor from t20 where chave = 'esc_dept'), 'tipo', 'PLANTAO_EXTERNO',
         'inicio', '2026-09-08 08:00', 'fim', '2026-09-08 12:00', 'servidores', jsonb_build_array('u20_f3')));
  perform teste.v20(r->>'status' = 'OK', 'escala do departamento alcança servidor de qualquer coordenação; sobreposição entre níveis bloqueada');
  r := public.dfp_escala_turno_salvar(jsonb_build_object('escala_id', e, 'tipo', 'PLANTAO_EXTERNO', 'inicio', '2026-09-29 08:00', 'fim', '2026-09-29 12:00',
         'servidores', jsonb_build_array('u20_f2'), 'simular', true));
  perform teste.v20(r->>'status' = 'SIMULACAO', 'o cadastro do departamento (Diretor) também alcança as escalas das coordenações');
end $$;
-- publicação com aviso no sino; visibilidade
do $$ declare r jsonb; begin
  perform teste.ent20('u_coord');
  r := public.dfp_escala_publicar((select valor from t20 where chave = 'esc_coord')::uuid);
  perform teste.v20(r->>'status' = 'PUBLICADA' and (r->>'avisados')::int = 1, 'escala publicada: o escalado recebe aviso no sino');
  perform teste.ent20('u_dir');
  perform public.dfp_escala_publicar((select valor from t20 where chave = 'esc_dept')::uuid);
  perform teste.ent20('u20_f2');
  r := public.dfp_notificacoes_minhas();
  perform teste.v20(exists (select 1 from jsonb_array_elements(r->'itens') n where n->>'tipo' = 'ESCALA_PUBLICADA'), 'aviso ESCALA_PUBLICADA no sino do escalado');
  r := public.dfp_escala_minha('2026-09');
  perform teste.v20(jsonb_array_length(r->'turnos') = 13 and (select count(*) from jsonb_array_elements(r->'turnos') t where t->>'item' = 'PLANTAO_FDS_FERIADO') = 3,
    '"Minha escala": 13 turnos do mês com o item que cada um gera (3 de sábado/feriado/ponto facultativo)');
  perform teste.ent20('u20_f3');
  r := public.dfp_escala_listar('2026-09');
  perform teste.v20(jsonb_array_length(r->'escalas') = 1 and r->'escalas'->0->>'nivel' = 'DEPARTAMENTO' and (select count(*) from public.dfp_escalas e where e.competencia = '2026-09-01') = 1,
    'fiscal de outra coordenação vê a escala do departamento, não a da coordenação Licenciamento (RPC e leitura direta com RLS)');
  perform teste.ent20('u20_f1');
  r := public.dfp_escala_listar('2026-09');
  perform teste.v20(jsonb_array_length(r->'escalas') = 2 and not exists (select 1 from jsonb_array_elements(r->'escalas') x where x->>'id' = (select valor from t20 where chave = 'esc_desig')),
    'fiscal da equipe vê a do departamento e a da própria equipe; rascunho não publicado não aparece');
  perform teste.ent20('u_dir');
  r := public.dfp_escala_listar('2026-09');
  perform teste.v20(jsonb_array_length(r->'escalas') >= 2 and exists (select 1 from jsonb_array_elements(r->'escalas') x where x->>'nivel' = 'COORDENACAO'),
    'o Diretor vê as escalas das coordenações');
  r := public.dfp_escala_cobertura('2026-09');
  perform teste.v20(exists (select 1 from jsonb_array_elements(r->'dias') d where d->>'dia' = '2026-09-08' and (d->'por_tipo'->>'PLANTAO_EXTERNO')::int = 1),
    'cobertura de turnos do departamento por dia e tipo (Diretor)');
  perform teste.ent20('u20_f1');
  perform teste.deve_falhar($q$select public.dfp_escala_cobertura('2026-09')$q$, 'cobertura do departamento');
end $$;
-- realizado: quem tem o cadastro confirma; ninguém confirma o próprio; só depois do fim do turno
do $$ declare r jsonb; v jsonb; begin
  perform teste.ent20('u20_f2');
  perform teste.deve_falhar(format($q$select public.dfp_escala_realizado(%L::jsonb)$q$, jsonb_build_array(jsonb_build_object('alocacao_id',
    (select a.id from public.dfp_escala_alocacoes a where a.servidor_id = 'u20_f2' limit 1), 'realizado', 'COMPARECEU'))), 'próprio realizado');
  perform teste.ent20('u_coord');
  select jsonb_agg(jsonb_build_object('alocacao_id', a.id, 'realizado', case t.dia_referencia when '2026-09-23' then 'FALTOU' when '2026-09-24' then 'PARCIAL' else 'COMPARECEU' end))
    into v from public.dfp_escala_alocacoes a join public.dfp_escala_turnos t on t.id = a.turno_id where a.servidor_id = 'u20_f2' and t.escala_id = (select valor from t20 where chave = 'esc_coord')::uuid;
  r := public.dfp_escala_realizado(v);
  perform teste.v20((r->>'registrados')::int = 13, 'realizado do mês confirmado por quem cadastrou (compareceu, faltou, parcial)');
end $$;
-- troca de turno (turno futuro): o colega aceita, quem tem o cadastro aprova
do $$ declare r jsonb; e uuid; v_comp text := to_char(now() + interval '10 days', 'YYYY-MM'); v_dia text := to_char(now() + interval '10 days', 'YYYY-MM-DD');
  a uuid; x uuid; begin
  perform teste.ent20('u_coord');
  e := (public.dfp_escala_criar(jsonb_build_object('nivel', 'COORDENACAO', 'competencia', v_comp, 'titulo', 'Plantão futuro (teste 20)'))->>'id')::uuid;
  perform public.dfp_escala_turno_salvar(jsonb_build_object('escala_id', e, 'tipo', 'PLANTAO_EXTERNO', 'inicio', v_dia || ' 08:00', 'fim', v_dia || ' 12:00',
    'servidores', jsonb_build_array('u20_f1'), 'confirmar_alertas', true));
  perform public.dfp_escala_publicar(e);
  a := (select al.id from public.dfp_escala_alocacoes al join public.dfp_escala_turnos t on t.id = al.turno_id where t.escala_id = e and al.servidor_id = 'u20_f1');
  perform teste.deve_falhar(format($q$select public.dfp_escala_realizado('[{"alocacao_id": "%s", "realizado": "COMPARECEU"}]')$q$, a), 'ainda não terminou');
  perform teste.ent20('u20_f1');
  perform teste.deve_falhar(format($q$select public.dfp_escala_troca_pedir('%s', 'u20_f3', 'Consulta médica marcada')$q$, a), 'não pode assumir');
  x := (public.dfp_escala_troca_pedir(a, 'u20_f2', 'Consulta médica marcada')->>'id')::uuid;
  perform teste.deve_falhar(format($q$select public.dfp_escala_troca_decidir('%s', true)$q$, x), 'sem acesso de cadastro');
  perform teste.ent20('u20_f2');
  perform teste.v20((public.dfp_escala_troca_responder(x, true))->>'situacao' = 'ACEITA', 'o colega aceita a troca');
  perform teste.deve_falhar(format($q$select public.dfp_escala_troca_decidir('%s', true)$q$, x), 'participa da troca');
  perform teste.ent20('u_coord');
  r := public.dfp_prod_pendencias();
  perform teste.v20(exists (select 1 from jsonb_array_elements(r->'trocas_aprovar') t where t->>'id' = x::text), 'pendência: troca aceita aguarda quem cadastrou');
  r := public.dfp_escala_troca_decidir(x, true);
  perform teste.v20(r->>'situacao' = 'APROVADA'
    and exists (select 1 from public.dfp_escala_alocacoes al join public.dfp_escala_turnos t on t.id = al.turno_id where t.escala_id = e and al.servidor_id = 'u20_f2'
                  and al.removida_em is null and al.origem = 'TROCA')
    and not exists (select 1 from public.dfp_escala_alocacoes al where al.id = a and al.removida_em is null),
    'troca aprovada por quem tem o cadastro: o turno passa ao colega (origem TROCA) e sai do solicitante');
  perform teste.ent20('u20_f1');
  perform teste.v20(exists (select 1 from jsonb_array_elements(public.dfp_notificacoes_minhas()->'itens') n where n->>'tipo' = 'ESCALA_TROCA'), 'avisos da troca no sino');
end $$;
-- revogação: o designado perde o cadastro
do $$ begin
  perform teste.ent20('u_dir');
  perform public.dfp_prod_permissao_revogar((select valor from t20 where chave = 'perm_f2')::uuid, 'Fim da designação');
  perform teste.ent20('u20_f2');
  perform teste.deve_falhar($q$select public.dfp_escala_criar('{"nivel": "COORDENACAO", "competencia": "2026-09", "titulo": "Depois da revogação"}')$q$, 'sem acesso de cadastro');
  perform teste.v20(true, 'acesso revogado pelo Diretor (com motivo na trilha): o designado não cadastra mais');
end $$;
reset role;

-- ------------------------------------------------------------------ 6. apuração AUTO (fiscal u20_f1, setembro/2026)
-- 2.14 presente? (contencioso v3 e revisões do art. 65)
select (to_regclass('public.dfp_auto_revisoes') is not null) as v214 \gset
create or replace function teste.doc20(p_id text, p_tipo text, p_em timestamptz, p_rec timestamptz default null, p_status text default 'EMITIDO',
  p_retifica text default null, p_fiscal text default 'u20_f1') returns void language plpgsql as $$
begin
  insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, fiscal_id, status_doc, emitido_em, created_at, data_fato, retifica_documento_id)
  values (p_id, 'niteroi-rj', p_tipo, 2026, 900000 + (select count(*) from public.dfp_documentos), 'T20-' || upper(replace(p_id, '_', '')), p_fiscal, p_status, p_em,
          coalesce(p_rec, p_em + interval '1 minute'), (p_em at time zone 'America/Sao_Paulo')::date, p_retifica);
  if p_retifica is not null then update public.dfp_documentos set status_doc = 'RETIFICADO', retificado_por_documento_id = p_id where id = p_retifica; end if;
end $$;
set session_replication_role = replica;
select teste.doc20('a20s_' || lpad(g::text, 2, '0'), 'AUTO DE INFRAÇÃO', '2026-09-03 10:00-03'::timestamptz + make_interval(mins => g)) from generate_series(1, 15) g;
select teste.doc20(x.id, 'AUTO DE INFRAÇÃO', x.em::timestamptz) from (values ('a20_proc', '2026-09-04 10:00-03'), ('a20_alt', '2026-09-04 11:00-03'),
  ('a20_rev', '2026-09-04 12:00-03'), ('a20_parc', '2026-09-04 13:00-03'), ('a20_reex', '2026-09-04 14:00-03'), ('a20_lock', '2026-09-04 15:00-03'),
  ('a20_canc2', '2026-09-05 10:00-03'), ('a20_canc3', '2026-09-05 11:00-03')) x(id, em);
select teste.doc20('t20_to', 'TERMO DE ORIENTAÇÃO', '2026-09-08 10:00-03');
select teste.doc20('t20_to_r', 'TERMO DE ORIENTAÇÃO', '2026-10-02 10:00-03', null, 'EMITIDO', 't20_to');                -- retificação em outubro
select teste.doc20('t20_fuso', 'NOTIFICAÇÃO', '2026-09-30 22:30-03', '2026-09-30 22:35-03');                         -- 01:30 UTC de 1º/10
select teste.doc20('t20_div', 'INTIMAÇÃO', '2026-09-10 10:00-03', '2026-09-14 10:00-03');                            -- chegou 4 dias depois
select teste.doc20('t20_adiant', 'INTIMAÇÃO', '2026-09-12 15:00-03', '2026-09-12 12:00-03');                         -- relógio 3 h adiantado
select teste.doc20('t20_rasc', 'INTIMAÇÃO', '2026-09-12 16:00-03', null, 'RASCUNHO');
insert into public.dfp_demandas (id, tenant_id, numero_ficha, status, fiscal_id, coordenacao, validacao_status, validacao_em, concluida_em, payload) values
  ('d20_f1', 'niteroi-rj', '20-001', 'Concluída', 'u20_f1', 'Licenciamento', 'Validada', '2026-09-09 15:00-03', '2026-09-09 10:00-03', '{"canal": "Processo", "tipoAcao": "1ª Diligência"}'),
  ('d20_f2', 'niteroi-rj', '20-002', 'Concluída', 'u20_f1', 'Licenciamento', 'Validada', '2026-09-10 15:00-03', '2026-09-10 10:00-03', '{"canal": "Processo", "tipoAcao": "Retorno"}'),
  ('d20_f3', 'niteroi-rj', '20-003', 'Concluída', 'u20_f1', 'Licenciamento', 'Validada', '2026-09-11 15:00-03', '2026-09-11 10:00-03', '{"canal": "Consulta Prévia", "tipoAcao": "1ª Diligência"}'),
  ('d20_f4', 'niteroi-rj', '20-004', 'Concluída', 'u20_f1', 'Licenciamento', 'Validada', '2026-09-11 16:00-03', '2026-09-11 11:00-03', '{"canal": "CI", "tipoAcao": "1ª Diligência"}'),
  ('d20_f5', 'niteroi-rj', 'TESTE-20', 'Concluída', 'u20_f1', 'Licenciamento', 'Validada', '2026-09-12 15:00-03', '2026-09-12 10:00-03', '{"canal": "Processo"}'),
  ('d20_f6', 'niteroi-rj', '20-006', 'Concluída', 'u20_f1', 'Licenciamento', 'Validada', '2026-09-12 15:00-03', '2026-09-12 10:00-03', '{"canal": "Processo", "isTest": true}'),
  ('d20_f7', 'niteroi-rj', '20-007', 'Concluída', 'u20_f1', 'Licenciamento', 'Pendente', null, '2026-09-12 10:00-03', '{"canal": "Processo"}');
insert into public.dfp_apreensoes (tenant_id, numero, fiscal_id, deposito, prazo_guarda, criado_em) values ('niteroi-rj', 'AP20-0001', 'u20_f1', 'Depósito do teste 20', '2026-10-30', '2026-09-15 10:00-03');
insert into public.dfp_lacres (tenant_id, numero, tipo, demanda_id, aplicado_em, aplicado_por) values
  ('niteroi-rj', 'L20-001', 'INTERDICAO', 'd20_f1', '2026-09-09 10:00-03', 'u20_f1'), ('niteroi-rj', 'L20-002', 'INTERDICAO', 'd20_f1', '2026-09-09 10:05-03', 'u20_f1'),
  ('niteroi-rj', 'L20-003', 'INTERDICAO', 'd20_f1', '2026-09-09 10:10-03', 'u20_f1'), ('niteroi-rj', 'L20-004', 'EMBARGO', 'd20_f1', '2026-09-09 10:20-03', 'u20_f1'),
  ('niteroi-rj', 'L20-005', 'APREENSAO', 'd20_f1', '2026-09-09 10:30-03', 'u20_f1');
insert into public.dfp_revistorias (tenant_id, documento_id, fiscal_id, numero_doc, previsto_para, status, atualizado_em)
values ('niteroi-rj', 't20_div', 'u20_f1', 'T20-T20DIV', '2026-09-17', 'CUMPRIDA', '2026-09-18 10:00-03');
insert into public.dfp_contencioso (tenant_id, documento_id, instancia, tipo, protocolo, protocolado_em, status, decisao, decidido_em, decidido_por, criado_por) values
  ('niteroi-rj', 'a20_proc', 1, 'DEFESA', 'P20-0001', '2026-09-20', 'PROCEDENTE', 'Defesa acolhida: auto nulo (teste)', '2026-10-10 15:00-03', 'u_coord', 'u_coord'),
  ('niteroi-rj', 'a20_alt', 1, 'DEFESA', 'P20-0002', '2026-09-20', 'PROCEDENTE', 'Lei posterior extinguiu a infração (teste)', '2026-10-11 15:00-03', 'u_coord', 'u_coord'),
  ('niteroi-rj', 'a20_parc', 1, 'DEFESA', 'P20-0003', '2026-09-20', 'PARCIAL', 'Multa reduzida (teste)', '2026-10-12 15:00-03', 'u_coord', 'u_coord'),
  ('niteroi-rj', 'a20_reex', 1, 'DEFESA', 'P20-0004', '2026-09-20', 'PROCEDENTE', 'Defesa acolhida, sujeita a reexame (teste)', '2026-10-13 15:00-03', 'u_coord', 'u_coord');
set session_replication_role = origin;
\if :v214
update public.dfp_contencioso set reexame_pendente = true where documento_id = 'a20_reex';
insert into public.dfp_auto_revisoes (documento_id, tenant_id, acao, texto, revisado_por, revisado_em)
values ('a20_rev', 'niteroi-rj', 'ANULAR', 'Anulação de ofício por vício formal (teste)', 'u_dir', '2026-10-20 10:00-03');
\endif
-- cancelamentos (setembro ainda em rascunho): RPC antiga (sem classificação) e a nova (com o motivo do art. 5º)
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select public.dfp_cancelar_documento('a20_canc2', 'Cancelado pela chefia por erro de digitação do endereço');
select teste.deve_falhar($q$select public.dfp_cancelar_documento('a20_canc3', 'Cancelado pela chefia por vício de forma', 'TALVEZ')$q$, 'classifique o motivo');
select (public.dfp_cancelar_documento('a20_canc3', 'Cancelado pela chefia por vício de forma', 'NULIDADE'))->>'classificacao_art5' = 'NULIDADE' as cancelado_nulidade;
reset role;
-- apuração com a sessão do banco em UTC (como na nuvem): o fuso do município decide o mês
set timezone = 'UTC';
select set_config('request.jwt.claim.sub', 'a2000000-0000-4000-8000-000000000001', false);
set role authenticated;
do $$ declare r jsonb; l record; n integer; begin
  r := public.dfp_prod_meu_mapa('2026-09');
  perform teste.v20(r->'mapa'->>'estado' = 'RASCUNHO' and r->'mapa'->>'competencia' = '2026-09' and (r->'pode'->>'enviar')::boolean,
    'meu mapa de setembro montado pelo sistema (rascunho, com o detalhe por ato)');
  perform teste.v20(exists (select 1 from teste.lanc20('u20_f1', '2026-09') x where x.chave_fonte = 'DOCUMENTO:t20_to' and x.pontos = 10 and x.detalhe->>'retificado_por' = 'T20-T20TOR')
    and not exists (select 1 from public.dfp_prod_lancamentos x where x.chave_fonte = 'DOCUMENTO:t20_to_r'),
    'retificação conta UMA vez, no mês do documento original (o retificador de outubro não gera pontos)');
  perform teste.v20(exists (select 1 from teste.lanc20('u20_f1', '2026-09') x where x.chave_fonte = 'DOCUMENTO:t20_fuso' and x.situacao = 'CONTA')
    and not exists (select 1 from public.dfp_prod_lancamentos x where x.chave_fonte = 'DOCUMENTO:t20_fuso' and x.competencia <> '2026-09-01'),
    'fuso: notificação de 30/09 às 22h30 (01h30 UTC de 1º/10) conta em SETEMBRO mesmo com a sessão do banco em UTC');
  perform teste.v20((select count(*) from teste.lanc20('u20_f1', '2026-09') x where x.item_chave = 'EMBARGO_INTERDICAO') = 2
    and (select sum(pontos) from teste.lanc20('u20_f1', '2026-09') x where x.item_chave = 'EMBARGO_INTERDICAO') = 100
    and exists (select 1 from teste.lanc20('u20_f1', '2026-09') x where x.item_chave = 'EMBARGO_INTERDICAO' and jsonb_array_length(x.detalhe->'lacres') = 3),
    'lacres do mesmo ato contam 1: três lacres de interdição na mesma demanda e dia = 1 ato; o embargo é outro ato; lacre de apreensão não entra no item 11');
  perform teste.v20((select count(*) from teste.lanc20('u20_f1', '2026-09') x where x.item_chave = 'FICHA_CAMPO') = 2
    and exists (select 1 from teste.lanc20('u20_f1', '2026-09') x where x.item_chave = 'CONSULTA_PREVIA' and x.fonte_id = 'd20_f3')
    and exists (select 1 from teste.lanc20('u20_f1', '2026-09') x where x.item_chave = 'CI_OS' and x.fonte_id = 'd20_f4')
    and not exists (select 1 from teste.lanc20('u20_f1', '2026-09') x where x.item_chave = 'FICHA_CAMPO' and x.fonte_id in ('d20_f3', 'd20_f4', 'd20_f5', 'd20_f6', 'd20_f7')),
    'fichas validadas: item 1 (inclusive retorno); Consulta Prévia → item 4 e CI → item 5 no lugar do 1; ficha de teste e não validada ficam fora');
  perform teste.v20(exists (select 1 from teste.lanc20('u20_f1', '2026-09') x where x.item_chave = 'AUTO_APREENSAO' and x.pontos = 50)
    and exists (select 1 from teste.lanc20('u20_f1', '2026-09') x where x.item_chave = 'VISTORIA_FISCAL' and x.pontos = 15)
    and not exists (select 1 from public.dfp_prod_lancamentos x where x.chave_fonte = 'DOCUMENTO:t20_rasc'),
    'auto de apreensão (50), revistoria concluída como documento de vistoria fiscal (15); rascunho não conta');
  perform teste.v20((select situacao || '/' || motivo from teste.lanc20('u20_f1', '2026-09') x where x.chave_fonte = 'DOCUMENTO:t20_div') = 'CONFERIR/RELOGIO_DIVERGENTE'
    and (select situacao || '/' || motivo from teste.lanc20('u20_f1', '2026-09') x where x.chave_fonte = 'DOCUMENTO:t20_adiant') = 'CONFERIR/RELOGIO_DIVERGENTE'
    and (select hora_aparelho || '|' || hora_servidor from teste.lanc20('u20_f1', '2026-09') x where x.chave_fonte = 'DOCUMENTO:t20_div') is not null,
    'duas horas (aparelho e servidor) gravadas; relógio divergente ou chegada fora da janela offline: A CONFERIR, sem perda nem ponto automático');
  perform teste.v20((select situacao || '/' || motivo from teste.lanc20('u20_f1', '2026-09') x where x.chave_fonte = 'DOCUMENTO:a20_canc2') = 'CONFERIR/AUTO_CANCELADO_SEM_CLASSIFICACAO'
    and not exists (select 1 from public.dfp_prod_lancamentos x where x.chave_fonte = 'DOCUMENTO:a20_canc3'),
    'auto cancelado pela RPC antiga fica A CONFERIR (motivo do art. 5º a classificar); cancelado por nulidade não conta');
  select count(*) into n from teste.lanc20('u20_f1', '2026-09');
  r := public.dfp_prod_apurar();
  perform teste.v20((r->'u20_f1'->>'alterados')::int = 0 and (select count(*) from teste.lanc20('u20_f1', '2026-09')) = n,
    'apuração idempotente: recalcular o mês aberto não duplica nem muda nada (cada lançamento referencia a fonte)');
end $$;
reset role;
set timezone = 'America/Sao_Paulo';
-- a RPC antiga corrigida (app atual): retificação uma vez, mês no fuso do município, coordenadores incluídos
set timezone = 'UTC';
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ declare r jsonb; x jsonb; begin
  r := public.dfp_produtividade('2026-09');
  select y into x from jsonb_array_elements(r->'servidores') y where y->>'servidor_id' = 'u20_f1';
  perform teste.v20((x->'atos'->>'TERMO DE ORIENTAÇÃO')::int = 1 and (x->'atos'->>'NOTIFICAÇÃO')::int = 1 and (x->'atos'->>'AUTO DE INFRAÇÃO')::int = 21
    and exists (select 1 from jsonb_array_elements(r->'servidores') y where y->>'servidor_id' = 'u_coord'),
    'RPC antiga corrigida: retificação conta 1 vez, a notificação das 22h30 de 30/09 fica em setembro (sessão em UTC), cancelado fora, coordenador aparece');
  r := public.dfp_produtividade('2026-10');
  select y into x from jsonb_array_elements(r->'servidores') y where y->>'servidor_id' = 'u20_f1';
  perform teste.v20(coalesce((x->'atos'->>'NOTIFICAÇÃO')::int, 0) = 0 and coalesce((x->'atos'->>'TERMO DE ORIENTAÇÃO')::int, 0) = 0,
    'RPC antiga: outubro sem a notificação de setembro e sem o termo retificador');
end $$;
reset role;
set timezone = 'America/Sao_Paulo';

-- ------------------------------------------------------------------ 7. AGENDA (escalas realizadas de u20_f2)
do $$ declare r jsonb; begin
  r := app.prod_apurar('u20_f2');
  perform teste.v20((select count(*) from teste.lanc20('u20_f2', '2026-09') x where x.item_chave = 'PLANTAO_EXTERNO_DIURNO' and x.situacao = 'CONTA') = 2
    and (select count(*) from teste.lanc20('u20_f2', '2026-09') x where x.item_chave = 'PLANTAO_FDS_FERIADO') = 3
    and (select data_fato from teste.lanc20('u20_f2', '2026-09') x where x.item_chave = 'PLANTAO_EXTERNO_NOTURNO') = '2026-09-02'
    and exists (select 1 from teste.lanc20('u20_f2', '2026-09') x where x.item_chave = 'DIRIGIDA_NOTURNA' and x.pontos = 60)
    and exists (select 1 from teste.lanc20('u20_f2', '2026-09') x where x.item_chave = 'DIRIGIDA_DIURNA' and x.pontos = 30)
    and exists (select 1 from teste.lanc20('u20_f2', '2026-09') x where x.item_chave = 'DIRIGIDA_FDS_FERIADO' and x.pontos = 75)
    and exists (select 1 from teste.lanc20('u20_f2', '2026-09') x where x.item_chave = 'FUNCAO_INTERNA' and x.pontos = 50),
    'escalas realizadas no mapa: itens 12, 13 (cruza a meia-noite = 1 dia), 14 (sábado, feriado e ponto facultativo), 17, 18, 19 e 27');
  perform teste.v20(not exists (select 1 from teste.lanc20('u20_f2', '2026-09') x where x.data_fato = '2026-09-23')
    and (select situacao || '/' || motivo from teste.lanc20('u20_f2', '2026-09') x where x.data_fato = '2026-09-24') = 'CONFERIR/ESCALA_PARCIAL'
    and (select jsonb_array_length(detalhe->'turnos') from teste.lanc20('u20_f2', '2026-09') x where x.data_fato = '2026-09-25') = 2,
    'só o realizado vai ao mapa: falta não pontua, parcial fica A CONFERIR; dois turnos no mesmo dia e item contam 1 dia');
  perform teste.v20((teste.calc20('u20_f2', '2026-09')->'totais'->>'pontos_apurados')::numeric = 675 and (teste.calc20('u20_f2', '2026-09')->'totais'->>'pendencias')::int = 1,
    'u20_f2 em setembro: 675 pontos de escala e 1 item a conferir');
  perform teste.v20(exists (select 1 from jsonb_array_elements(app.prod_alertas_mapa(teste.mapa20('u20_f2', '2026-09'))) a where a->>'codigo' = 'DOIS_PLANTOES_DIA') is false,
    'sem alerta de dois plantões quando os turnos do dia somam um único item');
end $$;

-- ------------------------------------------------------------------ 8. DECLARADO e art. 10
select set_config('request.jwt.claim.sub', 'a2000000-0000-4000-8000-000000000001', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_prod_declarar('{"item": "PARECER_ESTUDO", "data_inicio": "2026-09-21", "descricao": "Parecer sobre o licenciamento de quiosques"}')$q$, 'evidência');
select teste.deve_falhar($q$select public.dfp_prod_declarar('{"item": "PROCESSO_ADMINISTRATIVO", "data_inicio": "2026-09-21", "descricao": "Informação no processo de licença", "evidencia": {"ato": "x123"}}')$q$, 'processo');
select teste.deve_falhar($q$select public.dfp_prod_declarar('{"item": "FICHA_CAMPO", "data_inicio": "2026-09-21", "descricao": "Ficha que eu fiz", "evidencia": {"ato": "x123"}}')$q$, 'não é declarado');
select teste.deve_falhar($q$select public.dfp_prod_declarar('{"item": "PARECER_ESTUDO", "data_inicio": "2026-09-21", "descricao": "Parecer anexado", "evidencia": {"anexo_path": "niteroi-rj/inexistente.pdf"}}')$q$, 'anexo não encontrado');
do $$ declare r jsonb; begin
  r := public.dfp_prod_declarar('{"item": "PARECER_ESTUDO", "data_inicio": "2026-09-21", "descricao": "Parecer sobre o licenciamento de quiosques na orla",
         "evidencia": {"sei_processo": "NIT-050133/000999/2026", "sei_documento": "0001234"}}');
  insert into t20 values ('decl_parecer', r->>'id');
  perform teste.v20(r->>'status' = 'PENDENTE', 'declaração com evidência (processo e documento no SEI) fica pendente da chefia');
  perform teste.deve_falhar($q$select public.dfp_prod_declarar('{"item": "PARECER_ESTUDO", "data_inicio": "2026-09-21", "descricao": "Parecer sobre o licenciamento de quiosques na orla", "evidencia": {"sei_processo": "NIT-050133/000999/2026"}}')$q$, 'duplicada');
  r := public.dfp_prod_declarar('{"item": "GRUPO_TRABALHO", "data_inicio": "2026-09-03", "data_fim": "2026-09-03", "descricao": "Reunião da comissão de posturas",
         "evidencia": {"ato": "Convocação fictícia 5/2026"}}');
  perform teste.v20(r->>'status' = 'ALERTAS' and r->'alertas'->0->>'codigo' = 'PONTOS_DE_CAMPO_NO_DIA',
    'dedicação exclusiva (item 28) em dia com autos lavrados: alerta antes de gravar');
  r := public.dfp_prod_declarar('{"item": "GRUPO_TRABALHO", "data_inicio": "2026-09-03", "data_fim": "2026-09-03", "descricao": "Reunião da comissão de posturas",
         "evidencia": {"ato": "Convocação fictícia 5/2026"}, "confirmar_alertas": true}');
  insert into t20 values ('decl_grupo', r->>'id');
  perform teste.v20(exists (select 1 from jsonb_array_elements(public.dfp_prod_meu_mapa('2026-09')->'alertas') a where a->>'codigo' = 'DEDICACAO_EXCLUSIVA'),
    'o mapa mostra o alerta de dedicação exclusiva com pontos de campo no mesmo dia');
  perform public.dfp_prod_declaracao_cancelar((select id from public.dfp_prod_declaracoes where servidor_id = 'u20_f1' and data_inicio = '2026-09-16'));
  perform teste.v20((select situacao from public.dfp_prod_declaracoes where servidor_id = 'u20_f1' and data_inicio = '2026-09-16') = 'CANCELADA',
    'o fiscal cancela a própria declaração pendente');
  -- ninguém decide o próprio item
  perform teste.deve_falhar(format($q$select public.dfp_prod_item_decidir(%s, true)$q$, (select id from teste.lanc20('u20_f1', '2026-09') x where x.chave_fonte = 'DOCUMENTO:t20_div')), 'chefia imediata');
end $$;
reset role;
-- decisões da chefia imediata (u_coord); o Diretor (nível seguinte) não decide itens com a chefia presente; outro fiscal também não
set role authenticated;
do $$ declare v_div bigint; v_adi bigint; v_c2 bigint; begin
  select id into v_div from teste.lanc20('u20_f1', '2026-09') x where x.chave_fonte = 'DOCUMENTO:t20_div';
  select id into v_adi from teste.lanc20('u20_f1', '2026-09') x where x.chave_fonte = 'DOCUMENTO:t20_adiant';
  select id into v_c2 from teste.lanc20('u20_f1', '2026-09') x where x.chave_fonte = 'DOCUMENTO:a20_canc2';
  perform teste.ent20('u20_f3');
  perform teste.deve_falhar(format($q$select public.dfp_prod_item_decidir(%s, true)$q$, v_div), 'chefia imediata');
  perform teste.ent20('u_dir');
  perform teste.deve_falhar(format($q$select public.dfp_prod_item_decidir(%s, true)$q$, v_div), 'chefia imediata');
  perform teste.ent20('u_coord');
  perform teste.deve_falhar(format($q$select public.dfp_prod_item_decidir(%s, false, 'curto')$q$, v_adi), 'motivo');
  perform teste.deve_falhar(format($q$select public.dfp_prod_item_decidir(%s, true)$q$, v_c2), 'classifique');
  perform public.dfp_prod_item_decidir(v_div, true);
  perform public.dfp_prod_item_decidir(v_adi, false, 'Hora do aparelho adiantada: lavratura não comprovada no dia');
  perform public.dfp_prod_classificar_auto('a20_canc2', 'OUTRA_RAZAO_AUTORIDADE', 'Cancelado por decisão de conveniência da chefia, sem nulidade');
  perform public.dfp_prod_item_decidir((select id from teste.lanc20('u20_f1', '2026-09') x where x.fonte_tipo = 'DECLARACAO' and x.item_chave = 'PARECER_ESTUDO'), true);
  perform public.dfp_prod_item_decidir((select id from teste.lanc20('u20_f1', '2026-09') x where x.fonte_tipo = 'DECLARACAO' and x.item_chave = 'GRUPO_TRABALHO'), false,
    'Convocação não prevê dedicação exclusiva no dia');
  perform teste.v20((select situacao from teste.lanc20('u20_f1', '2026-09') x where x.id = v_div) = 'CONTA'
    and (select situacao || '/' || decisao_papel from teste.lanc20('u20_f1', '2026-09') x where x.id = v_adi) = 'RECUSADO/TITULAR'
    and (select situacao from teste.lanc20('u20_f1', '2026-09') x where x.chave_fonte = 'DOCUMENTO:a20_canc2') = 'CONTA'
    and (select situacao from public.dfp_prod_declaracoes where id = (select valor from t20 where chave = 'decl_parecer')::uuid) = 'VALIDADA'
    and (select situacao from public.dfp_prod_declaracoes where id = (select valor from t20 where chave = 'decl_grupo')::uuid) = 'RECUSADA',
    'chefia imediata aceita/recusa (com motivo) os itens a conferir e declarados; auto cancelado por outra razão de autoridade continua contando (art. 5º, p.u.)');
  perform teste.ent20('u20_f1');
  perform public.dfp_prod_apurar();
  perform teste.v20((select situacao from teste.lanc20('u20_f1', '2026-09') x where x.id = v_div) = 'CONTA'
    and (select situacao from teste.lanc20('u20_f1', '2026-09') x where x.id = v_adi) = 'RECUSADO',
    'a decisão da chefia sobre o item a conferir é mantida quando a apuração roda de novo');
  perform teste.v20(exists (select 1 from jsonb_array_elements(public.dfp_notificacoes_minhas()->'itens') n where n->>'tipo' = 'PROD_ITEM_RECUSADO'), 'recusa avisada ao fiscal');
end $$;
-- art. 10: só o Diretor, com relatório
do $$ declare r jsonb; begin
  perform teste.ent20('u_coord');
  perform teste.deve_falhar($q$select public.dfp_prod_art10_lancar('u20_f1', '2026-09', 100, 'Fiscalização especial do evento náutico com relatório anexo')$q$, 'só pelo Diretor');
  perform teste.ent20('u_dir');
  perform teste.deve_falhar($q$select public.dfp_prod_art10_lancar('u_dir', '2026-09', 100, 'Fiscalização especial do evento náutico com relatório anexo')$q$, 'só pelo Diretor');
  perform teste.deve_falhar($q$select public.dfp_prod_art10_lancar('u20_f1', '2026-09', 100, 'curto')$q$, 'relatório');
  perform teste.deve_falhar($q$select public.dfp_prod_art10_lancar('u20_f1', '2026-09', 700, 'Fiscalização especial do evento náutico com relatório anexo')$q$, 'pontos inválidos');
  r := public.dfp_prod_art10_lancar('u20_f1', '2026-09', 100, 'Fiscalização especial do evento náutico, complexidade alta, relatório SEI 0004321', '{"sei_documento": "0004321"}');
  perform teste.v20(r->>'competencia' = '2026-09' and (select situacao || '/' || decisao_papel from teste.lanc20('u20_f1', '2026-09') x where x.origem = 'ART10') = 'CONTA/DIRETOR',
    'art. 10: fiscalização especial lançada só pelo Diretor, com relatório (não no próprio mapa)');
end $$;
reset role;
select teste.v20((teste.calc20('u20_f1', '2026-09')->'totais'->>'pontos_apurados')::numeric = 1095 and (teste.calc20('u20_f1', '2026-09')->'totais'->>'pendencias')::int = 0,
  'u20_f1 em setembro: 1095 pontos apurados (22 autos, TO, notificação, intimação aceita, 4 fichas, apreensão, 2 atos de lacre, revistoria, parecer, art. 10)');

-- ------------------------------------------------------------------ 9. mapa de setembro: cadeia, PDF, contestação, assinaturas, congelamento
-- fluxos repetidos (outros meses): percorre a cadeia com quem pode agir, gera o PDF e registra as duas assinaturas
create or replace function teste.cadeia20(p_srv text, p_comp text) returns text language plpgsql as $$
declare m public.dfp_prod_mapas; c record; k integer := 0;
begin
  loop
    m := teste.mapa20(p_srv, p_comp);
    exit when m.cadeia_completa_em is not null or k > 5;
    select * into c from app.prod_candidatos(m, app.hoje(m.tenant_id)) limit 1;
    if c.servidor_id is null then return 'SEM_VALIDADOR:' || m.estado; end if;
    perform teste.ent20(c.servidor_id);
    perform public.dfp_prod_mapa_validar(m.id);
    k := k + 1;
  end loop;
  return (teste.mapa20(p_srv, p_comp)).estado;
end $$;
create or replace function teste.assinar20(p_srv text, p_comp text, p_gerador text) returns text language plpgsql as $$
declare m public.dfp_prod_mapas; p jsonb; r jsonb; h text := md5(p_srv || p_comp);
begin
  m := teste.mapa20(p_srv, p_comp);
  perform teste.ent20(p_gerador);
  p := public.dfp_prod_mapas_preparar(p_comp, array[m.id]);
  if jsonb_array_length(p->'prontos') = 0 then return 'NAO_PREPARADO:' || (p->'faltam')::text; end if;
  perform public.dfp_prod_mapas_registrar_pdf(jsonb_build_array(jsonb_build_object('mapa_id', m.id, 'pdf_path', teste.pdf20(m.id, '', p_gerador),
    'hash_pdf_sha256', h || h)));
  r := public.dfp_srv_prod_mapa_assinatura((select s.auth_user_id from public.dfp_servidores s where s.id = p_srv), m.id, 'FISCAL', teste.pdf20(m.id, '_assinado_fiscal', p_srv),
         md5(h) || md5(h), h || h, 'VALIDA', '{}'::jsonb, 'FISCAL GOV.BR', now());
  m := teste.mapa20(p_srv, p_comp);
  r := public.dfp_srv_prod_mapa_assinatura((select s.auth_user_id from public.dfp_servidores s where s.id = m.signatario_diretor_id), m.id, 'DIRETOR',
         teste.pdf20(m.id, '_assinado_diretor', m.signatario_diretor_id), md5(md5(h)) || md5(md5(h)), md5(h) || md5(h), 'VALIDA', '{}'::jsonb, 'DIRETOR GOV.BR', now());
  return (teste.mapa20(p_srv, p_comp)).estado;
end $$;
set role authenticated;
do $$ declare r jsonb; m public.dfp_prod_mapas; begin
  perform teste.ent20('u20_f1');
  r := public.dfp_prod_mapa_enviar('2026-09');
  m := teste.mapa20('u20_f1', '2026-09');
  perform teste.v20(m.estado = 'ENVIADO' and m.etapa_atual = 'CHEFIA_IMEDIATA' and m.etapas = array['CHEFIA_IMEDIATA', 'DIRETOR'] and m.enviado_atrasado
    and r->'validadores'->0->>'servidor_id' = 'u_coord',
    'mapa enviado à chefia imediata (depois do dia 5: marcado como atrasado); cadeia sem Secretário = chefia imediata → Diretor');
  perform teste.deve_falhar($q$select public.dfp_prod_mapa_enviar('2026-09')$q$, 'já foi enviado');
  perform teste.deve_falhar(format($q$select public.dfp_prod_mapa_validar('%s')$q$, m.id), 'você não valida');
  perform teste.ent20('u_fa');
  perform teste.deve_falhar(format($q$select public.dfp_prod_mapa_validar('%s')$q$, m.id), 'você não valida');
  perform teste.ent20('u_dir');
  perform teste.deve_falhar(format($q$select public.dfp_prod_mapa_validar('%s')$q$, m.id), 'você não valida');
  perform teste.ent20('u_coord');
  perform teste.v20(exists (select 1 from jsonb_array_elements(public.dfp_prod_pendencias()->'validar') p where p->>'mapa_id' = m.id::text and p->>'etapa' = 'CHEFIA_IMEDIATA'),
    'pendências da chefia imediata: o mapa enviado');
  perform public.dfp_prod_mapa_validar(m.id);
  m := teste.mapa20('u20_f1', '2026-09');
  perform teste.v20(m.estado = 'CHEFIA_IMEDIATA' and m.etapa_atual = 'DIRETOR', 'chefia imediata valida: o mapa vai ao Diretor');
  perform teste.ent20('u_dir');
  perform public.dfp_prod_mapa_validar(m.id);
  m := teste.mapa20('u20_f1', '2026-09');
  perform teste.v20(m.estado = 'DIRETOR' and m.etapa_atual is null and m.cadeia_completa_em is not null,
    'Diretor ratifica: SEM Secretário cadastrado a cadeia termina no Diretor (cadeia completa)');
  perform teste.deve_falhar(format($q$select public.dfp_prod_mapa_validar('%s')$q$, m.id), 'não está em validação');
end $$;
reset role;
-- mês fora do rascunho: lançamento não muda (nem pelo banco)
select teste.deve_falhar($q$update public.dfp_prod_lancamentos set pontos = 999 where servidor_id = 'u20_f1' and competencia = '2026-09-01' and chave_fonte = 'DOCUMENTO:t20_fuso'$q$, 'saiu do rascunho');
select teste.deve_falhar($q$insert into public.dfp_prod_lancamentos (tenant_id, servidor_id, competencia, competencia_fato, item_chave, origem, chave_fonte, fonte_tipo, fonte_id, pontos, situacao)
  values ('niteroi-rj', 'u20_f1', '2026-09-01', '2026-09-01', 'NOTIFICACAO', 'AUTO', 'DOCUMENTO:inventado', 'DOCUMENTO', 'inventado', 20, 'CONTA')$q$, 'saiu do rascunho');
-- mapa do Diretor sem Secretário: aguardando validador; o admin designa (nunca um subordinado do Diretor)
set role authenticated;
do $$ declare m public.dfp_prod_mapas; begin
  perform teste.ent20('u_dir');
  perform public.dfp_prod_mapa_enviar('2026-09');
  m := teste.mapa20('u_dir', '2026-09');
  perform teste.v20(m.estado = 'AGUARDANDO_VALIDADOR' and m.etapa_atual = 'SECRETARIO' and m.etapas = array['SECRETARIO'],
    'mapa do próprio Diretor vai ao Secretário; sem Secretário fica AGUARDANDO_VALIDADOR');
  perform teste.deve_falhar(format($q$select public.dfp_prod_mapa_validar('%s')$q$, m.id), 'você não valida');
  perform teste.ent20('u_coord');
  perform teste.deve_falhar(format($q$select public.dfp_prod_designar_validador('%s', 'u_coord', 'Designação pelo coordenador')$q$, m.id), 'administrador');
  perform teste.ent20('u_admin');
  perform teste.v20(exists (select 1 from jsonb_array_elements(public.dfp_prod_pendencias()->'designar_validador') p where p->>'mapa_id' = m.id::text),
    'pendência do administrador: mapa aguardando validador');
  perform teste.deve_falhar(format($q$select public.dfp_prod_designar_validador('%s', 'u_coord', 'Validação do mapa do Diretor (portaria)')$q$, m.id), 'subordinado');
  perform teste.deve_falhar(format($q$select public.dfp_prod_designar_validador('%s', 'u_dir', 'Validação do mapa do Diretor (portaria)')$q$, m.id), 'dono do mapa');
  perform public.dfp_prod_designar_validador(m.id, 'u_admin', 'Validação do mapa do Diretor (portaria fictícia 9/2026)');
  perform public.dfp_prod_mapa_validar(m.id);
  m := teste.mapa20('u_dir', '2026-09');
  perform teste.v20(m.cadeia_completa_em is not null and m.estado = 'SECRETARIO'
    and exists (select 1 from public.dfp_prod_mapa_eventos e where e.mapa_id = m.id and e.acao = 'VALIDADO' and e.papel = 'DESIGNADO' and e.servidor_id = 'u_admin'),
    'o validador designado pelo admin valida o mapa do Diretor (trilha: papel DESIGNADO); o Diretor nunca valida o próprio');
end $$;
-- geração do PDF: só Diretor/autorizado, só com a cadeia completa; os que faltam vêm listados com a etapa
do $$ declare r jsonb; m public.dfp_prod_mapas; v_cod text; begin
  m := teste.mapa20('u20_f1', '2026-09');
  perform teste.ent20('u_coord');
  perform teste.deve_falhar($q$select public.dfp_prod_mapas_preparar('2026-09')$q$, 'Gerar mapas');
  perform teste.ent20('u_dir');
  r := public.dfp_prod_mapas_preparar('2026-09');
  perform teste.v20(exists (select 1 from jsonb_array_elements(r->'prontos') p where p->>'mapa_id' = m.id::text and p->>'numero' ~ '^MPF-\d{4}-\d{4}$'
      and p->>'codigo_verificacao' ~ '^[A-HJ-NP-Z2-9]{10}$' and (p->'conteudo'->'calculo'->'totais'->>'pontos_finais')::numeric = 600
      and p->'conteudo'->>'schema' = 'dfp.prod.mapa/1' and jsonb_array_length(p->'conteudo'->'trilha') >= 3 and jsonb_array_length(p->'conteudo'->'detalhe') > 20)
    and exists (select 1 from jsonb_array_elements(r->'faltam') f where f->>'servidor' = 'FISCAL VINTE DOIS' and f->>'motivo' = 'CADEIA_INCOMPLETA' and f->>'estado' = 'RASCUNHO'),
    'Diretor gera em lote: número MPF, código verificador, conteúdo congelado (Anexo II, banco, detalhe por ato e trilha); quem falta aparece com a etapa');
  m := teste.mapa20('u20_f1', '2026-09'); v_cod := m.codigo_verificacao;
  insert into t20 values ('cod_set', v_cod);
  perform teste.deve_falhar(format($q$select public.dfp_prod_mapas_registrar_pdf('[{"mapa_id": "%s", "pdf_path": "niteroi-rj/outro.pdf", "hash_pdf_sha256": "%s"}]')$q$, m.id, repeat('a', 64)), 'caminho do PDF');
  perform teste.deve_falhar(format($q$select public.dfp_prod_mapas_registrar_pdf('[{"mapa_id": "%s", "pdf_path": "%s", "hash_pdf_sha256": "%s"}]')$q$, m.id,
    'niteroi-rj/produtividade/2026-09/' || m.numero || '_' || m.id || '.pdf', repeat('a', 64)), 'armazenamento');
  perform public.dfp_prod_mapas_registrar_pdf(jsonb_build_array(jsonb_build_object('mapa_id', m.id, 'pdf_path', teste.pdf20(m.id, '', 'u_dir'), 'hash_pdf_sha256', repeat('a', 64))));
  m := teste.mapa20('u20_f1', '2026-09');
  perform teste.v20(m.estado = 'AGUARDANDO_ASSINATURA_FISCAL' and m.hash_pdf = repeat('a', 64) and m.gerado_por = 'u_dir', 'PDF registrado (hash): aguarda a assinatura gov.br do fiscal');
  -- contestação: o fiscal discorda da recusa antes de assinar → o mapa volta à cadeia
  perform teste.ent20('u20_f1');
  perform teste.deve_falhar(format($q$select public.dfp_prod_mapa_contestar('%s', 'Discordo da recusa da intimação', '{}')$q$, m.id), 'itens recusados');
  r := public.dfp_prod_mapa_contestar(m.id, 'A intimação foi lavrada no dia: o relógio do tablet estava errado',
         array[(select id from teste.lanc20('u20_f1', '2026-09') x where x.chave_fonte = 'DOCUMENTO:t20_adiant')]);
  m := teste.mapa20('u20_f1', '2026-09');
  perform teste.v20(m.estado = 'ENVIADO' and m.etapa_atual = 'CHEFIA_IMEDIATA' and m.pdf_path is null and m.cadeia_completa_em is null
    and (select situacao || '/' || coalesce(contestacao_motivo, '') from teste.lanc20('u20_f1', '2026-09') x where x.chave_fonte = 'DOCUMENTO:t20_adiant') like 'CONFERIR/A intimação%',
    'contestação antes de assinar: o item volta a decidir, o PDF é descartado e o mapa volta ao começo da cadeia');
  perform teste.ent20('u_coord');
  perform teste.deve_falhar(format($q$select public.dfp_prod_mapa_validar('%s')$q$, m.id), 'decida');
  perform public.dfp_prod_item_decidir((select id from teste.lanc20('u20_f1', '2026-09') x where x.chave_fonte = 'DOCUMENTO:t20_adiant'), false,
    'Mantida a recusa: sem outra prova da data da lavratura');
end $$;
reset role;
select teste.v20(teste.cadeia20('u20_f1', '2026-09') = 'DIRETOR', 'depois da contestação a cadeia é percorrida de novo (chefia imediata → Diretor)');
set role authenticated;
do $$ declare m public.dfp_prod_mapas; begin
  perform teste.ent20('u_dir');
  perform public.dfp_prod_mapas_preparar('2026-09', array[(teste.mapa20('u20_f1', '2026-09')).id]);
  m := teste.mapa20('u20_f1', '2026-09');
  perform teste.v20(m.codigo_verificacao <> (select valor from t20 where chave = 'cod_set') and m.numero like 'MPF-%',
    'nova geração: mesmo número, código verificador novo (o PDF descartado não valida)');
  perform public.dfp_prod_mapas_registrar_pdf(jsonb_build_array(jsonb_build_object('mapa_id', m.id, 'pdf_path', teste.pdf20(m.id, '', 'u_dir'), 'hash_pdf_sha256', repeat('a', 64))));
end $$;
reset role;
-- assinaturas gov.br registradas pelo serviço (Edge Function): fiscal primeiro, depois o Diretor sobre o PDF do fiscal
set role service_role;
do $$ declare m public.dfp_prod_mapas := teste.mapa20('u20_f1', '2026-09'); r jsonb; v_f text; v_d text; begin
  v_f := teste.pdf20(m.id, '_assinado_fiscal', 'u20_f1'); v_d := teste.pdf20(m.id, '_assinado_diretor', 'u_dir');
  perform teste.deve_falhar(format($q$select public.dfp_srv_prod_mapa_assinatura('d1d1d1d1-0000-4000-8000-000000000006', '%s', 'FISCAL', '%s', '%s', '%s', 'VALIDA', '{}', 'X', now())$q$,
    m.id, v_f, repeat('b', 64), repeat('a', 64)), 'próprio fiscal');
  perform teste.deve_falhar(format($q$select public.dfp_srv_prod_mapa_assinatura('a2000000-0000-4000-8000-000000000001', '%s', 'DIRETOR', '%s', '%s', '%s', 'VALIDA', '{}', 'X', now())$q$,
    m.id, v_d, repeat('c', 64), repeat('b', 64)), 'aguarda a assinatura do Diretor');
  r := public.dfp_srv_prod_mapa_assinatura('a2000000-0000-4000-8000-000000000001', m.id, 'FISCAL', v_f, repeat('b', 64), repeat('9', 64), 'VALIDA', '{}', 'FISCAL VINTE UM', now());
  perform teste.v20(not (r->>'aceito')::boolean and r->>'motivo' = 'pdf_base_divergente' and (teste.mapa20('u20_f1', '2026-09')).estado = 'AGUARDANDO_ASSINATURA_FISCAL',
    'assinatura do fiscal sobre outro PDF (base diferente do gerado) é recusada');
  r := public.dfp_srv_prod_mapa_assinatura('a2000000-0000-4000-8000-000000000001', m.id, 'FISCAL', v_f, repeat('b', 64), repeat('a', 64), 'VALIDA', '{"assinaturas": 1}', 'FISCAL VINTE UM', now());
  perform teste.v20((r->>'aceito')::boolean and r->>'estado' = 'AGUARDANDO_ASSINATURA_DIRETOR', 'assinatura gov.br do fiscal aceita sobre o PDF gerado');
  perform teste.deve_falhar(format($q$select public.dfp_srv_prod_mapa_assinatura('22222222-2222-2222-2222-222222222222', '%s', 'DIRETOR', '%s', '%s', '%s', 'VALIDA', '{}', 'X', now())$q$,
    m.id, v_d, repeat('c', 64), repeat('b', 64)), 'campo DIRETOR');
  r := public.dfp_srv_prod_mapa_assinatura('d1d1d1d1-0000-4000-8000-000000000006', m.id, 'DIRETOR', v_d, repeat('c', 64), repeat('a', 64), 'VALIDA', '{}', 'DIRETORA TESTE', now());
  perform teste.v20(not (r->>'aceito')::boolean and r->>'motivo' = 'pdf_base_divergente',
    'assinatura do Diretor sobre o PDF ORIGINAL (e não sobre o já assinado pelo fiscal) é recusada');
  r := public.dfp_srv_prod_mapa_assinatura('d1d1d1d1-0000-4000-8000-000000000006', m.id, 'DIRETOR', v_d, repeat('c', 64), repeat('b', 64), 'INVALIDA', '{}', 'DIRETORA TESTE', now());
  perform teste.v20(not (r->>'aceito')::boolean and r->>'motivo' = 'assinatura_invalida', 'assinatura inválida (conferência da Edge Function) é recusada');
  r := public.dfp_srv_prod_mapa_assinatura('d1d1d1d1-0000-4000-8000-000000000006', m.id, 'DIRETOR', v_d, repeat('c', 64), repeat('b', 64), 'VALIDA', '{}', 'DIRETORA TESTE', now());
  m := teste.mapa20('u20_f1', '2026-09');
  perform teste.v20((r->>'aceito')::boolean and m.estado = 'ASSINADO' and m.hash_congelado ~ '^[0-9a-f]{64}$' and m.congelado_em is not null
    and m.diretor_hash = repeat('c', 64) and m.fiscal_hash = repeat('b', 64)
    and (select count(*) from public.dfp_prod_mapa_assinaturas a where a.mapa_id = m.id) = 5,
    'Diretor assina sobre o PDF do fiscal sem alteração: mapa ASSINADO e congelado com hash; todas as tentativas ficam registradas');
end $$;
reset role;
do $$ declare b record; c jsonb := teste.calc20('u20_f1', '2026-09'); begin
  perform teste.v20((c->'totais'->>'pontos_apurados')::numeric = 1095 and (c->'totais'->>'pontos_finais')::numeric = 600 and (c->'totais'->>'excedente')::numeric = 495
    and (c->'banco'->>'credito')::numeric = 150 and (c->'banco'->>'desprezado')::numeric = 345 and (c->'banco'->>'saldo_final')::numeric = 150,
    'cota 600 (art. 3º); excedente 495: 150 ao banco (teto) e 345 desprezados (art. 4º)');
  perform teste.v20((select string_agg(tipo || ':' || pontos::int || ':' || saldo_apos::int, ',' order by id) from public.dfp_prod_banco where servidor_id = 'u20_f1') = 'CREDITO:150:150,DESPREZADO:345:150',
    'livro-razão do banco gravado no congelamento: crédito 150 (saldo 150) e 345 desprezados');
end $$;
select teste.deve_falhar($q$update public.dfp_prod_mapas set estado = 'RASCUNHO' where servidor_id = 'u20_f1' and competencia = '2026-09-01'$q$, 'congelado');
select teste.deve_falhar($q$update public.dfp_prod_mapas set conteudo = '{}' where servidor_id = 'u20_f1' and competencia = '2026-09-01'$q$, 'congelado');
select teste.deve_falhar($q$delete from public.dfp_prod_banco where servidor_id = 'u20_f1'$q$, 'append-only');
set role authenticated;
select teste.ent20('u_dir');
select teste.deve_falhar(format($q$select public.dfp_prod_mapa_devolver('%s', 'Devolver o mapa assinado para corrigir')$q$, (teste.mapa20('u20_f1', '2026-09')).id), 'não pode devolver');
reset role;
-- validador público (QR): número + código
set role service_role;
do $$ declare m public.dfp_prod_mapas := teste.mapa20('u20_f1', '2026-09'); r jsonb; begin
  r := public.dfp_srv_prod_mapa_validar(m.numero, m.codigo_verificacao);
  perform teste.v20(r->>'status' = 'encontrado' and (r->>'assinado')::boolean and (r->>'pontos')::numeric = 600 and r->>'matricula' like '%*%' and r->>'hash_congelado' = m.hash_congelado,
    'validador público do mapa: número + código, dados mínimos (matrícula mascarada), hashes do congelamento');
  perform teste.v20(public.dfp_srv_prod_mapa_validar(m.numero, 'ZZZZZZZZZZ')->>'status' = 'nao_encontrado' and public.dfp_srv_prod_mapa_validar(m.numero, '')->>'status' = 'codigo_obrigatorio',
    'código errado não valida; sem código não consulta');
  r := public.dfp_srv_prod_mapa_dados(m.id);
  perform teste.v20(r->>'fiscal_hash' = repeat('b', 64) and r->>'caminho_assinado_diretor' like '%_assinado_diretor.pdf' and r->'diretor'->>'id' = 'u_dir',
    'dados para a Edge Function: caminhos e hashes esperados e os nomes de fiscal e Diretor');
end $$;
reset role;

-- ------------------------------------------------------------------ 10. ajustes no mês seguinte (fato tardio e estorno), mês fechado da escala
set session_replication_role = replica;
select teste.doc20('t20_tardio', 'NOTIFICAÇÃO', '2026-09-29 10:00-03', '2026-10-08 10:00-03');                     -- de setembro, chegou depois do fechamento
update public.dfp_demandas set validacao_status = 'Pendente', validacao_em = null where id = 'd20_f2';                 -- validação desfeita depois do congelamento
select teste.doc20('a20o_' || lpad(g::text, 2, '0'), 'AUTO DE INFRAÇÃO', '2026-10-05 10:00-03'::timestamptz + make_interval(mins => g)) from generate_series(1, 22) g;
select teste.doc20('a20n_' || lpad(g::text, 2, '0'), 'AUTO DE INFRAÇÃO', '2026-11-05 10:00-03'::timestamptz + make_interval(mins => g)) from generate_series(1, 16) g;
select teste.doc20('a20fc_' || g, 'AUTO DE INFRAÇÃO', '2026-10-07 10:00-03'::timestamptz + make_interval(mins => g), null, 'EMITIDO', null, 'u_fc') from generate_series(1, 3) g;
set session_replication_role = origin;
do $$ declare r jsonb; begin
  r := app.prod_apurar('u20_f1');
  perform teste.v20((select competencia || '/' || ajuste || '/' || competencia_fato || '/' || situacao || '/' || motivo from public.dfp_prod_lancamentos where chave_fonte = 'DOCUMENTO:t20_tardio')
      = '2026-10-01/true/2026-09-01/CONFERIR/RELOGIO_DIVERGENTE',
    'ato de setembro que chegou depois do fechamento: AJUSTE em outubro (referência a setembro), a conferir pela chefia');
  perform teste.v20((select pontos || '/' || ajuste || '/' || motivo || '/' || competencia from public.dfp_prod_lancamentos where chave_fonte = 'FICHA:d20_f2' and competencia = '2026-10-01')
      = '-15.00/true/ESTORNO/2026-10-01'
    and (select pontos from public.dfp_prod_lancamentos where chave_fonte = 'FICHA:d20_f2' and competencia = '2026-09-01') = 15,
    'fato desfeito depois do congelamento: setembro não muda; ESTORNO no mês seguinte com referência ao fato original');
  perform teste.v20((app.prod_apurar('u20_f1')->>'alterados')::int = 0, 'apuração reaplicada com ajustes: idempotente');
  perform teste.v20((select string_agg(chave_fonte, ',') from public.dfp_prod_lancamentos where servidor_id = 'u20_f1' and situacao in ('CONFERIR', 'PENDENTE')
                      and competencia = '2026-10-01') = 'DOCUMENTO:t20_tardio',
    'itens já conferidos em setembro (aceito e recusado) não voltam a conferir no mês seguinte');
  -- relógio coerente (janela offline ampliada), mas chegada depois do dia 5 do mês seguinte: a conferir
  update public.dfp_prod_tabelas set parametros = parametros || '{"janela_offline_horas": 240}' where tenant_id = 'niteroi-rj';
  set session_replication_role = replica;
  perform teste.doc20('t20_fecha', 'NOTIFICAÇÃO', '2026-09-30 10:00-03', '2026-10-06 10:00-03');
  set session_replication_role = origin;
  perform app.prod_apurar('u20_f1');
  perform teste.v20((select competencia || '/' || situacao || '/' || motivo from public.dfp_prod_lancamentos where chave_fonte = 'DOCUMENTO:t20_fecha')
      = '2026-10-01/CONFERIR/CHEGOU_APOS_FECHAMENTO',
    'ato com hora coerente que chegou depois do fechamento (dia 5): A CONFERIR, como ajuste no 1º mês aberto');
  update public.dfp_prod_tabelas set parametros = parametros - 'janela_offline_horas' where tenant_id = 'niteroi-rj';
  set session_replication_role = replica;
  delete from public.dfp_documentos where id = 't20_fecha';
  set session_replication_role = origin;
  perform app.prod_apurar('u20_f1');
  perform teste.v20(not exists (select 1 from public.dfp_prod_lancamentos where chave_fonte = 'DOCUMENTO:t20_fecha'), 'fato que deixa de existir sai do mês aberto');
end $$;

-- ------------------------------------------------------------------ 11. outubro: cadeia com Secretário, devolução, banco no teto
set role authenticated;
do $$ declare m public.dfp_prod_mapas; begin
  perform teste.ent20('u_admin');
  perform public.dfp_admin_prod_departamento('posturas', 'u_dir', 'u20_sec', 'Portaria fictícia 21/2026');
  perform teste.v20(teste.etapas20('u20_f1') = array['CHEFIA_IMEDIATA', 'DIRETOR', 'SECRETARIO'] and teste.etapas20('u_dir') = array['SECRETARIO'],
    'com Secretário cadastrado: chefia imediata → Diretor → Secretário');
  perform teste.ent20('u_coord');
  perform public.dfp_prod_item_decidir((select id from public.dfp_prod_lancamentos where chave_fonte = 'DOCUMENTO:t20_tardio'), true);
  perform teste.ent20('u20_f1');
  perform public.dfp_prod_mapa_enviar('2026-10');
  m := teste.mapa20('u20_f1', '2026-10');
  perform teste.ent20('u_coord');
  perform teste.deve_falhar(format($q$select public.dfp_prod_mapa_devolver('%s', 'curto')$q$, m.id), 'motivo');
  perform public.dfp_prod_mapa_devolver(m.id, 'Anexar a convocação do curso informado no mês');
  m := teste.mapa20('u20_f1', '2026-10');
  perform teste.ent20('u20_f1');
  perform teste.v20(m.estado = 'RASCUNHO' and (public.dfp_prod_meu_mapa('2026-10')->'mapa'->>'devolvido_motivo') = 'Anexar a convocação do curso informado no mês'
    and exists (select 1 from jsonb_array_elements(public.dfp_notificacoes_minhas()->'itens') n where n->>'tipo' = 'MAPA_DEVOLVIDO'),
    'devolução com motivo: o mapa volta ao rascunho do fiscal, que é avisado');
  perform public.dfp_prod_mapa_enviar('2026-10');
end $$;
reset role;
do $$ begin
  perform teste.v20(teste.cadeia20('u20_f1', '2026-10') = 'SECRETARIO', 'cadeia de outubro completa');
  perform teste.v20((select string_agg(e.etapa || ':' || e.servidor_id, ',' order by e.id) from public.dfp_prod_mapa_eventos e join public.dfp_prod_mapas m on m.id = e.mapa_id
               where m.servidor_id = 'u20_f1' and m.competencia = '2026-10-01' and e.acao = 'VALIDADO') = 'CHEFIA_IMEDIATA:u_coord,DIRETOR:u_dir,SECRETARIO:u20_sec',
    'outubro percorre chefia imediata → Diretor → Secretário (o Secretário valida por último)');
end $$;
select teste.v20(teste.assinar20('u20_f1', '2026-10', 'u_dir') = 'ASSINADO', 'outubro gerado e assinado (fiscal e Diretor)');
do $$ declare c jsonb := teste.calc20('u20_f1', '2026-10'); begin
  perform teste.v20((c->'totais'->>'pontos_apurados')::numeric = 665 and (c->'totais'->>'ajustes')::numeric = 5 and (c->'banco'->>'saldo_anterior')::numeric = 150
    and (c->'banco'->>'credito')::numeric = 0 and (c->'banco'->>'desprezado')::numeric = 65 and (c->'banco'->>'saldo_final')::numeric = 150
    and (c->'totais'->>'pontos_finais')::numeric = 600,
    'outubro: 665 (22 autos + ajuste tardio aceito − estorno); saldo já no teto: excedente 65 desprezado, saldo continua 150');
end $$;
-- tabela usada em mapa enviado: valores não mudam (nova versão); parâmetros [decidir] mudam
select teste.deve_falhar($q$update public.dfp_prod_tabelas set cota = 700 where tenant_id = 'niteroi-rj'$q$, 'nova versão');
select teste.deve_falhar($q$update public.dfp_prod_itens set pontos = 35 where tenant_id = 'niteroi-rj' and chave = 'AUTO_INFRACAO'$q$, 'nova versão');
update public.dfp_prod_tabelas set parametros = parametros || '{"janela_ajuste_meses": 12}' where tenant_id = 'niteroi-rj';
select teste.v20(true, 'versão da tabela usada em mapa enviado: cota e itens travados; parâmetros [decidir] continuam alteráveis');

-- ------------------------------------------------------------------ 12. art. 5º e novembro (desconto pode consumir o banco)
set role authenticated;
select teste.ent20('u_coord');
select (public.dfp_cancelar_documento('a20_lock', 'Auto nulo: autuado errado (CPF de terceiro)', 'NULIDADE'))->>'classificacao_art5' as lock_nulidade;
reset role;
set session_replication_role = replica;
update public.dfp_documentos set cancelado_em = '2026-10-15 10:00-03' where id = 'a20_lock';
set session_replication_role = origin;
do $$ begin
  perform app.prod_apurar('u20_f1');
  perform teste.v20((select pontos || '/' || situacao || '/' || motivo from teste.lanc20('u20_f1', '2026-11') x where x.chave_fonte = 'ART5:a20_proc') = '-30.00/CONTA/ART5_NULIDADE_PRESUMIDA'
    and (select data_fato || '/' || competencia_fato || '/' || ajuste from teste.lanc20('u20_f1', '2026-11') x where x.chave_fonte = 'ART5:a20_proc') = '2026-10-10/2026-11-01/false',
    'art. 5º: auto julgado improcedente (defesa procedente em 10/10) — desconta os 30 pontos no mês SEGUINTE à decisão (novembro)');
  perform teste.v20((select pontos || '/' || situacao from teste.lanc20('u20_f1', '2026-11') x where x.chave_fonte = 'ART5:a20_lock') = '-30.00/CONTA'
    and (select pontos from public.dfp_prod_lancamentos where chave_fonte = 'DOCUMENTO:a20_lock' and competencia = '2026-09-01') = 30
    and not exists (select 1 from public.dfp_prod_lancamentos where chave_fonte = 'DOCUMENTO:a20_lock' and competencia <> '2026-09-01'),
    'auto cancelado por NULIDADE depois de setembro congelado: setembro não muda; desconto do art. 5º em novembro');
  perform teste.v20(not exists (select 1 from public.dfp_prod_lancamentos where chave_fonte = 'ART5:a20_parc')
    and (to_regclass('public.dfp_auto_revisoes') is null or not exists (select 1 from public.dfp_prod_lancamentos where chave_fonte = 'ART5:a20_reex')),
    'decisão parcial que mantém o auto não desconta (parâmetro) e procedência com reexame pendente (2.14) ainda não é final');
  update public.dfp_prod_tabelas set parametros = parametros || '{"desconta_decisao_parcial": true}' where tenant_id = 'niteroi-rj';
  perform app.prod_apurar('u20_f1');
  perform teste.v20(exists (select 1 from teste.lanc20('u20_f1', '2026-11') x where x.chave_fonte = 'ART5:a20_parc' and x.pontos = -30),
    'parâmetro desconta_decisao_parcial=true: a decisão parcial também desconta');
  update public.dfp_prod_tabelas set parametros = parametros - 'desconta_decisao_parcial' where tenant_id = 'niteroi-rj';
  perform app.prod_apurar('u20_f1');
  perform teste.v20(not exists (select 1 from public.dfp_prod_lancamentos where chave_fonte = 'ART5:a20_parc'), 'de volta ao padrão: some do mês aberto');
end $$;
\if :v214
select teste.v20((select situacao || '/' || motivo from teste.lanc20('u20_f1', '2026-11') x where x.chave_fonte = 'ART5:a20_rev') = 'CONFERIR/ART5_SEM_CLASSIFICACAO',
  'anulação na revisão de ofício (art. 65) sem o motivo classificado: desconto A CONFERIR');
\endif
set role authenticated;
do $$ begin
  perform teste.ent20('u20_f3');
  perform teste.deve_falhar($q$select public.dfp_prod_classificar_auto('a20_alt', 'ALTERACAO_LEGAL_POSTERIOR', 'Lei posterior revogou a infração')$q$, 'chefia');
  perform teste.ent20('u_coord');
  perform teste.deve_falhar($q$select public.dfp_prod_classificar_auto('a20_alt', 'OUTRA', 'Lei posterior revogou a infração')$q$, 'classificação inválida');
  perform public.dfp_prod_classificar_auto('a20_alt', 'ALTERACAO_LEGAL_POSTERIOR', 'Lei municipal posterior revogou a infração (decisão de 11/10)');
  if to_regclass('public.dfp_auto_revisoes') is not null then
    perform teste.deve_falhar(format($q$select public.dfp_prod_item_decidir(%s, true)$q$, (select id from teste.lanc20('u20_f1', '2026-11') x where x.chave_fonte = 'ART5:a20_rev')), 'classifique');
    perform public.dfp_prod_classificar_auto('a20_rev', 'NULIDADE', 'Revisão de ofício por vício formal do auto');
  end if;
  perform teste.v20((select pontos || '/' || situacao || '/' || motivo from teste.lanc20('u20_f1', '2026-11') x where x.chave_fonte = 'ART5:a20_alt') = '0.00/INFORMATIVO/ART5_PU_ALTERACAO_LEGAL_POSTERIOR'
    and (to_regclass('public.dfp_auto_revisoes') is null
         or (select pontos || '/' || situacao from teste.lanc20('u20_f1', '2026-11') x where x.chave_fonte = 'ART5:a20_rev') = '-30.00/CONTA'),
    'parágrafo único: alteração legal posterior NÃO desconta (fica informativo); anulação classificada como nulidade desconta');
  perform teste.ent20('u20_f1');
  perform public.dfp_prod_mapa_enviar('2026-11');
end $$;
reset role;
select teste.v20(teste.cadeia20('u20_f1', '2026-11') = 'SECRETARIO' and teste.assinar20('u20_f1', '2026-11', 'u_dir') = 'ASSINADO', 'novembro validado, gerado e assinado');
-- com a 2.14: procedente + cancelado + revisão; sem a 2.14 (sem revisão nem reexame): procedente + cancelado + o "reexame" (procedente comum)
do $$ declare c jsonb := teste.calc20('u20_f1', '2026-11'); v_desc numeric := -90; begin
  perform teste.v20((c->'totais'->>'descontos_art5')::numeric = v_desc and (c->'totais'->>'pontos_apurados')::numeric = 480 + v_desc
    and (c->'banco'->>'saldo_anterior')::numeric = 150 and (c->'banco'->>'uso')::numeric = 150 and (c->'banco'->>'saldo_final')::numeric = 0
    and (c->'totais'->>'pontos_finais')::numeric = 480 + v_desc + 150 and jsonb_array_length(c->'descontos_art5') >= 3,
    'novembro: descontos do art. 5º no mês; abaixo da cota usa o banco LIMITADO ao saldo (150), saldo zera');
  perform teste.v20((select string_agg(tipo || ':' || pontos::int || ':' || saldo_apos::int, ',' order by id) from public.dfp_prod_banco where servidor_id = 'u20_f1')
      = 'CREDITO:150:150,DESPREZADO:345:150,DESPREZADO:65:150,USO:150:0',
    'livro-razão do banco de setembro a novembro: crédito até o teto, desprezado, uso limitado ao saldo');
end $$;

\if :v214
-- revisão de ofício (2.14) com o motivo classificado: a RPC nova (6 argumentos) exige a classificação para ANULAR; a de 5 continua
select set_config('request.jwt.claim.sub', :'uid_dir', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_auto_revisar('a20s_15', 'ANULAR', null, 'Anulação de ofício por vício de forma (teste 20)', null, null)$q$, 'classifique o motivo');
do $$ declare r jsonb; begin
  r := public.dfp_auto_revisar('a20s_15', 'ANULAR', null, 'Anulação de ofício por vício de forma (teste 20)', null, 'NULIDADE');
  perform teste.v20(r->>'classificacao_art5' = 'NULIDADE' and (select classificacao || '/' || origem from public.dfp_prod_auto_motivos where documento_id = 'a20s_15') = 'NULIDADE/REVISAO'
    and exists (select 1 from public.dfp_auto_revisoes where documento_id = 'a20s_15' and acao = 'ANULAR'),
    'revisão de ofício com o motivo classificado (RPC de 6 argumentos): a anulação da 2.14 acontece e a classificação fica gravada');
end $$;
reset role;
\endif

-- ------------------------------------------------------------------ 13. férias do validador: nível seguinte e substituto (item 22)
insert into public.dfp_ferias (tenant_id, servidor_id, inicio, fim, status) values ('niteroi-rj', 'u_coord', app.hoje('niteroi-rj') - 1, app.hoje('niteroi-rj') + 3, 'APROVADA');
set role authenticated;
do $$ declare m public.dfp_prod_mapas; r jsonb; begin
  perform teste.ent20('u20_f2');
  r := public.dfp_prod_mapa_enviar('2026-10');
  m := teste.mapa20('u20_f2', '2026-10');
  perform teste.v20(m.etapa_atual = 'CHEFIA_IMEDIATA' and r->'validadores'->0->>'servidor_id' = 'u_dir' and r->'validadores'->0->>'papel' = 'NIVEL_SEGUINTE',
    'chefia imediata de férias: a etapa passa ao nível seguinte (Diretor)');
  perform teste.ent20('u_coord');
  perform teste.deve_falhar(format($q$select public.dfp_prod_mapa_validar('%s')$q$, m.id), 'você não valida');
  perform teste.ent20('u_dir');
  perform public.dfp_prod_mapa_validar(m.id);
  perform teste.ent20('u_admin');
  perform teste.deve_falhar($q$select public.dfp_prod_designacao_salvar('{"servidor_id": "u20_f1", "item": "SUBSTITUICAO_DIRECAO", "inicio": "2026-12-01", "ato": "Portaria 30/2026"}')$q$, 'substituído');
  perform public.dfp_prod_designacao_salvar(jsonb_build_object('servidor_id', 'u20_f1', 'item', 'SUBSTITUICAO_DIRECAO', 'inicio', app.hoje('niteroi-rj') - 1,
    'fim', app.hoje('niteroi-rj') + 3, 'ato', 'Portaria fictícia 30/2026', 'substitui_servidor_id', 'u_dir'));
end $$;
reset role;
insert into public.dfp_ferias (tenant_id, servidor_id, inicio, fim, status) values ('niteroi-rj', 'u_dir', app.hoje('niteroi-rj') - 1, app.hoje('niteroi-rj') + 3, 'APROVADA');
set role authenticated;
do $$ declare m public.dfp_prod_mapas; r jsonb; begin
  m := teste.mapa20('u20_f2', '2026-10');
  perform teste.ent20('u20_f1');
  r := public.dfp_prod_mapa(m.id);
  perform teste.v20(m.estado = 'CHEFIA_IMEDIATA' and r->'validadores'->0->>'servidor_id' = 'u20_f1' and r->'validadores'->0->>'papel' = 'SUBSTITUTO'
    and exists (select 1 from public.dfp_prod_mapa_eventos e where e.mapa_id = m.id and e.acao = 'VALIDADO' and e.papel = 'NIVEL_SEGUINTE'),
    'Diretor de férias: o substituto designado (item 22) valida a etapa do Diretor (e vê o mapa)');
  perform public.dfp_prod_mapa_validar(m.id);
  perform teste.ent20('u_coord');
  perform public.dfp_prod_mapa_enviar('2026-10');
  r := public.dfp_prod_mapa((teste.mapa20('u_coord', '2026-10')).id);
  perform teste.v20(r->'mapa'->>'etapa_atual' = 'DIRETOR' and r->'validadores'->0->>'servidor_id' = 'u20_sec' and r->'validadores'->0->>'papel' = 'NIVEL_SEGUINTE',
    'mapa do coordenador com o Diretor de férias: o substituto é subordinado do coordenador (não valida o do superior) → vai ao Secretário');
  perform teste.ent20('u20_f1');
  perform teste.deve_falhar(format($q$select public.dfp_prod_mapa_validar('%s')$q$, (teste.mapa20('u_coord', '2026-10')).id), 'você não valida');
  perform teste.ent20('u20_sec');
  perform public.dfp_prod_mapa_validar(m.id);
  perform teste.v20((teste.mapa20('u20_f2', '2026-10')).cadeia_completa_em is not null, 'Secretário conclui a cadeia do mapa de u20_f2');
  perform teste.ent20('u20_f1');
  r := public.dfp_prod_mapas_preparar('2026-10', array[m.id]);
  perform teste.v20(jsonb_array_length(r->'prontos') = 0 and r->'faltam'->0->>'motivo' = 'MES_ANTERIOR_NAO_ASSINADO',
    'substituto do Diretor gera mapas; mas outubro de u20_f2 só sai depois de setembro assinado (banco em ordem)');
end $$;
reset role;
delete from public.dfp_ferias where servidor_id in ('u_coord', 'u_dir') and inicio = app.hoje('niteroi-rj') - 1;

-- ------------------------------------------------------------------ 14. escala de mês fechado não muda
set role authenticated;
do $$ begin
  perform teste.ent20('u20_f2');
  perform public.dfp_prod_mapa_enviar('2026-09');
  perform teste.ent20('u_coord');
  perform public.dfp_prod_item_decidir((select id from teste.lanc20('u20_f2', '2026-09') x where x.motivo = 'ESCALA_PARCIAL'), true);
end $$;
reset role;
select teste.v20(teste.cadeia20('u20_f2', '2026-09') = 'SECRETARIO' and teste.assinar20('u20_f2', '2026-09', 'u_dir') = 'ASSINADO'
  and (teste.calc20('u20_f2', '2026-09')->'totais'->>'pontos_apurados')::numeric = 725,
  'setembro de u20_f2 (escalas: 675 + parcial aceito 50) assinado');
set role authenticated;
do $$ declare t uuid; a uuid; begin
  select tu.id, al.id into t, a from public.dfp_escala_turnos tu join public.dfp_escala_alocacoes al on al.turno_id = tu.id and al.removida_em is null
   where al.servidor_id = 'u20_f2' and tu.dia_referencia = '2026-09-01';
  perform teste.ent20('u_coord');
  perform teste.deve_falhar(format($q$select public.dfp_escala_turno_salvar('{"escala_id": "%s", "turno_id": "%s", "tipo": "PLANTAO_EXTERNO", "inicio": "2026-09-01 08:00", "fim": "2026-09-01 15:00", "servidores": ["u20_f2"]}')$q$,
    (select valor from t20 where chave = 'esc_coord'), t), 'MES_FECHADO');
  perform teste.deve_falhar(format($q$select public.dfp_escala_realizado('[{"alocacao_id": "%s", "realizado": "FALTOU"}]')$q$, a), 'já foi assinado');
  perform teste.deve_falhar(format($q$select public.dfp_escala_turno_cancelar('%s', 'Cancelar turno antigo')$q$, t), 'realizado');
  perform teste.v20(true, 'mês com mapa assinado: a escala daquele mês não muda (horário, realizado, cancelamento)');
end $$;
reset role;

-- ------------------------------------------------------------------ 15. designações: integral (art. 7º), mês parcial, item 26, item 24
set role authenticated;
do $$ declare c jsonb; begin
  perform teste.ent20('u_coord');
  perform teste.deve_falhar($q$select public.dfp_prod_designacao_salvar('{"servidor_id": "u_fc", "item": "ASSESSORIA_CADASTRAL", "inicio": "2026-09-16", "fim": "2026-09-30", "ato": "Portaria 1"}')$q$, 'administrador ou pelo Diretor');
  perform teste.ent20('u_admin');
  perform teste.deve_falhar($q$select public.dfp_prod_designacao_salvar('{"servidor_id": "u_fc", "item": "TAREFA_OUTRO_ORGAO", "inicio": "2026-09-18", "fim": "2026-09-22", "ato": "Portaria 2", "orgao": "SMF"}')$q$, 'outro órgão');
  perform teste.deve_falhar($q$select public.dfp_prod_designacao_salvar('{"servidor_id": "u_fc", "item": "ASSESSORIA_CHEFIA_SMF", "inicio": "2026-09-01", "fim": "2026-09-30", "ato": "Portaria 3", "orgao": "Secretaria de Saúde"}')$q$, 'só dentro da SMF');
  perform teste.deve_falhar($q$select public.dfp_prod_designacao_salvar('{"servidor_id": "u_fc", "item": "FICHA_CAMPO", "inicio": "2026-09-01", "ato": "Portaria 4"}')$q$, 'item de designação inválido');
  perform public.dfp_prod_designacao_salvar('{"servidor_id": "u_fc", "item": "ASSESSORIA_CADASTRAL", "inicio": "2026-09-16", "fim": "2026-09-30", "ato": "Portaria fictícia 11/2026"}');
  perform public.dfp_prod_designacao_salvar('{"servidor_id": "u_fc", "item": "TAREFA_OUTRO_ORGAO", "inicio": "2026-09-18", "fim": "2026-09-22", "ato": "Portaria fictícia 12/2026", "orgao": "Secretaria Municipal de Urbanismo"}');
  perform public.dfp_prod_designacao_salvar('{"servidor_id": "u_fc", "item": "CARGO_COMISSAO_ART7", "inicio": "2026-10-01", "fim": "2026-10-31", "ato": "Nomeação fictícia DAS-2"}');
  perform teste.deve_falhar($q$select public.dfp_prod_designacao_salvar('{"servidor_id": "u_fc", "item": "ASSESSORIA_CADASTRAL", "inicio": "2026-09-20", "fim": "2026-09-25", "ato": "Portaria 5"}')$q$, 'já há designação');
  perform teste.v20((select pontos || '/' || quantidade from teste.lanc20('u_fc', '2026-09') x where x.item_chave = 'ASSESSORIA_CADASTRAL') = '300.00/0.50',
    'designação em mês parcial (16 a 30/09): proporcional aos dias (padrão) = 300');
  perform teste.v20((select pontos || '/' || quantidade from teste.lanc20('u_fc', '2026-09') x where x.item_chave = 'TAREFA_OUTRO_ORGAO') = '90.00/3.00',
    'tarefa eventual em outro órgão (art. 9º → item 26): 30 por dia ÚTIL (18 a 22/09 = 3 dias úteis)');
  c := teste.calc20('u_fc', '2026-10');
  perform teste.v20((c->'totais'->>'integral')::boolean and (c->'totais'->>'pontos_finais')::numeric = 600 and (c->'banco'->>'credito')::numeric = 0
    and (c->'totais'->>'excedente_integral_sem_credito')::numeric >= 90 and (c->'totais'->>'pontos_apurados')::numeric >= 690
    and exists (select 1 from teste.lanc20('u_fc', '2026-10') x where x.item_chave = 'CARGO_COMISSAO_ART7' and x.pontos = 600),
    'cargo em comissão (art. 7º): o mapa mostra a cota integral; os pontos de campo ficam registrados, sem excedente no banco');
end $$;
reset role;
do $$ begin
  update public.dfp_prod_tabelas set parametros = parametros || '{"designacao_mes_parcial": "INTEGRAL", "tarefa_outro_orgao_dias": "CORRIDOS"}' where tenant_id = 'niteroi-rj';
  perform app.prod_apurar('u_fc');
  perform teste.v20((select pontos from teste.lanc20('u_fc', '2026-09') x where x.item_chave = 'ASSESSORIA_CADASTRAL') = 600
    and (select pontos from teste.lanc20('u_fc', '2026-09') x where x.item_chave = 'TAREFA_OUTRO_ORGAO') = 150,
    'parâmetros [decidir]: mês parcial INTEGRAL (600) e dias CORRIDOS (5 × 30) mudam a apuração dos meses abertos sem nova versão');
  update public.dfp_prod_tabelas set parametros = parametros - 'designacao_mes_parcial' - 'tarefa_outro_orgao_dias' where tenant_id = 'niteroi-rj';
  perform app.prod_apurar('u_fc');
end $$;

-- ------------------------------------------------------------------ 16. RPC antiga: validação da atividade externa só pela cadeia
set role authenticated;
do $$ declare a uuid; begin
  perform teste.ent20('u20_f3');
  perform public.dfp_registrar_atividade_externa(app.hoje('niteroi-rj'), 'Apoio à operação conjunta (teste 20)');
  select id into a from public.dfp_atividades_externas where servidor_id = 'u20_f3' and status = 'PENDENTE';
  perform teste.ent20('u_coord');
  perform teste.deve_falhar(format($q$select public.dfp_validar_atividade_externa('%s', true)$q$, a), 'só a chefia imediata');
  perform teste.ent20('u_dir');
  perform teste.v20((public.dfp_validar_atividade_externa(a, true))->>'status' = 'VALIDADA',
    'RPC antiga corrigida: coordenador de outra equipe não valida a atividade; a cadeia do servidor (aqui o Diretor) valida');
end $$;
reset role;

-- ------------------------------------------------------------------ 17. painel, pendências, DP, rotina
set role authenticated;
do $$ declare r jsonb; begin
  perform teste.ent20('u20_f3');
  perform teste.deve_falhar($q$select public.dfp_prod_painel('2026-09')$q$, 'painel');
  perform teste.deve_falhar($q$select public.dfp_prod_exportar_dp('2026-09')$q$, 'exportação');
  perform teste.ent20('u_dir');
  r := public.dfp_prod_painel('2026-09');
  perform teste.v20(exists (select 1 from jsonb_array_elements(r->'mapas') x where x->>'servidor_id' = 'u20_f1' and x->>'estado' = 'ASSINADO' and (x->>'pontos_finais')::numeric = 600
      and (x->>'saldo_banco')::numeric = 150)
    and exists (select 1 from jsonb_array_elements(r->'mapas') x where x->>'servidor_id' = 'u20_f3' and x->>'estado' in ('SEM_MAPA', 'RASCUNHO') and (x->>'atrasado')::boolean)
    and (r->'resumo'->>'ASSINADO')::int >= 2,
    'painel do Diretor: etapa de cada mapa, atrasados, pontos, banco (resumo por estado)');
  perform teste.ent20('u_coord');
  r := public.dfp_prod_painel('2026-09');
  perform teste.v20(not exists (select 1 from jsonb_array_elements(r->'mapas') x where x->>'servidor_id' = 'u20_f3')
    and exists (select 1 from jsonb_array_elements(r->'mapas') x where x->>'servidor_id' = 'u20_f1'),
    'painel do coordenador: só a própria equipe');
  perform teste.ent20('u_dir');
  r := public.dfp_prod_exportar_dp('2026-09');
  perform teste.v20(exists (select 1 from jsonb_array_elements(r->'linhas') x where x->>'matricula' = '2.000.000-1' and (x->>'pontos')::numeric = 600 and (x->>'banco_saldo')::numeric = 150
      and x->>'situacao' = 'ASSINADO') and jsonb_array_length(r->'pendentes') >= 1,
    'planilha para o DP: matrícula, pontos, banco e situação (e quem ainda falta)');
  perform teste.ent20('u_coord');
  perform teste.deve_falhar($q$select public.dfp_prod_remeter_dp('2026-09', 'Ofício 1/2026')$q$, 'remessa');
  perform teste.ent20('u_dir');
  r := public.dfp_prod_remeter_dp('2026-09', 'Ofício fictício 77/2026 (SEI NIT-050133/000777/2026)');
  perform teste.v20((r->>'remetidos')::int >= 2 and (teste.mapa20('u20_f1', '2026-09')).estado = 'ENVIADO_DP' and (teste.mapa20('u20_f1', '2026-09')).enviado_dp_referencia like 'Ofício%',
    'remessa ao DP (art. 2º, §2º): mapas assinados passam a ENVIADO_DP (o congelamento permite só isso)');
  perform teste.ent20('u20_f1');
  perform teste.v20(jsonb_array_length(public.dfp_prod_pendencias()->'validar') >= 0 and (public.dfp_prod_banco()->>'saldo')::numeric = 0,
    'extrato do banco do próprio fiscal');
end $$;
reset role;
set role service_role;
do $$ declare r jsonb; begin
  r := public.dfp_srv_prod_rotina('2026-10-03');
  perform teste.v20((r->'niteroi-rj'->>'rascunhos')::int >= 1 and (r->'niteroi-rj'->>'lembretes_envio')::int >= 1
    and exists (select 1 from public.dfp_notificacoes n where n.tipo = 'MAPA_PRAZO' and n.servidor_id = 'u20_f3'),
    'rotina diária: rascunho do mês anterior para cada fiscal e lembrete do envio no dia 3');
  r := public.dfp_srv_prod_rotina('2026-09-24');
  perform teste.v20(exists (select 1 from public.dfp_notificacoes n where n.tipo = 'ESCALA_LEMBRETE' and n.servidor_id = 'u20_f2'), 'rotina: lembrete do turno na véspera');
  r := public.dfp_srv_prod_rotina('2026-10-09');
  perform teste.v20(exists (select 1 from public.dfp_notificacoes n where n.tipo = 'MAPA_REMESSA_PRAZO' and n.servidor_id = 'u_dir'), 'rotina: remessa ao DP vencendo avisa o Diretor');
end $$;
reset role;

-- ------------------------------------------------------------------ 18. isolamento entre municípios, RLS e privilégios
select set_config('request.jwt.claim.sub', :'uid_m_adm', false);
set role authenticated;
select teste.deve_falhar(format($q$select public.dfp_prod_mapa('%s')$q$, (teste.mapa20('u20_f1', '2026-09')).id), 'não incluído no plano');
reset role;
select teste.mod20('manaus-am', 'escalas_ferias', true);
select set_config('request.jwt.claim.sub', :'uid_m_adm', false);
set role authenticated;
do $$ begin
  perform teste.deve_falhar(format($q$select public.dfp_prod_mapa('%s')$q$, (teste.mapa20('u20_f1', '2026-09')).id), 'não encontrado');
  perform teste.deve_falhar($q$select public.dfp_prod_apurar('u20_f1')$q$, 'fora do seu alcance');
  perform teste.deve_falhar(format($q$select public.dfp_prod_designar_validador('%s', 'm_admin', 'Tentativa de outro município')$q$, (teste.mapa20('u_coord', '2026-10')).id), 'não encontrado');
  perform teste.deve_falhar(format($q$select public.dfp_escala_turno_salvar('{"escala_id": "%s", "tipo": "PLANTAO_EXTERNO", "inicio": "2026-09-29 08:00", "fim": "2026-09-29 12:00", "servidores": ["m_fis"]}')$q$,
    (select valor from t20 where chave = 'esc_coord')), 'escala não encontrada');
  perform teste.v20((select count(*) from public.dfp_prod_mapas) = 0 and (select count(*) from public.dfp_prod_lancamentos) = 0 and (select count(*) from public.dfp_escalas) = 0
    and jsonb_array_length(public.dfp_escala_listar('2026-09')->'escalas') = 0 and (select count(*) from public.dfp_prod_tabelas) = 0,
    'isolamento: o admin de Manaus não vê nem mexe em mapas, lançamentos, escalas ou tabela de Niterói');
end $$;
reset role;
set role authenticated;
do $$ begin
  perform teste.ent20('u20_f3');
  perform teste.v20((select count(*) from public.dfp_prod_lancamentos where servidor_id = 'u20_f1') = 0 and (select count(*) from public.dfp_prod_mapas where servidor_id = 'u20_f1') = 0,
    'RLS: fiscal não lê lançamentos nem mapas de colega');
  perform teste.deve_falhar(format($q$select public.dfp_prod_mapa('%s')$q$, (teste.mapa20('u20_f1', '2026-09')).id), 'não encontrado');
  perform teste.ent20('u_coord');
  perform teste.v20((select count(*) from public.dfp_prod_lancamentos where servidor_id = 'u20_f1') > 0 and (select count(*) from public.dfp_prod_lancamentos where servidor_id = 'u20_f3') = 0,
    'RLS: a chefia imediata lê os lançamentos da equipe (não os de outra coordenação)');
  perform teste.deve_falhar($q$insert into public.dfp_prod_calendario (tenant_id, data, tipo, descricao) values ('niteroi-rj', '2026-12-24', 'PONTO_FACULTATIVO', 'Véspera')$q$, 'permission denied');
  perform teste.deve_falhar($q$update public.dfp_prod_lancamentos set pontos = 0$q$, 'permission denied');
  perform teste.deve_falhar($q$select app.prod_apurar('u20_f1')$q$, 'permission denied');
  perform teste.deve_falhar($q$select public.dfp_srv_prod_mapa_assinatura(null, null, 'FISCAL', null, null, null, null, null, null, null)$q$, 'permission denied');
  perform teste.deve_falhar($q$select public.dfp_srv_prod_rotina()$q$, 'permission denied');
  perform teste.ent20('u_sandbox_mplaranja');
  perform teste.deve_falhar($q$select public.dfp_prod_meu_mapa()$q$, 'sandbox');
end $$;
reset role;
set role anon;
select teste.deve_falhar($q$select * from public.dfp_prod_mapas$q$, 'permission denied');
select teste.deve_falhar($q$select * from public.dfp_escalas$q$, 'permission denied');
select teste.deve_falhar($q$select public.dfp_prod_meu_mapa()$q$, 'permission denied');
reset role;
do $$
declare v text; n integer;
begin
  select count(*) into n from pg_class c join pg_namespace s on s.oid = c.relnamespace
   where s.nspname = 'public' and (c.relname like 'dfp\_prod\_%' or c.relname like 'dfp\_escala%' or c.relname = 'dfp_disponibilidade_dias') and c.relkind = 'r'
     and c.relrowsecurity and exists (select 1 from pg_trigger t where t.tgrelid = c.oid and t.tgname = 'zz_trava_sandbox')
     and not has_table_privilege('authenticated', c.oid, 'insert') and not has_table_privilege('authenticated', c.oid, 'update')
     and not has_table_privilege('anon', c.oid, 'select');
  perform teste.v20(n = 19, 'as 19 tabelas novas com RLS, trava do sandbox, sem escrita para o app e nada para o anônimo (' || n || ')');
  select string_agg(p.oid::regprocedure::text, ', ') into v from pg_proc p join pg_namespace s on s.oid = p.pronamespace
   where ((s.nspname = 'app' and (p.proname like 'prod\_%' or p.proname like 'escala\_%')) or (s.nspname = 'public' and (p.proname like 'dfp\_prod\_%'
           or p.proname like 'dfp\_escala\_%' or p.proname like 'dfp\_srv\_prod\_%' or p.proname like 'dfp\_admin\_prod\_%')))
     and (not coalesce(p.proconfig @> array['search_path=""'], false) or has_function_privilege('anon', p.oid, 'execute')
          or exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a where a.grantee = 0 and a.privilege_type = 'EXECUTE'));
  perform teste.v20(v is null, 'funções novas com search_path vazio e nada para PUBLIC/anônimo' || coalesce(' — ' || v, ''));
  select string_agg(p.oid::regprocedure::text, ', ') into v from pg_proc p join pg_namespace s on s.oid = p.pronamespace
   where s.nspname = 'app' and (p.proname like 'prod\_%' or p.proname like 'escala\_%') and has_function_privilege('authenticated', p.oid, 'execute')
     and p.proname not in ('prod_pode_ver', 'escala_pode_ver');
  perform teste.v20(v is null, 'funções internas fora do alcance do app (exceto as duas usadas pelas políticas de leitura)' || coalesce(' — ' || v, ''));
  select string_agg(p.oid::regprocedure::text, ', ') into v from pg_proc p join pg_namespace s on s.oid = p.pronamespace
   where s.nspname in ('app', 'public') and (p.proname like 'prod\_%' or p.proname like 'escala\_%' or p.proname like 'dfp\_prod\_%' or p.proname like 'dfp\_escala\_%'
         or p.proname like 'dfp\_srv\_prod\_%' or p.proname like 'dfp\_admin\_prod\_%')
     and not p.prosecdef and p.proname not in ('prod_parametros_padrao', 'prod_ts', 'prod_competencia', 'prod_mes_mais', 'prod_validar_parametros');
  perform teste.v20(v is null, 'SECURITY DEFINER em todas as funções que leem tabelas' || coalesce(' — ' || v, ''));
  perform teste.v20(has_function_privilege('authenticated', 'public.dfp_prod_meu_mapa(text)', 'execute')
    and has_function_privilege('authenticated', 'public.dfp_cancelar_documento(text, text, text)', 'execute')
    and not has_function_privilege('authenticated', 'public.dfp_srv_prod_mapa_assinatura(uuid, uuid, text, text, text, text, text, jsonb, text, timestamptz, text)', 'execute')
    and has_function_privilege('service_role', 'public.dfp_srv_prod_mapa_assinatura(uuid, uuid, text, text, text, text, text, jsonb, text, timestamptz, text)', 'execute')
    and has_function_privilege('authenticated', 'public.dfp_produtividade(text)', 'execute')
    and not has_sequence_privilege('authenticated', pg_get_serial_sequence('public.dfp_prod_lancamentos', 'id'), 'usage'),
    'privilégios: RPCs do app para usuários logados, serviço só para service_role, sequências fora do app');
end $$;

-- ------------------------------------------------------------------ 19. migração reaplicada 2x com dados
create temp table t20_antes as
select (select count(*) from public.dfp_prod_lancamentos) l, (select count(*) from public.dfp_prod_mapas) m, (select count(*) from public.dfp_escala_turnos) t,
       (select count(*) from public.dfp_prod_banco) b, (select count(*) from public.dfp_prod_itens) i, (select count(*) from public.dfp_prod_mapa_eventos) e,
       (select hash_congelado from public.dfp_prod_mapas where servidor_id = 'u20_f1' and competencia = '2026-09-01') h,
       (select parametros from public.dfp_prod_tabelas where tenant_id = 'niteroi-rj') p,
       (select pg_get_constraintdef(oid) from pg_constraint where conname = 'dfp_notificacoes_tipo_check') k;
select set_config('request.jwt.claim.sub', '', false);
set client_min_messages = warning;
\ir ../migrations/20261214000100_produtividade_escalas.sql
\ir ../migrations/20261214000100_produtividade_escalas.sql
reset client_min_messages;
do $$ begin
  perform teste.v20((select (l, m, t, b, i, e, h, p, k) = ((select count(*) from public.dfp_prod_lancamentos), (select count(*) from public.dfp_prod_mapas),
          (select count(*) from public.dfp_escala_turnos), (select count(*) from public.dfp_prod_banco), (select count(*) from public.dfp_prod_itens),
          (select count(*) from public.dfp_prod_mapa_eventos), (select hash_congelado from public.dfp_prod_mapas where servidor_id = 'u20_f1' and competencia = '2026-09-01'),
          (select parametros from public.dfp_prod_tabelas where tenant_id = 'niteroi-rj'), (select pg_get_constraintdef(oid) from pg_constraint where conname = 'dfp_notificacoes_tipo_check'))
     from t20_antes),
    'migração 2.15 reaplicada 2x com dados: nada duplica nem se perde (lançamentos, mapas, escalas, banco, tabela, trilha, congelamento, notificações)');
  perform teste.v20((app.prod_apurar('u20_f1')->>'alterados')::int = 0, 'apuração depois da reaplicação: nada muda');
end $$;

rollback;
do $$ begin
  if exists (select 1 from public.dfp_servidores where id like 'u20\_%') or exists (select 1 from public.dfp_prod_mapas)
     or exists (select 1 from public.dfp_escalas) or exists (select 1 from public.dfp_documentos where id like 'a20%' or id like 't20%')
     or (select parametros->>'competencia_inicial' from public.dfp_prod_tabelas where tenant_id = 'niteroi-rj') = '2026-09-01' then
    raise exception 'FALHOU: teste 20 deixou dados';
  end if;
  raise notice 'ok: teste 20 desfeito por inteiro (banco devolvido como estava)';
end $$;
