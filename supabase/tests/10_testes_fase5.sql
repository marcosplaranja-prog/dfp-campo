-- =====================================================================
-- Testes da FASE 5 — módulos estratégicos e RLS por feature flag: dossiê/reincidência, ciência e revistoria,
-- portal de autorregularização (anônimo por token), cadeia de custódia, contencioso, campanhas.
-- Roda depois de 09 (fiscal A, coordenador e admin de Niterói; documentos da Fase 3).
-- =====================================================================
\set ON_ERROR_STOP 1
\set uid_admin '11111111-1111-1111-1111-111111111111'
\set uid_coord '22222222-2222-2222-2222-222222222222'
\set uid_fa    '33333333-3333-3333-3333-333333333333'

reset role;
select set_config('request.jwt.claim.sub', '', false);
update public.tenant_feature_overrides o set enabled = true from public.tenants t where t.id = o.tenant_id and t.slug = 'niteroi-rj';
create or replace function teste.modulo(p_key text, p_on boolean) returns void language sql security definer set search_path = '' as $$
  update public.tenant_feature_overrides o set enabled = p_on from public.tenants t where t.id = o.tenant_id and t.slug = 'niteroi-rj' and o.feature_key = p_key $$;

-- duas intimações do fiscal A: uma para o dossiê (vencida) e outra para ciência + portal
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select public.dfp_reservar_talao('INTIMAÇÃO', 3) is not null;
do $$
declare r jsonb;
begin
  r := public.dfp_emitir_documento(teste.doc('INTIMAÇÃO', '{"id": "doc5_dossie", "razao": "Oficina Dossiê", "endereco": "Rua Dossiê, 5", "cnpj": "", "inscricao": "555.001-1", "exigencia": "Retirar a oficina do passeio", "baseLegal": "Art. 1º da Lei 9999/2020", "prazo": "5", "fato": "Oficina mecânica funcionando no passeio", "sancaoPrevista": "Art. 3º da Lei 9999/2020"}'));
  r := public.dfp_emitir_documento(teste.doc('INTIMAÇÃO', '{"id": "doc5_ciencia", "razao": "Loja Ciência", "endereco": "Rua Ciência, 9", "cnpj": "", "inscricao": "555.002-2", "exigencia": "Apresentar alvará de funcionamento", "baseLegal": "Art. 2º da Lei 9999/2020", "prazo": "10", "fato": "Loja funcionando sem alvará visível", "sancaoPrevista": "Art. 3º da Lei 9999/2020"}'));
  r := public.dfp_emitir_documento(teste.doc('INTIMAÇÃO', '{"id": "doc5_edital", "razao": "Bar Edital", "endereco": "Rua Edital, 1", "cnpj": "", "inscricao": "555.003-3", "exigencia": "Retirar a churrasqueira do passeio", "baseLegal": "Art. 2º da Lei 9999/2020", "prazo": "10", "fato": "Churrasqueira instalada no passeio público", "sancaoPrevista": "Art. 3º da Lei 9999/2020"}'));
end $$;
reset role;
set session_replication_role = replica;
update public.dfp_documentos set emitido_em = now() - interval '20 days' where id = 'doc5_dossie';
update public.dfp_documentos set emitido_em = now() - interval '5 days' where id = 'doc5_ciencia';
set session_replication_role = origin;
-- a intimação do dossiê foi entregue há 15 dias (prazo de 5): já venceu
select teste.dar_ciencia('doc5_dossie', current_date - 15) is not null;

-- ---------------------------------------------------------------- 1. Dossiê do alvo & reincidência
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.dfp_dossie(null, null, null, 'RUA DOSSIE, 5');
  if r->'alvo' is null then raise exception 'FALHOU: alvo não resolvido pelo endereço normalizado'; end if;
  if jsonb_array_length(r->'alertas'->'intimacoes_vencidas') <> 1 or (r->'alertas'->'intimacoes_vencidas'->0->>'id') <> 'doc5_dossie' then
    raise exception 'FALHOU: alerta de intimação vencida %', r->'alertas'; end if;
  if not (r->'alertas'->>'reincidente')::boolean then raise exception 'FALHOU: alvo intimado nos últimos 12 meses é reincidente'; end if;
  if not exists (select 1 from jsonb_array_elements(r->'linha_tempo') x where x->>'tipo' = 'INTIMAÇÃO' and (x->>'vencida')::boolean) then
    raise exception 'FALHOU: linha do tempo sem a intimação vencida'; end if;
  r := public.dfp_dossie(null, '91.000.001/0001-91', null, null);
  if not exists (select 1 from jsonb_array_elements(r->'linha_tempo') x where x->>'id' = 'd4_1') then raise exception 'FALHOU: dossiê por CNPJ (demanda d4_1)'; end if;
  raise notice 'ok: dossiê — alvo único por CNPJ/endereço, linha do tempo e alerta de intimação vencida (habilita a hipótese A)';
