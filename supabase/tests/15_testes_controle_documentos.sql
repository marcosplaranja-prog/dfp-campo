-- =====================================================================
-- Testes v2.13 — CONTROLE DE DOCUMENTOS: aviso de documentos anteriores (mesmo alvo), detalhe, cobrança do auto,
-- próximas ações (fila puxada) e estatísticas gerenciais (com mapa de calor e resumo por fiscal).
-- Roda depois do 14 (usa os documentos e usuários de Niterói já criados).
-- =====================================================================
\set ON_ERROR_STOP 1
\set uid_coord '22222222-2222-2222-2222-222222222222'
\set uid_fa    '33333333-3333-3333-3333-333333333333'
\set uid_fb    '44444444-4444-4444-4444-444444444444'
reset role;
select set_config('request.jwt.claim.sub', '', false);
-- um auto do fiscal A ligado a uma ficha com GPS (vai para o mapa de calor)
set session_replication_role = replica;
insert into public.dfp_demandas (id, tenant_id, fiscal_id, razao_social, bairro, status, payload)
values ('t15_ficha_gps', 'niteroi-rj', 'u_fa', 'Bar Mapa Quente', 'Icaraí', 'Concluída', '{"lat": -22.9035, "lng": -43.11}')
on conflict (id) do nothing;
-- 2.14 (cobrança só de auto DEFINITIVO — juridico A5): o auto do controle tem assinatura validada, valor numérico na emissão e
-- prazo de defesa vencido há 28 dias (além da carência de protocolo de 10 dias úteis), sem defesa
insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome, razao_social, cnpj,
                                   inscricao, endereco, data_fato, emitido_em, payload, demanda_id, assinatura_meio, assinatura_status, entrega_situacao, ciencia_em,
                                   prazo_vencimento)
values ('t15_auto_mapa', 'niteroi-rj', 'AUTO DE INFRAÇÃO', 2026, 9920, 'AI-2026-9920', 'CONTROLE20', 'ASSINADO', 'u_fa', 'FISCAL A',
        'Bar Mapa Quente Ltda', '11.222.333/0001-81', '777.001-1', 'Rua do Mapa, 20 - Icaraí', current_date - 60, now() - interval '60 days',
        '{"multa": "Referência M10 — R$ 2.286,32 (tabela 2026)", "multa_valor": 2286.32, "baseLegal": "Art. 64 da Lei 2.624/2008"}', 't15_ficha_gps', 'GOVBR', 'VALIDA',
        'CIENTE', current_date - 58, current_date - 28)
on conflict (id) do nothing;
insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome, razao_social,
                                   endereco, data_fato, emitido_em, payload)
values ('t15_auto_rascunho', 'niteroi-rj', 'AUTO DE INFRAÇÃO', 2026, 9921, 'AI-2026-9921', 'CONTROLE21', 'RASCUNHO', 'u_fa', 'FISCAL A', 'Rascunho Teste',
        'Rua Rascunho, 1', current_date, now(), '{}')
on conflict (id) do nothing;
set session_replication_role = origin;
do $$ begin
  if app.endereco_chave('Rua 7 de Setembro, 100 - Centro') <> 'rua 7 de setembro 100' or app.endereco_chave('Av. Amaral Peixoto 500 sala 3') <> 'avenida amaral peixoto 500'
     or app.endereco_chave('R. do Mapa, nº 20, loja 2') <> 'rua do mapa 20' or app.endereco_chave('Rua 1, 23') <> 'rua 1 23' then
    raise exception 'FALHOU: chave do endereço'; end if;
  -- valor da multa: o número inteiro, com ou sem separador de milhar (antes "R$ 2286,32" virava 286,32)
  if app.valor_multa('R$ 2286,32') <> 2286.32 or app.valor_multa('Multa de R$ 1500,00') <> 1500 or app.valor_multa('R$ 12.345,67') <> 12345.67
     or app.valor_multa('Referência M10 — R$ 2.286,32 (tabela 2026)') <> 2286.32 or app.valor_multa('sem valor') is not null then
    raise exception 'FALHOU: valor da multa'; end if;
  -- texto gigante não trava a normalização (limite de tamanho antes das expressões regulares)
  if app.endereco_chave(repeat('rua 1 de ', 20000)) is null or length(app.razao_norm(repeat('a', 100000))) > 200 then raise exception 'FALHOU: limite'; end if;
  raise notice 'ok: chave do endereço, valor da multa sem perder dígitos e limite de tamanho nas normalizações';
