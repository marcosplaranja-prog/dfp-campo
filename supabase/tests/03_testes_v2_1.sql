-- =====================================================================
-- Testes da v2.1 — vários municípios no mesmo banco, numeração/fuso por município,
-- validador por município, leitura de arquivos, fila de webhooks, talão e valor vigente.
-- Roda DEPOIS de 02_testes_seguranca.sql (reaproveita os dados de Niterói criados lá).
-- =====================================================================
\set ON_ERROR_STOP 1
\set uid_admin '11111111-1111-1111-1111-111111111111'
\set uid_coord '22222222-2222-2222-2222-222222222222'
\set uid_fa    '33333333-3333-3333-3333-333333333333'
\set uid_fb    '44444444-4444-4444-4444-444444444444'
\set uid_m_adm '66666666-6666-6666-6666-666666666666'
\set uid_m_fis '77777777-7777-7777-7777-777777777777'

reset role;
select set_config('request.jwt.claim.sub', '', false);

-- ---------------------------------------------------------------- 1. Segundo município, com regras próprias
insert into public.dfp_tenants (id, nome_municipio, uf, sigla_orgao, dominio_email, fuso_horario, numeracao)
values ('manaus-am', 'Manaus', 'AM', 'SEMEF', 'manaus.am.gov.br', 'America/Manaus',
        '{"prefixos": {"AI": "AIF", "INT": "NOT"}, "digitos": 5, "talao_validade_dias": 30}');
insert into public.dfp_servidores (id, tenant_id, nome, matricula, coord, role, email) values
  ('m_admin', 'manaus-am', 'ADMIN MANAUS', '900', 'Geral', 'admin', 'admin@manaus.am.gov.br'),
  ('m_fis', 'manaus-am', 'FISCAL MANAUS', '901', 'Geral', 'fiscal', 'fiscal@manaus.am.gov.br');
insert into auth.users (id, email) values (:'uid_m_adm', 'admin@manaus.am.gov.br'), (:'uid_m_fis', 'fiscal@manaus.am.gov.br');
insert into public.dfp_tabela_valores (tenant_id, codigo, vigencia_inicio, vigencia_fim, valor, norma)
values ('manaus-am', 'M2', '2026-01-01', null, 999.99, 'Decreto municipal de teste');
do $$ begin
  if app.hoje('manaus-am') <> (now() at time zone 'America/Manaus')::date then raise exception 'FALHOU: fuso do município'; end if;
  if app.prefixo('manaus-am', 'AI') <> 'AIF' or app.prefixo('niteroi-rj', 'AI') <> 'AI' then raise exception 'FALHOU: prefixos'; end if;
  raise notice 'ok: cada município tem fuso e prefixos próprios (Manaus: AIF/NOT, 5 dígitos, America/Manaus)';
end $$;

-- ---------------------------------------------------------------- 2. Isolamento entre municípios
select set_config('request.jwt.claim.sub', :'uid_m_fis', false);
set role authenticated;
do $$ begin
  if exists (select 1 from public.dfp_servidores where tenant_id <> 'manaus-am') then raise exception 'FALHOU: vê servidores de outro município'; end if;
  if exists (select 1 from public.dfp_demandas) or exists (select 1 from public.dfp_documentos) then raise exception 'FALHOU: vê fichas/documentos de outro município'; end if;
  if (select count(*) from public.dfp_tenants) <> 1 then raise exception 'FALHOU: vê outros municípios'; end if;
  if exists (select 1 from public.dfp_tabela_valores where tenant_id <> 'manaus-am') then raise exception 'FALHOU: vê valores de outro município'; end if;
  if (select count(*) from storage.objects) <> 0 then raise exception 'FALHOU: vê arquivos de outro município'; end if;
  if (public.dfp_valor_vigente('M2', '2026-06-01')->>'valor')::numeric <> 999.99 then raise exception 'FALHOU: valor do próprio município'; end if;
  if jsonb_array_length(public.dfp_historico_contribuinte('12.ABC.345/01DE-35', null, null)) <> 0 then raise exception 'FALHOU: histórico de outro município'; end if;
  raise notice 'ok: fiscal de Manaus não vê servidores, fichas, documentos, valores, arquivos nem histórico de Niterói';
