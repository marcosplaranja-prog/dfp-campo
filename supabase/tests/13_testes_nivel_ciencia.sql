-- =====================================================================
-- Testes v2.11 — NÍVEL MÍNIMO DE CIÊNCIA DO RECEBEDOR (Código de Posturas: pessoal, edital no DO, AR, eletrônico com confirmação)
-- Roda depois do 12 (usa teste.doc, teste.deve_falhar e os usuários de Niterói).
-- =====================================================================
\set ON_ERROR_STOP 1
\set uid_admin '11111111-1111-1111-1111-111111111111'
\set uid_coord '22222222-2222-2222-2222-222222222222'
\set uid_fa    '33333333-3333-3333-3333-333333333333'

reset role;
select set_config('request.jwt.claim.sub', '', false);
create temp table e13 (chave text primary key, valor text);
grant all on e13 to authenticated, service_role;
-- preparação: município de demonstração, fundamento fictício, prazos corridos, talões liberados para o dia
update public.dfp_tenants set demonstracao = true where id = 'niteroi-rj';
update public.tenants set settings = (settings - 'ciencia' - 'sei') || jsonb_build_object('ciencia', jsonb_build_object('fundamento', jsonb_build_object(
    'lei_posturas', 'Lei nº 0000/0000 — fictícia', 'artigo_ciencia', 'art. 0º — fictício', 'ato_nivel_minimo', 'Decreto nº 0000/0000 — fictício')),
  'prazos', jsonb_build_object('contagem', 'corridos', 'prorrogar_dia_util', true, 'feriados', '[]'::jsonb))
 where slug = 'niteroi-rj';
update public.dfp_numeracao_reservas set criada_em = criada_em - interval '2 days' where servidor_id = 'u_fa';
insert into storage.objects (bucket_id, name, owner_id)
select 'dfp-documentos', 'niteroi-rj/ciencia/' || x, '33333333-3333-3333-3333-333333333333'
  from unnest(array['via13.jpg', 'via13b.jpg', 'cnpj13.jpg', 'proc13.pdf', 'outorg13.jpg', 'ar13.jpg', 'foto13.jpg', 'termo13.pdf', 'assinado13.pdf']) x;
insert into storage.objects (bucket_id, name, owner_id) values
  ('dfp-documentos', 'niteroi-rj/ciencia/do13.pdf', '22222222-2222-2222-2222-222222222222'),
  ('dfp-documentos', 'niteroi-rj/f3/assinado13.pdf', '33333333-3333-3333-3333-333333333333');

create or replace function teste.doc13(p_tipo text, p_id text, p_extra jsonb) returns jsonb
language sql security definer set search_path = '' as $$
  select teste.doc(p_tipo, jsonb_build_object('id', p_id, 'razao', 'Comércio Teste Treze Ltda', 'endereco', 'Rua Treze, 13')
    || case p_tipo
         when 'INTIMAÇÃO' then jsonb_build_object('exigencia', 'Retirar as mesas e cadeiras do passeio', 'baseLegal', 'Art. 121 da Lei 2.624/2008',
              'prazo', '10', 'fato', 'Mesas e cadeiras ocupando todo o passeio público', 'sancaoPrevista', 'Art. 150 da Lei 2.624/2008')
         when 'AUTO DE INFRAÇÃO' then jsonb_build_object('relato', 'Obstrução total do passeio com mesas, constatada às 14h pelo fiscal',
              'infringencia', 'Art. 121 da Lei 2.624/2008', 'sancao', 'Art. 150 da Lei 2.624/2008', 'multa', '500,00', 'auto_hipotese', 'B',
              'fundamento_autuacao_direta', 'Art. 99 da Lei 2.624/2008 — infração de risco imediato')
         when 'NOTIFICAÇÃO' then jsonb_build_object('fato', 'Comunicação do resultado da análise do pedido de licença')
         else jsonb_build_object('orientacao', 'Manter a calçada livre para circulação de pedestres') end
    || p_extra) $$;
grant execute on function teste.doc13(text, text, jsonb) to authenticated;

select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select public.dfp_reservar_talao('INTIMAÇÃO', 25) is not null, public.dfp_reservar_talao('AUTO DE INFRAÇÃO', 6) is not null,
       public.dfp_reservar_talao('TERMO DE ORIENTAÇÃO', 6) is not null, public.dfp_reservar_talao('NOTIFICAÇÃO', 4) is not null;
do $$
declare v_pf jsonb := '{"cnpj": "529.982.247-25", "razao": "João da Silva Teste"}'; v_pj jsonb := '{"cnpj": "11.444.777/0001-61"}';
        v_antigo jsonb := jsonb_build_object('emitido_em_dispositivo', (current_date - 12)::text, 'data_fato', (current_date - 12)::text);
begin
  perform public.dfp_emitir_documento(teste.doc13('TERMO DE ORIENTAÇÃO', 't13_termo_pf', v_pf));
  perform public.dfp_emitir_documento(teste.doc13('TERMO DE ORIENTAÇÃO', 't13_termo_mail', v_pf));
  perform public.dfp_emitir_documento(teste.doc13('TERMO DE ORIENTAÇÃO', 't13_termo_bloq', v_pf));
  perform public.dfp_emitir_documento(teste.doc13('NOTIFICAÇÃO', 't13_notif_inf', v_pj || '{"notificacao_informativa": true}'));
  perform public.dfp_emitir_documento(teste.doc13('NOTIFICAÇÃO', 't13_notif', v_pj));
  perform public.dfp_emitir_documento(teste.doc13('INTIMAÇÃO', 't13_int_pf', v_pf));
  perform public.dfp_emitir_documento(teste.doc13('INTIMAÇÃO', 't13_int_pj', v_pj));
  perform public.dfp_emitir_documento(teste.doc13('INTIMAÇÃO', 't13_int_insc', '{"cnpj": "", "inscricao": "131.313-1", "razao": "Maria Aparecida Souza"}'));
  perform public.dfp_emitir_documento(teste.doc13('INTIMAÇÃO', 't13_int_gov', v_pf));
  perform public.dfp_emitir_documento(teste.doc13('INTIMAÇÃO', 't13_int_mail', v_pj));
  perform public.dfp_emitir_documento(teste.doc13('INTIMAÇÃO', 't13_int_wpp', v_pj));
  perform public.dfp_emitir_documento(teste.doc13('INTIMAÇÃO', 't13_int_edital', v_pj));
  perform public.dfp_emitir_documento(teste.doc13('INTIMAÇÃO', 't13_int_incerto', v_pj));
  perform public.dfp_emitir_documento(teste.doc13('INTIMAÇÃO', 't13_int_ar', v_pf || v_antigo));
  perform public.dfp_emitir_documento(teste.doc13('INTIMAÇÃO', 't13_int_sab', v_pf || v_antigo));
  perform public.dfp_emitir_documento(teste.doc13('INTIMAÇÃO', 't13_int_tardio', v_pj || v_antigo));
  perform public.dfp_emitir_documento(teste.doc13('INTIMAÇÃO', 't13_int_falecido', v_pf));
  perform public.dfp_emitir_documento(teste.doc13('INTIMAÇÃO', 't13_int_renov', v_pj));
  perform public.dfp_emitir_documento(teste.doc13('INTIMAÇÃO', 't13_int_agente', v_pj));
  perform public.dfp_emitir_documento(teste.doc13('INTIMAÇÃO', 't13_int_prod', v_pf));
  perform public.dfp_emitir_documento(teste.doc13('AUTO DE INFRAÇÃO', 't13_auto_pj', v_pj));
  perform public.dfp_emitir_documento(teste.doc13('AUTO DE INFRAÇÃO', 't13_auto_pf', v_pf));
  perform public.dfp_assinatura_demo(x) from unnest(array['t13_termo_pf', 't13_termo_mail', 't13_termo_bloq', 't13_notif_inf', 't13_notif', 't13_int_pf',
    't13_int_pj', 't13_int_insc', 't13_int_gov', 't13_int_mail', 't13_int_wpp', 't13_int_edital', 't13_int_incerto', 't13_int_ar', 't13_int_sab',
    't13_int_falecido', 't13_int_renov', 't13_int_prod', 't13_auto_pj', 't13_auto_pf', 't13_int_tardio']) x;
end $$;
reset role;

