-- =====================================================================
-- DFP Campo 2.14.1 — CORREÇÕES URGENTES (Fase 0.5, parte de banco). Plano: docs/fases/FASE_0_5.md.
-- Idempotente (aplicar 2x seguidas não muda nada); sem begin/commit (pode ser reaplicada dentro de uma transação de teste);
-- termina com app.instalar_trava_sandbox(). Depende só do esquema-base, da SaaS Fase 1 e do sandbox (Fase 2); funciona com
-- ou sem as migrações da 2.14/2.15. A REVERSÃO está comentada no fim do arquivo.
--
--  1. APP-CONF-1 (servidor): dfp_salvar_demanda recusa, com mensagem para o usuário (22023), fiscal, coordenação e autor
--     ("criadoPor") que não sejam do município de quem grava. Fiscal e coordenação que NÃO mudam numa ficha existente
--     continuam aceitos (dados antigos). Todo o resto da função é igual à da base (dfp_base.sql:683-797).
--     Levantamento das demais RPCs: apreensão e lacre aceitavam demanda/documento de outro município (gatilho novo recusa).
--  2. SRV-1: índice em dfp_documentos(demanda_id). Medido com a carga da auditoria (40 mil fichas e 160 mil documentos em
--     Niterói): dfp_painel_indicadores > 60 s → 0,85 s (diretor) / 0,4 s (coordenador). Nenhum outro índice se justificou
--     (as demais lentidões da chefia são de consulta — SRV-5 — e não de índice).
--  3. SRV-2: a trilha de auditoria continua encadeada por município (mesmo hash, mesma verificação), mas o elo é feito no
--     COMMIT (gatilho de restrição adiado), e não mais no meio da transação de negócio: a trava da cadeia passa a ser a
--     ÚLTIMA trava pedida pela transação e fica só o tempo de encadear os eventos dela. Acaba o deadlock "linha × cadeia"
--     (chefia redistribuindo × fiscal sincronizando) e a espera de um fiscal pela transação longa de outro.
--     Consequências: dentro da transação que gravou, o evento ainda não tem seq_cadeia/hash (fica 0/''); ocorrido_em continua
--     sendo a hora da gravação, então a ordem da cadeia (commit) pode diferir em milissegundos da ordem de ocorrido_em entre
--     transações simultâneas; um ALTER TABLE em dfp_auditoria não pode rodar na MESMA transação depois de gravar auditoria
--     ("pending trigger events") — migrações futuras devem alterar a tabela antes de auditar algo.
--  4. Telemetria de erros do cliente (LGPD): tabela dfp_erros_cliente (RLS ligada, sem acesso direto), registro saneado no
--     servidor (dfp_registrar_erro_cliente), painel do admin (dfp_admin_erros_cliente) e expurgo de 90 dias.
-- SRV-12 (rotina mensal da 2.15 numa transação só) NÃO entra aqui: o tempo está nas chamadas por linha de app.prod_cfg dentro
-- de app.prod_apurar (não falta índice) e a correção exige transações por servidor chamadas pelo agendador (SRV-4).
-- =====================================================================

-- ---------------------------------------------------------------------------------------------- 1. APP-CONF-1 (servidor)
-- Pertinência ao município de QUEM CHAMA (app.tenant_atual): não serve de oráculo sobre outros municípios.
create or replace function app.servidor_do_meu_municipio(p_servidor text) returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.dfp_servidores s where s.id = p_servidor and s.tenant_id = app.tenant_atual()) $$;

-- coordenação cadastrada no município ou usada por algum servidor dele (ativo ou não)
create or replace function app.coordenacao_do_meu_municipio(p_coord text) returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce(btrim(p_coord), '') = ''
      or exists (select 1 from public.dfp_coordenacoes c where c.tenant_id = app.tenant_atual() and lower(btrim(c.nome)) = lower(btrim(p_coord)))
      or exists (select 1 from public.dfp_servidores s where s.tenant_id = app.tenant_atual() and lower(btrim(s.coord)) = lower(btrim(p_coord)))
$$;

-- Gravação com controle de concorrência otimista (versão) — respeita RLS (security invoker)
create or replace function public.dfp_salvar_demanda(p_demanda jsonb, p_versao_esperada integer default null)
returns jsonb language plpgsql security invoker set search_path = ''
as $$
declare
  v_me public.dfp_servidores := app.exigir_servidor();
  v_id text := nullif(trim(coalesce(p_demanda->>'id', '')), '');
  v_old public.dfp_demandas;
  v_row public.dfp_demandas;
  v_existe boolean := false;
  v_payload jsonb;
  v_fiscal text; v_status text; v_valid text; v_ficha text; v_coord text; v_fim integer;
  v_k text; v_autor text;