end $$;

-- ---------------------------------------------------------------- 3. Talão e emissão com a numeração do município
do $$
declare t jsonb; v_num text; r jsonb;
begin
  t := public.dfp_reservar_talao('INTIMAÇÃO', 2, 'dev-manaus');
  v_num := t->'numeros'->0->>'numero';
  if v_num !~ ('^NOT-' || extract(year from app.hoje('manaus-am'))::text || '-\d{5}$') then raise exception 'FALHOU: formato do número %', v_num; end if;
  perform set_config('teste.num_m', v_num, false);
  raise notice 'ok: talão de Manaus sai no padrão do município (%)', v_num;
end $$;
insert into storage.objects (bucket_id, name, owner_id)
values ('dfp-documentos', 'manaus-am/2026/' || current_setting('teste.num_m') || '_docM.pdf', '77777777-7777-7777-7777-777777777777');
do $$
declare r jsonb; v_num text := current_setting('teste.num_m');
begin
  r := public.dfp_emitir_documento(jsonb_build_object(
    'id', 'docM_0000001', 'tipo', 'INTIMAÇÃO', 'numero_reservado', v_num, 'codigo_verificacao', 'MNPQRSTU23',
    'data_fato', to_char(app.hoje('manaus-am'), 'YYYY-MM-DD'), 'razao', 'Comércio Teste', 'endereco', 'Av. Teste, 10',
    'exigencia', 'Apresentar alvará de funcionamento', 'baseLegal', 'Art. 1º da Lei Teste', 'prazo', '10', 'inscricao', '998877', 'sujeito_natureza', 'PJ',
    'fato', 'Estabelecimento funcionando sem alvará visível', 'sancaoPrevista', 'Art. 9º da Lei Teste',
    'pdf_path', 'manaus-am/2026/' || v_num || '_docM.pdf', 'hash_pdf_sha256', repeat('c', 64)));
  if r->>'status' <> 'emitido' then raise exception 'FALHOU: emissão em Manaus %', r; end if;
  raise notice 'ok: emissão em Manaus com número %', v_num;
end $$;
-- número com prefixo de outro município / fora do padrão
select teste.deve_falhar(format($q$select public.dfp_emitir_documento('{"id":"docM_0000002","tipo":"INTIMAÇÃO","numero_reservado":"INT-%s-0001","codigo_verificacao":"ABCDEFGH23","data_fato":"%s","razao":"X","endereco":"Y","inscricao":"1","sujeito_natureza":"PJ","fato":"Fato constatado com detalhes suficientes","exigencia":"Apresentar o alvará exigido","baseLegal":"Art. 1 da Lei","sancaoPrevista":"Art. 9 da Lei","prazo":"5","pdf_path":"manaus-am/x.pdf","hash_pdf_sha256":"%s"}'::jsonb)$q$,
  extract(year from app.hoje('manaus-am'))::int, to_char(app.hoje('manaus-am'), 'YYYY-MM-DD'), repeat('a', 64)), 'incompatível');
reset role;

-- ---------------------------------------------------------------- 4. Validador por município + fila de webhooks
insert into public.dfp_conectores (id, tenant_id, tipo, nome, endpoint_url, eventos, ativo)
values ('con_m', 'manaus-am', 'WEBHOOK_GENERICO', 'Teste', 'https://exemplo.invalid/hook', array['documento.*'], true);
insert into public.dfp_conectores_segredos (conector_id, hmac_secret) values ('con_m', repeat('s', 32));
select set_config('request.jwt.claim.sub', :'uid_m_adm', false);
set role authenticated;
do $$ begin
  perform public.dfp_cancelar_documento('docM_0000001', 'Teste de cancelamento motivado para a fila');
  raise notice 'ok: cancelamento gera evento para o conector ativo';
