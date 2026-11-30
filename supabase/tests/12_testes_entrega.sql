-- =====================================================================
-- Testes v2.10 — entrega e ciência DEPOIS da emissão; assinatura juridicamente válida; meios de ciência rígidos.
-- Roda depois de 08–11 (usa teste.doc, teste.deve_falhar e o fiscal A / coordenador de Niterói).
-- =====================================================================
\set ON_ERROR_STOP 1
\set uid_admin '11111111-1111-1111-1111-111111111111'
\set uid_coord '22222222-2222-2222-2222-222222222222'
\set uid_fa    '33333333-3333-3333-3333-333333333333'

reset role;
select set_config('request.jwt.claim.sub', '', false);
create temp table e12 (chave text primary key, valor text);
grant all on e12 to authenticated, service_role;
create or replace function teste.int12(p_id text, p_razao text, p_insc text) returns jsonb
language sql security definer set search_path = '' as $$
  select teste.doc('INTIMAÇÃO', jsonb_build_object('id', p_id, 'razao', p_razao, 'inscricao', p_insc, 'endereco', 'Rua Entrega, ' || p_insc,
    'exigencia', 'Retirar as mesas e cadeiras do passeio', 'baseLegal', 'Art. 121 da Lei 2.624/2008', 'prazo', '10',
    'fato', 'Mesas e cadeiras ocupando todo o passeio público', 'sancaoPrevista', 'Art. 150 da Lei 2.624/2008')) $$;
grant execute on function teste.int12(text, text, text) to authenticated;

select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select public.dfp_reservar_talao('INTIMAÇÃO', 8) is not null;
do $$ begin
  perform public.dfp_emitir_documento(teste.int12('ent12_pres', 'Bar Presencial', '901'));
  perform public.dfp_emitir_documento(teste.int12('ent12_via', 'Bar Via Assinada', '902'));
  perform public.dfp_emitir_documento(teste.int12('ent12_recusa', 'Bar Recusa', '903'));
  perform public.dfp_emitir_documento(teste.int12('ent12_wpp', 'Bar WhatsApp', '904'));
  perform public.dfp_emitir_documento(teste.int12('ent12_tacita', 'Bar Tácita', '905'));
  perform public.dfp_emitir_documento(teste.int12('ent12_email', 'Bar E-mail', '906'));
  perform public.dfp_emitir_documento(teste.int12('ent12_sei', 'Bar SEI', '907'));
end $$;

-- 1. Sem assinatura válida não há entrega ----------------------------------------------------------------------------
select teste.deve_falhar($q$select public.dfp_entrega_presencial('ent12_pres', '{"nome": "João da Silva", "cpf": "529.982.247-25", "qualidade": "RESPONSAVEL", "forma": "CONFIRMACAO_CELULAR"}')$q$,
  'não foi assinado por meio juridicamente válido');
select teste.deve_falhar($q$select public.dfp_entrega_whatsapp('ent12_wpp', '21999998888', true)$q$, 'não foi assinado');
-- assinatura simulada só existe em município de demonstração
reset role;
update public.dfp_tenants set demonstracao = false where id = 'niteroi-rj';
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_assinatura_demo('ent12_pres')$q$, 'só existe no ambiente de demonstração');
reset role;
update public.dfp_tenants set demonstracao = true where id = 'niteroi-rj';
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ declare k text; begin
  foreach k in array array['ent12_pres', 'ent12_via', 'ent12_recusa', 'ent12_wpp', 'ent12_tacita', 'ent12_email'] loop perform public.dfp_assinatura_demo(k); end loop;
  if (select status_doc || '|' || assinatura_meio || '|' || entrega_situacao from public.dfp_documentos where id = 'ent12_pres') <> 'ASSINADO|SIMULADA_DEMO|PRONTO_PARA_ENTREGA' then
    raise exception 'FALHOU: assinatura demo'; end if;
  raise notice 'ok: documento sem assinatura válida não pode ser entregue; assinatura simulada só no município de demonstração';
end $$;
reset role;
select teste.deve_falhar($q$update public.dfp_documentos set assinatura_meio = 'GOVBR' where id = 'ent12_pres'$q$, 'gravação única');