begin
  if v_id is null or length(v_id) > 80 or v_id !~ '^[A-Za-z0-9_.:-]+$' then
    raise exception 'DFP: identificador de demanda inválido' using errcode = '22023';
  end if;
  if pg_column_size(p_demanda) > 600000 then
    raise exception 'DFP: ficha excede 600 KB — anexos devem ir para o armazenamento' using errcode = '54000';
  end if;
  if coalesce(p_demanda->>'isTest', 'false') = 'true' then
    raise exception 'DFP: registros do Modo Teste não são gravados na nuvem' using errcode = '22023';
  end if;

  v_payload := p_demanda - '_versao' - '_conflito' - '_pendente';
  v_payload := v_payload || jsonb_build_object(
    'fotos', coalesce((select jsonb_agg(f - 'dataUrl') from jsonb_array_elements(
                        case when jsonb_typeof(v_payload->'fotos') = 'array' then v_payload->'fotos' else '[]'::jsonb end) f), '[]'::jsonb),
    'docsFiscais', coalesce((select jsonb_agg(f - 'dataUrl') from jsonb_array_elements(
                        case when jsonb_typeof(v_payload->'docsFiscais') = 'array' then v_payload->'docsFiscais' else '[]'::jsonb end) f), '[]'::jsonb));

  select * into v_old from public.dfp_demandas d where d.id = v_id for update;
  v_existe := found;

  if v_existe then
    if p_versao_esperada is not null and v_old.versao <> p_versao_esperada then
      return jsonb_build_object('status', 'conflito', 'versao_servidor', v_old.versao,
        'atualizado_por', v_old.atualizado_por, 'updated_at', v_old.updated_at,
        'servidor', v_old.payload || jsonb_build_object('_versao', v_old.versao));
    end if;
    v_fiscal := case when v_me.role = 'fiscal' then v_old.fiscal_id
                     else coalesce(nullif(v_payload->>'fiscalId', ''), v_old.fiscal_id) end;
    v_status := coalesce(nullif(v_payload->>'status', ''), v_old.status);
    if v_me.role = 'fiscal' then
      v_valid := coalesce(v_old.validacao_status, 'Pendente');
      if v_valid = 'Não Validada' and v_status = 'Concluída' then v_valid := 'Pendente'; end if;
      v_payload := v_payload || jsonb_strip_nulls(jsonb_build_object(
        'validacaoParecer', v_old.payload->'validacaoParecer',
        'validacaoData', v_old.payload->'validacaoData',
        'validacaoAutor', v_old.payload->'validacaoAutor'));
    else
      v_valid := coalesce(nullif(v_payload->>'validacaoStatus', ''), v_old.validacao_status, 'Pendente');
    end if;
    v_ficha := coalesce(nullif(v_old.numero_ficha, ''), nullif(v_payload->>'numeroFicha', ''), '');
    if v_ficha like 'PROV-%' and coalesce(v_payload->>'numeroFicha', '') not like 'PROV-%' then
      v_ficha := coalesce(nullif(v_payload->>'numeroFicha', ''), v_ficha);
    end if;
  else
    if v_me.role = 'fiscal' and coalesce(nullif(v_payload->>'fiscalId', ''), v_me.id) <> v_me.id then
      raise exception 'DFP: o fiscal só pode criar demandas próprias (ofício)' using errcode = '42501';
    end if;
    v_fiscal := case when v_me.role = 'fiscal' then v_me.id else nullif(v_payload->>'fiscalId', '') end;
    v_status := coalesce(nullif(v_payload->>'status', ''), 'Cadastrada');
    v_valid := case when v_me.role = 'fiscal' then 'Pendente' else coalesce(nullif(v_payload->>'validacaoStatus', ''), 'Pendente') end;
    v_ficha := coalesce(v_payload->>'numeroFicha', '');
  end if;

  -- 2.14.1 (APP-CONF-1): a ficha só referencia servidores do município de quem grava. Fiscal que não muda numa ficha
  -- existente não é reconferido (dados antigos); fiscal novo, de outro município ou inexistente, é recusado (mesma
  -- resposta nos dois casos: não revela o que existe em outro município).
  if coalesce(v_fiscal, '') <> '' and (not v_existe or v_fiscal is distinct from v_old.fiscal_id)
     and not app.servidor_do_meu_municipio(v_fiscal) then
    raise exception 'DFP: o fiscal indicado na ficha não pertence ao seu município — a ficha não foi gravada. Escolha um fiscal da sua equipe.'
      using errcode = '22023';
  end if;
  foreach v_k in array array['criadoPor', 'criado_por'] loop
    v_autor := nullif(btrim(coalesce(v_payload->>v_k, '')), '');
    if v_autor is not null and v_autor is distinct from nullif(btrim(coalesce(v_old.payload->>v_k, '')), '')
       and not app.servidor_do_meu_municipio(v_autor) then
      raise exception 'DFP: o autor indicado na ficha não pertence ao seu município — a ficha não foi gravada.' using errcode = '22023';
    end if;
  end loop;

  if v_status not in ('Cadastrada', 'Em atendimento', 'Concluída') then raise exception 'DFP: status inválido: %', v_status; end if;
  if v_valid not in ('Pendente', 'Validada', 'Não Validada') then v_valid := 'Pendente'; end if;

  select s.coord into v_coord from public.dfp_servidores s where s.id = v_fiscal;
  v_coord := coalesce(nullif(v_payload->>'coord', ''), v_coord, v_old.coordenacao, '');
  -- 2.14.1 (APP-CONF-1): coordenação nova precisa ser do município (cadastrada ou de algum servidor dele)
  if v_coord <> '' and (not v_existe or v_coord is distinct from v_old.coordenacao) and not app.coordenacao_do_meu_municipio(v_coord) then
    raise exception 'DFP: a coordenação "%" não está cadastrada no seu município — a ficha não foi gravada. Escolha uma coordenação da lista (Equipe › Coordenações).',
      left(v_coord, 80) using errcode = '22023';
  end if;

  -- Número definitivo da ficha, se concluída sem número (ou com número provisório offline)
  if v_status = 'Concluída' and v_fiscal is not null and (v_ficha = '' or v_ficha like 'PROV-%') then
    select a.fim into v_fim from app.alocar_numeros(v_me.tenant_id, 'FICHA:' || v_fiscal, 0, 1) a;
    v_ficha := app.formatar_numero(v_me.tenant_id, 'FICHA:' || v_fiscal, 0, v_fim);
  end if;

  -- Autoria da validação é definida pelo servidor, não pelo aparelho
  if v_me.role <> 'fiscal' and v_valid is distinct from coalesce(v_old.validacao_status, 'Pendente') then
    v_payload := v_payload || jsonb_build_object('validacaoAutor', v_me.nome,
      'validacaoData', to_char(now() at time zone app.fuso(v_me.tenant_id), 'DD/MM/YYYY HH24:MI'));
  end if;

  v_payload := v_payload || jsonb_build_object('numeroFicha', v_ficha, 'fiscalId', v_fiscal, 'status', v_status,
                                               'validacaoStatus', v_valid, 'coord', v_coord);

  if v_existe then
    update public.dfp_demandas d set
      numero_ficha = v_ficha, status = v_status, fiscal_id = v_fiscal,
      fiscal_email = coalesce((select s.email from public.dfp_servidores s where s.id = v_fiscal), ''),
      coordenacao = v_coord,
      referencia_sei = left(coalesce(v_payload->>'referencia', ''), 120),
      razao_social = left(coalesce(v_payload->>'razaoSocial', ''), 250),
      bairro = left(coalesce(v_payload->>'bairro', ''), 80),
      cnpj = upper(regexp_replace(coalesce(v_payload->>'cnpj', ''), '[^0-9A-Za-z]', '', 'g')),
      prazo_limite = app.data_valida(v_payload->>'prazoLimite'),
      validacao_status = v_valid,
      pdf_path = coalesce(nullif(v_payload->>'pdfPath', ''), d.pdf_path),
      payload = v_payload
    where d.id = v_id
    returning * into v_row;
  else
    insert into public.dfp_demandas (id, tenant_id, numero_ficha, status, fiscal_id, fiscal_email, coordenacao,
      referencia_sei, razao_social, bairro, cnpj, prazo_limite, validacao_status, pdf_path, payload)
    values (v_id, v_me.tenant_id, v_ficha, v_status, v_fiscal,
      coalesce((select s.email from public.dfp_servidores s where s.id = v_fiscal), ''), v_coord,
      left(coalesce(v_payload->>'referencia', ''), 120), left(coalesce(v_payload->>'razaoSocial', ''), 250),
      left(coalesce(v_payload->>'bairro', ''), 80),
      upper(regexp_replace(coalesce(v_payload->>'cnpj', ''), '[^0-9A-Za-z]', '', 'g')),
      app.data_valida(v_payload->>'prazoLimite'), v_valid, nullif(v_payload->>'pdfPath', ''), v_payload)
    returning * into v_row;
  end if;

  return jsonb_build_object('status', 'ok', 'versao', v_row.versao, 'numero_ficha', v_row.numero_ficha,
    'validacao_status', v_row.validacao_status, 'demanda', v_row.payload || jsonb_build_object('_versao', v_row.versao));