-- 1. Regra congelada no ato: natureza, mínimo por tipo e versão ------------------------------------------------------------
do $$ begin
  if (select sujeito_natureza || '|' || (ciencia_regra->>'minimo') || '|' || (ciencia_regra_versao is not null)::text from public.dfp_documentos where id = 't13_int_pf') <> 'PF|N2|true'
     or (select sujeito_natureza || '|' || (ciencia_regra->>'minimo') from public.dfp_documentos where id = 't13_int_pj') <> 'PJ|N2'
     or (select (ciencia_regra->>'tipo_regra') || '|' || (ciencia_regra->>'minimo') from public.dfp_documentos where id = 't13_notif_inf') <> 'NOTIFICAÇÃO INFORMATIVA|S1'
     or (select ciencia_regra->>'minimo' from public.dfp_documentos where id = 't13_notif') <> 'N2'
     or (select ciencia_regra->>'minimo' from public.dfp_documentos where id = 't13_termo_pf') <> 'S1'
     or (select sujeito_natureza from public.dfp_documentos where id = 't13_int_insc') <> 'PF'
     or not ((select ciencia_regra->'qualidades_presencial' from public.dfp_documentos where id = 't13_int_pf') @> '["TITULAR"]')
     or (select ciencia_regra->'qualidades_presencial' from public.dfp_documentos where id = 't13_int_pf') ? 'COLABORADOR'
     or not ((select ciencia_regra->>'ar_mao_propria' from public.dfp_documentos where id = 't13_auto_pf')::boolean) then
    raise exception 'FALHOU: regra congelada na emissão';
  end if;
  raise notice 'ok: regra de ciência congelada na emissão — natureza (PF sem CNPJ), mínimo S1 só no Termo e na Notificação informativa, N2 nos demais';
end $$;
select teste.deve_falhar($q$update public.dfp_documentos set sujeito_natureza = 'PJ' where id = 't13_int_pf'$q$, 'imutável');
select teste.deve_falhar($q$update public.dfp_documentos set ciencia_regra = '{}' where id = 't13_int_pf'$q$, 'imutável');
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_emitir_documento(teste.doc13('INTIMAÇÃO', 't13_versao', '{"ciencia_regra_versao": "19990101T000000-deadbeef"}'))$q$, 'regra de ciência do município mudou');
do $$ declare r jsonb := public.dfp_ciencia_regra_previa('INTIMAÇÃO', '11.444.777/0001-61', false); begin
  if r->>'minimo' <> 'N2' or r->>'natureza' <> 'PJ' or (r->>'ato_ok')::boolean is not true or r->'declaracao_via'->>'versao' <> 'VIA_V1' then raise exception 'FALHOU: regra prévia %', r; end if;
  raise notice 'ok: regra prévia para o PDF (mínimo, natureza, declaração impressa); versão de regra inexistente recusa a emissão';
end $$;

-- 2. S1 só onde a lei admite; sem decreto, S1 e gov.br indisponíveis em produção ---------------------------------------------
select teste.deve_falhar($q$select public.dfp_entrega_presencial('t13_int_pf', '{"nome": "João da Silva Teste", "cpf": "529.982.247-25", "qualidade": "TITULAR", "maior_idade": true, "doc_conferido": true, "forma": "CONFIRMACAO_CELULAR"}')$q$, 'nível abaixo do mínimo deste ato (exigido N2');
select teste.deve_falhar($q$select public.dfp_entrega_presencial('t13_notif', '{"nome": "Maria Demonstracao Souza", "cpf": "529.982.247-25", "qualidade": "REPRESENTANTE_LEGAL", "maior_idade": true, "doc_conferido": true, "forma": "CONFIRMACAO_CELULAR"}')$q$, 'nível abaixo do mínimo');
reset role;
update public.dfp_tenants set demonstracao = false where id = 'niteroi-rj';
update public.tenants set settings = jsonb_set(settings, '{ciencia,fundamento,ato_nivel_minimo}', '""') where slug = 'niteroi-rj';
insert into storage.objects (bucket_id, name, owner_id) values ('dfp-documentos', 'niteroi-rj/ciencia/via13p.jpg', '33333333-3333-3333-3333-333333333333');
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_entrega_presencial('t13_termo_pf', '{"nome": "João da Silva Teste", "cpf": "529.982.247-25", "qualidade": "TITULAR", "maior_idade": true, "doc_conferido": true, "forma": "CONFIRMACAO_CELULAR"}')$q$, 'falta o decreto do nível mínimo');
do $$ declare r jsonb; begin
  r := public.dfp_entrega_presencial('t13_int_prod', jsonb_build_object('nome', 'João da Silva Teste', 'cpf', '529.982.247-25', 'qualidade', 'TITULAR',
         'maior_idade', true, 'doc_conferido', true, 'forma', 'VIA_ASSINADA', 'teor', 'VIA_IMPRESSA',
         'checklist', '{"numero_codigo": true, "data_hora": true, "nome_legivel": true, "documento": true, "qualidade": true, "declaracao": true, "assinatura": true}'::jsonb,
         'via_path', 'niteroi-rj/ciencia/via13p.jpg', 'via_sha256', repeat('1', 64)));
  if r->>'situacao' <> 'CIENTE' or r->>'nivel' <> 'M2' or r->>'nivel_minimo' <> 'N2' or r->>'qualidade' <> 'TITULAR' then raise exception 'FALHOU: via assinada em produção sem decreto %', r; end if;
  raise notice 'ok: sem o decreto do nível mínimo (produção) S1 é recusado; via assinada à mão (M2) segue aceita';
end $$;
reset role;
update public.dfp_tenants set demonstracao = true where id = 'niteroi-rj';
update public.tenants set settings = jsonb_set(settings, '{ciencia,fundamento,ato_nivel_minimo}', '"Decreto nº 0000/0000 — fictício"') where slug = 'niteroi-rj';

-- 3. Confirmação S1 no celular do recebedor: aparelho, inteiro teor, CPF por HMAC, sinal de risco -----------------------------
select set_config('request.jwt.claim.sub', :'uid_fa', false);
select set_config('request.headers', '{"x-forwarded-for": "200.10.20.30", "user-agent": "UA-FISCAL-13"}', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_entrega_presencial('t13_termo_pf', '{"nome": "João da Silva Teste", "cpf": "529.982.247-25", "qualidade": "TITULAR", "maior_idade": true, "doc_conferido": true, "forma": "CONFIRMACAO_CELULAR", "dispositivo_id": "aparelho-fiscal-13"}');
  if r->>'situacao' <> 'AGUARDANDO_CONFIRMACAO' or r->>'nivel_exigido' <> 'S1' then raise exception 'FALHOU: QR S1 no Termo %', r; end if;
  insert into e13 values ('tok_s1', r->>'token');
end $$;
select set_config('request.headers', '', false);
reset role;
set role service_role;
do $$ declare r jsonb; h text := app.sha256_texto((select valor from e13 where chave = 'tok_s1')); n_a text := repeat('a', 64); n_b text := repeat('b', 64);
  d jsonb := jsonb_build_object('cpf', '529.982.247-25', 'maior_idade', true, 'declaracao_aceita', true, 'declaracao_versao', 'S1_V1');
begin
  r := public.dfp_srv_ciencia_eletronica(h, 'consultar', '{}');
  if r->>'status' <> 'pendente' or r->>'recebedor' <> 'João da Silva Teste' or r->'declaracao'->>'versao' <> 'S1_V1' or r ? 'cpf_hmac' then raise exception 'FALHOU: consulta %', r; end if;
  r := public.dfp_srv_ciencia_eletronica(h, 'confirmar', d || jsonb_build_object('nonce_sha256', n_a));
  if r->>'status' <> 'pdf_nao_acessado' then raise exception 'FALHOU: confirmou sem abrir o documento %', r; end if;
  r := public.dfp_srv_ciencia_eletronica(h, 'acessar_pdf', jsonb_build_object('nonce_sha256', n_a, 'ip', '10.0.0.9', 'user_agent', 'UA-RECEBEDOR'));
  if r->>'status' <> 'ok' or coalesce(r->>'pdf_path', '') = '' then raise exception 'FALHOU: acesso ao PDF %', r; end if;
  r := public.dfp_srv_ciencia_eletronica(h, 'confirmar', d || jsonb_build_object('nonce_sha256', n_b));
  if r->>'status' <> 'pdf_nao_acessado' then raise exception 'FALHOU: outro navegador confirmou %', r; end if;
  r := public.dfp_srv_ciencia_eletronica(h, 'confirmar', d || jsonb_build_object('nonce_sha256', n_a, 'install_sha256', app.sha256_texto('aparelho-fiscal-13')));
  if r->>'status' <> 'aparelho_do_fiscal' then raise exception 'FALHOU: aparelho do fiscal confirmou %', r; end if;
  r := public.dfp_srv_ciencia_eletronica(h, 'confirmar', d || jsonb_build_object('nonce_sha256', n_a, 'sessao_servidor', true));
  if r->>'status' <> 'aparelho_do_fiscal' then raise exception 'FALHOU: sessão de servidor confirmou %', r; end if;
  r := public.dfp_srv_ciencia_eletronica(h, 'confirmar', d || jsonb_build_object('nonce_sha256', n_a, 'cpf', '123.456.789-09'));
  if r->>'status' <> 'cpf_nao_confere' or (r->>'tentativas_restantes')::int <> 4 then raise exception 'FALHOU: CPF de outra pessoa %', r; end if;
  r := public.dfp_srv_ciencia_eletronica(h, 'confirmar', d || jsonb_build_object('nonce_sha256', n_a, 'ip', '200.10.20.30', 'user_agent', 'UA-FISCAL-13'));
  if r->>'status' <> 'confirmado' or r->>'nivel' <> 'S1' then raise exception 'FALHOU: confirmação S1 %', r; end if;
  if (select nivel || '|' || nivel_minimo || '|' || qualidade || '|' || declaracao_versao || '|' || (recebedor_doc_hmac ~ '^[0-9a-f]{64}$')::text
        from public.dfp_ciencias where documento_id = 't13_termo_pf') <> 'S1|S1|TITULAR|S1_V1|true' then raise exception 'FALHOU: registro da ciência S1'; end if;
  if (select sinais_risco from public.dfp_ciencia_tokens where token_sha256 = h) is null
     or not exists (select 1 from public.dfp_notificacoes where tipo = 'CIENCIA_SINAL_RISCO' and referencia_id = 't13_termo_pf') then raise exception 'FALHOU: sinal de risco'; end if;
  r := public.dfp_srv_ciencia_eletronica(h, 'confirmar', d || jsonb_build_object('nonce_sha256', n_a));
  if r->>'status' <> 'ja_confirmado' then raise exception 'FALHOU: token reutilizado %', r; end if;
  raise notice 'ok: S1 — o recebedor abre o inteiro teor no próprio navegador, recusa aparelho/sessão do fiscal, CPF conferido por HMAC, IP+navegador iguais viram sinal de risco à chefia, uso único';
end $$;
reset role;

-- 4. Via assinada (M2) de pessoa jurídica: prova da representação, checklist, prazo do recibo ---------------------------------
create or replace function teste.via13(p_extra jsonb) returns jsonb language sql as $$
  select jsonb_build_object('nome', 'Maria Demonstracao Souza', 'cpf', '529.982.247-25', 'qualidade', 'REPRESENTANTE_LEGAL', 'maior_idade', true,
    'doc_conferido', true, 'forma', 'VIA_ASSINADA', 'teor', 'VIA_IMPRESSA', 'via_path', 'niteroi-rj/ciencia/via13.jpg', 'via_sha256', repeat('2', 64),
    'checklist', '{"numero_codigo": true, "data_hora": true, "nome_legivel": true, "documento": true, "qualidade": true, "declaracao": true, "assinatura": true}'::jsonb,
    'prova', jsonb_build_object('tipo', 'CARTAO_CNPJ', 'path', 'niteroi-rj/ciencia/cnpj13.jpg', 'sha256', repeat('3', 64))) || p_extra $$;
grant execute on function teste.via13(jsonb) to authenticated;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_entrega_presencial('t13_int_pj', teste.via13('{"prova": null}'))$q$, 'comprove a representação legal');
select teste.deve_falhar($q$select public.dfp_entrega_presencial('t13_int_pj', teste.via13('{"checklist": {"numero_codigo": true, "data_hora": true, "nome_legivel": true, "documento": true, "qualidade": true, "declaracao": true}}'))$q$, 'falta: assinatura');
select teste.deve_falhar(format($q$select public.dfp_entrega_presencial('t13_int_pj', teste.via13('{"recibo_em": "%s"}'))$q$, (now() - interval '80 hours')::text), 'fora do limite');
select teste.deve_falhar(format($q$select public.dfp_entrega_presencial('t13_int_tardio', teste.via13('{"recibo_em": "%s"}'))$q$, (now() - interval '30 hours')::text), 'mais de 24 h');
do $$ declare r jsonb; begin
  r := public.dfp_entrega_presencial('t13_int_tardio', teste.via13(jsonb_build_object('recibo_em', (now() - interval '30 hours')::text,
         'recibo_justificativa', 'Fiscal sem sinal de internet no local; registro feito ao retornar', 'via_path', 'niteroi-rj/ciencia/via13b.jpg')));
  if (r->>'ciencia_em')::date <> ((now() - interval '30 hours') at time zone 'America/Sao_Paulo')::date then raise exception 'FALHOU: ciência na data do recibo %', r; end if;
