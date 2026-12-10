-- =====================================================================
-- DFP Campo 2.14.2 — ASSINATURA ELETRÔNICA INTERNA DO RELATÓRIO DA FICHA + TRAVA DA FICHA ASSINADA (Fase 0.6, parte de banco).
-- Plano aprovado pelo cliente em 03/12/2026: docs/fases/FASE_0_6.md. Contrato para o app: docs/fases/FASE_0_6_CONTRATO.md.
-- Idempotente (aplicar 2x seguidas não muda nada); sem begin/commit (pode ser reaplicada dentro de uma transação de teste);
-- termina com app.instalar_trava_sandbox(). Depende só do esquema-base, SaaS Fase 1, sandbox (Fase 2), painel (Fase 4: colunas
-- de dfp_demandas e dfp_disponibilidade), férias (Fase 6: dfp_ferias), segredos (2.11: app.segredo) e da 2.14.1. Funciona COM e
-- SEM a 2.15 (20261214000100_produtividade_escalas.sql): não usa nada dela. A REVERSÃO está comentada no fim do arquivo.
-- NÃO é assinatura ICP-Brasil nem gov.br e NÃO tem validade pública: prova, DENTRO do DFP, quem assinou, quando e que o conteúdo
-- não mudou depois. A assinatura oficial do relatório é a do SEI.
--
-- DECISÕES DE DESENHO (as "Decisões" do plano são do cliente e foram seguidas; o resto foi decidido aqui):
--  1. SENHA DE ASSINATURA (6 dígitos, separada da senha de login) — tabela app.assinatura_senhas (esquema app: fora da API REST;
--     RLS ligada, sem política e sem privilégio para NINGUÉM além do dono — nem o próprio servidor, nem o administrador, nem o papel
--     de serviço). Guarda só  bcrypt(HMAC-SHA256(pimenta, "dfp-assinatura:<servidor>:<senha>"), custo 12)  — a pimenta fica em
--     app.segredos (fora da tabela da senha; um vazamento só da tabela não permite testar as 10^6 senhas) e o id do servidor entra
--     no HMAC (o resumo de um servidor não vale para outro: intransferível). Senhas triviais recusadas (repetições, sequências,
--     padrões, palíndromos, a própria matrícula — app.assinatura_pin_trivial).
--     CRIAR (primeira vez, ou depois de zerada) exige estar logado E confirmar a SENHA DE LOGIN: conferida no servidor com
--     crypt() contra auth.users.encrypted_password (o resumo bcrypt que o GoTrue grava — igual no Supabase hospedado e no kit do
--     servidor próprio). A senha de login NÃO basta sozinha (revisão de segurança 1, A1): quem tem a sessão (XSS, aparelho
--     destravado, token copiado) troca a senha de login no Auth sem saber a atual — com a reautenticação do GoTrue desligada,
--     ou pelo código enviado ao e-mail que costuma estar aberto no mesmo aparelho — e então saberia a "senha de login". Por isso:
--     (a) a senha CRIADA nasce AGUARDANDO LIBERAÇÃO e só assina depois que alguém que pode desbloqueá-la
--     (app.assinatura_pode_gerir: chefia imediata, direção ou administração; nunca o próprio servidor) a libera, com motivo e
--     registro — a chefia confirma, pessoalmente ou por telefone, que foi o servidor quem a criou; a criação avisa na caixa de
--     notificações (dfp_notificacoes) o próprio servidor e quem pode liberar; assinar com senha não liberada é recusado ANTES
--     do bcrypt e sem contar erro (SENHA_AGUARDANDO_LIBERACAO); zerar também zera a liberação;
--     (b) TROCAR exige a senha de assinatura ATUAL (não a de login), conferida com os MESMOS limites da assinatura (erros
--     seguidos, por minuto e em 24 h; pode bloquear); a troca mantém a liberação. Quem esqueceu pede o zeramento à
--     administração e cria outra (que volta a aguardar liberação).
--     Recomendado também (docs/IMPLANTACAO.md, v2.14.2): ligar a reautenticação para troca de senha no Auth.
--     Riscos (no contrato): a senha de login trafega até o banco dentro da chamada (TLS) — não ligue log_statement=all/registro
--     de parâmetros; se o GoTrue um dia gravar outro algoritmo (argon2, contas importadas), a conferência falha FECHADA
--     (SENHA_LOGIN_INDISPONIVEL) e é preciso redefinir a senha de login; conta só com código por e-mail (sem senha) precisa
--     definir a senha de login antes. Erros da senha de login têm limite próprio (5 em 15 min).
--     5 erros SEGUIDOS de senha de assinatura (ao assinar ou na senha atual ao trocar) → assinatura bloqueada; desbloqueio pela
--     chefia imediata (coordenador da coordenação do fiscal), pela direção ou pela administração, com motivo e registro; ninguém
--     desbloqueia a própria. Bloqueada, a senha não é trocada (a troca confere a atual). O administrador só ZERA a senha de outro
--     (nunca vê nem define); o próprio servidor cria outra. Força bruta também por tempo: no máximo 5 tentativas por minuto e
--     15 erros em 24 h (mesmo com desbloqueios no meio) — acima disso "aguarde". A senha errada NÃO levanta exceção (a contagem
--     precisa ser gravada): a RPC devolve {status:'recusado', codigo:...}. As tentativas (app.assinatura_tentativas) são
--     apagadas depois de 90 dias (job dfp-assinatura-tentativas-expurgo no pg_cron e, a cada conferência, as do próprio servidor).
--  2. ASSINATURA (dfp_relatorio_assinar): só ONLINE (no servidor), só pelo FISCAL RESPONSÁVEL (dfp_demandas.fiscal_id = quem
--     chama, qualquer papel — a ficha da chefia designada a ela mesma é assinada por ela). Ficha SEM fiscal designado (fila
--     geral) não é assinada: a chefia designa antes. Ficha criada pela chefia e designada a um fiscal: assina o fiscal designado.
--     Exige: ficha concluída, com número definitivo (não PROV-/TESTE-), não devolvida, todas as fotos/documentos com resumo
--     SHA-256 (enviados), matrícula cadastrada, a marca de confirmação com o texto EXATO devolvido pelo servidor ("Confirmo que
--     sou <nome>, matrícula <matrícula>, e assino este relatório.") e a conferência do que o fiscal viu (resumo do conteúdo
--     e/ou versão da ficha — o servidor recusa se a ficha gravada estiver diferente). Registra: servidor (id, nome e matrícula
--     do momento), data/hora do servidor, versão (1, 2, 3...), o conteúdo canônico e o seu SHA-256, código verificador
--     (12 caracteres de um alfabeto sem 0/O/1/I, 60 bits aleatórios: XXXX-XXXX-XXXX, único), situação (valida/substituida) e o
--     resumo do próprio registro. Idempotente: a mesma chave de idempotência, ou nova chamada do mesmo fiscal com a ficha igual
--     à assinada, devolve a assinatura existente (toque duplo não gera duas); se a assinatura daquela chave já foi substituída
--     (devolução ou alteração autorizada no meio), a repetição é RECUSADA (DFP_ASSINATURA_SUBSTITUIDA), nunca "ok". O SHA-256
--     do PDF é registrado depois (dfp_relatorio_registrar_pdf: uma vez, só pelo signatário, só com a assinatura VÁLIDA e com o
--     arquivo já enviado — o objeto existe em storage.objects, balde dfp-documentos, e o dono é o usuário da sessão).
--  3. CONTEÚDO DA FICHA (o que a assinatura cobre e a trava protege) = forma canônica app.relatorio_conteudo(ficha):
--     {"formato":"dfp-relatorio-1","ficha_id":..,"municipio":..,"conteudo":{...}} onde "conteudo" é o payload da ficha
--     MENOS as chaves livres (abaixo), MENOS chaves iniciadas por "_" (marcas do aparelho), MENOS valores null e "" ; fotos e
--     docsFiscais sempre listas, cada item reduzido a {sha256, caption, name, type}; numeroFicha, status e fiscalId vindos das
--     colunas. Serialização: JSON canônico (chaves em ordem de código, sem espaços, texto escapado como JSON.stringify,
--     números sem zeros à direita) — app.json_canonico; resumo = SHA-256 hex do texto UTF-8.
--     A trava compara o conteúdo canônico E as colunas razao_social, bairro, cnpj, referencia_sei, prazo_limite, numero_ficha,
--     status, fiscal_id, tenant_id e id (colunas de busca e de responsabilidade).
--     LIVRES depois da assinatura (não são o relatório do fiscal): validação da chefia (validacao_status/autor/em e as chaves
--     validacaoStatus, validacaoParecer, validacaoData, validacaoAutor); PDF guardado (pdf_path/pdf_url, chave pdfPath);
--     coordenação (coluna e chave coord — administrativa: renomear coordenação não pode esbarrar em ficha assinada); departamento
--     (fiscalizacao_tipo_key e chave fiscalizacao — ajuste do sistema); rebalanceamento; e as colunas de sistema/sincronização
--     (versao, updated_at, atualizado_por, fiscal_email, alvo_id, campanha_id, marcos da Fase 4 — distribuida_em, campo_inicio_em,
--     concluida_em, devolucoes —, complexidade, origem_critica, tipo_vistoria e colunas geradas). Vínculos de documentos e da
--     integração ficam em outras tabelas (não mexem na ficha). TODO o resto do payload é conteúdo (negação por padrão: campo
--     novo do app nasce travado). Distribuição (fiscal_id) fica TRAVADA: quem assinou é o responsável.
--     Revisão de segurança 1: na ficha assinada também ficam travados (a) o que o app usa para MOSTRAR e BAIXAR cada foto e
--     documento — dataUrl (só pode sair: dfp_salvar_demanda o tira) e path (só de vazio para o caminho que o app grava,
--     <município>/<ficha>/<sha256>.<jpg|png|webp|pdf>; assinar não exige o path, só o sha256) — (M1) e (b) as cópias
--     payload.status/fiscalId/numeroFicha (mudar só para o valor da coluna) (M2). Chaves do payload iniciadas por "_" (marcas do
--     aparelho, como _relatorio) são TIRADAS em toda gravação (gatilho dfp_demandas_zz_assinatura_ajustes; o servidor não
--     guarda nenhuma) (B4).
--  4. TRAVA NO SERVIDOR (gatilho dfp_demandas_zz_trava_assinatura, BEFORE UPDATE OR DELETE, o último dos BEFORE): ficha com
--     assinatura VÁLIDA recusa qualquer mudança do conteúdo por qualquer caminho — dfp_salvar_demanda, REST direto (fiscal ou
--     chefia), RPCs que mexem em demandas, papel de serviço e rotina sem sessão (42501, dica DFP_FICHA_ASSINADA). Regravar a
--     MESMA ficha (sincronização do app) e mexer só nas partes livres continua permitido. Ficha com qualquer assinatura (mesmo
--     substituída) não é excluída. Fichas antigas, nunca assinadas, continuam como estão (editáveis).
--  5. PEDIDO PARA ALTERAR: o fiscal responsável pede com justificativa (15 a 1000 caracteres); um pedido pendente por ficha.
--     Decide a CHEFIA IMEDIATA do solicitante: fiscal → coordenador(es) da coordenação dele; se nenhum estiver presente (sem
--     coordenador, todos em férias aprovadas ou indisponíveis), a direção; sem direção presente, a administração. Coordenador
--     (ficha dele) → direção → administração; diretor → administração; admin → direção → outro admin. Mesma cadeia das férias
--     (v2.9) com a ausência da 2.15, sem depender dela. Ninguém decide o próprio pedido. Autorizar/recusar exige motivo
--     (10+ caracteres). Autorizado: a assinatura vira "substituida" (com o PDF antigo no histórico), a ficha destrava até a
--     próxima assinatura (versão 2, 3...) e, se estava "Validada", volta a "Pendente" (a autorização é a reabertura). O fiscal
--     pode cancelar o próprio pedido pendente.
--  6. DEVOLUÇÃO DA CHEFIA ("Não Validada") de ficha assinada destrava sem pedido (gatilho depois da gravação): a assinatura vira
--     "substituida" (motivo devolução) e o pedido pendente é encerrado; exige nova assinatura. Exige parecer (validacaoParecer)
--     de 15+ caracteres (DFP_PARECER_DEVOLUCAO). A autoria é a do servidor da SESSÃO (app.servidor_id_atual()); sem sessão
--     (rotina, dono do banco) fica nula e a trilha diz "sistema"; a trilha leva o papel de quem devolveu.
--     NINGUÉM DESTRAVA NEM VALIDA A PRÓPRIA FICHA no regime da assinatura (app.relatorio_exige_assinatura, inclusive com
--     assinatura válida): o fiscal_id da ficha não grava a passagem para "Não Validada" nem para "Validada" (42501,
--     DFP_PROPRIA_FICHA — corrige por "Pedir para alterar"; quem valida é a chefia dele). Fichas fora do regime, como sempre.
--     A ficha "Não Validada" gravada de novo como "Concluída" pelo próprio fiscal_id volta a "Pendente", QUALQUER que seja o
--     papel dele (antes só o papel fiscal, em dfp_salvar_demanda) — gatilho dfp_demandas_zz_assinatura_ajustes.
--     REDISTRIBUIÇÃO no regime: ficha concluída e sem assinatura válida não troca de fiscal_id se continua "Concluída" na mesma
--     gravação (DFP_REDISTRIBUICAO_CONCLUIDA): a chefia reabre a ficha e o novo fiscal conclui e assina o relatório dele.
--  7. VALIDAÇÃO DA CHEFIA continua depois da assinatura (ordem: assinar → chefia valida ou devolve), garantida NO BANCO para
--     toda sessão (app 2.14.2, app 2.14.1 ainda instalado, chamada direta à API, rotina): uma ficha não fica "Validada" e
--     concluída na vigência sem o relatório assinado (versão válida) — recusa a validação de ficha que já teve assinatura
--     (destravada, aguardando a nova) ou que foi concluída a partir da vigência, a ficha NOVA gravada já concluída e "Validada",
--     e a conclusão de ficha já "Validada" sem assinatura. Dica DFP_AGUARDANDO_ASSINATURA. Continuam como sempre: fichas
--     concluídas ANTES da vigência (antigas, nunca assinadas), validação de ficha ainda não concluída (não há relatório a
--     assinar) e "Não Validada" (devolver). app.relatorio_exige_assinatura.
--  8. Consulta e auditoria: dfp_relatorio_situacao, dfp_relatorio_pedidos_pendentes, dfp_relatorio_pendencias,
--     dfp_relatorio_verificar (interna, por código, só para quem vê a ficha — sem oráculo), dfp_assinatura_minha_senha,
--     dfp_assinatura_senhas_equipe, dfp_assinatura_liberar_senha. Tudo vai para a trilha (app.auditar), nunca a senha.
--     Isolamento por município em todas as consultas e RPCs; RLS nas tabelas novas (lê a assinatura/pedido quem lê a ficha; o
--     signatário e o solicitante, os seus). Pela API REST só as COLUNAS que o app lê (B6): conteúdo, declaração,
--     registro_sha256, chave de idempotência, justificativas e motivos só pelas RPCs.
-- =====================================================================

-- ---------------------------------------------------------------------------------------------- 0. Parâmetros
create table if not exists app.assinatura_parametros (
  chave text primary key,
  valor jsonb not null,
  definido_em timestamptz not null default now()
);
alter table app.assinatura_parametros enable row level security;
revoke all on table app.assinatura_parametros from public;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on table app.assinatura_parametros from anon, authenticated, service_role';
  end if;
end $$;
-- início da vigência (primeira aplicação; reaplicar não muda): fichas concluídas a partir daqui aparecem como "aguardando assinatura"
insert into app.assinatura_parametros (chave, valor) values ('vigencia_desde', to_jsonb(now())) on conflict (chave) do nothing;