end $$;
select teste.deve_falhar($q$select * from public.dfp_fila_reservar_eventos(10)$q$, 'permission denied');
select teste.deve_falhar($q$select public.dfp_validar_documento('NOT-2026-00001', 'MNPQRSTU23')$q$, 'permission denied');
reset role;
set role service_role;
do $$
declare r jsonb; n integer;
begin
  r := public.dfp_validar_documento(current_setting('teste.num_m'), 'MNPQ-RSTU-23', '10.1.1.1', 'manaus-am');
  if r->>'status' <> 'autentico' or r->>'situacao' <> 'CANCELADO' then raise exception 'FALHOU: validador Manaus %', r; end if;
  r := public.dfp_validar_documento(current_setting('teste.num_m'), 'MNPQ-RSTU-23', '10.1.1.1', 'niteroi-rj');
  if r->>'status' <> 'nao_confere' then raise exception 'FALHOU: documento de Manaus validado como de Niterói'; end if;
  select count(*) into n from public.dfp_fila_reservar_eventos(10);
  if n <> 1 then raise exception 'FALHOU: fila deveria entregar 1 evento (cancelamento), entregou %', n; end if;
  select count(*) into n from public.dfp_fila_reservar_eventos(10);
  if n <> 0 then raise exception 'FALHOU: evento reservado entregue de novo'; end if;
  raise notice 'ok: validador separa municípios; fila reserva cada evento uma única vez';
end $$;
reset role;
update public.dfp_eventos_saida set reservado_em = now() - interval '10 minutes' where conector_id = 'con_m';
set role service_role;
do $$
declare n integer;
begin
  select count(*) into n from public.dfp_fila_reservar_eventos(10);
  if n <> 1 then raise exception 'FALHOU: eventos presos em ENVIANDO não voltaram para a fila (%)', n; end if;
  raise notice 'ok: eventos presos em ENVIANDO há mais de 5 min voltam para a fila';
end $$;
reset role;

-- ---------------------------------------------------------------- 5. Leitura de arquivos (storage)
insert into storage.objects (bucket_id, name, owner_id) values
  ('dfp-evidencias', 'niteroi-rj/d_of1/' || repeat('e', 64) || '.jpg', '33333333-3333-3333-3333-333333333333'),
  ('dfp_despachos', 'legado/despacho_v1.pdf', null);
select set_config('request.jwt.claim.sub', :'uid_fb', false);
set role authenticated;
do $$ begin
  if exists (select 1 from storage.objects where bucket_id in ('dfp-documentos', 'dfp-evidencias')) then
    raise exception 'FALHOU: fiscal B lê PDFs/fotos de fichas do fiscal A'; end if;
  if exists (select 1 from storage.objects where bucket_id = 'dfp_despachos') then raise exception 'FALHOU: fiscal lê bucket legado'; end if;
  raise notice 'ok: fiscal não lê PDFs nem fotos de fichas que não são dele';
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ begin
  if (select count(*) from storage.objects where bucket_id in ('dfp-documentos', 'dfp-evidencias')) < 3 then
    raise exception 'FALHOU: fiscal A não lê os próprios arquivos'; end if;
  raise notice 'ok: fiscal lê os próprios PDFs e fotos';
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ begin
  if not exists (select 1 from storage.objects where bucket_id = 'dfp_despachos') then raise exception 'FALHOU: chefia de Niterói sem acesso ao bucket legado'; end if;
  if exists (select 1 from storage.objects where name like 'manaus-am/%') then raise exception 'FALHOU: chefia lê arquivos de outro município'; end if;
  raise notice 'ok: chefia de Niterói lê o bucket legado da v1 e não lê arquivos de Manaus';
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_m_adm', false);
set role authenticated;
do $$ begin
  if exists (select 1 from storage.objects where bucket_id = 'dfp_despachos') then raise exception 'FALHOU: chefia de outro município lê o bucket legado de Niterói'; end if;
  raise notice 'ok: chefia de outro município NÃO lê o bucket legado (falha de precedência corrigida)';
end $$;