end $$;

-- ------------------------------------------------------------------ fiscal A
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ declare r jsonb; begin
  -- aviso ao lavrar: mesmo CNPJ (com outra pontuação), mesma inscrição, mesmo endereço (com bairro), mesmo nome (sem "Ltda")
  r := public.dfp_documentos_mesmo_alvo('{"documento": "11222333000181"}');
  if not exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'numero' = 'AI-2026-9920' and x->'motivos' ? 'mesmo CNPJ') then raise exception 'FALHOU: mesmo CNPJ %', r; end if;
  r := public.dfp_documentos_mesmo_alvo('{"inscricao": "7770011"}');
  if not exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'numero' = 'AI-2026-9920' and x->'motivos' ? 'mesma inscrição') then raise exception 'FALHOU: mesma inscrição'; end if;
  r := public.dfp_documentos_mesmo_alvo('{"endereco": "Rua do Mapa, 20"}');
  if not exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'numero' = 'AI-2026-9920' and x->'motivos' ? 'mesmo endereço') then raise exception 'FALHOU: mesmo endereço'; end if;
  r := public.dfp_documentos_mesmo_alvo('{"endereco": "R. do Mapa, nº 20 - Centro"}');   -- outro bairro/abreviado: mesmo logradouro e número
  if not exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'numero' = 'AI-2026-9920' and x->'motivos' ? 'mesmo endereço') then raise exception 'FALHOU: mesmo endereço (chave) %', r; end if;
  r := public.dfp_documentos_mesmo_alvo('{"endereco": "Rua do Mapa, 200"}');
  if exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'numero' = 'AI-2026-9920') then raise exception 'FALHOU: número diferente não é o mesmo endereço'; end if;
  r := public.dfp_documentos_mesmo_alvo('{"endereco": "Rua do Mapa, 2"}');
  if exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'numero' = 'AI-2026-9920') then raise exception 'FALHOU: "Rua do Mapa, 2" não é "Rua do Mapa, 20"'; end if;
  r := public.dfp_documentos_mesmo_alvo('{"razao": "BAR MAPA QUENTE"}');
  if not exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'numero' = 'AI-2026-9920' and x->'motivos' ? 'mesmo nome') then raise exception 'FALHOU: mesmo nome'; end if;
  r := public.dfp_documentos_mesmo_alvo('{"razao": "ab", "endereco": "rua"}');
  if (r->>'total')::int <> 0 then raise exception 'FALHOU: busca curta demais devolveu documentos'; end if;
  raise notice 'ok: aviso ao lavrar acha documentos anteriores pelo CPF/CNPJ, inscrição, endereço (logradouro + número, sem bairro/complemento) e nome (sem "Ltda")';
  -- documento de OUTRO fiscal aparece no aviso, sem id e sem nome do contribuinte (só o mínimo)
  r := public.dfp_documentos_mesmo_alvo('{"razao": "Padaria Ação & Pão_Teste"}');
  if not exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'numero' = 'NOT-2026-9914' and x->>'id' is null and x->>'razao' is null and not (x->>'proprio')::boolean) then
    raise exception 'FALHOU: documento de outro fiscal no aviso %', r; end if;
  -- o endereço de documento de OUTRO fiscal não pode ser reconstruído digitando aos poucos (só casa o endereço inteiro)
  r := public.dfp_documentos_mesmo_alvo('{"endereco": "Avenida Quatorz"}');
  if exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'numero' = 'NOT-2026-9914') then raise exception 'FALHOU: prefixo do endereço vaza documento de outro fiscal'; end if;
  r := public.dfp_documentos_mesmo_alvo('{"endereco": "Avenida Quatorze, 14 - Centro"}');
  if not exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'numero' = 'NOT-2026-9914' and x->>'razao' is null) then raise exception 'FALHOU: endereço inteiro de outro fiscal %', r; end if;
  raise notice 'ok: aviso mostra documento de outro fiscal só com o mínimo (sem id e sem dados do contribuinte) e só pelo endereço inteiro (sem prefixo)';
  -- detalhe: próprio sim; de outro fiscal não
  r := public.dfp_documento_detalhe('t15_auto_mapa');
  if r->>'numero' <> 'AI-2026-9920' or (r->>'multa_valor')::numeric <> 2286.32 or (r->>'pode_registrar')::boolean or r->'cobranca' <> 'null'::jsonb then raise exception 'FALHOU: detalhe %', r; end if;
  raise notice 'ok: detalhe do próprio documento (linha do tempo, multa em reais, sem cobrança)';