end $$;
select teste.deve_falhar($q$select public.dfp_entrega_presencial('t13_int_pj', teste.via13('{"maior_idade": false}'))$q$, 'maior de 18');
select teste.deve_falhar($q$select public.dfp_entrega_presencial('t13_int_pj', teste.via13('{"via_path": ""}'))$q$, 'anexe a foto');
do $$ declare r jsonb; s jsonb; begin
  r := public.dfp_entrega_presencial('t13_int_pj', teste.via13('{}'));
  if r->>'situacao' <> 'CIENTE' or r->>'nivel' <> 'M2' or r->>'qualidade' <> 'REPRESENTANTE_LEGAL' or (r->>'prazo_inicio')::date <= (r->>'ciencia_em')::date
     or not (r->'pendencias' ? 'VIA_ARQUIVO') then raise exception 'FALHOU: via assinada PJ %', r; end if;
  s := public.dfp_entrega_situacao('t13_int_pj');
  if not (s->'pendencias' ? 'VIA_ARQUIVO') or s->'ciencia'->>'nivel' <> 'M2' or s::text like '%doc_hmac%' or s::text like '%52998224725%' then raise exception 'FALHOU: situação %', s; end if;
  if not exists (select 1 from jsonb_array_elements(public.dfp_entregas_pendentes()) x where x->>'id' = 't13_int_pj' and x->>'pendencia' = 'VIA_ARQUIVO') then raise exception 'FALHOU: pendência da via física'; end if;
  perform public.dfp_entrega_via_arquivada('t13_int_pj', '{"lote": "L-2026-11", "caixa": "C-07"}');
  if exists (select 1 from jsonb_array_elements(public.dfp_entregas_pendentes()) x where x->>'id' = 't13_int_pj') then raise exception 'FALHOU: via arquivada ainda pendente'; end if;
  raise notice 'ok: via assinada à mão (M2) de PJ — representação provada (cartão CNPJ), checklist de 7 itens, recibo em até 72 h (>24 h com justificativa), via física arquivada (lote/caixa)';
end $$;
reset role;
-- QSA por dados abertos (conferir-qsa → serviço): prova válida por 24 h e só para o CPF conferido
set role service_role;
do $$ begin
  insert into e13 values ('qsa', public.dfp_srv_recebedor_prova('33333333-3333-3333-3333-333333333333', 't13_notif', 'QSA_DADOS_ABERTOS', '529.982.247-25',
    '{"resultado": "CONFERE", "fonte": "QSA fictício (demonstração)", "consultado_em": "2026-11-30T10:00:00Z", "qualificacao": "Sócio-Administrador"}')::text);
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar(format($q$select public.dfp_entrega_presencial('t13_notif', teste.via13(jsonb_build_object('prova', null, 'qsa_prova_id', '%s', 'cpf', '123.456.789-09', 'via_path', 'niteroi-rj/ciencia/via13b.jpg')))$q$,
  (select valor from e13 where chave = 'qsa')), 'comprove a representação legal');
do $$ declare r jsonb; begin
  r := public.dfp_entrega_presencial('t13_notif', teste.via13(jsonb_build_object('prova', null, 'qsa_prova_id', (select valor from e13 where chave = 'qsa'), 'via_path', 'niteroi-rj/ciencia/via13b.jpg')));
  if r->>'situacao' <> 'CIENTE' or r->>'nivel_minimo' <> 'N2' then raise exception 'FALHOU: QSA conferido %', r; end if;
  raise notice 'ok: representante de PJ conferido no QSA (dados abertos) — vale só para o CPF conferido nas últimas 24 h';
end $$;

-- 5. Pessoa física: titular, nome conferido, colaborador recusado --------------------------------------------------------------
select teste.deve_falhar($q$select public.dfp_entrega_presencial('t13_int_pf', teste.via13('{"nome": "Pedro Colaborador Lima", "qualidade": "COLABORADOR", "cargo": "Balconista"}'))$q$, 'colaborador não recebe');
select teste.deve_falhar($q$select public.dfp_entrega_presencial('t13_int_pf', teste.via13('{"nome": "João da Silva Teste", "qualidade": "TITULAR", "cpf": "123.456.789-09"}'))$q$, 'não é o do titular');
select teste.deve_falhar($q$select public.dfp_entrega_presencial('t13_int_insc', teste.via13('{"nome": "Joana Pereira Lima", "qualidade": "TITULAR", "cpf": "123.456.789-09"}'))$q$, 'nome do recebedor não confere');
select teste.deve_falhar($q$select public.dfp_entrega_presencial('t13_int_pf', teste.via13('{"nome": "Ana Procuradora Reis", "qualidade": "PROCURADOR", "cpf": "123.456.789-09"}'))$q$, 'anexe a procuração');
do $$ declare r jsonb; begin
  r := public.dfp_entrega_presencial('t13_int_insc', teste.via13('{"nome": "Maria Souza", "qualidade": "TITULAR", "cpf": "123.456.789-09", "prova": null, "via_path": "niteroi-rj/ciencia/via13b.jpg"}'));
  if r->>'qualidade' <> 'TITULAR' or r->>'situacao' <> 'CIENTE' then raise exception 'FALHOU: titular por nome %', r; end if;
  raise notice 'ok: pessoa física — recebe o titular (CPF do ato ou nome conferido), representante ou procurador; colaborador e CPF diverso recusados';
end $$;

