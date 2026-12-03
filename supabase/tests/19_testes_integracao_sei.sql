-- =====================================================================
-- Testes 2.14 — C: INTEGRAÇÃO COM O SEI (SEI LESTE = SEI Municípios RJ, Leste Fluminense; Niterói = órgão NIT).
-- Roda depois do 17 (e do 18, se existir). Tudo numa ÚNICA transação desfeita no fim (o banco volta como estava).
-- O executor (agente/sei-direto) é simulado: puxa a fila (dfp_srv_fila_pull), confirma (ack) e devolve envelopes v2
-- (dfp_srv_integracao_retorno) — o caminho real das Edge Functions, sem a camada HTTP.
--   1. Numeração (presets, SEI_LESTE com a sigla do órgão, outro órgão recusado, e-CIGA legado, normalização, extração,
--      texto livre sem numeração, CPF mascarado)
--   2. Configuração (preset, sigla, hipóteses, andamentos) e isolamento na instância regional (órgão, serviço, chave)
--   3. MANUAL (S4): pacote (minimização §7.6/S3), número informado e validado, documento incluído à mão, checklist dos
--      andamentos, nada na fila
--   4. PULL: nada de escrita/leitura antes do contrato do WSDL (S1/E3); descoberta (contrato, unidades do órgão — D1/S13);
--      homologação; decisão de acesso para PJ (S3)
--   5. Envio §7.5: PF restrito + Informação Pessoal, PJ com hipótese própria, sem CPF/nome de PF/chave no payload; retorno
--      processo/documento registrados; andamento de ciência que esperava o processo; comprovante de ciência
--   6. Granularidade (D2): processo da demanda, número no ato, e-CIGA não serve, por_auto, somente_anexar (pendência +
--      INFORMAR_PROTOCOLO_SEI), por_fiscalizacao (o 2º documento espera o processo do 1º)
--   7. INCERTO (§7.9/S2): incluirDocumento reconciliado pelo executor; gerarProcedimento → marcador + protocolo informado;
--      rejeição → Regerar (E17) com a configuração corrigida; descarte
--   8. Andamentos: contencioso (+ envio à unidade julgadora), decisão, cobrança paga → conclusão só do processo exclusivo;
--      cancelamento em processo compartilhado não conclui
--   9. Estratégia G e retorno de assinatura (L-05): sigla do fiscal, B7, AUTENTICACAO não é autoria, outro assinante →
--      pendência, sem decreto → recusa, reaplicação; legado desligado com o v2
--  10. Verificação: processo inexistente, petição depois da ciência (J1), retorno antigo ignorado
--  11. Importação 1 clique (D7): consulta pelo número, resultado minimizado (sem CPF, sem PF), cache, limite, acesso
--  12. Pausa e catch-up, enviar_desde, rotina (expiração, lembrete do bloco, consultas)
--  13. Detalhe/pendências/RLS, isolamento entre municípios, legado sem conector v2, migração reaplicada 2x com dados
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
select auth_user_id as uid_sbx from public.dfp_servidores where id = 'u_sandbox_mplaranja' \gset
begin;

-- ------------------------------------------------------------------ 0. preparação (desfeita no fim)
create or replace function teste.verdade(p boolean, p_msg text) returns void language plpgsql as $$
begin
  if p is distinct from true then raise exception 'FALHOU: %', p_msg; end if;
  raise notice 'ok: %', p_msg;
end $$;
grant execute on function teste.verdade(boolean, text) to authenticated, service_role;
grant usage on schema teste to service_role;
grant execute on function teste.deve_falhar(text, text) to service_role;
create or replace function teste.mod19(p_slug text, p_key text, p_on boolean) returns void language sql security definer set search_path = '' as $$
  insert into public.tenant_feature_overrides (tenant_id, feature_key, enabled, reason)
  select t.id, p_key, p_on, 'teste 19 do SEI' from public.tenants t where t.slug = p_slug
  on conflict (tenant_id, feature_key) do update set enabled = excluded.enabled, expires_at = null $$;
select teste.mod19('niteroi-rj', k, true) from unnest(array['integracao_sei', 'campo_core', 'contencioso', 'api_webhooks']) k;
select teste.mod19('demo-teste', 'integracao_sei', true);
select teste.mod19('manaus-am', 'integracao_sei', false);
update public.dfp_conectores set ativo = false where sistema = 'SEI' and ativo;
update public.dfp_servidores set sei_sigla = null, sei_id_usuario = null where tenant_id = 'niteroi-rj';

-- envelope de retorno do executor
create or replace function teste.env19(p_evento text, p_doc text, p_resp uuid, p_dados jsonb, p_vext bigint default null) returns jsonb
language sql volatile set search_path = '' as $$
  select jsonb_strip_nulls(jsonb_build_object('versao', 2, 'evento_uuid', gen_random_uuid(), 'em_resposta_a', p_resp, 'evento', p_evento,
    'ocorrido_em', '2026-12-01T10:00:00-03:00', 'tenant_id', 'manaus-am',
    'entidade', case when p_doc is null then null else jsonb_build_object('tipo', 'documento', 'id', p_doc) end,
    'versao_externa', p_vext, 'dados', coalesce(p_dados, '{}'::jsonb))) $$;
-- o executor puxa e confirma o recebimento (ack ENTREGUE) de tudo o que veio
create or replace function teste.puxar19(p_con text) returns jsonb language plpgsql set search_path = '' as $$
declare v jsonb;
begin
  select coalesce(jsonb_agg(x), '[]'::jsonb) into v from public.dfp_srv_fila_pull(p_con, 100) x;
  if jsonb_array_length(v) > 0 then
    perform public.dfp_srv_fila_ack(p_con, (select jsonb_agg(jsonb_build_object('evento_uuid', e->>'evento_uuid', 'status', 'ENTREGUE')) from jsonb_array_elements(v) e));
  end if;
  return v;
end $$;
-- o executor devolve um retorno (envelope v2) ao DFP
create or replace function teste.ret19(p_con text, p_env jsonb) returns jsonb language sql set search_path = '' as $$
  select public.dfp_srv_integracao_retorno(p_con, p_env) $$;
-- uuid do último evento de saída do documento (ou da chave)
create or replace function teste.uuid19(p_doc text, p_evento text) returns uuid language sql stable set search_path = '' as $$
  select e.evento_uuid from public.dfp_eventos_saida e where e.entidade_id = p_doc and e.evento_tipo = p_evento order by e.id desc limit 1 $$;
create or replace function teste.ev19(p_doc text, p_evento text) returns public.dfp_eventos_saida language sql stable set search_path = '' as $$
  select e.* from public.dfp_eventos_saida e where e.entidade_id = p_doc and e.evento_tipo = p_evento order by e.id desc limit 1 $$;
-- assinatura ICP/gov.br aceita (como dfp_srv_registrar_assinatura grava)
create or replace function teste.assinar19(p_id text) returns void language sql set search_path = '' as $$
  update public.dfp_documentos set pdf_assinado_path = tenant_id || '/f19/' || numero_doc || '-assinado.pdf',
         hash_pdf_assinado_sha256 = encode(sha256(convert_to(id, 'UTF8')), 'hex'), assinatura_status = 'VALIDA', assinatura_meio = 'ICP',
         assinatura_assinante = 'FISCAL A', assinatura_data = now(), status_doc = 'ASSINADO', entrega_situacao = 'PRONTO_PARA_ENTREGA'
   where id = p_id $$;
-- configuração do conector SEI no agente (sem segredos)
create or replace function teste.cfg19() returns jsonb language sql immutable as $$ select '{
  "instancia_nome": "SEI LESTE (teste 19)", "instancia_operador": "ESTADO_RJ_SETD_PRODERJ",
  "url_ws": "https://sei-leste.exemplo.test/sei/ws/SeiWS.php", "url_wsdl": "https://sei-leste.exemplo.test/sei/controlador_ws.php?servico=sei",
  "orgao": {"sigla": "NIT", "id_orgao": "0"}, "servico": "DFP_NIT",
  "numeracao": {"preset": "SEI_LESTE", "legados": [{"sistema": "E_CIGA", "regex": "^\\d{10}/(\\d{4}|\\d{2})$", "exemplo": "9900007873/2026"}]},
  "unidade_geradora": {"id": "110000001", "sigla": "NIT/SMF/FIPO"},
  "unidades_destino": {"julgamento_1a": {"id": "110000002", "sigla": "NIT/SMF/JUR"}},
  "series": {"AUTO DE INFRAÇÃO": "501", "INTIMAÇÃO": "502", "NOTIFICAÇÃO": "503", "TERMO DE ORIENTAÇÃO": "504", "COMPROVANTE_CIENCIA": "505"},
  "tipos_procedimento": {"AUTO DE INFRAÇÃO": {"id": "100", "nome": "Fiscalização de Posturas: Auto de Infração"}, "INTIMAÇÃO": "101", "NOTIFICAÇÃO": "102", "TERMO DE ORIENTAÇÃO": "103"},
  "assuntos": [{"codigo": "01.02"}],
  "hipoteses": {"PF": {"id": "4", "nome": "Informação Pessoal (art. 31 da Lei 12.527/2011)"}},
  "granularidade_processo": {"*": "processo_da_demanda_ou_novo", "NOTIFICAÇÃO": "por_fiscalizacao", "TERMO DE ORIENTAÇÃO": "somente_anexar"}
}'::jsonb $$;
grant execute on all functions in schema teste to authenticated, service_role;

-- demandas e documentos de teste (sem gatilhos na carga; os gatilhos do SEI reagem às atualizações de cada etapa)
set session_replication_role = replica;
insert into public.dfp_demandas (id, tenant_id, numero_ficha, status, referencia_sei, razao_social, payload) values
  ('t19_dem_sei', 'niteroi-rj', 'T19-1', 'Cadastrada', 'Processo SEI nº NIT-050133/000500/2026 (Ouvidoria)', 'Demanda SEI Ltda', '{}'),
  ('t19_dem_eciga', 'niteroi-rj', 'T19-2', 'Cadastrada', '9900007873/2026', 'Demanda eCIGA Ltda', '{}'),
  ('t19_dem_fisc', 'niteroi-rj', 'T19-3', 'Cadastrada', 'Colab #19000', 'Fiscalização Um Ltda', '{}');
insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome, fiscal_matricula,
                                   razao_social, cnpj, inscricao, endereco, data_fato, emitido_em, payload, entrega_situacao, pdf_path, hash_pdf_sha256,
                                   sujeito_natureza, prazo_dias, demanda_id)
select x.id, x.t, x.tipo, 2026, x.seq, x.num, 'SEI19' || x.seq, 'EMITIDO', x.f, 'FISCAL', '1001', x.razao, x.doc, '', 'Rua do SEI, ' || x.seq,
       current_date - 10, now() - interval '10 days', x.payload::jsonb, 'AGUARDANDO_ASSINATURA', x.t || '/f19/' || x.num || '.pdf',
       encode(sha256(convert_to(x.id || '-original', 'UTF8')), 'hex'), x.nat, 30, x.dem
  from (values
    ('t19_m1', 'niteroi-rj', 'AUTO DE INFRAÇÃO', 1911, 'AI-2026-1911', 'u_fa', 'Manual Dezenove Ltda', '19000011000111', 'PJ', '{}', null),
    ('t19_m2', 'niteroi-rj', 'INTIMAÇÃO', 1912, 'INT-2026-1912', 'u_fa', 'Maria Pessoa Fisica', '52998224725', 'PF', '{}', null),
    ('t19_p0', 'niteroi-rj', 'AUTO DE INFRAÇÃO', 1920, 'AI-2026-1920', 'u_fa', 'Antes da Liberacao Ltda', '19000020000120', 'PJ', '{}', null),
    ('t19_p1', 'niteroi-rj', 'AUTO DE INFRAÇÃO', 1921, 'AI-2026-1921', 'u_fa', 'Jose Autuado Pessoa Fisica', '11144477735', 'PF', '{}', null),
    ('t19_p2', 'niteroi-rj', 'AUTO DE INFRAÇÃO', 1922, 'AI-2026-1922', 'u_fa', 'Bar Dezenove Ltda', '19000022000122', 'PJ', '{}', null),
    ('t19_d1', 'niteroi-rj', 'INTIMAÇÃO', 1931, 'INT-2026-1931', 'u_fa', 'Demanda SEI Ltda', '19000031000131', 'PJ', '{}', 't19_dem_sei'),
    ('t19_d2', 'niteroi-rj', 'AUTO DE INFRAÇÃO', 1932, 'AI-2026-1932', 'u_fa', 'Demanda eCIGA Ltda', '19000032000132', 'PJ', '{}', 't19_dem_eciga'),
    ('t19_d3', 'niteroi-rj', 'AUTO DE INFRAÇÃO', 1933, 'AI-2026-1933', 'u_fa', 'Processo no Ato Ltda', '19000033000133', 'PJ', '{"processo": "NIT-050133/000600/2026"}', null),
    ('t19_s1', 'niteroi-rj', 'TERMO DE ORIENTAÇÃO', 1941, 'TO-2026-1941', 'u_fa', 'Somente Anexar Ltda', '19000041000141', 'PJ', '{}', null),
    ('t19_f1', 'niteroi-rj', 'NOTIFICAÇÃO', 1951, 'NOT-2026-1951', 'u_fa', 'Fiscalização Um Ltda', '19000051000151', 'PJ', '{}', 't19_dem_fisc'),
    ('t19_f2', 'niteroi-rj', 'NOTIFICAÇÃO', 1952, 'NOT-2026-1952', 'u_fa', 'Fiscalização Um Ltda', '19000051000151', 'PJ', '{}', 't19_dem_fisc'),
    ('t19_r1', 'niteroi-rj', 'AUTO DE INFRAÇÃO', 1961, 'AI-2026-1961', 'u_fa', 'Rejeitado Ltda', '19000061000161', 'PJ', '{}', null),
    ('t19_g1', 'niteroi-rj', 'AUTO DE INFRAÇÃO', 1971, 'AI-2026-1971', 'u_fa', 'Bloco SEI Ltda', '19000071000171', 'PJ', '{"relato": "Mesas no passeio", "multa": "R$ 1.971,00"}', null),
    ('t19_c1', 'niteroi-rj', 'AUTO DE INFRAÇÃO', 1981, 'AI-2026-1981', 'u_fa', 'Catch-up Ltda', '19000081000181', 'PJ', '{}', null),
    ('t19_l1', 'niteroi-rj', 'AUTO DE INFRAÇÃO', 1991, 'AI-2026-1991', 'u_fa', 'Legado Ltda', '19000091000191', 'PJ', '{}', null),
    ('t19_l2', 'niteroi-rj', 'AUTO DE INFRAÇÃO', 1992, 'AI-2026-1992', 'u_fa', 'Legado Dois Ltda', '19000092000192', 'PJ', '{}', null),
    ('t19_v1', 'niteroi-rj', 'AUTO DE INFRAÇÃO', 1993, 'AI-2026-1993', 'u_fa', 'Sem Cadeia Ltda', '19000093000193', 'PJ', '{}', null),
    ('t19_x1', 'manaus-am', 'AUTO DE INFRAÇÃO', 1999, 'AI-2026-1999', 'm_fis', 'Manaus Ltda', '19000099000199', 'PJ', '{}', null)
  ) as x(id, t, tipo, seq, num, f, razao, doc, nat, payload, dem);
set session_replication_role = origin;