end $$;

-- Levantamento das outras RPCs que recebem id de fora (sonda que procura, depois de cada uma das 191 RPCs chamadas como usuário
-- de Manaus com ids de Niterói, linha de Manaus que referencie Niterói): só dfp_salvar_demanda (acima) e, lido no código,
-- dfp_apreensao_registrar / dfp_lacre_registrar, que gravam demanda_id/documento_id do payload sem conferir o município. A ficha
-- pode ainda não ter sido sincronizada (o app manda o id da ficha aberta), então id INEXISTENTE continua aceito; id que existe
-- em OUTRO município é recusado. Gatilho (não muda as RPCs): vale para qualquer caminho de gravação.
create or replace function app.referencias_do_municipio() returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if coalesce(new.demanda_id, '') <> '' and (tg_op = 'INSERT' or new.demanda_id is distinct from old.demanda_id)
     and exists (select 1 from public.dfp_demandas d where d.id = new.demanda_id and d.tenant_id is distinct from new.tenant_id) then
    raise exception 'DFP: a ficha indicada não pertence ao seu município — nada foi gravado.' using errcode = '22023';
  end if;
  if coalesce(new.documento_id, '') <> '' and (tg_op = 'INSERT' or new.documento_id is distinct from old.documento_id)
     and exists (select 1 from public.dfp_documentos d where d.id = new.documento_id and d.tenant_id is distinct from new.tenant_id) then
    raise exception 'DFP: o documento indicado não pertence ao seu município — nada foi gravado.' using errcode = '22023';
  end if;
  return new;
end $$;
do $$
declare t text;
begin
  foreach t in array array['dfp_apreensoes', 'dfp_lacres'] loop
    if to_regclass('public.' || t) is not null and not exists (select 1 from pg_trigger g where g.tgrelid = ('public.' || t)::regclass
                                                                  and g.tgname = t || '_municipio_ref') then
      execute format('create trigger %I before insert or update of demanda_id, documento_id on public.%I for each row execute function app.referencias_do_municipio()',
                     t || '_municipio_ref', t);
    end if;
  end loop;
end $$;

-- ---------------------------------------------------------------------------------------------- 2. SRV-1 (índice)
-- app.desfecho_demanda (painel do gestor) procura os documentos de cada ficha concluída por demanda_id. Sem índice, uma varredura
-- de dfp_documentos por ficha. Em base grande, crie antes, fora da migração, com o MESMO nome (a migração então não faz nada):
--   create index concurrently if not exists dfp_documentos_demanda_idx on public.dfp_documentos (demanda_id) where demanda_id is not null;
create index if not exists dfp_documentos_demanda_idx on public.dfp_documentos (demanda_id) where demanda_id is not null;

-- ---------------------------------------------------------------------------------------------- 3. SRV-2 (cadeia de auditoria)
-- Antes: o gatilho BEFORE INSERT pegava a trava consultiva do município, lia o último hash e encadeava — e a trava ficava até
-- o fim da transação de negócio (que ainda iria travar outras linhas). Agora:
--   (a) BEFORE INSERT (app.auditoria_encadear, mesmo gatilho): só carimba ocorrido_em e deixa o evento PENDENTE (seq_cadeia 0,
--       hash vazio) — valores de cadeia enviados por quem insere são ignorados;
--   (b) AFTER INSERT adiado para o COMMIT (gatilho de restrição dfp_auditoria_encadear_commit): pega a trava do município, lê o
--       último elo já confirmado e preenche seq_cadeia, hash_anterior e hash (mesma fórmula: app.auditoria_hash). Os eventos de
--       uma transação entram na ordem em que foram gravados;
--   (c) a imutabilidade (dfp_auditoria_imutavel) continua recusando UPDATE/DELETE, exceto esse preenchimento único do elo de um
--       evento pendente, feito pelo próprio gatilho (todas as demais colunas iguais);
--   (d) a verificação ignora só os eventos PENDENTES gravados pela própria transação que verifica (serão encadeados no commit).
create or replace function app.auditoria_encadear() returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  new.ocorrido_em := clock_timestamp();
  new.seq_cadeia := 0;
  new.hash_anterior := null;
  new.hash := '';
  perform set_config('dfp.auditoria_pendente', 'sim', true);
  return new;
end $$;

create or replace function app.auditoria_encadear_commit() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare a public.dfp_auditoria; v_prev text;
begin
  -- a trava da cadeia é pedida no commit, depois de todas as travas de linha da transação
  perform pg_advisory_xact_lock(hashtext('dfp_auditoria:' || new.tenant_id));
  select * into a from public.dfp_auditoria x where x.id = new.id;
  if a.id is null or a.seq_cadeia <> 0 or a.hash <> '' then return null; end if;   -- já encadeado
  select x.hash into v_prev from public.dfp_auditoria x
   where x.tenant_id = new.tenant_id and x.seq_cadeia > 0 order by x.seq_cadeia desc limit 1;
  a.seq_cadeia := nextval('public.dfp_auditoria_cadeia_seq');
  a.hash_anterior := v_prev;
  a.hash := app.auditoria_hash(a);
  perform set_config('dfp.auditoria_encadeando', 'sim', true);
  update public.dfp_auditoria x set seq_cadeia = a.seq_cadeia, hash_anterior = a.hash_anterior, hash = a.hash where x.id = a.id;
  perform set_config('dfp.auditoria_encadeando', '', true);
  return null;