-- 2. Entrega pessoal: recebedor identificado e confirmação no próprio celular (CPF confere) ------------------------
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_entrega_presencial('ent12_pres', '{"nome": "João", "cpf": "529.982.247-25", "qualidade": "RESPONSAVEL", "forma": "CONFIRMACAO_CELULAR"}')$q$, 'nome completo');
select teste.deve_falhar($q$select public.dfp_entrega_presencial('ent12_pres', '{"nome": "João da Silva", "cpf": "111.111.111-11", "qualidade": "RESPONSAVEL", "forma": "CONFIRMACAO_CELULAR"}')$q$, 'CPF do recebedor inválido');
select teste.deve_falhar($q$select public.dfp_entrega_presencial('ent12_pres', '{"nome": "João da Silva", "cpf": "529.982.247-25", "forma": "CONFIRMACAO_CELULAR"}')$q$, 'responsável legal ou colaborador');
select teste.deve_falhar($q$select public.dfp_entrega_presencial('ent12_pres', '{"nome": "João da Silva", "cpf": "529.982.247-25", "qualidade": "COLABORADOR", "forma": "CONFIRMACAO_CELULAR"}')$q$, 'função/cargo');
do $$ declare r jsonb; begin
  r := public.dfp_entrega_presencial('ent12_pres', '{"nome": "João da Silva", "cpf": "529.982.247-25", "qualidade": "COLABORADOR", "cargo": "Gerente", "forma": "CONFIRMACAO_CELULAR"}');
  if r->>'situacao' <> 'AGUARDANDO_CONFIRMACAO' or length(r->>'token') <> 43 then raise exception 'FALHOU: QR de confirmação %', r; end if;
  if (select ciencia_em from public.dfp_documentos where id = 'ent12_pres') is not null then raise exception 'FALHOU: identificar o recebedor não é ciência'; end if;
  insert into e12 values ('tok_pres', r->>'token');
  raise notice 'ok: recebedor identificado (nome completo, CPF válido, colaborador com cargo); a ciência só vem com a assinatura dele';
end $$;
select teste.deve_falhar($q$select public.dfp_srv_ciencia_token('x', true, '', '{}')$q$, 'permission denied');
reset role;
set role service_role;
do $$ declare r jsonb; h text := app.sha256_texto((select valor from e12 where chave = 'tok_pres')); begin
  r := public.dfp_srv_ciencia_token(h, false, '', '{}');
  if r->>'status' <> 'pendente' or r->>'recebedor' <> 'João da Silva' then raise exception 'FALHOU: consulta do token %', r; end if;
  r := public.dfp_srv_ciencia_token(h, true, '123.456.789-09', '{}');
  if r->>'status' <> 'cpf_nao_confere' then raise exception 'FALHOU: CPF de outra pessoa confirmou %', r; end if;
  r := public.dfp_srv_ciencia_token(h, true, '52998224725', '{"ip": "10.1.1.1", "navegador": "teste"}');
  if r->>'status' <> 'confirmado' then raise exception 'FALHOU: confirmação %', r; end if;
  if (select ciencia_meio || '|' || entrega_situacao || '|' || (prazo_vencimento = app.vencimento('niteroi-rj', app.hoje('niteroi-rj'), 10))::text
        from public.dfp_documentos where id = 'ent12_pres') <> 'PRESENCIAL|CIENTE|true' then raise exception 'FALHOU: ciência presencial'; end if;
  if (select detalhes->>'assinatura' from public.dfp_ciencias where documento_id = 'ent12_pres') <> 'ELETRONICA_SIMPLES_CONFIRMACAO_CPF'
     or (select detalhes->>'cpf_mascarado' from public.dfp_ciencias where documento_id = 'ent12_pres') <> '***.982.247-**' then raise exception 'FALHOU: evidências da ciência'; end if;
  r := public.dfp_srv_ciencia_token(h, true, '52998224725', '{}');
  if r->>'status' <> 'ja_confirmado' then raise exception 'FALHOU: token reutilizado %', r; end if;
  raise notice 'ok: recebedor confirma no próprio celular só com o CPF dele (outro CPF é recusado); ciência com evidências, uso único, prazo a partir da ciência';
