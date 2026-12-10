-- =====================================================================
-- Catálogo do banco do DFP Campo em Markdown, lido do catálogo do PostgreSQL.
-- Chamado por scripts/diagnostico/catalogo-banco.sh (que monta o banco do zero e escreve o cabeçalho).
-- SÓ LEITURA: cria apenas funções temporárias (pg_temp), que somem ao fim da sessão.
-- Variáveis (psql -v): rpcs_app = RPCs chamadas pelo app (lista separada por vírgula);
--                      rpcs_srv = funções citadas pelas Edge Functions e pelo agente.
-- NUNCA rode contra o projeto Supabase real (não altera nada, mas o roteiro proíbe scripts de teste lá).
-- =====================================================================
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
\pset footer off
\pset pager off
set client_min_messages = warning;

-- ------------------------------------------------------------------ utilitários
create function pg_temp.md(t text) returns text language sql immutable as $$
  select replace(regexp_replace(coalesce(t, ''), '\s+', ' ', 'g'), '|', '\|') $$;

create function pg_temp.area(t text) returns text language sql immutable as $$
  select case
    when t in ('tenants', 'dfp_tenants', 'tenant_users', 'tenant_feature_overrides', 'tenant_fiscalizacoes', 'plans', 'plan_features',
               'features', 'feature_audit_log', 'platform_admins', 'fiscalizacao_tipos') then '01 Plataforma e multi-município'
    when t in ('tenant_leis', 'tenant_lei_dispositivos', 'dfp_legislacao', 'dfp_leis_monitoradas', 'dfp_tabela_valores') then '02 Base jurídica'
    when t in ('dfp_servidores', 'dfp_coordenacoes', 'dfp_disponibilidade', 'dfp_disponibilidade_dias', 'dfp_atividades_externas')
         or t like 'dfp\_ferias%' or t like 'dfp\_escala%' then '03 Equipe, férias e escalas'
    when t in ('dfp_demandas', 'dfp_alvos', 'dfp_campanhas', 'dfp_revistorias') then '04 Campo: demandas, alvos e campanhas'
    when t in ('dfp_documentos', 'dfp_numeracao', 'dfp_numeracao_reservas', 'dfp_validacao_tentativas', 'dfp_verificacoes_assinatura')
         then '05 Documentos fiscais, numeração e validação'
    when t like 'dfp\_ciencia%' or t like 'dfp\_comunicacoes%' or t in ('dfp_entregas', 'dfp_entrega_pii', 'dfp_recebedor_provas', 'dfp_qsa_demo')
         then '06 Entrega e ciência'
    when t like 'dfp\_auto\_%' or t = 'dfp_contencioso' then '07 Auto: valor, sujeito, constituição, cobrança e contencioso'
    when t like 'dfp\_conectores%' or t like 'dfp\_eventos\_%' or t like 'dfp\_integracao\_%' or t like 'dfp\_ecidade\_%' or t like 'dfp\_sei\_%'
         then '08 Integrações (e-Cidade, SEI, webhooks)'
    when t like 'dfp\_prod\_%' then '09 Produtividade (2.15; banco sem telas)'
    when t in ('dfp_apreensoes', 'dfp_apreensao_itens', 'dfp_lacres', 'dfp_custodia_eventos') then '10 Apreensão, lacres e custódia'
    when t like 'dfp\_portal\_%' then '11 Portal de autorregularização (público)'
    when t in ('dfp_auditoria', 'dfp_ancoras', 'dfp_ia_uso', 'dfp_notificacoes') then '12 Auditoria, âncora diária, uso de IA e notificações'
    else '99 Outras' end $$;

create function pg_temp.area_funcao(f text) returns text language sql immutable as $$
  select case
    when f like 'dfp\_srv\_%' then 'serviço (Edge Functions / agendador)'
    when f like 'dfp\_admin\_%' or f like 'plataforma\_%' then 'administração'
    when f like 'dfp\_prod\_%' then 'produtividade (2.15)'
    when f like 'dfp\_escala%' then 'escalas (2.15)'
    when f like 'dfp\_sei\_%' then 'SEI'
    when f like 'dfp\_ecidade%' or f like 'dfp\_integracao%' or f like 'dfp\_conector%' or f like 'dfp\_fila%' then 'integrações'
    when f like 'dfp\_auto\_%' or f like 'dfp\_contencioso%' or f like 'dfp\_cobranca%' then 'auto e cobrança'
    when f like 'dfp\_ciencia%' or f like 'dfp\_entrega%' or f like 'dfp\_comunica%' then 'entrega e ciência'
    when f like 'dfp\_portal%' then 'portal público'
    when f like 'dfp\_ferias%' then 'férias'
    when f like 'dfp\_%' then 'núcleo do app'
    else 'apoio às políticas / comercial' end $$;

