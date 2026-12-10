-- =====================================================================
-- Testes da FASE 3 — Termo de Orientação, Notificação (informativa), Intimação (prazo + revistoria),
-- Auto de Infração só nas hipóteses A/B, motor de prazos, produtividade automática e preferências.
-- Roda depois de 07 (fiscal A e admin de Niterói dos testes anteriores).
-- =====================================================================
\set ON_ERROR_STOP 1
\set uid_admin '11111111-1111-1111-1111-111111111111'
\set uid_coord '22222222-2222-2222-2222-222222222222'
\set uid_fa    '33333333-3333-3333-3333-333333333333'

reset role;
select set_config('request.jwt.claim.sub', '', false);

-- auxiliares (só testes): próximo número reservado livre e PDF "enviado" pelo fiscal
create or replace function teste.proximo_numero(p_tipo text) returns text
language plpgsql security definer set search_path = '' as $$
declare r record; k integer; n text; s text := app.serie_do_tipo(p_tipo);
begin
  for r in select * from public.dfp_numeracao_reservas x where x.servidor_id = 'u_fa' and x.serie = s and x.inutilizada_em is null order by x.criada_em loop
    for k in r.inicio .. r.fim loop
      n := app.formatar_numero('niteroi-rj', s, r.ano, k);
      if not exists (select 1 from public.dfp_documentos d where d.numero_doc = n and d.tenant_id = 'niteroi-rj')
         and not exists (select 1 from storage.objects o where o.name like 'niteroi-rj/f3/' || n || '%') then return n; end if;
    end loop;
  end loop;
  return null;
