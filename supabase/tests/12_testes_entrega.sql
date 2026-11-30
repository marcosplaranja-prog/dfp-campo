-- =====================================================================
-- Testes v2.10 — entrega e ciência DEPOIS da emissão; assinatura juridicamente válida; SEI; talão.
-- (v2.11: as regras de ciência — níveis, recebedor, AR, edital, eletrônico confirmado — estão em 13_testes_nivel_ciencia.sql)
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
select teste.deve_falhar($q$select public.dfp_entrega_presencial('ent12_pres', '{"nome": "João da Silva", "cpf": "529.982.247-25", "qualidade": "TITULAR", "forma": "VIA_ASSINADA"}')$q$,
  'não foi assinado por meio juridicamente válido');
select teste.deve_falhar($q$select public.dfp_entrega_whatsapp('ent12_wpp', '21999998888', '{"origem": "INFORMADO_PELO_SUJEITO", "referencia": "ficha de vistoria"}')$q$, 'não foi assinado');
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

-- 6. Pendências de entrega (a trilha imutável e a renovação estão nos testes 13) ------------------------------------------
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ begin
  if not exists (select 1 from jsonb_array_elements(public.dfp_entregas_pendentes()) x where x->>'id' = 'ent12_sei' and x->>'pendencia' = 'ENTREGA') then
    raise exception 'FALHOU: pendente sem entrega'; end if;
  raise notice 'ok: lista de pendências de entrega do fiscal (documento assinado ainda não entregue)';
end $$;
reset role;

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