-- privilégios de tabela de um papel: maiúscula = tabela inteira; minúscula = só algumas colunas; — = nenhum
create function pg_temp.privs(r text, o oid) returns text language sql stable as $$
  select coalesce(nullif(concat(
    case when has_table_privilege(r, o, 'SELECT') then 'S' when has_any_column_privilege(r, o, 'SELECT') then 's' end,
    case when has_table_privilege(r, o, 'INSERT') then 'I' when has_any_column_privilege(r, o, 'INSERT') then 'i' end,
    case when has_table_privilege(r, o, 'UPDATE') then 'U' when has_any_column_privilege(r, o, 'UPDATE') then 'u' end,
    case when has_table_privilege(r, o, 'DELETE') then 'D' end,
    case when has_table_privilege(r, o, 'TRUNCATE') then 'T' end), ''), '—') $$;

create function pg_temp.sim(b boolean) returns text language sql immutable as $$ select case when b then 'sim' else 'não' end $$;

create temp table rpc_app as select distinct trim(x) nome from unnest(string_to_array(:'rpcs_app', ',')) x where trim(x) <> '';
create temp table rpc_srv as select distinct trim(x) nome from unnest(string_to_array(:'rpcs_srv', ',')) x where trim(x) <> '';

create temp table tab as
select c.oid, n.nspname esquema, c.relname nome,
       case when n.nspname = 'public' then pg_temp.area(c.relname) else '00 Esquema ' || n.nspname end area,
       c.relrowsecurity rls, c.relforcerowsecurity force_rls,
       (select format_type(a.atttypid, a.atttypmod) from pg_attribute a where a.attrelid = c.oid and a.attname = 'tenant_id' and not a.attisdropped) tenant_tipo,
       exists (select 1 from pg_trigger t where t.tgrelid = c.oid and t.tgname = 'zz_trava_sandbox') trava,
       (select count(*) from pg_policy p where p.polrelid = c.oid and p.polpermissive) pol_perm,
       (select count(*) from pg_policy p where p.polrelid = c.oid and not p.polpermissive) pol_rest,
       pg_temp.privs('anon', c.oid) anon, pg_temp.privs('authenticated', c.oid) authd,
       (select count(*) from pg_trigger t where t.tgrelid = c.oid and not t.tgisinternal) gatilhos
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where c.relkind in ('r', 'p') and n.nspname in ('public', 'app', 'storage', 'auth');

create temp table fun as
select p.oid, n.nspname esquema, p.proname nome, pg_get_function_identity_arguments(p.oid) args, p.prosecdef sd,
       case p.provolatile when 'i' then 'imutável' when 's' then 'estável' else 'volátil' end volat,
       l.lanname ling, coalesce(array_to_string(p.proconfig, ' '), '') cfg,
       has_function_privilege('anon', p.oid, 'EXECUTE') x_anon,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') x_auth,
       has_function_privilege('service_role', p.oid, 'EXECUTE') x_srv,
       p.prorettype = 'trigger'::regtype gatilho,
       exists (select 1 from rpc_app r where r.nome = p.proname) no_app,
       exists (select 1 from rpc_srv r where r.nome = p.proname) no_srv
from pg_proc p join pg_namespace n on n.oid = p.pronamespace join pg_language l on l.oid = p.prolang
where n.nspname in ('public', 'app') and p.prokind = 'f';

-- ------------------------------------------------------------------ 1. resumo
select '## 1. Resumo';
select '';
select '| Item | Quantidade |';
select '|---|---|';
select format('| Tabelas no esquema `%s` | %s (RLS ligada em %s; FORCE RLS em %s; com a trava do sandbox em %s) |',
              esquema, count(*), count(*) filter (where rls), count(*) filter (where force_rls), count(*) filter (where trava))
  from tab group by esquema order by esquema;