end $$;
reset role;
select teste.deve_falhar($q$update public.dfp_documentos set ciencia_em = current_date - 1 where id = 'ent12_pres'$q$, 'gravação única');
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_entrega_whatsapp('ent12_pres', '21999998888', true)$q$, 'já foi registrada');

-- nível mínimo "avançada": confirmação simples recusada; via impressa assinada continua válida
reset role;
update public.tenants set settings = settings || '{"ciencia": {"nivel_minimo_recebedor": "avancada"}}' where slug = 'niteroi-rj';
insert into storage.objects (bucket_id, name, owner_id) values ('dfp-documentos', 'niteroi-rj/ciencia/via_e12.jpg', '33333333-3333-3333-3333-333333333333');
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_entrega_presencial('ent12_via', '{"nome": "Ana Souza Lima", "cpf": "529.982.247-25", "qualidade": "RESPONSAVEL", "forma": "CONFIRMACAO_CELULAR"}')$q$, 'exige assinatura gov.br');
select teste.deve_falhar($q$select public.dfp_entrega_presencial('ent12_via', '{"nome": "Ana Souza Lima", "cpf": "529.982.247-25", "qualidade": "RESPONSAVEL", "forma": "VIA_ASSINADA"}')$q$, 'anexe a foto');
do $$ declare r jsonb; begin
  r := public.dfp_entrega_presencial('ent12_via', jsonb_build_object('nome', 'Ana Souza Lima', 'cpf', '529.982.247-25', 'qualidade', 'RESPONSAVEL',
         'forma', 'VIA_ASSINADA', 'via_path', 'niteroi-rj/ciencia/via_e12.jpg', 'via_sha256', repeat('d', 64)));
  if r->>'situacao' <> 'CIENTE' or (select detalhes->>'assinatura' from public.dfp_ciencias where documento_id = 'ent12_via') <> 'MANUSCRITA_EM_VIA_IMPRESSA' then
    raise exception 'FALHOU: via impressa assinada %', r; end if;
  r := public.dfp_entrega_presencial('ent12_tacita', '{"nome": "Ana Souza Lima", "cpf": "529.982.247-25", "qualidade": "RESPONSAVEL", "forma": "GOVBR_ICP"}');
  if r->>'forma' <> 'GOVBR_ICP' or (r->>'expira_minutos')::int <> 1440 then raise exception 'FALHOU: link gov.br do recebedor %', r; end if;
  insert into e12 values ('tok_gov', r->>'token');
  raise notice 'ok: nível mínimo "avançada" exige gov.br/ICP do recebedor; via impressa assinada (com foto e hash) segue válida';
end $$;
reset role;
update public.tenants set settings = settings - 'ciencia' where slug = 'niteroi-rj';
set role service_role;
do $$ declare r jsonb; h text := app.sha256_texto((select valor from e12 where chave = 'tok_gov')); begin
  r := public.dfp_srv_ciencia_token(h, true, '52998224725', '{}');
  if r->>'status' <> 'exige_assinatura_digital' then raise exception 'FALHOU: link gov.br aceitou confirmação simples %', r; end if;
  r := public.dfp_srv_ciencia_assinada(h, 'niteroi-rj/ciencia/termo.pdf', repeat('f', 64), 'ANA SOUZA LIMA', 'AC Final do Governo Federal do Brasil v1', 'VALIDA');
  if r->>'status' <> 'confirmado' or (select detalhes->>'assinatura' from public.dfp_ciencias where documento_id = 'ent12_tacita') <> 'GOVBR_AVANCADA' then
    raise exception 'FALHOU: ciência assinada com gov.br %', r; end if;
  raise notice 'ok: recebedor assina a ciência com gov.br (assinatura avançada conferida no servidor)';
end $$;
reset role;

