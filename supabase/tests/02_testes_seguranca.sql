-- =====================================================================
-- Testes automatizados de segurança do esquema-base (rodar no banco de TESTE — veja rodar_testes.sh)
-- Cenário: banco v1 de Niterói migrado (legado/migrar_v1.sql) + municipios/niteroi-rj.sql
-- Cada bloco levanta exceção se o comportamento esperado não ocorrer.
-- =====================================================================
\set ON_ERROR_STOP 1
\set uid_admin '11111111-1111-1111-1111-111111111111'
\set uid_coord '22222222-2222-2222-2222-222222222222'
\set uid_fa    '33333333-3333-3333-3333-333333333333'
\set uid_fb    '44444444-4444-4444-4444-444444444444'
\set uid_x     '55555555-5555-5555-5555-555555555555'

reset role;
create schema if not exists teste;
create or replace function teste.deve_falhar(p_sql text, p_contem text default null) returns void language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    if p_contem is not null and position(lower(p_contem) in lower(sqlerrm)) = 0 then
      raise exception 'FALHOU: erro inesperado em [%]: %', p_sql, sqlerrm;
    end if;
    raise notice 'ok (bloqueado): %', left(sqlerrm, 90);
    return;
  end;
  raise exception 'FALHOU: deveria ter sido bloqueado: %', p_sql;
end $$;
grant usage on schema teste to anon, authenticated;
grant execute on function teste.deve_falhar(text, text) to anon, authenticated;

-- ---------------------------------------------------------------- 1. Vínculo Auth
insert into auth.users (id, email) values
  (:'uid_admin', 'admin.teste@fazenda.niteroi.rj.gov.br'),
  (:'uid_coord', 'COORD.teste@fazenda.niteroi.rj.gov.br'),
  (:'uid_fa', 'fiscal.a@fazenda.niteroi.rj.gov.br'),
  (:'uid_fb', 'fiscal.b@fazenda.niteroi.rj.gov.br');
select teste.deve_falhar($q$insert into auth.users (id, email) values ('55555555-5555-5555-5555-555555555555', 'intruso@gmail.com')$q$, 'não autorizado');
do $$ begin
  if (select count(*) from public.dfp_servidores where auth_user_id is not null) <> 4 then raise exception 'FALHOU: vínculo Auth'; end if;
  raise notice 'ok: 4 servidores vinculados ao Auth; e-mail externo recusado';
end $$;

-- ---------------------------------------------------------------- 2. Anônimo não lê nada
set role anon;
select teste.deve_falhar('select * from public.dfp_servidores', 'permission denied');
select teste.deve_falhar('select * from public.dfp_demandas', 'permission denied');
select teste.deve_falhar('select * from public.dfp_documentos', 'permission denied');
select teste.deve_falhar('select * from public.dfp_usuarios', 'permission denied');
select teste.deve_falhar('select * from public.dfp_auditoria', 'permission denied');
select teste.deve_falhar($q$select public.dfp_reservar_talao('INTIMAÇÃO', 5)$q$, 'permission denied');
select teste.deve_falhar($q$select public.dfp_salvar_demanda('{"id":"x"}'::jsonb)$q$, 'permission denied');
-- v2.1: nem o validador é chamado direto pelo anônimo (só pela Edge Function, que conhece o IP real)
select teste.deve_falhar($q$select public.dfp_validar_documento('AI-2026-0007', 'ABCDEFGH23', '1.2.3.4', null)$q$, 'permission denied');
reset role;
set role service_role;
do $$ begin
  if public.dfp_validar_documento('AI-2026-0007', '')->>'status' <> 'codigo_obrigatorio' then raise exception 'FALHOU: validador sem código'; end if;
  raise notice 'ok: anon não acessa nada (nem o validador direto); sem código o validador não valida';
end $$;
reset role;