select format('| Tabelas de `public` com `tenant_id` | %s (texto: %s, apontando `dfp_tenants.id`; uuid: %s, apontando `tenants.id`); sem `tenant_id`: %s |',
              count(*) filter (where tenant_tipo is not null), count(*) filter (where tenant_tipo = 'text'),
              count(*) filter (where tenant_tipo = 'uuid'), count(*) filter (where tenant_tipo is null))
  from tab where esquema = 'public';
select format('| Tabelas de `public` com algum privilégio para `anon` | %s |', count(*) filter (where anon <> '—')) from tab where esquema = 'public';
select format('| Tabelas de `public` com escrita direta (I/U/D) para `authenticated` | %s (sempre sob RLS) |',
              count(*) filter (where authd ~ '[IUDiu]')) from tab where esquema = 'public';
select format('| Políticas RLS (`%s`) | %s (permissivas %s; restritivas %s) |', schemaname, count(*),
              count(*) filter (where permissive = 'PERMISSIVE'), count(*) filter (where permissive = 'RESTRICTIVE'))
  from pg_policies group by schemaname order by schemaname;
select format('| Funções no esquema `%s` | %s (SECURITY DEFINER: %s; de gatilho: %s) |', esquema, count(*), count(*) filter (where sd), count(*) filter (where gatilho))
  from fun group by esquema order by esquema;
select format('| Funções SECURITY DEFINER sem `search_path` fixo | %s |', count(*)) from fun where sd and cfg not like '%search_path%';
select format('| Funções de `public` executáveis por `anon` | %s (%s) |', count(*), coalesce(string_agg(nome, ', ' order by nome), '—')) from fun where esquema = 'public' and x_anon;
select format('| Funções de `public` executáveis por `authenticated` | %s (das quais SECURITY DEFINER: %s) |', count(*), count(*) filter (where sd))
  from fun where esquema = 'public' and x_auth and not gatilho;
select format('| Funções de `public` só do `service_role` | %s (`dfp_srv_*` e legadas) |', count(*)) from fun where esquema = 'public' and x_srv and not x_auth and not gatilho;
select format('| Funções de `app` executáveis por `authenticated` | %s (usadas dentro das políticas e das RPCs; o esquema `app` não é exposto pela API) |', count(*))
  from fun where esquema = 'app' and x_auth;
select format('| RPCs de `public` chamadas pelo app (`index.html` + `integracoes.js`) | %s de %s nomes distintos citados |',
              (select count(distinct nome) from fun where no_app), (select count(*) from rpc_app));
select format('| RPCs de `public` para `authenticated` que o app não chama | %s (inclui as da 2.15 ainda sem telas; ver seção 5) |', count(distinct nome))
  from fun where esquema = 'public' and x_auth and not gatilho and not no_app and not no_srv;
select format('| Gatilhos (não internos) | %s (`zz_trava_sandbox`: %s) |', count(*), count(*) filter (where tgname = 'zz_trava_sandbox'))
  from pg_trigger where not tgisinternal;
select format('| Sequências de `public` com privilégio para `anon` | %s de %s (privilégio padrão do Supabase; não há caminho pela API) |',
              count(*) filter (where has_sequence_privilege('anon', c.oid, 'USAGE')), count(*))
  from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and c.relkind = 'S';
select format('| Buckets de armazenamento | %s (públicos: %s) |', count(*), count(*) filter (where public)) from storage.buckets;
select format('| Extensões | %s |', string_agg(extname || ' ' || extversion, ', ' order by extname)) from pg_extension;
select format('| Tabelas e funções com `COMMENT ON` | %s tabelas; %s funções |',
              (select count(*) from tab where obj_description(oid, 'pg_class') is not null),
              (select count(*) from fun where obj_description(oid, 'pg_proc') is not null));

-- ------------------------------------------------------------------ 2. esquemas
select '';
select '## 2. Esquemas e privilégios de uso';
select '';
select '| Esquema | ACL (`papel=privilégios`) | Exposto pela API (PostgREST)? |';
select '|---|---|---|';
select format('| `%s` | `%s` | %s |', nspname, pg_temp.md(array_to_string(nspacl, ' ')),
              case when nspname = 'public' then 'sim (`supabase/config.toml`: `schemas = ["public", "graphql_public"]`)' else 'não' end)
  from pg_namespace where nspname in ('public', 'app', 'auth', 'storage', 'extensions') order by nspname;