-- 6. Pessoa jurídica no Auto: procuração específica; colaborador só com gerente ausente; localização -------------------------------
select teste.deve_falhar($q$select public.dfp_entrega_presencial('t13_auto_pj', teste.via13('{"nome": "Ana Procuradora Reis", "qualidade": "PROCURADOR", "cpf": "123.456.789-09", "poderes": "GERAIS", "outorgante_assinatura_conferida": true, "procuracao": {"path": "niteroi-rj/ciencia/proc13.pdf", "sha256": "4444444444444444444444444444444444444444444444444444444444444444"}, "outorgante_doc": {"path": "niteroi-rj/ciencia/outorg13.jpg", "sha256": "5555555555555555555555555555555555555555555555555555555555555555"}}'))$q$, 'poderes específicos');
select teste.deve_falhar($q$select public.dfp_entrega_presencial('t13_auto_pj', teste.via13('{"nome": "Pedro Colaborador Lima", "qualidade": "COLABORADOR", "cpf": "123.456.789-09", "cargo": "Balconista", "lat": -22.9, "lng": -43.1}'))$q$, 'gerente/responsável estiver ausente');
select teste.deve_falhar($q$select public.dfp_entrega_presencial('t13_auto_pj', teste.via13('{"nome": "Paulo Gerente Alves", "qualidade": "PREPOSTO_GERENTE", "cpf": "123.456.789-09", "cargo": "Gerente"}'))$q$, 'sem a localização');
do $$ declare r jsonb; begin
  r := public.dfp_entrega_presencial('t13_auto_pj', teste.via13('{"nome": "Pedro Colaborador Lima", "qualidade": "COLABORADOR", "cpf": "123.456.789-09", "cargo": "Balconista", "prova": null, "gerente_ausente": true, "responsavel_procurado": "Maria Demonstracao Souza (sócia)", "lat": -22.9, "lng": -43.1, "precisao": 12, "via_path": "niteroi-rj/ciencia/via13b.jpg"}'));
  if r->>'qualidade' <> 'COLABORADOR' or r->>'defesa_vencimento' is null then raise exception 'FALHOU: colaborador no Auto com gerente ausente %', r; end if;
  raise notice 'ok: Auto de PJ — procuração exige poderes específicos; colaborador só com gerente ausente (e quem foi procurado); preposto/colaborador com localização ou justificativa';
end $$;
reset role;
do $$ begin
  if app.situacao_auto((select d from public.dfp_documentos d where d.id = 't13_auto_pj'), app.hoje('niteroi-rj'), 30) <> 'EM_PRAZO_DE_DEFESA'
     or app.situacao_auto((select d from public.dfp_documentos d where d.id = 't13_auto_pj'), app.hoje('niteroi-rj') + 60, 30) <> 'DEFINITIVO' then
    raise exception 'FALHOU: situação do auto pelo motor de prazos'; end if;
  raise notice 'ok: defesa do Auto conta da ciência (1º dia útil seguinte), pelo motor de prazos: em prazo → definitivo';
end $$;

-- 7. Regra congelada x mudança de configuração (Q3 para Intimação de PJ) ------------------------------------------------------------
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$ declare s jsonb; begin
  s := public.dfp_admin_salvar_preferencias('{"ciencia": {"nivel_minimo": {"INTIMAÇÃO": {"PJ": "Q3"}}}}');
  if s->'ciencia'->'nivel_minimo'->'INTIMAÇÃO'->>'PJ' <> 'Q3' then raise exception 'FALHOU: preferência Q3 %', s; end if;
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ begin
  perform public.dfp_emitir_documento(teste.doc13('INTIMAÇÃO', 't13_int_q3', '{"cnpj": "11.444.777/0001-61"}'));
  perform public.dfp_assinatura_demo('t13_int_q3');
  if (select ciencia_regra->>'minimo' from public.dfp_documentos where id = 't13_int_q3') <> 'Q3'
     or (select ciencia_regra->>'minimo' from public.dfp_documentos where id = 't13_int_edital') <> 'N2' then raise exception 'FALHOU: regra congelada x nova'; end if;
end $$;
select teste.deve_falhar($q$select public.dfp_entrega_presencial('t13_int_q3', teste.via13('{}'))$q$, 'qualificada ICP-Brasil');
reset role;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select public.dfp_admin_salvar_preferencias('{"ciencia": {"nivel_minimo": {"INTIMAÇÃO": {"PJ": "N2"}}}}') is not null;
do $$ begin raise notice 'ok: mudar o mínimo para Q3 vale só para atos emitidos depois (os anteriores mantêm a regra congelada)'; end $$;
-- 8. Preferências: chaves extintas, piso legal, meios do Código, DTE só com lei ----------------------------------------------------
select teste.deve_falhar($q$select public.dfp_admin_salvar_preferencias('{"ciencia": {"eletronica_tacita_dias": 15}}')$q$, 'extintos');
select teste.deve_falhar($q$select public.dfp_admin_salvar_preferencias('{"ciencia": {"whatsapp_envio_gera_ciencia": true}}')$q$, 'extintos');
select teste.deve_falhar($q$select public.dfp_admin_salvar_preferencias('{"ciencia": {"nivel_minimo": {"INTIMAÇÃO": {"PF": "S1"}}}}')$q$, 'abaixo do piso legal');
select teste.deve_falhar($q$select public.dfp_admin_salvar_preferencias('{"ciencia": {"edital_dias": 10}}')$q$, 'edital_dias deve estar entre 15 e 60');
select teste.deve_falhar($q$select public.dfp_admin_salvar_preferencias('{"ciencia": {"meios": ["PESSOAL", "AR", "ELETRONICO_CONFIRMADO"]}}')$q$, 'não podem ser retirados');
select teste.deve_falhar($q$select public.dfp_admin_salvar_preferencias('{"ciencia": {"meios": ["PESSOAL", "AR", "EDITAL", "DOMICILIO_ELETRONICO"]}}')$q$, 'só existe com lei');
select teste.deve_falhar($q$select public.dfp_admin_salvar_preferencias('{"ciencia": {"ar_mao_propria_pf": ["INTIMAÇÃO"]}}')$q$, 'não pode sair');
do $$ declare s jsonb; begin
  s := public.dfp_admin_salvar_preferencias('{"ciencia": {"edital_dias": 20, "intruso": 1, "fundamento": {"lei_processo_local": "Lei nº 1/2000 — fictícia"}}, "prazos": {"contagem": "corridos", "inicio_dia_util": true}}');
  if (s->'ciencia'->>'edital_dias')::int <> 20 or s->'ciencia' ? 'intruso' or s->'ciencia'->'fundamento'->>'lei_posturas' is null
     or s->'ciencia'->'fundamento'->>'lei_processo_local' <> 'Lei nº 1/2000 — fictícia' then raise exception 'FALHOU: preferências de ciência %', s; end if;
  perform public.dfp_admin_salvar_preferencias('{"ciencia": {"edital_dias": 15}}');
end $$;
reset role;
do $$ begin
  if not exists (select 1 from public.dfp_auditoria where acao = 'PREFERENCIAS_CIENCIA_ALTERADAS' and detalhes ? 'antes' and detalhes ? 'depois') then raise exception 'FALHOU: auditoria antes/depois'; end if;
  raise notice 'ok: preferências — tácita/WhatsApp-envio extintos, piso legal, edital ≥ 15 dias, pessoal/AR/edital obrigatórios, DTE só com lei, auditoria antes e depois';
end $$;

-- 9. gov.br/ICP do recebedor (presencial): Termo de Ciência e CPF do certificado --------------------------------------------------
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_entrega_presencial('t13_int_gov', '{"nome": "João da Silva Teste", "cpf": "529.982.247-25", "qualidade": "TITULAR", "maior_idade": true, "doc_conferido": true, "forma": "GOVBR_ICP"}');
  if r->>'nivel_exigido' <> 'N2' then raise exception 'FALHOU: link gov.br %', r; end if;
  insert into e13 values ('tok_gov', r->>'token');
end $$;
reset role;
set role service_role;
do $$ declare r jsonb; h text := app.sha256_texto((select valor from e13 where chave = 'tok_gov')); n text := repeat('c', 64);
  d jsonb := jsonb_build_object('nonce_sha256', repeat('c', 64), 'cpf', '529.982.247-25', 'maior_idade', true, 'declaracao_aceita', true, 'declaracao_versao', 'TERMO_V1');
  a jsonb := jsonb_build_object('path', 'niteroi-rj/ciencia/termo13.pdf', 'sha256', repeat('6', 64), 'nivel', 'A2', 'status', 'VALIDA', 'cpf_certificado', '52998224725',
               'assinante', 'JOAO DA SILVA TESTE', 'emissor', 'AC Final do Governo Federal do Brasil v1');