end $$;
select teste.deve_falhar($q$select public.dfp_documento_detalhe('t14_outro_fiscal')$q$, 'documento não encontrado');
select teste.deve_falhar($q$select public.dfp_cobranca_registrar('t15_auto_mapa', '{"situacao": "PAGO"}')$q$, 'chefia');
select teste.deve_falhar($q$select public.dfp_documentos_estatisticas('{}')$q$, 'chefia');
select teste.deve_falhar($q$truncate public.dfp_auto_cobranca$q$, 'permission denied');
do $$ declare r jsonb; begin
  r := public.dfp_documentos_proximas_acoes();
  if exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'acao' not in ('ASSINAR', 'ENTREGAR', 'ACOMPANHAR', 'PRAZO_VENCIDO')) then raise exception 'FALHOU: ação desconhecida'; end if;
  if not exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'numero' = 'INT-2026-9917' and x->>'acao' = 'PRAZO_VENCIDO' and (x->>'atraso')::int = 5) then
    raise exception 'FALHOU: intimação vencida na fila %', r->'contagem'; end if;
  if exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'numero' in ('AI-2026-9920', 'INT-2026-9916') and x->>'acao' = 'PRAZO_VENCIDO') then raise exception 'FALHOU: falso prazo vencido'; end if;
  if not exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'numero' = 'INT-2026-9916' and x->>'acao' = 'ENTREGAR') then raise exception 'FALHOU: ciência a renovar deve voltar para entregar'; end if;
  if (r->>'total')::int <> jsonb_array_length(r->'itens') or (r->'contagem'->>'PRAZO_VENCIDO')::int < 1 then raise exception 'FALHOU: total/contagem da fila %', r->'contagem'; end if;
  if (r->'itens'->0->>'acao') <> 'PRAZO_VENCIDO' then raise exception 'FALHOU: urgência (prazo vencido primeiro)'; end if;
  raise notice 'ok: fila de próximas ações do fiscal (prazo vencido primeiro; ciência a renovar volta para "entregar")';
end $$;
reset role;