-- 3. Recusa: não é ciência; obriga AR ou edital ----------------------------------------------------------------------
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_entrega_recusa('ent12_recusa', '', 'Responsável recusou-se a receber o documento')$q$, 'AR (Correios) ou edital');
select teste.deve_falhar($q$select public.dfp_entrega_recusa('ent12_recusa', 'AR', 'recusou')$q$, 'circunstâncias');
select teste.deve_falhar($q$select public.dfp_entrega_edital('ent12_wpp', jsonb_build_object('edicao', '123', 'data_publicacao', current_date))$q$, 'só cabe depois de recusa');
select teste.deve_falhar($q$select public.dfp_entrega_edital('ent12_wpp', jsonb_build_object('motivo', 'ENDERECO_INCERTO', 'justificativa', 'Diligências sem sucesso em três datas', 'edicao', '1', 'data_publicacao', current_date))$q$, 'declarado pela chefia');
do $$ declare r jsonb; v_pub date := app.hoje('niteroi-rj'); begin
  r := public.dfp_entrega_recusa('ent12_recusa', 'AR', 'Gerente identificado como Carlos recusou-se a receber às 14h');
  if r->>'situacao' <> 'AGUARDANDO_AR' or (select ciencia_em from public.dfp_documentos where id = 'ent12_recusa') is not null then raise exception 'FALHOU: recusa virou ciência'; end if;
  perform public.dfp_entrega_ar('ent12_recusa', 'POSTADO', jsonb_build_object('codigo_ar', 'JT123456789BR', 'data_postagem', v_pub));
  r := public.dfp_entrega_ar('ent12_recusa', 'DEVOLVIDO', '{"motivo": "RECUSADO"}');
  if r->>'situacao' <> 'AGUARDANDO_EDITAL' then raise exception 'FALHOU: AR devolvido %', r; end if;
  r := public.dfp_entrega_edital('ent12_recusa', jsonb_build_object('edicao', '4.321', 'pagina', '12', 'data_publicacao', v_pub));
  if (r->>'ciencia_em')::date <> v_pub + 15 or (r->>'prazo_vencimento')::date <> (public.dfp_calcular_vencimento(10, v_pub + 15)->>'vencimento')::date then
    raise exception 'FALHOU: ciência por edital (publicação + 15 dias) e prazo a partir dela %', r; end if;
  raise notice 'ok: recusa não é ciência → AR → devolvido → edital; ciência 15 dias após a publicação e prazo contado dela';
end $$;

-- 4. WhatsApp e e-mail informados: confirmação ou ciência tácita (só se autorizado) ---------------------------------
do $$ declare r jsonb; begin
  r := public.dfp_entrega_whatsapp('ent12_wpp', '(21) 99999-8888', false);
  if r->>'situacao' <> 'ENVIADO_ELETRONICO' or r ? 'ciencia_em' then raise exception 'FALHOU: envio por WhatsApp não é ciência %', r; end if;
  insert into e12 values ('tok_wpp', r->>'token');
  raise notice 'ok: WhatsApp enviado com link de confirmação (situação: enviado; ainda sem ciência)';
end $$;
reset role;
set role service_role;
do $$ declare r jsonb; begin
  r := public.dfp_srv_ciencia_token(app.sha256_texto((select valor from e12 where chave = 'tok_wpp')), true, '', '{"ip": "10.2.2.2"}');
  if r->>'status' <> 'confirmado' or (select ciencia_meio from public.dfp_documentos where id = 'ent12_wpp') <> 'WHATSAPP_CONFIRMADO' then raise exception 'FALHOU: confirmação WhatsApp %', r; end if;
  raise notice 'ok: contribuinte confirma pelo link → ciência WHATSAPP_CONFIRMADO';