begin
  r := public.dfp_srv_ciencia_eletronica(h, 'confirmar', d || '{"declaracao_versao": "S1_V1"}');
  if r->>'status' <> 'pdf_nao_acessado' then raise exception 'FALHOU: confirmação sem abrir %', r; end if;
  perform public.dfp_srv_ciencia_eletronica(h, 'acessar_pdf', jsonb_build_object('nonce_sha256', n));
  r := public.dfp_srv_ciencia_eletronica(h, 'confirmar', d || '{"declaracao_versao": "S1_V1"}');
  if r->>'status' <> 'exige_assinatura_digital' then raise exception 'FALHOU: gov.br aceitou S1 %', r; end if;
  r := public.dfp_srv_ciencia_assinada(h, a);
  if r->>'status' <> 'termo_nao_gerado' then raise exception 'FALHOU: assinatura sem termo %', r; end if;
  r := public.dfp_srv_ciencia_eletronica(h, 'preparar_termo', d);
  if r->>'status' <> 'ok' or r->'termo'->>'numero' is null or r->'termo'->'declaracao'->>'versao' <> 'TERMO_V1' or r::text like '%52998224725%' then raise exception 'FALHOU: termo %', r; end if;
  r := public.dfp_srv_ciencia_eletronica(h, 'termo_gerado', jsonb_build_object('path', 'niteroi-rj/ciencia/termo13.pdf', 'sha256', repeat('7', 64)));
  r := public.dfp_srv_ciencia_assinada(h, a || '{"cpf_certificado": "12345678909"}');
  if r->>'status' <> 'assinatura_recusada' then raise exception 'FALHOU: CPF de outro certificado %', r; end if;
  r := public.dfp_srv_ciencia_assinada(h, a || '{"nivel": "S1"}');
  if r->>'status' <> 'assinatura_recusada' then raise exception 'FALHOU: nível sem reconhecimento %', r; end if;
  r := public.dfp_srv_ciencia_assinada(h, a);
  if r->>'status' <> 'confirmado' or r->>'nivel' <> 'A2' then raise exception 'FALHOU: ciência gov.br %', r; end if;
  if (select nivel || '|' || (detalhes->>'assinatura') from public.dfp_ciencias where documento_id = 't13_int_gov') <> 'A2|GOVBR_AVANCADA' then raise exception 'FALHOU: registro A2'; end if;
  raise notice 'ok: gov.br do recebedor — inteiro teor acessado, Termo de Ciência gerado, assinatura conferida e CPF do certificado igual ao do recebedor (HMAC no banco)';
end $$;
reset role;

-- 10. E-mail e WhatsApp: origem do canal, sem e-mail do município/servidor, canal compartilhado, envio não é ciência -----------------
reset role;
update public.dfp_tenants set dominio_email = null where id = 'niteroi-rj';
set role service_role;
select teste.deve_falhar(format($q$select public.dfp_srv_email_destino_checar('t13_int_mail', '%s', '{"origem": "INFORMADO_PELO_SUJEITO", "referencia": "ficha"}')$q$,
  (select email from public.dfp_servidores where id = 'u_fa')), 'e-mail de servidor');
reset role;
update public.dfp_tenants set dominio_email = 'niteroi.rj.gov.br' where id = 'niteroi-rj';
set role service_role;
select teste.deve_falhar($q$select public.dfp_srv_email_destino_checar('t13_int_mail', 'fulano@fazenda.niteroi.rj.gov.br', '{"origem": "INFORMADO_PELO_SUJEITO", "referencia": "ficha"}')$q$, 'próprio município');
select teste.deve_falhar($q$select public.dfp_srv_email_destino_checar('t13_int_mail', 'contato@comercio13.test', '{"origem": "ACHEI_NA_INTERNET", "referencia": "x"}')$q$, 'origem do e-mail');
do $$ declare r jsonb; begin
  r := public.dfp_srv_entrega_email('t13_int_mail', null, repeat('d', 64), 'contato@comercio13.test', '{"origem": "CNPJ_RECEITA", "referencia": "cartão CNPJ"}', 'u_fa');
  if r->>'nivel_exigido' <> 'N2' or (r->>'compartilhado')::boolean then raise exception 'FALHOU: e-mail da intimação %', r; end if;
  r := public.dfp_srv_entrega_email('t13_termo_mail', null, repeat('e', 64), 'joao13@pessoa.test', '{"origem": "INFORMADO_PELO_SUJEITO", "referencia": "ficha"}', 'u_fa');
  if r->>'nivel_exigido' <> 'S1' then raise exception 'FALHOU: e-mail do termo %', r; end if;
  r := public.dfp_srv_entrega_email('t13_termo_bloq', null, repeat('f', 64), 'contato@comercio13.test', '{"origem": "INFORMADO_PELO_SUJEITO", "referencia": "ficha"}', 'u_fa');
  if r->>'nivel_exigido' <> 'N2' or not (r->>'compartilhado')::boolean then raise exception 'FALHOU: canal compartilhado eleva para N2 %', r; end if;
  if (select ciencia_em from public.dfp_documentos where id = 't13_int_mail') is not null or (select entrega_situacao from public.dfp_documentos where id = 't13_int_mail') <> 'ENVIADO_ELETRONICO' then
    raise exception 'FALHOU: envio de e-mail virou ciência'; end if;
  -- confirmação remota S1 (Termo de PF): CPF do titular do ato; 5 erros bloqueiam o link
  perform public.dfp_srv_ciencia_eletronica(repeat('e', 64), 'acessar_pdf', jsonb_build_object('nonce_sha256', repeat('9', 64)));
  r := public.dfp_srv_ciencia_eletronica(repeat('e', 64), 'confirmar', jsonb_build_object('nonce_sha256', repeat('9', 64), 'nome', 'João da Silva Teste', 'cpf', '529.982.247-25',
         'qualidade', 'TITULAR', 'maior_idade', true, 'declaracao_aceita', true, 'declaracao_versao', 'S1_V1'));
  if r->>'status' <> 'confirmado' or (select ciencia_meio || '|' || ciencia_nivel from public.dfp_documentos where id = 't13_termo_mail') <> 'EMAIL_CONFIRMADO|S1' then raise exception 'FALHOU: confirmação por e-mail %', r; end if;
  raise notice 'ok: e-mail — origem do canal obrigatória, sem e-mail do município ou de servidor; canal de outro contribuinte eleva para N2; envio não é ciência; titular confirma com o próprio CPF';
end $$;
-- bloqueio após 5 CPFs errados (link do Termo com canal compartilhado exige N2, então usa preparar_termo)
do $$ declare r jsonb; i int; h text := repeat('f', 64);
  d jsonb := jsonb_build_object('nonce_sha256', repeat('8', 64), 'nome', 'João da Silva Teste', 'cpf', '123.456.789-09', 'qualidade', 'TITULAR', 'maior_idade', true,
               'declaracao_aceita', true, 'declaracao_versao', 'TERMO_V1');
begin
  perform public.dfp_srv_ciencia_eletronica(h, 'acessar_pdf', jsonb_build_object('nonce_sha256', repeat('8', 64)));
  r := public.dfp_srv_ciencia_eletronica(h, 'confirmar', d || '{"declaracao_versao": "S1_V1"}');
  if r->>'status' <> 'exige_assinatura_digital' then raise exception 'FALHOU: canal compartilhado aceitou S1 %', r; end if;
  for i in 1..5 loop r := public.dfp_srv_ciencia_eletronica(h, 'preparar_termo', d); end loop;
  if r->>'status' <> 'token_bloqueado' then raise exception 'FALHOU: 5 CPFs errados não bloquearam %', r; end if;
  r := public.dfp_srv_ciencia_eletronica(h, 'preparar_termo', d || '{"cpf": "529.982.247-25"}');
  if r->>'status' <> 'token_bloqueado' then raise exception 'FALHOU: link bloqueado aceitou CPF certo %', r; end if;
  if not exists (select 1 from public.dfp_entregas where documento_id = 't13_termo_bloq' and evento = 'TOKEN_BLOQUEADO') then raise exception 'FALHOU: evento de bloqueio'; end if;
  raise notice 'ok: 5 CPFs errados bloqueiam o link (registrado na trilha); depois nem o CPF certo confirma';
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_entrega_whatsapp('t13_int_wpp', '21988887777', '{}')$q$, 'origem do número');
do $$ declare r jsonb; begin
  r := public.dfp_entrega_whatsapp('t13_int_wpp', '(21) 98888-7777', '{"origem": "INFORMADO_PELO_SUJEITO", "referencia": "ficha de vistoria"}');
  if r->>'situacao' <> 'ENVIADO_ELETRONICO' or r ? 'ciencia_em' or r->>'nivel_exigido' <> 'N2' then raise exception 'FALHOU: WhatsApp %', r; end if;
  insert into e13 values ('tok_wpp', r->>'token');
  raise notice 'ok: WhatsApp — o envio nunca é ciência; a confirmação exige gov.br/ICP (N2)';