-- ------------------------------------------------------------------ chefia
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_documento_detalhe('t14_outro_fiscal');
  if r->>'numero' <> 'NOT-2026-9914' or not (r->>'pode_registrar')::boolean then raise exception 'FALHOU: chefia vê o detalhe de qualquer fiscal'; end if;
  -- cobrança do auto: só auto; processo obrigatório em dívida ativa; atualiza (upsert) e audita
  perform teste.deve_falhar($q$select public.dfp_cobranca_registrar('t14_outro_fiscal', '{"situacao": "PAGO"}')$q$, 'auto de infração');
  perform teste.deve_falhar($q$select public.dfp_cobranca_registrar('t15_auto_mapa', '{"situacao": "DIVIDA_ATIVA"}')$q$, 'processo');
  perform teste.deve_falhar($q$select public.dfp_cobranca_registrar('t15_auto_mapa', '{"situacao": "PAGO", "valor": "abc"}')$q$, 'valor inválido');
  perform teste.deve_falhar(format($q$select public.dfp_cobranca_registrar('t15_auto_mapa', %L)$q$, jsonb_build_object('situacao', 'PAGO', 'processo', repeat('9', 81))), 'texto longo demais');
  -- valor: número JSON (ponto decimal) e texto ("1.5", "2.286" = milhar, "2.286,32") — antes 2286.32 virava 228632
  perform public.dfp_cobranca_registrar('t15_auto_mapa', '{"situacao": "LANCADO", "processo": "LANC-2026/0099", "valor": 2286.32}');
  if (select valor from public.dfp_auto_cobranca where documento_id = 't15_auto_mapa') <> 2286.32 then raise exception 'FALHOU: valor JSON número'; end if;
  perform public.dfp_cobranca_registrar('t15_auto_mapa', '{"situacao": "LANCADO", "valor": "1.5"}');
  if (select valor from public.dfp_auto_cobranca where documento_id = 't15_auto_mapa') <> 1.5 then raise exception 'FALHOU: valor 1.5'; end if;
  perform public.dfp_cobranca_registrar('t15_auto_mapa', '{"situacao": "LANCADO", "valor": "2.286"}');
  if (select valor from public.dfp_auto_cobranca where documento_id = 't15_auto_mapa') <> 2286 then raise exception 'FALHOU: valor 2.286'; end if;
  perform public.dfp_cobranca_registrar('t15_auto_mapa', jsonb_build_object('situacao', 'DIVIDA_ATIVA', 'processo', 'PA-2026/0099', 'numero_cda', 'CDA 123',
    'valor', '2.286,32', 'observacao', 'Inscrito no livro 3', 'numero_inscricao', '2026/0099', 'data_inscricao', current_date - 1));
  if not exists (select 1 from public.dfp_auditoria a where a.acao = 'COBRANCA_ATUALIZADA' and a.entidade_id = 'AI-2026-9920' and a.detalhes->>'observacao' = 'Inscrito no livro 3') then
    raise exception 'FALHOU: auditoria com todos os campos'; end if;
  perform public.dfp_cobranca_registrar('t15_auto_mapa', '{"situacao": "PARCELADO", "processo": "PA-2026/0099", "valor": "2286,32"}');
  r := public.dfp_documento_detalhe('t15_auto_mapa');
  if r->'cobranca'->>'situacao' <> 'PARCELADO' or (r->'cobranca'->>'valor')::numeric <> 2286.32 or r->'cobranca'->>'numero_cda' is not null then raise exception 'FALHOU: cobrança %', r->'cobranca'; end if;
  if (select count(*) from public.dfp_auditoria a where a.acao = 'COBRANCA_ATUALIZADA' and a.entidade_id = 'AI-2026-9920') < 2 then raise exception 'FALHOU: auditoria da cobrança'; end if;
  -- auto em rascunho não recebe cobrança
  perform teste.deve_falhar($q$select public.dfp_cobranca_registrar('t15_auto_rascunho', '{"situacao": "PAGO"}')$q$, 'não emitido');
  raise notice 'ok: processo de cobrança vinculado ao auto (chefia), com validações (valor em qualquer formato, limites) e histórico completo na auditoria';
  -- consulta mostra a cobrança no item
  r := public.dfp_documentos_consulta('{"numero": "AI-2026-9920"}');
  if r->'itens'->0->>'cobranca' <> 'PARCELADO' then raise exception 'FALHOU: cobrança na consulta %', r; end if;
  -- estatísticas: tipos, situação, multas, mapa de calor e resumo por fiscal
  r := public.dfp_documentos_estatisticas('{}');
  if (r->>'total')::int < 5 or (r->'por_tipo'->>'AUTO DE INFRAÇÃO')::int < 1 or (r->'autos'->>'valor_total')::numeric < 2286.32 then raise exception 'FALHOU: estatísticas %', r->'por_tipo'; end if;
  if not exists (select 1 from jsonb_array_elements(r->'mapa') m where (m->>0)::numeric = -22.9035 and m->>2 = 'AUTO DE INFRAÇÃO') then raise exception 'FALHOU: mapa de calor %', r->'mapa'; end if;
  if not exists (select 1 from jsonb_array_elements(r->'fiscais') f where f->>'fiscal_id' = 'u_fa' and (f->>'total')::int >= 1 and (f->'por_tipo'->>'AUTO DE INFRAÇÃO')::int >= 1) then raise exception 'FALHOU: resumo por fiscal'; end if;
  if (r->'autos'->'cobranca'->'PARCELADO'->>'n')::int <> 1 then raise exception 'FALHOU: cobrança nas estatísticas'; end if;
  r := public.dfp_documentos_estatisticas('{"tipo": "AUTO DE INFRAÇÃO", "fiscal_id": "u_fa"}');
  if exists (select 1 from jsonb_object_keys(r->'por_tipo') k where k <> 'AUTO DE INFRAÇÃO') then raise exception 'FALHOU: filtro de tipo nas estatísticas'; end if;
  perform teste.deve_falhar($q$select public.dfp_documentos_estatisticas('{"de": "2026-12-10", "ate": "2026-01-01"}')$q$, 'data inicial');
  raise notice 'ok: estatísticas da chefia (tipos, situação, multas, cobrança, mapa de calor por tipo e resumo por fiscal)';
end $$;
reset role;
select set_config('request.jwt.claim.sub', '', false);