-- ------------------------------------------------------------------ 3. tabelas
select '';
select '## 3. Tabelas por área';
select '';
select 'Legenda: **Perm/Restr** = políticas permissivas / restritivas. **anon / authenticated** = privilégios de tabela: S select, I insert, U update, D delete, T truncate (minúscula = só algumas colunas; — = nenhum). **Trava** = gatilho `zz_trava_sandbox` (o usuário de testes não grava nada). **tenant_id** = tipo da coluna do município (vazio = tabela sem município: catálogo ou só do servidor).';
select '';
select '| Área | Tabela | RLS | FORCE | Perm | Restr | anon | authenticated | Trava | tenant_id | Gatilhos |';
select '|---|---|---|---|---|---|---|---|---|---|---|';
select format('| %s | `%s.%s` | %s | %s | %s | %s | %s | %s | %s | %s | %s |', substr(area, 4), esquema, nome, pg_temp.sim(rls), pg_temp.sim(force_rls),
              pol_perm, pol_rest, anon, authd, pg_temp.sim(trava), coalesce(tenant_tipo, ''), gatilhos)
  from tab order by area, esquema, nome;

-- ------------------------------------------------------------------ 4. políticas
select '';
select '## 4. Políticas RLS (completas)';
select '';
select 'Expressões como o PostgreSQL as guarda (espaços compactados). `PERMISSIVE` = basta uma; `RESTRICTIVE` = todas precisam valer (módulo contratado, sandbox).';
select '';
select '| Tabela | Política | Tipo | Comando | Papéis | USING | WITH CHECK |';
select '|---|---|---|---|---|---|---|';
select format('| `%s.%s` | `%s` | %s | %s | %s | %s | %s |', p.schemaname, p.tablename, p.policyname, lower(p.permissive), p.cmd,
              array_to_string(p.roles, ', '),
              case when p.qual is null then '' else '`' || pg_temp.md(p.qual) || '`' end,
              case when p.with_check is null then '' else '`' || pg_temp.md(p.with_check) || '`' end)
  from pg_policies p
  left join tab t on t.esquema = p.schemaname and t.nome = p.tablename
  order by coalesce(t.area, '99'), p.schemaname, p.tablename, p.permissive, p.policyname;

-- ------------------------------------------------------------------ 5. funções de public
select '';
select '## 5. Funções do esquema `public` (RPCs expostas pela API)';
select '';
select 'Colunas: **SD** = SECURITY DEFINER; **search_path** = configuração fixa da função; **anon / auth / srv** = quem pode executar (`anon`, `authenticated`, `service_role`); **app** = chamada por `app/index.html` ou `app/integracoes.js`; **servidor** = citada pelas Edge Functions ou pelo agente.';
select '';
select '| Área | Função (argumentos) | SD | Volatilidade | search_path | anon | auth | srv | app | servidor |';
select '|---|---|---|---|---|---|---|---|---|---|';
select format('| %s | `%s(%s)` | %s | %s | `%s` | %s | %s | %s | %s | %s |', pg_temp.area_funcao(nome), nome, pg_temp.md(args), pg_temp.sim(sd), volat,
              pg_temp.md(cfg), pg_temp.sim(x_anon), pg_temp.sim(x_auth), pg_temp.sim(x_srv), case when no_app then 'sim' else '' end,
              case when no_srv then 'sim' else '' end)
  from fun where esquema = 'public' order by pg_temp.area_funcao(nome), nome, args;

-- ------------------------------------------------------------------ 6. funções de app
select '';
select '## 6. Funções do esquema `app` (internas: não expostas pela API)';
select '';
select 'O esquema `app` guarda as regras chamadas pelas RPCs e pelas políticas (`app.tenant_atual()`, `app.exigir_servidor()`, `app.tem_modulo()`…). `authenticated` só tem `USAGE` no esquema e `EXECUTE` nas funções que as políticas precisam.';
select '';
select '| Função (argumentos) | SD | Volatilidade | De gatilho | auth executa |';
select '|---|---|---|---|---|';
select format('| `app.%s(%s)` | %s | %s | %s | %s |', nome, pg_temp.md(args), pg_temp.sim(sd), volat, pg_temp.sim(gatilho), pg_temp.sim(x_auth))
  from fun where esquema = 'app' order by nome, args;

-- ------------------------------------------------------------------ 7. gatilhos
select '';
select '## 7. Gatilhos';
select '';
select format('`zz_trava_sandbox` (BEFORE INSERT/UPDATE/DELETE, por comando → `app.bloquear_sandbox()`) está em %s tabelas. Tabelas de `public` **sem** a trava: %s.',
              (select count(*) from tab where trava),
              coalesce((select string_agg('`' || nome || '`', ', ' order by nome) from tab where esquema = 'public' and not trava), 'nenhuma'));