-- ---------------------------------------------------------------- 6. Configuração do município pelo admin
select teste.deve_falhar($q$select public.dfp_admin_salvar_tenant('{"fuso_horario":"Brasil/Inexistente"}'::jsonb)$q$, 'fuso');
select teste.deve_falhar($q$select public.dfp_admin_salvar_tenant('{"numeracao":{"prefixos":{"AI":"AX","INT":"NX"}}}'::jsonb)$q$, 'não podem mudar');
select teste.deve_falhar($q$select public.dfp_admin_salvar_tenant('{"numeracao":{"prefixos":{"AI":"X","INT":"X"}}}'::jsonb)$q$, 'prefixos');
do $$ begin
  perform public.dfp_admin_salvar_tenant('{"fuso_horario":"America/Porto_Velho","territorio":{"bairros":["Centro","Adrianópolis"]}}'::jsonb);
  if (public.dfp_meu_perfil()->'tenant'->>'fuso_horario') <> 'America/Porto_Velho'
     or (public.dfp_meu_perfil()->'tenant'->'territorio'->'bairros'->>1) <> 'Adrianópolis' then raise exception 'FALHOU: perfil sem configuração do município'; end if;
  raise notice 'ok: admin ajusta fuso e bairros; prefixos ficam travados depois do 1º documento';
end $$;
reset role;

-- ---------------------------------------------------------------- 7. Valor vigente e talão (Niterói)
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ begin
  if (public.dfp_valor_vigente('M2', '2026-06-01')->>'valor')::numeric <> 457.25 then raise exception 'FALHOU: valor 2026'; end if;
  if (public.dfp_valor_vigente('m2', '2027-03-01')->>'valor')::numeric <> 478.19 then raise exception 'FALHOU: valor 2027'; end if;
  if public.dfp_valor_vigente('M2', '2031-01-01')->>'status' <> 'sem_valor' then raise exception 'FALHOU: valor sem vigência'; end if;
  raise notice 'ok: valor da multa vem da vigência na data do fato (2026 → Res. 16/25; 2027 → Res. 20/26; sem tabela → aviso)';
end $$;
select teste.deve_falhar($q$select public.dfp_relatorio_talao()$q$, 'chefia');
select teste.deve_falhar($q$select public.dfp_inutilizar_faixas_vencidas()$q$, 'administradores');
reset role;
update public.dfp_numeracao_reservas set criada_em = now() - interval '60 days'
 where tenant_id = 'niteroi-rj' and serie = 'INT' and inutilizada_em is null;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_inutilizar_faixas_vencidas(3)$q$, '7 dias');
do $$
declare r jsonb; rel jsonb;
begin
  rel := public.dfp_relatorio_talao();
  if jsonb_array_length(rel) < 2 or (rel->0->>'usados') is null then raise exception 'FALHOU: relatório do talão %', rel; end if;
  if not exists (select 1 from jsonb_array_elements(rel) x where jsonb_array_length(x->'nao_usados') > 0) then
    raise exception 'FALHOU: relatório deveria listar números não usados'; end if;
  r := public.dfp_inutilizar_faixas_vencidas();
  if (r->>'faixas_inutilizadas')::int < 1 then raise exception 'FALHOU: inutilização de faixas vencidas %', r; end if;
  raise notice 'ok: relatório do talão lista números não usados; faixas vencidas são inutilizadas com motivo (% faixa(s))', r->>'faixas_inutilizadas';
end $$;
reset role;

-- ---------------------------------------------------------------- 8. Trilha de auditoria de Manaus íntegra (cadeia por município)
select set_config('request.jwt.claim.sub', :'uid_m_adm', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_verificar_cadeia_auditoria();
  if r->>'status' <> 'integra' then raise exception 'FALHOU: cadeia de Manaus %', r; end if;
  raise notice 'ok: trilha de auditoria de Manaus íntegra (% eventos) — a de cada município é independente', r->>'verificados';
end $$;
reset role;

do $$ begin raise notice '=========== TODOS OS TESTES DA v2.1 PASSARAM ==========='; end $$;