create or replace function app.assinatura_vigencia() returns timestamptz
language sql stable security definer set search_path = ''
as $$ select coalesce((select (p.valor #>> '{}')::timestamptz from app.assinatura_parametros p where p.chave = 'vigencia_desde'), '-infinity'::timestamptz) $$;

-- ---------------------------------------------------------------------------------------------- 1. Conteúdo canônico da ficha
-- JSON canônico: objeto com chaves em ordem de ponto de código (collate "C" = ordem dos bytes UTF-8), sem espaços; listas na
-- ordem; texto escapado como JSON (", \, \b \f \n \r \t e \u00xx para os demais controles — igual ao JSON.stringify); números
-- na forma decimal do Postgres sem zeros à direita da vírgula (= JSON.stringify para os valores que o app grava; fora de
-- 1e-6..1e21 o JavaScript usaria expoente — não ocorre nos dados da ficha); true/false/null. O contrato traz a mesma função em JS.
create or replace function app.json_canonico(p jsonb) returns text
language plpgsql immutable set search_path = ''
as $$
declare v text;
begin
  if p is null then return 'null'; end if;
  case jsonb_typeof(p)
    when 'object' then
      return '{' || coalesce((select string_agg(to_jsonb(e.key)::text || ':' || app.json_canonico(e.value), ',' order by e.key collate "C")
                                from jsonb_each(p) e), '') || '}';
    when 'array' then
      return '[' || coalesce((select string_agg(app.json_canonico(a.v), ',' order by a.o)
                                from jsonb_array_elements(p) with ordinality a(v, o)), '') || ']';
    when 'number' then
      -- como o JavaScript escreve o número que leu: sem zeros à direita da vírgula (1.50 → 1.5, 10.0 → 10) e sem "-0"
      v := p::text;
      if position('.' in v) > 0 then v := rtrim(rtrim(v, '0'), '.'); end if;
      return case when v = '-0' then '0' else v end;
    else
      return p::text;
  end case;
end $$;

-- chaves do payload que NÃO são o relatório do fiscal (continuam livres depois da assinatura) — ver decisão 3
create or replace function app.relatorio_chaves_livres() returns text[]
language sql immutable set search_path = ''
as $$ select array['id', 'validacaoStatus', 'validacaoParecer', 'validacaoData', 'validacaoAutor', 'pdfPath', 'coord', 'fiscalizacao',
                   'rebalanceamento']::text[] $$;

-- fotos/documentos: sempre lista; cada item só com o que identifica a evidência e o que o relatório mostra
create or replace function app.relatorio_anexos(p jsonb) returns jsonb
language sql immutable set search_path = ''
as $$
  select coalesce(jsonb_agg(case when jsonb_typeof(a.x) = 'object' then
           (select coalesce(jsonb_object_agg(k.key, k.value), '{}'::jsonb) from jsonb_each(a.x) k
             where k.key in ('sha256', 'caption', 'name', 'type') and jsonb_typeof(k.value) <> 'null' and k.value <> '""'::jsonb)
         else a.x end order by a.o), '[]'::jsonb)
    from jsonb_array_elements(case when jsonb_typeof(p) = 'array' then p else '[]'::jsonb end) with ordinality a(x, o) $$;

create or replace function app.relatorio_conteudo(d public.dfp_demandas) returns jsonb
language plpgsql immutable set search_path = ''
as $$
declare
  p jsonb := case when jsonb_typeof(d.payload) = 'object' then d.payload else '{}'::jsonb end;
  c jsonb; v text;
begin
  select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) into c
    from jsonb_each(p) e
   where not (e.key = any (app.relatorio_chaves_livres())) and left(e.key, 1) <> '_'
     and e.key not in ('fotos', 'docsFiscais', 'numeroFicha', 'status', 'fiscalId')
     and jsonb_typeof(e.value) <> 'null' and e.value <> '""'::jsonb;
  c := c || jsonb_build_object('fotos', app.relatorio_anexos(p->'fotos'), 'docsFiscais', app.relatorio_anexos(p->'docsFiscais'));
  -- a coluna vale sobre o payload (o app lê o número da coluna; status e fiscal a RPC grava nas duas)
  v := coalesce(nullif(btrim(coalesce(d.numero_ficha, '')), ''), nullif(p->>'numeroFicha', ''));
  if v is not null then c := c || jsonb_build_object('numeroFicha', v); end if;
  v := coalesce(nullif(d.status, ''), nullif(p->>'status', ''));
  if v is not null then c := c || jsonb_build_object('status', v); end if;
  v := coalesce(nullif(d.fiscal_id, ''), nullif(p->>'fiscalId', ''));
  if v is not null then c := c || jsonb_build_object('fiscalId', v); end if;
  return jsonb_build_object('formato', 'dfp-relatorio-1', 'ficha_id', d.id, 'municipio', d.tenant_id, 'conteudo', c);
end $$;

create or replace function app.relatorio_conteudo_sha256(d public.dfp_demandas) returns text
language sql immutable set search_path = ''
as $$ select app.sha256_hex(app.json_canonico(app.relatorio_conteudo(d))) $$;

-- colunas que a trava também protege (busca, responsabilidade e identidade da ficha)
create or replace function app.relatorio_colunas(d public.dfp_demandas) returns jsonb
language sql immutable set search_path = ''
as $$ select jsonb_build_object('id', d.id, 'tenant_id', d.tenant_id, 'numero_ficha', d.numero_ficha, 'status', d.status,
                                'fiscal_id', d.fiscal_id, 'razao_social', d.razao_social, 'bairro', d.bairro, 'cnpj', d.cnpj,
                                'referencia_sei', d.referencia_sei, 'prazo_limite', d.prazo_limite) $$;

-- ---------------------------------------------------------------------------------------------- 2. Tabelas
-- 2a. Senha de assinatura (só o resumo; ninguém lê — só as funções abaixo)
create table if not exists app.assinatura_senhas (
  servidor_id text primary key references public.dfp_servidores(id),
  tenant_id text not null references public.dfp_tenants(id),
  resumo text check (resumo is null or resumo ~ '^\$2[abxy]\$[0-9]{2}\$'),
  criada_em timestamptz,
  trocada_em timestamptz,
  erros_seguidos integer not null default 0 check (erros_seguidos >= 0),
  bloqueada_em timestamptz,
  desbloqueada_em timestamptz,
  desbloqueada_por text,
  zerada_em timestamptz,
  zerada_por text,
  ultimo_uso_em timestamptz
);
-- liberação da senha CRIADA (A1 da revisão de segurança 1): nula = aguardando liberação por terceiro (app.assinatura_pode_gerir)
alter table app.assinatura_senhas add column if not exists liberada_em timestamptz;
alter table app.assinatura_senhas add column if not exists liberada_por text;
create table if not exists app.assinatura_tentativas (
  id bigint generated always as identity primary key,
  servidor_id text not null,
  tenant_id text not null,
  tipo text not null check (tipo in ('assinatura', 'login')),
  ok boolean not null,
  em timestamptz not null default clock_timestamp()
);
create index if not exists assinatura_tentativas_idx on app.assinatura_tentativas (servidor_id, tipo, em desc);
create index if not exists assinatura_tentativas_em_idx on app.assinatura_tentativas (em);
alter table app.assinatura_senhas enable row level security;
alter table app.assinatura_tentativas enable row level security;
revoke all on table app.assinatura_senhas, app.assinatura_tentativas from public;
do $$
declare q text := pg_get_serial_sequence('app.assinatura_tentativas', 'id');
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on table app.assinatura_senhas, app.assinatura_tentativas from anon, authenticated, service_role';
    if q is not null then execute format('revoke all on sequence %s from public, anon, authenticated, service_role', q); end if;
  end if;
end $$;

-- 2b. Assinaturas do relatório (append-only: só o registro do PDF, uma vez, e a passagem válida → substituída)
create table if not exists public.dfp_relatorio_assinaturas (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  demanda_id text not null references public.dfp_demandas(id),
  versao integer not null check (versao >= 1),
  servidor_id text not null references public.dfp_servidores(id),
  servidor_nome text not null,
  servidor_matricula text not null,
  declaracao text not null,
  assinado_em timestamptz not null default now(),
  ficha_versao integer not null,
  numero_ficha text not null,
  conteudo jsonb not null,
  conteudo_sha256 text not null check (conteudo_sha256 ~ '^[0-9a-f]{64}$'),
  codigo text not null check (codigo ~ '^[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}$'),
  registro_sha256 text not null check (registro_sha256 ~ '^[0-9a-f]{64}$'),
  chave_idempotencia text check (chave_idempotencia is null or chave_idempotencia ~ '^[A-Za-z0-9_.:-]{8,80}$'),
  situacao text not null default 'valida' check (situacao in ('valida', 'substituida')),
  substituida_em timestamptz,
  substituida_motivo text check (substituida_motivo is null or substituida_motivo in ('alteracao_autorizada', 'devolucao_chefia')),
  substituida_por text,
  substituida_pedido_id uuid,
  pdf_sha256 text check (pdf_sha256 is null or pdf_sha256 ~ '^[0-9a-f]{64}$'),
  pdf_path text,
  pdf_registrado_em timestamptz,
  unique (demanda_id, versao),
  check ((situacao = 'valida') = (substituida_em is null))
);
create unique index if not exists dfp_relatorio_assinaturas_codigo_uk on public.dfp_relatorio_assinaturas (codigo);
create unique index if not exists dfp_relatorio_assinaturas_valida_uk on public.dfp_relatorio_assinaturas (demanda_id) where situacao = 'valida';
create unique index if not exists dfp_relatorio_assinaturas_chave_uk on public.dfp_relatorio_assinaturas (servidor_id, chave_idempotencia)
  where chave_idempotencia is not null;
create index if not exists dfp_relatorio_assinaturas_servidor_idx on public.dfp_relatorio_assinaturas (tenant_id, servidor_id, assinado_em desc);

-- 2c. Pedidos para alterar ficha assinada
create table if not exists public.dfp_relatorio_pedidos (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null references public.dfp_tenants(id),
  demanda_id text not null references public.dfp_demandas(id),
  assinatura_id uuid not null references public.dfp_relatorio_assinaturas(id),
  solicitante_id text not null references public.dfp_servidores(id),
  justificativa text not null check (length(btrim(justificativa)) between 15 and 1000),
  situacao text not null default 'pendente' check (situacao in ('pendente', 'autorizado', 'recusado', 'cancelado')),
  criado_em timestamptz not null default now(),
  decidido_por text references public.dfp_servidores(id),
  decidido_papel text,
  decidido_em timestamptz,
  motivo_decisao text check (motivo_decisao is null or length(motivo_decisao) <= 1000),
  check ((situacao = 'pendente') = (decidido_em is null))
);
create unique index if not exists dfp_relatorio_pedidos_pendente_uk on public.dfp_relatorio_pedidos (demanda_id) where situacao = 'pendente';
create index if not exists dfp_relatorio_pedidos_tenant_idx on public.dfp_relatorio_pedidos (tenant_id, situacao, criado_em desc);
create index if not exists dfp_relatorio_pedidos_assinatura_idx on public.dfp_relatorio_pedidos (assinatura_id);

-- 2d. Imutabilidade (vale para todo papel, inclusive o de serviço e o dono numa sessão comum)
create or replace function app.relatorio_assinaturas_imutavel() returns trigger
language plpgsql set search_path = ''
as $$
declare c_livres constant text[] := array['situacao', 'substituida_em', 'substituida_motivo', 'substituida_por', 'substituida_pedido_id',
                                          'pdf_sha256', 'pdf_path', 'pdf_registrado_em'];
begin
  if tg_op = 'UPDATE'
     and (to_jsonb(new) - c_livres) = (to_jsonb(old) - c_livres)
     -- situação: igual, ou válida → substituída uma vez (com data e motivo)
     and ((new.situacao = old.situacao and new.substituida_em is not distinct from old.substituida_em
           and new.substituida_motivo is not distinct from old.substituida_motivo and new.substituida_por is not distinct from old.substituida_por
           and new.substituida_pedido_id is not distinct from old.substituida_pedido_id)
          or (old.situacao = 'valida' and new.situacao = 'substituida' and old.substituida_em is null and new.substituida_em is not null
              and new.substituida_motivo is not null))
     -- PDF: igual, ou registrado uma vez (de vazio para preenchido)
     and ((new.pdf_sha256 is not distinct from old.pdf_sha256 and new.pdf_path is not distinct from old.pdf_path
           and new.pdf_registrado_em is not distinct from old.pdf_registrado_em)
          or (old.pdf_sha256 is null and old.pdf_registrado_em is null and new.pdf_sha256 is not null and new.pdf_registrado_em is not null)) then
    return new;
  end if;
  raise exception 'DFP: registro de assinatura do relatório é permanente — alteração/exclusão proibida' using errcode = '42501';
end $$;
create or replace function app.relatorio_pedidos_imutavel() returns trigger
language plpgsql set search_path = ''
as $$
declare c_dec constant text[] := array['situacao', 'decidido_por', 'decidido_papel', 'decidido_em', 'motivo_decisao'];
begin
  if tg_op = 'UPDATE' and (to_jsonb(new) - c_dec) = (to_jsonb(old) - c_dec)
     and old.situacao = 'pendente' and new.situacao <> 'pendente' and old.decidido_em is null and new.decidido_em is not null then
    return new;
  end if;
  raise exception 'DFP: pedido de alteração já decidido é permanente — alteração/exclusão proibida' using errcode = '42501';
end $$;
do $$ begin
  if not exists (select 1 from pg_trigger t where t.tgrelid = 'public.dfp_relatorio_assinaturas'::regclass and t.tgname = 'dfp_relatorio_assinaturas_imutavel') then
    create trigger dfp_relatorio_assinaturas_imutavel before update or delete on public.dfp_relatorio_assinaturas
      for each row execute function app.relatorio_assinaturas_imutavel();
  end if;
  if not exists (select 1 from pg_trigger t where t.tgrelid = 'public.dfp_relatorio_pedidos'::regclass and t.tgname = 'dfp_relatorio_pedidos_imutavel') then
    create trigger dfp_relatorio_pedidos_imutavel before update or delete on public.dfp_relatorio_pedidos
      for each row execute function app.relatorio_pedidos_imutavel();
  end if;
end $$;
-- nem o papel de serviço esvazia as tabelas (TRUNCATE não passa pelos gatilhos de linha)
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    execute 'revoke all on table public.dfp_relatorio_assinaturas, public.dfp_relatorio_pedidos from service_role';
  end if;
end $$;

-- 2e. RLS: lê a assinatura (e o pedido) quem lê a ficha — a consulta à ficha passa pela RLS de dfp_demandas de quem pergunta —;
-- o signatário e o solicitante leem os seus. Ninguém grava direto (só as RPCs). Módulo de campo e sandbox como as demais.
alter table public.dfp_relatorio_assinaturas enable row level security;
alter table public.dfp_relatorio_pedidos enable row level security;
revoke all on table public.dfp_relatorio_assinaturas, public.dfp_relatorio_pedidos from public;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on table public.dfp_relatorio_assinaturas, public.dfp_relatorio_pedidos from anon, authenticated';
  end if;
end $$;
drop policy if exists dfp_relatorio_assinaturas_ler on public.dfp_relatorio_assinaturas;
create policy dfp_relatorio_assinaturas_ler on public.dfp_relatorio_assinaturas for select to authenticated using (
  tenant_id = (select app.tenant_atual())
  and (servidor_id = (select app.servidor_id_atual())
       or exists (select 1 from public.dfp_demandas d where d.id = dfp_relatorio_assinaturas.demanda_id)));
drop policy if exists dfp_relatorio_assinaturas_modulo on public.dfp_relatorio_assinaturas;
create policy dfp_relatorio_assinaturas_modulo on public.dfp_relatorio_assinaturas as restrictive for all to authenticated
  using ((select public.current_tenant_has_feature('campo_core'))) with check ((select public.current_tenant_has_feature('campo_core')));
drop policy if exists dfp_relatorio_assinaturas_sandbox on public.dfp_relatorio_assinaturas;
create policy dfp_relatorio_assinaturas_sandbox on public.dfp_relatorio_assinaturas as restrictive for select to authenticated
  using (not (select public.is_sandbox_user()));
drop policy if exists dfp_relatorio_pedidos_ler on public.dfp_relatorio_pedidos;
create policy dfp_relatorio_pedidos_ler on public.dfp_relatorio_pedidos for select to authenticated using (
  tenant_id = (select app.tenant_atual())
  and (solicitante_id = (select app.servidor_id_atual())
       or exists (select 1 from public.dfp_demandas d where d.id = dfp_relatorio_pedidos.demanda_id)));
drop policy if exists dfp_relatorio_pedidos_modulo on public.dfp_relatorio_pedidos;
create policy dfp_relatorio_pedidos_modulo on public.dfp_relatorio_pedidos as restrictive for all to authenticated
  using ((select public.current_tenant_has_feature('campo_core'))) with check ((select public.current_tenant_has_feature('campo_core')));
drop policy if exists dfp_relatorio_pedidos_sandbox on public.dfp_relatorio_pedidos;
create policy dfp_relatorio_pedidos_sandbox on public.dfp_relatorio_pedidos as restrictive for select to authenticated
  using (not (select public.is_sandbox_user()));
-- B6 (revisão de segurança 1): pela API REST, só as colunas que o app lê (AssinaturaRelatorio.carregarValidas; "situacao" é
-- filtro). Conteúdo canônico, declaração, registro_sha256 e chave de idempotência NÃO vão para authenticated (contrato §5.3):
-- o que o app precisa vem pelas RPCs (dfp_relatorio_situacao, _verificar...). Pedidos: o app não lê a tabela (usa as RPCs);
-- ficam só os metadados, sem a justificativa e o motivo da decisão (texto livre). O "revoke all" acima também tira os
-- privilégios de coluna (reaplicar não acumula).
grant select (id, demanda_id, versao, codigo, situacao, servidor_id, servidor_nome, servidor_matricula, assinado_em, pdf_path, pdf_sha256)
  on table public.dfp_relatorio_assinaturas to authenticated;
grant select (id, demanda_id, assinatura_id, solicitante_id, situacao, criado_em, decidido_em)
  on table public.dfp_relatorio_pedidos to authenticated;

-- ---------------------------------------------------------------------------------------------- 3. Regras auxiliares
-- quem vê a ficha: o MESMO critério da política dfp_demandas_select (mantenha as duas iguais)
create or replace function app.relatorio_ve_ficha(p_me public.dfp_servidores, p_d public.dfp_demandas) returns boolean
language sql stable set search_path = ''
as $$ select p_me.id is not null and p_d.id is not null and p_d.tenant_id = p_me.tenant_id and (
  p_me.role in ('diretor', 'admin')
  or (p_me.role = 'coordenador' and (p_d.coordenacao = p_me.coord or p_d.criado_por = p_me.id))
  or p_d.fiscal_id = p_me.id) $$;

-- ausente no dia: férias APROVADAS no período ou indisponível (status operacional) vigente
create or replace function app.relatorio_ausente(p_servidor text, p_dia date) returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.dfp_ferias f where f.servidor_id = p_servidor and f.status = 'APROVADA' and not f.cancelada and p_dia between f.inicio and f.fim)
          or exists (select 1 from public.dfp_disponibilidade d where d.servidor_id = p_servidor and d.status = 'INDISPONIVEL'
                      and (d.ate is null or d.ate >= p_dia)) $$;

-- quem decide o pedido de p_solicitante (chefia imediata; ausente → nível seguinte; nunca o próprio) — decisão 5
create or replace function app.relatorio_decisores(p_solicitante text) returns text[]
language plpgsql stable security definer set search_path = ''
as $$
declare s public.dfp_servidores; v_dia date; v_niveis text[]; n text; v_ids text[];
begin
  select * into s from public.dfp_servidores x where x.id = p_solicitante;
  if s.id is null then return '{}'::text[]; end if;
  v_dia := app.hoje(s.tenant_id);
  v_niveis := case s.role when 'fiscal' then array['coordenador', 'diretor', 'admin'] when 'coordenador' then array['diretor', 'admin']
                          when 'diretor' then array['admin'] else array['diretor', 'admin'] end;
  foreach n in array v_niveis loop
    select coalesce(array_agg(c.id order by c.id), '{}'::text[]) into v_ids
      from public.dfp_servidores c
     where c.tenant_id = s.tenant_id and c.ativo and not c.sandbox and c.role = n and c.id <> s.id
       and (n <> 'coordenador' or (coalesce(btrim(s.coord), '') <> '' and lower(btrim(c.coord)) = lower(btrim(s.coord))))
       and not app.relatorio_ausente(c.id, v_dia);
    if cardinality(v_ids) > 0 then return v_ids; end if;
  end loop;
  return '{}'::text[];
end $$;

-- quem desbloqueia a senha de assinatura de p_alvo: chefia imediata (coordenador da coordenação do fiscal), direção ou
-- administração do mesmo município; nunca a própria
create or replace function app.assinatura_pode_gerir(p_me public.dfp_servidores, p_alvo public.dfp_servidores) returns boolean
language sql stable set search_path = ''
as $$ select p_me.id is not null and p_alvo.id is not null and p_me.tenant_id = p_alvo.tenant_id and p_me.id <> p_alvo.id
  and (p_me.role in ('diretor', 'admin')
       or (p_me.role = 'coordenador' and p_alvo.role = 'fiscal' and coalesce(btrim(p_me.coord), '') <> ''
           and lower(btrim(p_alvo.coord)) = lower(btrim(p_me.coord)))) $$;

-- senha trivial (ou fora do formato): repetição, sequência (com volta: 890123), pares/trios repetidos, palíndromo, padrões do
-- teclado e a própria matrícula
create or replace function app.assinatura_pin_trivial(p text, p_matricula text) returns boolean
language plpgsql immutable set search_path = ''
as $$
declare dg int[]; i int; sobe boolean := true; desce boolean := true; m text := regexp_replace(coalesce(p_matricula, ''), '[^0-9]', '', 'g');
begin
  if p is null or p !~ '^[0-9]{6}$' then return true; end if;
  for i in 1..6 loop dg[i] := substr(p, i, 1)::int; end loop;
  for i in 1..5 loop
    if (dg[i + 1] - dg[i] + 10) % 10 <> 1 then sobe := false; end if;
    if (dg[i] - dg[i + 1] + 10) % 10 <> 1 then desce := false; end if;
  end loop;
  return sobe or desce
    or p = repeat(left(p, 2), 3) or p = repeat(left(p, 3), 2)
    or p ~ '^(.)\1(.)\2(.)\3$' or p ~ '^(.)\1\1(.)\2\2$'
    or p = reverse(p)
    or p = any (array['159753', '147258', '258369', '369258', '147852', '852456', '753951', '951753', '357159', '010203',
                      '102030', '142536', '246810', '135791', '197346', '159357', '741852', '963852', '321654'])
    or (length(m) >= 6 and position(p in m) > 0)
    or (length(m) between 4 and 5 and position(m in p) > 0);
end $$;

-- pimenta da senha de assinatura (criada uma vez; reaplicar não troca — trocar invalidaria todas as senhas)
select app.segredo('dfp_assinatura_pepper') is not null;

-- material da senha (HMAC com pimenta e o id do servidor) — o bcrypt guarda o resumo disto
create or replace function app.assinatura_pin_material(p_servidor text, p_pin text) returns text
language sql volatile security definer set search_path = ''
as $$ select encode(extensions.hmac(convert_to('dfp-assinatura:' || p_servidor || ':' || coalesce(p_pin, ''), 'UTF8'),
                                    app.segredo('dfp_assinatura_pepper'), 'sha256'), 'hex') $$;

create or replace function app.assinatura_recusa(p_codigo text, p_extra jsonb default '{}'::jsonb) returns jsonb
language sql immutable set search_path = ''
as $$ select jsonb_build_object('status', 'recusado', 'codigo', p_codigo, 'mensagem', case p_codigo
    when 'SENHA_INCORRETA' then 'Senha de assinatura incorreta.'
    when 'SENHA_BLOQUEADA' then 'Assinatura bloqueada depois de 5 erros seguidos. Peça o desbloqueio à sua chefia imediata, à direção ou à administração.'
    when 'SENHA_NAO_CRIADA' then 'Você ainda não tem senha de assinatura (ou ela foi zerada pela administração). Crie a sua em Perfil › Senha de assinatura.'
    when 'SENHA_AGUARDANDO_LIBERACAO' then 'Sua senha de assinatura foi criada e aguarda a liberação da sua chefia imediata (ou da direção/administração), que confirma com você, pessoalmente ou por telefone, que foi você quem a criou. Depois de liberada, é só assinar.'
    when 'AGUARDE' then 'Muitas tentativas em pouco tempo. Aguarde alguns minutos e tente de novo.'
    when 'SENHA_LOGIN_INCORRETA' then 'Senha de login incorreta.'
    when 'SENHA_LOGIN_INDISPONIVEL' then 'Não foi possível conferir a sua senha de login. Defina (ou redefina) a senha de login e tente de novo.'
    else 'Operação recusada.' end) || coalesce(p_extra, '{}'::jsonb) $$;

-- confere a senha de assinatura (conta erros, bloqueia, limita por tempo). NÃO levanta exceção: a contagem precisa ser gravada.
-- p_finalidade: 'assinatura' (assinar: exige a senha LIBERADA e registra o uso) ou 'troca' (a senha ATUAL ao trocar: mesmos
-- limites e mesma contagem de erros, sem exigir a liberação — a troca a mantém como está). (A1 da revisão de segurança 1)
drop function if exists app.assinatura_conferir(public.dfp_servidores, text);   -- versão anterior (2 argumentos) desta migração
create or replace function app.assinatura_conferir(p_me public.dfp_servidores, p_pin text, p_finalidade text default 'assinatura') returns jsonb
language plpgsql volatile security definer set search_path = ''
as $$
declare s app.assinatura_senhas; v_ok boolean; v_n integer; v_err integer;
begin
  perform pg_advisory_xact_lock(hashtext('dfp_assinatura_senha:' || p_me.id));
  -- LGPD (B7): as tentativas do próprio servidor com mais de 90 dias saem aqui também (além do job diário)
  delete from app.assinatura_tentativas t where t.servidor_id = p_me.id and t.em < clock_timestamp() - interval '90 days';
  select * into s from app.assinatura_senhas x where x.servidor_id = p_me.id for update;
  if s.servidor_id is null or s.resumo is null then
    return app.assinatura_recusa('SENHA_NAO_CRIADA', jsonb_build_object('zerada', s.zerada_em is not null));
  end if;
  -- senha criada e ainda não liberada por terceiro: recusada ANTES do bcrypt e sem contar erro
  if p_finalidade = 'assinatura' and s.liberada_em is null then
    return app.assinatura_recusa('SENHA_AGUARDANDO_LIBERACAO', jsonb_build_object('criada_em', s.criada_em));
  end if;
  if s.bloqueada_em is not null then return app.assinatura_recusa('SENHA_BLOQUEADA'); end if;
  -- limitação por tempo (antes de conferir; não conta como erro)
  select count(*) into v_n from app.assinatura_tentativas t
   where t.servidor_id = p_me.id and t.tipo = 'assinatura' and t.em > clock_timestamp() - interval '1 minute';
  if v_n >= 5 then return app.assinatura_recusa('AGUARDE', jsonb_build_object('aguarde_segundos', 60)); end if;
  select count(*) into v_n from app.assinatura_tentativas t
   where t.servidor_id = p_me.id and t.tipo = 'assinatura' and not t.ok and t.em > clock_timestamp() - interval '24 hours';
  if v_n >= 15 then return app.assinatura_recusa('AGUARDE', jsonb_build_object('aguarde_segundos', 3600)); end if;
  v_ok := coalesce(p_pin, '') ~ '^[0-9]{6}$' and extensions.crypt(app.assinatura_pin_material(p_me.id, p_pin), s.resumo) = s.resumo;
  insert into app.assinatura_tentativas (servidor_id, tenant_id, tipo, ok) values (p_me.id, p_me.tenant_id, 'assinatura', v_ok);
  if v_ok then
    update app.assinatura_senhas x set erros_seguidos = 0,
           ultimo_uso_em = case when p_finalidade = 'assinatura' then now() else x.ultimo_uso_em end
     where x.servidor_id = p_me.id;
    return jsonb_build_object('status', 'ok');
  end if;
  v_err := s.erros_seguidos + 1;
  update app.assinatura_senhas x set erros_seguidos = v_err, bloqueada_em = case when v_err >= 5 then now() end where x.servidor_id = p_me.id;
  perform app.auditar('ASSINATURA_SENHA_ERRO', 'assinatura_senha', p_me.id,
    jsonb_build_object('erros_seguidos', v_err, 'finalidade', coalesce(p_finalidade, 'assinatura')), p_me.tenant_id);
  if v_err >= 5 then
    perform app.auditar('ASSINATURA_SENHA_BLOQUEADA', 'assinatura_senha', p_me.id,
      jsonb_build_object('erros_seguidos', v_err, 'finalidade', coalesce(p_finalidade, 'assinatura')), p_me.tenant_id);
    return app.assinatura_recusa('SENHA_BLOQUEADA');
  end if;
  return app.assinatura_recusa('SENHA_INCORRETA', jsonb_build_object('tentativas_restantes', 5 - v_err));
end $$;

-- confere a SENHA DE LOGIN (resumo bcrypt do GoTrue em auth.users) — decisão 1. NÃO levanta exceção (conta os erros)
create or replace function app.assinatura_conferir_login(p_me public.dfp_servidores, p_senha text) returns jsonb
language plpgsql volatile security definer set search_path = ''
as $$
declare v_h text; v_ok boolean; v_n integer;
begin
  perform pg_advisory_xact_lock(hashtext('dfp_assinatura_senha:' || p_me.id));
  delete from app.assinatura_tentativas t where t.servidor_id = p_me.id and t.em < clock_timestamp() - interval '90 days';   -- LGPD (B7)
  select count(*) into v_n from app.assinatura_tentativas t
   where t.servidor_id = p_me.id and t.tipo = 'login' and not t.ok and t.em > clock_timestamp() - interval '15 minutes';
  if v_n >= 5 then return app.assinatura_recusa('AGUARDE', jsonb_build_object('aguarde_segundos', 900)); end if;
  select u.encrypted_password into v_h from auth.users u where u.id = p_me.auth_user_id and p_me.auth_user_id = auth.uid();
  if coalesce(v_h, '') !~ '^\$2[abxy]?\$[0-9]{2}\$' then return app.assinatura_recusa('SENHA_LOGIN_INDISPONIVEL'); end if;
  v_ok := coalesce(length(p_senha), 0) between 1 and 200 and extensions.crypt(p_senha, v_h) = v_h;
  insert into app.assinatura_tentativas (servidor_id, tenant_id, tipo, ok) values (p_me.id, p_me.tenant_id, 'login', v_ok);
  if not v_ok then
    perform app.auditar('ASSINATURA_SENHA_LOGIN_ERRO', 'assinatura_senha', p_me.id, jsonb_build_object('erros_15min', v_n + 1), p_me.tenant_id);
    return app.assinatura_recusa('SENHA_LOGIN_INCORRETA', jsonb_build_object('tentativas_restantes', greatest(0, 4 - v_n)));
  end if;
  return jsonb_build_object('status', 'ok');
end $$;

-- quem pode LIBERAR (e desbloquear) a senha de p_alvo: os mesmos de app.assinatura_pode_gerir, ativos e fora do sandbox (A1)
create or replace function app.assinatura_liberadores(p_alvo public.dfp_servidores) returns text[]
language sql stable security definer set search_path = ''
as $$ select coalesce(array_agg(c.id order by c.id), '{}'::text[]) from public.dfp_servidores c
       where c.tenant_id = p_alvo.tenant_id and c.ativo and not coalesce(c.sandbox, false) and app.assinatura_pode_gerir(c, p_alvo) $$;

-- avisos na caixa de notificações (dfp_notificacoes, Fase 6; deduplicada por chave_dedup). Tipos acrescentados à restrição
-- existente SEM perder os que outras migrações já colocaram (lê a restrição atual — mesmo modo da 2.15).
do $$
declare v_def text; v_vals text[]; v_novos text[] := array['ASSINATURA_SENHA_CRIADA', 'ASSINATURA_SENHA_LIBERAR', 'ASSINATURA_SENHA_LIBERADA'];
begin
  select pg_get_constraintdef(c.oid) into v_def from pg_constraint c
   where c.conrelid = 'public.dfp_notificacoes'::regclass and c.conname = 'dfp_notificacoes_tipo_check';
  if v_def is null then return; end if;   -- sem restrição de tipos: nada a acrescentar
  select coalesce(array_agg(distinct m[1]), '{}') into v_vals from regexp_matches(v_def, '\m([A-Z][A-Z0-9_]{2,})\M', 'g') m
   where m[1] not in ('CHECK', 'ANY', 'ARRAY', 'TEXT', 'AND', 'OR', 'NOT', 'NULL', 'IN');
  if v_vals @> v_novos then return; end if;
  v_vals := array(select distinct x from unnest(v_vals || v_novos) x order by 1);
  alter table public.dfp_notificacoes drop constraint if exists dfp_notificacoes_tipo_check;
  execute format('alter table public.dfp_notificacoes add constraint dfp_notificacoes_tipo_check check (tipo = any (%L::text[]))', v_vals);
end $$;

-- aviso sem derrubar a operação: se a restrição de tipos for refeita sem estes tipos (reaplicar uma migração antiga), o aviso é
-- descartado com um WARNING e a criação/liberação da senha continua (a trilha de auditoria registra do mesmo jeito)
create or replace function app.assinatura_notificar(p_alvo public.dfp_servidores, p_dest text, p_tipo text, p_dedup text, p_titulo text, p_msg text)
returns boolean language plpgsql security definer set search_path = ''
as $$ begin
  return app.notificar(p_alvo.tenant_id, p_dest, p_tipo, p_alvo.id, p_dedup, p_titulo, p_msg);
exception when check_violation or foreign_key_violation then
  raise warning 'DFP: aviso % não gravado (%)', p_tipo, sqlerrm;
  return false;
end $$;

-- contexto do aparelho para a trilha: só identificador do aparelho e navegador (texto curto); nada de coordenada solta
create or replace function app.relatorio_contexto(p jsonb) returns jsonb
language sql immutable set search_path = ''
as $$ select case when jsonb_typeof(p) = 'object' then jsonb_strip_nulls(jsonb_build_object(
    'dispositivo_id', left(p->>'dispositivo_id', 80), 'user_agent', left(p->>'user_agent', 200))) else '{}'::jsonb end $$;

create or replace function app.relatorio_declaracao(p_me public.dfp_servidores) returns text
language sql stable set search_path = ''
as $$ select 'Confirmo que sou ' || regexp_replace(btrim(p_me.nome), '\s+', ' ', 'g') || ', matrícula '
             || regexp_replace(btrim(p_me.matricula), '\s+', ' ', 'g') || ', e assino este relatório.' $$;

create or replace function app.relatorio_novo_codigo() returns text
language plpgsql volatile set search_path = ''
as $$
declare b bytea := extensions.gen_random_bytes(12); s text := ''; i integer;
  c constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';   -- 32 símbolos (sem 0/O/1/I): byte % 32 sem viés
begin
  for i in 0..11 loop s := s || substr(c, 1 + (get_byte(b, i) % 32), 1); end loop;
  return substr(s, 1, 4) || '-' || substr(s, 5, 4) || '-' || substr(s, 9, 4);
end $$;

-- o que impede p_me de assinar a ficha agora (null = nada)
create or replace function app.relatorio_impedimento(p_me public.dfp_servidores, d public.dfp_demandas) returns text
language sql stable set search_path = ''
as $$ select case
  when coalesce(d.fiscal_id, '') = '' then 'SEM_FISCAL'
  when d.fiscal_id is distinct from p_me.id then 'NAO_E_O_FISCAL'
  when coalesce(d.status, '') <> 'Concluída' then 'NAO_CONCLUIDA'
  when coalesce(btrim(d.numero_ficha), '') = '' or d.numero_ficha like 'PROV-%' or d.numero_ficha like 'TESTE-%' then 'SEM_NUMERO'
  when d.validacao_status = 'Não Validada' then 'DEVOLVIDA'
  when coalesce(btrim(p_me.matricula), '') = '' then 'SEM_MATRICULA'
  when exists (select 1 from jsonb_array_elements((app.relatorio_conteudo(d)->'conteudo'->'fotos') || (app.relatorio_conteudo(d)->'conteudo'->'docsFiscais')) x
                where coalesce(x->>'sha256', '') !~ '^[0-9a-f]{64}$') then 'EVIDENCIA_SEM_RESUMO'
  else null end $$;

create or replace function app.relatorio_mensagem(p_codigo text) returns text
language sql immutable set search_path = ''
as $$ select 'DFP: ' || case p_codigo
  when 'SEM_FISCAL' then 'ficha sem fiscal designado — a chefia designa o fiscal responsável antes da assinatura do relatório.'
  when 'NAO_E_O_FISCAL' then 'só o fiscal responsável pela ficha assina o relatório.'
  when 'NAO_CONCLUIDA' then 'conclua a ficha antes de assinar o relatório.'
  when 'SEM_NUMERO' then 'a ficha ainda não tem o número definitivo — sincronize a ficha e assine de novo.'
  when 'DEVOLVIDA' then 'ficha devolvida pela chefia: corrija, conclua e então assine o relatório.'
  when 'SEM_MATRICULA' then 'seu cadastro está sem matrícula — peça à administração para completá-lo antes de assinar.'
  when 'EVIDENCIA_SEM_RESUMO' then 'há foto ou documento da ficha ainda não enviado ao servidor — sincronize a ficha (com as fotos) e assine de novo.'
  else 'não é possível assinar este relatório agora.' end $$;

-- bloco do PDF (texto exato que vai no relatório) e a resposta padrão de uma assinatura
create or replace function app.relatorio_bloco_pdf(a public.dfp_relatorio_assinaturas) returns text
language sql stable security definer set search_path = ''
as $$ select format('Assinado eletronicamente por %s, matrícula %s, em %s às %s — código verificador %s (versão %s). Assinatura eletrônica interna do DFP, sem validade pública; a assinatura oficial é a do SEI.',
    a.servidor_nome, a.servidor_matricula, to_char(a.assinado_em at time zone app.fuso(a.tenant_id), 'DD/MM/YYYY'),
    to_char(a.assinado_em at time zone app.fuso(a.tenant_id), 'HH24:MI'), a.codigo, a.versao) $$;

create or replace function app.relatorio_assinatura_json(a public.dfp_relatorio_assinaturas) returns jsonb
language sql stable security definer set search_path = ''
as $$ select case when a.id is null then null else jsonb_build_object(
  'id', a.id, 'demanda_id', a.demanda_id, 'versao', a.versao, 'codigo', a.codigo, 'situacao', a.situacao,
  'servidor_id', a.servidor_id, 'servidor_nome', a.servidor_nome, 'servidor_matricula', a.servidor_matricula,
  'assinado_em', a.assinado_em, 'assinado_em_local', to_char(a.assinado_em at time zone app.fuso(a.tenant_id), 'DD/MM/YYYY HH24:MI'),
  'numero_ficha', a.numero_ficha, 'ficha_versao', a.ficha_versao, 'conteudo_sha256', a.conteudo_sha256,
  'pdf_sha256', a.pdf_sha256, 'pdf_path', a.pdf_path, 'pdf_registrado_em', a.pdf_registrado_em,
  'substituida_em', a.substituida_em, 'substituida_motivo', a.substituida_motivo, 'bloco_pdf', app.relatorio_bloco_pdf(a)) end $$;

create or replace function app.relatorio_pedido_json(r public.dfp_relatorio_pedidos) returns jsonb
language sql stable security definer set search_path = ''
as $$ select case when r.id is null then null else jsonb_build_object(
  'id', r.id, 'demanda_id', r.demanda_id, 'assinatura_id', r.assinatura_id, 'situacao', r.situacao,
  'solicitante_id', r.solicitante_id, 'solicitante_nome', (select s.nome from public.dfp_servidores s where s.id = r.solicitante_id),
  'justificativa', r.justificativa, 'criado_em', r.criado_em,
  'decidido_por', r.decidido_por, 'decidido_por_nome', (select s.nome from public.dfp_servidores s where s.id = r.decidido_por),
  'decidido_papel', r.decidido_papel, 'decidido_em', r.decidido_em, 'motivo_decisao', r.motivo_decisao) end $$;

-- ---------------------------------------------------------------------------------------------- 4. Trava da ficha assinada
-- BEFORE INSERT OR UPDATE OR DELETE, o ÚLTIMO dos gatilhos BEFORE da ficha (ordem alfabética: ...formato, municipio_ref, zalvo,
-- zz_...): compara o NEW já ajustado pelos outros gatilhos (concluida_em inclusive). Vale para toda sessão (app, REST, RPC
-- SECURITY DEFINER, papel de serviço, rotina sem sessão). Também guarda a regra 7 (validação só depois da assinatura).
-- regra 7: a ficha está no regime de assinatura (a validação exige o relatório assinado)? Sim se já teve assinatura (inclusive
-- substituída) ou se, com a vigência já iniciada, foi concluída a partir dela. Ficha sem conclusão (concluida_em nulo) ou
-- concluída antes da vigência: não (como sempre).
create or replace function app.relatorio_exige_assinatura(p_demanda_id text, p_concluida_em timestamptz) returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.dfp_relatorio_assinaturas x where x.demanda_id = p_demanda_id)
          or (app.assinatura_vigencia() <= now() and coalesce(p_concluida_em >= app.assinatura_vigencia(), false)) $$;

-- M1 (revisão de segurança 1): o que o app usa para MOSTRAR e BAIXAR cada foto/documento da ficha assinada. dataUrl (a imagem
-- embutida, que o app mostra e imprime): igual, ou só sai (dfp_salvar_demanda a tira — nunca entra outra). path (o arquivo que o
-- app baixa do balde dfp-evidencias): igual, ou de vazio para o caminho que o app grava (EvidenceStore.uploadPending:
-- <município>/<ficha>/<sha256 do item>.<jpg|png|webp|pdf>) — assinar não exige o path, só o sha256. size, width, height,
-- stored, ocrPreview continuam livres (não mudam o que se mostra). Compara item a item, na mesma posição (a lista é conteúdo).
create or replace function app.relatorio_anexos_guarda_ok(p_old jsonb, p_new jsonb, p_tenant text, p_ficha text) returns boolean
language plpgsql immutable set search_path = ''
as $$
declare l text; r record; vo jsonb; vn jsonb; po text; pn text; sha text;
begin
  foreach l in array array['fotos', 'docsFiscais'] loop
    for r in select o.x as velho, n.x as novo
               from jsonb_array_elements(case when jsonb_typeof(p_old->l) = 'array' then p_old->l else '[]'::jsonb end) with ordinality o(x, i)
               full join jsonb_array_elements(case when jsonb_typeof(p_new->l) = 'array' then p_new->l else '[]'::jsonb end) with ordinality n(x, i)
                 on n.i = o.i loop
      vo := case when jsonb_typeof(r.velho) = 'object' then r.velho else '{}'::jsonb end;
      vn := case when jsonb_typeof(r.novo) = 'object' then r.novo else '{}'::jsonb end;
      if jsonb_typeof(vn->'dataUrl') is distinct from 'null' and vn ? 'dataUrl' and (vn->'dataUrl') is distinct from (vo->'dataUrl') then
        return false;
      end if;
      po := nullif(btrim(coalesce(vo->>'path', '')), '');
      pn := nullif(btrim(coalesce(vn->>'path', '')), '');
      if pn is distinct from po then
        sha := vn->>'sha256';
        if po is not null or coalesce(sha, '') !~ '^[0-9a-f]{64}$'
           or not (pn = any (array[p_tenant || '/' || p_ficha || '/' || sha || '.jpg', p_tenant || '/' || p_ficha || '/' || sha || '.png',
                                   p_tenant || '/' || p_ficha || '/' || sha || '.webp', p_tenant || '/' || p_ficha || '/' || sha || '.pdf'])) then
          return false;
        end if;
      end if;
    end loop;
  end loop;
  return true;
end $$;

create or replace function app.relatorio_trava() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare a public.dfp_relatorio_assinaturas; v_eu text;
begin
  if tg_op = 'DELETE' then
    if exists (select 1 from public.dfp_relatorio_assinaturas x where x.demanda_id = old.id) then
      raise exception 'DFP: ficha com relatório assinado não pode ser excluída (a assinatura e o histórico são permanentes).'
        using errcode = '42501', hint = 'DFP_FICHA_ASSINADA';
    end if;
    return old;
  end if;
  if tg_op = 'INSERT' then
    -- ficha nova gravada já como "Validada" (não há assinatura possível antes de a ficha existir)
    if new.validacao_status = 'Validada' and app.relatorio_exige_assinatura(new.id, new.concluida_em) then
      raise exception 'DFP: o relatório desta ficha ainda não foi assinado pelo fiscal — a validação vem depois da assinatura ("Assinar e gerar relatório"). Nada foi gravado.'
        using errcode = '22023', hint = 'DFP_AGUARDANDO_ASSINATURA';
    end if;
    return new;
  end if;
  -- A2 (revisão de segurança 1): no regime da assinatura, ninguém DEVOLVE nem VALIDA a própria ficha (o fiscal_id dela, qualquer
  -- papel). A devolução destravaria o relatório assinado sem pedido nem terceiro; a validação seria autovalidação.
  v_eu := app.servidor_id_atual();
  if v_eu is not null and (v_eu = old.fiscal_id or v_eu = new.fiscal_id)
     and new.validacao_status in ('Não Validada', 'Validada') and new.validacao_status is distinct from old.validacao_status
     and app.relatorio_exige_assinatura(old.id, new.concluida_em) then
    raise exception 'DFP: você é o fiscal responsável por esta ficha — não pode devolvê-la nem validá-la. Para corrigir o relatório assinado, toque em "Pedir para alterar"; quem valida (ou devolve) é a sua chefia. Nada foi gravado.'
      using errcode = '42501', hint = 'DFP_PROPRIA_FICHA';
  end if;
  select * into a from public.dfp_relatorio_assinaturas x where x.demanda_id = old.id and x.situacao = 'valida';
  if a.id is not null then
    -- B1: a devolução de ficha assinada destrava o relatório: exige o parecer (o motivo fica na trilha)
    if new.validacao_status = 'Não Validada' and old.validacao_status is distinct from 'Não Validada'
       and length(regexp_replace(btrim(coalesce(new.payload->>'validacaoParecer', '')), '\s+', ' ', 'g')) < 15 then
      raise exception 'DFP: para devolver uma ficha com o relatório assinado, escreva o parecer (mínimo 15 caracteres) — a devolução destrava o relatório. Nada foi gravado.'
        using errcode = '22023', hint = 'DFP_PARECER_DEVOLUCAO';
    end if;
    if app.relatorio_conteudo(new) is distinct from app.relatorio_conteudo(old)
       or app.relatorio_colunas(new) is distinct from app.relatorio_colunas(old) then
      raise exception 'DFP: esta ficha tem o relatório assinado (versão %, código %) e não pode ser alterada. Para corrigir, toque em "Pedir para alterar" — a chefia imediata autoriza. Nada foi gravado.',
        a.versao, a.codigo using errcode = '42501', hint = 'DFP_FICHA_ASSINADA';
    end if;
    -- M1: imagem e caminho das fotos/documentos (o que o app mostra e baixa)
    if not app.relatorio_anexos_guarda_ok(old.payload, new.payload, old.tenant_id, old.id) then
      raise exception 'DFP: esta ficha tem o relatório assinado (versão %, código %): a imagem e o arquivo das fotos e documentos não podem ser trocados (só o envio de um arquivo ainda não enviado, no caminho dele). Nada foi gravado.',
        a.versao, a.codigo using errcode = '42501', hint = 'DFP_FICHA_ASSINADA';
    end if;
    -- M2: as cópias do status, do fiscal e do número no payload (o app as lê) só mudam para o valor da coluna (que está travada)
    if exists (select 1 from (values ('status', new.status), ('fiscalId', new.fiscal_id), ('numeroFicha', new.numero_ficha)) c(k, col)
                where (case when jsonb_typeof(new.payload) = 'object' then new.payload->c.k end)
                        is distinct from (case when jsonb_typeof(old.payload) = 'object' then old.payload->c.k end)
                  and (case when jsonb_typeof(new.payload) = 'object' then new.payload->>c.k end) is distinct from c.col) then
      raise exception 'DFP: esta ficha tem o relatório assinado (versão %, código %): status, fiscal e número da ficha não podem ser alterados. Para corrigir, toque em "Pedir para alterar". Nada foi gravado.',
        a.versao, a.codigo using errcode = '42501', hint = 'DFP_FICHA_ASSINADA';
    end if;
  else
    -- I1: no regime, a ficha CONCLUÍDA e sem assinatura válida não passa a outro fiscal continuando concluída (o novo fiscal
    -- assinaria o relatório escrito por outro): a chefia reabre a ficha (status diferente de "Concluída") e o novo fiscal conclui
    -- e assina. Designar o primeiro fiscal (ficha sem fiscal) continua permitido.
    if coalesce(old.fiscal_id, '') <> '' and new.fiscal_id is distinct from old.fiscal_id
       and old.status = 'Concluída' and new.status = 'Concluída'
       and app.relatorio_exige_assinatura(old.id, old.concluida_em) then
      raise exception 'DFP: esta ficha está concluída e o relatório aguarda a assinatura do fiscal responsável — para passá-la a outro fiscal, reabra a ficha (status diferente de "Concluída"); o novo fiscal conclui e assina. Nada foi gravado.'
        using errcode = '22023', hint = 'DFP_REDISTRIBUICAO_CONCLUIDA';
    end if;
    if new.validacao_status = 'Validada'
       and (old.validacao_status is distinct from 'Validada' or new.concluida_em is distinct from old.concluida_em)
       and app.relatorio_exige_assinatura(old.id, new.concluida_em) then
      if exists (select 1 from public.dfp_relatorio_assinaturas x where x.demanda_id = old.id) then
        raise exception 'DFP: o relatório desta ficha foi destravado para correção e aguarda a nova assinatura do fiscal — valide depois que ele assinar de novo.'
          using errcode = '22023', hint = 'DFP_AGUARDANDO_ASSINATURA';
      end if;
      raise exception 'DFP: o relatório desta ficha ainda não foi assinado pelo fiscal — valide depois que ele assinar ("Assinar e gerar relatório").'
        using errcode = '22023', hint = 'DFP_AGUARDANDO_ASSINATURA';
    end if;
  end if;
  return new;
end $$;

-- Ajustes antes da gravação (BEFORE INSERT OR UPDATE; depois de dfp_demandas_antes_gravar e antes da trava, pela ordem
-- alfabética dos gatilhos): vale para toda sessão (app, REST, RPC, papel de serviço, rotina).
--  B4: tira do payload as chaves de nível superior iniciadas por "_" (marcas do aparelho: _relatorio, _pendente, _dono...). O
--      app as tira antes de enviar (lightDemandaPayload) e o servidor não guarda nenhuma; uma marca gravada pela API (ex.:
--      _relatorio falso) seria lida pelo app como situação da assinatura.
--  M4: a ficha "Não Validada" gravada de novo como "Concluída" pelo PRÓPRIO fiscal_id volta a "Pendente", qualquer que seja o papel
--      (a regra de dfp_salvar_demanda valia só para o papel fiscal: a chefia que é fiscal da ficha ficava sem saída).
create or replace function app.relatorio_ajustes() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_eu text;
begin
  if jsonb_typeof(new.payload) = 'object' and exists (select 1 from jsonb_object_keys(new.payload) k where left(k, 1) = '_') then
    new.payload := (select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) from jsonb_each(new.payload) e where left(e.key, 1) <> '_');
  end if;
  if tg_op = 'UPDATE' and old.validacao_status = 'Não Validada' and new.validacao_status = 'Não Validada' and new.status = 'Concluída' then
    v_eu := app.servidor_id_atual();
    if v_eu is not null and v_eu = new.fiscal_id then
      new.validacao_status := 'Pendente';
      if jsonb_typeof(new.payload) = 'object' then new.payload := new.payload || jsonb_build_object('validacaoStatus', 'Pendente'); end if;
    end if;
  end if;
  return new;