-- ------------------------------------------------------------------ 1. numeração (§7.12, D1)
do $$
declare r jsonb; n jsonb;
begin
  -- Niterói sem conector: a numeração vem do pacote do município (settings.sei_numeracao: SEI_LESTE + NIT + e-CIGA legado)
  n := app.sei_numeracao('niteroi-rj');
  perform teste.verdade(n->>'origem' = 'municipio' and n->>'preset' = 'SEI_LESTE' and n->>'orgao_sigla' = 'NIT'
    and n->>'regex' = '^NIT-\d{6}/\d{6}/\d{4}$' and n->>'exemplo' = 'NIT-050133/000334/2026',
    'Niterói (arquivo do município): preset SEI_LESTE com a sigla do órgão NIT, sem conector cadastrado');
  perform teste.verdade((select bool_and(p.exemplo ~ p.regex) from public.dfp_sei_presets p) and (select count(*) from public.dfp_sei_presets) >= 7
    and exists (select 1 from public.dfp_sei_presets where preset = 'SEI_LESTE' and nome = 'SEI LESTE — SEI Municípios RJ, Leste Fluminense'
                and operador = 'ESTADO_RJ_SETD_PRODERJ' and regex = '^[A-Z]{2,5}-\d{6}/\d{6}/\d{4}$')
    and exists (select 1 from public.dfp_sei_presets where preset = 'E_CIGA_NITEROI' and legado)
    and (select count(*) from public.dfp_sei_presets where preset in ('SEI_RJ_ESTADUAL', 'NUP', 'SAO_GONCALO', 'ITABORAI')) = 4,
    'presets: SEI_LESTE (D1), SEI Municípios RJ, SEI-RJ estadual, NUP, São Gonçalo, Itaboraí e e-CIGA (legado), cada exemplo confere com a sua regex');
  r := app.sei_numero_valido('niteroi-rj', 'Processo SEI nº NIT – 050133 / 000334 / 2026.');
  perform teste.verdade((r->>'valido')::boolean and not (r->>'legado')::boolean and r->>'normalizado' = 'NIT-050133/000334/2026' and r->>'sistema' = 'SEI',
    'número colado com prefixo, travessão e espaços é normalizado e aceito (NIT-050133/000334/2026)');
  r := app.sei_numero_valido('niteroi-rj', 'RSD-020115/001134/2026');
  perform teste.verdade(not (r->>'valido')::boolean and r->>'motivo' like '%outro órgão%RSD%NIT-%',
    'número de outro órgão da mesma instância (RSD) é recusado em Niterói (isolamento na instância regional)');
  r := app.sei_numero_valido('niteroi-rj', 'NIT-05013/000334/2026');
  perform teste.verdade(not (r->>'valido')::boolean and r->>'motivo' like '%NIT-050133/000334/2026%', 'formato errado recusado, com o exemplo da instância');
  r := app.sei_numero_valido('niteroi-rj', '9900081565/26');
  perform teste.verdade((r->>'valido')::boolean and (r->>'legado')::boolean and r->>'sistema' = 'E_CIGA', 'número do e-CIGA (legado de Niterói) é reconhecido como legado');
  perform teste.verdade(app.sei_normalizar('SEI-150018/000096/2026') = 'SEI-150018/000096/2026' and app.sei_normalizar('SEI nº 74.00210/2025-0') = '74.00210/2025-0'
    and app.sei_normalizar('Nº 0014.000060/2025-30') = '0014.000060/2025-30' and app.sei_normalizar('NOTIFICAÇÃO') = 'NOTIFICAÇÃO'
    and app.sei_normalizar('processo nº 00000.000000/0000-00;') = '00000.000000/0000-00',
    'normalização: "SEI-…" do SEI-RJ estadual preservado; prefixos "SEI nº", "Nº", "processo nº" removidos; palavras comuns intactas');
  r := app.sei_numero_valido('manaus-am', 'qualquer referência 123');
  perform teste.verdade((r->>'valido')::boolean and (r->>'livre')::boolean, 'município sem numeração do SEI: texto livre (compatibilidade)');
  perform teste.verdade(app.sei_extrair_numero('niteroi-rj', 'Processo SEI nº NIT-050133/000500/2026 (Ouvidoria)') = 'NIT-050133/000500/2026'
    and app.sei_extrair_numero('niteroi-rj', 'e-CIGA 9900007873/2026') is null and app.sei_extrair_numero('niteroi-rj', 'Colab #12345') is null
    and app.sei_extrair_numero('manaus-am', 'NIT-050133/000500/2026') is null,
    'extração do número SEI de texto livre (referência da demanda): nunca o legado, nunca sem numeração configurada');
  perform teste.verdade(app.sei_mascarar('CPF 529.982.247-25 e 52998224725; processo NIT-050133/000500/2026') !~ '529[.]?982'
    and app.sei_mascarar('CNPJ 19.000.011/0001-11') = 'CNPJ 19.000.011/0001-11', 'CPF mascarado em texto vindo do SEI (CNPJ e protocolo intactos)');
end $$;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_sei_validar_numero('nit-050133/000334/2026');
  perform teste.verdade((r->>'valido')::boolean and r->'numeracao'->>'preset' = 'SEI_LESTE' and r->'numeracao'->>'exemplo' = 'NIT-050133/000334/2026',
    'fiscal valida o número no app (Nova Demanda/importador) com o preset do município');
end $$;
reset role;

select set_config('request.jwt.claim.sub', :'uid_sbx', false);
set role authenticated;
do $$ begin
  perform teste.verdade((public.dfp_sei_validar_numero('NIT-050133/000334/2026')->>'valido')::boolean,
    'ambiente de testes (sandbox): o importador valida o número do SEI (só leitura)');
end $$;
select teste.deve_falhar($q$select public.dfp_sei_informar_processo('t19_m1', 'NIT-050133/000334/2026')$q$, 'sandbox');
reset role;

-- ------------------------------------------------------------------ 2. configuração e isolamento na instância regional
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t19_x", "sistema": "SEI", "modo": "MANUAL", "config": {"preset": "SEI_XYZ"}}')$q$, 'preset de numeração desconhecido');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t19_x", "sistema": "SEI", "modo": "MANUAL", "config": {"preset": "SEI_LESTE"}}')$q$, 'exige a sigla do órgão');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t19_x", "sistema": "SEI", "modo": "MANUAL", "config": {"preset": "NUP", "hipoteses": {"PX": "1"}}}')$q$, 'só PF e PJ');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t19_x", "sistema": "SEI", "modo": "MANUAL", "config": {"preset": "NUP", "andamentos": {"cobranca": ["FOO"]}}}')$q$, 'andamentos.cobranca');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t19_x", "sistema": "SEI", "modo": "MANUAL", "config": {"preset": "NUP", "servico": "com espaço"}}')$q$, 'servico');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector('{"id": "con_t19_x", "sistema": "SEI", "modo": "MANUAL", "config": {"preset": "E_CIGA_NITEROI"}}')$q$, 'sistema legado');
reset role;
-- outro município (demo-teste) já usa a instância com o órgão DMT, o serviço DFP_DMT e a sua chave
insert into public.dfp_conectores (id, tenant_id, tipo, nome, sistema, modo, ativo, config) values
  ('con_t19_demo', 'demo-teste', 'SEI', 'SEI LESTE (outro município)', 'SEI', 'MANUAL', true,
   '{"url_ws": "https://sei-leste.exemplo.test/sei/ws/SeiWS.php/", "orgao": {"sigla": "DMT"}, "servico": "DFP_DMT", "numeracao": {"preset": "SEI_LESTE"}}');
insert into public.dfp_conectores_segredos (conector_id, sei_chave_acesso) values ('con_t19_demo', 'chave-ficticia-demo-0001');
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector(jsonb_build_object('id', 'con_t19_x', 'sistema', 'SEI', 'modo', 'MANUAL', 'ativo', true,
  'config', teste.cfg19() || '{"orgao": {"sigla": "DMT"}}'))$q$, 'sigla do órgão DMT já é de outro município');
select teste.deve_falhar($q$select public.dfp_admin_salvar_conector(jsonb_build_object('id', 'con_t19_x', 'sistema', 'SEI', 'modo', 'MANUAL', 'ativo', true,
  'config', teste.cfg19() || '{"servico": "dfp_dmt"}'))$q$, 'já é usado por outro município');
reset role;

-- ------------------------------------------------------------------ 3. MANUAL (S4): produto completo
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_admin_salvar_conector(jsonb_build_object('id', 'con_t19_man', 'sistema', 'SEI', 'modo', 'MANUAL', 'nome', 'SEI LESTE — protocolo manual', 'ativo', true,
         'config', teste.cfg19() - 'url_ws' - 'url_wsdl'));
  perform teste.verdade((r->>'ativo')::boolean and r->>'modo' = 'MANUAL', 'modo MANUAL ativa com a numeração da instância (S4: produto do dia 1, sem agente)');
end $$;
reset role;
select teste.assinar19('t19_m1');
select teste.assinar19('t19_m2');
do $$ begin
  perform teste.verdade((select count(*) from public.dfp_sei_documentos where documento_id in ('t19_m1', 't19_m2') and papel = 'ATO' and modo = 'MANUAL'
                          and situacao = 'PENDENTE' and evento_saida_id is null) = 2
    and not exists (select 1 from public.dfp_eventos_saida where conector_id = 'con_t19_man'),
    'manual: ato assinado (ICP) fica aguardando o protocolo à mão — nada vai para a fila');
end $$;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ declare r jsonb; a jsonb; d jsonb; begin
  r := public.dfp_sei_pacote('t19_m1');
  a := r->'processo'->'abrir'; d := r->'documentos'->0;
  perform teste.verdade(r->'processo'->>'estado' = 'ABRIR' and a->>'especificacao' like 'Auto de Infração AI-2026-1911 — %' and a->>'especificacao' !~* 'manual dezenove'
    and a->'interessados' = '[{"nome": "Manual Dezenove Ltda"}]'::jsonb and a->>'observacao' = '[DFP tenant=niteroi-rj doc=t19_m1]'
    and a->>'tipo_procedimento_rotulo' = 'Fiscalização de Posturas: Auto de Infração',
    'pacote: abrir processo com especificação sem nome do autuado; interessado PJ só com a razão social (CNPJ só se configurado); marcador do DFP na observação');
  perform teste.verdade(d->'sei'->>'numero' = 'AI-2026-1911' and d->'sei'->>'tipo' = 'R' and d->'sei'->>'sin_bloqueado' = 'S'
    and d->'arquivo'->>'nome' = 'AI-2026-1911.pdf' and d->'arquivo'->>'path' = 'niteroi-rj/f19/AI-2026-1911-assinado.pdf'
    and d->'sei'->>'acesso_rotulo' = 'a definir' and (r->'avisos')::text like '%pessoa jurídica%S3%' and jsonb_array_length(r->'passos') >= 3,
    'pacote: documento externo (série, número, data, arquivo assinado, bloqueado) e aviso S3: acesso de PJ a definir (nunca "Informação Pessoal")');
  r := public.dfp_sei_pacote('t19_m2');
  d := r->'documentos'->0;
  perform teste.verdade(d->'sei'->>'nivel_acesso' = '1' and d->'sei'->>'id_hipotese_legal' = '4' and d->'sei'->>'acesso_rotulo' like 'Restrito — Informação Pessoal%'
    and r->'processo'->'abrir'->'interessados' = '[]'::jsonb and r::text !~ '52998224725' and r::text !~* 'maria pessoa',
    'pacote de pessoa física: restrito + Informação Pessoal; sem interessado, sem nome e sem CPF (§7.6, S3)');
end $$;
select teste.deve_falhar($q$select public.dfp_sei_informar_processo('t19_m1', 'RSD-050133/000001/2026')$q$, 'outro órgão');
select teste.deve_falhar($q$select public.dfp_sei_informar_processo('t19_m1', '9900007873/2026')$q$, 'sistema legado');
select teste.deve_falhar($q$select public.dfp_sei_informar_processo('t19_m1', 'NIT-0501/1')$q$, 'inválido');
select teste.deve_falhar($q$select public.dfp_sei_informar_processo('t19_m1', 'NIT-050133/000777/2026', '{"documento_formatado": "12A"}')$q$, 'só dígitos');
select teste.deve_falhar($q$select public.dfp_sei_consultar_processo('NIT-050133/000777/2026')$q$, 'exige o conector no agente');
select teste.deve_falhar($q$select public.dfp_sei_solicitar_assinatura('t19_g1')$q$, 'assine com gov.br ou ICP');
do $$ declare r jsonb; begin
  r := public.dfp_sei_informar_processo('t19_m1', 'Processo SEI nº NIT – 050133 / 000777 / 2026', '{"documento_formatado": "0001234"}');
  perform teste.verdade(r->>'protocolo' = 'NIT-050133/000777/2026' and (r->>'documento_confirmado')::boolean and r->>'verificacao' = 'MANUAL',
    'fiscal autor informa o processo (validado e normalizado) e o número do documento protocolado à mão');
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fb', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_sei_pacote('t19_m1')$q$, 'não encontrado');
select teste.deve_falhar($q$select public.dfp_sei_informar_processo('t19_m1', 'NIT-050133/000778/2026')$q$, 'não encontrado');
reset role;
do $$ begin
  perform teste.verdade(exists (select 1 from public.dfp_sei_documentos s join public.dfp_sei_processos p on p.id = s.processo_id
                                  where s.documento_id = 't19_m1' and s.situacao = 'INCLUIDO' and s.documento_formatado = '0001234' and p.origem = 'INFORMADO_MANUAL'
                                    and p.protocolo_formatado = 'NIT-050133/000777/2026')
    and exists (select 1 from public.dfp_integracao_vinculos v where v.documento_id = 't19_m1' and v.sistema = 'SEI' and v.chave_externa = '0001234'
                  and v.dados->>'protocolo_processo' = 'NIT-050133/000777/2026')
    and exists (select 1 from public.dfp_auditoria a where a.acao = 'SEI_PROCESSO_INFORMADO' and a.entidade_id = 't19_m1' and a.entidade_tipo = 'documento'),
    'manual: documento INCLUIDO no processo informado, vínculo SEI do documento e auditoria com o id do documento');