end $$;
-- e-mail: o servidor registra o envio (autorizado) e a confirmação de recebimento vira ciência
do $$ declare v_com bigint; v_ev bigint; r jsonb; begin
  insert into public.dfp_comunicacoes (tenant_id, documento_id, numero_doc, canal, destinatario, status, servidor_id)
  select tenant_id, id, numero_doc, 'EMAIL', 'contato@bar.test', 'ENVIADO', 'u_fa' from public.dfp_documentos where id = 'ent12_email' returning id into v_com;
  perform public.dfp_srv_entrega_email('ent12_email', v_com, true, 'u_fa');
  if (select entrega_situacao from public.dfp_documentos where id = 'ent12_email') <> 'ENVIADO_ELETRONICO' then raise exception 'FALHOU: e-mail enviado'; end if;
  insert into public.dfp_comunicacoes_eventos (tenant_id, comunicacao_id, documento_id, tipo, origem, id_externo)
  values ('niteroi-rj', v_com, 'ent12_email', 'RECEBIMENTO_CONFIRMADO', 'CONTRIBUINTE', 'token:e12') returning id into v_ev;
  r := public.dfp_srv_ciencia_email('ent12_email', v_ev);
  if (select ciencia_meio from public.dfp_documentos where id = 'ent12_email') <> 'EMAIL_CONFIRMADO' then raise exception 'FALHOU: ciência por e-mail %', r; end if;
  raise notice 'ok: e-mail oficial com confirmação de recebimento → ciência EMAIL_CONFIRMADO';
end $$;
reset role;
-- tácita: só com o canal autorizado pelo contribuinte, N dias após o envio
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ declare r jsonb; begin
  perform public.dfp_emitir_documento(teste.int12('ent12_tac2', 'Bar Tácita 2', '908'));
  perform public.dfp_assinatura_demo('ent12_tac2');
  r := public.dfp_entrega_whatsapp('ent12_tac2', '21988887777', true);
end $$;
reset role;
set role service_role;
do $$ declare r jsonb; begin
  r := public.dfp_srv_ciencias_tacitas(app.hoje('niteroi-rj') + 14);
  if (select ciencia_em from public.dfp_documentos where id = 'ent12_tac2') is not null then raise exception 'FALHOU: tácita antes do prazo'; end if;
  r := public.dfp_srv_ciencias_tacitas(app.hoje('niteroi-rj') + 15);
  if (select ciencia_meio || '|' || ciencia_em from public.dfp_documentos where id = 'ent12_tac2') <> 'ELETRONICA_TACITA|' || (app.hoje('niteroi-rj') + 15) then
    raise exception 'FALHOU: ciência tácita após 15 dias %', r; end if;
  raise notice 'ok: canal eletrônico AUTORIZADO pelo contribuinte → ciência tácita 15 dias após o envio (não antes)';
end $$;
reset role;

-- 5. SEI: preparação (sem configuração é recusado; com conector, gera o evento; retorno registra a assinatura) -----------
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_sei_solicitar_assinatura('ent12_sei')$q$, 'não configurada');
reset role;
update public.tenants set settings = settings || '{"sei": {"ativo": true, "url": "https://sei.exemplo.gov.br", "unidade": "DFP"}}' where slug = 'niteroi-rj';
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_sei_solicitar_assinatura('ent12_sei')$q$, 'conector do tipo SEI');
reset role;
insert into public.dfp_conectores (id, tenant_id, tipo, nome, endpoint_url, eventos, ativo)
values ('con_sei_e12', 'niteroi-rj', 'SEI', 'Middleware SEI', 'https://sei-middleware.exemplo.gov.br/dfp', array['documento.assinatura_sei_solicitada'], true)
on conflict (id) do nothing;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_sei_solicitar_assinatura('ent12_sei');
  if not (r->>'solicitado')::boolean then raise exception 'FALHOU: solicitação SEI'; end if;
end $$;
reset role;
do $$ begin
  if not exists (select 1 from public.dfp_eventos_saida where entidade_id = 'ent12_sei' and evento_tipo = 'documento.assinatura_sei_solicitada') then raise exception 'FALHOU: evento SEI'; end if;
end $$;
set role service_role;
do $$ declare r jsonb; begin
  r := public.dfp_srv_sei_assinatura('niteroi-rj', 'ent12_sei', '0012345', 'FISCAL A', now());
  if (select assinatura_meio || '|' || sei_protocolo || '|' || entrega_situacao from public.dfp_documentos where id = 'ent12_sei') <> 'SEI|0012345|PRONTO_PARA_ENTREGA' then
    raise exception 'FALHOU: retorno do SEI %', r; end if;
  raise notice 'ok: assinatura pelo SEI preparada — configuração + conector, evento ao middleware e retorno registrando protocolo e assinante';