end $$;

-- ---------------------------------------------------------------- 2. Ciência, prazos & revistoria
-- v2.10: ciência só pela entrega do documento ASSINADO; recusa não é ciência (o registro avulso aceita só o Domicílio Eletrônico)
select teste.deve_falhar($q$select public.dfp_entrega_ar('doc5_ciencia', 'POSTADO', jsonb_build_object('codigo_ar', 'AB123456789BR', 'data_postagem', current_date - 4))$q$, 'não foi assinado');
reset role;
update public.dfp_documentos set assinatura_meio = 'GOVBR', entrega_situacao = 'PRONTO_PARA_ENTREGA' where id in ('doc5_ciencia', 'doc5_edital');
insert into storage.objects (bucket_id, name, owner_id) values ('dfp-documentos', 'niteroi-rj/ciencia/doc5_ciencia_ar.jpg', '33333333-3333-3333-3333-333333333333'),
  ('dfp-documentos', 'niteroi-rj/ciencia/doc5_edital_ar.jpg', '33333333-3333-3333-3333-333333333333');
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_registrar_ciencia('doc5_ciencia', 'RECUSA_TESTEMUNHA', current_date, '{}')$q$, 'pela entrega do documento');
select teste.deve_falhar($q$select public.dfp_entrega_ar('doc5_ciencia', 'POSTADO', jsonb_build_object('codigo_ar', '123', 'data_postagem', current_date - 4))$q$, 'código do AR');
do $$
declare r jsonb;
begin
  perform public.dfp_entrega_ar('doc5_ciencia', 'POSTADO', jsonb_build_object('codigo_ar', 'AB123456789BR', 'data_postagem', current_date - 4, 'endereco_origem', 'ATO'));
  r := public.dfp_entrega_ar('doc5_ciencia', 'RECEBIDO', jsonb_build_object('data_ar', current_date - 2, 'recebedor', 'Maria Recebedora', 'eh_titular', false,
         'comprovante_path', 'niteroi-rj/ciencia/doc5_ciencia_ar.jpg', 'comprovante_sha256', repeat('e', 64)));
  if length(r->>'hash_sha256') <> 64 or r->>'nivel' <> 'AR' or r->>'qualidade' <> 'TERCEIRO_NO_DOMICILIO' then raise exception 'FALHOU: ciência por AR %', r; end if;
  -- v2.11: o prazo começa no 1º dia útil seguinte à ciência
  if (r->>'prazo_inicio')::date <= current_date - 2 or extract(isodow from (r->>'prazo_inicio')::date) > 5
     or (r->>'revistoria_em')::date <> (public.dfp_calcular_vencimento(10, (r->>'prazo_inicio')::date - 1)->>'vencimento')::date then
    raise exception 'FALHOU: prazo da intimação recontado da ciência por AR %', r; end if;
  -- recusa não é ciência: segue por AR; AR frustrado (ausente) + recusa pessoal = pressupostos do edital
  perform public.dfp_entrega_recusa('doc5_edital', 'AR', 'Responsável recusou receber às 10h, identificou-se como gerente');
  perform public.dfp_entrega_ar('doc5_edital', 'POSTADO', jsonb_build_object('codigo_ar', 'AB123456780BR', 'data_postagem', current_date, 'endereco_origem', 'ATO'));
  r := public.dfp_entrega_ar('doc5_edital', 'DEVOLVIDO', jsonb_build_object('motivo', 'AUSENTE', 'comprovante_path', 'niteroi-rj/ciencia/doc5_edital_ar.jpg', 'comprovante_sha256', repeat('e', 64)));
  if r->>'situacao' <> 'AGUARDANDO_EDITAL' then raise exception 'FALHOU: AR frustrado após recusa %', r; end if;
  raise notice 'ok: ciência por AR (terceiro no domicílio) com hash e prazo do 1º dia útil seguinte; recusa → AR frustrado → edital';