end $$;
select teste.dar_ciencia('t19_m1', current_date - 3) is not null;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ declare r jsonb; v_id bigint; v_txt text; begin
  r := public.dfp_sei_pendentes();
  select (x->>'comando_id')::bigint, x->>'texto' into v_id, v_txt from jsonb_array_elements(r) x where x->>'documento_id' = 't19_m1' and x->>'pendencia' = 'ANDAMENTO_MANUAL';
  perform teste.verdade(v_id is not null and v_txt like 'DFP Campo: ciência do autuado em %(pessoal)%AI-2026-1911%' and v_txt !~* 'manual dezenove'
    and exists (select 1 from jsonb_array_elements(r) x where x->>'documento_id' = 't19_m2' and x->>'pendencia' = 'PROTOCOLAR_NO_SEI')
    and (select count(*) from jsonb_array_elements(public.dfp_sei_pacote('t19_m1')->'passos') p where p #>> '{}' like '%Lance o andamento%ciência%') = 1,
    'manual: a ciência vira item do checklist (andamento a lançar à mão) e aparece nas pendências do fiscal e no pacote');
  perform set_config('teste.cmd_manual', v_id::text, false);
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fb', false);
set role authenticated;
select teste.deve_falhar(format('select public.dfp_sei_manual_concluir(%s)', current_setting('teste.cmd_manual')), 'não encontrado');
reset role;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ begin
  perform public.dfp_sei_manual_concluir(current_setting('teste.cmd_manual')::bigint, 'lançado no SEI às 10h');
  perform teste.deve_falhar(format('select public.dfp_sei_manual_concluir(%s)', current_setting('teste.cmd_manual')), 'só itens do protocolo manual');
end $$;
reset role;
do $$ begin
  perform teste.verdade((select situacao from public.dfp_sei_comandos where id = current_setting('teste.cmd_manual')::bigint) = 'CONCLUIDO_MANUAL'
    and exists (select 1 from public.dfp_auditoria where acao = 'SEI_ITEM_MANUAL_CONCLUIDO' and entidade_id = 't19_m1')
    and not exists (select 1 from public.dfp_eventos_saida where conector_id = 'con_t19_man'),
    'manual: item marcado como feito (auditado); o modo manual nunca enfileira nada para executor algum');
end $$;
update public.dfp_conectores set ativo = false where id = 'con_t19_man';

-- ------------------------------------------------------------------ 4. PULL: liberação (S1, D1, S3, E3)
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_admin_salvar_conector(jsonb_build_object('id', 'con_t19_sei', 'sistema', 'SEI', 'modo', 'PULL', 'nome', 'SEI LESTE (agente)', 'config', teste.cfg19()));
  perform public.dfp_admin_rotacionar_segredo('con_t19_sei');
  r := public.dfp_admin_salvar_conector('{"id": "con_t19_sei", "ativo": true}');
  perform teste.verdade((r->>'ativo')::boolean and (r->'bloqueios_operacao')::text like '%WSDL%', 'conector no agente ativa (leitura/descoberta) com a escrita bloqueada até o teste de contrato (S1)');
  perform teste.deve_falhar($q$select public.dfp_admin_salvar_chave_sei('con_t19_sei', 'chave-ficticia-demo-0001')$q$, 'já é usada por outro município');
  r := public.dfp_admin_salvar_chave_sei('con_t19_sei', 'chave-ficticia-nit-0001');
end $$;
reset role;
select teste.assinar19('t19_p0');
-- (o teste roda numa transação só: now() é o mesmo o tempo todo; a assinatura deste ato fica 1 h antes da homologação)
set session_replication_role = replica;
update public.dfp_documentos set assinatura_data = now() - interval '1 hour' where id = 't19_p0';
set session_replication_role = origin;
do $$ declare c public.dfp_conectores; begin
  select * into c from public.dfp_conectores where id = 'con_t19_sei';
  perform teste.verdade(not app.sei_leitura_liberada(c) and not app.sei_escrita_liberada(c)
    and not exists (select 1 from public.dfp_sei_documentos where documento_id = 't19_p0')
    and not exists (select 1 from public.dfp_eventos_saida where conector_id = 'con_t19_sei'),
    'antes do contrato do WSDL: ato assinado não vai ao SEI (nem fica na fila) — E3/S1');
end $$;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_sei_consultar_processo('NIT-050133/000777/2026')$q$, 'não está liberado para consulta');
reset role;
-- descoberta com o WSDL divergente (S08): contrato não verificado, pendência, homologação recusada
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select (public.dfp_admin_solicitar_diagnostico('con_t19_sei')->>'status') = 'PENDENTE';
reset role;
do $$ declare v jsonb; r jsonb; begin
  v := teste.puxar19('con_t19_sei');
  perform teste.verdade(jsonb_array_length(v) = 1 and v->0->>'evento' = 'sei.descoberta_solicitada', 'Testar e descobrir chega ao agente (leitura liberada antes do contrato)');
  r := teste.ret19('con_t19_sei', teste.env19('sei.descoberta', null, (v->0->>'evento_uuid')::uuid, jsonb_build_object('contrato_ok', false, 'wsdl_sha256', repeat('d', 64),
         'divergencias', jsonb_build_array('incluirDocumento: parte IdUnidade fora de ordem'), 'versao_sei', '5.0.6')));
end $$;
do $$ declare c public.dfp_conectores; begin
  select * into c from public.dfp_conectores where id = 'con_t19_sei';
  perform teste.verdade(not (c.config ? 'contrato_wsdl_sha256') and not app.sei_leitura_liberada(c)
    and exists (select 1 from public.dfp_integracao_pendencias p where p.conector_id = c.id and p.tipo = 'CONFIG_INVALIDA' and p.status = 'ABERTA'
                  and p.codigo = 'SEI_CONTRATO_DIVERGENTE' and p.mensagem like '%WSDL da instância diverge%IdUnidade%'),
    'WSDL da instância com partes fora de ordem (S08): contrato não verificado, leitura e escrita bloqueadas, pendência com a divergência');
end $$;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_homologar_conector('con_t19_sei', '{"referencia": "Ata 19/2026", "data": "2026-11-30", "participantes": "SMF, PGM, TI"}')$q$, 'teste de contrato');
select (public.dfp_admin_solicitar_diagnostico('con_t19_sei')->>'status') = 'PENDENTE';
reset role;
do $$ declare v jsonb; c public.dfp_conectores; begin
  v := teste.puxar19('con_t19_sei');
  perform teste.ret19('con_t19_sei', teste.env19('sei.descoberta', null, (v->0->>'evento_uuid')::uuid, jsonb_build_object('contrato_ok', true, 'wsdl_sha256', repeat('e', 64),
    'versao_sei', '5.0.6', 'unidades', jsonb_build_array(
        jsonb_build_object('id', '110000001', 'sigla', 'NIT/SMF/FIPO', 'descricao', 'Fiscalização de Posturas'),
        jsonb_build_object('id', '110000002', 'sigla', 'NIT/SMF/JUR', 'descricao', 'Julgamento de 1ª instância'),
        jsonb_build_object('id', '220000001', 'sigla', 'RSD/SEMFAZ', 'descricao', 'Fazenda de outro município')),
    'tipos_procedimento', jsonb_build_array(jsonb_build_object('id', '100', 'nome', 'Fiscalização de Posturas: Auto de Infração')),
    'series', jsonb_build_array(jsonb_build_object('id', '501', 'nome', 'Auto de Infração')),
    'hipoteses_legais', jsonb_build_array(jsonb_build_object('id', '4', 'nome', 'Informação Pessoal'), jsonb_build_object('id', '18', 'nome', 'Situação Econômico-Financeira')),
    'feriados', jsonb_build_array(jsonb_build_object('data', to_char(current_date + 40, 'DD/MM/YYYY'), 'descricao', 'Feriado municipal fictício'),
                                  jsonb_build_object('data', to_char(current_date - 40, 'DD/MM/YYYY'), 'descricao', 'Feriado passado')),
    'usuarios', jsonb_build_array(jsonb_build_object('id', '9001', 'sigla', 'fiscal.a', 'nome', 'Fiscal A')))));
  select * into c from public.dfp_conectores where id = 'con_t19_sei';
  perform teste.verdade(c.config->>'contrato_wsdl_sha256' = repeat('e', 64) and c.config->>'versao_sei' = '5.0.6' and app.sei_leitura_liberada(c)
    and not app.sei_escrita_liberada(c)
    and not exists (select 1 from public.dfp_integracao_pendencias p where p.conector_id = c.id and p.tipo = 'CONFIG_INVALIDA' and p.status = 'ABERTA'),
    'contrato do WSDL verificado: leitura liberada; escrita ainda depende da homologação e da decisão de acesso de PJ');
end $$;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_admin_sei_descoberta('con_t19_sei');
  perform teste.verdade(jsonb_array_length(r->'unidades_do_orgao') = 2 and (r->>'outras_unidades')::integer = 1 and r::text !~ 'RSD/SEMFAZ'
    and (r->'unidades_do_orgao')::text like '%110000001%' and (r->'bloqueios_escrita')::text like '%homologação%' and (r->'bloqueios_escrita')::text like '%pessoa jurídica%'
    and (r->>'leitura_liberada')::boolean and jsonb_array_length(r->'feriados') = 2,
    'descoberta: só as unidades do órgão NIT são oferecidas (S13; a de outro município nem aparece) e as travas restantes são listadas');
  r := public.dfp_admin_sei_importar_feriados('con_t19_sei');
  perform set_config('teste.feriados', r::text, false);
end $$;
select teste.deve_falhar($q$select public.dfp_admin_servidor_sei('u_fb', 'x y')$q$, 'sigla do SEI inválida');
reset role;
do $$ begin
  perform teste.verdade((current_setting('teste.feriados')::jsonb->>'incluidos')::integer = 1
    and (select (settings->'prazos'->'feriados') ? to_char(current_date + 40, 'YYYY-MM-DD') from public.tenants where slug = 'niteroi-rj')
    and not (select (settings->'prazos'->'feriados') ? to_char(current_date - 40, 'YYYY-MM-DD') from public.tenants where slug = 'niteroi-rj')
    and exists (select 1 from public.dfp_auditoria where acao = 'PRAZOS_FERIADOS_IMPORTADOS_SEI' and entidade_id = 'con_t19_sei'),
    'feriados futuros do órgão (listarFeriados) entram no calendário de prazos do município por ação do admin (auditada)');
end $$;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_sei_descoberta('con_t19_sei')$q$, 'apenas administradores');
select teste.deve_falhar($q$select public.dfp_admin_servidor_sei('u_fa', 'fiscal.a')$q$, 'apenas administradores');
reset role;
-- unidade de outro órgão (D1) bloqueia a escrita
update public.dfp_conectores set config = jsonb_set(config, '{unidade_geradora}', '{"id": "220000001"}') where id = 'con_t19_sei';
do $$ declare c public.dfp_conectores; begin
  select * into c from public.dfp_conectores where id = 'con_t19_sei';
  perform teste.verdade(array_to_string(app.sei_conferir_config(c), '|') like '%unidade geradora 220000001 não pertence ao órgão NIT%',
    'unidade geradora de outro órgão da instância bloqueia a gravação (D1: unidades conferidas contra listarUnidades + sigla)');
end $$;
update public.dfp_conectores set config = jsonb_set(config, '{unidade_geradora}', '{"id": "110000001", "sigla": "NIT/SMF/FIPO"}') where id = 'con_t19_sei';
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select (public.dfp_admin_homologar_conector('con_t19_sei', '{"referencia": "Ata 19/2026", "data": "2026-11-30", "participantes": "SMF, PGM, Controladoria, TI"}')->>'homologado')::boolean;
reset role;
do $$ declare c public.dfp_conectores; begin
  select * into c from public.dfp_conectores where id = 'con_t19_sei';
  perform teste.verdade(app.integracao_liberado_escrita(c.id) and not app.sei_escrita_liberada(c)
    and array_to_string(app.sei_conferir_config(c), '|') like '%pessoa jurídica%S3%',
    'homologado, mas sem decisão de acesso para PJ a gravação continua bloqueada (S3: "Informação Pessoal" não serve a todo auto)');
end $$;
-- o bloqueio é do CONECTOR (conservador, como diz o cabeçalho da migração C): sem a decisão de PJ nem o ato de PESSOA FÍSICA vai ao
-- SEI, embora a hipótese "Informação Pessoal" já esteja configurada (teste de fixação: comportamento mantido de propósito)
do $$ declare c public.dfp_conectores; v_evento boolean; v_sd boolean; begin
  select * into c from public.dfp_conectores where id = 'con_t19_sei';
  begin
    perform teste.assinar19('t19_p1');   -- auto de PF (CPF), assinado com o conector homologado
    v_evento := exists (select 1 from public.dfp_eventos_saida where conector_id = 'con_t19_sei' and entidade_id = 't19_p1');
    v_sd := exists (select 1 from public.dfp_sei_documentos where documento_id = 't19_p1');
    raise exception using errcode = 'P0099', message = 'desfaz a assinatura (o envio do t19_p1 é testado na seção 5)';
  exception when sqlstate 'P0099' then null;
  end;
  perform teste.verdade(app.sei_cfg_id(c.config->'hipoteses'->'PF') is not null and app.sei_cfg_id(c.config->'hipoteses'->'PJ') is null
    and cardinality(app.sei_conferir_config(c)) = 1 and not v_evento and not v_sd,
    'S3 conservador: sem a decisão de acesso para PJ TODA a escrita automática fica bloqueada — o ato de pessoa física (hipótese PF já definida) também não vai ao SEI');
end $$;
-- pedido do app: falha interna ao preparar o envio ao SEI vira pendência em linguagem do usuário; o erro cru do banco e o SQLSTATE
-- ficam só no detalhe (suporte). A troca de app.sei_sincronizar é desfeita junto com a subtransação.
do $$ declare v_msg text; v_det jsonb; v_msg2 text; begin
  begin
    execute $f$create or replace function app.sei_sincronizar(p_documento_id text) returns integer language plpgsql security definer set search_path = ''
               as $b$ begin return 1 / 0; end $b$ $f$;
    perform app.sei_sincronizar_seguro('t19_p2');
    select mensagem, detalhe into v_msg, v_det from public.dfp_integracao_pendencias
     where documento_id = 't19_p2' and tipo = 'CONFIG_INVALIDA' and codigo = 'SEI_SINCRONIZACAO' and status = 'ABERTA';
    execute $f$create or replace function app.sei_sincronizar(p_documento_id text) returns integer language plpgsql security definer set search_path = ''
               as $b$ begin raise exception 'DFP: série do SEI não configurada para o tipo do documento (series)' using errcode = '22023'; end $b$ $f$;
    perform app.sei_sincronizar_seguro('t19_p2');
    select mensagem into v_msg2 from public.dfp_integracao_pendencias
     where documento_id = 't19_p2' and tipo = 'CONFIG_INVALIDA' and codigo = 'SEI_SINCRONIZACAO' and status = 'ABERTA';
    raise exception using errcode = 'P0099', message = 'desfaz';
  exception when sqlstate 'P0099' then null;
  end;
  perform teste.verdade(v_msg = 'Não foi possível preparar o envio do AI-2026-1922 ao SEI: erro interno do DFP — o suporte vê o detalhe técnico desta pendência'
    and v_det->>'sqlstate' = '22012' and v_det->>'tecnico' like '%division by zero%'
    and v_msg2 = 'Não foi possível preparar o envio do AI-2026-1922 ao SEI: série do SEI não configurada para o tipo do documento (series)',
    'pedido do app: falha ao preparar o envio ao SEI em linguagem do usuário (erro interno do banco só no detalhe técnico, com o SQLSTATE)');
end $$;
update public.dfp_conectores set config = config || '{"hipoteses": {"PF": {"id": "4", "nome": "Informação Pessoal (art. 31 da Lei 12.527/2011)"}, "PJ": {"id": "18", "nome": "Documento preparatório"}}}' where id = 'con_t19_sei';
do $$ declare c public.dfp_conectores; begin
  select * into c from public.dfp_conectores where id = 'con_t19_sei';
  perform teste.verdade(app.sei_escrita_liberada(c) and not exists (select 1 from public.dfp_sei_documentos where documento_id = 't19_p0'),
    'com a hipótese de PJ definida a gravação é liberada; o ato assinado antes da homologação não é enviado sozinho');
end $$;

-- ------------------------------------------------------------------ 5. envio (§7.5) e retorno
select teste.assinar19('t19_p1');
select teste.assinar19('t19_p2');
do $$ declare e1 public.dfp_eventos_saida; e2 public.dfp_eventos_saida; begin
  e1 := teste.ev19('t19_p1', 'sei.documento_registrar'); e2 := teste.ev19('t19_p2', 'sei.documento_registrar');
  perform teste.verdade(e1.id is not null and e1.status = 'PENDENTE' and e1.chave_idempotencia = 'niteroi-rj:t19_p1:sei.documento_registrar:'
      || left(encode(sha256(convert_to('t19_p1', 'UTF8')), 'hex'), 16)
    and e1.payload->'processo'->>'protocolo' is null and e1.payload->'processo'->'abrir'->>'id_tipo_procedimento' = '100'
    and e1.payload->'processo'->'abrir'->'interessados' = '[]'::jsonb and e1.payload->'sei'->>'nivel_acesso' = '1' and e1.payload->'sei'->>'id_hipotese_legal' = '4'
    and e1.payload->'arquivo'->>'sha256' = encode(sha256(convert_to('t19_p1', 'UTF8')), 'hex') and e1.payload->>'tipo_sei' = 'R'
    and e1.payload->'sei'->>'id_unidade' = '110000001' and e1.payload->'sei'->>'id_serie' = '501' and e1.payload->'sei'->>'sin_bloqueado' = 'S'
    and e1.payload::text !~ '11144477735' and e1.payload::text !~* 'jose autuado' and e1.payload::text !~ 'chave-ficticia'
    and e1.payload::text !~* '(whatsapp|email|endereco|domicilio)',
    'auto de pessoa física: gerarProcedimento com documento externo, restrito + Informação Pessoal; sem CPF, sem nome, sem contatos e sem a chave do SEI (§7.6)');
  perform teste.verdade(e2.payload->'sei'->>'nivel_acesso' = '1' and e2.payload->'sei'->>'id_hipotese_legal' = '18'
    and e2.payload->'processo'->'abrir'->'interessados' = '[{"nome": "Bar Dezenove Ltda"}]'::jsonb
    and e2.payload->'processo'->'abrir'->>'especificacao' !~* 'bar dezenove' and e2.payload->>'marcador' = '[DFP tenant=niteroi-rj doc=t19_p2]',
    'auto de pessoa jurídica: hipótese própria de PJ (S3), interessado só com a razão social, especificação sem nome, marcador do DFP');
