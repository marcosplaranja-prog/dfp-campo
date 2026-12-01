-- =====================================================================
-- Testes v2.12 — CONSULTA DE DOCUMENTOS FISCAIS (dfp_documentos_consulta)
-- Roda depois do 13 (usa os documentos e os usuários de Niterói já criados).
-- =====================================================================
\set ON_ERROR_STOP 1
\set uid_coord '22222222-2222-2222-2222-222222222222'
\set uid_fa    '33333333-3333-3333-3333-333333333333'
\set uid_fb    '44444444-4444-4444-4444-444444444444'
reset role;
select set_config('request.jwt.claim.sub', '', false);
-- um documento de OUTRO fiscal, para provar o alcance (fiscal só os próprios; chefia o município)
set session_replication_role = replica;
insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome, razao_social, cnpj,
                                   endereco, data_fato, emitido_em, payload)
values ('t14_outro_fiscal', 'niteroi-rj', 'NOTIFICAÇÃO', 2026, 9914, 'NOT-2026-9914', 'CONSULTA14', 'EMITIDO', 'u_fb', 'FISCAL B',
        'Padaria Ação & Pão_Teste', '11.444.777/0001-61', 'Avenida Quatorze, 14', current_date - 3, now() - interval '3 days', '{}')
on conflict (id) do nothing;
-- outro município: nunca aparece (isolamento por município)
insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome, razao_social, cnpj,
                                   endereco, data_fato, emitido_em, payload)
values ('t14_outro_municipio', 'manaus-am', 'INTIMAÇÃO', 2026, 9915, 'INT-2026-9915', 'CONSULTA15', 'EMITIDO', 'u_fa', 'FISCAL A',
        'Comércio Teste Treze de Manaus', '11.444.777/0001-61', 'Rua Treze, 13', current_date - 2, now() - interval '2 days', '{}')
on conflict (id) do nothing;
-- ciência a renovar com prazo antigo vencido: NÃO é "prazo vencido" (a ciência não vale)
insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome, razao_social, cnpj,
                                   endereco, data_fato, emitido_em, payload, assinatura_meio, entrega_situacao, ciencia_em, prazo_vencimento)
values ('t14_renovar', 'niteroi-rj', 'INTIMAÇÃO', 2026, 9916, 'INT-2026-9916', 'CONSULTA16', 'ASSINADO', 'u_fa', 'FISCAL A',
        'Oficina Renovação Teste', '', 'Rua Quinze, 15', current_date - 40, now() - interval '40 days', '{}', 'GOVBR', 'CIENCIA_A_RENOVAR',
        current_date - 35, current_date - 20)
on conflict (id) do nothing;
-- intimação CIENTE com prazo vencido de verdade (para o filtro não passar vazio)
insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome, razao_social, cnpj,
                                   endereco, data_fato, emitido_em, payload, assinatura_meio, entrega_situacao, ciencia_em, prazo_vencimento)
values ('t14_vencida', 'niteroi-rj', 'INTIMAÇÃO', 2026, 9917, 'INT-2026-9917', 'CONSULTA17', 'ASSINADO', 'u_fa', 'FISCAL A',
        'José Vencido da Silva', '', 'Rua Dezessete, 17', current_date - 30, now() - interval '30 days', '{}', 'GOVBR', 'CIENTE',
        current_date - 28, current_date - 5)
on conflict (id) do nothing;
-- documento lavrado em PAPEL registrado na ficha (talão manual)
insert into public.dfp_demandas (id, tenant_id, fiscal_id, razao_social, bairro, status, payload, created_at)
values ('t14_ficha_papel', 'niteroi-rj', 'u_fa', 'Quitanda Talão de Papel', 'Centro', 'Concluída',
        jsonb_build_object('intimado', true, 'intimadoNum', 'INT-P-0042/2026', 'endereco', 'Travessa do Papel, 42', 'data', (current_date - 3)::text), now() - interval '3 days')
on conflict (id) do nothing;
set session_replication_role = origin;