end $$;
select teste.deve_falhar($q$update public.dfp_ciencias set meio = 'PRESENCIAL'$q$, null);
reset role;
select teste.deve_falhar($q$update public.dfp_ciencias set meio = 'PRESENCIAL'$q$, 'gravação única');
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb;
begin
  -- v2.11: o extrato só lista edital AUTORIZADO pela chefia (pressupostos + fundamentação + despacho ou SEI)
  perform public.dfp_entrega_edital_autorizar('doc5_edital', '{"fundamentacao": "Recusa pessoal registrada e AR devolvido por ausência do destinatário", "sei_protocolo": "0099887/2026"}');
  r := public.dfp_edital_extrato(null, null);
  if exists (select 1 from jsonb_array_elements(r) x where x->>'id' in ('doc5_ciencia', 'doc5_dossie')) then raise exception 'FALHOU: ato com ciência não vai para edital'; end if;
  if not exists (select 1 from jsonb_array_elements(r) x where x->>'id' = 'doc5_edital') then raise exception 'FALHOU: ato recusado (aguardando edital) deveria ir para o extrato'; end if;
  raise notice 'ok: extrato para edital no Diário Oficial só com atos aguardando edital (recusa ou AR frustrado)';
end $$;
reset role;

-- ---------------------------------------------------------------- 3. Portal de autorregularização (QR)
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select (public.dfp_portal_ativar('doc5_ciencia', repeat('ab', 16))->>'ativo')::boolean;
reset role;
select set_config('request.jwt.claim.sub', '', false);
set role anon;
select teste.deve_falhar($q$select public.dfp_portal_consultar('0000')$q$, 'inválido');
select teste.deve_falhar($q$select public.dfp_portal_enviar(repeat('ab', 16), 'PRORROGACAO', 'Preciso de mais prazo', '', null, '[]')$q$, 'quantos dias');
do $$
declare r jsonb;
begin
  r := public.dfp_portal_consultar(repeat('ab', 16));
  if r->>'tipo' <> 'INTIMAÇÃO' or r->>'exigencia' <> 'Apresentar alvará de funcionamento' then raise exception 'FALHOU: consulta pública %', r; end if;
  r := public.dfp_portal_enviar(repeat('ab', 16), 'PRORROGACAO', 'O alvará está em análise na prefeitura', 'contato@exemplo.test', 15, '[]');
  r := public.dfp_portal_enviar(repeat('ab', 16), 'COMPROVANTE', 'Alvará emitido, segue foto', '', null,
         '[{"nome": "alvara.png", "mime": "image/png", "base64": "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="}]');
  if length(r->>'protocolo') <> 10 then raise exception 'FALHOU: protocolo do envio'; end if;
  raise notice 'ok: portal público por token — consulta e envios (prorrogação e comprovante com foto) sem login';
end $$;
select teste.deve_falhar($q$select * from public.dfp_portal_envios$q$, 'permission denied');
reset role;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$
declare f jsonb := public.dfp_portal_fila('PENDENTE'); v_p uuid; v_c uuid; r jsonb; v_antes date;
begin
  if jsonb_array_length(f) <> 2 then raise exception 'FALHOU: fila de vistoria remota %', f; end if;
  select (x->>'id')::uuid into v_p from jsonb_array_elements(f) x where x->>'tipo' = 'PRORROGACAO';
  select (x->>'id')::uuid into v_c from jsonb_array_elements(f) x where x->>'tipo' = 'COMPROVANTE';
  if (public.dfp_portal_arquivo((select (x->'arquivos'->0->>'id')::uuid from jsonb_array_elements(f) x where x->>'tipo' = 'COMPROVANTE'))->>'mime') <> 'image/png' then
    raise exception 'FALHOU: arquivo do comprovante'; end if;
  select previsto_para into v_antes from public.dfp_revistorias where documento_id = 'doc5_ciencia';
  r := public.dfp_portal_decidir(v_p, true, 'Prorrogação concedida por 15 dias');
  if (r->>'revistoria_em')::date <> (public.dfp_calcular_vencimento(15, v_antes)->>'vencimento')::date then raise exception 'FALHOU: prorrogação deferida não moveu a revistoria %', r; end if;
  r := public.dfp_portal_decidir(v_c, true, 'Alvará conferido — cumprida');
  if r->>'revistoria' <> 'CUMPRIDA' then raise exception 'FALHOU: comprovante deferido deveria cumprir a revistoria %', r; end if;
  raise notice 'ok: vistoria remota — prorrogação move a revistoria e comprovante deferido a encerra como cumprida (sem deslocamento)';