select '';
select 'Demais gatilhos:';
select '';
select '| Tabela | Gatilho | Quando | Eventos | Nível | Função |';
select '|---|---|---|---|---|---|';
select format('| `%s.%s` | `%s` | %s | %s | %s | `%s` |', n.nspname, c.relname, t.tgname,
              case when t.tgtype & 2 = 2 then 'BEFORE' when t.tgtype & 64 = 64 then 'INSTEAD OF' else 'AFTER' end,
              concat_ws(' ', case when t.tgtype & 4 = 4 then 'INSERT' end, case when t.tgtype & 16 = 16 then 'UPDATE' end,
                        case when t.tgtype & 8 = 8 then 'DELETE' end, case when t.tgtype & 32 = 32 then 'TRUNCATE' end),
              case when t.tgtype & 1 = 1 then 'linha' else 'comando' end, t.tgfoid::regproc)
  from pg_trigger t join pg_class c on c.oid = t.tgrelid join pg_namespace n on n.oid = c.relnamespace
  where not t.tgisinternal and t.tgname <> 'zz_trava_sandbox'
  order by n.nspname, c.relname, t.tgname;

-- ------------------------------------------------------------------ 8. armazenamento
select '';
select '## 8. Armazenamento (buckets e políticas de `storage.objects`)';
select '';
select '| Bucket | Público | Tamanho máximo | Tipos aceitos |';
select '|---|---|---|---|';
select format('| `%s` | %s | %s | %s |', id, pg_temp.sim(public), coalesce(pg_size_pretty(file_size_limit), '—'),
              coalesce(array_to_string(allowed_mime_types, ', '), '—'))
  from storage.buckets order by id;
select '';
select 'As políticas de `storage.objects` estão na seção 4 (a 1ª pasta do caminho é o município: `(storage.foldername(name))[1] = app.tenant_atual()`).';

-- ------------------------------------------------------------------ 9. planos e módulos
select '';
select '## 9. Catálogo comercial (planos e módulos)';
select '';
select '| Módulo (`features.key`) | Nome | Categoria | Add-on | Planos que incluem |';
select '|---|---|---|---|---|';
select format('| `%s` | %s | %s | %s | %s |', f.key, pg_temp.md(f.name), f.category, pg_temp.sim(f.is_addon_eligible),
              coalesce((select string_agg(pf.plan_id, ', ' order by pf.plan_id) from plan_features pf where pf.feature_key = f.key and pf.enabled), '—'))
  from features f order by f.category, f.key;
select '';
select '| Plano | Nome | Ativo | Máx. usuários ativos | Módulos |';
select '|---|---|---|---|---|';
select format('| `%s` | %s | %s | %s | %s |', p.id, pg_temp.md(p.name), pg_temp.sim(p.is_active), coalesce(p.max_active_users::text, 'sem limite'),
              (select count(*) from plan_features pf where pf.plan_id = p.id and pf.enabled))
  from plans p order by p.id;

-- ------------------------------------------------------------------ 10. sequências
select '';
select '## 10. Sequências com privilégio para `anon` ou `authenticated`';
select '';
select 'Herdado do privilégio padrão do Supabase (`alter default privileges … grant all on sequences`, reproduzido em `supabase/tests/00_stub_supabase.sql`). A API (PostgREST) não expõe sequências; fica como item de higiene.';
select '';
select '| Sequência | anon | authenticated |';
select '|---|---|---|';
select format('| `%s` | %s | %s |', c.relname,
              concat(case when has_sequence_privilege('anon', c.oid, 'USAGE') then 'U' end, case when has_sequence_privilege('anon', c.oid, 'SELECT') then 'S' end,
                     case when has_sequence_privilege('anon', c.oid, 'UPDATE') then 'W' end),
              concat(case when has_sequence_privilege('authenticated', c.oid, 'USAGE') then 'U' end, case when has_sequence_privilege('authenticated', c.oid, 'SELECT') then 'S' end,
                     case when has_sequence_privilege('authenticated', c.oid, 'UPDATE') then 'W' end))
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relkind = 'S'
    and (has_sequence_privilege('anon', c.oid, 'USAGE') or has_sequence_privilege('authenticated', c.oid, 'USAGE'))
  order by c.relname;