end $$;
-- ciência registrada ANTES de o processo existir: o andamento espera o processo
select teste.dar_ciencia('t19_p1', current_date - 2) is not null;
do $$ begin
  perform teste.verdade((select situacao from public.dfp_sei_comandos where documento_id = 't19_p1' and tipo = 'CIENCIA') = 'AGUARDANDO'
    and not exists (select 1 from public.dfp_eventos_saida where entidade_id = 't19_p1' and evento_tipo = 'sei.andamento_lancar'),
    'andamento de ciência espera o processo SEI (não vai à fila sem protocolo)');
end $$;
do $$ declare v jsonb; u1 uuid; u2 uuid; r jsonb; begin
  v := teste.puxar19('con_t19_sei');
  perform teste.verdade((select count(*) from jsonb_array_elements(v) x where x->>'evento' = 'sei.documento_registrar') = 2, 'agente puxa os dois registros');
  u1 := teste.uuid19('t19_p1', 'sei.documento_registrar'); u2 := teste.uuid19('t19_p2', 'sei.documento_registrar');
  r := teste.ret19('con_t19_sei', teste.env19('sei.processo_registrado', 't19_p1', u1, '{"protocolo_formatado": "NIT-050133/001001/2026", "id_procedimento": "77001",
         "link_acesso": "https://sei-leste.exemplo.test/sei/processo/77001", "origem": "CRIADO_PELO_DFP"}'));
  perform teste.verdade(r->>'resultado' = 'APLICADO', 'processo criado pelo DFP registrado');
  r := teste.ret19('con_t19_sei', teste.env19('sei.documento_registrado', 't19_p1', u1, jsonb_build_object('protocolo_processo', 'NIT-050133/001001/2026',
         'id_documento', '88001', 'documento_formatado', '0088001', 'link_acesso', 'https://sei-leste.exemplo.test/sei/doc/88001', 'tipo_sei', 'R',
         'hash_pdf_enviado', encode(sha256(convert_to('t19_p1', 'UTF8')), 'hex'))));
  perform teste.verdade(r->>'resultado' = 'APLICADO'
    and exists (select 1 from public.dfp_sei_processos p join public.dfp_sei_processo_documentos l on l.processo_id = p.id
                 where l.documento_id = 't19_p1' and p.protocolo_formatado = 'NIT-050133/001001/2026' and p.origem = 'CRIADO_PELO_DFP' and p.documento_id = 't19_p1'
                   and p.id_procedimento = '77001')
    and (select situacao || '|' || documento_formatado from public.dfp_sei_documentos where documento_id = 't19_p1' and papel = 'ATO') = 'INCLUIDO|0088001'
    and (select status from public.dfp_eventos_saida where evento_uuid = u1) = 'CONCLUIDO'
    and exists (select 1 from public.dfp_integracao_vinculos where documento_id = 't19_p1' and sistema = 'SEI' and chave_externa = '0088001' and ativo),
    'retorno: processo e documento registrados, vínculo SEI do documento, evento concluído');
  perform teste.verdade((select c.situacao from public.dfp_sei_comandos c where c.documento_id = 't19_p1' and c.tipo = 'CIENCIA') = 'ENFILEIRADO'
    and (teste.ev19('t19_p1', 'sei.andamento_lancar')).payload->>'protocolo' = 'NIT-050133/001001/2026'
    and (teste.ev19('t19_p1', 'sei.andamento_lancar')).payload->>'id_tarefa' = '65'
    and (teste.ev19('t19_p1', 'sei.andamento_lancar')).payload::text !~* 'jose autuado',
    'com o processo conhecido, o andamento de ciência que esperava entra na fila com o protocolo (tarefa 65, sem dados pessoais)');
  -- documento da PJ: o executor informa um SHA-256 diferente do PDF assinado
  r := teste.ret19('con_t19_sei', teste.env19('sei.processo_registrado', 't19_p2', u2, '{"protocolo_formatado": "NIT-050133/001002/2026", "id_procedimento": "77002"}'));
  r := teste.ret19('con_t19_sei', teste.env19('sei.documento_registrado', 't19_p2', u2, jsonb_build_object('protocolo_processo', 'NIT-050133/001002/2026',
         'id_documento', '88002', 'documento_formatado', '0088002', 'tipo_sei', 'R', 'hash_pdf_enviado', repeat('f', 64))));
  perform teste.verdade(exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't19_p2' and tipo = 'SEI_HASH_DIVERGENTE' and status = 'ABERTA'),
    'hash do arquivo incluído diferente do PDF assinado → pendência SEI_HASH_DIVERGENTE');
end $$;
-- comprovante de ciência (gerado depois): vai como documento próprio, SEMPRE restrito (dados do recebedor, pessoa física)
insert into public.dfp_ciencia_comprovantes (ciencia_id, tenant_id, documento_id, numero, path, sha256, modelo_versao)
select d.ciencia_registro_id, d.tenant_id, d.id, d.numero_doc || '/CC', 'niteroi-rj/ciencia/t19_p1-cc.pdf', repeat('c', 64), 'CC_V1' from public.dfp_documentos d where d.id = 't19_p1';
do $$ declare e public.dfp_eventos_saida; begin
  select * into e from public.dfp_eventos_saida where entidade_id = 't19_p1' and evento_tipo = 'sei.documento_registrar' and payload->>'papel' = 'COMPROVANTE_CIENCIA';
  perform teste.verdade(e.id is not null and e.payload->'processo'->>'protocolo' = 'NIT-050133/001001/2026' and e.payload->'sei'->>'id_serie' = '505'
    and e.payload->'sei'->>'nivel_acesso' = '1' and e.payload->'sei'->>'id_hipotese_legal' = '4' and e.payload->'arquivo'->>'papel' = 'COMPROVANTE_CIENCIA'
    and e.payload->'sei'->>'numero' = 'AI-2026-1921/CC',
    'comprovante de ciência entra no mesmo processo, série própria, restrito + Informação Pessoal (dados do recebedor)');
end $$;

-- ------------------------------------------------------------------ 6. granularidade do processo (D2)
select teste.assinar19('t19_d1');   -- intimação: a demanda tem número SEI válido → anexa ao processo da demanda
select teste.assinar19('t19_d2');   -- auto: a demanda tem número do e-CIGA (legado) → abre processo novo
select teste.assinar19('t19_d3');   -- auto: o próprio ato traz o número do processo
do $$ declare e public.dfp_eventos_saida; c public.dfp_conectores; d public.dfp_documentos; begin
  e := teste.ev19('t19_d1', 'sei.documento_registrar');
  perform teste.verdade(e.payload->'processo'->>'protocolo' = 'NIT-050133/000500/2026' and not (e.payload->'processo' ? 'abrir') and e.payload->'sei'->>'id_serie' = '502'
    and exists (select 1 from public.dfp_sei_processos p join public.dfp_sei_processo_documentos l on l.processo_id = p.id
                 where l.documento_id = 't19_d1' and l.origem = 'DEMANDA' and p.origem = 'DEMANDA' and p.demanda_id = 't19_dem_sei' and p.documento_id is null),
    'processo_da_demanda_ou_novo: número SEI válido na referência da demanda → incluirDocumento nesse processo (vínculo de origem DEMANDA)');
  e := teste.ev19('t19_d2', 'sei.documento_registrar');
  perform teste.verdade(e.payload->'processo'->>'protocolo' is null and e.payload->'processo'->'abrir' is not null,
    'número do e-CIGA (legado) não recebe documento do SEI: o DFP abre processo novo');
  e := teste.ev19('t19_d3', 'sei.documento_registrar');
  perform teste.verdade(e.payload->'processo'->>'protocolo' = 'NIT-050133/000600/2026', 'o número SEI escrito no próprio ato (campo processo) também vale');
  -- por_auto ignora o número da demanda; somente_anexar sem número pede o processo
  select * into c from public.dfp_conectores where id = 'con_t19_sei';
  select * into d from public.dfp_documentos where id = 't19_x1';
  d.tenant_id := 'niteroi-rj'; d.id := 't19_virtual'; d.demanda_id := 't19_dem_sei'; d.tipo := 'AUTO DE INFRAÇÃO'; d.payload := '{}';
  perform teste.verdade(app.sei_resolver_processo(c, d)->>'estado' = 'CONHECIDO_NOVO', 'padrão: processo da demanda');
  c.config := jsonb_set(c.config, '{granularidade_processo}', '"por_auto"');
  perform teste.verdade(app.sei_resolver_processo(c, d)->>'estado' = 'ABRIR', 'por_auto: sempre abre um processo por auto (mesmo com número na demanda)');
  c.config := jsonb_set(c.config, '{granularidade_processo}', '"somente_anexar"'); d.demanda_id := null;
  perform teste.verdade(app.sei_resolver_processo(c, d)->>'estado' = 'INFORMAR', 'somente_anexar sem número: nunca abre processo');
  -- S3: PJ sem hipótese própria e com nível público configurado → público, sem hipótese; PF continua restrito
  d.sujeito_natureza := 'PJ';
  perform teste.verdade(app.sei_acesso((c.config - 'hipoteses') || '{"hipoteses": {"PF": "4"}, "nivel_acesso": "0"}', d, 'ATO') = '{"natureza": "PJ", "nivel_acesso": "0", "rotulo": "Público"}'::jsonb
    and app.sei_acesso((c.config - 'hipoteses') || '{"hipoteses": {"PF": "4"}, "nivel_acesso": "0"}', d, 'COMPROVANTE_CIENCIA')->>'id_hipotese_legal' = '4',
    'S3: PJ com nível público configurado vai público (sem hipótese); o comprovante de ciência (recebedor PF) continua restrito');
end $$;
select teste.assinar19('t19_s1');   -- termo de orientação: somente_anexar (configuração por tipo) e sem número → pendência
do $$ begin
  perform teste.verdade(exists (select 1 from public.dfp_sei_documentos where documento_id = 't19_s1' and situacao = 'PENDENTE' and evento_saida_id is null
                                  and motivo_espera like '%só anexa%')
    and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't19_s1' and tipo = 'SEI_PROCESSO_A_INFORMAR' and status = 'ABERTA'),
    'somente_anexar: o documento espera e a pendência pede o número do processo SEI');
  perform set_config('teste.pend_s1', (select id::text from public.dfp_integracao_pendencias where documento_id = 't19_s1' and tipo = 'SEI_PROCESSO_A_INFORMAR' and status = 'ABERTA'), false);
end $$;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.deve_falhar(format($q$select public.dfp_admin_resolver_pendencia(%s, 'INFORMAR_PROTOCOLO_SEI', '{"protocolo": "RSD-050133/000700/2026"}')$q$, current_setting('teste.pend_s1')), 'outro órgão');
select (public.dfp_admin_resolver_pendencia(current_setting('teste.pend_s1')::bigint, 'INFORMAR_PROTOCOLO_SEI', '{"protocolo": "NIT-050133/000700/2026"}')->>'status') = 'RESOLVIDA';
reset role;
do $$ begin
  perform teste.verdade((teste.ev19('t19_s1', 'sei.documento_registrar')).payload->'processo'->>'protocolo' = 'NIT-050133/000700/2026'
    and (select status from public.dfp_integracao_pendencias where id = current_setting('teste.pend_s1')::bigint) = 'RESOLVIDA',
    'INFORMAR_PROTOCOLO_SEI pela chefia: número validado, documento enviado ao processo informado, pendência resolvida');
end $$;
select teste.assinar19('t19_f1');   -- notificação: por_fiscalizacao (um processo por demanda)
select teste.assinar19('t19_f2');
do $$ begin
  perform teste.verdade((teste.ev19('t19_f1', 'sei.documento_registrar')).payload->'processo'->'abrir'->>'demanda_id' = 't19_dem_fisc'
    and exists (select 1 from public.dfp_sei_documentos where documento_id = 't19_f2' and situacao = 'PENDENTE' and evento_saida_id is null and motivo_espera like '%fiscalização%')
    and (teste.ev19('t19_f2', 'sei.documento_registrar')).id is null,
    'por_fiscalizacao: o 1º documento abre o processo da demanda; o 2º espera (não cria um segundo processo)');
end $$;
do $$ declare v jsonb; u uuid; begin
  v := teste.puxar19('con_t19_sei');
  u := teste.uuid19('t19_f1', 'sei.documento_registrar');
  perform teste.verdade(exists (select 1 from jsonb_array_elements(v) x where (x->>'evento_uuid')::uuid = u), 'agente recebe o registro do 1º documento da fiscalização');
  perform teste.ret19('con_t19_sei', teste.env19('sei.processo_registrado', 't19_f1', u, '{"protocolo_formatado": "NIT-050133/000800/2026", "id_procedimento": "77800"}'));
  perform teste.ret19('con_t19_sei', teste.env19('sei.documento_registrado', 't19_f1', u, jsonb_build_object('protocolo_processo', 'NIT-050133/000800/2026',
    'id_documento', '88800', 'documento_formatado', '0088800', 'tipo_sei', 'R', 'hash_pdf_enviado', encode(sha256(convert_to('t19_f1', 'UTF8')), 'hex'))));
  perform teste.verdade((teste.ev19('t19_f2', 'sei.documento_registrar')).payload->'processo'->>'protocolo' = 'NIT-050133/000800/2026'
    and exists (select 1 from public.dfp_sei_processos where protocolo_formatado = 'NIT-050133/000800/2026' and demanda_id = 't19_dem_fisc' and documento_id = 't19_f1')
    and (select origem from public.dfp_sei_processo_documentos where documento_id = 't19_f2') = 'DEMANDA',
    'processo da fiscalização registrado: o 2º documento é liberado e vai para o mesmo processo');
end $$;

-- ------------------------------------------------------------------ 7. incerto (§7.9, S2), rejeição, regerar (E17) e descarte
do $$ declare u uuid; r jsonb; begin
  u := teste.uuid19('t19_d1', 'sei.documento_registrar');
  r := teste.ret19('con_t19_sei', teste.env19('sei.operacao_incerta', 't19_d1', u, '{"operacao": "incluirDocumento", "enviado_em": "2026-12-01T10:00:00-03:00"}'));
  perform teste.verdade((select status from public.dfp_eventos_saida where evento_uuid = u) = 'INCERTO'
    and (select situacao from public.dfp_sei_documentos where documento_id = 't19_d1' and papel = 'ATO') = 'INCERTO'
    and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't19_d1' and tipo = 'SEI_INCERTO' and status = 'ABERTA'),
    'tempo esgotado depois do envio do incluirDocumento: INCERTO, pendência, sem repetição automática');
  perform set_config('teste.u_d1', u::text, false);