end $$;
reset role;

-- ---------------------------------------------------------------- 4. Cadeia de custódia
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$
declare r jsonb; v uuid;
begin
  r := public.dfp_apreensao_registrar('{"deposito": "Depósito Central", "prazo_guarda_dias": 3, "itens": [{"descricao": "Mesas plásticas", "quantidade": 4}, {"descricao": "Cadeiras", "quantidade": 12, "lacre_numero": "AP-77"}]}');
  if r->>'numero' !~ '^AP-\d{4}-0001$' or length(r->>'hash_sha256') <> 64 then raise exception 'FALHOU: termo de apreensão %', r; end if;
  perform set_config('teste.apreensao', r->>'id', false);
  r := public.dfp_lacre_registrar('{"numero": "L-0001", "tipo": "INTERDICAO", "endereco": "Rua Dossiê, 5"}');
  raise notice 'ok: apreensão numerada AP-ano-seq com inventário, entrada no depósito com hash, lacre de interdição numerado';
end $$;
select teste.deve_falhar($q$select public.dfp_lacre_registrar('{"numero": "l-0001", "tipo": "EMBARGO"}')$q$, 'já foi utilizado');
select teste.deve_falhar($q$select public.dfp_custodia_registrar(current_setting('teste.apreensao')::uuid, 'DEVOLUCAO', 'Devolução ao proprietário', 'Fulano')$q$, 'chefia');
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_custodia_registrar(current_setting('teste.apreensao')::uuid, 'DEVOLUCAO', 'Devolução após regularização', '')$q$, 'quem recebeu');
do $$
declare r jsonb; p jsonb;
begin
  r := public.dfp_custodia_registrar(current_setting('teste.apreensao')::uuid, 'DEVOLUCAO', 'Devolução após pagamento da multa e regularização', 'João Proprietário');
  p := public.dfp_custodia_painel();
  if (select x->>'status' from jsonb_array_elements(p->'apreensoes') x where x->>'id' = current_setting('teste.apreensao')) <> 'DEVOLVIDO' then raise exception 'FALHOU: destinação'; end if;
  if (select jsonb_array_length(x->'eventos') from jsonb_array_elements(p->'apreensoes') x where x->>'id' = current_setting('teste.apreensao')) <> 2 then raise exception 'FALHOU: eventos'; end if;
  if not (p->>'cadeia_integra')::boolean then raise exception 'FALHOU: cadeia de hashes'; end if;
  if (select x->>'alerta_prazo' from jsonb_array_elements(p->'apreensoes') x where x->>'id' = current_setting('teste.apreensao')) <> 'false' then raise exception 'FALHOU: devolvido não alerta prazo'; end if;
  perform public.dfp_lacre_atualizar((select (x->>'id')::uuid from jsonb_array_elements(p->'lacres') x where x->>'numero' = 'L-0001'), 'REMOVIDO', 'Atividade regularizada');
  raise notice 'ok: termo de devolução encadeado (hash anterior → atual), cadeia íntegra, lacre removido com motivo';
end $$;
select teste.deve_falhar($q$select public.dfp_custodia_registrar(current_setting('teste.apreensao')::uuid, 'DESCARTE', 'Descarte dos bens apreendidos', '')$q$, 'já destinados');
reset role;
select teste.deve_falhar($q$delete from public.dfp_custodia_eventos$q$, 'gravação única');