-- ---------------------------------------------------------------- 3. Fiscal A
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$
declare r jsonb;
begin
  -- legado: vê a própria demanda
  if (select count(*) from public.dfp_demandas) <> 1 then raise exception 'FALHOU: fiscal A deveria ver 1 demanda (a dele)'; end if;
  -- cria ofício próprio
  r := public.dfp_salvar_demanda('{"id":"d_of1","fiscalId":"u_fa","status":"Em atendimento","razaoSocial":"Bar do Teste","cnpj":"12.ABC.345/01DE-35","validacaoStatus":"Validada"}'::jsonb, null);
  if r->>'status' <> 'ok' or (r->>'versao')::int <> 1 then raise exception 'FALHOU: criar ofício %', r; end if;
  if r->>'validacao_status' <> 'Pendente' then raise exception 'FALHOU: fiscal não pode autovalidar'; end if;
  -- conclui: recebe nº de ficha a partir do contador legado (seq 4 -> 005)
  r := public.dfp_salvar_demanda('{"id":"d_of1","fiscalId":"u_fa","status":"Concluída","razaoSocial":"Bar do Teste","cnpj":"12ABC34501DE35"}'::jsonb, 1);
  if r->>'numero_ficha' <> '10000003-005' then raise exception 'FALHOU: numeração de ficha: %', r->>'numero_ficha'; end if;
  -- conflito de versão
  r := public.dfp_salvar_demanda('{"id":"d_of1","status":"Concluída"}'::jsonb, 1);
  if r->>'status' <> 'conflito' then raise exception 'FALHOU: controle de versão'; end if;
  raise notice 'ok: fiscal cria ofício, não se autovalida, recebe nº de ficha 10000003-005 e conflito de versão é detectado';
end $$;
select teste.deve_falhar($q$select public.dfp_salvar_demanda('{"id":"d_x","fiscalId":"u_fb","status":"Cadastrada"}'::jsonb)$q$, 'demandas próprias');
select teste.deve_falhar($q$update public.dfp_demandas set fiscal_id = 'u_fb' where id = 'd_of1'$q$, 'redistribuição');
select teste.deve_falhar($q$update public.dfp_demandas set validacao_status = 'Validada' where id = 'd_of1'$q$, 'chefia');
do $$ begin
  delete from public.dfp_demandas where id = 'd_of1';   -- RLS: afeta 0 linhas para quem não é admin
  if not exists (select 1 from public.dfp_demandas where id = 'd_of1') then raise exception 'FALHOU: delete por fiscal'; end if;
  raise notice 'ok: fiscal não consegue excluir demanda (RLS)';
end $$;
reset role;

-- ---------------------------------------------------------------- 4. Fiscal B não vê dados de A (mas vê histórico mínimo)
select set_config('request.jwt.claim.sub', :'uid_fb', false);
set role authenticated;
do $$
declare h jsonb;
begin
  if (select count(*) from public.dfp_demandas) <> 0 then raise exception 'FALHOU: fiscal B vê demandas de A'; end if;
  h := public.dfp_historico_contribuinte('12.ABC.345/01DE-35', null, null);
  if jsonb_array_length(h) <> 1 or h->0 ? 'payload' then raise exception 'FALHOU: histórico mínimo %', h; end if;
  raise notice 'ok: isolamento entre fiscais + histórico mínimo para reincidência';
end $$;
select teste.deve_falhar($q$select public.dfp_salvar_demanda('{"id":"d_of1","fiscalId":"u_fb","status":"Cadastrada"}'::jsonb)$q$);
reset role;

-- ---------------------------------------------------------------- 5. Coordenador valida (autoria pelo servidor)
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb; v integer;
begin
  select versao into v from public.dfp_demandas where id = 'd_of1';
  r := public.dfp_salvar_demanda('{"id":"d_of1","status":"Concluída","validacaoStatus":"Validada","validacaoAutor":"FORJADO","coord":"Licenciamento"}'::jsonb, v);
  if r->>'validacao_status' <> 'Validada' or r->'demanda'->>'validacaoAutor' <> 'COORD TESTE' then raise exception 'FALHOU: validação %', r; end if;
  raise notice 'ok: coordenador valida e a autoria é gravada pelo servidor (não pelo aparelho)';
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_salvar_demanda('{"id":"d_of1","status":"Concluída","relatorio":"alterado"}'::jsonb)$q$, 'validada');
reset role;