end $$;

-- devolução da chefia ("Não Validada") destrava a ficha assinada sem pedido — regra 6. Autoria: o servidor da SESSÃO (B5 da
-- revisão de segurança 1 — antes herdava o último editor); sem sessão (rotina, dono do banco, papel de serviço) fica NULA e a
-- trilha registra "sistema". A trilha leva também o papel de quem devolveu (B1).
create or replace function app.relatorio_apos_devolucao() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare a public.dfp_relatorio_assinaturas; v_por text := app.servidor_id_atual(); v_papel text;
begin
  select s.role into v_papel from public.dfp_servidores s where s.id = v_por;
  update public.dfp_relatorio_assinaturas x set situacao = 'substituida', substituida_em = now(), substituida_motivo = 'devolucao_chefia',
         substituida_por = v_por
   where x.demanda_id = new.id and x.situacao = 'valida'
  returning * into a;
  if a.id is null then return null; end if;
  update public.dfp_relatorio_pedidos r set situacao = 'cancelado', decidido_em = now(), decidido_por = v_por,
         decidido_papel = 'devolucao', motivo_decisao = 'Ficha devolvida pela chefia ("Não Validada"): destravada para correção sem precisar do pedido.'
   where r.demanda_id = new.id and r.situacao = 'pendente';
  perform app.auditar('RELATORIO_DESTRAVADO_DEVOLUCAO', 'demanda', new.id,
    jsonb_build_object('assinatura_id', a.id, 'versao', a.versao, 'codigo', a.codigo, 'por', coalesce(v_por, 'sistema'),
                       'papel', coalesce(v_papel, 'sistema'), 'parecer', left(coalesce(new.payload->>'validacaoParecer', ''), 300)), new.tenant_id);
  return null;
