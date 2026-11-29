-- =====================================================================
-- DFP Campo v2.2 — Monitoramento de fontes oficiais de legislação
-- A função "monitorar-leis" (agendada) baixa cada página oficial cadastrada, calcula um resumo (SHA-256)
-- do texto e, se mudou, marca ALTERADA. NADA é aplicado automaticamente: o admin confere a norma,
-- publica a nova versão na base jurídica (com data de vigência) e marca como REVISADA.
-- Idempotente: pode rodar de novo sem efeito colateral.
-- =====================================================================

create table if not exists public.dfp_leis_monitoradas (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  titulo text not null check (length(titulo) between 3 and 200),
  url_fonte text not null check (url_fonte ~ '^https://[^[:space:]]+$' and length(url_fonte) between 12 and 500),
  ultimo_hash text,
  ultimo_tamanho integer,
  status text not null default 'NOVA' check (status in ('NOVA', 'OK', 'ALTERADA', 'ERRO', 'REVISADA')),
  detalhe text not null default '',
  verificado_em timestamptz,
  alterado_em timestamptz,
  revisado_por text,
  revisado_em timestamptz,
  criado_em timestamptz not null default now(),
  unique (tenant_id, url_fonte)
);

create or replace function app.leis_monitoradas_antes_gravar() returns trigger
language plpgsql security definer set search_path = ''
as $$ begin
  if auth.uid() is not null then
    -- usuário (admin) só cadastra, renomeia ou marca como revisada; hash/estado técnico é do servidor
    new.tenant_id := app.tenant_atual();
    if tg_op = 'UPDATE' then
      new.ultimo_hash := old.ultimo_hash; new.ultimo_tamanho := old.ultimo_tamanho;
      new.verificado_em := old.verificado_em; new.alterado_em := old.alterado_em;
      if new.status is distinct from old.status then
        if new.status <> 'REVISADA' then raise exception 'Somente "REVISADA" pode ser marcada pelo usuário.'; end if;
        new.revisado_por := app.servidor_id_atual(); new.revisado_em := now();
        new.detalhe := 'Revisada pela administração.';
      end if;
      if new.url_fonte is distinct from old.url_fonte then
        new.status := 'NOVA'; new.ultimo_hash := null; new.ultimo_tamanho := null; new.detalhe := '';
      end if;
    else
      new.status := 'NOVA'; new.ultimo_hash := null; new.detalhe := '';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists dfp_leis_monitoradas_antes_gravar on public.dfp_leis_monitoradas;
create trigger dfp_leis_monitoradas_antes_gravar before insert or update on public.dfp_leis_monitoradas
  for each row execute function app.leis_monitoradas_antes_gravar();

alter table public.dfp_leis_monitoradas enable row level security;
revoke all on table public.dfp_leis_monitoradas from anon, authenticated;
drop policy if exists dfp_leis_monitoradas_select on public.dfp_leis_monitoradas;
drop policy if exists dfp_leis_monitoradas_insert on public.dfp_leis_monitoradas;
drop policy if exists dfp_leis_monitoradas_update on public.dfp_leis_monitoradas;
drop policy if exists dfp_leis_monitoradas_delete on public.dfp_leis_monitoradas;
create policy dfp_leis_monitoradas_select on public.dfp_leis_monitoradas for select to authenticated
  using (tenant_id = (select app.tenant_atual()) and (select app.eh_chefia()));
create policy dfp_leis_monitoradas_insert on public.dfp_leis_monitoradas for insert to authenticated
  with check ((select app.eh_admin()));
create policy dfp_leis_monitoradas_update on public.dfp_leis_monitoradas for update to authenticated
  using (tenant_id = (select app.tenant_atual()) and (select app.eh_admin())) with check ((select app.eh_admin()));
create policy dfp_leis_monitoradas_delete on public.dfp_leis_monitoradas for delete to authenticated
  using (tenant_id = (select app.tenant_atual()) and (select app.eh_admin()));
grant select, insert, update, delete on public.dfp_leis_monitoradas to authenticated;

revoke all on function app.leis_monitoradas_antes_gravar() from public, anon, authenticated;