end $$;

create or replace function app.auditoria_imutavel() returns trigger
language plpgsql set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and coalesce(current_setting('dfp.auditoria_encadeando', true), '') = 'sim'
     and old.seq_cadeia = 0 and old.hash = '' and new.seq_cadeia > 0 and new.hash ~ '^[0-9a-f]{64}$'
     and (to_jsonb(new) - array['seq_cadeia', 'hash_anterior', 'hash']) = (to_jsonb(old) - array['seq_cadeia', 'hash_anterior', 'hash']) then
    return new;
  end if;
  raise exception 'DFP: registro append-only (%), alteração/exclusão proibida', tg_table_name using errcode = '42501';
end $$;

-- gatilhos só são (re)criados quando faltam ou estão diferentes: reaplicar a migração numa transação que já gravou auditoria
-- (eventos adiados pendentes) não esbarra em "pending trigger events"
do $$ begin
  if not exists (select 1 from pg_trigger t where t.tgrelid = 'public.dfp_auditoria'::regclass and t.tgname = 'dfp_auditoria_imutavel'
                   and t.tgfoid = 'app.auditoria_imutavel()'::regprocedure) then
    drop trigger if exists dfp_auditoria_imutavel on public.dfp_auditoria;
    create trigger dfp_auditoria_imutavel before update or delete on public.dfp_auditoria
      for each row execute function app.auditoria_imutavel();
  end if;
  if not exists (select 1 from pg_trigger t where t.tgrelid = 'public.dfp_auditoria'::regclass and t.tgname = 'dfp_auditoria_encadear_commit'
                   and t.tgfoid = 'app.auditoria_encadear_commit()'::regprocedure and t.tgdeferrable and t.tginitdeferred) then
    drop trigger if exists dfp_auditoria_encadear_commit on public.dfp_auditoria;
    create constraint trigger dfp_auditoria_encadear_commit after insert on public.dfp_auditoria
      deferrable initially deferred for each row execute function app.auditoria_encadear_commit();
  end if;
end $$;

create or replace function public.dfp_verificar_cadeia_auditoria(p_limite integer default 20000)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare v public.dfp_servidores := app.exigir_servidor(); r public.dfp_auditoria; v_prev text; v_n integer := 0; v_pend integer := 0;
        v_minha boolean := coalesce(current_setting('dfp.auditoria_pendente', true), '') = 'sim';
begin
  if v.role not in ('diretor', 'admin') then raise exception 'DFP: verificação restrita à direção/admin' using errcode = '42501'; end if;
  for r in select * from public.dfp_auditoria a where a.tenant_id = v.tenant_id order by a.seq_cadeia asc limit greatest(1, least(p_limite, 200000)) loop
    -- 2.14.1: evento gravado por ESTA transação, ainda sem elo (é encadeado no commit)
    if v_minha and r.seq_cadeia = 0 and r.hash = '' then v_pend := v_pend + 1; continue; end if;
    v_n := v_n + 1;
    if r.hash_anterior is distinct from v_prev or r.hash <> app.auditoria_hash(r) then
      return jsonb_build_object('status', 'violada', 'verificados', v_n, 'registro_id', r.id, 'ocorrido_em', r.ocorrido_em);
    end if;
    v_prev := r.hash;
  end loop;
  return jsonb_build_object('status', 'integra', 'verificados', v_n, 'ultimo_hash', v_prev)
      || case when v_pend > 0 then jsonb_build_object('pendentes_desta_transacao', v_pend) else '{}'::jsonb end;
end $$;

-- ---------------------------------------------------------------------------------------------- 4. Telemetria de erros do cliente
-- Só dados técnicos: versão, tela, código, mensagem e pilha SANEADAS no servidor (e-mail, CPF/CNPJ, telefone, tokens, query
-- string e sequências longas de dígitos são mascarados, mesmo que o app esqueça), navegador resumido (família/versão/sistema,
-- sem modelo do aparelho). Nada de nome, CPF ou conteúdo de ficha — o app não deve enviar; o servidor mascara o que reconhece.
-- Base legal: execução de política pública / interesse legítimo (servidor público em serviço); retenção de 90 dias.
create table if not exists public.dfp_erros_cliente (
  id bigint generated always as identity primary key,
  tenant_id text not null references public.dfp_tenants(id) on delete cascade,
  servidor_id text references public.dfp_servidores(id) on delete set null,
  versao_app text not null default '' check (length(versao_app) <= 30),
  tela text not null default '' check (length(tela) <= 60),
  codigo text not null default '' check (length(codigo) <= 40),
  mensagem text not null default '' check (length(mensagem) <= 300),
  pilha text not null default '' check (length(pilha) <= 2000),
  user_agent text not null default '' check (length(user_agent) <= 80),
  ocorrido_em timestamptz not null,
  recebido_em timestamptz not null default now(),
  hash text not null check (hash ~ '^[0-9a-f]{64}$')
);
create index if not exists dfp_erros_cliente_servidor_idx on public.dfp_erros_cliente (servidor_id, recebido_em desc);
create index if not exists dfp_erros_cliente_tenant_idx on public.dfp_erros_cliente (tenant_id, ocorrido_em desc);
create index if not exists dfp_erros_cliente_recebido_idx on public.dfp_erros_cliente (recebido_em);
alter table public.dfp_erros_cliente enable row level security;
-- sem política: ninguém lê nem grava direto (só as RPCs abaixo)
revoke all on table public.dfp_erros_cliente from public, anon, authenticated;
do $$ declare q text := pg_get_serial_sequence('public.dfp_erros_cliente', 'id');
begin
  if q is not null then execute format('revoke all on sequence %s from public, anon, authenticated', q); end if;
end $$;