end $$;

do $$ begin
  if not exists (select 1 from pg_trigger t where t.tgrelid = 'public.dfp_demandas'::regclass and t.tgname = 'dfp_demandas_zz_trava_assinatura'
                    and t.tgtype & 4 = 4) then
    drop trigger if exists dfp_demandas_zz_trava_assinatura on public.dfp_demandas;
    create trigger dfp_demandas_zz_trava_assinatura before insert or update or delete on public.dfp_demandas
      for each row execute function app.relatorio_trava();
  end if;
  if not exists (select 1 from pg_trigger t where t.tgrelid = 'public.dfp_demandas'::regclass and t.tgname = 'dfp_demandas_zz_assinatura_ajustes') then
    create trigger dfp_demandas_zz_assinatura_ajustes before insert or update on public.dfp_demandas
      for each row execute function app.relatorio_ajustes();
  end if;
  if not exists (select 1 from pg_trigger t where t.tgrelid = 'public.dfp_demandas'::regclass and t.tgname = 'dfp_demandas_zz_assinatura_devolucao') then
    create trigger dfp_demandas_zz_assinatura_devolucao after update of validacao_status on public.dfp_demandas
      for each row when (new.validacao_status = 'Não Validada' and old.validacao_status is distinct from 'Não Validada')
      execute function app.relatorio_apos_devolucao();
  end if;