select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ declare r jsonb; n text; begin
  r := public.dfp_documentos_consulta('{}');
  if r->>'escopo' <> 'proprios' or exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'fiscal_id' <> 'u_fa') then
    raise exception 'FALHOU: fiscal vê documento de outro fiscal %', r->'itens'; end if;
  r := public.dfp_documentos_consulta('{"fiscal_id": "u_fb"}');
  if exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'fiscal_id' <> 'u_fa') then raise exception 'FALHOU: fiscal escolheu ver outro fiscal'; end if;
  if (r->'fiscais') <> '[]'::jsonb then raise exception 'FALHOU: lista de fiscais para o fiscal'; end if;
  raise notice 'ok: fiscal consulta só os próprios documentos (o filtro de fiscal é ignorado para ele)';
  -- número exato e parcial
  n := (select x->>'numero' from jsonb_array_elements(public.dfp_documentos_consulta('{"tipo": "INTIMAÇÃO"}')->'itens') x limit 1);
  r := public.dfp_documentos_consulta(jsonb_build_object('numero', lower(n)));
  if (r->>'total')::int <> 1 or r->'itens'->0->>'numero' <> n then raise exception 'FALHOU: busca por número % → %', n, r; end if;
  raise notice 'ok: busca pelo número do documento (sem diferenciar maiúsculas): %', n;
  -- sujeito passivo: nome sem acento, CPF completo (lista mascara), CNPJ parcial
  r := public.dfp_documentos_consulta('{"sujeito": "comercio TESTE treze"}');
  if (r->>'total')::int < 1 or exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'razao' not ilike '%treze%') then raise exception 'FALHOU: nome sem acento %', r; end if;
  r := public.dfp_documentos_consulta('{"sujeito": "529.982.247-25"}');
  if (r->>'total')::int < 1 or r::text ~ '529\.?982\.?247-?25' or r->'itens'->0->>'documento' <> '***.982.247-**' then raise exception 'FALHOU: CPF % ', r->'itens'->0; end if;
  raise notice 'ok: busca pelo sujeito passivo — nome sem acento e CPF (a lista mostra o CPF mascarado)';
  -- tipo, período no fuso do município, situação
  r := public.dfp_documentos_consulta('{"tipo": "AUTO DE INFRAÇÃO"}');
  if (r->>'total')::int < 1 or exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'tipo' <> 'AUTO DE INFRAÇÃO') then raise exception 'FALHOU: tipo'; end if;
  r := public.dfp_documentos_consulta(jsonb_build_object('de', app.hoje('niteroi-rj'), 'ate', app.hoje('niteroi-rj')));
  if exists (select 1 from jsonb_array_elements(r->'itens') x where (x->>'emitido_em')::date <> app.hoje('niteroi-rj')) then raise exception 'FALHOU: período (emissão)'; end if;
  r := public.dfp_documentos_consulta(jsonb_build_object('campo_data', 'fato', 'ate', app.hoje('niteroi-rj') - 30));
  if (r->>'total')::int < 1 or exists (select 1 from jsonb_array_elements(r->'itens') x where (x->>'data_fato')::date > app.hoje('niteroi-rj') - 30) then raise exception 'FALHOU: período (fato) %', r->>'total'; end if;
  r := public.dfp_documentos_consulta('{"situacao": "CANCELADO"}');
  if exists (select 1 from jsonb_array_elements(r->'itens') x where not (x->>'cancelado')::boolean) then raise exception 'FALHOU: situação cancelado'; end if;
  r := public.dfp_documentos_consulta('{"situacao": "CIENTE"}');
  if exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'entrega_situacao' <> 'CIENTE' or x->>'ciencia_em' is null) then raise exception 'FALHOU: situação ciente'; end if;
  raise notice 'ok: filtros por tipo, período (emissão no fuso do município ou data do fato) e situação (cancelado, ciente)';
  -- palavras fora de ordem e separadas; número em outros formatos
  r := public.dfp_documentos_consulta('{"sujeito": "treze comercio"}');
  if (r->>'total')::int < 1 or exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'razao' not ilike '%treze%') then raise exception 'FALHOU: palavras fora de ordem %', r->>'total'; end if;
  r := public.dfp_documentos_consulta('{"sujeito": "jose silva"}');
  if (r->>'total')::int <> 1 or r->'itens'->0->>'numero' <> 'INT-2026-9917' then raise exception 'FALHOU: palavras não contíguas %', r; end if;
  r := public.dfp_documentos_consulta('{"numero": "int 2026 9917"}');
  if (r->>'total')::int <> 1 then raise exception 'FALHOU: número com espaços %', r->>'total'; end if;
  r := public.dfp_documentos_consulta('{"numero": "9917"}');
  if not exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'numero' = 'INT-2026-9917') then raise exception 'FALHOU: número só com o sequencial'; end if;
  raise notice 'ok: sujeito passivo por palavras em qualquer ordem ("jose silva" acha "José Vencido da Silva"); número em vários formatos';
  -- prazo vencido só com ciência VIGENTE (ciência a renovar fica de fora); filtro não passa vazio
  r := public.dfp_documentos_consulta('{"situacao": "PRAZO_VENCIDO"}');
  if not exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'numero' = 'INT-2026-9917')
     or exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'numero' = 'INT-2026-9916' or x->>'entrega_situacao' <> 'CIENTE') then
    raise exception 'FALHOU: prazo vencido %', r->'itens'; end if;
  if (select (x->>'prazo_vencido')::boolean from jsonb_array_elements(public.dfp_documentos_consulta('{"numero": "INT-2026-9916"}')->'itens') x limit 1) then
    raise exception 'FALHOU: selo de prazo vencido em ciência a renovar'; end if;
  raise notice 'ok: "prazo vencido" exige ciência vigente e sem cumprimento (ciência a renovar fica de fora)';
  -- período não passa vazio
  r := public.dfp_documentos_consulta(jsonb_build_object('campo_data', 'fato', 'de', app.hoje('niteroi-rj') - 31, 'ate', app.hoje('niteroi-rj') - 29));
  if not exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'numero' = 'INT-2026-9917') then raise exception 'FALHOU: período pelo fato %', r->>'total'; end if;
  -- documento de PAPEL aparece (origem PAPEL), sem PDF; filtro de origem
  r := public.dfp_documentos_consulta('{"sujeito": "quitanda papel"}');
  if (r->>'total')::int <> 1 or r->'itens'->0->>'origem' <> 'PAPEL' or r->'itens'->0->>'numero' <> 'INT-P-0042/2026' or r->'itens'->0->>'pdf_path' is not null then
    raise exception 'FALHOU: documento de papel %', r; end if;
  r := public.dfp_documentos_consulta('{"origem": "APP", "sujeito": "quitanda"}');
  if (r->>'total')::int <> 0 then raise exception 'FALHOU: filtro de origem'; end if;
  raise notice 'ok: documentos lavrados em PAPEL (registrados na ficha) aparecem na consulta, com filtro de origem';
  -- isolamento entre municípios
  r := public.dfp_documentos_consulta('{"numero": "INT-2026-9915"}');
  if (r->>'total')::int <> 0 then raise exception 'FALHOU: documento de outro município apareceu'; end if;
  raise notice 'ok: documento de outro município nunca aparece';
  -- paginação e limites
  r := public.dfp_documentos_consulta('{"limite": "2", "offset": "1"}');
  if jsonb_array_length(r->'itens') > 2 or (r->>'offset')::int <> 1 then raise exception 'FALHOU: paginação'; end if;
  raise notice 'ok: paginação (limite/offset) com o total da busca';