-- ---------------------------------------------------------------- 5. Contencioso & pós-autuação
insert into public.dfp_conectores (id, tenant_id, tipo, nome, endpoint_url, eventos, ativo)
values ('con_trib', 'niteroi-rj', 'tributario', 'Sistema tributário (teste)', 'https://tributos.exemplo.test/multas', array['multa.*'], true) on conflict (id) do nothing;
select set_config('teste.auto1', (select id from public.dfp_documentos where tenant_id = 'niteroi-rj' and tipo = 'AUTO DE INFRAÇÃO' order by emitido_em limit 1), false);
select set_config('teste.auto2', (select id from public.dfp_documentos where tenant_id = 'niteroi-rj' and tipo = 'AUTO DE INFRAÇÃO' order by emitido_em desc limit 1), false);
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_contencioso_registrar(current_setting('teste.auto1'), 'PROT-1', current_date)$q$, 'chefia');
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb; v uuid; s text;
begin
  r := public.dfp_contencioso_registrar(current_setting('teste.auto1'), 'PROT-2026/001', current_date);
  if r->>'tipo' <> 'DEFESA' or (r->>'instancia')::int <> 1 then raise exception 'FALHOU: defesa em 1ª instância %', r; end if;
  v := (r->>'id')::uuid;
  select x->>'situacao' into s from jsonb_array_elements(public.dfp_contencioso_painel()->'autos') x where x->>'documento_id' = current_setting('teste.auto1');
  if s <> 'SUSPENSO' then raise exception 'FALHOU: defesa suspende a exigibilidade (%)', s; end if;
  begin perform public.dfp_contencioso_lancar(current_setting('teste.auto1')); raise exception 'FALHOU: lançou auto suspenso';
  exception when others then if sqlerrm like 'FALHOU%' then raise; end if; end;
  perform public.dfp_contencioso_decidir(v, 'IMPROCEDENTE', 'Defesa improcedente: infração comprovada por fotos e relatório.');
  r := public.dfp_contencioso_registrar(current_setting('teste.auto1'), 'PROT-2026/002', current_date);
  if r->>'tipo' <> 'RECURSO' or (r->>'instancia')::int <> 2 then raise exception 'FALHOU: recurso em 2ª instância %', r; end if;
  perform set_config('teste.recurso', r->>'id', false);
  raise notice 'ok: defesa (1ª instância) suspende a exigibilidade e impede o lançamento; recurso (2ª instância) após improcedência';
end $$;
select teste.deve_falhar($q$select public.dfp_contencioso_decidir(current_setting('teste.recurso')::uuid, 'IMPROCEDENTE', 'Recurso improcedente pelo coordenador')$q$, 'direção/conselho');
reset role;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$
declare r jsonb; s text;
begin
  perform public.dfp_contencioso_decidir(current_setting('teste.recurso')::uuid, 'IMPROCEDENTE', 'Recurso conhecido e não provido. Mantida a autuação.');
  -- 2.13.1 (correção E0): decisão sem ciência registrada não torna o auto definitivo — não lança (o lançamento é coberto no teste 16)
  select x->>'situacao' into s from jsonb_array_elements(public.dfp_contencioso_painel()->'autos') x where x->>'documento_id' = current_setting('teste.auto1');
  if s = 'DEFINITIVO' then raise exception 'FALHOU: decisão sem ciência virou DEFINITIVO'; end if;
  begin perform public.dfp_contencioso_lancar(current_setting('teste.auto1')); raise exception 'FALHOU: lançou auto decidido sem ciência da decisão';
  exception when others then if sqlerrm like 'FALHOU%' then raise; end if; end;
  r := public.dfp_contencioso_registrar(current_setting('teste.auto2'), 'PROT-2026/009', current_date);
  perform set_config('teste.proc_antigo', r->>'id', false);
  raise notice 'ok: recurso decidido pela direção; sem ciência da decisão o auto não é definitivo nem lançado';
end $$;
reset role;
set session_replication_role = replica;
update public.dfp_contencioso set ultima_movimentacao = now() - interval '1100 days' where id = current_setting('teste.proc_antigo')::uuid;
set session_replication_role = origin;
do $$ begin
  if (select count(*) from public.dfp_eventos_saida where evento_tipo = 'multa.definitiva' and entidade_id = current_setting('teste.auto1')) <> 0 then
    raise exception 'FALHOU: nada vai à fila do tributário antes da ciência da decisão'; end if;
end $$;
-- 2.14 (juridico A8; STJ Tema 1.294): "PRESCRITO" só com a lei municipal de prescrição intercorrente cadastrada (sem lei, o
-- painel mostra só o alerta de razoável duração). O teste cadastra a lei e devolve os parâmetros como estavam (vale com ou sem a 2.14).
select set_config('teste.cobranca10', coalesce(settings->'cobranca', 'null'::jsonb)::text, false) from public.tenants where slug = 'niteroi-rj';
update public.tenants set settings = jsonb_set(settings, '{cobranca}', coalesce(settings->'cobranca', '{}'::jsonb)
  || jsonb_build_object('fundamento', coalesce(settings->'cobranca'->'fundamento', '{}'::jsonb) || '{"lei_prescricao_intercorrente": "Lei Municipal de teste nº 1/2026"}'::jsonb))
 where slug = 'niteroi-rj';
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
do $$
declare v text;
begin
  select y->>'prescricao' into v from jsonb_array_elements(public.dfp_contencioso_painel()->'autos') x, jsonb_array_elements(x->'processos') y
   where y->>'id' = current_setting('teste.proc_antigo');
  if v <> 'PRESCRITO' then raise exception 'FALHOU: alerta de prescrição intercorrente (%)', v; end if;
  raise notice 'ok: processo parado há mais de 3 anos aparece como PRESCRITO (prescrição intercorrente)';