end $$;

-- ---------------------------------------------------------------------------------------------- 5. RPCs da senha de assinatura
-- Criar ou trocar (A1 da revisão de segurança 1):
--   CRIAR (não tem senha, ou foi zerada): p = {senha_login, nova_senha, confirmacao?, contexto?} — confere a senha de LOGIN; a senha
--     nasce AGUARDANDO LIBERAÇÃO (só assina depois que a chefia imediata, a direção ou a administração a libera) e a criação avisa o
--     próprio servidor e quem pode liberar (dfp_notificacoes).
--   TROCAR (já tem senha): p = {senha_atual, nova_senha, confirmacao?, contexto?} — confere a senha de ASSINATURA atual (não a de
--     login), com os mesmos limites da assinatura (erros seguidos, por minuto, em 24 h; pode bloquear). Mantém a liberação.
-- → {status:'ok', acao:'criada'|'trocada', bloqueada, aguardando_liberacao} |
--   {status:'recusado', codigo: SENHA_LOGIN_INCORRETA|SENHA_LOGIN_INDISPONIVEL|SENHA_INCORRETA|SENHA_BLOQUEADA|AGUARDE, mensagem, ...}
-- Erros: DFP_ENTRADA_INVALIDA, DFP_SENHA_FRACA, DFP_SENHA_CONFIRMACAO, DFP_SENHA_ATUAL (trocar sem a senha atual de 6 dígitos)
create or replace function public.dfp_assinatura_definir_senha(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_nova text; v_atual text; v_r jsonb; s app.assinatura_senhas;
        v_criada boolean; v_em timestamptz; v_dest text;
begin
  if p is null or jsonb_typeof(p) <> 'object' then
    raise exception 'DFP: dados inválidos' using errcode = '22023', hint = 'DFP_ENTRADA_INVALIDA';
  end if;
  v_nova := p->>'nova_senha';
  if coalesce(v_nova, '') !~ '^[0-9]{6}$' then
    raise exception 'DFP: a senha de assinatura tem exatamente 6 dígitos (só números).' using errcode = '22023', hint = 'DFP_SENHA_FRACA';
  end if;
  if p ? 'confirmacao' and (p->>'confirmacao') is distinct from v_nova then
    raise exception 'DFP: as duas senhas de assinatura digitadas não conferem.' using errcode = '22023', hint = 'DFP_SENHA_CONFIRMACAO';
  end if;
  if app.assinatura_pin_trivial(v_nova, v_me.matricula) then
    raise exception 'DFP: senha de assinatura fácil demais — evite números repetidos, sequências (123456), padrões e a sua matrícula.'
      using errcode = '22023', hint = 'DFP_SENHA_FRACA';
  end if;
  perform pg_advisory_xact_lock(hashtext('dfp_assinatura_senha:' || v_me.id));
  select * into s from app.assinatura_senhas x where x.servidor_id = v_me.id;
  v_criada := s.servidor_id is null or s.resumo is null;
  if v_criada then
    v_r := app.assinatura_conferir_login(v_me, p->>'senha_login');
  else
    -- TROCAR: a senha de assinatura ATUAL (a senha de login não basta: quem tem a sessão troca a de login no Auth)
    v_atual := p->>'senha_atual';
    if coalesce(v_atual, '') !~ '^[0-9]{6}$' then
      raise exception 'DFP: para trocar a senha de assinatura, digite a senha de assinatura ATUAL (6 dígitos). Se você a esqueceu, peça à administração para zerá-la e crie outra.'
        using errcode = '22023', hint = 'DFP_SENHA_ATUAL';
    end if;
    v_r := app.assinatura_conferir(v_me, v_atual, 'troca');
  end if;
  if v_r->>'status' <> 'ok' then return v_r; end if;
  select * into s from app.assinatura_senhas x where x.servidor_id = v_me.id for update;
  v_em := clock_timestamp();   -- (não now(): zerar e criar de novo na mesma transação gera outro aviso, com outra chave)
  insert into app.assinatura_senhas as x (servidor_id, tenant_id, resumo, criada_em)
  values (v_me.id, v_me.tenant_id, extensions.crypt(app.assinatura_pin_material(v_me.id, v_nova), extensions.gen_salt('bf', 12)), v_em)
  on conflict (servidor_id) do update set
    resumo = excluded.resumo,
    criada_em = case when x.resumo is null then v_em else x.criada_em end,
    trocada_em = case when x.resumo is null then x.trocada_em else v_em end,
    -- criar (inclusive depois de zerada) → aguardando liberação; trocar → mantém a liberação
    liberada_em = case when x.resumo is null then null else x.liberada_em end,
    liberada_por = case when x.resumo is null then null else x.liberada_por end,
    erros_seguidos = case when x.bloqueada_em is null then 0 else x.erros_seguidos end;   -- não desbloqueia
  select * into s from app.assinatura_senhas x where x.servidor_id = v_me.id;
  perform app.auditar(case when v_criada then 'ASSINATURA_SENHA_CRIADA' else 'ASSINATURA_SENHA_TROCADA' end, 'assinatura_senha', v_me.id,
    jsonb_build_object('apos_zeramento', v_criada and s.zerada_em is not null, 'bloqueada', s.bloqueada_em is not null,
                       'confirmacao', case when v_criada then 'senha_login' else 'senha_assinatura_atual' end,
                       'aguardando_liberacao', s.liberada_em is null,
                       'liberadores', case when v_criada then to_jsonb(app.assinatura_liberadores(v_me)) end),
    v_me.tenant_id, 'app', app.relatorio_contexto(p->'contexto'));
  if v_criada then
    -- avisos: o próprio servidor (se não foi ele, procura a chefia) e quem pode liberar
    perform app.assinatura_notificar(v_me, v_me.id, 'ASSINATURA_SENHA_CRIADA',
      'ASSINATURA_SENHA_CRIADA:' || v_me.id || ':' || to_char(v_em at time zone 'UTC', 'YYYYMMDDHH24MISSUS'),
      'Senha de assinatura criada — aguarda liberação',
      'Sua senha de assinatura do relatório foi criada em ' || to_char(v_em at time zone app.fuso(v_me.tenant_id), 'DD/MM/YYYY HH24:MI')
      || ' e aguarda a liberação da sua chefia, que vai confirmar com você que foi você quem a criou. Se NÃO foi você, avise a chefia agora.');
    foreach v_dest in array app.assinatura_liberadores(v_me) loop
      perform app.assinatura_notificar(v_me, v_dest, 'ASSINATURA_SENHA_LIBERAR',
        'ASSINATURA_SENHA_LIBERAR:' || v_me.id || ':' || to_char(v_em at time zone 'UTC', 'YYYYMMDDHH24MISSUS') || ':' || v_dest,
        'Liberar senha de assinatura: ' || v_me.nome,
        v_me.nome || ' (matrícula ' || coalesce(nullif(btrim(v_me.matricula), ''), 'sem matrícula') || ') criou a senha de assinatura do relatório em '
        || to_char(v_em at time zone app.fuso(v_me.tenant_id), 'DD/MM/YYYY HH24:MI')
        || '. Confirme com o servidor, pessoalmente ou por telefone, que foi ele quem a criou e libere em Assinaturas da equipe.');
    end loop;
  end if;
  return jsonb_build_object('status', 'ok', 'acao', case when v_criada then 'criada' else 'trocada' end,
                            'bloqueada', s.bloqueada_em is not null, 'aguardando_liberacao', s.liberada_em is null);
end $$;

-- situação da MINHA senha de assinatura (nunca o resumo)
create or replace function public.dfp_assinatura_minha_senha() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); s app.assinatura_senhas;
begin
  select * into s from app.assinatura_senhas x where x.servidor_id = v_me.id;
  return jsonb_build_object('criada', s.resumo is not null, 'bloqueada', s.bloqueada_em is not null, 'bloqueada_em', s.bloqueada_em,
    'erros_seguidos', coalesce(s.erros_seguidos, 0), 'tentativas_restantes', case when s.bloqueada_em is not null then 0 else 5 - coalesce(s.erros_seguidos, 0) end,
    'criada_em', s.criada_em, 'trocada_em', s.trocada_em, 'zerada_em', s.zerada_em, 'ultimo_uso_em', s.ultimo_uso_em,
    'aguardando_liberacao', s.resumo is not null and s.liberada_em is null, 'liberada_em', s.liberada_em,
    'liberada_por_nome', (select x.nome from public.dfp_servidores x where x.id = s.liberada_por),
    'liberadores', case when s.resumo is not null and s.liberada_em is null then coalesce((
        select jsonb_agg(jsonb_build_object('id', c.id, 'nome', c.nome, 'papel', c.role) order by c.role, c.nome)
          from public.dfp_servidores c where c.id = any (app.assinatura_liberadores(v_me))), '[]'::jsonb) end,
    'declaracao', app.relatorio_declaracao(v_me), 'matricula_cadastrada', coalesce(btrim(v_me.matricula), '') <> '');
end $$;