end $$;
reset role;
set role service_role;
do $$ declare r jsonb; h text := app.sha256_texto((select valor from e13 where chave = 'tok_wpp')); begin
  perform public.dfp_srv_ciencia_eletronica(h, 'acessar_pdf', jsonb_build_object('nonce_sha256', repeat('1', 64)));
  r := public.dfp_srv_ciencia_eletronica(h, 'confirmar', jsonb_build_object('nonce_sha256', repeat('1', 64), 'cpf', '529.982.247-25', 'nome', 'Maria Demonstracao Souza',
         'qualidade', 'REPRESENTANTE_LEGAL', 'maior_idade', true, 'declaracao_aceita', true, 'declaracao_versao', 'S1_V1'));
  if r->>'status' <> 'exige_assinatura_digital' then raise exception 'FALHOU: WhatsApp aceitou confirmação simples %', r; end if;
  r := public.dfp_srv_ciencias_tacitas(app.hoje('niteroi-rj') + 60);
  if not (r->>'desativada')::boolean or (select ciencia_em from public.dfp_documentos where id = 't13_int_wpp') is not null then raise exception 'FALHOU: tácita %', r; end if;
  r := public.dfp_srv_eletronico_sem_confirmacao(app.hoje('niteroi-rj') + 10);
  if (select entrega_situacao from public.dfp_documentos where id = 't13_int_wpp') <> 'ELETRONICO_SEM_CONFIRMACAO'
     or not exists (select 1 from public.dfp_entregas where documento_id = 't13_int_wpp' and evento = 'CONFIRMACAO_EXPIRADA')
     or (select ciencia_em from public.dfp_documentos where id = 't13_int_wpp') is not null then raise exception 'FALHOU: sem confirmação no prazo %', r; end if;
  raise notice 'ok: ciência tácita desativada; sem confirmação em 5 dias úteis → "eletrônico sem confirmação" (sem ciência; entregar pessoalmente ou por AR)';
end $$;
reset role;
select teste.deve_falhar($q$insert into public.dfp_ciencias (tenant_id, documento_id, meio, ocorrida_em, registrado_por, hash_sha256, nivel, regra_versao) values ('niteroi-rj', 't13_int_wpp', 'ELETRONICA_TACITA', current_date, 'x', 'x', 'S1', 'v')$q$, 'não vigente');
select teste.deve_falhar($q$insert into public.dfp_ciencias (tenant_id, documento_id, meio, ocorrida_em, registrado_por, hash_sha256) values ('niteroi-rj', 't13_int_wpp', 'PRESENCIAL', current_date, 'x', 'x')$q$, 'sem nível');

-- 11. Recusa → AR → edital (só a chefia autoriza e publica) -------------------------------------------------------------------------
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_entrega_recusa('t13_int_edital', 'EDITAL', 'Gerente recusou receber às 15h, identificado como Carlos')$q$, 'frustrado também o AR');
do $$ declare r jsonb; begin
  r := public.dfp_entrega_recusa('t13_int_edital', 'AR', 'Gerente recusou receber às 15h, identificado como Carlos', 'RECEBER');
  if r->>'situacao' <> 'AGUARDANDO_AR' or (select ciencia_em from public.dfp_documentos where id = 't13_int_edital') is not null then raise exception 'FALHOU: recusa %', r; end if;
end $$;
select teste.deve_falhar($q$select public.dfp_entrega_ar('t13_int_edital', 'POSTADO', jsonb_build_object('codigo_ar', 'JT123456780BR', 'data_postagem', app.hoje('niteroi-rj')))$q$, 'origem do endereço');
select teste.deve_falhar($q$select public.dfp_entrega_edital_autorizar('t13_int_edital', '{"fundamentacao": "Recusa pessoal e AR devolvido por ausência do destinatário"}')$q$, 'autorizado pela chefia');
do $$ declare r jsonb; begin
  perform public.dfp_entrega_ar('t13_int_edital', 'POSTADO', jsonb_build_object('codigo_ar', 'JT123456780BR', 'data_postagem', app.hoje('niteroi-rj'), 'endereco_origem', 'ATO'));
  r := public.dfp_entrega_ar('t13_int_edital', 'DEVOLVIDO', '{"motivo": "AUSENTE", "comprovante_path": "niteroi-rj/ciencia/ar13.jpg", "comprovante_sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}');
  if r->>'situacao' <> 'AGUARDANDO_EDITAL' or r->'edital'->>'base' <> 'AR_E_PESSOAL_FRUSTRADOS' then raise exception 'FALHOU: AR frustrado + recusa %', r; end if;
end $$;
select teste.deve_falhar($q$select public.dfp_entrega_edital('t13_int_edital', '{"edicao": "1", "pagina": "2", "data_publicacao": "2026-11-30"}')$q$, 'registrado pela chefia');
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.deve_falhar(format($q$select public.dfp_entrega_edital('t13_int_edital', '{"edicao": "1", "pagina": "2", "data_publicacao": "%s", "arquivo_path": "niteroi-rj/ciencia/do13.pdf", "arquivo_sha256": "%s"}')$q$, app.hoje('niteroi-rj'), repeat('b', 64)), 'autorizado antes');
select teste.deve_falhar($q$select public.dfp_entrega_edital_autorizar('t13_int_edital', '{"fundamentacao": "curta"}')$q$, 'fundamente');
do $$ declare r jsonb; v_pub date := app.hoje('niteroi-rj'); begin
  r := public.dfp_entrega_edital_autorizar('t13_int_edital', '{"fundamentacao": "Recusa pessoal registrada e AR devolvido por ausência; meios ordinários frustrados"}');
  if r->>'situacao' <> 'AGUARDANDO_EDITAL' then raise exception 'FALHOU: autorização %', r; end if;
  if not exists (select 1 from jsonb_array_elements(public.dfp_edital_extrato(null, null)) x where x->>'id' = 't13_int_edital' and x->>'documento' = '11.444.777/0001-61') then
    raise exception 'FALHOU: extrato do edital (CNPJ completo)'; end if;
  r := public.dfp_entrega_edital('t13_int_edital', jsonb_build_object('edicao', '4.321', 'pagina', '12', 'data_publicacao', v_pub,
         'arquivo_path', 'niteroi-rj/ciencia/do13.pdf', 'arquivo_sha256', repeat('b', 64)));
  if (r->>'ciencia_em')::date <> v_pub + 15 or r->>'nivel' <> 'EDITAL' or (r->>'prazo_inicio')::date <= v_pub + 15 then raise exception 'FALHOU: ciência por edital %', r; end if;
  raise notice 'ok: recusa → AR (origem do endereço) → devolvido ausente → chefia autoriza (pressupostos + fundamentação) → publica com a página do DO → ciência = publicação + 15 dias';
end $$;
reset role;

-- 12. Endereço incerto: diligências mínimas antes do edital ---------------------------------------------------------------------------
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ declare r jsonb; begin
  perform public.dfp_entrega_ar('t13_int_incerto', 'POSTADO', jsonb_build_object('codigo_ar', 'JT123456781BR', 'data_postagem', app.hoje('niteroi-rj'), 'endereco_origem', 'CNPJ_RECEITA'));
  r := public.dfp_entrega_ar('t13_int_incerto', 'DEVOLVIDO', '{"motivo": "MUDOU_SE", "comprovante_path": "niteroi-rj/ciencia/ar13.jpg", "comprovante_sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}');
  if r->>'situacao' <> 'PESQUISA_ENDERECO' then raise exception 'FALHOU: mudou-se %', r; end if;
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_entrega_edital_autorizar('t13_int_incerto', '{"fundamentacao": "Endereço incerto após devolução do AR por mudança"}')$q$, 'pressupostos do edital não atendidos');
reset role;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_entrega_tentativa('t13_int_incerto', '{"descricao": "Imóvel fechado, sem placa"}')$q$, 'foto do local');
do $$ declare r jsonb; begin
  perform public.dfp_entrega_diligencia('t13_int_incerto', '{"tipo": "CADASTRO_MOBILIARIO", "fonte": "Cadastro mobiliário municipal", "resultado": "Inscrição baixada; sem novo endereço"}');
  r := public.dfp_entrega_tentativa('t13_int_incerto', '{"descricao": "Imóvel fechado e com placa de aluga-se; vizinhos não sabem do responsável", "foto_path": "niteroi-rj/ciencia/foto13.jpg", "foto_sha256": "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc", "lat": -22.9, "lng": -43.1}');
  if not (r->'edital'->>'ok')::boolean or r->'edital'->>'base' <> 'ENDERECO_INCERTO' then raise exception 'FALHOU: diligências mínimas %', r; end if;
  raise notice 'ok: endereço incerto — AR devolvido (mudou-se) → pesquisa de endereço; edital só depois de 2 diligências (cadastro + tentativa com foto)';
end $$;