end $$;
set role service_role;
select (public.dfp_srv_integracao_rotina()->'sei_rotina'->>'ok')::boolean;
reset role;
do $$ declare e public.dfp_eventos_saida; v jsonb; r jsonb; u uuid := current_setting('teste.u_d1')::uuid; begin
  select * into e from public.dfp_eventos_saida where evento_tipo = 'sei.processo_verificar' and payload->>'motivo' = 'RECONCILIAR' and payload->>'documento_id' = 't19_d1';
  perform teste.verdade(e.id is not null and e.entidade_id is null and (e.payload->'reconciliar'->>'evento_uuid')::uuid = u
    and e.payload->'reconciliar'->>'numero' = 'INT-2026-1931' and e.payload->'reconciliar'->>'id_serie' = '502'
    and e.payload->'reconciliar'->>'data' ~ '^\d{2}/\d{2}/\d{4}$' and e.payload->'reconciliar'->'tarefas' = '["2", "13"]'::jsonb
    and e.payload->>'protocolo' = 'NIT-050133/000500/2026',
    'S2: a rotina pede a reconciliação (listarAndamentos 2/13 + Série/Número/Data), fora da fila do documento incerto');
  v := teste.puxar19('con_t19_sei');
  perform teste.verdade(exists (select 1 from jsonb_array_elements(v) x where x->>'evento_uuid' = e.evento_uuid::text and jsonb_typeof(x->'entidade') = 'null'),
    'a verificação sai mesmo com a escrita do documento ainda incerta (não fica presa na ordem do documento)');
  r := teste.ret19('con_t19_sei', teste.env19('sei.documento_registrado', 't19_d1', u, jsonb_build_object('protocolo_processo', 'NIT-050133/000500/2026',
         'id_documento', '88500', 'documento_formatado', '0088500', 'tipo_sei', 'R', 'hash_pdf_enviado', encode(sha256(convert_to('t19_d1', 'UTF8')), 'hex'),
         'reconciliado', true, 'duplicados', jsonb_build_array('0088501', '0088502'))));
  perform teste.verdade((select avisos = '{"reconciliado": true, "duplicados": ["0088501", "0088502"]}'::jsonb from public.dfp_sei_documentos where documento_id = 't19_d1' and papel = 'ATO')
    and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't19_d1' and tipo = 'SEI_DOCUMENTO_DUPLICADO' and status = 'ABERTA'
                 and mensagem like '%2 cópia(s) a mais%' and mensagem like '%0088501, 0088502%' and detalhe->'duplicados' = '["0088501", "0088502"]'::jsonb),
    'S2: a reconciliação achou cópias do documento (proxy repetiu o pedido) → pendência SEI_DOCUMENTO_DUPLICADO para cancelar as excedentes no SEI');
  r := teste.ret19('con_t19_sei', teste.env19('sei.processo_verificado', null, e.evento_uuid, '{"protocolo": "NIT-050133/000500/2026", "existe": true,
         "unidades_abertas": [{"sigla": "NIT/SMF/FIPO", "descricao": "Fiscalização de Posturas"}], "ultimo_andamento": {"data_hora": "01/12/2026 09:00:00", "descricao": "Recebido"}}'));
  perform teste.verdade((select status from public.dfp_eventos_saida where evento_uuid = u) = 'CONCLUIDO'
    and (select situacao || '|' || documento_formatado from public.dfp_sei_documentos where documento_id = 't19_d1' and papel = 'ATO') = 'INCLUIDO|0088500'
    and not exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't19_d1' and tipo = 'SEI_INCERTO' and status = 'ABERTA')
    and (select existe and verificado_em is not null from public.dfp_sei_processos where tenant_id = 'niteroi-rj' and protocolo_formatado = 'NIT-050133/000500/2026'),
    'reconciliação achou o documento: evento incerto concluído, documento incluído, pendência fechada, processo verificado');
end $$;
-- gerarProcedimento incerto: sem busca por identificador externo → marcador na pendência e protocolo informado pela chefia
do $$ declare u uuid; begin
  u := teste.uuid19('t19_d2', 'sei.documento_registrar');
  perform teste.ret19('con_t19_sei', teste.env19('sei.operacao_incerta', 't19_d2', u, '{"operacao": "gerarProcedimento", "enviado_em": "2026-12-01T10:00:00-03:00"}'));
  perform teste.verdade(exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't19_d2' and tipo = 'SEI_INCERTO' and status = 'ABERTA'
                                  and detalhe->>'marcador' = '[DFP tenant=niteroi-rj doc=t19_d2]' and detalhe->>'operacao' = 'gerarProcedimento'),
    'gerarProcedimento incerto: pendência com o marcador [DFP tenant=… doc=…] para localizar o processo no SEI');
  u := teste.uuid19('t19_d3', 'sei.documento_registrar');
  perform teste.ret19('con_t19_sei', teste.env19('sei.operacao_incerta', 't19_d3', u, '{"operacao": "incluirDocumento"}'));
end $$;
set role service_role;
select public.dfp_srv_integracao_rotina() is not null;
reset role;
do $$ begin
  perform teste.verdade(not exists (select 1 from public.dfp_eventos_saida where evento_tipo = 'sei.processo_verificar' and payload->>'documento_id' = 't19_d2'),
    'sem reconciliação automática para abertura de processo incerta (§7.9): nada é repetido sozinho');
  perform set_config('teste.pend_d2', (select id::text from public.dfp_integracao_pendencias where documento_id = 't19_d2' and tipo = 'SEI_INCERTO' and status = 'ABERTA'), false);
  perform set_config('teste.pend_d3', (select id::text from public.dfp_integracao_pendencias where documento_id = 't19_d3' and tipo = 'SEI_INCERTO' and status = 'ABERTA'), false);
end $$;
-- (revisão da 2.14) operação incerta é da chefia: o fiscal autor não a "resolve" informando um número qualquer (S2)
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar(format($q$select public.dfp_admin_resolver_pendencia(%s, 'INFORMAR_PROTOCOLO_SEI', '{"protocolo": "NIT-050133/000600/2026", "documento_formatado": "0000001"}')$q$, current_setting('teste.pend_d3')), 'chefia');
select teste.deve_falhar($q$select public.dfp_sei_informar_processo('t19_d3', 'NIT-050133/000600/2026', '{"documento_formatado": "0000001"}')$q$, 'operação incerta');
select teste.deve_falhar($q$select public.dfp_sei_informar_processo('t19_d3', 'NIT-050133/000600/2026')$q$, 'operação incerta');
select teste.deve_falhar($q$select public.dfp_sei_informar_processo('t19_d2', 'NIT-050133/000900/2026')$q$, 'operação incerta');
reset role;
do $$ begin
  perform teste.verdade((teste.ev19('t19_d3', 'sei.documento_registrar')).status = 'INCERTO' and (teste.ev19('t19_d2', 'sei.documento_registrar')).status = 'INCERTO'
    and (select count(*) from public.dfp_integracao_pendencias where documento_id in ('t19_d2', 't19_d3') and tipo = 'SEI_INCERTO' and status = 'ABERTA') = 2
    and not exists (select 1 from public.dfp_sei_documentos where documento_id in ('t19_d2', 't19_d3') and situacao = 'INCLUIDO')
    and not exists (select 1 from public.dfp_auditoria a where a.acao = 'SEI_PROCESSO_INFORMADO' and a.entidade_id in ('t19_d2', 't19_d3')),
    'S2: o fiscal autor não conclui operação incerta nem marca o ato como incluído no SEI — o evento continua INCERTO e a pendência aberta para a chefia');
end $$;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.deve_falhar(format($q$select public.dfp_admin_resolver_pendencia(%s, 'INFORMAR_PROTOCOLO_SEI', '{"protocolo": "NIT-050133/000600/2026"}')$q$, current_setting('teste.pend_d3')),
  'informe também o número do documento');
select (public.dfp_admin_resolver_pendencia(current_setting('teste.pend_d3')::bigint, 'INFORMAR_PROTOCOLO_SEI', '{"protocolo": "NIT-050133/000600/2026", "documento_formatado": "0088600"}')->>'status') = 'RESOLVIDA';
select (public.dfp_admin_resolver_pendencia(current_setting('teste.pend_d2')::bigint, 'INFORMAR_PROTOCOLO_SEI', '{"protocolo": "NIT-050133/000900/2026"}')->>'status') = 'RESOLVIDA';
reset role;
do $$ begin
  perform teste.verdade((teste.ev19('t19_d2', 'sei.documento_registrar')).status = 'CONCLUIDO'
    and exists (select 1 from public.dfp_sei_processos p join public.dfp_sei_processo_documentos l on l.processo_id = p.id
                 where l.documento_id = 't19_d2' and p.protocolo_formatado = 'NIT-050133/000900/2026' and p.origem = 'CRIADO_PELO_DFP' and p.documento_id = 't19_d2')
    and (select situacao from public.dfp_sei_documentos where documento_id = 't19_d2' and papel = 'ATO') = 'INCLUIDO'
    and (teste.ev19('t19_d3', 'sei.documento_registrar')).status = 'CONCLUIDO'
    and (select documento_formatado from public.dfp_sei_documentos where documento_id = 't19_d3' and papel = 'ATO') = '0088600'
    and exists (select 1 from public.dfp_auditoria where acao = 'SEI_PROCESSO_INFORMADO' and entidade_id = 't19_d2'),
    'protocolo informado na pendência: processo criado pelo DFP reconhecido, evento incerto concluído (inclusão incerta exige o nº do documento)');
end $$;
-- recusa definitiva → Regerar com a configuração corrigida (E17) → descartar
select teste.assinar19('t19_r1');
do $$ declare v jsonb; u uuid; e public.dfp_eventos_saida; a jsonb; begin
  v := teste.puxar19('con_t19_sei');
  u := teste.uuid19('t19_r1', 'sei.documento_registrar');
  perform teste.ret19('con_t19_sei', teste.env19('sei.operacao_rejeitada', 't19_r1', u, '{"operacao": "gerarProcedimento", "classe": "NEGOCIO",
    "fault_code": "SOAP-ENV:Server", "fault_string": "Série 501 não liberada para a unidade"}'));
  e := teste.ev19('t19_r1', 'sei.documento_registrar');
  a := app.integracao_acoes_evento(e);
  perform teste.verdade(e.status = 'REJEITADO' and (select situacao from public.dfp_sei_documentos where documento_id = 't19_r1') = 'ERRO'
    and not (a->>'reprocessar')::boolean and (a->>'regerar')::boolean
    and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't19_r1' and tipo = 'SEI_REJEITADO' and status = 'ABERTA'),
    'recusa de negócio do SEI: documento em ERRO, pendência; reenvio só por Regerar (remonta os dados atuais)');
  perform set_config('teste.ev_r1', e.id::text, false);
  perform set_config('teste.u_r1', e.evento_uuid::text, false);
end $$;
update public.dfp_conectores set config = jsonb_set(config, '{series,AUTO DE INFRAÇÃO}', '"599"') where id = 'con_t19_sei';
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select (public.dfp_admin_regerar_evento(current_setting('teste.ev_r1')::bigint)->>'status') = 'PENDENTE';
reset role;
do $$ declare e public.dfp_eventos_saida; begin
  select * into e from public.dfp_eventos_saida where id = current_setting('teste.ev_r1')::bigint;
  perform teste.verdade(e.status = 'PENDENTE' and e.payload->'sei'->>'id_serie' = '599' and e.regerado_em is not null
    and e.chave_idempotencia = 'niteroi-rj:t19_r1:sei.documento_registrar:' || left(encode(sha256(convert_to('t19_r1', 'UTF8')), 'hex'), 16)
    and e.evento_uuid <> current_setting('teste.u_r1')::uuid
    and (select situacao from public.dfp_sei_documentos where documento_id = 't19_r1') = 'PENDENTE'
    and exists (select 1 from public.dfp_auditoria where acao = 'PAYLOAD_REGERADO' and entidade_id = 't19_r1'),
    'Regerar: payload remontado com a série corrigida, mesma chave, novo uuid, documento volta a PENDENTE, auditado (E17)');
end $$;
do $$ declare u uuid; begin
  perform teste.puxar19('con_t19_sei');
  u := teste.uuid19('t19_r1', 'sei.documento_registrar');
  perform teste.ret19('con_t19_sei', teste.env19('sei.operacao_rejeitada', 't19_r1', u, '{"operacao": "gerarProcedimento", "classe": "NEGOCIO", "fault_string": "Série ainda não liberada"}'));
end $$;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select (public.dfp_admin_descartar_evento(current_setting('teste.ev_r1')::bigint, 'série sem liberação no SEI: protocolo manual')->>'status') = 'DESCARTADO';
reset role;
do $$ begin
  perform teste.verdade((select situacao from public.dfp_sei_documentos where documento_id = 't19_r1') = 'DESCARTADO',
    'evento descartado pelo admin: o documento no modelo do SEI acompanha (DESCARTADO)');
end $$;

-- ------------------------------------------------------------------ 8. andamentos: contencioso, cobrança, cancelamento e conclusão
select teste.dar_ciencia('t19_p2', current_date - 1) is not null;
insert into public.dfp_contencioso (tenant_id, documento_id, instancia, tipo, protocolo, protocolado_em, criado_por)
values ('niteroi-rj', 't19_p2', 1, 'DEFESA', 'DEF-T19/2026', current_date, 'u_coord');
do $$ declare e public.dfp_eventos_saida; begin
  perform teste.verdade((select count(*) from public.dfp_sei_comandos where documento_id = 't19_p2' and tipo in ('CONTENCIOSO_PROTOCOLO', 'ENVIO_JULGAMENTO_1A')
                           and situacao = 'ENFILEIRADO') = 2, 'defesa protocolada: andamento + envio do processo à unidade de julgamento de 1ª instância');
  e := teste.ev19('t19_p2', 'sei.processo_enviar');
  perform teste.verdade(e.payload->'unidades_destino' = '["110000002"]'::jsonb and e.payload->>'protocolo' = 'NIT-050133/001002/2026'
    and e.payload->>'sin_manter_aberto_unidade' = 'S' and e.payload->>'sin_reabrir' = 'S' and e.chave_idempotencia = 'niteroi-rj:t19_p2:sei.processo_enviar:1'
    and (select dados->>'texto' from public.dfp_sei_comandos where documento_id = 't19_p2' and tipo = 'CONTENCIOSO_PROTOCOLO') like '%defesa (1ª instância) protocolada%DEF-T19/2026%',
    'envio (enviarProcesso) com a unidade configurada, chave da síntese ({t}:{doc}:sei.processo_enviar:{instancia})');
end $$;
update public.dfp_contencioso set status = 'IMPROCEDENTE', decisao = 'Defesa improcedente (teste 19)', decidido_em = now(), decidido_por = 'u_coord'
 where documento_id = 't19_p2';
do $$ begin
  perform teste.verdade((select dados->>'texto' from public.dfp_sei_comandos where documento_id = 't19_p2' and tipo = 'CONTENCIOSO_DECISAO') like '%decisão de 1ª instância (improcedente)%'
    and not exists (select 1 from public.dfp_sei_comandos where documento_id = 't19_p2' and dados->>'texto' ~* 'bar dezenove'),
    'decisão registrada vira andamento (sem nome do autuado)');
end $$;
-- cobrança paga do auto com processo exclusivo → andamento + conclusão do processo na unidade
insert into public.dfp_auto_cobranca (documento_id, tenant_id, situacao, atualizado_por) values ('t19_p1', 'niteroi-rj', 'PAGO', 'u_coord');
do $$ begin
  perform teste.verdade(exists (select 1 from public.dfp_sei_comandos where documento_id = 't19_p1' and tipo = 'COBRANCA_PAGO' and chave = 'niteroi-rj:t19_p1:sei.andamento:COBRANCA_PAGO:v1')
    and exists (select 1 from public.dfp_sei_comandos where documento_id = 't19_p1' and acao = 'processo_concluir' and chave = 'niteroi-rj:t19_p1:sei.processo_concluir:v1'),
    'cobrança paga: andamento e conclusão do processo que o próprio auto criou (concluir_ao_encerrar)');
  -- a migração B pode pedir o mesmo andamento pela fachada: mesma chave, nada duplicado
  perform teste.verdade(app.sei_enfileirar((select d from public.dfp_documentos d where d.id = 't19_p1'), 'andamento', '{"tipo": "COBRANCA", "situacao": "PAGO"}') = 0
    and (select count(*) from public.dfp_sei_comandos where documento_id = 't19_p1' and tipo = 'COBRANCA_PAGO') = 1,
    'app.sei_enfileirar (fachada para a migração B) não duplica o andamento da cobrança');
  perform app.sei_enfileirar((select d from public.dfp_documentos d where d.id = 't19_p2'), 'andamento', '{"tipo": "CIENCIA_DECISAO", "texto": "Ciência da decisão em 01/12/2026"}');
  perform teste.verdade(not exists (select 1 from public.dfp_sei_comandos where documento_id = 't19_p2' and tipo = 'CIENCIA_DECISAO')
    and app.sei_enfileirar((select d from public.dfp_documentos d where d.id = 't19_p2'), 'andamento', '{"tipo": "OBSERVACAO_PGM", "texto": "Encaminhado à PGM para parecer"}') = 1,
    'fachada: fato já coberto pelos gatilhos (ciência da decisão) não vira andamento duplicado; andamento livre de outro tipo entra');