-- liberação da senha criada (A1): p = {servidor_id, motivo} — quem pode desbloquear (chefia imediata, direção, administração);
-- nunca a própria. A chefia confirma com o servidor, pessoalmente ou por telefone, que foi ele quem criou a senha.
create or replace function public.dfp_assinatura_liberar_senha(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_alvo public.dfp_servidores; s app.assinatura_senhas;
        v_mot text := regexp_replace(btrim(coalesce(p->>'motivo', '')), '\s+', ' ', 'g');
begin
  if p is null or jsonb_typeof(p) <> 'object' then raise exception 'DFP: dados inválidos' using errcode = '22023', hint = 'DFP_ENTRADA_INVALIDA'; end if;
  select * into v_alvo from public.dfp_servidores x where x.id = p->>'servidor_id' and x.tenant_id = v_me.tenant_id;
  if v_alvo.id is null then raise exception 'DFP: servidor não encontrado' using errcode = '22023', hint = 'DFP_SERVIDOR_NAO_ENCONTRADO'; end if;
  if not app.assinatura_pode_gerir(v_me, v_alvo) then
    raise exception 'DFP: quem libera a senha de assinatura é a chefia imediata do servidor, a direção ou a administração (ninguém libera a própria).'
      using errcode = '42501', hint = 'DFP_SEM_PERMISSAO';
  end if;
  if length(v_mot) < 10 then
    raise exception 'DFP: informe como confirmou com o servidor que foi ele quem criou a senha (mínimo 10 caracteres)' using errcode = '22023', hint = 'DFP_MOTIVO';
  end if;
  perform pg_advisory_xact_lock(hashtext('dfp_assinatura_senha:' || v_alvo.id));
  select * into s from app.assinatura_senhas x where x.servidor_id = v_alvo.id for update;
  if s.resumo is null then
    return jsonb_build_object('status', 'ok', 'liberada', false, 'mensagem', 'Este servidor não tem senha de assinatura criada.');
  end if;
  if s.liberada_em is not null then
    return jsonb_build_object('status', 'ok', 'liberada', false, 'mensagem', 'A senha de assinatura deste servidor já está liberada.');
  end if;
  update app.assinatura_senhas x set liberada_em = now(), liberada_por = v_me.id where x.servidor_id = v_alvo.id;
  perform app.auditar('ASSINATURA_SENHA_LIBERADA', 'assinatura_senha', v_alvo.id,
    jsonb_build_object('motivo', left(v_mot, 300), 'por', v_me.id, 'papel', v_me.role, 'criada_em', s.criada_em, 'bloqueada', s.bloqueada_em is not null),
    v_me.tenant_id);
  perform app.assinatura_notificar(v_alvo, v_alvo.id, 'ASSINATURA_SENHA_LIBERADA',
    'ASSINATURA_SENHA_LIBERADA:' || v_alvo.id || ':' || to_char(s.criada_em at time zone 'UTC', 'YYYYMMDDHH24MISSUS'),
    'Senha de assinatura liberada',
    'Sua senha de assinatura do relatório foi liberada por ' || v_me.nome || '. Você já pode assinar.');
  return jsonb_build_object('status', 'ok', 'liberada', true);
end $$;

-- desbloqueio: p = {servidor_id, motivo} — chefia imediata, direção ou administração; nunca a própria
create or replace function public.dfp_assinatura_desbloquear_senha(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_alvo public.dfp_servidores; s app.assinatura_senhas;
        v_mot text := regexp_replace(btrim(coalesce(p->>'motivo', '')), '\s+', ' ', 'g');
begin
  select * into v_alvo from public.dfp_servidores x where x.id = p->>'servidor_id' and x.tenant_id = v_me.tenant_id;
  if v_alvo.id is null then raise exception 'DFP: servidor não encontrado' using errcode = '22023', hint = 'DFP_SERVIDOR_NAO_ENCONTRADO'; end if;
  if not app.assinatura_pode_gerir(v_me, v_alvo) then
    raise exception 'DFP: quem desbloqueia a assinatura é a chefia imediata do servidor, a direção ou a administração (ninguém desbloqueia a própria).'
      using errcode = '42501', hint = 'DFP_SEM_PERMISSAO';
  end if;
  if length(v_mot) < 10 then raise exception 'DFP: informe o motivo do desbloqueio (mínimo 10 caracteres)' using errcode = '22023', hint = 'DFP_MOTIVO'; end if;
  perform pg_advisory_xact_lock(hashtext('dfp_assinatura_senha:' || v_alvo.id));
  select * into s from app.assinatura_senhas x where x.servidor_id = v_alvo.id for update;
  if s.bloqueada_em is null then return jsonb_build_object('status', 'ok', 'desbloqueada', false, 'mensagem', 'A assinatura deste servidor não está bloqueada.'); end if;
  update app.assinatura_senhas x set bloqueada_em = null, erros_seguidos = 0, desbloqueada_em = now(), desbloqueada_por = v_me.id
   where x.servidor_id = v_alvo.id;
  perform app.auditar('ASSINATURA_SENHA_DESBLOQUEADA', 'assinatura_senha', v_alvo.id,
    jsonb_build_object('motivo', left(v_mot, 300), 'por', v_me.id, 'papel', v_me.role, 'bloqueada_em', s.bloqueada_em), v_me.tenant_id);
  return jsonb_build_object('status', 'ok', 'desbloqueada', true);
end $$;

-- zerar (administração): p = {servidor_id, motivo} — invalida a senha do outro na hora e zera a liberação; ele cria outra (com a
-- senha de login), que volta a aguardar liberação
create or replace function public.dfp_assinatura_zerar_senha(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_alvo public.dfp_servidores; s app.assinatura_senhas;
        v_mot text := regexp_replace(btrim(coalesce(p->>'motivo', '')), '\s+', ' ', 'g');
begin
  if v_me.role <> 'admin' then
    raise exception 'DFP: só a administração zera a senha de assinatura de outro servidor' using errcode = '42501', hint = 'DFP_SEM_PERMISSAO';
  end if;
  select * into v_alvo from public.dfp_servidores x where x.id = p->>'servidor_id' and x.tenant_id = v_me.tenant_id;
  if v_alvo.id is null then raise exception 'DFP: servidor não encontrado' using errcode = '22023', hint = 'DFP_SERVIDOR_NAO_ENCONTRADO'; end if;
  if v_alvo.id = v_me.id then
    raise exception 'DFP: para a sua própria senha use "Trocar senha de assinatura" (com a senha de assinatura atual)' using errcode = '42501', hint = 'DFP_SEM_PERMISSAO';
  end if;
  if length(v_mot) < 10 then raise exception 'DFP: informe o motivo (mínimo 10 caracteres)' using errcode = '22023', hint = 'DFP_MOTIVO'; end if;
  perform pg_advisory_xact_lock(hashtext('dfp_assinatura_senha:' || v_alvo.id));
  select * into s from app.assinatura_senhas x where x.servidor_id = v_alvo.id for update;
  if s.resumo is null then return jsonb_build_object('status', 'ok', 'zerada', false, 'mensagem', 'Este servidor não tem senha de assinatura.'); end if;
  update app.assinatura_senhas x set resumo = null, zerada_em = now(), zerada_por = v_me.id, liberada_em = null, liberada_por = null
   where x.servidor_id = v_alvo.id;
  perform app.auditar('ASSINATURA_SENHA_ZERADA', 'assinatura_senha', v_alvo.id,
    jsonb_build_object('motivo', left(v_mot, 300), 'por', v_me.id, 'bloqueada', s.bloqueada_em is not null,
                       'estava_liberada', s.liberada_em is not null), v_me.tenant_id);
  return jsonb_build_object('status', 'ok', 'zerada', true);
end $$;

-- 2.14.4 (2ª revisão de segurança, item 2): de onde veio a criação da senha que aguarda liberação. O aviso ASSINATURA_SENHA_CRIADA
-- vai para a própria conta (quem criou com a sessão alheia também o lê); a chefia confirma por telefone com dados concretos: o
-- aparelho (identificador do app e navegador, da trilha), a hora exata e desde quando esse aparelho é usado pelo servidor (se é).
-- Só para a chefia (as duas RPCs que chamam esta já conferem o papel); nunca coordenada.
create or replace function app.assinatura_criacao_aparelho(p_tenant text, p_servidor text, p_criada timestamptz) returns jsonb
language sql stable security definer set search_path = ''
as $$
  select case when a.id is null then null else jsonb_strip_nulls(jsonb_build_object(
      'criada_em', a.ocorrido_em, 'dispositivo_id', a.dispositivo_id, 'user_agent', a.user_agent,
      'aparelho_conhecido', case when a.dispositivo_id is null then null else u.desde is not null end,
      'aparelho_usado_desde', u.desde)) end
    from (select null::bigint as id) z
    left join lateral (
      select x.id, x.ocorrido_em, x.dispositivo_id, x.user_agent from public.dfp_auditoria x
       where x.tenant_id = p_tenant and x.entidade_tipo = 'assinatura_senha' and x.entidade_id = p_servidor
         and x.acao = 'ASSINATURA_SENHA_CRIADA' and x.servidor_id = p_servidor
         and (p_criada is null or x.ocorrido_em >= p_criada - interval '10 seconds')
       order by x.ocorrido_em desc, x.id desc limit 1) a on true
    -- primeiro uso ANTERIOR desse aparelho pelo servidor (o próprio registro da criação não conta)
    left join lateral (
      select min(o.ocorrido_em) as desde from public.dfp_auditoria o
       where a.dispositivo_id is not null and o.tenant_id = p_tenant and o.servidor_id = p_servidor
         and o.dispositivo_id = a.dispositivo_id and o.id <> a.id and o.ocorrido_em < a.ocorrido_em) u on true
$$;

-- para a chefia/administração: servidores cuja senha de assinatura ela pode desbloquear e liberar (e o admin, zerar).
-- Bloqueadas primeiro, depois as que aguardam liberação.
create or replace function public.dfp_assinatura_senhas_equipe() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor();
begin
  if v_me.role not in ('coordenador', 'diretor', 'admin') then
    raise exception 'DFP: consulta da chefia' using errcode = '42501', hint = 'DFP_SEM_PERMISSAO';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('servidor_id', s.id, 'nome', s.nome, 'matricula', s.matricula, 'coord', s.coord, 'papel', s.role,
      'senha_criada', x.resumo is not null, 'bloqueada', x.bloqueada_em is not null, 'bloqueada_em', x.bloqueada_em,
      'erros_seguidos', coalesce(x.erros_seguidos, 0), 'zerada_em', x.zerada_em, 'pode_zerar', v_me.role = 'admin',
      'criada_em', x.criada_em, 'aguardando_liberacao', x.resumo is not null and x.liberada_em is null, 'liberada_em', x.liberada_em,
      'pode_liberar', x.resumo is not null and x.liberada_em is null,
      'criacao', case when x.resumo is not null and x.liberada_em is null then app.assinatura_criacao_aparelho(s.tenant_id, s.id, x.criada_em) end)
      order by (x.bloqueada_em is null), not (x.resumo is not null and x.liberada_em is null), s.nome)
    from public.dfp_servidores s left join app.assinatura_senhas x on x.servidor_id = s.id
   where s.tenant_id = v_me.tenant_id and s.ativo and not s.sandbox and app.assinatura_pode_gerir(v_me, s)), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------------------------------------- 6. RPCs da assinatura
-- Assinar: p = {demanda_id, senha, confirmo: true, declaracao, conteudo_sha256?, versao_ficha?, chave_idempotencia?, contexto?}
--   (conteudo_sha256 e/ou versao_ficha obrigatório: o que o fiscal viu)
-- → {status:'ok', repetida, assinatura:{...}} | {status:'recusado', codigo: SENHA_INCORRETA|SENHA_BLOQUEADA|SENHA_NAO_CRIADA|
--   SENHA_AGUARDANDO_LIBERACAO|AGUARDE, ...}
-- Erros (exceção com dica): DFP_FICHA_NAO_ENCONTRADA, DFP_JA_ASSINADA, DFP_<impedimento>, DFP_CONFERENCIA_AUSENTE,
--   DFP_FICHA_ALTERADA (detalhe: {versao_ficha, conteudo_sha256} do servidor), DFP_DECLARACAO, DFP_CHAVE_REUSADA, DFP_ENTRADA_INVALIDA,
--   DFP_ASSINATURA_SUBSTITUIDA (a mesma chave de uma assinatura que já foi substituída — B3)
create or replace function public.dfp_relatorio_assinar(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_me public.dfp_servidores := app.exigir_servidor();
  v_id text; v_chave text; d public.dfp_demandas; a public.dfp_relatorio_assinaturas; v_conteudo jsonb; v_hash text;
  v_imp text; v_r jsonb; v_cod text; v_hash_cli text; v_versao_cli text;
begin
  if p is null or jsonb_typeof(p) <> 'object' then
    raise exception 'DFP: dados inválidos' using errcode = '22023', hint = 'DFP_ENTRADA_INVALIDA';
  end if;
  v_id := nullif(btrim(coalesce(p->>'demanda_id', '')), '');
  v_chave := nullif(btrim(coalesce(p->>'chave_idempotencia', '')), '');
  if v_id is null or length(v_id) > 120 or (v_chave is not null and v_chave !~ '^[A-Za-z0-9_.:-]{8,80}$') then
    raise exception 'DFP: dados inválidos (ficha ou chave de idempotência)' using errcode = '22023', hint = 'DFP_ENTRADA_INVALIDA';
  end if;
  -- a ficha fica presa até o fim: gravações e outras assinaturas da mesma ficha esperam (toque duplo não gera duas)
  select * into d from public.dfp_demandas x where x.id = v_id and x.tenant_id = v_me.tenant_id for update;
  if d.id is null or not app.relatorio_ve_ficha(v_me, d) then
    raise exception 'DFP: ficha não encontrada' using errcode = '22023', hint = 'DFP_FICHA_NAO_ENCONTRADA';
  end if;
  -- idempotência (antes da senha: repetir não gasta tentativa)
  if v_chave is not null then
    select * into a from public.dfp_relatorio_assinaturas x where x.servidor_id = v_me.id and x.chave_idempotencia = v_chave;
    if a.id is not null then
      if a.demanda_id <> d.id then
        raise exception 'DFP: chave de idempotência já usada em outra assinatura' using errcode = '22023', hint = 'DFP_CHAVE_REUSADA';
      end if;
      -- B3: a assinatura desta chave foi substituída depois (devolução ou alteração autorizada): não é "ok"
      if a.situacao <> 'valida' then
        raise exception 'DFP: esta assinatura (versão %, código %) já foi substituída — a ficha foi destravada depois dela. Atualize a ficha, confira e assine de novo.',
          a.versao, a.codigo using errcode = '22023', hint = 'DFP_ASSINATURA_SUBSTITUIDA',
          detail = jsonb_build_object('assinatura_id', a.id, 'versao', a.versao, 'codigo', a.codigo, 'substituida_motivo', a.substituida_motivo)::text;
      end if;
      return jsonb_build_object('status', 'ok', 'repetida', true, 'assinatura', app.relatorio_assinatura_json(a));
    end if;
  end if;
  v_conteudo := app.relatorio_conteudo(d);
  v_hash := app.sha256_hex(app.json_canonico(v_conteudo));
  select * into a from public.dfp_relatorio_assinaturas x where x.demanda_id = d.id and x.situacao = 'valida';
  if a.id is not null then
    if a.servidor_id = v_me.id and a.conteudo_sha256 = v_hash then
      return jsonb_build_object('status', 'ok', 'repetida', true, 'assinatura', app.relatorio_assinatura_json(a));
    end if;
    raise exception 'DFP: o relatório desta ficha já está assinado (versão %, código %).', a.versao, a.codigo using errcode = '22023', hint = 'DFP_JA_ASSINADA';
  end if;
  v_imp := app.relatorio_impedimento(v_me, d);
  if v_imp is not null then
    raise exception '%', app.relatorio_mensagem(v_imp)
      using errcode = case when v_imp = 'NAO_E_O_FISCAL' then '42501' else '22023' end, hint = 'DFP_' || v_imp;
  end if;
  -- o que o fiscal viu é o que está gravado?
  v_hash_cli := lower(nullif(btrim(coalesce(p->>'conteudo_sha256', '')), ''));
  v_versao_cli := nullif(btrim(coalesce(p->>'versao_ficha', '')), '');
  if v_hash_cli is null and v_versao_cli is null then
    raise exception 'DFP: informe o resumo do conteúdo ou a versão da ficha que você conferiu' using errcode = '22023', hint = 'DFP_CONFERENCIA_AUSENTE';
  end if;
  if (v_hash_cli is not null and v_hash_cli is distinct from v_hash) or (v_versao_cli is not null and v_versao_cli is distinct from d.versao::text) then
    raise exception 'DFP: a ficha gravada no servidor está diferente da que você conferiu — sincronize, confira o resumo de novo e assine.'
      using errcode = '22023', hint = 'DFP_FICHA_ALTERADA',
            detail = jsonb_build_object('versao_ficha', d.versao, 'conteudo_sha256', v_hash)::text;
  end if;
  if (p->'confirmo') is distinct from 'true'::jsonb
     or regexp_replace(btrim(coalesce(p->>'declaracao', '')), '\s+', ' ', 'g') <> app.relatorio_declaracao(v_me) then
    raise exception 'DFP: marque a confirmação "%" para assinar', app.relatorio_declaracao(v_me) using errcode = '22023', hint = 'DFP_DECLARACAO';
  end if;
  -- senha de assinatura (por último: nada acima gasta tentativa)
  v_r := app.assinatura_conferir(v_me, p->>'senha');
  if v_r->>'status' <> 'ok' then return v_r; end if;
  loop
    v_cod := app.relatorio_novo_codigo();
    exit when not exists (select 1 from public.dfp_relatorio_assinaturas x where x.codigo = v_cod);
  end loop;
  a := null;
  a.id := gen_random_uuid();
  a.tenant_id := d.tenant_id; a.demanda_id := d.id; a.servidor_id := v_me.id;
  a.versao := (select coalesce(max(x.versao), 0) + 1 from public.dfp_relatorio_assinaturas x where x.demanda_id = d.id);
  a.servidor_nome := regexp_replace(btrim(v_me.nome), '\s+', ' ', 'g');
  a.servidor_matricula := regexp_replace(btrim(v_me.matricula), '\s+', ' ', 'g');
  a.declaracao := app.relatorio_declaracao(v_me);
  a.assinado_em := now();
  a.ficha_versao := d.versao; a.numero_ficha := d.numero_ficha;
  a.conteudo := v_conteudo; a.conteudo_sha256 := v_hash; a.codigo := v_cod; a.chave_idempotencia := v_chave;
  a.situacao := 'valida';
  a.registro_sha256 := app.sha256_hex(app.json_canonico(jsonb_build_object(
    'id', a.id, 'municipio', a.tenant_id, 'ficha_id', a.demanda_id, 'versao', a.versao, 'servidor_id', a.servidor_id,
    'servidor_nome', a.servidor_nome, 'servidor_matricula', a.servidor_matricula, 'declaracao', a.declaracao,
    'assinado_em', to_char(a.assinado_em at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'), 'ficha_versao', a.ficha_versao,
    'numero_ficha', a.numero_ficha, 'conteudo_sha256', a.conteudo_sha256, 'codigo', a.codigo)));
  insert into public.dfp_relatorio_assinaturas (id, tenant_id, demanda_id, versao, servidor_id, servidor_nome, servidor_matricula, declaracao,
    assinado_em, ficha_versao, numero_ficha, conteudo, conteudo_sha256, codigo, registro_sha256, chave_idempotencia, situacao)
  values (a.id, a.tenant_id, a.demanda_id, a.versao, a.servidor_id, a.servidor_nome, a.servidor_matricula, a.declaracao,
    a.assinado_em, a.ficha_versao, a.numero_ficha, a.conteudo, a.conteudo_sha256, a.codigo, a.registro_sha256, a.chave_idempotencia, a.situacao)
  returning * into a;
  perform app.auditar('RELATORIO_ASSINADO', 'demanda', d.id,
    jsonb_build_object('assinatura_id', a.id, 'versao', a.versao, 'codigo', a.codigo, 'conteudo_sha256', a.conteudo_sha256,
                       'registro_sha256', a.registro_sha256, 'ficha_versao', a.ficha_versao, 'numero_ficha', a.numero_ficha),
    d.tenant_id, 'app', app.relatorio_contexto(p->'contexto'));
  return jsonb_build_object('status', 'ok', 'repetida', false, 'assinatura', app.relatorio_assinatura_json(a));
end $$;

-- Registro do SHA-256 do PDF gerado (o PDF leva o bloco com o código, então o resumo vem depois): p = {assinatura_id | codigo,
-- pdf_sha256, pdf_path} — uma vez por assinatura, só por quem assinou, só com a assinatura VÁLIDA e com o arquivo JÁ ENVIADO (B2
-- da revisão de segurança 1): o objeto existe em storage.objects (balde dfp-documentos, name = pdf_path, dentro de
-- <município>/despachos/<ficha>/) e o dono (owner_id, como nas demais conferências de PDF do esquema-base) é o usuário da sessão.
-- Repetir com o MESMO resumo é aceito (repetida), mesmo que a assinatura tenha sido substituída depois.
create or replace function public.dfp_relatorio_registrar_pdf(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); a public.dfp_relatorio_assinaturas; v_pdf text; v_path text; v_pref text; v_uuid uuid;
        v_dono text;
begin
  if p is null or jsonb_typeof(p) <> 'object' then raise exception 'DFP: dados inválidos' using errcode = '22023', hint = 'DFP_ENTRADA_INVALIDA'; end if;
  if coalesce(p->>'assinatura_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then v_uuid := (p->>'assinatura_id')::uuid; end if;
  select * into a from public.dfp_relatorio_assinaturas x
   where x.tenant_id = v_me.tenant_id
     and (x.id = v_uuid or (v_uuid is null and x.codigo = upper(btrim(coalesce(p->>'codigo', '')))))
   for update;
  if a.id is null then raise exception 'DFP: assinatura não encontrada' using errcode = '22023', hint = 'DFP_ASSINATURA_NAO_ENCONTRADA'; end if;
  if a.servidor_id <> v_me.id then
    raise exception 'DFP: só quem assinou registra o PDF do relatório' using errcode = '42501', hint = 'DFP_SEM_PERMISSAO';
  end if;
  v_pdf := lower(btrim(coalesce(p->>'pdf_sha256', '')));
  if v_pdf !~ '^[0-9a-f]{64}$' then raise exception 'DFP: resumo SHA-256 do PDF inválido (64 caracteres hexadecimais)' using errcode = '22023', hint = 'DFP_ENTRADA_INVALIDA'; end if;
  if a.pdf_sha256 is not null then
    if a.pdf_sha256 = v_pdf then return jsonb_build_object('status', 'ok', 'repetida', true, 'assinatura', app.relatorio_assinatura_json(a)); end if;
    raise exception 'DFP: o PDF desta assinatura já foi registrado (o registro é feito uma única vez)' using errcode = '22023', hint = 'DFP_PDF_JA_REGISTRADO';
  end if;
  if a.situacao <> 'valida' then
    raise exception 'DFP: esta assinatura (versão %, código %) já foi substituída — o PDF é registrado só para a assinatura válida.', a.versao, a.codigo
      using errcode = '22023', hint = 'DFP_ASSINATURA_SUBSTITUIDA';
  end if;
  v_path := nullif(btrim(coalesce(p->>'pdf_path', '')), '');
  v_pref := a.tenant_id || '/despachos/' || a.demanda_id || '/';
  if v_path is null or left(v_path, length(v_pref)) <> v_pref or substr(v_path, length(v_pref) + 1) !~ '^[A-Za-z0-9_.-]{1,120}$' then
    raise exception 'DFP: informe o caminho do PDF enviado, dentro da pasta do relatório desta ficha (%)', v_pref using errcode = '22023', hint = 'DFP_ENTRADA_INVALIDA';
  end if;
  select o.owner_id into v_dono from storage.objects o where o.bucket_id = 'dfp-documentos' and o.name = v_path;
  if v_dono is null or v_dono is distinct from auth.uid()::text then
    raise exception 'DFP: o PDF não foi encontrado no armazenamento (ou foi enviado por outro usuário) — envie o arquivo e registre de novo.'
      using errcode = '22023', hint = 'DFP_PDF_NAO_ENCONTRADO';
  end if;
  update public.dfp_relatorio_assinaturas x set pdf_sha256 = v_pdf, pdf_path = v_path, pdf_registrado_em = now() where x.id = a.id
  returning * into a;
  perform app.auditar('RELATORIO_PDF_REGISTRADO', 'demanda', a.demanda_id,
    jsonb_build_object('assinatura_id', a.id, 'versao', a.versao, 'codigo', a.codigo, 'pdf_sha256', v_pdf, 'pdf_path', v_path), a.tenant_id);
  return jsonb_build_object('status', 'ok', 'repetida', false, 'assinatura', app.relatorio_assinatura_json(a));
end $$;

-- ---------------------------------------------------------------------------------------------- 7. Pedido para alterar
-- p = {demanda_id, justificativa, contexto?} → {status:'ok', repetido, pedido, decisores:[{id, nome, papel}]}
create or replace function public.dfp_relatorio_pedir_alteracao(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); d public.dfp_demandas; a public.dfp_relatorio_assinaturas; r public.dfp_relatorio_pedidos;
        v_just text := regexp_replace(btrim(coalesce(p->>'justificativa', '')), '\s+', ' ', 'g');
begin
  if p is null or jsonb_typeof(p) <> 'object' then raise exception 'DFP: dados inválidos' using errcode = '22023', hint = 'DFP_ENTRADA_INVALIDA'; end if;
  select * into d from public.dfp_demandas x where x.id = p->>'demanda_id' and x.tenant_id = v_me.tenant_id for update;
  if d.id is null or not app.relatorio_ve_ficha(v_me, d) then
    raise exception 'DFP: ficha não encontrada' using errcode = '22023', hint = 'DFP_FICHA_NAO_ENCONTRADA';
  end if;
  select * into a from public.dfp_relatorio_assinaturas x where x.demanda_id = d.id and x.situacao = 'valida';
  if a.id is null then
    raise exception 'DFP: esta ficha não tem relatório assinado — ela não está travada' using errcode = '22023', hint = 'DFP_NAO_ASSINADA';
  end if;
  if d.fiscal_id is distinct from v_me.id then
    raise exception 'DFP: só o fiscal responsável pela ficha pede para alterar o relatório assinado' using errcode = '42501', hint = 'DFP_SEM_PERMISSAO';
  end if;
  if length(v_just) < 15 then
    raise exception 'DFP: escreva a justificativa do pedido (mínimo 15 caracteres)' using errcode = '22023', hint = 'DFP_JUSTIFICATIVA';
  end if;
  if length(v_just) > 1000 then
    raise exception 'DFP: justificativa longa demais (máximo 1000 caracteres)' using errcode = '22023', hint = 'DFP_JUSTIFICATIVA';
  end if;
  select * into r from public.dfp_relatorio_pedidos x where x.demanda_id = d.id and x.situacao = 'pendente';
  if r.id is not null then
    if r.solicitante_id = v_me.id and r.justificativa = v_just then
      return jsonb_build_object('status', 'ok', 'repetido', true, 'pedido', app.relatorio_pedido_json(r));
    end if;
    raise exception 'DFP: já existe um pedido de alteração pendente para esta ficha' using errcode = '22023', hint = 'DFP_PEDIDO_PENDENTE';
  end if;
  insert into public.dfp_relatorio_pedidos (tenant_id, demanda_id, assinatura_id, solicitante_id, justificativa)
  values (d.tenant_id, d.id, a.id, v_me.id, v_just) returning * into r;
  perform app.auditar('RELATORIO_ALTERACAO_PEDIDA', 'demanda', d.id,
    jsonb_build_object('pedido_id', r.id, 'assinatura_id', a.id, 'versao', a.versao, 'codigo', a.codigo, 'justificativa', left(v_just, 1000),
                       'decisores', to_jsonb(app.relatorio_decisores(v_me.id))),
    d.tenant_id, 'app', app.relatorio_contexto(p->'contexto'));
  return jsonb_build_object('status', 'ok', 'repetido', false, 'pedido', app.relatorio_pedido_json(r),
    'decisores', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'nome', s.nome, 'papel', s.role) order by s.nome)
                             from public.dfp_servidores s where s.id = any (app.relatorio_decisores(v_me.id))), '[]'::jsonb));
