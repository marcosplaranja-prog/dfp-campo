-- =====================================================================
-- Testes v2.3 — assinatura digital conferida pelo servidor, eventos de entrega de e-mail,
-- confirmação de recebimento e sugestões da aba Leis por município. Roda depois de 04.
-- =====================================================================
\set ON_ERROR_STOP 1
\set uid_admin '11111111-1111-1111-1111-111111111111'
\set uid_fa    '33333333-3333-3333-3333-333333333333'
\set uid_fb    '44444444-4444-4444-4444-444444444444'
\set uid_m_adm '66666666-6666-6666-6666-666666666666'

reset role;
select set_config('request.jwt.claim.sub', '', false);
grant usage on schema teste to service_role;
grant execute on function teste.deve_falhar(text, text) to service_role;
-- documento emitido do fiscal A (criado direto, como já teria sido emitido pelo RPC)
insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, fiscal_id, fiscal_nome, status_doc, codigo_verificacao,
                                   pdf_path, hash_pdf_sha256, razao_social)
values ('docS_0000001', 'niteroi-rj', 'INTIMAÇÃO', 2026, 90, 'INT-2026-0090', 'u_fa', 'FISCAL A', 'EMITIDO', 'SIGNTEST23',
        'niteroi-rj/2026/INT-2026-0090_docS.pdf', repeat('b', 64), 'Empresa Assinatura Ltda')
on conflict (id) do nothing;
insert into storage.objects (bucket_id, name, owner_id) values
  ('dfp-documentos', 'niteroi-rj/2026/INT-2026-0090_docS_assinado_govbr.pdf', :'uid_fa'),
  ('dfp-documentos', 'niteroi-rj/2026/INT-2026-0090_docS_ruim.pdf', :'uid_fa'),
  ('dfp-documentos', 'niteroi-rj/2026/INT-2026-0090_docS_do_b.pdf', :'uid_fb')
on conflict do nothing;

-- o app (usuário logado) não anexa mais sozinho nem chama a função do servidor
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_anexar_pdf_assinado('docS_0000001', 'niteroi-rj/2026/INT-2026-0090_docS_assinado_govbr.pdf', repeat('c', 64))$q$, 'permission denied');
select teste.deve_falhar($q$select public.dfp_srv_registrar_assinatura('33333333-3333-3333-3333-333333333333', 'docS_0000001', 'niteroi-rj/2026/INT-2026-0090_docS_assinado_govbr.pdf', repeat('c', 64), 'VALIDA', '{}', 'X', null)$q$, 'permission denied');
select teste.deve_falhar($q$select * from public.dfp_comunicacoes_tokens$q$, 'permission denied');

-- servidor (Edge Function) registra
reset role;
set role service_role;
select teste.deve_falhar($q$select public.dfp_srv_registrar_assinatura('44444444-4444-4444-4444-444444444444', 'docS_0000001', 'niteroi-rj/2026/INT-2026-0090_docS_do_b.pdf', repeat('c', 64), 'VALIDA', '{}', 'FISCAL B', null)$q$, 'sem permissão');
select teste.deve_falhar($q$select public.dfp_srv_registrar_assinatura('33333333-3333-3333-3333-333333333333', 'docS_0000001', 'niteroi-rj/2026/INT-2026-0090_docS_do_b.pdf', repeat('c', 64), 'VALIDA', '{}', 'FISCAL A', null)$q$, 'não encontrado no armazenamento');
do $$ declare r jsonb; d record; begin
  r := public.dfp_srv_registrar_assinatura('33333333-3333-3333-3333-333333333333', 'docS_0000001', 'niteroi-rj/2026/INT-2026-0090_docS_ruim.pdf',
         repeat('d', 64), 'INVALIDA', '{"motivos": ["adulterado"]}', 'FISCAL A', null);
  select * into d from public.dfp_documentos where id = 'docS_0000001';
  if (r->>'aceito')::boolean or d.pdf_assinado_path is not null or d.status_doc <> 'EMITIDO' then raise exception 'FALHOU: assinatura inválida foi aceita'; end if;
  r := public.dfp_srv_registrar_assinatura('33333333-3333-3333-3333-333333333333', 'docS_0000001', 'niteroi-rj/2026/INT-2026-0090_docS_assinado_govbr.pdf',
         repeat('e', 64), 'VALIDA', '{"assinaturas": []}', 'FISCAL A', '2026-11-29 12:00-03');
  select * into d from public.dfp_documentos where id = 'docS_0000001';
  if not (r->>'aceito')::boolean or d.status_doc <> 'ASSINADO' or d.assinatura_status <> 'VALIDA' or d.hash_pdf_assinado_sha256 <> repeat('e', 64)
     or d.assinatura_assinante <> 'FISCAL A' then raise exception 'FALHOU: assinatura válida não registrada (%)', r; end if;
  r := public.dfp_srv_registrar_assinatura('33333333-3333-3333-3333-333333333333', 'docS_0000001', 'niteroi-rj/2026/INT-2026-0090_docS_ruim.pdf',
         repeat('f', 64), 'VALIDA', '{}', 'FISCAL A', null);
  if (r->>'aceito')::boolean or (select hash_pdf_assinado_sha256 from public.dfp_documentos where id = 'docS_0000001') <> repeat('e', 64) then
    raise exception 'FALHOU: segunda versão assinada substituiu a primeira'; end if;
  if (select count(*) from public.dfp_verificacoes_assinatura where documento_id = 'docS_0000001') <> 3 then raise exception 'FALHOU: registro das verificações'; end if;
  if not exists (select 1 from public.dfp_auditoria where acao = 'ASSINATURA_RECUSADA') or not exists (select 1 from public.dfp_auditoria where acao = 'ASSINATURA_ACEITA') then
    raise exception 'FALHOU: auditoria das verificações'; end if;
  raise notice 'ok: só o servidor registra a versão assinada; inválida é recusada, válida entra uma única vez; tudo auditado';
