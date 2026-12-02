-- Cenário dos testes de integração das Edge Functions da 2.14 (contrato v2). Aplicado UMA vez num CLONE do banco gerado por
-- supabase/tests/rodar_testes.sh (migrações da 2.14 aplicadas). Dados e segredos FICTÍCIOS.
--   Niterói: e-Cidade PULL (con_e_ec, em simulação), SEI LESTE PULL (con_e_sei, contrato ainda não verificado), webhook
--            genérico PUSH (con_e_gen) e um conector SEI DIRETO de reserva (con_e_dir, inativo).
--   Manaus:  e-Cidade PUSH v2 (con_e_man_ec) e middleware SEI PUSH (con_e_man_sei) — para o despachante, o sei-retorno v2 e o
--            isolamento entre municípios (F9).
\set ON_ERROR_STOP 1
create schema if not exists teste_edge;
create or replace function teste_edge.mod(p_slug text, p_key text, p_on boolean) returns void language sql as $$
  insert into public.tenant_feature_overrides (tenant_id, feature_key, enabled, reason)
  select t.id, p_key, p_on, 'teste integracao_edge' from public.tenants t where t.slug = p_slug
  on conflict (tenant_id, feature_key) do update set enabled = excluded.enabled, expires_at = null $$;
select teste_edge.mod('niteroi-rj', k, true) from unnest(array['integracao_ecidade', 'integracao_sei', 'api_webhooks', 'campo_core', 'contencioso']) k;
select teste_edge.mod('manaus-am', k, true) from unnest(array['integracao_ecidade', 'integracao_sei', 'api_webhooks', 'campo_core']) k;

-- só os eventos e conectores deste teste
update public.dfp_conectores set ativo = false where ativo;
update public.dfp_eventos_saida set status = 'DESCARTADO', reservado_em = null where status in ('PENDENTE', 'ENVIANDO', 'RESERVADO', 'ENTREGUE', 'INCERTO');
update public.tenants set settings = jsonb_set(coalesce(settings, '{}'::jsonb), '{cobranca}', coalesce(settings->'cobranca', '{}'::jsonb)
  || '{"fundamento": {"lei_encargos": "Lei Municipal fictícia 9.999/2026 (encargos)", "lei_posturas": "Lei fictícia 2.624/2008"}}'::jsonb)
 where slug = 'niteroi-rj';

insert into public.dfp_conectores (id, tenant_id, tipo, nome, sistema, modo, ativo, endpoint_url, eventos, config) values
  ('con_e_ec', 'niteroi-rj', 'ECIDADE', 'e-Cidade Niterói (teste edge)', 'ECIDADE', 'PULL', true, null, '{}',
   '{"instit": 1, "usuario_integracao": {"id_usuario": 4321, "login": "dfp.integracao"}, "coddepto": 55, "modo_lancamento": "DIVERSOS",
     "origem_preferida": "CGM", "cgm": {"criar_se_ausente": false, "desempate": "MANUAL", "enviar_contatos": false, "tipo_empresa_pf": 31, "tipo_empresa_pj": 36},
     "dry_run": true, "lancamento_automatico": true, "reconciliacao_hora": "23:59", "fiscal": {"historico_arrehist": 400}}'),
  ('con_e_sei', 'niteroi-rj', 'SEI', 'SEI LESTE (teste edge)', 'SEI', 'PULL', true, null, '{}',
   '{"instancia_nome": "SEI LESTE (teste edge)", "instancia_operador": "ESTADO_RJ_SETD_PRODERJ",
     "url_ws": "https://sei-leste.exemplo.test/sei/ws/SeiWS.php", "url_wsdl": "https://sei-leste.exemplo.test/sei/controlador_ws.php?servico=sei",
     "orgao": {"sigla": "NIT", "id_orgao": "0"}, "servico": "DFP_NIT_EDGE", "numeracao": {"preset": "SEI_LESTE"},
     "unidade_geradora": {"id": "110000001", "sigla": "NIT/SMF/FIPO"}, "unidades_destino": {"julgamento_1a": {"id": "110000002", "sigla": "NIT/SMF/JUR"}},
     "series": {"AUTO DE INFRAÇÃO": "501", "INTIMAÇÃO": "502", "NOTIFICAÇÃO": "503", "TERMO DE ORIENTAÇÃO": "504", "COMPROVANTE_CIENCIA": "505"},
     "tipos_procedimento": {"AUTO DE INFRAÇÃO": {"id": "100", "nome": "Fiscalização de Posturas: Auto de Infração"}, "INTIMAÇÃO": "101", "NOTIFICAÇÃO": "102", "TERMO DE ORIENTAÇÃO": "103"},
     "assuntos": [{"codigo": "01.02"}],
     "hipoteses": {"PF": {"id": "4", "nome": "Informação Pessoal (art. 31 da Lei 12.527/2011)"}, "PJ": {"id": "18", "nome": "Documento preparatório"}},
     "granularidade_processo": {"*": "por_auto"}}'),
  ('con_e_gen', 'niteroi-rj', 'WEBHOOK_GENERICO', 'Webhook genérico (teste edge)', 'GENERICO', 'PUSH', true, 'https://127.0.0.1:8806/gen', array['documento.*'], '{}'),
  ('con_e_man_ec', 'manaus-am', 'ECIDADE', 'e-Cidade Manaus PUSH (teste edge)', 'ECIDADE', 'PUSH', true, 'https://127.0.0.1:8806/ecidade', '{}',
   '{"instit": 1, "usuario_integracao": {"id_usuario": 1, "login": "dfp.integracao"}, "coddepto": 1, "dry_run": true}'),
  ('con_e_man_sei', 'manaus-am', 'SEI', 'Middleware SEI Manaus (teste edge)', 'SEI', 'PUSH', true, 'https://127.0.0.1:8806/sei', '{}',
   '{"orgao": {"sigla": "MAO"}, "servico": "DFP_MAO_EDGE", "numeracao": {"preset": "NUP"}}')