-- ---------------------------------------------------------------- 6. Talão, emissão, imutabilidade e validador
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$
declare t jsonb; ai jsonb; r jsonb; v_num text; v_num_ai text;
begin
  t := public.dfp_reservar_talao('INTIMAÇÃO', 3, 'dev-teste');
  if jsonb_array_length(t->'numeros') <> 3 then raise exception 'FALHOU: reserva'; end if;
  v_num := t->'numeros'->0->>'numero';
  ai := public.dfp_reservar_talao('AUTO DE INFRAÇÃO', 1, 'dev-teste');
  v_num_ai := ai->'numeros'->0->>'numero';
  r := to_jsonb(('AI-' || extract(year from now())::text || '-' || (case when extract(year from now()) = 2026 then '0008' else '0001' end))::text);
  if v_num_ai <> (r #>> '{}') then
    raise exception 'FALHOU: contador AI deveria continuar do legado (%).', v_num_ai;
  end if;
  perform set_config('teste.num_int', v_num, false);
  perform set_config('teste.num_ai', v_num_ai, false);
  raise notice 'ok: talão reservado (% ...) e AI continua do legado (%)', v_num, v_num_ai;
end $$;
-- upload do PDF pelo próprio usuário (simula o Storage)
insert into storage.objects (bucket_id, name, owner_id)
values ('dfp-documentos', 'niteroi-rj/2026/' || current_setting('teste.num_int') || '_docA.pdf', '33333333-3333-3333-3333-333333333333');
select teste.deve_falhar($q$insert into storage.objects (bucket_id, name, owner_id) values ('dfp-documentos', 'outro-municipio/2026/x.pdf', '33333333-3333-3333-3333-333333333333')$q$, 'row-level security');
do $$ begin
  update storage.objects set name = 'niteroi-rj/2026/trocado.pdf' where bucket_id = 'dfp-documentos';
  delete from storage.objects where bucket_id = 'dfp-documentos';
  reset role;
  if exists (select 1 from storage.objects where name = 'niteroi-rj/2026/trocado.pdf')
     or not exists (select 1 from storage.objects where bucket_id = 'dfp-documentos') then
    raise exception 'FALHOU: arquivo do storage alterado/excluído';
  end if;
  raise notice 'ok: PDFs no storage são de gravação única (sem update/delete)';
end $$;
set role authenticated;
do $$
declare r jsonb; v_num text := current_setting('teste.num_int');
begin
  r := public.dfp_emitir_documento(jsonb_build_object(
    'id', 'docA_0000001', 'tipo', 'INTIMAÇÃO', 'numero_reservado', v_num, 'codigo_verificacao', 'ABCDEFGH23',
    'data_fato', to_char(app.hoje('niteroi-rj'), 'YYYY-MM-DD'), 'razao', 'Bar do Teste', 'endereco', 'Rua A, 1', 'cnpj', '12.ABC.345/01DE-35',
    'exigencia', 'Retirar as mesas do passeio público', 'baseLegal', 'Art. 121 da Lei 2.624/2008', 'prazo', '10',
    'fato', 'Mesas e cadeiras ocupando o passeio sem autorização', 'sancaoPrevista', 'Art. 150 da Lei 2.624/2008',
    'pdf_path', 'niteroi-rj/2026/' || v_num || '_docA.pdf', 'hash_pdf_sha256', repeat('a', 64)));
  if r->>'status' <> 'emitido' then raise exception 'FALHOU: emissão %', r; end if;
  -- idempotência
  r := public.dfp_emitir_documento(jsonb_build_object('id', 'docA_0000001', 'tipo', 'INTIMAÇÃO'));
  if r->>'status' <> 'ja_emitido' then raise exception 'FALHOU: idempotência %', r; end if;
  raise notice 'ok: intimação % emitida com número do talão e reenvio é idempotente', v_num;
end $$;
-- número reutilizado
select teste.deve_falhar(format($q$select public.dfp_emitir_documento('{"id":"docA_0000002","tipo":"INTIMAÇÃO","cnpj":"12.ABC.345/01DE-35","fato":"Mesas ocupando o passeio público sem licença","sancaoPrevista":"Art. 150 da Lei 1","exigencia":"Retirar as mesas do passeio","baseLegal":"Art. 121 da Lei 1","numero_reservado":"%s","codigo_verificacao":"ABCDEFGH23","data_fato":"%s","razao":"X","endereco":"Y","prazo":"5","pdf_path":"niteroi-rj/2026/%s_docA.pdf","hash_pdf_sha256":"%s"}'::jsonb)$q$,
  current_setting('teste.num_int'), to_char(app.hoje('niteroi-rj'), 'YYYY-MM-DD'), current_setting('teste.num_int'), repeat('a', 64)), 'já foi utilizado');
-- número que não é do talão do fiscal
select teste.deve_falhar(format($q$select public.dfp_emitir_documento('{"id":"docA_0000003","tipo":"INTIMAÇÃO","cnpj":"12.ABC.345/01DE-35","fato":"Mesas ocupando o passeio público sem licença","sancaoPrevista":"Art. 150 da Lei 1","exigencia":"Retirar as mesas do passeio","baseLegal":"Art. 121 da Lei 1","numero_reservado":"INT-2026-9999","codigo_verificacao":"ABCDEFGH23","data_fato":"%s","razao":"X","endereco":"Y","prazo":"5","pdf_path":"niteroi-rj/2026/INT-2026-9999.pdf","hash_pdf_sha256":"%s"}'::jsonb)$q$,
  to_char(app.hoje('niteroi-rj'), 'YYYY-MM-DD'), repeat('a', 64)), 'talão');
-- validações jurídicas no servidor
select teste.deve_falhar($q$select public.dfp_emitir_documento('{"id":"docA_0000004","tipo":"AUTO DE INFRAÇÃO","data_fato":"2099-01-01","razao":"X","endereco":"Y","cnpj":"11.111.111/1111-11"}'::jsonb)$q$, 'futuro');
select teste.deve_falhar($q$select public.dfp_emitir_documento('{"id":"docA_0000005","tipo":"AUTO DE INFRAÇÃO","data_fato":"2026-01-10","razao":"X","endereco":"Y","relato":"r","infringencia":"i","sancao":"s","multa":"m","ia_sugestao":{"x":1}}'::jsonb)$q$, 'confirmação do fiscal');
-- imutabilidade
select teste.deve_falhar($q$update public.dfp_documentos set razao_social = 'Outro' where id = 'docA_0000001'$q$, 'permission denied');
select teste.deve_falhar($q$delete from public.dfp_documentos where id = 'docA_0000001'$q$, 'permission denied');
reset role;
select teste.deve_falhar($q$update public.dfp_documentos set razao_social = 'Outro' where id = 'docA_0000001'$q$, 'imutável');
select teste.deve_falhar($q$delete from public.dfp_documentos where id = 'docA_0000001'$q$, 'não pode ser excluído');
select teste.deve_falhar($q$update public.dfp_documentos set status_doc = 'RASCUNHO' where id = 'docA_0000001'$q$, 'transição');

-- validador público (chamado pela Edge Function como service_role)
reset role;
set role service_role;
do $$
declare r jsonb; i integer;
begin
  r := public.dfp_validar_documento(current_setting('teste.num_int'), 'abcd-efgh-23', '10.0.0.1', 'niteroi-rj');
  if r->>'status' <> 'autentico' or r ? 'endereco' or r->>'documento_contribuinte' not like '12.***%' or r->>'municipio' <> 'niteroi-rj' then
    raise exception 'FALHOU: validador %', r; end if;
  r := public.dfp_validar_documento(current_setting('teste.num_int'), 'ABCDEFGH23', '10.0.0.1', 'outro-municipio');
  if r->>'status' <> 'nao_confere' then raise exception 'FALHOU: validador ignorou o município %', r; end if;
  r := public.dfp_validar_documento(current_setting('teste.num_int'), 'ZZZZZZZZZZ', '10.0.0.2');
  if r->>'status' <> 'nao_confere' then raise exception 'FALHOU: código errado aceito'; end if;
  for i in 1..10 loop perform public.dfp_validar_documento(current_setting('teste.num_int'), 'ZZZZZZZZ' || i, '10.0.0.3'); end loop;
  r := public.dfp_validar_documento(current_setting('teste.num_int'), 'ABCDEFGH23', '10.0.0.3');
  if r->>'status' <> 'bloqueado_temporariamente' then raise exception 'FALHOU: limite de tentativas %', r; end if;
  -- v2.1: quem errou de propósito não bloqueia o cidadão que tem o código certo (outro IP)
  r := public.dfp_validar_documento(current_setting('teste.num_int'), 'ABCDEFGH23', '10.0.0.4');
  if r->>'status' <> 'autentico' then raise exception 'FALHOU: bloqueio de um IP afetou outro (negação de serviço) %', r; end if;
  raise notice 'ok: validador exige código, filtra por município, bloqueia força bruta só de quem tenta e não trava o documento para os outros';
end $$;
reset role;
set role anon;
select teste.deve_falhar('select * from public.dfp_validacao_tentativas', 'permission denied');
reset role;

-- ---------------------------------------------------------------- 7. Retificação e cancelamento
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$
declare t jsonb; v_num text; r jsonb;
begin
  t := public.dfp_reservar_talao('INTIMAÇÃO', 1, 'dev-teste');
  v_num := t->'numeros'->0->>'numero';
  perform set_config('teste.num_ret', v_num, false);
end $$;
insert into storage.objects (bucket_id, name, owner_id)
values ('dfp-documentos', 'niteroi-rj/2026/' || current_setting('teste.num_ret') || '_docB.pdf', '33333333-3333-3333-3333-333333333333');
do $$
declare r jsonb; v_num text := current_setting('teste.num_ret');
begin
  r := public.dfp_emitir_documento(jsonb_build_object(
    'id', 'docB_0000001', 'tipo', 'INTIMAÇÃO', 'numero_reservado', v_num, 'codigo_verificacao', 'QWERTYUP23',
    'data_fato', to_char(app.hoje('niteroi-rj'), 'YYYY-MM-DD'), 'razao', 'Bar do Teste', 'endereco', 'Rua A, 1',
    'exigencia', 'Retirar mesas e cadeiras do passeio', 'baseLegal', 'Art. 121 da Lei 2.624/2008', 'prazo', '15', 'inscricao', '123.456-7', 'sujeito_natureza', 'PJ',
    'fato', 'Mesas e cadeiras ocupando o passeio sem autorização', 'sancaoPrevista', 'Art. 150 da Lei 2.624/2008',
    'retifica_documento_id', 'docA_0000001',
    'pdf_path', 'niteroi-rj/2026/' || v_num || '_docB.pdf', 'hash_pdf_sha256', repeat('b', 64)));
  if (select status_doc from public.dfp_documentos where id = 'docA_0000001') <> 'RETIFICADO' then raise exception 'FALHOU: retificação'; end if;
  raise notice 'ok: ato retificador % marca o original como RETIFICADO', v_num;
end $$;
select teste.deve_falhar($q$select public.dfp_cancelar_documento('docB_0000001', 'motivo qualquer longo')$q$, 'chefia');
reset role;

-- ---------------------------------------------------------------- 8. Administração
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_salvar_servidor('{"nome":"X","email":"x@fazenda.niteroi.rj.gov.br","role":"admin"}'::jsonb)$q$, 'administradores');
select teste.deve_falhar($q$select public.dfp_verificar_cadeia_auditoria()$q$, 'restrita');
reset role;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.dfp_admin_salvar_servidor('{"nome":"novo fiscal","matricula":"1.000.000-9","email":"novo.fiscal@fazenda.niteroi.rj.gov.br","coord":"Licenciamento","role":"fiscal"}'::jsonb);
  if r->>'status' <> 'ok' then raise exception 'FALHOU: admin cria servidor'; end if;
  raise notice 'ok: admin cria servidor';