end $$;
reset role;
select teste.deve_falhar($q$update public.dfp_verificacoes_assinatura set status = 'VALIDA'$q$, 'append-only');

-- e-mail: comunicação enviada, eventos do provedor e confirmação do contribuinte (gravados pelo servidor)
set role service_role;
do $$ declare c bigint; begin
  insert into public.dfp_comunicacoes (tenant_id, documento_id, numero_doc, canal, destinatario, status, protocolo_provedor, servidor_id, detalhes)
  values ('niteroi-rj', 'docS_0000001', 'INT-2026-0090', 'EMAIL', 'contato@empresa.test', 'ENVIADO', 'email-teste-1', 'u_fa', '{}') returning id into c;
  insert into public.dfp_comunicacoes_eventos (tenant_id, comunicacao_id, documento_id, tipo, origem, id_externo, ocorrido_em)
  values ('niteroi-rj', c, 'docS_0000001', 'ENTREGUE', 'PROVEDOR', 'msg_1', '2026-11-29 12:05-03'),
         ('niteroi-rj', c, 'docS_0000001', 'RECEBIMENTO_CONFIRMADO', 'CONTRIBUINTE', 'tok_1', '2026-11-29 14:00-03');
  begin
    insert into public.dfp_comunicacoes_eventos (tenant_id, comunicacao_id, documento_id, tipo, origem, id_externo)
    values ('niteroi-rj', c, 'docS_0000001', 'ENTREGUE', 'PROVEDOR', 'msg_1');
    raise exception 'FALHOU: evento repetido do provedor gravado duas vezes';
  exception when unique_violation then null; end;
  raise notice 'ok: eventos de entrega gravados uma vez só (o reenvio do provedor não duplica)';
end $$;
reset role;
select teste.deve_falhar($q$delete from public.dfp_comunicacoes_eventos$q$, 'append-only');
set role service_role;
do $$ declare r jsonb; begin
  r := public.dfp_validar_documento('INT-2026-0090', 'SIGNTEST23', '10.0.0.9', 'niteroi-rj');
  -- v2.11: o clique no link não é ciência — o validador mostra "link acessado" e a ciência só pelo registro com nível
  if r->>'assinatura_status' <> 'VALIDA' or r->>'assinatura_assinante' <> 'FISCAL A' or r->>'email_entregue_em' is null or r->>'link_acessado_em' is null
     or r ? 'ciencia_eletronica_em' or r->>'ciencia_em' is not null then
    raise exception 'FALHOU: validador sem assinatura/entrega/link: %', r; end if;
  raise notice 'ok: validador público mostra a assinatura conferida, a entrega do e-mail e o acesso ao link (que não é ciência)';
end $$;
reset role;

-- quem vê: fiscal A (dono) vê verificações e eventos; fiscal B e outro município não
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ begin
  if (select count(*) from public.dfp_verificacoes_assinatura) <> 3 or (select count(*) from public.dfp_comunicacoes_eventos) <> 2 then
    raise exception 'FALHOU: fiscal dono não vê as próprias verificações/eventos'; end if;
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fb', false);
set role authenticated;
do $$ begin
  if exists (select 1 from public.dfp_verificacoes_assinatura) or exists (select 1 from public.dfp_comunicacoes_eventos) then
    raise exception 'FALHOU: fiscal B vê dados do fiscal A'; end if;
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_m_adm', false);
set role authenticated;
do $$ begin
  if exists (select 1 from public.dfp_verificacoes_assinatura) or exists (select 1 from public.dfp_comunicacoes_eventos) then
    raise exception 'FALHOU: outro município vê verificações/eventos'; end if;
  raise notice 'ok: verificações de assinatura e eventos de e-mail: dono e chefia veem; outro fiscal e outro município não';
end $$;
reset role;

-- sugestões da aba Leis por município
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select public.dfp_admin_salvar_tenant('{"sugestoes_legislacao": {"consulta": ["Quando cabe autuação imediata?"], "multas": ["mesas no passeio"]}}');
select teste.deve_falhar($q$select public.dfp_admin_salvar_tenant('{"sugestoes_legislacao": {"consulta": ["x"]}}')$q$, 'sugestões inválidas');
select teste.deve_falhar($q$select public.dfp_admin_salvar_tenant('{"sugestoes_legislacao": {"outra": ["abcdef"]}}')$q$, 'sugestões inválidas');
do $$ begin
  if (select sugestoes_legislacao->'multas'->>0 from public.dfp_tenants where id = 'niteroi-rj') <> 'mesas no passeio' then raise exception 'FALHOU: sugestões'; end if;
  raise notice 'ok: sugestões da aba Leis ficam no cadastro do município, com validação';
end $$;
reset role;
select set_config('request.jwt.claim.sub', '', false);