-- 13. AR: Mão Própria no Auto de PF; terceiro no domicílio; data mais tardia; sábado → prazo na segunda --------------------------
select teste.deve_falhar($q$select public.dfp_entrega_ar('t13_auto_pf', 'POSTADO', jsonb_build_object('codigo_ar', 'JT123456782BR', 'data_postagem', app.hoje('niteroi-rj'), 'endereco_origem', 'ATO'))$q$, 'Mão Própria');
do $$ declare r jsonb; v_h date := app.hoje('niteroi-rj'); v_sab date; begin
  perform public.dfp_entrega_ar('t13_auto_pf', 'POSTADO', jsonb_build_object('codigo_ar', 'JT123456782BR', 'data_postagem', v_h, 'endereco_origem', 'ATO', 'servico', 'AR_MAO_PROPRIA'));
  r := public.dfp_entrega_ar('t13_auto_pf', 'RECEBIDO', jsonb_build_object('data_ar', v_h, 'recebedor', 'Vizinho Recebedor', 'eh_titular', false,
         'comprovante_path', 'niteroi-rj/ciencia/ar13.jpg', 'comprovante_sha256', repeat('a', 64)));
  if (r->>'ciencia')::boolean or (select ciencia_em from public.dfp_documentos where id = 't13_auto_pf') is not null
     or not exists (select 1 from jsonb_array_elements(public.dfp_entrega_situacao('t13_auto_pf')->'eventos') x where x->>'evento' = 'AR_RECEBIDO_POR_TERCEIRO') then raise exception 'FALHOU: Mão Própria por terceiro %', r; end if;
  -- intimação de PF: terceiro no domicílio vale (Súmula 9 do CARF); vale a data mais tardia entre AR e rastreamento
  perform public.dfp_entrega_ar('t13_int_ar', 'POSTADO', jsonb_build_object('codigo_ar', 'JT123456783BR', 'data_postagem', v_h - 6, 'endereco_origem', 'ATO'));
  begin
    perform public.dfp_entrega_ar('t13_int_ar', 'RECEBIDO', jsonb_build_object('recebedor', 'Vizinho', 'eh_titular', false, 'comprovante_path', 'niteroi-rj/ciencia/ar13.jpg', 'comprovante_sha256', repeat('a', 64)));
    raise exception 'FALHOU: AR sem datas';
  exception when others then if sqlerrm not like '%sem data não se presume%' then raise; end if;
  end;
  r := public.dfp_entrega_ar('t13_int_ar', 'RECEBIDO', jsonb_build_object('data_ar', v_h - 4, 'data_rastreamento', v_h - 3, 'recebedor', 'Vizinho Recebedor', 'eh_titular', false,
         'comprovante_path', 'niteroi-rj/ciencia/ar13.jpg', 'comprovante_sha256', repeat('a', 64)));
  if (r->>'ciencia_em')::date <> v_h - 3 or r->>'qualidade' <> 'TERCEIRO_NO_DOMICILIO' then raise exception 'FALHOU: data mais tardia do AR %', r; end if;
  -- recebido num sábado: ciência no sábado, prazo começa na segunda
  v_sab := v_h - ((extract(isodow from v_h)::int + 1) % 7);
  perform public.dfp_entrega_ar('t13_int_sab', 'POSTADO', jsonb_build_object('codigo_ar', 'JT123456784BR', 'data_postagem', v_sab - 2, 'endereco_origem', 'ATO'));
  r := public.dfp_entrega_ar('t13_int_sab', 'RECEBIDO', jsonb_build_object('data_ar', v_sab, 'recebedor', 'João da Silva Teste', 'eh_titular', true,
         'comprovante_path', 'niteroi-rj/ciencia/ar13.jpg', 'comprovante_sha256', repeat('a', 64)));
  if (r->>'ciencia_em')::date <> v_sab or (r->>'prazo_inicio')::date <> v_sab + 2
     or (r->>'prazo_vencimento')::date <> (public.dfp_calcular_vencimento(10, v_sab + 1)->>'vencimento')::date then raise exception 'FALHOU: AR no sábado %', r; end if;
  raise notice 'ok: AR — Mão Própria no Auto de PF (terceiro não gera ciência); terceiro no domicílio na intimação; sem data não se presume; data mais tardia; sábado → prazo começa na segunda';
end $$;
reset role;
do $$ begin
  update public.tenants set settings = jsonb_set(settings, '{prazos,inicio_dia_util}', 'false') where slug = 'niteroi-rj';
  if app.prazo_inicio('niteroi-rj', '2026-11-28') <> '2026-11-29' then raise exception 'FALHOU: inicio_dia_util=false'; end if;
  update public.tenants set settings = jsonb_set(settings, '{prazos,inicio_dia_util}', 'true') where slug = 'niteroi-rj';
  if app.prazo_inicio('niteroi-rj', '2026-11-28') <> '2026-11-30' then raise exception 'FALHOU: inicio_dia_util=true'; end if;
  raise notice 'ok: início do prazo configurável (1º dia útil seguinte por padrão; ou o dia seguinte)';
end $$;

-- 14. AR devolvido "falecido": bloqueio e decisão da chefia --------------------------------------------------------------------------
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ declare r jsonb; begin
  perform public.dfp_entrega_ar('t13_int_falecido', 'POSTADO', jsonb_build_object('codigo_ar', 'JT123456785BR', 'data_postagem', app.hoje('niteroi-rj'), 'endereco_origem', 'ATO'));
  r := public.dfp_entrega_ar('t13_int_falecido', 'DEVOLVIDO', '{"motivo": "FALECIDO", "comprovante_path": "niteroi-rj/ciencia/ar13.jpg", "comprovante_sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}');
  if r->>'situacao' <> 'BLOQUEADO_CHEFIA' then raise exception 'FALHOU: falecido %', r; end if;
end $$;
select teste.deve_falhar($q$select public.dfp_entrega_recusa('t13_int_falecido', 'AR', 'Tentativa de nova entrega pelo fiscal')$q$, 'bloqueada');
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_entrega_decisao_chefia('t13_int_falecido', '{"decisao": "ARQUIVAR", "fundamentacao": "Sujeito passivo pessoa física falecido; a pena não passa da pessoa (CF, art. 5º, XLV)"}');
  if r->>'situacao' <> 'ARQUIVADO' or (select status_doc from public.dfp_documentos where id = 't13_int_falecido') <> 'CANCELADO' then raise exception 'FALHOU: arquivamento %', r; end if;
  raise notice 'ok: AR "falecido" bloqueia a entrega; só a chefia decide (arquivar com fundamentação)';
end $$;

-- 15. Renovação da ciência por vício formal; hipótese A recusada enquanto não renovada ----------------------------------------------
reset role;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ begin perform public.dfp_entrega_presencial('t13_int_renov', teste.via13('{"via_path": "niteroi-rj/ciencia/via13b.jpg"}')); end $$;
select teste.deve_falhar($q$select public.dfp_ciencia_abrir_renovacao('t13_int_renov', 'Via assinada ilegível, sem o nome do recebedor')$q$, 'aberta pela chefia');
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_ciencia_abrir_renovacao('t13_int_renov', 'curto')$q$, 'vício formal');
do $$ declare r jsonb; begin
  r := public.dfp_ciencia_abrir_renovacao('t13_int_renov', 'Via assinada ilegível, sem o nome legível do recebedor e sem a data');
  if r->>'situacao' <> 'CIENCIA_A_RENOVAR' then raise exception 'FALHOU: abrir renovação %', r; end if;
  if not exists (select 1 from (select public.dfp_ciencia_relatorio_nao_vigentes() r) q, jsonb_array_elements(q.r->'a_renovar') x where x->>'id' = 't13_int_renov') then
    raise exception 'FALHOU: relatório de ciências a renovar'; end if;
end $$;
reset role;
-- auto da hipótese A vinculado à intimação em renovação: recusado
update public.dfp_documentos set prazo_vencimento = prazo_vencimento where id = 't13_int_renov';
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_emitir_documento(teste.doc13('AUTO DE INFRAÇÃO', 't13_auto_a', '{"cnpj": "11.444.777/0001-61", "auto_hipotese": "A", "intimacao_vinculada_id": "t13_int_renov", "fundamento_autuacao_direta": ""}'))$q$, 'renove a ciência');
do $$ declare r jsonb; v_antiga uuid := (select ciencia_registro_id from public.dfp_documentos where id = 't13_int_renov'); begin
  r := public.dfp_entrega_presencial('t13_int_renov', teste.via13('{"via_path": "niteroi-rj/ciencia/via13.jpg"}'));
  if not (r->>'renovacao')::boolean or (select ciencia_anterior_registro_id from public.dfp_documentos where id = 't13_int_renov') <> v_antiga
     or (select entrega_situacao from public.dfp_documentos where id = 't13_int_renov') <> 'CIENTE' then raise exception 'FALHOU: renovação %', r; end if;
end $$;
reset role;
do $$ begin
  if (select count(*) from public.dfp_ciencias where documento_id = 't13_int_renov') <> 2
     or not exists (select 1 from public.dfp_ciencias c join public.dfp_documentos d on d.ciencia_registro_id = c.id
                     where d.id = 't13_int_renov' and c.renovacao and c.renova_registro_id = d.ciencia_anterior_registro_id) then raise exception 'FALHOU: trilha da renovação'; end if;
  raise notice 'ok: renovação por vício formal — só a chefia abre (motivo), hipótese A recusada enquanto isso, nova entrega grava nova ciência ligada à anterior (que permanece)';
end $$;
select teste.deve_falhar($q$update public.dfp_documentos set ciencia_em = ciencia_em - 1 where id = 't13_int_renov'$q$, 'gravação única');

