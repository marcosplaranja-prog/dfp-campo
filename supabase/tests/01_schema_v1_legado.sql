-- SQL da v1 extraído do protótipo original (usado para testar a migração v1 -> v2)
-- SQL de Implantação — DFP Campo (SMF / FIPO Niterói) no Supabase
-- Cole no SQL Editor do Supabase e clique em RUN

create table if not exists public.dfp_usuarios (
  id text primary key,
  nome text not null,
  matricula text default '',
  coord text default '',
  role text default 'fiscal',
  email text unique not null,
  senha_hash text default '',
  trocar_senha boolean default true,
  seq integer default 0,
  updated_at timestamptz not null default now()
);

alter table public.dfp_usuarios enable row level security;
drop policy if exists "dfp_usuarios_all" on public.dfp_usuarios;
create policy "dfp_usuarios_all" on public.dfp_usuarios
  for all using (true) with check (true);

create table if not exists public.dfp_demandas (
  id text primary key,
  numero_ficha text default '',
  status text default 'Cadastrada',
  fiscal_id text default '',
  fiscal_email text default '',
  coordenacao text default '',
  referencia_sei text default '',
  razao_social text default '',
  bairro text default '',
  validacao_status text default 'Pendente',
  pdf_url text default '',
  payload jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

alter table public.dfp_demandas enable row level security;

drop policy if exists "dfp_demandas_all" on public.dfp_demandas;
create policy "dfp_demandas_all" on public.dfp_demandas
  for all using (true) with check (true);

-- Bucket de armazenamento dos PDFs de Despacho
insert into storage.buckets (id, name, public)
values ('dfp_despachos', 'dfp_despachos', true)
on conflict (id) do nothing;

drop policy if exists "dfp_despachos_select" on storage.objects;
create policy "dfp_despachos_select" on storage.objects
  for select using (bucket_id = 'dfp_despachos');

drop policy if exists "dfp_despachos_insert" on storage.objects;
create policy "dfp_despachos_insert" on storage.objects
  for insert with check (bucket_id = 'dfp_despachos');

drop policy if exists "dfp_despachos_update" on storage.objects;
create policy "dfp_despachos_update" on storage.objects
  for update using (bucket_id = 'dfp_despachos');

grant usage on schema public to anon, authenticated;
grant all on table public.dfp_usuarios to anon, authenticated;
grant all on table public.dfp_demandas to anon, authenticated;
create table if not exists public.dfp_legislacao (
  id text primary key,
  titulo text not null,
  categoria text default 'Outros',
  ano text default '2026',
  articles jsonb not null default '[]'::jsonb,
  uploaded_by text default '',
  updated_at timestamptz not null default now()
);

alter table public.dfp_legislacao enable row level security;
drop policy if exists "dfp_legislacao_all" on public.dfp_legislacao;
create policy "dfp_legislacao_all" on public.dfp_legislacao
  for all using (true) with check (true);

grant all on table public.dfp_legislacao to anon, authenticated;
create table if not exists public.dfp_documentos (
  id text primary key,
  tipo text not null,
  ano integer not null,
  seq_num integer not null,
  numero_doc text not null,
  razao_social text default '',
  cnpj text default '',
  inscricao text default '',
  endereco text default '',
  whatsapp text default '',
  email text default '',
  pdf_url text default '',
  assinado_govbr boolean default false,
  fiscal_nome text default '',
  fiscal_matricula text default '',
  payload jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

alter table public.dfp_documentos enable row level security;
drop policy if exists "dfp_documentos_all" on public.dfp_documentos;
create policy "dfp_documentos_all" on public.dfp_documentos
  for all using (true) with check (true);

grant all on table public.dfp_documentos to anon, authenticated;

create or replace function public.next_dfp_doc_num(p_tipo text, p_ano integer default extract(year from now())::integer)
returns table(seq_num integer, numero_doc text)
language plpgsql
security definer
as $$
declare
  v_seq integer;
  v_prefix text;
begin
  perform pg_advisory_xact_lock(hashtext(p_tipo || '_' || p_ano::text));
  select coalesce(max(d.seq_num), 0) + 1 into v_seq
  from public.dfp_documentos d
  where d.tipo = p_tipo and d.ano = p_ano;
  v_prefix := case when upper(p_tipo) like 'AUTO%' then 'AI' else 'INT' end;
  return query select v_seq, v_prefix || '-' || p_ano::text || '-' || lpad(v_seq::text, 4, '0');
end;
$$;

grant execute on function public.next_dfp_doc_num(text, integer) to anon, authenticated;
notify pgrst, 'reload schema';

-- Dados legados de exemplo (fictícios)
insert into public.dfp_usuarios (id, nome, matricula, coord, role, email, senha_hash, trocar_senha, seq) values
 ('u_admin','ADMIN TESTE','1.000.000-1','Inteligência e Atendimento','admin','admin.teste@fazenda.niteroi.rj.gov.br','hashlegado',false,0),
 ('u_coord','COORD TESTE','1.000.000-2','Licenciamento','coordenador','coord.teste@fazenda.niteroi.rj.gov.br','hashlegado',false,0),
 ('u_fa','FISCAL A','1.000.000-3','Licenciamento','fiscal','fiscal.a@fazenda.niteroi.rj.gov.br','',true,4),
 ('u_fb','FISCAL B','1.000.000-4','Publicidade','fiscal','fiscal.b@fazenda.niteroi.rj.gov.br','',true,0);
insert into public.dfp_demandas (id, numero_ficha, status, fiscal_id, coordenacao, razao_social, payload) values
 ('d_leg1','10000003-004','Concluída','u_fa','Licenciamento','Loja Legada Ltda','{"id":"d_leg1","fiscalId":"u_fa","status":"Concluída","numeroFicha":"10000003-004"}');
insert into public.dfp_documentos (id, tipo, ano, seq_num, numero_doc, razao_social, payload) values
 ('doc_leg1','AUTO DE INFRAÇÃO',2026,7,'AI-2026-0007','Loja Legada Ltda','{"codigoVerificacao":"ABCD1234"}');