end $$;
reset role;
update public.tenants set settings = settings - 'sei' where slug = 'niteroi-rj';
delete from public.dfp_conectores where id = 'con_sei_e12';

-- 6. Trilha imutável e auto pela hipótese A só com intimação ciente e vencida ------------------------------------------
select teste.deve_falhar($q$update public.dfp_entregas set meio = 'AR'$q$, 'gravação única');
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_entrega_situacao('ent12_recusa');
  if r->>'entrega_situacao' <> 'CIENTE' or jsonb_array_length(r->'eventos') < 4 or (r->'eventos'->0->'detalhes') ? 'cpf' then raise exception 'FALHOU: situação da entrega %', r; end if;
  if exists (select 1 from jsonb_array_elements(public.dfp_entregas_pendentes()) x where x->>'id' in ('ent12_pres', 'ent12_recusa')) then raise exception 'FALHOU: pendentes'; end if;
  if not exists (select 1 from jsonb_array_elements(public.dfp_entregas_pendentes()) x where x->>'id' = 'ent12_sei') then raise exception 'FALHOU: pendente sem entrega'; end if;
  raise notice 'ok: trilha da entrega imutável (gravação única), sem CPF/telefone na tela; lista de pendências de entrega';
end $$;
reset role;
update public.tenants set settings = settings - 'ciencia' where slug = 'niteroi-rj';

-- 7. Preferências: sem "assinatura na tela"; parâmetros da ciência validados ------------------------------------------
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_salvar_preferencias('{"fluxo_assinatura": "tela"}')$q$, 'govbr | sei');
select teste.deve_falhar($q$select public.dfp_admin_salvar_preferencias('{"ciencia": {"nivel_minimo_recebedor": "nenhum"}}')$q$, 'configuração de ciência inválida');
select teste.deve_falhar($q$select public.dfp_admin_salvar_preferencias('{"ciencia": {"edital_dias": 0}}')$q$, 'configuração de ciência inválida');
select teste.deve_falhar($q$select public.dfp_admin_salvar_preferencias('{"prazos": {"contagem": "corridos", "minimo_intimacao_dias": 0}}')$q$, 'prazos inválida');
do $$ declare s jsonb; begin
  s := public.dfp_admin_salvar_preferencias('{"fluxo_assinatura": "govbr", "ciencia": {"nivel_minimo_recebedor": "avancada", "edital_dias": 20, "eletronica_tacita_dias": 10, "whatsapp_envio_gera_ciencia": false, "intruso": 1}}');
  if s->'ciencia'->>'nivel_minimo_recebedor' <> 'avancada' or s->'ciencia' ? 'intruso' then raise exception 'FALHOU: preferências de ciência %', s; end if;
  raise notice 'ok: preferências — assinatura só gov.br/ICP ou SEI (tela abolida); ciência com nível mínimo e prazos de 1 a 60 dias';
end $$;
reset role;
update public.tenants set settings = settings - 'ciencia' where slug = 'niteroi-rj';

-- 8. Talão: faixa inutilizada pela chefia não conta no limite diário (destrava o fiscal que trocou de aparelho) ----------
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ declare i int; begin
  for i in 1..10 loop
    begin perform public.dfp_reservar_talao('TERMO DE ORIENTAÇÃO', 1, 'aparelho-' || i); exception when others then exit; end;
  end loop;
end $$;
select teste.deve_falhar($q$select public.dfp_reservar_talao('TERMO DE ORIENTAÇÃO', 1, 'aparelho-novo')$q$, 'limite diário');
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ begin
  perform public.dfp_inutilizar_reserva((select r.id from public.dfp_numeracao_reservas r where r.servidor_id = 'u_fa' and r.serie = 'TO'
    and r.inutilizada_em is null order by r.criada_em desc limit 1), 'Aparelho trocado — faixa abandonada (teste)');
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ begin
  if public.dfp_reservar_talao('TERMO DE ORIENTAÇÃO', 1, 'aparelho-novo') is null then raise exception 'FALHOU: reserva após inutilização'; end if;
  raise notice 'ok: talão — limite de 6 reservas/24 h; faixa inutilizada pela chefia (com motivo) deixa de contar e destrava o fiscal';
end $$;
reset role;