end $$;
select teste.deve_falhar($q$select public.dfp_admin_salvar_servidor('{"nome":"Fora","email":"fora@gmail.com"}'::jsonb)$q$, 'institucional');
select teste.deve_falhar($q$select public.dfp_admin_salvar_servidor('{"id":"u_admin","email":"admin.teste@fazenda.niteroi.rj.gov.br","role":"fiscal"}'::jsonb)$q$, '1 administrador');
select teste.deve_falhar($q$select public.dfp_admin_definir_ativo('u_admin', false)$q$, 'próprio acesso');
do $$
declare r jsonb;
begin
  r := public.dfp_cancelar_documento('docB_0000001', 'Erro material na qualificação do contribuinte');
  r := public.dfp_verificar_cadeia_auditoria();
  if r->>'status' <> 'integra' then raise exception 'FALHOU: cadeia de auditoria %', r; end if;
  raise notice 'ok: cancelamento pela chefia; trilha de auditoria íntegra (% eventos)', r->>'verificados';
end $$;
select teste.deve_falhar($q$update public.dfp_auditoria set acao = 'X'$q$, 'permission denied');
reset role;
select teste.deve_falhar($q$update public.dfp_auditoria set acao = 'XYZ' where id = 1$q$, 'append-only');

-- ---------------------------------------------------------------- 9. Adulteração da trilha é detectada
alter table public.dfp_auditoria disable trigger dfp_auditoria_imutavel;
update public.dfp_auditoria set detalhes = '{"adulterado":true}' where id = (select min(id) + 1 from public.dfp_auditoria);
alter table public.dfp_auditoria enable trigger dfp_auditoria_imutavel;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$ begin
  if public.dfp_verificar_cadeia_auditoria()->>'status' <> 'violada' then raise exception 'FALHOU: adulteração não detectada'; end if;
  raise notice 'ok: adulteração direta no banco é detectada pela verificação da cadeia';
end $$;
reset role;

-- ---------------------------------------------------------------- 10. Validação de CNPJ/CPF
do $$ begin
  if not app.cnpj_valido('12.ABC.345/01DE-35') then raise exception 'FALHOU: CNPJ alfanumérico oficial'; end if;
  if not app.cnpj_valido('00.000.000/0001-91') then raise exception 'FALHOU: CNPJ numérico'; end if;
  if app.cnpj_valido('12.ABC.345/01DE-36') then raise exception 'FALHOU: DV errado aceito'; end if;
  if not app.cpf_valido('529.982.247-25') or app.cpf_valido('111.111.111-11') then raise exception 'FALHOU: CPF'; end if;
  raise notice 'ok: validação de CNPJ (numérico e alfanumérico) e CPF';
end $$;

do $$ begin raise notice '=========== TODOS OS TESTES DE SEGURANÇA PASSARAM ==========='; end $$;