end $$;
create or replace function teste.doc(p_tipo text, p_extra jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare n text := teste.proximo_numero(p_tipo); p text := 'niteroi-rj/f3/' || n || '.pdf';
begin
  insert into storage.objects (bucket_id, name, owner_id) values ('dfp-documentos', p, '33333333-3333-3333-3333-333333333333');
  return jsonb_build_object('id', 'doc3_' || replace(n, '-', ''), 'tipo', p_tipo, 'numero_reservado', n, 'codigo_verificacao', 'ABCDEFGH23',
    'data_fato', to_char(app.hoje('niteroi-rj'), 'YYYY-MM-DD'), 'razao', 'Padaria Fase Três Ltda', 'endereco', 'Rua Três, 3', 'cnpj', '', 'inscricao', '777.888-9',
    'pdf_path', p, 'hash_pdf_sha256', repeat('c', 64), 'sujeito_natureza', 'PF') || p_extra;
end $$;
-- v2.10: a ciência é registrada depois da entrega do documento assinado (aqui, direto pelo núcleo do banco)
create or replace function teste.dar_ciencia(p_id text, p_data date default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  update public.dfp_documentos set assinatura_meio = 'GOVBR', entrega_situacao = 'PRONTO_PARA_ENTREGA'
   where id = p_id and assinatura_meio is null;
  -- v2.11: ciência com nível (via assinada à mão, M2) e qualidade do recebedor conforme a natureza do sujeito
  return app.registrar_ciencia((select d from public.dfp_documentos d where d.id = p_id), 'PRESENCIAL',
    coalesce(p_data, app.hoje((select d.tenant_id from public.dfp_documentos d where d.id = p_id))), null, 'M2',
    case when app.natureza_documento((select d.cnpj from public.dfp_documentos d where d.id = p_id)) = 'PJ' then 'REPRESENTANTE_LEGAL' else 'TITULAR' end,
    '{"teste": true}'::jsonb, 'u_fa');
end $$;
grant execute on function teste.proximo_numero(text), teste.doc(text, jsonb), teste.dar_ciencia(text, date) to authenticated;

-- motor de prazos
do $$ begin
  update public.tenants set settings = settings || '{"prazos": {"contagem": "corridos", "prorrogar_dia_util": true, "feriados": ["2026-12-25"]}}' where slug = 'niteroi-rj';
  if app.vencimento('niteroi-rj', '2026-12-04', 1) <> '2026-12-07' then raise exception 'FALHOU: corridos com vencimento no sábado → segunda'; end if;
  if app.vencimento('niteroi-rj', '2026-12-15', 10) <> '2026-12-28' then raise exception 'FALHOU: vencimento no feriado → próximo dia útil (%)', app.vencimento('niteroi-rj', '2026-12-15', 10); end if;
  update public.tenants set settings = jsonb_set(settings, '{prazos,contagem}', '"uteis"') where slug = 'niteroi-rj';
  if app.vencimento('niteroi-rj', '2026-12-04', 5) <> '2026-12-11' then raise exception 'FALHOU: dias úteis (%)', app.vencimento('niteroi-rj', '2026-12-04', 5); end if;
  if app.vencimento('niteroi-rj', '2026-12-22', 3) <> '2026-12-28' then raise exception 'FALHOU: dias úteis pulando o feriado (%)', app.vencimento('niteroi-rj', '2026-12-22', 3); end if;
  update public.tenants set settings = jsonb_set(settings, '{prazos,contagem}', '"corridos"') where slug = 'niteroi-rj';
  raise notice 'ok: motor de prazos do município (corridos com prorrogação para dia útil, dias úteis, feriados)';
end $$;

select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select public.dfp_reservar_talao('NOTIFICAÇÃO', 3) is not null;
select public.dfp_reservar_talao('TERMO DE ORIENTAÇÃO', 2) is not null;
select public.dfp_reservar_talao('INTIMAÇÃO', 4) is not null;
select public.dfp_reservar_talao('AUTO DE INFRAÇÃO', 4) is not null;

-- NOTIFICAÇÃO: informativa (sem prazo, sem obrigação, sem revistoria)
select teste.deve_falhar($q$select public.dfp_emitir_documento(teste.doc('NOTIFICAÇÃO', '{"fato": "Cadastro com endereço desatualizado.", "prazo": "10"}'))$q$, 'notificação é informativa');
select teste.deve_falhar($q$select public.dfp_emitir_documento(teste.doc('NOTIFICAÇÃO', '{}'))$q$, 'descreva o fato');
do $$ declare r jsonb; begin
  r := public.dfp_emitir_documento(teste.doc('NOTIFICAÇÃO', '{"fato": "Cientificamos a decisão de indeferimento do pedido de licença."}'));
  if r->>'status' <> 'emitido' or r->>'prazo_vencimento' is not null or r->>'numero' !~ '^NOT-' then raise exception 'FALHOU: notificação %', r; end if;
  if exists (select 1 from public.dfp_revistorias where documento_id = r->>'id') then raise exception 'FALHOU: notificação agendou revistoria'; end if;
  raise notice 'ok: notificação (nº %) só cientifica — sem prazo, sem obrigação, sem revistoria', r->>'numero';
end $$;
-- TERMO DE ORIENTAÇÃO
select teste.deve_falhar($q$select public.dfp_emitir_documento(teste.doc('TERMO DE ORIENTAÇÃO', '{}'))$q$, 'orientação');
do $$ declare r jsonb; begin
  r := public.dfp_emitir_documento(teste.doc('TERMO DE ORIENTAÇÃO', '{"orientacao": "Orientado sobre a faixa livre de 1,20 m no passeio."}'));
  if r->>'status' <> 'emitido' or r->>'numero' !~ '^TO-' then raise exception 'FALHOU: termo de orientação %', r; end if;
  raise notice 'ok: termo de orientação preventivo emitido (nº %)', r->>'numero';
end $$;

-- INTIMAÇÃO: ordem com prazo do motor do município, contado da CIÊNCIA; revistoria agendada na ciência
create temp table f3 (chave text primary key, valor text);
grant all on f3 to authenticated;
select teste.deve_falhar($q$select public.dfp_emitir_documento(teste.doc('INTIMAÇÃO', '{"exigencia": "Retirar mesas do passeio", "baseLegal": "Art. 1º da Lei teste", "fato": "Mesas ocupando o passeio público", "sancaoPrevista": "Art. 2º da Lei teste"}'))$q$, 'prazo deve estar');
-- requisitos de validade (rígidos): sujeito passivo identificado, fato, exigência determinada, artigo infringido e artigo da penalidade
select teste.deve_falhar($q$select public.dfp_emitir_documento(teste.doc('INTIMAÇÃO', '{"inscricao": "", "exigencia": "Regularizar", "baseLegal": "Lei 1", "prazo": "10", "fato": "Irregular"}'))$q$,
  'sujeito passivo');
select teste.deve_falhar($q$select public.dfp_emitir_documento(teste.doc('INTIMAÇÃO', '{"exigencia": "Retirar as mesas do passeio", "baseLegal": "Lei de posturas", "prazo": "10", "fato": "Mesas ocupando o passeio público", "sancaoPrevista": "Art. 2º"}'))$q$,
  'artigo e a norma infringidos');
select teste.deve_falhar($q$select public.dfp_emitir_documento(teste.doc('INTIMAÇÃO', '{"exigencia": "Retirar as mesas do passeio", "baseLegal": "Art. 1º da Lei 9999/2020", "prazo": "10", "fato": "Mesas ocupando o passeio público"}'))$q$,
  'dispositivo da penalidade');
-- v2.12: forma plural aceita ("Arts. 191, 196", "artigos 113 e 121"); "Partes 1 e 2" (sem artigo) continua recusado
select teste.deve_falhar($q$select public.dfp_emitir_documento(teste.doc('INTIMAÇÃO', '{"exigencia": "Retirar as mesas do passeio", "baseLegal": "Partes 1 e 2 da Lei 9999/2020", "prazo": "10", "fato": "Mesas ocupando o passeio público", "sancaoPrevista": "Art. 2º"}'))$q$,
  'artigo e a norma infringidos');
do $$ declare r jsonb; begin
  r := public.dfp_emitir_documento(teste.doc('INTIMAÇÃO', '{"exigencia": "Retirar as mesas do passeio", "baseLegal": "Lei nº 9.999/2020, Arts. 191, 196, II e 201", "prazo": "10", "fato": "Mesas e cadeiras ocupando o passeio", "sancaoPrevista": "artigos 113 e 121 da Lei 9.999/2020"}'));
  if r->>'status' <> 'emitido' then raise exception 'FALHOU: forma plural recusada %', r; end if;
  raise notice 'ok: dispositivo e penalidade na forma plural ("Arts. 191, 196" / "artigos 113 e 121") aceitos';
end $$;
do $$ declare r jsonb; c jsonb; v date; begin
  r := public.dfp_emitir_documento(teste.doc('INTIMAÇÃO', '{"exigencia": "Retirar as mesas do passeio", "baseLegal": "Art. 1º da Lei 9999/2020", "prazo": "10", "fato": "Mesas e cadeiras ocupando todo o passeio", "sancaoPrevista": "Art. 2º da Lei 9999/2020"}'));
  if r->>'prazo_vencimento' is not null or exists (select 1 from public.dfp_revistorias where documento_id = r->>'id') then
    raise exception 'FALHOU: a emissão fixou vencimento/revistoria antes da ciência %', r; end if;
  if (select status_doc || '|' || entrega_situacao from public.dfp_documentos where id = r->>'id') <> 'EMITIDO|AGUARDANDO_ASSINATURA' then
    raise exception 'FALHOU: situação após emitir'; end if;
  insert into f3 values ('int1', r->>'id');
  raise notice 'ok: intimação emitida SEM vencimento e SEM revistoria (o prazo só corre da ciência); aguarda assinatura válida';
end $$;

-- AUTO DE INFRAÇÃO: exige hipótese
select teste.deve_falhar($q$select public.dfp_emitir_documento(teste.doc('AUTO DE INFRAÇÃO', '{"relato": "R", "infringencia": "Art. 1", "sancao": "Art. 2", "multa": "M2"}'))$q$, 'escolha a hipótese');
select teste.deve_falhar(format($q$select public.dfp_emitir_documento(teste.doc('AUTO DE INFRAÇÃO', '{"relato": "Mesas continuam no passeio após o prazo", "infringencia": "Art. 1", "sancao": "Art. 2", "multa": "M2", "auto_hipotese": "A", "intimacao_vinculada_id": "%s"}'))$q$,
  (select valor from f3 where chave = 'int1')), 'não tem ciência registrada');
-- v2.11: o prazo corre do 1º dia ÚTIL seguinte à ciência (hoje), não de hoje — contado aqui à parte (como nos testes 10 e 18), como
-- superusuário (app.dia_util não é exposta ao papel authenticated); antes o teste comparava com dfp_calcular_vencimento(10) a partir
-- de hoje e falhava às sextas, aos sábados e em véspera de feriado
reset role;
insert into f3 select 'ini_prazo', min(g.d)::date::text
  from generate_series(app.hoje('niteroi-rj') + 1, app.hoje('niteroi-rj') + 30, interval '1 day') g(d) where app.dia_util('niteroi-rj', g.d::date);
set role authenticated;
do $$ declare c jsonb; v date; ini date := (select valor from f3 where chave = 'ini_prazo')::date; begin
  c := teste.dar_ciencia((select valor from f3 where chave = 'int1'));
  if (c->>'prazo_inicio')::date <> ini then raise exception 'FALHOU: prazo contado a partir de % (esperado o 1º dia útil seguinte, %)', c->>'prazo_inicio', ini; end if;
  v := (public.dfp_calcular_vencimento(10, ini - 1)->>'vencimento')::date;   -- mesma regra do motor (app.vencimento), do 1º dia útil seguinte
  if (c->>'prazo_vencimento')::date <> v or (select prazo_vencimento from public.dfp_documentos where id = (select valor from f3 where chave = 'int1')) <> v then
    raise exception 'FALHOU: vencimento contado da ciência % <> %', c->>'prazo_vencimento', v; end if;
  if (select status || '|' || previsto_para from public.dfp_revistorias where documento_id = (select valor from f3 where chave = 'int1')) <> 'PENDENTE|' || v then raise exception 'FALHOU: revistoria agendada na ciência'; end if;
  raise notice 'ok: na ciência, o prazo passa a correr (vence %, motor do município) e a revistoria é agendada', to_char(v, 'DD/MM/YYYY');
end $$;
select teste.deve_falhar(format($q$select public.dfp_emitir_documento(teste.doc('AUTO DE INFRAÇÃO', '{"relato": "Mesas continuam no passeio após o prazo", "infringencia": "Art. 1", "sancao": "Art. 2", "multa": "M2", "auto_hipotese": "A", "intimacao_vinculada_id": "%s"}'))$q$,
  (select valor from f3 where chave = 'int1')), 'só vence em');
reset role;
-- o tempo "passa": o prazo da intimação vence (gatilho de imutabilidade suspenso só neste teste)
set session_replication_role = replica;
update public.dfp_documentos set prazo_vencimento = app.hoje('niteroi-rj') - 1 where id = (select valor from f3 where chave = 'int1');
set session_replication_role = origin;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar(format($q$select public.dfp_emitir_documento(teste.doc('AUTO DE INFRAÇÃO', '{"razao": "Outra Empresa SA", "inscricao": "", "cnpj": "11.444.777/0001-61", "relato": "Mesas continuam no passeio após o prazo", "infringencia": "Art. 1", "sancao": "Art. 2", "multa": "M2", "auto_hipotese": "A", "intimacao_vinculada_id": "%s"}'))$q$,
  (select valor from f3 where chave = 'int1')), 'outro contribuinte');
do $$ declare r jsonb; l jsonb; begin
  l := public.dfp_intimacoes_do_alvo('', '', 'Padaria Fase Três Ltda');
  if not exists (select 1 from jsonb_array_elements(l) x where x->>'id' = (select valor from f3 where chave = 'int1') and (x->>'vencida')::boolean) then
    raise exception 'FALHOU: intimações do alvo para vínculo em 1 toque: %', l; end if;
  r := public.dfp_emitir_documento(teste.doc('AUTO DE INFRAÇÃO', jsonb_build_object('relato', 'Mesas continuam no passeio após o prazo', 'infringencia', 'Art. 1º',
         'sancao', 'Art. 2º', 'multa', 'M2', 'auto_hipotese', 'A', 'intimacao_vinculada_id', (select valor from f3 where chave = 'int1'))));
  if (select auto_hipotese || '|' || intimacao_vinculada_id from public.dfp_documentos where id = r->>'id') <> 'A|' || (select valor from f3 where chave = 'int1') then raise exception 'FALHOU: vínculo gravado'; end if;
  if (select status || '|' || resultado_documento_id from public.dfp_revistorias where documento_id = (select valor from f3 where chave = 'int1')) <> 'DESCUMPRIDA|' || (r->>'id') then
    raise exception 'FALHOU: revistoria encerrada como descumprida'; end if;
  raise notice 'ok: auto hipótese A só depois do prazo, só do mesmo contribuinte; vínculo em 1 toque e revistoria encerrada como descumprida';
end $$;
-- hipótese B: dispositivo que não admite intimação prévia
reset role;
select set_config('request.jwt.claim.sub', '', false);
insert into public.tenant_lei_dispositivos (lei_id, rotulo, texto, admite_intimacao_previa, status_validacao, classificado_por)
select l.id, 'Art. 90 (f3)', 'Constitui infração sujeita a autuação imediata, independentemente de intimação, obstruir saída de emergência.', false, 'ativo', 'manual'
  from public.tenant_leis l join public.tenants t on t.id = l.tenant_id where t.slug = 'niteroi-rj' and l.status_validacao = 'ativa' limit 1
on conflict do nothing;
insert into f3 select 'disp_direto', d.id::text from public.tenant_lei_dispositivos d where d.rotulo = 'Art. 90 (f3)';
insert into f3 select 'disp_intima', d.id::text from public.tenant_lei_dispositivos d join public.tenants t on t.id = d.tenant_id
  where t.slug = 'niteroi-rj' and d.status_validacao = 'ativo' and d.admite_intimacao_previa limit 1;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_emitir_documento(teste.doc('AUTO DE INFRAÇÃO', '{"relato": "R", "infringencia": "Art. 1", "sancao": "Art. 2", "multa": "M2", "auto_hipotese": "B"}'))$q$, 'autoriza a autuação direta');
select teste.deve_falhar(format($q$select public.dfp_emitir_documento(teste.doc('AUTO DE INFRAÇÃO', '{"relato": "R", "infringencia": "Art. 1", "sancao": "Art. 2", "multa": "M2", "auto_hipotese": "B", "fundamento_autuacao_direta": "Art. 1º da Lei 9999/2020", "dispositivo_autuacao_id": "%s"}'))$q$,
  (select valor from f3 where chave = 'disp_intima')), 'admite intimação prévia');
do $$ declare r jsonb; begin
  r := public.dfp_emitir_documento(teste.doc('AUTO DE INFRAÇÃO', jsonb_build_object('relato', 'Saída de emergência obstruída por mercadorias empilhadas', 'infringencia', 'Art. 90',
         'sancao', 'Art. 91', 'multa', 'M5', 'auto_hipotese', 'B', 'fundamento_autuacao_direta', 'Art. 90 da Lei 9999/2020 (autuação independente de intimação)',
         'dispositivo_autuacao_id', (select valor from f3 where chave = 'disp_direto'))));
  if (select auto_hipotese || '|' || coalesce(dispositivo_autuacao_id::text, '') from public.dfp_documentos where id = r->>'id') <> 'B|' || (select valor from f3 where chave = 'disp_direto') then
    raise exception 'FALHOU: hipótese B gravada'; end if;
  raise notice 'ok: auto hipótese B exige o dispositivo que dispensa intimação; dispositivo que admite intimação é recusado';
end $$;
select teste.deve_falhar(format($q$update public.dfp_documentos set auto_hipotese = 'B' where id = '%s'$q$, (select valor from f3 where chave = 'int1')), null);
reset role;
select teste.deve_falhar(format($q$update public.dfp_documentos set prazo_vencimento = current_date + 90 where id = '%s'$q$, (select valor from f3 where chave = 'int1')), 'imutável');

-- revistoria cumprida (nova intimação)
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ declare r jsonb; begin
  r := public.dfp_emitir_documento(teste.doc('INTIMAÇÃO', '{"exigencia": "Apresentar alvará de funcionamento", "baseLegal": "Art. 5º da Lei 9999/2020", "prazo": "15", "fato": "Estabelecimento em funcionamento sem alvará", "sancaoPrevista": "Art. 6º da Lei 9999/2020"}'));
  perform teste.dar_ciencia(r->>'id');
  perform public.dfp_registrar_revistoria(r->>'id', 'CUMPRIDA');
  if (select status from public.dfp_revistorias where documento_id = r->>'id') <> 'CUMPRIDA' then raise exception 'FALHOU: revistoria cumprida'; end if;
  raise notice 'ok: fiscal registra revistoria cumprida (o descumprimento só pelo auto da hipótese A)';
end $$;
select teste.deve_falhar($q$select public.dfp_registrar_revistoria((select documento_id from public.dfp_revistorias where status = 'CUMPRIDA' limit 1), 'DESCUMPRIDA')$q$, 'hipótese A');

-- produtividade automática + atividade externa (única entrada manual)
do $$ declare p jsonb; me jsonb; begin
  perform public.dfp_registrar_atividade_externa(app.hoje('niteroi-rj'), 'Apoio à operação conjunta com a Guarda Municipal');
  p := public.dfp_produtividade(null);
  if jsonb_array_length(p->'servidores') <> 1 then raise exception 'FALHOU: fiscal vê só a própria produtividade: %', p; end if;
  me := p->'servidores'->0;
  if (me->'atos'->>'NOTIFICAÇÃO')::int < 1 or (me->'atos'->>'AUTO DE INFRAÇÃO')::int < 2 or (me->>'pontos')::numeric < 10 then raise exception 'FALHOU: pontuação %', me; end if;
  if (me->>'atividades_externas')::int <> 0 then raise exception 'FALHOU: atividade externa só conta depois de validada'; end if;
  raise notice 'ok: produtividade calculada sozinha dos atos (% pontos no mês); atividade externa aguarda validação', me->>'pontos';
end $$;
select teste.deve_falhar($q$select public.dfp_admin_salvar_preferencias('{"produtividade_pesos": {"AUTO DE INFRAÇÃO": 5}}')$q$, 'apenas administradores');
reset role;
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ declare a uuid := (select id from public.dfp_atividades_externas where status = 'PENDENTE' limit 1); p jsonb; begin
  perform public.dfp_validar_atividade_externa(a, true);
  p := public.dfp_produtividade(null);
  if not exists (select 1 from jsonb_array_elements(p->'servidores') x where x->>'servidor_id' = 'u_fa' and (x->>'atividades_externas')::int = 1) then raise exception 'FALHOU: chefia valida e vê a equipe: %', p; end if;
  raise notice 'ok: chefia valida atividade externa e vê a produtividade da equipe';
end $$;
reset role;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
select teste.deve_falhar($q$select public.dfp_admin_salvar_preferencias('{"prazos": {"contagem": "uteis", "feriados": ["25/12/2026"]}}')$q$, 'prazos inválida');
select teste.deve_falhar($q$select public.dfp_admin_salvar_preferencias('{"produtividade_pesos": {"QUALQUER": 9}}')$q$, 'peso inválido');
do $$ declare s jsonb; begin
  s := public.dfp_admin_salvar_preferencias('{"produtividade_pesos": {"AUTO DE INFRAÇÃO": 4}, "fluxo_assinatura": "sei", "despacho_template": "Em {{data}}, vistoria em {{razao}}: {{irregularidades}}. {{medidas}}"}');
  if s->'produtividade_pesos'->>'AUTO DE INFRAÇÃO' <> '4' or s->>'fluxo_assinatura' <> 'sei' or s->>'despacho_template' not like 'Em {{data}}%' then raise exception 'FALHOU: preferências %', s; end if;
  raise notice 'ok: admin ajusta pesos, fluxo de assinatura e modelo do despacho do município (com validação)';
end $$;
reset role;
select set_config('request.jwt.claim.sub', '', false);