-- 16. Comparecimento espontâneo (art. 26, §5º) pela chefia e pela defesa protocolada ---------------------------------------------------
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_ciencia_comparecimento('t13_auto_pf', '{"protocolo": "P-1", "data": "2026-11-30", "descricao": "Manifestação sobre o auto"}')$q$, 'citar o ato');
reset role;
select teste.modulo('contencioso', true);
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_contencioso_registrar('t13_auto_pf', 'DEF-2026-0013', app.hoje('niteroi-rj'));
  if (select ciencia_meio || '|' || ciencia_nivel from public.dfp_documentos where id = 't13_auto_pf') <> 'COMPARECIMENTO|COMPARECIMENTO' then
    raise exception 'FALHOU: defesa sem ciência = comparecimento espontâneo'; end if;
  raise notice 'ok: comparecimento espontâneo supre a intimação (só chefia, citando o ato); defesa protocolada no Auto sem ciência registra o comparecimento';
end $$;
reset role;

-- 17. Trilha encadeada e LGPD -----------------------------------------------------------------------------------------------------------
do $$ declare r record; v_ant text; n int := 0; begin
  for r in select * from public.dfp_entregas where documento_id = 't13_int_edital' order by registrado_em, id loop
    if r.hash_anterior is distinct from v_ant then raise exception 'FALHOU: cadeia de hashes da trilha'; end if;
    v_ant := r.hash_sha256; n := n + 1;
  end loop;
  if n < 5 or (select hash_anterior from public.dfp_ciencias where documento_id = 't13_int_edital') <> v_ant
     or (select regra_versao from public.dfp_ciencias where documento_id = 't13_int_edital') is null then raise exception 'FALHOU: ciência encadeada à trilha'; end if;
  if exists (select 1 from public.dfp_entregas e join public.dfp_documentos d on d.id = e.documento_id where d.id like 't13_%' and e.detalhes ? 'cpf') then
    raise exception 'FALHOU: CPF completo na trilha'; end if;
  if not exists (select 1 from public.dfp_entrega_pii p join public.dfp_entregas e on e.id = p.entrega_id where e.documento_id = 't13_int_pj' and p.doc_cifrado is not null) then
    raise exception 'FALHOU: PII cifrada'; end if;
  raise notice 'ok: trilha com hash encadeado por documento; ciência ligada ao último evento; CPF completo só cifrado';
end $$;
insert into e13 select 'ent_pj', e.id::text from public.dfp_entregas e where e.documento_id = 't13_int_pj' and e.evento = 'RECEBEDOR_IDENTIFICADO';
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select count(*) from public.dfp_entregas$q$, 'permission denied');
select teste.deve_falhar($q$select count(*) from public.dfp_entrega_pii$q$, 'permission denied');
select teste.deve_falhar($q$select count(*) from public.dfp_ciencias$q$, 'permission denied');
select teste.deve_falhar(format($q$select public.dfp_pii_ler('%s', 'conferência de assinatura em processo')$q$,
  (select valor from e13 where chave = 'ent_pj')), 'só para a chefia');
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_pii_ler((select valor::uuid from e13 where chave = 'ent_pj'), 'conferência de assinatura em processo de defesa');
  if r->>'documento' <> '52998224725' then raise exception 'FALHOU: leitura de PII %', r; end if;
end $$;
reset role;
do $$ begin
  if not exists (select 1 from public.dfp_auditoria where acao = 'PII_LIDA') then raise exception 'FALHOU: leitura de PII auditada'; end if;
  raise notice 'ok: LGPD — trilha, ciências e PII sem leitura direta; CPF completo só pela chefia, com motivo e auditoria';
end $$;

-- 18. Comprovante e validador público ---------------------------------------------------------------------------------------------------
set role service_role;
do $$ declare r jsonb; c jsonb; v_num text; v_cod text; begin
  select numero_doc, codigo_verificacao into v_num, v_cod from public.dfp_documentos where id = 't13_int_pj';
  c := public.dfp_srv_comprovante_dados(v_num, v_cod, 'niteroi-rj');
  if c->>'status' <> 'ok' or c->'ciencia'->>'nivel' <> 'M2' or not (c->'ciencia'->>'atende')::boolean or c::text like '%doc_hmac%'
     or c::text like '%52998224725%' or c->>'numero_comprovante' <> v_num || '/CC' then raise exception 'FALHOU: dados do comprovante %', left(c::text, 300); end if;
  r := public.dfp_srv_comprovante_registrar((c->>'ciencia_id')::uuid, 'niteroi-rj/ciencia/cc13.pdf', repeat('9', 64), 'CC_V1');
  r := public.dfp_srv_comprovante_registrar((c->>'ciencia_id')::uuid, 'niteroi-rj/ciencia/outro.pdf', repeat('8', 64), 'CC_V1');
  if r->>'sha256' <> repeat('9', 64) then raise exception 'FALHOU: comprovante gravado uma vez %', r; end if;
  r := public.dfp_validar_documento(v_num, v_cod, '10.9.9.9', 'niteroi-rj');
  if r->>'ciencia_nivel' <> 'M2' or r->>'ciencia_nivel_minimo' <> 'N2' or not (r->>'ciencia_atende')::boolean or r->>'recebedor_iniciais' <> 'M. D. S.'
     or r->>'comprovante_sha256' <> repeat('9', 64) or r::text like '%52998224725%' or r::text like '%Demonstracao%' then raise exception 'FALHOU: validador %', r; end if;
  raise notice 'ok: comprovante de ciência (dados só do banco, gravado uma vez) e validador público com nível × mínimo, qualidade e iniciais do recebedor';
end $$;
reset role;

-- 19. Assinatura do agente e transição ---------------------------------------------------------------------------------------------------
update public.dfp_tenants set demonstracao = false where id = 'niteroi-rj';
update public.tenants set settings = jsonb_set(jsonb_set(settings, '{ciencia,fundamento,ato_nivel_minimo}', '""'), '{ciencia,transicao_ate}', '"2000-01-01"') where slug = 'niteroi-rj';
set role service_role;
do $$ declare r jsonb; begin
  r := public.dfp_srv_registrar_assinatura('33333333-3333-3333-3333-333333333333', 't13_int_agente', 'niteroi-rj/f3/assinado13.pdf', repeat('2', 64), 'VALIDA_SEM_CADEIA',
         '{"assinaturas": [{"assinante": {"emissor": "AC SERPRO v5"}}]}', 'FISCAL A', now(), 'Q3');
  if (r->>'aceito')::boolean or r->>'motivo' <> 'cadeia_nao_conferida' then raise exception 'FALHOU: sem cadeia em produção %', r; end if;
  r := public.dfp_srv_registrar_assinatura('33333333-3333-3333-3333-333333333333', 't13_int_agente', 'niteroi-rj/f3/assinado13.pdf', repeat('2', 64), 'VALIDA',
         '{"assinaturas": [{"assinante": {"emissor": "AC Final do Governo Federal do Brasil v1"}}]}', 'FISCAL A', now(), 'A2');
  if (r->>'aceito')::boolean or r->>'motivo' <> 'govbr_sem_decreto_nivel_minimo' then raise exception 'FALHOU: gov.br do agente sem decreto %', r; end if;
  r := public.dfp_srv_registrar_assinatura('33333333-3333-3333-3333-333333333333', 't13_int_agente', 'niteroi-rj/f3/assinado13.pdf', repeat('2', 64), 'VALIDA',
         '{"assinaturas": [{"assinante": {"emissor": "AC SERPRO v5"}}]}', 'FISCAL A', now(), 'Q3');
  if not (r->>'aceito')::boolean then raise exception 'FALHOU: ICP sem decreto %', r; end if;
  raise notice 'ok: assinatura do agente — sem cadeia recusada em produção; gov.br sem decreto recusado após a transição; ICP-Brasil aceito';
end $$;
reset role;
update public.tenants set settings = jsonb_set(jsonb_set(settings, '{ciencia,fundamento,lei_posturas}', '""'), '{ciencia,transicao_ate}', '"2000-01-01"') where slug = 'niteroi-rj';
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_entrega_recusa('t13_int_agente', 'AR', 'Responsável recusou receber o documento às 9h')$q$, 'cadastre o fundamento legal da ciência');
reset role;
update public.tenants set settings = jsonb_set(settings, '{ciencia,transicao_ate}', to_jsonb(to_char(app.hoje('niteroi-rj') + 10, 'YYYY-MM-DD'))) where slug = 'niteroi-rj';
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_entrega_recusa('t13_int_agente', 'AR', 'Responsável recusou receber o documento às 9h');
  if r->>'situacao' <> 'AGUARDANDO_AR' then raise exception 'FALHOU: entrega na transição %', r; end if;
end $$;
reset role;
do $$ begin
  if not exists (select 1 from public.dfp_notificacoes where tipo = 'CONFIG_CIENCIA_PENDENTE') then raise exception 'FALHOU: aviso de configuração pendente'; end if;
  raise notice 'ok: transição — sem o artigo do Código de Posturas a entrega é bloqueada após o prazo; durante a transição segue com aviso à chefia';
end $$;
update public.dfp_tenants set demonstracao = true where id = 'niteroi-rj';
update public.tenants set settings = settings - 'ciencia' where slug = 'niteroi-rj';
