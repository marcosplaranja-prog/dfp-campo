-- =====================================================================
-- Testes v2.2 — monitoramento de fontes oficiais de legislação (dfp_leis_monitoradas)
-- Roda DEPOIS de 03 (usa Niterói e Manaus criados antes).
-- =====================================================================
\set ON_ERROR_STOP 1
\set uid_admin '11111111-1111-1111-1111-111111111111'
\set uid_coord '22222222-2222-2222-2222-222222222222'
\set uid_fa    '33333333-3333-3333-3333-333333333333'
\set uid_m_adm '66666666-6666-6666-6666-666666666666'

-- admin cadastra: tenant é forçado e status começa NOVA, mesmo se tentar forjar
reset role;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
insert into public.dfp_leis_monitoradas (tenant_id, titulo, url_fonte, status, ultimo_hash)
values ('manaus-am', 'Código de Posturas', 'https://leis.exemplo.gov.br/posturas', 'OK', 'forjado');
do $$ declare r record; begin
  select * into r from public.dfp_leis_monitoradas where url_fonte = 'https://leis.exemplo.gov.br/posturas';
  if r.tenant_id <> 'niteroi-rj' or r.status <> 'NOVA' or r.ultimo_hash is not null then
    raise exception 'FALHOU: cadastro aceitou tenant/estado forjado (%/%/%)', r.tenant_id, r.status, r.ultimo_hash; end if;
  raise notice 'ok: admin cadastra fonte; município e estado técnico não podem ser forjados';
end $$;
do $$ begin
  begin
    insert into public.dfp_leis_monitoradas (tenant_id, titulo, url_fonte) values ('x', 'Sem https', 'http://leis.exemplo.gov.br/a');
    raise exception 'FALHOU: aceitou http';
  exception when check_violation then raise notice 'ok: só aceita endereço https'; end;
end $$;

-- servidor (como o agendador) registra alteração
reset role;
select set_config('request.jwt.claim.sub', '', false);
update public.dfp_leis_monitoradas set ultimo_hash = 'h2', status = 'ALTERADA', alterado_em = now()
 where url_fonte = 'https://leis.exemplo.gov.br/posturas';

-- coordenador vê, mas não altera
select set_config('request.jwt.claim.sub', :'uid_coord', false);
set role authenticated;
do $$ declare n int; begin
  select count(*) into n from public.dfp_leis_monitoradas where status = 'ALTERADA';
  if n <> 1 then raise exception 'FALHOU: chefia não vê o alerta'; end if;
  update public.dfp_leis_monitoradas set status = 'REVISADA';
  get diagnostics n = row_count;
  if n <> 0 then raise exception 'FALHOU: coordenador marcou como revisada'; end if;
  raise notice 'ok: chefia vê alertas de legislação; só o admin marca como revisada';
end $$;

-- fiscal não vê
reset role;
select set_config('request.jwt.claim.sub', :'uid_fa', false);
set role authenticated;
do $$ begin
  if exists (select 1 from public.dfp_leis_monitoradas) then raise exception 'FALHOU: fiscal vê monitoramento'; end if;
  raise notice 'ok: fiscal não vê o monitoramento';
end $$;

-- admin de outro município não vê
reset role;
select set_config('request.jwt.claim.sub', :'uid_m_adm', false);
set role authenticated;
do $$ begin
  if exists (select 1 from public.dfp_leis_monitoradas) then raise exception 'FALHOU: outro município vê'; end if;
  raise notice 'ok: isolamento entre municípios no monitoramento';
end $$;

-- admin marca revisada (sem mexer no hash) e não pode voltar para OK à mão
reset role;
select set_config('request.jwt.claim.sub', :'uid_admin', false);
set role authenticated;
update public.dfp_leis_monitoradas set status = 'REVISADA', ultimo_hash = 'mexido' where url_fonte = 'https://leis.exemplo.gov.br/posturas';
do $$ declare r record; begin
  select * into r from public.dfp_leis_monitoradas where url_fonte = 'https://leis.exemplo.gov.br/posturas';
  if r.status <> 'REVISADA' or r.ultimo_hash <> 'h2' or r.revisado_por is null then raise exception 'FALHOU: revisão (% % %)', r.status, r.ultimo_hash, r.revisado_por; end if;
  begin
    update public.dfp_leis_monitoradas set status = 'OK' where id = r.id;
    raise exception 'FALHOU: admin forjou status OK';
  exception when raise_exception then
    if sqlerrm like 'FALHOU%' then raise; end if;
    raise notice 'ok: admin marca REVISADA (com autor e data); hash e outros estados são só do servidor';
  end;
end $$;
reset role;
select set_config('request.jwt.claim.sub', '', false);