end $$;
select teste.deve_falhar($q$select public.dfp_documentos_consulta('{"tipo": "QUALQUER"}')$q$, 'tipo de documento inválido');
select teste.deve_falhar($q$select public.dfp_documentos_consulta('{"de": "2026-12-10", "ate": "2026-12-01"}')$q$, 'data inicial');
reset role;

select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_documentos_consulta('{"sujeito": "acao & pao_"}');   -- "_" e "&" literais; acento ignorado
  if r->>'escopo' <> 'municipio' or (r->>'total')::int <> 1 or r->'itens'->0->>'numero' <> 'NOT-2026-9914' then raise exception 'FALHOU: chefia/curinga %', r; end if;
  r := public.dfp_documentos_consulta('{"sujeito": "_"}');
  if exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'razao' not like '%\_%' and x->>'endereco' not like '%\_%' and coalesce(x->>'inscricao', '') not like '%\_%') then
    raise exception 'FALHOU: "_" virou curinga'; end if;
  r := public.dfp_documentos_consulta('{"fiscal_id": "u_fb"}');
  if (r->>'total')::int < 1 or exists (select 1 from jsonb_array_elements(r->'itens') x where x->>'fiscal_id' <> 'u_fb') then raise exception 'FALHOU: filtro de fiscal da chefia'; end if;
  if not exists (select 1 from jsonb_array_elements(public.dfp_documentos_consulta('{}')->'fiscais') f where f->>'id' = 'u_fb') then raise exception 'FALHOU: lista de fiscais'; end if;
  raise notice 'ok: chefia consulta o município, filtra por fiscal e "_"/"%%" do texto não viram curinga';
end $$;
reset role;
select set_config('request.jwt.claim.sub', '', false);