end $$;
-- cancelamento de documento cujo processo é compartilhado (fiscalização): andamento, mas o processo fica aberto
update public.dfp_documentos set status_doc = 'CANCELADO', cancelado_em = now(), cancelado_por = 'u_coord', motivo_cancelamento = 'erro material (teste 19)' where id = 't19_f2';
do $$ begin
  perform teste.verdade(exists (select 1 from public.dfp_sei_comandos where documento_id = 't19_f2' and tipo = 'CANCELAMENTO')
    and not exists (select 1 from public.dfp_sei_comandos where documento_id = 't19_f2' and acao = 'processo_concluir'),
    'cancelamento em processo compartilhado com outro ato: andamento sim, conclusão não');
end $$;
-- nem o ato que CRIOU o processo da fiscalização conclui o processo enquanto outro ato estiver nele
update public.dfp_documentos set status_doc = 'CANCELADO', cancelado_em = now(), cancelado_por = 'u_coord', motivo_cancelamento = 'erro material (teste 19)' where id = 't19_f1';
do $$ begin
  perform teste.verdade(exists (select 1 from public.dfp_sei_comandos where documento_id = 't19_f1' and tipo = 'CANCELAMENTO')
    and not exists (select 1 from public.dfp_sei_comandos where documento_id = 't19_f1' and acao = 'processo_concluir'),
    'o criador do processo compartilhado também não conclui o processo (exclusividade)');
end $$;
-- o agente percorre a sequência do auto pago: ciência → comprovante → cobrança → conclusão (um por vez, em ordem)
do $$ declare v jsonb; x jsonb; n integer := 0; r jsonb; begin
  loop
    n := n + 1; exit when n > 8;
    v := teste.puxar19('con_t19_sei');
    -- o que o agente já recebeu e ainda não respondeu (entregue antes) ou acabou de receber
    select app.integracao_envelope(e) into x from public.dfp_eventos_saida e where e.entidade_id = 't19_p1' and e.status = 'ENTREGUE'
     order by e.sequencia_entidade limit 1;
    exit when x is null;
    if x->>'evento' = 'sei.andamento_lancar' then
      r := teste.ret19('con_t19_sei', teste.env19('sei.andamento_lancado', 't19_p1', (x->>'evento_uuid')::uuid, jsonb_build_object('protocolo', x->'dados'->>'protocolo', 'id_andamento', '5' || n)));
    elsif x->>'evento' = 'sei.documento_registrar' then
      r := teste.ret19('con_t19_sei', teste.env19('sei.documento_registrado', 't19_p1', (x->>'evento_uuid')::uuid, jsonb_build_object('protocolo_processo', x->'dados'->'processo'->>'protocolo',
             'id_documento', '88' || n, 'documento_formatado', '00880' || n, 'tipo_sei', 'R', 'papel', x->'dados'->>'papel', 'hash_pdf_enviado', x->'dados'->'arquivo'->>'sha256')));
    elsif x->>'evento' = 'sei.processo_concluir' then
      r := teste.ret19('con_t19_sei', teste.env19('sei.processo_concluido', 't19_p1', (x->>'evento_uuid')::uuid, jsonb_build_object('protocolo', x->'dados'->>'protocolo')));
    end if;
  end loop;
  perform teste.verdade((select concluido_em is not null from public.dfp_sei_processos where tenant_id = 'niteroi-rj' and protocolo_formatado = 'NIT-050133/001001/2026')
    and (select count(*) from public.dfp_sei_comandos where documento_id = 't19_p1' and situacao = 'CONCLUIDO') = 3
    and (select situacao from public.dfp_sei_documentos where documento_id = 't19_p1' and papel = 'COMPROVANTE_CIENCIA') = 'INCLUIDO'
    and not exists (select 1 from public.dfp_eventos_saida where entidade_id = 't19_p1' and status not in ('CONCLUIDO')),
    'a ordem por documento é respeitada (ciência, comprovante, cobrança, conclusão) e o processo fica concluído na unidade');
end $$;

-- ------------------------------------------------------------------ 9. estratégia G e retorno de assinatura (§7.10, L-05)
update public.dfp_conectores set config = config || '{"estrategia_assinatura": "gerado_bloco_sei"}' where id = 'con_t19_sei';
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_sei_solicitar_assinatura('t19_g1')$q$, 'cadastre a sua sigla');
reset role;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select (public.dfp_admin_servidor_sei('u_fa', 'fiscal.a', '9001')->>'sei_sigla') = 'fiscal.a';
select teste.deve_falhar($q$select public.dfp_admin_servidor_sei('u_fb', 'FISCAL.A')$q$, 'já é de outro servidor');
reset role;
select set_config('request.jwt.claim.sub', :'uid_fb', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_sei_solicitar_assinatura('t19_g1')$q$, 'só o fiscal que emitiu');
reset role;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select (public.dfp_sei_solicitar_assinatura('t19_g1')->>'estrategia') = 'gerado_bloco_sei';
select teste.deve_falhar($q$select public.dfp_sei_solicitar_assinatura('t19_g1')$q$, 'já solicitada');
reset role;
do $$ declare e public.dfp_eventos_saida; v jsonb; begin
  e := teste.ev19('t19_g1', 'sei.documento_registrar');
  perform teste.verdade(e.chave_idempotencia = 'niteroi-rj:t19_g1:sei.documento_registrar:G' and e.payload->>'tipo_sei' = 'G'
    and e.payload->'conteudo'->'campos'->>'relato' = 'Mesas no passeio' and e.payload->'bloco'->>'assinante_sigla' = 'fiscal.a'
    and e.payload->'bloco'->'unidades_disponibilizacao' = '["110000001"]'::jsonb and not (e.payload ? 'arquivo')
    and (select sei_solicitado_em is not null from public.dfp_documentos where id = 't19_g1')
    and exists (select 1 from public.dfp_auditoria where acao = 'ASSINATURA_SEI_SOLICITADA' and entidade_id = 't19_g1'),
    'gerado_bloco_sei: documento G com o conteúdo do ato e bloco para a sigla do fiscal; pedido único (B7: chave …:G), auditado');
  v := teste.puxar19('con_t19_sei');
  perform teste.ret19('con_t19_sei', teste.env19('sei.processo_registrado', 't19_g1', e.evento_uuid, '{"protocolo_formatado": "NIT-050133/001971/2026"}'));
  -- 1º retorno: documento gerado, mas o bloco de assinatura não ficou pronto → pendência na hora (não espera o lembrete de dias)
  perform teste.ret19('con_t19_sei', teste.env19('sei.documento_registrado', 't19_g1', e.evento_uuid, '{"protocolo_processo": "NIT-050133/001971/2026",
    "id_documento": "99001", "documento_formatado": "0099001", "tipo_sei": "G", "aviso_bloco": "gerarBloco sem resposta do SEI"}'));
  perform teste.verdade((select situacao = 'INCLUIDO' and avisos->>'aviso_bloco' = 'gerarBloco sem resposta do SEI' from public.dfp_sei_documentos where documento_id = 't19_g1')
    and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't19_g1' and tipo = 'SEI_BLOCO_SEM_ASSINATURA' and status = 'ABERTA' and codigo = 'SEI_BLOCO'
                 and mensagem like '%bloco de assinatura não ficou pronto: gerarBloco sem resposta do SEI%'),
    'gerado_bloco_sei: documento incluído sem bloco de assinatura (aviso do executor) → pendência SEI_BLOCO_SEM_ASSINATURA imediata');
  perform app.integracao_pendencia_resolver('niteroi-rj', 'SEI_BLOCO_SEM_ASSINATURA', null, 't19_g1', 'teste', '{}');
  perform teste.ret19('con_t19_sei', teste.env19('sei.documento_registrado', 't19_g1', e.evento_uuid, '{"protocolo_processo": "NIT-050133/001971/2026",
    "id_documento": "99001", "documento_formatado": "0099001", "tipo_sei": "G", "id_bloco": "77"}'));
  perform teste.verdade((select situacao || '|' || id_bloco from public.dfp_sei_documentos where documento_id = 't19_g1') = 'EM_BLOCO|77', 'documento gerado no SEI e posto no bloco de assinatura');
end $$;
set role service_role;
select public.dfp_srv_integracao_rotina() is not null;
reset role;
do $$ declare e public.dfp_eventos_saida; r jsonb; v_dh text := to_char((now() - interval '1 hour') at time zone 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI:SS'); begin
  select * into e from public.dfp_eventos_saida where evento_tipo = 'sei.processo_verificar' and payload->>'motivo' = 'ASSINATURA' and payload->>'documento_id' = 't19_g1';
  perform teste.verdade(e.id is not null and e.payload->'documentos' @> '[{"id_bloco": "77", "documento_formatado": "0099001"}]'::jsonb,
    'polling (§7.8): a rotina pede ao executor a consulta do bloco/assinaturas do documento');
  perform set_config('teste.dh', v_dh, false);
  r := teste.ret19('con_t19_sei', teste.env19('sei.documento_assinado', 't19_g1', null, jsonb_build_object('id_documento', '99001', 'documento_formatado', '0099001',
         'processo', 'NIT-050133/001971/2026', 'acao', 'AUTENTICACAO', 'assinaturas', jsonb_build_array(jsonb_build_object('nome', 'Fiscal A', 'sigla', 'fiscal.a', 'id_usuario', '9001', 'data_hora', v_dh)))));
  perform teste.verdade(r->>'resultado' = 'APLICADO' and (select assinatura_meio is null from public.dfp_documentos where id = 't19_g1')
    and (select situacao from public.dfp_sei_documentos where documento_id = 't19_g1') = 'AUTENTICADO',
    'AUTENTICACAO no SEI não confere autoria: o ato continua sem assinatura no DFP');
  r := teste.ret19('con_t19_sei', teste.env19('sei.documento_assinado', 't19_g1', null, jsonb_build_object('id_documento', '99001', 'documento_formatado', '0099001',
         'processo', 'NIT-050133/001971/2026', 'acao', 'ASSINATURA', 'assinaturas', jsonb_build_array(jsonb_build_object('nome', 'Outro Servidor', 'sigla', 'outro.servidor', 'data_hora', v_dh)))));
  perform teste.verdade(r->>'resultado' = 'PENDENCIA' and (select assinatura_meio is null from public.dfp_documentos where id = 't19_g1')
    and exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't19_g1' and tipo = 'SEI_ASSINATURA_DIVERGENTE' and status = 'ABERTA'),
    'assinatura no SEI por outra pessoa: pendência SEI_ASSINATURA_DIVERGENTE, autoria não reconhecida (L-05)');
  r := teste.ret19('con_t19_sei', teste.env19('sei.documento_assinado', 't19_g1', null, jsonb_build_object('id_documento', '99001', 'documento_formatado', '0099001',
         'processo', 'NIT-050133/001971/2026', 'acao', 'ASSINATURA', 'assinaturas', jsonb_build_array(jsonb_build_object('nome', 'Homônimo', 'sigla', 'fiscal.a', 'id_usuario', '1234', 'data_hora', v_dh)))));
  perform teste.verdade(r->>'resultado' = 'PENDENCIA', 'mesma sigla com outro id de usuário do SEI também não é o fiscal');
end $$;
-- sem o decreto do nível mínimo (Lei 14.063/2020, art. 5º) a assinatura do SEI é recusada; com o decreto, reaplicada
update public.dfp_tenants set demonstracao = false where id = 'niteroi-rj';
update public.tenants set settings = (settings - 'ciencia') || '{"ciencia": {"fundamento": {"ato_nivel_minimo": ""}}}' where slug = 'niteroi-rj';
update public.dfp_documentos set pdf_assinado_path = 'niteroi-rj/f19/AI-2026-1993-assinado.pdf', hash_pdf_assinado_sha256 = repeat('9', 64),
       assinatura_status = 'VALIDA_SEM_CADEIA', assinatura_meio = 'ICP', assinatura_data = now(), status_doc = 'ASSINADO', entrega_situacao = 'PRONTO_PARA_ENTREGA'
 where id = 't19_v1';
do $$ begin
  perform teste.verdade(not exists (select 1 from public.dfp_sei_documentos where documento_id = 't19_v1'),
    'só assinatura VALIDA vai ao SEI: assinatura sem cadeia conferida (fora da demonstração) não é enviada');
end $$;
do $$ declare r jsonb; begin
  r := teste.ret19('con_t19_sei', teste.env19('sei.documento_assinado', 't19_g1', null, jsonb_build_object('id_documento', '99001', 'documento_formatado', '0099001',
         'processo', 'NIT-050133/001971/2026', 'acao', 'ASSINATURA', 'assinaturas', jsonb_build_array(jsonb_build_object('nome', 'Fiscal A', 'cargo', 'Fiscal de Posturas',
         'sigla', 'FISCAL.A', 'id_usuario', '9001', 'data_hora', current_setting('teste.dh'))))));
  perform teste.verdade(r->>'resultado' = 'REJEITADO' and r->>'erro' like '%decreto do nível mínimo%' and (select assinatura_meio is null from public.dfp_documentos where id = 't19_g1'),
    'sem o decreto do nível mínimo: assinatura do SEI recusada (fica guardada para reaplicar)');
  perform set_config('teste.ent_g1', r->>'entrada_id', false);
end $$;
update public.tenants set settings = jsonb_set(settings, '{ciencia,fundamento,ato_nivel_minimo}', '"Decreto nº 0000/2026 — fictício (teste 19)"') where slug = 'niteroi-rj';
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select (public.dfp_admin_reaplicar_retorno(current_setting('teste.ent_g1')::bigint)->>'resultado') = 'APLICADO';
reset role;
do $$ begin
  perform teste.verdade((select assinatura_meio || '|' || assinatura_status || '|' || status_doc || '|' || entrega_situacao || '|' || sei_protocolo || '|' || assinatura_assinante
                          from public.dfp_documentos where id = 't19_g1') = 'SEI|VALIDA|ASSINADO|PRONTO_PARA_ENTREGA|0099001|Fiscal A'
    and (select situacao from public.dfp_sei_documentos where documento_id = 't19_g1') = 'ASSINADO'
    and not exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't19_g1' and tipo = 'SEI_ASSINATURA_DIVERGENTE' and status = 'ABERTA')
    and exists (select 1 from public.dfp_auditoria where acao = 'ASSINATURA_SEI_REGISTRADA' and entidade_id = 't19_g1' and detalhes->>'sigla' = 'FISCAL.A'),
    'assinatura do fiscal emitente (sigla e id do SEI) com o decreto vigente: ato assinado pelo SEI, pronto para entrega; pendência fechada; auditado com o id do documento');