-- texto técnico sem dado pessoal reconhecível
create or replace function app.erro_cliente_sanear(p text, p_max integer) returns text
language plpgsql immutable set search_path = ''
as $$
declare v text := left(coalesce(p, ''), 8000); m text;
begin
  v := regexp_replace(v, '[\x01-\x08\x0B\x0C\x0E-\x1F\x7F]', ' ', 'g');
  -- e-mail
  v := regexp_replace(v, '[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+', '[email]', 'g');
  -- tokens (JWT, Bearer, chave=valor sensível, link de importação)
  v := regexp_replace(v, 'eyJ[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]*', '[token]', 'g');
  v := regexp_replace(v, '(bearer)\s+[A-Za-z0-9._~+/=-]{8,}', '\1 [token]', 'gi');
  v := regexp_replace(v, '(token|access_token|refresh_token|apikey|api_key|senha|password|secret|importar|cpf|cnpj|email|telefone)(\s*[=:]\s*)[^\s&#,;"''<>)]+',
                      '\1\2[oculto]', 'gi');
  -- query string e fragmento de URL (o caminho e a posição arquivo:linha:coluna ficam)
  v := regexp_replace(v, '((https?|wss?)://[^\s?#"''<>()]*)\?[^\s#"''<>():]*', '\1?[...]', 'gi');
  v := regexp_replace(v, '((https?|wss?)://[^\s?#"''<>()]*)#[^\s"''<>():]*', '\1#[...]', 'gi');
  -- CNPJ (numérico ou alfanumérico) e CPF com máscara
  v := regexp_replace(v, '\m[0-9A-Za-z]{2}\.[0-9A-Za-z]{3}\.[0-9A-Za-z]{3}/[0-9A-Za-z]{4}-?[0-9]{2}\M', '[cnpj]', 'g');
  v := regexp_replace(v, '\m[0-9]{3}\.[0-9]{3}\.[0-9]{3}-?[0-9]{2}\M', '[cpf]', 'g');
  -- CNPJ alfanumérico sem máscara (só quando o dígito verificador confere)
  for m in select distinct x[1] from regexp_matches(v, '\m([0-9A-Z]{12}[0-9]{2})\M', 'g') x loop
    if m ~ '[A-Z]' and app.cnpj_valido(m) then v := replace(v, m, '[cnpj]'); end if;
  end loop;
  -- telefone: (21) 99999-9999, 21 9999-9999, +55 21 99999 9999
  v := regexp_replace(v, '(\+?55[\s.-]?)?\(?\m[0-9]{2}\)?[\s.-]?9?[0-9]{4}[\s.-]?[0-9]{4}\M', '[telefone]', 'g');
  -- CPF/CNPJ/telefone sem máscara e qualquer sequência longa de dígitos
  v := regexp_replace(v, '[0-9]{6,}', '[n]', 'g');
  return left(btrim(v), greatest(p_max, 0));
end $$;

-- "Chrome 131 / Android" — sem modelo do aparelho nem versão completa
create or replace function app.erro_cliente_ua(p text) returns text
language sql immutable set search_path = ''
as $$
  with u as (select left(coalesce(p, ''), 1000) as t)
  select left(concat_ws(' / ',
    case when u.t ~ 'Edg[A-Za-z]*/[0-9]' then 'Edge ' || substring(u.t from 'Edg[A-Za-z]*/([0-9]+)')
         when u.t ~ 'OPR/[0-9]' then 'Opera ' || substring(u.t from 'OPR/([0-9]+)')
         when u.t ~ 'SamsungBrowser/[0-9]' then 'Samsung Internet ' || substring(u.t from 'SamsungBrowser/([0-9]+)')
         when u.t ~ '(Firefox|FxiOS)/[0-9]' then 'Firefox ' || substring(u.t from '(?:Firefox|FxiOS)/([0-9]+)')
         when u.t ~ '(Chrome|CriOS)/[0-9]' then 'Chrome ' || substring(u.t from '(?:Chrome|CriOS)/([0-9]+)')
         when u.t ~ 'Version/[0-9][0-9.]* (Mobile/[^ ]+ )?Safari' then 'Safari ' || substring(u.t from 'Version/([0-9]+)')
         when u.t <> '' then 'outro' end,
    case when u.t ~ 'Android' then 'Android' when u.t ~ '(iPhone|iPad|iPod)' then 'iOS' when u.t ~ 'Windows' then 'Windows'
         when u.t ~ 'CrOS' then 'ChromeOS' when u.t ~ 'Mac OS X|Macintosh' then 'macOS' when u.t ~ 'Linux' then 'Linux' end), 80)
    from u
$$;