end $$;

-- p = {pedido_id} — o próprio solicitante desiste do pedido pendente
create or replace function public.dfp_relatorio_cancelar_pedido(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); r public.dfp_relatorio_pedidos; d public.dfp_demandas; v_id uuid;
begin
  if coalesce(p->>'pedido_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then v_id := (p->>'pedido_id')::uuid; end if;
  select * into r from public.dfp_relatorio_pedidos x where x.id = v_id and x.tenant_id = v_me.tenant_id;
  if r.id is null or r.solicitante_id <> v_me.id then
    raise exception 'DFP: pedido não encontrado' using errcode = '22023', hint = 'DFP_PEDIDO_NAO_ENCONTRADO';
  end if;
  select * into d from public.dfp_demandas x where x.id = r.demanda_id for update;
  select * into r from public.dfp_relatorio_pedidos x where x.id = r.id for update;
  if r.situacao <> 'pendente' then raise exception 'DFP: este pedido já foi encerrado (%)', r.situacao using errcode = '22023', hint = 'DFP_PEDIDO_DECIDIDO'; end if;
  update public.dfp_relatorio_pedidos x set situacao = 'cancelado', decidido_em = now(), decidido_por = v_me.id, decidido_papel = 'solicitante',
         motivo_decisao = 'Cancelado pelo próprio solicitante.'
   where x.id = r.id returning * into r;
  perform app.auditar('RELATORIO_ALTERACAO_CANCELADA', 'demanda', r.demanda_id, jsonb_build_object('pedido_id', r.id), r.tenant_id);
  return jsonb_build_object('status', 'ok', 'pedido', app.relatorio_pedido_json(r));
end $$;

-- p = {pedido_id, autorizar: true|false, motivo} — chefia imediata do solicitante (ou o nível seguinte, se ausente); nunca o próprio
create or replace function public.dfp_relatorio_decidir_pedido(p jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); r public.dfp_relatorio_pedidos; d public.dfp_demandas; a public.dfp_relatorio_assinaturas;
        v_id uuid; v_aut boolean; v_mot text := regexp_replace(btrim(coalesce(p->>'motivo', '')), '\s+', ' ', 'g'); v_reaberta boolean := false;
begin
  if p is null or jsonb_typeof(p) <> 'object' or jsonb_typeof(p->'autorizar') is distinct from 'boolean' then
    raise exception 'DFP: dados inválidos (pedido_id, autorizar: true/false, motivo)' using errcode = '22023', hint = 'DFP_ENTRADA_INVALIDA';
  end if;
  v_aut := (p->>'autorizar')::boolean;
  if coalesce(p->>'pedido_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then v_id := (p->>'pedido_id')::uuid; end if;
  select * into r from public.dfp_relatorio_pedidos x where x.id = v_id and x.tenant_id = v_me.tenant_id;
  if r.id is null then raise exception 'DFP: pedido não encontrado' using errcode = '22023', hint = 'DFP_PEDIDO_NAO_ENCONTRADO'; end if;
  -- ninguém decide o próprio pedido; decide a chefia imediata do solicitante (nível seguinte só na ausência dela)
  if r.solicitante_id = v_me.id or not (v_me.id = any (app.relatorio_decisores(r.solicitante_id))) then
    raise exception 'DFP: quem decide este pedido é a chefia imediata do fiscal (na ausência dela, a direção) — ninguém decide o próprio pedido.'
      using errcode = '42501', hint = 'DFP_SEM_PERMISSAO';
  end if;
  if length(v_mot) < 10 then
    raise exception 'DFP: informe o motivo da decisão (mínimo 10 caracteres)' using errcode = '22023', hint = 'DFP_MOTIVO';
  end if;
  select * into d from public.dfp_demandas x where x.id = r.demanda_id for update;
  select * into r from public.dfp_relatorio_pedidos x where x.id = r.id for update;
  if r.situacao <> 'pendente' then raise exception 'DFP: este pedido já foi encerrado (%)', r.situacao using errcode = '22023', hint = 'DFP_PEDIDO_DECIDIDO'; end if;
  if v_aut then
    select * into a from public.dfp_relatorio_assinaturas x where x.id = r.assinatura_id and x.situacao = 'valida' for update;
    if a.id is null then raise exception 'DFP: a assinatura deste pedido não está mais válida' using errcode = '22023', hint = 'DFP_PEDIDO_DECIDIDO'; end if;
    -- ficha validada: a autorização é a reabertura (o fiscal não edita ficha "Validada")
    if d.validacao_status = 'Validada' then
      update public.dfp_demandas x set validacao_status = 'Pendente',
             payload = coalesce(x.payload, '{}'::jsonb) || jsonb_build_object('validacaoStatus', 'Pendente')
       where x.id = d.id;
      v_reaberta := true;
    end if;
    update public.dfp_relatorio_assinaturas x set situacao = 'substituida', substituida_em = now(), substituida_motivo = 'alteracao_autorizada',
           substituida_por = v_me.id, substituida_pedido_id = r.id
     where x.id = a.id;
  end if;
  update public.dfp_relatorio_pedidos x set situacao = case when v_aut then 'autorizado' else 'recusado' end, decidido_por = v_me.id,
         decidido_papel = v_me.role, decidido_em = now(), motivo_decisao = left(v_mot, 1000)
   where x.id = r.id returning * into r;
  perform app.auditar(case when v_aut then 'RELATORIO_ALTERACAO_AUTORIZADA' else 'RELATORIO_ALTERACAO_RECUSADA' end, 'demanda', r.demanda_id,
    jsonb_build_object('pedido_id', r.id, 'assinatura_id', r.assinatura_id, 'solicitante', r.solicitante_id, 'motivo', left(v_mot, 1000),
                       'papel', v_me.role, 'validacao_reaberta', v_reaberta), r.tenant_id);
  if v_aut then
    perform app.auditar('RELATORIO_DESTRAVADO', 'demanda', r.demanda_id,
      jsonb_build_object('pedido_id', r.id, 'assinatura_id', a.id, 'versao_substituida', a.versao, 'codigo', a.codigo, 'por', v_me.id), r.tenant_id);
  end if;
  return jsonb_build_object('status', 'ok', 'pedido', app.relatorio_pedido_json(r), 'destravada', v_aut, 'validacao_reaberta', v_reaberta);
end $$;

-- ---------------------------------------------------------------------------------------------- 8. Consultas
-- 2.14.4 (2ª revisão de segurança, item 4): o que mudou na ficha desde a última versão ASSINADA (substituída por devolução ou
-- alteração autorizada). Depois de destravada, a chefia também pode editar; o fiscal vê, antes de assinar de novo, cada campo do
-- conteúdo assinado que mudou (antes → agora), e nas fotos/documentos quantos entraram e saíram. No máximo 60 campos, textos de até
-- 300 caracteres. Só para quem já vê a ficha (dfp_relatorio_situacao confere).
create or replace function app.relatorio_mudancas(p_antes jsonb, p_depois jsonb) returns jsonb
language sql immutable set search_path = ''
as $$
  with a as (select coalesce(p_antes->'conteudo', '{}'::jsonb) as c), b as (select coalesce(p_depois->'conteudo', '{}'::jsonb) as c),
  chaves as (select k from (select jsonb_object_keys(a.c) as k from a union select jsonb_object_keys(b.c) from b) x),
  dif as (
    select k, a.c->k as va, b.c->k as vb from chaves, a, b where (a.c->k) is distinct from (b.c->k))
  select coalesce(jsonb_agg(m order by m->>'campo'), '[]'::jsonb) from (
    select case
      when k in ('fotos', 'docsFiscais') then jsonb_build_object('campo', k, 'tipo', 'anexos',
        'entraram', (select count(*) from jsonb_array_elements(case when jsonb_typeof(vb) = 'array' then vb else '[]'::jsonb end) e
                      where not (case when jsonb_typeof(va) = 'array' then va else '[]'::jsonb end) @> jsonb_build_array(e)),
        'sairam', (select count(*) from jsonb_array_elements(case when jsonb_typeof(va) = 'array' then va else '[]'::jsonb end) e
                    where not (case when jsonb_typeof(vb) = 'array' then vb else '[]'::jsonb end) @> jsonb_build_array(e)))
      else jsonb_build_object('campo', k,
        'antes', case when va is null then null when jsonb_typeof(va) = 'string' then to_jsonb(left(va #>> '{}', 300)) else to_jsonb(left(va::text, 300)) end,
        'depois', case when vb is null then null when jsonb_typeof(vb) = 'string' then to_jsonb(left(vb #>> '{}', 300)) else to_jsonb(left(vb::text, 300)) end)
      end as m
    from dif order by k limit 60) z
$$;

-- Situação da assinatura da ficha (para a tela da ficha): quem não vê a ficha recebe "ficha não encontrada"
create or replace function public.dfp_relatorio_situacao(p_demanda_id text) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); d public.dfp_demandas; a public.dfp_relatorio_assinaturas; r public.dfp_relatorio_pedidos;
        s app.assinatura_senhas; v_hash text; v_imp text; v_hist boolean; v_dec text[];
begin
  select * into d from public.dfp_demandas x where x.id = p_demanda_id and x.tenant_id = v_me.tenant_id;
  if d.id is null or not app.relatorio_ve_ficha(v_me, d) then
    raise exception 'DFP: ficha não encontrada' using errcode = '22023', hint = 'DFP_FICHA_NAO_ENCONTRADA';
  end if;
  select * into a from public.dfp_relatorio_assinaturas x where x.demanda_id = d.id and x.situacao = 'valida';
  select * into r from public.dfp_relatorio_pedidos x where x.demanda_id = d.id and x.situacao = 'pendente';
  select * into s from app.assinatura_senhas x where x.servidor_id = v_me.id;
  v_hist := exists (select 1 from public.dfp_relatorio_assinaturas x where x.demanda_id = d.id);
  v_hash := app.relatorio_conteudo_sha256(d);
  v_imp := case when a.id is not null then 'JA_ASSINADA' else app.relatorio_impedimento(v_me, d) end;
  if r.id is not null then v_dec := app.relatorio_decisores(r.solicitante_id); end if;
  return jsonb_build_object(
    'demanda_id', d.id, 'numero_ficha', d.numero_ficha, 'versao_ficha', d.versao, 'status', d.status, 'validacao_status', d.validacao_status,
    'conteudo_sha256', v_hash, 'conteudo', app.relatorio_conteudo(d),
    'assinada', a.id is not null, 'travada', a.id is not null,
    'aguardando_nova_assinatura', a.id is null and v_hist,
    'mudancas_desde_assinada', case when a.id is null and v_hist then (
        select jsonb_build_object('versao', u.versao, 'assinado_em', u.assinado_em, 'motivo', u.substituida_motivo,
                                  'campos', app.relatorio_mudancas(u.conteudo, app.relatorio_conteudo(d)))
          from public.dfp_relatorio_assinaturas u where u.demanda_id = d.id order by u.versao desc limit 1) end,
    'aguardando_assinatura', a.id is null and d.status = 'Concluída' and (v_hist or coalesce(d.concluida_em >= app.assinatura_vigencia(), false)),
    'assinatura', app.relatorio_assinatura_json(a) || case when a.id is not null then jsonb_build_object('conteudo_confere', a.conteudo_sha256 = v_hash) else '{}'::jsonb end,
    'historico', coalesce((select jsonb_agg(app.relatorio_assinatura_json(x) order by x.versao desc) from public.dfp_relatorio_assinaturas x where x.demanda_id = d.id), '[]'::jsonb),
    'pedido_pendente', app.relatorio_pedido_json(r),
    'pedidos', coalesce((select jsonb_agg(app.relatorio_pedido_json(x) order by x.criado_em desc) from public.dfp_relatorio_pedidos x where x.demanda_id = d.id), '[]'::jsonb),
    'eu', jsonb_build_object(
      'pode_assinar', v_imp is null, 'impedimento', v_imp,
      'impedimento_mensagem', case when v_imp is null then null when v_imp = 'JA_ASSINADA' then 'O relatório já está assinado.' else regexp_replace(app.relatorio_mensagem(v_imp), '^DFP: ', '') end,
      'declaracao', case when d.fiscal_id = v_me.id then app.relatorio_declaracao(v_me) end,
      'pode_pedir_alteracao', a.id is not null and r.id is null and d.fiscal_id = v_me.id,
      'pode_decidir_pedido', r.id is not null and r.solicitante_id <> v_me.id and v_me.id = any (coalesce(v_dec, '{}'::text[])),
      'pode_cancelar_pedido', r.id is not null and r.solicitante_id = v_me.id,
      'pode_validar', v_me.role in ('coordenador', 'diretor', 'admin') and (a.id is not null or not app.relatorio_exige_assinatura(d.id, d.concluida_em)),
      'senha', jsonb_build_object('criada', s.resumo is not null, 'bloqueada', s.bloqueada_em is not null,
                                  'aguardando_liberacao', s.resumo is not null and s.liberada_em is null,
                                  'tentativas_restantes', case when s.bloqueada_em is not null then 0 else 5 - coalesce(s.erros_seguidos, 0) end)));
end $$;

-- Pedidos pendentes que EU posso decidir (chefia) e, para direção/administração, os demais do município (pode_decidir = false)
create or replace function public.dfp_relatorio_pedidos_pendentes() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor();
begin
  return coalesce((select jsonb_agg(x.j order by x.criado_em) from (
    select r.criado_em, app.relatorio_pedido_json(r) || jsonb_build_object(
        'numero_ficha', d.numero_ficha, 'razao_social', d.razao_social, 'bairro', d.bairro, 'coordenacao', d.coordenacao,
        'solicitante_matricula', s.matricula, 'assinatura', app.relatorio_assinatura_json(a),
        'pode_decidir', r.solicitante_id <> v_me.id and v_me.id = any (app.relatorio_decisores(r.solicitante_id))) as j
      from public.dfp_relatorio_pedidos r
      join public.dfp_demandas d on d.id = r.demanda_id
      join public.dfp_servidores s on s.id = r.solicitante_id
      left join public.dfp_relatorio_assinaturas a on a.id = r.assinatura_id
     where r.tenant_id = v_me.tenant_id and r.situacao = 'pendente' and r.solicitante_id <> v_me.id
       and (v_me.id = any (app.relatorio_decisores(r.solicitante_id)) or (v_me.role in ('diretor', 'admin') and app.relatorio_ve_ficha(v_me, d)))
  ) x), '[]'::jsonb);
end $$;

-- "Precisa de você": as minhas fichas aguardando assinatura (concluídas a partir da 2.14.2, ou destravadas aguardando a nova),
-- os meus pedidos pendentes e, para a chefia, os pedidos a decidir, as senhas bloqueadas e as que aguardam liberação
create or replace function public.dfp_relatorio_pendencias() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_vig timestamptz := app.assinatura_vigencia();
begin
  return jsonb_build_object(
    'aguardando_assinatura', coalesce((select jsonb_agg(jsonb_build_object('demanda_id', d.id, 'numero_ficha', d.numero_ficha, 'razao_social', d.razao_social,
          'concluida_em', d.concluida_em, 'motivo', case when h.ultima is null then 'nao_assinada' else h.motivo end) order by d.concluida_em nulls last, d.id)
        from public.dfp_demandas d
        left join lateral (select max(x.versao) as ultima, (array_agg(x.substituida_motivo order by x.versao desc))[1] as motivo
                             from public.dfp_relatorio_assinaturas x where x.demanda_id = d.id) h on true
       where d.tenant_id = v_me.tenant_id and d.fiscal_id = v_me.id and d.status = 'Concluída'
         and not exists (select 1 from public.dfp_relatorio_assinaturas x where x.demanda_id = d.id and x.situacao = 'valida')
         and (h.ultima is not null or coalesce(d.concluida_em >= v_vig, false))), '[]'::jsonb),
    'meus_pedidos', coalesce((select jsonb_agg(app.relatorio_pedido_json(r) order by r.criado_em desc) from public.dfp_relatorio_pedidos r
        where r.tenant_id = v_me.tenant_id and r.solicitante_id = v_me.id and (r.situacao = 'pendente' or r.decidido_em > now() - interval '7 days')), '[]'::jsonb),
    'pedidos_para_decidir', coalesce((select jsonb_agg(app.relatorio_pedido_json(r) order by r.criado_em) from public.dfp_relatorio_pedidos r
        where r.tenant_id = v_me.tenant_id and r.situacao = 'pendente' and r.solicitante_id <> v_me.id
          and v_me.id = any (app.relatorio_decisores(r.solicitante_id))), '[]'::jsonb),
    'senhas_bloqueadas', case when v_me.role in ('coordenador', 'diretor', 'admin') then coalesce((
        select jsonb_agg(jsonb_build_object('servidor_id', s.id, 'nome', s.nome, 'matricula', s.matricula, 'bloqueada_em', x.bloqueada_em) order by x.bloqueada_em)
          from app.assinatura_senhas x join public.dfp_servidores s on s.id = x.servidor_id
         where x.tenant_id = v_me.tenant_id and x.bloqueada_em is not null and s.ativo and app.assinatura_pode_gerir(v_me, s)), '[]'::jsonb) else '[]'::jsonb end,
    'senhas_aguardando_liberacao', case when v_me.role in ('coordenador', 'diretor', 'admin') then coalesce((
        select jsonb_agg(jsonb_build_object('servidor_id', s.id, 'nome', s.nome, 'matricula', s.matricula, 'criada_em', x.criada_em,
                                  'criacao', app.assinatura_criacao_aparelho(s.tenant_id, s.id, x.criada_em)) order by x.criada_em)
          from app.assinatura_senhas x join public.dfp_servidores s on s.id = x.servidor_id
         where x.tenant_id = v_me.tenant_id and x.resumo is not null and x.liberada_em is null and s.ativo and not s.sandbox
           and app.assinatura_pode_gerir(v_me, s)), '[]'::jsonb) else '[]'::jsonb end);
end $$;

-- Verificação INTERNA por código (não é validador público): quem vê a ficha recebe os dados; código inexistente, de outro
-- município ou de ficha que a pessoa não vê → {encontrada:false} (mesma resposta, sem oráculo). p_pdf_sha256 opcional: confere o PDF.
create or replace function public.dfp_relatorio_verificar(p_codigo text, p_pdf_sha256 text default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); a public.dfp_relatorio_assinaturas; d public.dfp_demandas;
        v_cod text := upper(regexp_replace(coalesce(p_codigo, ''), '[^0-9A-Za-z]', '', 'g')); v_atual text;
begin
  if length(v_cod) <> 12 then return jsonb_build_object('encontrada', false); end if;
  v_cod := substr(v_cod, 1, 4) || '-' || substr(v_cod, 5, 4) || '-' || substr(v_cod, 9, 4);
  select * into a from public.dfp_relatorio_assinaturas x where x.codigo = v_cod and x.tenant_id = v_me.tenant_id;
  if a.id is null then return jsonb_build_object('encontrada', false); end if;
  select * into d from public.dfp_demandas x where x.id = a.demanda_id;
  if not app.relatorio_ve_ficha(v_me, d) and a.servidor_id <> v_me.id then return jsonb_build_object('encontrada', false); end if;
  v_atual := app.relatorio_conteudo_sha256(d);
  return jsonb_build_object('encontrada', true, 'assinatura', app.relatorio_assinatura_json(a),
    'ficha', jsonb_build_object('demanda_id', d.id, 'numero_ficha', d.numero_ficha, 'razao_social', d.razao_social, 'versao_ficha', d.versao),
    'conteudo_atual_confere', a.conteudo_sha256 = v_atual,
    'pdf_confere', case when nullif(btrim(coalesce(p_pdf_sha256, '')), '') is null or a.pdf_sha256 is null then null
                        else a.pdf_sha256 = lower(btrim(p_pdf_sha256)) end);
end $$;

-- ---------------------------------------------------------------------------------------------- 8b. LGPD: expurgo das tentativas (B7)
-- As tentativas de senha (servidor, tipo, acerto, data) servem só aos limites por tempo (1 min, 15 min, 24 h) e à apuração de
-- abuso recente: ficam 90 dias (como a telemetria de erros do app) e saem
--   * pelo job diário dfp-assinatura-tentativas-expurgo (03:27 UTC), que esta migração agenda onde há pg_cron (reagenda só se
--     faltar ou estiver diferente; sem pg_cron, avisa e segue);
--   * e, em qualquer instalação, a cada conferência de senha (as do próprio servidor: app.assinatura_conferir/_conferir_login).
-- Servidor próprio sem pg_cron: rode de tempos em tempos  select public.dfp_srv_assinatura_tentativas_expurgar();  (papel postgres).
create or replace function public.dfp_srv_assinatura_tentativas_expurgar() returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare n integer;
begin
  delete from app.assinatura_tentativas t where t.em < now() - interval '90 days';
  get diagnostics n = row_count;
  return jsonb_build_object('removidos', n);
end $$;
do $$
declare v_cmd constant text := 'select public.dfp_srv_assinatura_tentativas_expurgar()';
begin
  if to_regclass('cron.job') is null or to_regprocedure('cron.schedule(text, text, text)') is null then
    raise notice 'DFP: pg_cron ausente — as tentativas de senha de assinatura com mais de 90 dias saem a cada conferência de senha; para o expurgo geral, rode de tempos em tempos: select public.dfp_srv_assinatura_tentativas_expurgar();';
    return;
  end if;
  if exists (select 1 from cron.job j where j.jobname = 'dfp-assinatura-tentativas-expurgo' and j.schedule = '27 3 * * *' and j.command = v_cmd)
     and (select count(*) from cron.job j where j.jobname = 'dfp-assinatura-tentativas-expurgo') = 1 then
    return;
  end if;
  perform cron.unschedule(j.jobid) from cron.job j where j.jobname = 'dfp-assinatura-tentativas-expurgo';
  perform cron.schedule('dfp-assinatura-tentativas-expurgo', '27 3 * * *', v_cmd);
exception when insufficient_privilege then
  raise warning 'DFP: sem permissão para agendar no pg_cron — agende (papel postgres): select cron.schedule(''dfp-assinatura-tentativas-expurgo'', ''27 3 * * *'', ''select public.dfp_srv_assinatura_tentativas_expurgar()'');';
end $$;

-- ---------------------------------------------------------------------------------------------- 9. Privilégios
do $$
declare f text;
begin
  -- internas e de gatilho: só o dono (as RPCs são SECURITY DEFINER)
  foreach f in array array['app.assinatura_vigencia()', 'app.json_canonico(jsonb)', 'app.relatorio_chaves_livres()', 'app.relatorio_anexos(jsonb)',
      'app.relatorio_conteudo(public.dfp_demandas)', 'app.relatorio_conteudo_sha256(public.dfp_demandas)', 'app.relatorio_colunas(public.dfp_demandas)',
      'app.relatorio_assinaturas_imutavel()', 'app.relatorio_pedidos_imutavel()',
      'app.relatorio_ve_ficha(public.dfp_servidores, public.dfp_demandas)', 'app.relatorio_ausente(text, date)', 'app.relatorio_decisores(text)',
      'app.assinatura_pode_gerir(public.dfp_servidores, public.dfp_servidores)', 'app.assinatura_pin_trivial(text, text)',
      'app.assinatura_pin_material(text, text)', 'app.assinatura_recusa(text, jsonb)',
      'app.assinatura_conferir_login(public.dfp_servidores, text)', 'app.relatorio_contexto(jsonb)', 'app.relatorio_declaracao(public.dfp_servidores)',
      'app.relatorio_novo_codigo()', 'app.relatorio_impedimento(public.dfp_servidores, public.dfp_demandas)', 'app.relatorio_mensagem(text)',
      'app.relatorio_bloco_pdf(public.dfp_relatorio_assinaturas)', 'app.relatorio_assinatura_json(public.dfp_relatorio_assinaturas)',
      'app.relatorio_pedido_json(public.dfp_relatorio_pedidos)', 'app.relatorio_trava()', 'app.relatorio_apos_devolucao()',
      'app.relatorio_exige_assinatura(text, timestamptz)', 'app.assinatura_conferir(public.dfp_servidores, text, text)',
      'app.assinatura_liberadores(public.dfp_servidores)', 'app.assinatura_notificar(public.dfp_servidores, text, text, text, text, text)',
      'app.relatorio_anexos_guarda_ok(jsonb, jsonb, text, text)', 'app.relatorio_ajustes()',
      'app.assinatura_criacao_aparelho(text, text, timestamptz)', 'app.relatorio_mudancas(jsonb, jsonb)'] loop
    execute format('revoke all on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then
      execute format('revoke all on function %s from anon, authenticated, service_role', f);
    end if;
  end loop;
  -- RPCs do app: só usuário logado (a sessão do servidor é exigida dentro de cada uma)
  foreach f in array array['public.dfp_assinatura_definir_senha(jsonb)', 'public.dfp_assinatura_minha_senha()',
      'public.dfp_assinatura_desbloquear_senha(jsonb)', 'public.dfp_assinatura_zerar_senha(jsonb)', 'public.dfp_assinatura_senhas_equipe()',
      'public.dfp_relatorio_assinar(jsonb)', 'public.dfp_relatorio_registrar_pdf(jsonb)', 'public.dfp_relatorio_pedir_alteracao(jsonb)',
      'public.dfp_relatorio_cancelar_pedido(jsonb)', 'public.dfp_relatorio_decidir_pedido(jsonb)', 'public.dfp_relatorio_situacao(text)',
      'public.dfp_relatorio_pedidos_pendentes()', 'public.dfp_relatorio_pendencias()', 'public.dfp_relatorio_verificar(text, text)',
      'public.dfp_assinatura_liberar_senha(jsonb)'] loop
    execute format('revoke all on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then
      execute format('revoke all on function %s from anon, service_role', f);
      execute format('grant execute on function %s to authenticated', f);
    end if;
  end loop;
  -- expurgo (LGPD): só o dono (pg_cron) e o papel de serviço
  execute 'revoke all on function public.dfp_srv_assinatura_tentativas_expurgar() from public';
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on function public.dfp_srv_assinatura_tentativas_expurgar() from anon, authenticated';
    execute 'grant execute on function public.dfp_srv_assinatura_tentativas_expurgar() to service_role';
  end if;
end $$;

notify pgrst, 'reload schema';

select app.instalar_trava_sandbox();

-- =====================================================================
-- REVERSÃO (manual, no SQL Editor / psql, papel postgres; faça backup antes). Volta ao comportamento da 2.14.1 (o app volta
-- para a 2.14.1). ATENÇÃO: apaga as assinaturas, os pedidos e as senhas de assinatura (consulte/exporte antes, se precisar:
--   select * from public.dfp_relatorio_assinaturas;  select * from public.dfp_relatorio_pedidos;
-- a trilha de auditoria — append-only — continua com os eventos RELATORIO_* e ASSINATURA_SENHA_*). Segura comando a comando:
-- primeiro os gatilhos da ficha (a trava sai), depois as funções e as tabelas.
--
--   drop trigger if exists dfp_demandas_zz_trava_assinatura on public.dfp_demandas;
--   drop trigger if exists dfp_demandas_zz_assinatura_ajustes on public.dfp_demandas;
--   drop trigger if exists dfp_demandas_zz_assinatura_devolucao on public.dfp_demandas;
--   do $f$ begin   -- expurgo agendado das tentativas (só onde há pg_cron)
--     if to_regclass('cron.job') is not null then
--       perform cron.unschedule(j.jobid) from cron.job j where j.jobname = 'dfp-assinatura-tentativas-expurgo';
--     end if;
--   end $f$;
--   drop function if exists public.dfp_srv_assinatura_tentativas_expurgar();
--   -- avisos da senha de assinatura (sino) e os tipos deles na restrição (mantém os das outras migrações)
--   delete from public.dfp_notificacoes where tipo in ('ASSINATURA_SENHA_CRIADA', 'ASSINATURA_SENHA_LIBERAR', 'ASSINATURA_SENHA_LIBERADA');
--   do $f$ declare v_def text; v_vals text[]; begin
--     select pg_get_constraintdef(c.oid) into v_def from pg_constraint c
--      where c.conrelid = 'public.dfp_notificacoes'::regclass and c.conname = 'dfp_notificacoes_tipo_check';
--     if v_def is null then return; end if;
--     select coalesce(array_agg(distinct m[1]), '{}') into v_vals from regexp_matches(v_def, '\m([A-Z][A-Z0-9_]{2,})\M', 'g') m
--      where m[1] not in ('CHECK', 'ANY', 'ARRAY', 'TEXT', 'AND', 'OR', 'NOT', 'NULL', 'IN',
--                         'ASSINATURA_SENHA_CRIADA', 'ASSINATURA_SENHA_LIBERAR', 'ASSINATURA_SENHA_LIBERADA');
--     alter table public.dfp_notificacoes drop constraint dfp_notificacoes_tipo_check;
--     execute format('alter table public.dfp_notificacoes add constraint dfp_notificacoes_tipo_check check (tipo = any (%L::text[]))',
--                    array(select x from unnest(v_vals) x order by 1));
--   end $f$;
--   drop function if exists public.dfp_assinatura_liberar_senha(jsonb);
--   drop function if exists public.dfp_assinatura_definir_senha(jsonb);
--   drop function if exists public.dfp_assinatura_minha_senha();
--   drop function if exists public.dfp_assinatura_desbloquear_senha(jsonb);
--   drop function if exists public.dfp_assinatura_zerar_senha(jsonb);
--   drop function if exists public.dfp_assinatura_senhas_equipe();
--   drop function if exists app.assinatura_criacao_aparelho(text, text, timestamptz);
--   drop function if exists app.relatorio_mudancas(jsonb, jsonb);
--   drop function if exists public.dfp_relatorio_assinar(jsonb);
--   drop function if exists public.dfp_relatorio_registrar_pdf(jsonb);
--   drop function if exists public.dfp_relatorio_pedir_alteracao(jsonb);
--   drop function if exists public.dfp_relatorio_cancelar_pedido(jsonb);
--   drop function if exists public.dfp_relatorio_decidir_pedido(jsonb);
--   drop function if exists public.dfp_relatorio_situacao(text);
--   drop function if exists public.dfp_relatorio_pedidos_pendentes();
--   drop function if exists public.dfp_relatorio_pendencias();
--   drop function if exists public.dfp_relatorio_verificar(text, text);
--   drop function if exists app.relatorio_trava();
--   drop function if exists app.relatorio_ajustes();
--   drop function if exists app.relatorio_anexos_guarda_ok(jsonb, jsonb, text, text);
--   drop function if exists app.relatorio_exige_assinatura(text, timestamptz);
--   drop function if exists app.relatorio_apos_devolucao();
--   drop function if exists app.relatorio_assinatura_json(public.dfp_relatorio_assinaturas);   -- (antes das tabelas: usam o tipo delas)
--   drop function if exists app.relatorio_bloco_pdf(public.dfp_relatorio_assinaturas);
--   drop function if exists app.relatorio_pedido_json(public.dfp_relatorio_pedidos);
--   drop table if exists public.dfp_relatorio_pedidos;        -- (gatilhos e políticas saem junto)
--   drop table if exists public.dfp_relatorio_assinaturas;
--   drop function if exists app.relatorio_assinaturas_imutavel();
--   drop function if exists app.relatorio_pedidos_imutavel();
--   drop function if exists app.assinatura_conferir(public.dfp_servidores, text, text);
--   drop function if exists app.assinatura_conferir_login(public.dfp_servidores, text);
--   drop function if exists app.assinatura_notificar(public.dfp_servidores, text, text, text, text, text);
--   drop function if exists app.assinatura_liberadores(public.dfp_servidores);
--   drop function if exists app.assinatura_recusa(text, jsonb);
--   drop function if exists app.assinatura_pin_material(text, text);
--   drop function if exists app.assinatura_pin_trivial(text, text);
--   drop function if exists app.assinatura_pode_gerir(public.dfp_servidores, public.dfp_servidores);
--   drop function if exists app.relatorio_decisores(text);
--   drop function if exists app.relatorio_ausente(text, date);
--   drop function if exists app.relatorio_ve_ficha(public.dfp_servidores, public.dfp_demandas);
--   drop function if exists app.relatorio_impedimento(public.dfp_servidores, public.dfp_demandas);
--   drop function if exists app.relatorio_mensagem(text);
--   drop function if exists app.relatorio_novo_codigo();
--   drop function if exists app.relatorio_declaracao(public.dfp_servidores);
--   drop function if exists app.relatorio_contexto(jsonb);
--   drop function if exists app.relatorio_colunas(public.dfp_demandas);
--   drop function if exists app.relatorio_conteudo_sha256(public.dfp_demandas);
--   drop function if exists app.relatorio_conteudo(public.dfp_demandas);
--   drop function if exists app.relatorio_anexos(jsonb);
--   drop function if exists app.relatorio_chaves_livres();
--   drop function if exists app.json_canonico(jsonb);
--   drop function if exists app.assinatura_vigencia();
--   drop table if exists app.assinatura_tentativas;
--   drop table if exists app.assinatura_senhas;
--   drop table if exists app.assinatura_parametros;
--   delete from app.segredos where nome = 'dfp_assinatura_pepper';   -- (sem ela, resumos antigos não servem mais — de propósito)
--   notify pgrst, 'reload schema';
-- =====================================================================