on conflict (id) do nothing;
insert into public.dfp_conectores_segredos (conector_id, hmac_secret) values
  ('con_e_ec', 'segredo-ficticio-edge-ecidade-0000000000000000000000000000000001'),
  ('con_e_sei', 'segredo-ficticio-edge-sei-000000000000000000000000000000000000002'),
  ('con_e_gen', 'segredo-ficticio-edge-generico-0000000000000000000000000000000003'),
  ('con_e_man_ec', 'segredo-ficticio-edge-manaus-ecidade-00000000000000000000000004'),
  ('con_e_man_sei', 'segredo-ficticio-edge-manaus-sei-0000000000000000000000000000005')
on conflict (conector_id) do nothing;
insert into public.dfp_ecidade_mapa_infracao (tenant_id, conector_id, chave_infracao, descricao, procdiver, receita_esperada, tipo_debito_esperado,
                                              historico_esperado, proced_divida_esperada, vigencia_inicio)
values ('niteroi-rj', 'con_e_ec', '*', 'Padrão posturas (teste edge)', 9901, 9901, 9901, 9901, 9901, date '2000-01-01');

-- documentos (sem gatilhos na carga): autos para o e-Cidade (prazo de defesa vencido há 30 dias, ciência há 60) e para o SEI
set session_replication_role = replica;
insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome, razao_social, cnpj,
       inscricao, endereco, data_fato, emitido_em, payload, assinatura_meio, assinatura_status, entrega_situacao, ciencia_em, prazo_vencimento,
       pdf_path, hash_pdf_sha256, pdf_assinado_path, hash_pdf_assinado_sha256, fiscal_matricula, sujeito_natureza)
select x.id, x.t, 'AUTO DE INFRAÇÃO', 2026, x.seq, 'AI-2026-' || x.seq, 'EDGE' || x.seq, x.st, x.f, 'FISCAL', x.razao, x.doc,
       '7000-' || x.seq, 'Rua do Teste Edge, ' || x.seq || ' - Centro', current_date - 120, now() - interval '120 days',
       '{"multa": "R$ 1.234,56", "multa_valor": 1234.56, "infringencia": "Art. 121 da Lei fictícia 2.624/2008", "sancao": "Art. 150 da Lei fictícia 2.624/2008",
         "baseLegal": "Lei fictícia 2.624/2008", "bairro": "Centro", "telefone": "21900000000", "email": "autuada@exemplo.test", "relato": "relato que nunca sai"}'::jsonb,
       x.meio, x.ass, x.ent, x.ciencia, x.prazo,
       x.t || '/fedge/AI-2026-' || x.seq || '.pdf', encode(sha256(convert_to(x.id || '-original', 'UTF8')), 'hex'),
       x.pa, x.ha, '7000', 'PJ'
  from (values
    ('te_ec1', 'niteroi-rj', 7001, 'ASSINADO', 'u_fa', 'Autuada Edge Um Ltda', '11222333000181', 'GOVBR', 'VALIDA', 'CIENTE', current_date - 60, current_date - 30,
     'niteroi-rj/fedge/AI-2026-7001-assinado.pdf', repeat('d', 64)),
    ('te_sei1', 'niteroi-rj', 7101, 'EMITIDO', 'u_fa', 'Bar Edge SEI Ltda', '19000071000171', null, null, 'AGUARDANDO_ASSINATURA', null, null, null, null),
    ('te_sei2', 'niteroi-rj', 7102, 'EMITIDO', 'u_fa', 'Bar Edge Sem Evento Ltda', '19000072000172', null, null, 'AGUARDANDO_ASSINATURA', null, null, null, null),
    ('te_man1', 'manaus-am', 7201, 'ASSINADO', 'm_fis', 'Manaus Edge Ltda', '19000081000181', 'GOVBR', 'VALIDA', 'PRONTO_PARA_ENTREGA', null, null,
     'manaus-am/fedge/AI-2026-7201-assinado.pdf', repeat('e', 64)),
    ('te_man2', 'manaus-am', 7202, 'EMITIDO', 'm_fis', 'Manaus Edge Dois Ltda', '19000082000182', null, null, 'AGUARDANDO_ASSINATURA', null, null, null, null)
  ) as x(id, t, seq, st, f, razao, doc, meio, ass, ent, ciencia, prazo, pa, ha)
on conflict (id) do nothing;
-- assinatura pedida ao middleware SEI legado (fluxo da 2.13: documento.assinatura_sei_solicitada)
update public.dfp_documentos set sei_solicitado_em = now() - interval '1 hour' where id = 'te_man2';
set session_replication_role = origin;