end $$;
set role service_role;
select teste.deve_falhar($q$select public.dfp_srv_sei_assinatura('con_t19_sei', '{"documento_id": "t19_p1", "id_documento": "88001", "documento_formatado": "0088001",
  "processo": "NIT-050133/001001/2026", "acao": "ASSINATURA", "assinaturas": [{"sigla": "fiscal.a", "id_usuario": "9001", "data_hora": "01/12/2026 08:00:00"}]}')$q$, 'não gerou este documento no SEI');
select teste.deve_falhar($q$select public.dfp_srv_sei_assinatura('con_t19_sei', '{"documento_id": "t19_g1", "acao": "ASSINATURA"}')$q$, 'obrigatórios');
select teste.deve_falhar($q$select public.dfp_srv_sei_assinatura('niteroi-rj', 't19_g1', '0099001', 'Fiscal A', now())$q$, 'retorno legado desativado');
reset role;
update public.dfp_conectores set config = config || '{"estrategia_assinatura": "externo_assinado_dfp"}' where id = 'con_t19_sei';
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_sei_solicitar_assinatura('t19_c1')$q$, 'assine com gov.br ou ICP');
reset role;

-- ------------------------------------------------------------------ 10. verificação: petição (J1), processo inexistente, retorno antigo
do $$ declare r jsonb; begin
  r := teste.ret19('con_t19_sei', teste.env19('sei.processo_verificado', 't19_p2', null, jsonb_build_object('protocolo', 'NIT-050133/001002/2026', 'existe', true,
         'peticoes', jsonb_build_array(jsonb_build_object('documento_formatado', '0088777', 'serie', 'Petição (usuário externo)',
           'data_hora', to_char(now() at time zone 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI:SS')),
           -- documento que o próprio DFP incluiu no processo (conhecido em dfp_sei_documentos): não é petição do autuado
           jsonb_build_object('documento_formatado', (select documento_formatado from public.dfp_sei_documentos where documento_id = 't19_p2' and documento_formatado is not null limit 1),
           'serie', 'Auto de Infração', 'data_hora', to_char(now() at time zone 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI:SS')))), 5));
  if (select documento_formatado from public.dfp_sei_documentos where documento_id = 't19_p2' and documento_formatado is not null limit 1) is null then
    raise exception 'FALHOU: cenário — o t19_p2 deveria ter documento incluído no SEI'; end if;
  perform teste.verdade((select jsonb_array_length(detalhe->'peticoes') = 1 and detalhe->'peticoes'->0->>'documento_formatado' = '0088777'
                           from public.dfp_integracao_pendencias where documento_id = 't19_p2' and tipo = 'VERIFICAR_PETICAO' and status = 'ABERTA'),
    'J1: documento incluído pelo próprio DFP não conta como petição (só o do usuário externo entra na pendência)');
  perform teste.verdade(exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't19_p2' and tipo = 'VERIFICAR_PETICAO' and status = 'ABERTA')
    and app.sei_peticao_pendente((select d from public.dfp_documentos d where d.id = 't19_p2')),
    'J1: documento de usuário externo no processo depois da ciência → VERIFICAR_PETICAO (a cobrança não constitui enquanto pendente)');
  r := teste.ret19('con_t19_sei', teste.env19('sei.processo_verificado', 't19_p2', null, '{"protocolo": "NIT-050133/001002/2026", "existe": true}', 3));
  perform teste.verdade(r->>'resultado' = 'IGNORADO_ANTIGO', 'retorno de verificação fora de ordem (versao_externa menor) é ignorado');
  r := teste.ret19('con_t19_sei', teste.env19('sei.processo_verificado', 't19_s1', null, '{"protocolo": "NIT-050133/000700/2026", "existe": false}'));
  perform teste.verdade(exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't19_s1' and tipo = 'SEI_PROCESSO_INEXISTENTE' and status = 'ABERTA')
    and (select existe from public.dfp_sei_processos where tenant_id = 'niteroi-rj' and protocolo_formatado = 'NIT-050133/000700/2026') is false,
    'processo informado que não existe no SEI → pendência SEI_PROCESSO_INEXISTENTE');
end $$;
-- J1 na rotina: auto com ciência e prazo de defesa vencendo, processo conhecido e sem defesa → verificação diária de petição
select teste.dar_ciencia('t19_d3', current_date - 5) is not null;
set session_replication_role = replica;
update public.dfp_documentos set prazo_vencimento = current_date where id = 't19_d3';
set session_replication_role = origin;
set role service_role;
select public.dfp_srv_integracao_rotina() is not null;
reset role;
do $$ begin
  perform teste.verdade(exists (select 1 from public.dfp_eventos_saida where evento_tipo = 'sei.processo_verificar' and payload->>'motivo' = 'PETICAO'
                                  and payload->>'documento_id' = 't19_d3' and payload->>'protocolo' = 'NIT-050133/000600/2026'
                                  and payload->>'peticoes_desde' = (select ciencia_em::text from public.dfp_documentos where id = 't19_d3'))
    and app.sei_peticao_pendente((select d from public.dfp_documentos d where d.id = 't19_d3'))
    and not app.sei_peticao_pendente((select d from public.dfp_documentos d where d.id = 't19_d1')),
    'J1: verificação de petição no fim do prazo de defesa; enquanto não volta, app.sei_peticao_pendente segura a constituição');
end $$;

-- ------------------------------------------------------------------ 11. importação 1 clique (D7): consulta do processo pelo número
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_sei_consultar_processo('XYZ-1')$q$, 'inválido');
select teste.deve_falhar($q$select public.dfp_sei_consultar_processo('9900007873/2026')$q$, 'legado');
select teste.deve_falhar($q$select public.dfp_sei_consultar_processo('nit 050133/001234/2026')$q$, 'inválido');
reset role;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ declare r jsonb; r2 jsonb; begin
  r := public.dfp_sei_consultar_processo('Processo SEI nº NIT-050133/001234/2026');
  r2 := public.dfp_sei_consultar_processo('NIT-050133/001234/2026');
  perform teste.verdade(r->>'status' = 'PENDENTE' and r->>'protocolo' = 'NIT-050133/001234/2026' and (r2->>'reaproveitada')::boolean and r2->>'consulta_id' = r->>'consulta_id',
    'fiscal pede ao SEI os dados do processo (sei.processo_consultar); pedido repetido reaproveita a consulta em andamento');
  perform set_config('teste.q1', r->>'consulta_id', false);
end $$;
reset role;
do $$ declare e public.dfp_eventos_saida; v jsonb; r jsonb; begin
  select * into e from public.dfp_eventos_saida where evento_tipo = 'sei.processo_consultar' and payload->>'consulta_id' = current_setting('teste.q1');
  perform teste.verdade(e.id is not null and e.entidade_id is null and e.payload->>'protocolo' = 'NIT-050133/001234/2026' and e.payload->>'id_unidade' = '110000001'
    and exists (select 1 from public.dfp_auditoria where acao = 'SEI_PROCESSO_CONSULTADO' and entidade_id = current_setting('teste.q1')),
    'consulta enfileirada para o executor (sem documento), auditada');
  v := teste.puxar19('con_t19_sei');
  r := teste.ret19('con_t19_sei', teste.env19('sei.processo_consultado', null, e.evento_uuid, '{"existe": true, "protocolo_formatado": "NIT-050133/001234/2026",
    "especificacao": "Denúncia de João, CPF 529.982.247-25, sobre bar com mesas no passeio",
    "interessados": [{"nome": "JOAO DA SILVA", "cpf": "52998224725"}, {"nome": "BAR DO EXEMPLO LTDA", "cnpj": "19.000.071/0001-71"}],
    "tipo_procedimento": {"id": "100", "nome": "Denúncia: posturas"}, "assuntos": [{"codigo": "01.02", "descricao": "Posturas"}],
    "observacoes": [{"descricao": "Reclamante 111.444.777-35 pede sigilo", "unidade": {"sigla": "NIT/OUV"}}],
    "unidades_abertas": [{"sigla": "NIT/SMF/FIPO", "descricao": "Fiscalização de Posturas"}], "link_acesso": "https://sei-leste.exemplo.test/sei/processo/1234",
    "andamento_geracao": {"data_hora": "20/11/2026 09:00:00", "unidade": {"sigla": "NIT/OUV"}}}'));
  perform teste.verdade(r->>'resultado' = 'APLICADO', 'resposta da consulta aplicada');
end $$;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_sei_consulta_resultado(current_setting('teste.q1')::uuid);
  perform teste.verdade(r->>'status' = 'CONCLUIDA' and r->'resultado'->'interessados' = '[{"nome": "BAR DO EXEMPLO LTDA", "cnpj": "19000071000171"}]'::jsonb
    and (r->'resultado'->>'interessados_omitidos')::integer = 1 and r->'resultado'->>'especificacao' like '%***.***.***-**%'
    and r::text !~ '52998224725' and r::text !~ '529[.]982' and r::text !~* 'joao' and r::text !~ '111[.]444'
    and r->'resultado'->'tipo_procedimento'->>'nome' = 'Denúncia: posturas' and r->'resultado'->'unidades_abertas'->0->>'sigla' = 'NIT/SMF/FIPO',
    'resultado para a Nova Demanda: só a PJ (razão social + CNPJ), sem o cidadão (PF descartada), CPF mascarado nos textos, tipo, assuntos e unidades abertas');
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_fb', false);
set role authenticated;
select teste.deve_falhar(format('select public.dfp_sei_consulta_resultado(%L::uuid)', current_setting('teste.q1')), 'não encontrada');
do $$ declare r jsonb; begin
  r := public.dfp_sei_consultar_processo('NIT-050133/001234/2026');
  perform teste.verdade((r->>'cache')::boolean and r->>'status' = 'CONCLUIDA' and r->'resultado'->>'protocolo' = 'NIT-050133/001234/2026',
    'mesma consulta logo depois (outro fiscal): resposta do cache de 10 minutos, sem novo pedido ao SEI');
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select (public.dfp_sei_consulta_resultado(current_setting('teste.q1')::uuid)->>'status') = 'CONCLUIDA';
reset role;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ begin perform set_config('teste.q2', public.dfp_sei_consultar_processo('NIT-050133/004321/2026')->>'consulta_id', false); end $$;
reset role;
do $$ declare e public.dfp_eventos_saida; begin
  select * into e from public.dfp_eventos_saida where evento_tipo = 'sei.processo_consultar' and payload->>'consulta_id' = current_setting('teste.q2');
  perform teste.puxar19('con_t19_sei');
  perform teste.ret19('con_t19_sei', teste.env19('sei.processo_consultado', null, e.evento_uuid, '{"existe": false}'));
  perform teste.verdade((select situacao from public.dfp_sei_consultas where id = current_setting('teste.q2')::uuid) = 'NAO_ENCONTRADO', 'processo inexistente: NAO_ENCONTRADO');
end $$;
update public.dfp_conectores set config = config || '{"consulta_limite_hora_usuario": 2}' where id = 'con_t19_sei';
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_sei_consultar_processo('NIT-050133/005555/2026')$q$, 'limite de buscas');
reset role;
select set_config('request.jwt.claim.sub', :'uid_m_fis', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_sei_consultar_processo('NIT-050133/001234/2026')$q$, 'não incluído no plano');
reset role;

-- ------------------------------------------------------------------ 12. pausa, catch-up, enviar_desde e rotina
select app.integracao_pausar('con_t19_sei', 'teste 19: acesso negado simulado', 'teste', true);
select teste.assinar19('t19_c1');
do $$ begin
  perform teste.verdade(not exists (select 1 from public.dfp_sei_documentos where documento_id = 't19_c1'), 'conector pausado: nada é preparado para gravar no SEI');
end $$;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select (public.dfp_admin_retomar_conector('con_t19_sei')->>'pausado')::boolean = false;
reset role;
-- itens velhos para a rotina: comando sem processo há 31 dias; bloco de assinatura parado há 5 dias; consultas antigas
insert into public.dfp_sei_comandos (tenant_id, conector_id, documento_id, acao, tipo, chave, dados, situacao, criado_em)
values ('niteroi-rj', 'con_t19_sei', 't19_r1', 'andamento_lancar', 'TESTE', 'niteroi-rj:t19_r1:sei.andamento:TESTE:v1', '{}', 'AGUARDANDO', now() - interval '31 days');
insert into public.dfp_sei_documentos (tenant_id, conector_id, documento_id, papel, tipo_sei, situacao, incluido_em, id_bloco)
values ('niteroi-rj', 'con_t19_sei', 't19_c1', 'ATO', 'G', 'EM_BLOCO', now() - interval '5 days', '78');
insert into public.dfp_sei_consultas (tenant_id, conector_id, solicitado_por, protocolo, situacao, solicitado_em) values
  ('niteroi-rj', 'con_t19_sei', 'u_fa', 'NIT-050133/000011/2026', 'PENDENTE', now() - interval '11 minutes'),
  ('niteroi-rj', 'con_t19_sei', 'u_fa', 'NIT-050133/000012/2026', 'CONCLUIDA', now() - interval '8 days');
set role service_role;
select (public.dfp_srv_integracao_rotina()->'sei_rotina'->>'ok')::boolean;
reset role;
do $$ begin
  perform teste.verdade((teste.ev19('t19_c1', 'sei.documento_registrar')).status = 'PENDENTE'
    and exists (select 1 from public.dfp_sei_documentos where documento_id = 't19_c1' and papel = 'ATO' and tipo_sei = 'R' and evento_saida_id is not null),
    'conector retomado: a rotina envia o ato assinado durante a pausa (catch-up), sem depender do gatilho');
  perform teste.verdade(not exists (select 1 from public.dfp_sei_documentos where documento_id = 't19_p0'),
    'ato assinado ANTES da homologação continua fora (enviar_desde = homologação)');
  perform teste.verdade((select situacao from public.dfp_sei_comandos where chave = 'niteroi-rj:t19_r1:sei.andamento:TESTE:v1') = 'DESCARTADO',
    'andamento que nunca teve processo conhecido expira (comandos_validade_dias)');
  perform teste.verdade(exists (select 1 from public.dfp_integracao_pendencias where documento_id = 't19_c1' and tipo = 'SEI_BLOCO_SEM_ASSINATURA' and status = 'ABERTA'),
    'documento parado no bloco de assinatura do SEI há mais de 3 dias → lembrete (pendência)');
  perform teste.verdade((select situacao from public.dfp_sei_consultas where protocolo = 'NIT-050133/000011/2026') = 'EXPIRADA'
    and not exists (select 1 from public.dfp_sei_consultas where protocolo = 'NIT-050133/000012/2026'),
    'consultas da importação: sem resposta em 10 min expiram; com mais de 7 dias são apagadas (LGPD)');
end $$;
update public.dfp_conectores set config = config || jsonb_build_object('enviar_desde', to_char(current_date - 30, 'YYYY-MM-DD')) where id = 'con_t19_sei';
set role service_role;
select public.dfp_srv_integracao_rotina() is not null;
reset role;
do $$ begin
  perform teste.verdade((teste.ev19('t19_p0', 'sei.documento_registrar')).id is not null, 'com enviar_desde anterior, a rotina manda os atos assinados desde então (carga inicial)');
end $$;

-- ------------------------------------------------------------------ 13. detalhe, pendências, RLS, isolamento, legado, estrutura
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ declare r jsonb; c jsonb; i jsonb; begin
  r := public.dfp_sei_documento('t19_p1');
  perform teste.verdade(r->'processo'->>'protocolo' = 'NIT-050133/001001/2026' and r->'processo'->>'concluido_em' is not null
    and (select count(*) from jsonb_array_elements(r->'documentos') x where x->>'situacao' = 'INCLUIDO') = 2 and jsonb_array_length(r->'comandos') = 3
    and r::text !~ '"payload"' and r::text !~ '11144477735',
    'detalhe do documento › SEI (fiscal autor): processo, documentos incluídos e andamentos, sem payload');
  c := public.dfp_sei_capacidades();
  perform teste.verdade((c->>'modulo')::boolean and c->>'modo' = 'PULL' and (c->>'consulta')::boolean and (c->>'envio_automatico')::boolean
    and c->'numeracao'->>'preset' = 'SEI_LESTE' and c->'numeracao'->>'origem' = 'conector',
    'capacidades para o app: busca no SEI e envio automático disponíveis; numeração do conector');
  i := public.dfp_documento_integracoes('t19_p1');
  perform teste.verdade((i->'vinculos')::text like '%0088001%' and (i->'vinculos')::text like '%NIT-050133/001001/2026%', 'detalhe da integração (A) mostra o vínculo SEI do documento');
  perform teste.verdade((select count(*) from public.dfp_sei_processos) = 0 and (select count(*) from public.dfp_sei_documentos) = 0,
    'RLS: o fiscal não lê as tabelas do SEI diretamente (só pelas RPCs, dos próprios documentos)');
end $$;
select teste.deve_falhar($q$select count(*) from public.dfp_sei_consultas$q$, 'permission denied');
reset role;
select set_config('request.jwt.claim.sub', :'uid_fb', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_sei_documento('t19_p1')$q$, 'não encontrado');
do $$ begin
  perform teste.verdade(not exists (select 1 from jsonb_array_elements(public.dfp_sei_pendentes()) x where x->>'documento_id' like 't19_%'),
    'pendências do SEI do fiscal B não mostram documentos do fiscal A');
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ declare p jsonb; begin
  perform teste.verdade((select count(*) from public.dfp_sei_processos where tenant_id = 'niteroi-rj') >= 7, 'RLS: a chefia lê os processos SEI do município');
  p := public.dfp_admin_integracao_painel('con_t19_sei');
  perform teste.verdade(exists (select 1 from jsonb_array_elements(p->'pendencias') x where x->>'tipo' = 'SEI_PROCESSO_INEXISTENTE' and x->>'titulo' = 'Processo SEI informado não encontrado'
                                  and (x->'acoes')::text like '%INFORMAR_PROTOCOLO_SEI%')
    and exists (select 1 from jsonb_array_elements(p->'pendencias') x where x->>'tipo' = 'SEI_BLOCO_SEM_ASSINATURA'),
    'painel da integração (A) mostra as pendências do SEI com título, orientação e ações');
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_m_adm', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_sei_informar_processo('t19_p1', 'NIT-050133/001001/2026')$q$, 'não incluído no plano');
select teste.deve_falhar($q$select public.dfp_admin_servidor_sei('u_fa', 'x.y')$q$, 'não incluído no plano');
reset role;
do $$ declare v_pid bigint; begin
  -- o mesmo número em outro município da instância é OUTRO registro; vincular documento de um município ao processo do outro é barrado
  v_pid := app.sei_vincular_processo('demo-teste', 'con_t19_demo', null, 'NIT-050133/001001/2026', 'INFORMADO_MANUAL');
  perform teste.verdade((select count(*) from public.dfp_sei_processos where protocolo_formatado = 'NIT-050133/001001/2026') = 2, 'processos isolados por município');
  perform teste.deve_falhar(format($q$insert into public.dfp_sei_processo_documentos (documento_id, tenant_id, processo_id, origem) values ('t19_c1', 'niteroi-rj', %s, 'INFORMADO_MANUAL')$q$, v_pid),
    'outro município');
  perform teste.deve_falhar($q$select app.sei_vincular_processo('demo-teste', 'con_t19_demo', 't19_c1', 'NIT-050133/009999/2026', 'INFORMADO_MANUAL')$q$, 'outro município');
end $$;
-- processo informado enquanto a abertura ainda está na fila: o envio antigo é descartado e o documento vai ao processo informado
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
-- (revisão da 2.14) com o envio automático, o fiscal indica o processo de um documento que ainda não saiu, mas não confirma a inclusão
select teste.deve_falhar($q$select public.dfp_sei_informar_processo('t19_c1', 'NIT-050133/001981/2026', '{"documento_formatado": "0000001"}')$q$, 'é da chefia');
select teste.deve_falhar($q$select public.dfp_sei_informar_processo('t19_c1', 'NIT-050133/001981/2026', '{"id_documento": "999"}')$q$, 'é da chefia');
select (public.dfp_sei_informar_processo('t19_c1', 'NIT-050133/001981/2026')->>'protocolo') = 'NIT-050133/001981/2026';
reset role;
do $$ begin
  perform teste.verdade((select count(*) from public.dfp_eventos_saida where entidade_id = 't19_c1' and evento_tipo = 'sei.documento_registrar' and status = 'DESCARTADO'
                          and payload->'processo'->'abrir' is not null) = 1
    and (teste.ev19('t19_c1', 'sei.documento_registrar')).status = 'PENDENTE'
    and (teste.ev19('t19_c1', 'sei.documento_registrar')).payload->'processo'->>'protocolo' = 'NIT-050133/001981/2026'
    and (select abre_processo from public.dfp_sei_documentos where documento_id = 't19_c1' and papel = 'ATO' and tipo_sei = 'R') = false,
    'processo informado com a abertura ainda na fila: o pedido de abrir é descartado e o documento vai ao processo informado (sem processo duplicado)');
end $$;
-- WSDL da instância alterado depois da homologação: novo aceite (S1 / sei-ws.md §13.1)
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select (public.dfp_admin_solicitar_diagnostico('con_t19_sei')->>'status') = 'PENDENTE';
reset role;
do $$ declare v jsonb; e public.dfp_eventos_saida; c public.dfp_conectores; begin
  v := teste.puxar19('con_t19_sei');
  select * into e from public.dfp_eventos_saida where conector_id = 'con_t19_sei' and evento_tipo = 'sei.descoberta_solicitada' order by id desc limit 1;
  perform teste.ret19('con_t19_sei', teste.env19('sei.descoberta', null, e.evento_uuid, jsonb_build_object('contrato_ok', true, 'wsdl_sha256', repeat('a', 64),
    'versao_sei', '5.1.0', 'unidades', jsonb_build_array(jsonb_build_object('id', '110000001', 'sigla', 'NIT/SMF/FIPO'), jsonb_build_object('id', '110000002', 'sigla', 'NIT/SMF/JUR')))));
  select * into c from public.dfp_conectores where id = 'con_t19_sei';
  perform teste.verdade(c.config->>'contrato_wsdl_sha256' = repeat('a', 64) and not (c.config ? 'homologado_em') and not app.sei_escrita_liberada(c)
    and exists (select 1 from public.dfp_auditoria where acao = 'CONECTOR_HOMOLOGACAO_REVOGADA' and entidade_id = 'con_t19_sei' and detalhes->>'motivo' like 'WSDL%')
    and exists (select 1 from public.dfp_integracao_pendencias where conector_id = 'con_t19_sei' and tipo = 'CONFIG_INVALIDA' and status = 'ABERTA' and mensagem like '%homologue de novo%'),
    'WSDL da instância mudou depois da homologação: homologação revogada (auditada), gravação suspensa até o novo aceite');
end $$;
-- legado (2.13): sem conector SEI v2 ativo, o middleware PUSH continua — agora com pedido único (B7)
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select (public.dfp_admin_salvar_conector('{"id": "con_t19_sei", "ativo": false}')->>'ativo')::boolean = false;
reset role;
update public.tenants set settings = settings || '{"sei": {"ativo": true, "url": "https://sei.exemplo.test", "unidade": "DFP", "segredo": "nao-deve-sair"}}' where slug = 'niteroi-rj';
insert into public.dfp_conectores (id, tenant_id, tipo, nome, endpoint_url, eventos, ativo, sistema, modo)
values ('con_t19_leg', 'niteroi-rj', 'SEI', 'Middleware SEI (legado)', 'https://sei-middleware.exemplo.test/dfp', '{}', true, 'SEI', 'PUSH');
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select (public.dfp_sei_solicitar_assinatura('t19_l1')->>'solicitado')::boolean;
select teste.deve_falhar($q$select public.dfp_sei_solicitar_assinatura('t19_l1')$q$, 'já solicitada');
reset role;
set role service_role;
select (public.dfp_srv_sei_assinatura('niteroi-rj', 't19_l1', '0012345', 'FISCAL A', now())->>'assinatura_meio') = 'SEI';
reset role;
-- transição: o corpo antigo do middleware convertido em envelope sei.documento_assinado (sei-retorno) segue as regras da L-05
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select (public.dfp_sei_solicitar_assinatura('t19_l2')->>'solicitado')::boolean;
reset role;
do $$ declare r jsonb; v_dh text := to_char(now() - interval '1 hour', 'YYYY-MM-DD"T"HH24:MI:SS') || '-03:00'; begin
  r := teste.ret19('con_t19_leg', teste.env19('sei.documento_assinado', 't19_l2', null, jsonb_build_object('documento_formatado', '0012346', 'acao', 'ASSINATURA',
         'legado', true, 'assinaturas', jsonb_build_array(jsonb_build_object('nome', 'FISCAL A', 'data_hora', v_dh)))));
  perform teste.verdade(r->>'resultado' = 'PENDENCIA' and (select assinatura_meio is null from public.dfp_documentos where id = 't19_l2'),
    'transição: retorno do middleware legado sem a sigla do fiscal não reconhece a autoria (L-05) — vai para a chefia');
  r := teste.ret19('con_t19_leg', teste.env19('sei.documento_assinado', 't19_l2', null, jsonb_build_object('documento_formatado', '0012346', 'acao', 'ASSINATURA',
         'legado', true, 'assinaturas', jsonb_build_array(jsonb_build_object('nome', 'FISCAL A', 'sigla', 'fiscal.a', 'id_usuario', '9001', 'data_hora', v_dh)))));
  perform teste.verdade(r->>'resultado' = 'APLICADO' and (select assinatura_meio || '|' || sei_protocolo from public.dfp_documentos where id = 't19_l2') = 'SEI|0012346',
    'transição: com a sigla e o id do fiscal no SEI, a assinatura vinda do middleware legado é registrada');
end $$;
do $$ declare e public.dfp_eventos_saida; begin
  e := teste.ev19('t19_l1', 'documento.assinatura_sei_solicitada');
  perform teste.verdade(e.versao = 1 and e.conector_id = 'con_t19_leg' and e.payload->'sei'->>'url' = 'https://sei.exemplo.test' and e.payload::text !~ 'nao-deve-sair'
    and (select assinatura_meio from public.dfp_documentos where id = 't19_l1') = 'SEI',
    'sem conector v2: fluxo legado do middleware (PUSH) preservado, pedido único, sem segredo no evento');
end $$;
-- estrutura e segurança
do $$
declare v text; n integer;
begin
  select count(*) into n from pg_class c join pg_namespace s on s.oid = c.relnamespace
   where s.nspname = 'public' and c.relname in ('dfp_sei_presets', 'dfp_sei_processos', 'dfp_sei_processo_documentos', 'dfp_sei_documentos', 'dfp_sei_comandos', 'dfp_sei_consultas')
     and c.relrowsecurity and exists (select 1 from pg_trigger t where t.tgrelid = c.oid and t.tgname = 'zz_trava_sandbox');
  perform teste.verdade(n = 6, 'RLS e trava do ambiente de testes nas 6 tabelas novas do SEI');
  select string_agg(p.oid::regprocedure::text, ', ') into v from pg_proc p join pg_namespace s on s.oid = p.pronamespace
   where ((s.nspname = 'app' and (p.proname like 'sei\_%' or p.proname in ('integracao_aplicar_sei', 'integracao_regerar_payload_sei', 'integracao_evento_descartado_sei',
            'integracao_resolver_pendencia_sei', 'validar_config_sei_extra', 'documentos_sei', 'conectores_sei_isolamento', 'conectores_segredos_sei_chave')))
      or (s.nspname = 'public' and (p.proname like 'dfp\_sei\_%' or p.proname in ('dfp_srv_sei_assinatura', 'dfp_admin_servidor_sei', 'dfp_admin_sei_descoberta', 'dfp_admin_sei_importar_feriados'))))
     and (not coalesce(p.proconfig @> array['search_path=""'], false)
          or exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a where a.grantee = 0 and a.privilege_type = 'EXECUTE')
          or has_function_privilege('anon', p.oid, 'execute'));
  perform teste.verdade(v is null, 'funções do SEI com search_path vazio e nada para PUBLIC/anônimo' || coalesce(' — ' || v, ''));
  select string_agg(p.oid::regprocedure::text, ', ') into v from pg_proc p join pg_namespace s on s.oid = p.pronamespace
   where s.nspname = 'app' and (p.proname like 'sei\_%' or p.proname like 'integracao\_%\_sei') and has_function_privilege('authenticated', p.oid, 'execute');
  perform teste.verdade(v is null, 'funções internas do SEI fora do alcance do app' || coalesce(' — ' || v, ''));
  perform teste.verdade(has_function_privilege('authenticated', 'public.dfp_sei_informar_processo(text, text, jsonb)', 'execute')
    and has_function_privilege('authenticated', 'public.dfp_sei_consultar_processo(text)', 'execute')
    and not has_function_privilege('authenticated', 'public.dfp_srv_sei_assinatura(text, jsonb)', 'execute')
    and not has_function_privilege('authenticated', 'public.dfp_srv_sei_assinatura(text, text, text, text, timestamptz)', 'execute')
    and has_function_privilege('service_role', 'public.dfp_srv_sei_assinatura(text, jsonb)', 'execute')
    and not has_table_privilege('authenticated', 'public.dfp_sei_consultas', 'select') and not has_table_privilege('authenticated', 'public.dfp_sei_documentos', 'insert')
    and has_table_privilege('authenticated', 'public.dfp_sei_presets', 'select')
    and not has_sequence_privilege('authenticated', pg_get_serial_sequence('public.dfp_sei_documentos', 'id'), 'usage'),
    'privilégios: RPCs do app para usuários logados; retorno de assinatura só do serviço; consultas, escrita e sequências fora do app');
  select string_agg(p.oid::regprocedure::text, ', ') into v from pg_proc p join pg_namespace s on s.oid = p.pronamespace
   where s.nspname in ('app', 'public') and (p.proname like 'sei\_%' or p.proname like 'dfp\_sei\_%' or p.proname like 'dfp_admin_sei%')
     and not p.prosecdef and p.proname not in ('sei_normalizar', 'sei_mascarar', 'sei_cfg', 'sei_cfg_id', 'sei_cfg_rotulo', 'sei_tipo_rotulo', 'sei_meio_rotulo',
                                                 'sei_granularidade', 'sei_minimizar_consulta');
  perform teste.verdade(v is null, 'SECURITY DEFINER em todas as funções do SEI que leem tabelas' || coalesce(' — ' || v, ''));
end $$;
-- migração reaplicada 2x com dados: nada duplica nem se perde
create temp table t19_antes as
select (select count(*) from public.dfp_sei_processos) p, (select count(*) from public.dfp_sei_documentos) d, (select count(*) from public.dfp_sei_comandos) c,
       (select count(*) from public.dfp_sei_presets) pr, (select count(*) from public.dfp_integracao_pendencia_tipos) pt,
       (select config from public.dfp_conectores where id = 'con_t19_sei') cfg, (select sei_sigla from public.dfp_servidores where id = 'u_fa') sig;
\ir ../migrations/20261213000300_integracao_sei.sql
\ir ../migrations/20261213000300_integracao_sei.sql
do $$ begin
  perform teste.verdade((select (p, d, c, pr, pt, cfg, sig) = ((select count(*) from public.dfp_sei_processos), (select count(*) from public.dfp_sei_documentos),
          (select count(*) from public.dfp_sei_comandos), (select count(*) from public.dfp_sei_presets), (select count(*) from public.dfp_integracao_pendencia_tipos),
          (select config from public.dfp_conectores where id = 'con_t19_sei'), (select sei_sigla from public.dfp_servidores where id = 'u_fa')) from t19_antes),
    'migração C reaplicada 2x com dados: nada duplica nem se perde (processos, documentos, comandos, presets, catálogos, configuração, sigla)');
end $$;

rollback;
do $$ begin
  if exists (select 1 from public.dfp_sei_processos) or exists (select 1 from public.dfp_conectores where id like 'con_t19_%')
     or exists (select 1 from public.dfp_documentos where id like 't19_%') then
    raise exception 'FALHOU: teste 19 deixou dados';
  end if;
  raise notice 'ok: teste 19 desfeito por inteiro (banco devolvido como estava)';
end $$;