end $$;
reset role;
update public.tenants set settings = case when current_setting('teste.cobranca10') = 'null' then settings - 'cobranca'
                                         else jsonb_set(settings, '{cobranca}', current_setting('teste.cobranca10')::jsonb) end
 where slug = 'niteroi-rj';

-- ---------------------------------------------------------------- 6. Campanhas preventivas
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_campanha_criar('{"nome": "Campanha X", "fiscais": ["u_fa"], "alvos": [{"razao": "A", "endereco": "Rua 1"}]}')$q$, 'chefia');
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.dfp_campanha_criar('{"nome": "Operação Verão — calçadas livres", "descricao": "Orientar sobre mesas no passeio", "fiscais": ["u_fa", "u_fb"],
          "alvos": [{"razao": "Quiosque Um", "endereco": "Orla, 1", "bairro": "Centro"}, {"razao": "Quiosque Dois", "endereco": "Orla, 2", "bairro": "Centro"},
                    {"razao": "Quiosque Três", "endereco": "Orla, 3", "bairro": "Centro"}]}');
  if (r->>'demandas')::int <> 3 or (r->>'fiscais')::int <> 1 then raise exception 'FALHOU: campanha (fiscal de outra coordenação não entra) %', r; end if;
  if (select count(*) from public.dfp_demandas where campanha_id = (r->>'id')::uuid and fiscal_id = 'u_fa' and payload->>'canal' = 'Campanha preventiva') <> 3 then
    raise exception 'FALHOU: demandas da campanha'; end if;
  raise notice 'ok: campanha preventiva cria demandas em lote sem denúncia, distribuídas na equipe do coordenador';
end $$;
reset role;

-- ---------------------------------------------------------------- 7. RLS por feature flag (cada módulo desligado = nada visível e funções recusadas)
do $$
declare m record; n int;
begin
  for m in select * from (values ('dossie_reincidencia', 'dfp_alvos'), ('portal_autorregularizacao', 'dfp_portal_envios'),
                                 ('apreensao_deposito', 'dfp_apreensoes'), ('apreensao_deposito', 'dfp_custodia_eventos'), ('apreensao_deposito', 'dfp_lacres'),
                                 ('contencioso', 'dfp_contencioso'), ('roteirizacao_campanhas', 'dfp_campanhas')) v(modulo, tabela) loop
    perform set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);
    execute 'set local role authenticated';
    execute format('select count(*) from public.%I', m.tabela) into n;
    execute 'reset role';
    if n = 0 then raise exception 'FALHOU: % deveria ter dados com o módulo ligado', m.tabela; end if;
    perform teste.modulo(m.modulo, false);
    execute 'set local role authenticated';
    execute format('select count(*) from public.%I', m.tabela) into n;
    execute 'reset role';
    perform teste.modulo(m.modulo, true);
    if n <> 0 then raise exception 'FALHOU: % visível com o módulo % desligado (% linhas)', m.tabela, m.modulo, n; end if;
  end loop;
  -- v2.11: dfp_ciencias não é lida diretamente por ninguém do app (guarda o HMAC do documento do recebedor); só por funções
  raise notice 'ok: RLS por feature flag — com o módulo desligado as tabelas de cada módulo ficam vazias para o município';
end $$;
select teste.modulo('dossie_reincidencia', false);
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_dossie(null, '91000001000191')$q$, 'não incluído');
reset role;
select teste.modulo('dossie_reincidencia', true);
select teste.modulo('portal_autorregularizacao', false);
set role anon;
select teste.deve_falhar($q$select public.dfp_portal_consultar(repeat('ab', 16))$q$, 'indisponível');
reset role;
select teste.modulo('portal_autorregularizacao', true);
select teste.modulo('contencioso', false);
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_contencioso_painel()$q$, 'não incluído');
reset role;
select teste.modulo('contencioso', true);
select set_config('request.jwt.claim.sub', '', false);
\echo 'ok: FASE 5 — dossiê, ciência, portal, custódia, contencioso, campanhas e RLS por módulo'
