\pset pager off
-- C3: lotação de férias (limite 1 por coordenação): dois fiscais da mesma coordenação (u_fa, u_fc) pedem períodos sobrepostos
-- ao mesmo tempo. A conferência da lotação (dfp_ferias_solicitar, linhas 18-19) vem ANTES da trava consultiva (linha 27).
\set ON_ERROR_STOP 0
begin; set local role authenticated; select set_config('request.jwt.claim.sub','22222222-2222-2222-2222-222222222222',true) \gset x
select public.dfp_ferias_definir_limite('Licenciamento', 1, null) as limite;
commit;
update public.dfp_ferias set status = 'CANCELADA' where servidor_id in ('u_fa','u_fc') and status in ('PENDENTE_CONFIRMACAO','APROVADA') and fim >= current_date + 60;
\echo '-- referência sequencial: o 2º pedido sobreposto é recusado (lotação atingida)'
select i, left(resultado, 140) from aud.paralelo(jsonb_build_array(
  jsonb_build_object('sub', '33333333-3333-3333-3333-333333333333', 'sql', 'select public.dfp_ferias_solicitar(current_date + 200, current_date + 214)::text')));
select i, left(resultado, 140) from aud.paralelo(jsonb_build_array(
  jsonb_build_object('sub', 'c1c1c1c1-0000-4000-8000-000000000007', 'sql', 'select public.dfp_ferias_solicitar(current_date + 205, current_date + 219)::text')));
update public.dfp_ferias set status = 'CANCELADA' where servidor_id in ('u_fa','u_fc') and status in ('PENDENTE_CONFIRMACAO','APROVADA') and fim >= current_date + 60;
\echo '-- concorrente: os dois pedidos ao mesmo tempo (5 rodadas)'
create temp table c3 (rodada int, i int, resultado text);
do $$ declare k int; begin
  for k in 1..5 loop
    insert into c3 select k, p.i, left(p.resultado, 120) from aud.paralelo(jsonb_build_array(
      jsonb_build_object('sub', '33333333-3333-3333-3333-333333333333', 'sql', format('select public.dfp_ferias_solicitar(current_date + %s, current_date + %s)::text', 100 + k*40, 114 + k*40)),
      jsonb_build_object('sub', 'c1c1c1c1-0000-4000-8000-000000000007', 'sql', format('select public.dfp_ferias_solicitar(current_date + %s, current_date + %s)::text', 105 + k*40, 119 + k*40)))) p;
  end loop; end $$;
select rodada, i, resultado from c3 order by 1, 2;
select count(*) filter (where resultado like 'OK%') as aceitos, count(*) filter (where resultado like 'ERRO%') as recusados from c3;
select servidor_id, status, inicio, fim from public.dfp_ferias where servidor_id in ('u_fa','u_fc') and status = 'PENDENTE_CONFIRMACAO' and inicio >= current_date + 100 order by inicio;