-- Registro de UM erro do app. Contrato: p = {versao_app, tela, codigo, mensagem, pilha, user_agent, ocorrido_em} → {ok: true}.
-- Chaves desconhecidas são ignoradas (nunca gravadas). Limite: 60 registros por servidor por hora (excedente descartado, a
-- resposta continua {ok: true} para o app não insistir). Usuário do ambiente de testes (sandbox): nada é gravado.
create or replace function public.dfp_registrar_erro_cliente(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_me public.dfp_servidores;
  v_versao text; v_tela text; v_codigo text; v_msg text; v_pilha text; v_ua text; v_quando timestamptz; v_hash text; v_quadro text;
  v_txt text;
begin
  select * into v_me from public.dfp_servidores s where s.auth_user_id = auth.uid() and s.ativo limit 1;
  if v_me.id is null then
    raise exception 'DFP: acesso negado — usuário sem servidor ativo vinculado' using errcode = '42501';
  end if;
  if p is null or jsonb_typeof(p) <> 'object' then
    raise exception 'DFP: registro de erro inválido (esperado um objeto)' using errcode = '22023';
  end if;
  if pg_column_size(p) > 16384 then
    raise exception 'DFP: registro de erro grande demais (máximo 16 KB)' using errcode = '22023';
  end if;
  if coalesce(v_me.sandbox, false) or public.is_sandbox_user() then
    return jsonb_build_object('ok', true);
  end if;

  v_versao := left(regexp_replace(coalesce(p->>'versao_app', ''), '[^0-9A-Za-z._+-]', '', 'g'), 30);
  v_txt := regexp_replace(coalesce(p->>'tela', ''), '[?#].*$', '');                         -- nome da tela, nunca a URL completa
  v_tela := left(btrim(regexp_replace(app.erro_cliente_sanear(v_txt, 200), '[^0-9A-Za-zÀ-ÿ _./:()\[\]-]', '', 'g')), 60);
  v_codigo := left(regexp_replace(app.erro_cliente_sanear(coalesce(p->>'codigo', ''), 200), '[^0-9A-Za-z_.:()\[\]-]', '', 'g'), 40);
  v_msg := left(regexp_replace(app.erro_cliente_sanear(p->>'mensagem', 2000), '\s+', ' ', 'g'), 300);
  v_pilha := app.erro_cliente_sanear(p->>'pilha', 2000);
  v_ua := app.erro_cliente_ua(p->>'user_agent');
  if v_msg = '' and v_codigo = '' then
    raise exception 'DFP: informe a mensagem ou o código do erro' using errcode = '22023';
  end if;
  begin
    v_quando := case when coalesce(p->>'ocorrido_em', '') ~ '^\d{4}-\d{2}-\d{2}' then (p->>'ocorrido_em')::timestamptz end;
  exception when others then v_quando := null;
  end;
  -- hora do aparelho só é aceita se plausível (até 30 dias atrás, até 5 min no futuro)
  if v_quando is null or v_quando > now() + interval '5 minutes' or v_quando < now() - interval '30 days' then v_quando := now(); end if;

  -- agrupamento: código + tela + mensagem sem números + 1º quadro da pilha sem linha/coluna
  v_quadro := coalesce((select l from regexp_split_to_table(v_pilha, '\n') l where btrim(l) <> '' and l !~* '^\s*(error|typeerror|referenceerror|syntaxerror|rangeerror)\M' limit 1), '');
  v_hash := app.sha256_hex(v_codigo || '|' || lower(v_tela) || '|' || regexp_replace(lower(v_msg), '[0-9]+', '#', 'g') || '|' ||
                           regexp_replace(btrim(v_quadro), '[0-9]+', '#', 'g'));

  -- limite por servidor, com trava (chamadas em paralelo não furam o limite)
  perform pg_advisory_xact_lock(hashtext('dfp_erros_cliente:' || v_me.id));
  if (select count(*) from public.dfp_erros_cliente e where e.servidor_id = v_me.id and e.recebido_em > now() - interval '1 hour') >= 60 then
    return jsonb_build_object('ok', true);
  end if;

  insert into public.dfp_erros_cliente (tenant_id, servidor_id, versao_app, tela, codigo, mensagem, pilha, user_agent, ocorrido_em, hash)
  values (v_me.tenant_id, v_me.id, v_versao, v_tela, v_codigo, v_msg, v_pilha, v_ua, v_quando, v_hash);

  -- expurgo automático (90 dias), em lotes pequenos, aproveitando o registro (funciona sem agendador)
  delete from public.dfp_erros_cliente e
   where e.id in (select x.id from public.dfp_erros_cliente x where x.recebido_em < now() - interval '90 days'
                   order by x.recebido_em limit 200 for update skip locked);
  return jsonb_build_object('ok', true);
end $$;

-- Painel "Saúde do app": erros agrupados por hash nos últimos p_dias (1 a 90). Admin do município: só o município dele.
-- Administrador da plataforma (sem ser admin de município): todos os municípios juntos (sem identificar município nem servidor).
-- Contrato: → {itens: [{hash, codigo, tela, mensagem, versao_app, ocorrencias, servidores, primeiro_em, ultimo_em}]}
create or replace function public.dfp_admin_erros_cliente(p_dias integer default 7) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores; v_dias integer := least(greatest(coalesce(p_dias, 7), 1), 90); v_tenant text; v_todos boolean := false;
begin
  select * into v_me from public.dfp_servidores s where s.auth_user_id = auth.uid() and s.ativo limit 1;
  if v_me.id is not null and v_me.role = 'admin' and not coalesce(v_me.sandbox, false) and not public.is_sandbox_user() then
    v_tenant := v_me.tenant_id;
  elsif public.is_platform_admin() then
    v_todos := true;
  else
    raise exception 'DFP: apenas o administrador do município vê os erros do aplicativo' using errcode = '42501';
  end if;
  return jsonb_build_object('itens', coalesce((
    select jsonb_agg(jsonb_build_object('hash', g.hash, 'codigo', g.codigo, 'tela', g.tela, 'mensagem', g.mensagem, 'versao_app', g.versao_app,
                                        'ocorrencias', g.ocorrencias, 'servidores', g.servidores, 'primeiro_em', g.primeiro_em, 'ultimo_em', g.ultimo_em)
                     order by g.ocorrencias desc, g.ultimo_em desc, g.hash)
      from (select e.hash,
                   (array_agg(e.codigo order by e.ocorrido_em desc, e.id desc))[1] as codigo,
                   (array_agg(e.tela order by e.ocorrido_em desc, e.id desc))[1] as tela,
                   (array_agg(e.mensagem order by e.ocorrido_em desc, e.id desc))[1] as mensagem,
                   (array_agg(e.versao_app order by e.ocorrido_em desc, e.id desc))[1] as versao_app,
                   count(*) as ocorrencias, count(distinct e.servidor_id) as servidores,
                   min(e.ocorrido_em) as primeiro_em, max(e.ocorrido_em) as ultimo_em
              from public.dfp_erros_cliente e
             where (v_todos or e.tenant_id = v_tenant) and e.ocorrido_em >= now() - make_interval(days => v_dias)
             group by e.hash
             order by count(*) desc, max(e.ocorrido_em) desc
             limit 200) g), '[]'::jsonb));
end $$;

-- Expurgo completo (> 90 dias), para o agendador existente (pg_cron na nuvem; agendar-integracao.sh no servidor próprio):
--   select public.dfp_srv_erros_cliente_expurgar();
create or replace function public.dfp_srv_erros_cliente_expurgar() returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare n integer;
begin
  delete from public.dfp_erros_cliente e where e.recebido_em < now() - interval '90 days';
  get diagnostics n = row_count;
  return jsonb_build_object('removidos', n);
end $$;

-- ---------------------------------------------------------------------------------------------- 5. Privilégios
do $$
declare f text;
begin
  foreach f in array array['app.servidor_do_meu_municipio(text)', 'app.coordenacao_do_meu_municipio(text)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);   -- dfp_salvar_demanda é security invoker
  end loop;
  foreach f in array array['app.auditoria_encadear_commit()', 'app.auditoria_imutavel()', 'app.referencias_do_municipio()', 'app.erro_cliente_sanear(text, integer)',
                           'app.erro_cliente_ua(text)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
  foreach f in array array['public.dfp_registrar_erro_cliente(jsonb)', 'public.dfp_admin_erros_cliente(integer)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
  execute 'revoke all on function public.dfp_srv_erros_cliente_expurgar() from public, anon, authenticated';
  execute 'grant execute on function public.dfp_srv_erros_cliente_expurgar() to service_role';
end $$;

notify pgrst, 'reload schema';

select app.instalar_trava_sandbox();

-- =====================================================================
-- REVERSÃO (manual, no SQL Editor / psql, papel postgres; faça backup antes). Volta ao comportamento da 2.14.0:
--
--   -- 4. telemetria (apaga os registros de erro — não há outro dado nela)
--   drop function if exists public.dfp_registrar_erro_cliente(jsonb);
--   drop function if exists public.dfp_admin_erros_cliente(integer);
--   drop function if exists public.dfp_srv_erros_cliente_expurgar();
--   drop function if exists app.erro_cliente_sanear(text, integer);
--   drop function if exists app.erro_cliente_ua(text);
--   drop table if exists public.dfp_erros_cliente;
--
--   -- 3. cadeia de auditoria: ANTES de voltar, confirme que não há transação em andamento com eventos pendentes
--   --    (select count(*) from public.dfp_auditoria where seq_cadeia = 0 and hash = '' deve dar 0 numa sessão nova).
--   drop trigger if exists dfp_auditoria_encadear_commit on public.dfp_auditoria;
--   drop function if exists app.auditoria_encadear_commit();
--   drop trigger if exists dfp_auditoria_imutavel on public.dfp_auditoria;
--   create trigger dfp_auditoria_imutavel before update or delete on public.dfp_auditoria
--     for each row execute function app.bloquear_alteracao();
--   drop function if exists app.auditoria_imutavel();
--   create or replace function app.auditoria_encadear() returns trigger
--   language plpgsql security definer set search_path = ''
--   as $f$
--   declare v_prev text;
--   begin
--     perform pg_advisory_xact_lock(hashtext('dfp_auditoria:' || new.tenant_id));
--     select a.hash into v_prev from public.dfp_auditoria a
--      where a.tenant_id = new.tenant_id order by a.seq_cadeia desc limit 1;
--     new.seq_cadeia := nextval('public.dfp_auditoria_cadeia_seq');
--     new.ocorrido_em := clock_timestamp();
--     new.hash_anterior := v_prev;
--     new.hash := app.auditoria_hash(new);
--     return new;
--   end $f$;
--   -- dfp_verificar_cadeia_auditoria da base (dfp_base.sql):
--   create or replace function public.dfp_verificar_cadeia_auditoria(p_limite integer default 20000)
--   returns jsonb language plpgsql stable security definer set search_path = ''
--   as $f$
--   declare v public.dfp_servidores := app.exigir_servidor(); r public.dfp_auditoria; v_prev text; v_n integer := 0;
--   begin
--     if v.role not in ('diretor', 'admin') then raise exception 'DFP: verificação restrita à direção/admin' using errcode = '42501'; end if;
--     for r in select * from public.dfp_auditoria a where a.tenant_id = v.tenant_id order by a.seq_cadeia asc limit greatest(1, least(p_limite, 200000)) loop
--       v_n := v_n + 1;
--       if r.hash_anterior is distinct from v_prev or r.hash <> app.auditoria_hash(r) then
--         return jsonb_build_object('status', 'violada', 'verificados', v_n, 'registro_id', r.id, 'ocorrido_em', r.ocorrido_em);
--       end if;
--       v_prev := r.hash;
--     end loop;
--     return jsonb_build_object('status', 'integra', 'verificados', v_n, 'ultimo_hash', v_prev);
--   end $f$;
--   -- Os eventos gravados com a 2.14.1 continuam válidos na cadeia (mesma fórmula de hash, seq_cadeia crescente).
--
--   -- 2. índice
--   drop index if exists public.dfp_documentos_demanda_idx;
--
--   -- 1. dfp_salvar_demanda da base (dfp_base.sql:683-797) e as funções auxiliares da 2.14.1:
--   create or replace function public.dfp_salvar_demanda(p_demanda jsonb, p_versao_esperada integer default null)
--   returns jsonb language plpgsql security invoker set search_path = ''
--   as $f$
--   declare
--     v_me public.dfp_servidores := app.exigir_servidor();
--     v_id text := nullif(trim(coalesce(p_demanda->>'id', '')), '');
--     v_old public.dfp_demandas;
--     v_row public.dfp_demandas;
--     v_existe boolean := false;
--     v_payload jsonb;
--     v_fiscal text; v_status text; v_valid text; v_ficha text; v_coord text; v_fim integer;
--   begin
--     if v_id is null or length(v_id) > 80 or v_id !~ '^[A-Za-z0-9_.:-]+$' then
--       raise exception 'DFP: identificador de demanda inválido' using errcode = '22023';
--     end if;
--     if pg_column_size(p_demanda) > 600000 then
--       raise exception 'DFP: ficha excede 600 KB — anexos devem ir para o armazenamento' using errcode = '54000';
--     end if;
--     if coalesce(p_demanda->>'isTest', 'false') = 'true' then
--       raise exception 'DFP: registros do Modo Teste não são gravados na nuvem' using errcode = '22023';
--     end if;
--
--     v_payload := p_demanda - '_versao' - '_conflito' - '_pendente';
--     v_payload := v_payload || jsonb_build_object(
--       'fotos', coalesce((select jsonb_agg(f - 'dataUrl') from jsonb_array_elements(
--                           case when jsonb_typeof(v_payload->'fotos') = 'array' then v_payload->'fotos' else '[]'::jsonb end) f), '[]'::jsonb),
--       'docsFiscais', coalesce((select jsonb_agg(f - 'dataUrl') from jsonb_array_elements(
--                           case when jsonb_typeof(v_payload->'docsFiscais') = 'array' then v_payload->'docsFiscais' else '[]'::jsonb end) f), '[]'::jsonb));
--
--     select * into v_old from public.dfp_demandas d where d.id = v_id for update;
--     v_existe := found;
--
--     if v_existe then
--       if p_versao_esperada is not null and v_old.versao <> p_versao_esperada then
--         return jsonb_build_object('status', 'conflito', 'versao_servidor', v_old.versao,
--           'atualizado_por', v_old.atualizado_por, 'updated_at', v_old.updated_at,
--           'servidor', v_old.payload || jsonb_build_object('_versao', v_old.versao));
--       end if;
--       v_fiscal := case when v_me.role = 'fiscal' then v_old.fiscal_id
--                        else coalesce(nullif(v_payload->>'fiscalId', ''), v_old.fiscal_id) end;
--       v_status := coalesce(nullif(v_payload->>'status', ''), v_old.status);
--       if v_me.role = 'fiscal' then
--         v_valid := coalesce(v_old.validacao_status, 'Pendente');
--         if v_valid = 'Não Validada' and v_status = 'Concluída' then v_valid := 'Pendente'; end if;
--         v_payload := v_payload || jsonb_strip_nulls(jsonb_build_object(
--           'validacaoParecer', v_old.payload->'validacaoParecer',
--           'validacaoData', v_old.payload->'validacaoData',
--           'validacaoAutor', v_old.payload->'validacaoAutor'));
--       else
--         v_valid := coalesce(nullif(v_payload->>'validacaoStatus', ''), v_old.validacao_status, 'Pendente');
--       end if;
--       v_ficha := coalesce(nullif(v_old.numero_ficha, ''), nullif(v_payload->>'numeroFicha', ''), '');
--       if v_ficha like 'PROV-%' and coalesce(v_payload->>'numeroFicha', '') not like 'PROV-%' then
--         v_ficha := coalesce(nullif(v_payload->>'numeroFicha', ''), v_ficha);
--       end if;
--     else
--       if v_me.role = 'fiscal' and coalesce(nullif(v_payload->>'fiscalId', ''), v_me.id) <> v_me.id then
--         raise exception 'DFP: o fiscal só pode criar demandas próprias (ofício)' using errcode = '42501';
--       end if;
--       v_fiscal := case when v_me.role = 'fiscal' then v_me.id else nullif(v_payload->>'fiscalId', '') end;
--       v_status := coalesce(nullif(v_payload->>'status', ''), 'Cadastrada');
--       v_valid := case when v_me.role = 'fiscal' then 'Pendente' else coalesce(nullif(v_payload->>'validacaoStatus', ''), 'Pendente') end;
--       v_ficha := coalesce(v_payload->>'numeroFicha', '');
--     end if;
--
--     if v_status not in ('Cadastrada', 'Em atendimento', 'Concluída') then raise exception 'DFP: status inválido: %', v_status; end if;
--     if v_valid not in ('Pendente', 'Validada', 'Não Validada') then v_valid := 'Pendente'; end if;
--
--     -- Número definitivo da ficha, se concluída sem número (ou com número provisório offline)
--     if v_status = 'Concluída' and v_fiscal is not null and (v_ficha = '' or v_ficha like 'PROV-%') then
--       select a.fim into v_fim from app.alocar_numeros(v_me.tenant_id, 'FICHA:' || v_fiscal, 0, 1) a;
--       v_ficha := app.formatar_numero(v_me.tenant_id, 'FICHA:' || v_fiscal, 0, v_fim);
--     end if;
--
--     -- Autoria da validação é definida pelo servidor, não pelo aparelho
--     if v_me.role <> 'fiscal' and v_valid is distinct from coalesce(v_old.validacao_status, 'Pendente') then
--       v_payload := v_payload || jsonb_build_object('validacaoAutor', v_me.nome,
--         'validacaoData', to_char(now() at time zone app.fuso(v_me.tenant_id), 'DD/MM/YYYY HH24:MI'));
--     end if;
--
--     select s.coord into v_coord from public.dfp_servidores s where s.id = v_fiscal;
--     v_coord := coalesce(nullif(v_payload->>'coord', ''), v_coord, v_old.coordenacao, '');
--     v_payload := v_payload || jsonb_build_object('numeroFicha', v_ficha, 'fiscalId', v_fiscal, 'status', v_status,
--                                                  'validacaoStatus', v_valid, 'coord', v_coord);
--
--     if v_existe then
--       update public.dfp_demandas d set
--         numero_ficha = v_ficha, status = v_status, fiscal_id = v_fiscal,
--         fiscal_email = coalesce((select s.email from public.dfp_servidores s where s.id = v_fiscal), ''),
--         coordenacao = v_coord,
--         referencia_sei = left(coalesce(v_payload->>'referencia', ''), 120),
--         razao_social = left(coalesce(v_payload->>'razaoSocial', ''), 250),
--         bairro = left(coalesce(v_payload->>'bairro', ''), 80),
--         cnpj = upper(regexp_replace(coalesce(v_payload->>'cnpj', ''), '[^0-9A-Za-z]', '', 'g')),
--         prazo_limite = app.data_valida(v_payload->>'prazoLimite'),
--         validacao_status = v_valid,
--         pdf_path = coalesce(nullif(v_payload->>'pdfPath', ''), d.pdf_path),
--         payload = v_payload
--       where d.id = v_id
--       returning * into v_row;
--     else
--       insert into public.dfp_demandas (id, tenant_id, numero_ficha, status, fiscal_id, fiscal_email, coordenacao,
--         referencia_sei, razao_social, bairro, cnpj, prazo_limite, validacao_status, pdf_path, payload)
--       values (v_id, v_me.tenant_id, v_ficha, v_status, v_fiscal,
--         coalesce((select s.email from public.dfp_servidores s where s.id = v_fiscal), ''), v_coord,
--         left(coalesce(v_payload->>'referencia', ''), 120), left(coalesce(v_payload->>'razaoSocial', ''), 250),
--         left(coalesce(v_payload->>'bairro', ''), 80),
--         upper(regexp_replace(coalesce(v_payload->>'cnpj', ''), '[^0-9A-Za-z]', '', 'g')),
--         app.data_valida(v_payload->>'prazoLimite'), v_valid, nullif(v_payload->>'pdfPath', ''), v_payload)
--       returning * into v_row;
--     end if;
--
--     return jsonb_build_object('status', 'ok', 'versao', v_row.versao, 'numero_ficha', v_row.numero_ficha,
--       'validacao_status', v_row.validacao_status, 'demanda', v_row.payload || jsonb_build_object('_versao', v_row.versao));
--   end $f$;
--   drop trigger if exists dfp_apreensoes_municipio_ref on public.dfp_apreensoes;
--   drop trigger if exists dfp_lacres_municipio_ref on public.dfp_lacres;
--   drop function if exists app.referencias_do_municipio();
--   drop function if exists app.servidor_do_meu_municipio(text);
--   drop function if exists app.coordenacao_do_meu_municipio(text);
--
--   notify pgrst, 'reload schema';
-- =====================================================================
