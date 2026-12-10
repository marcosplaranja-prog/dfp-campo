-- =====================================================================
-- Testes 2.14.2 — ASSINATURA ELETRÔNICA INTERNA DO RELATÓRIO + TRAVA DA FICHA ASSINADA (Fase 0.6, parte de banco):
-- migração 20261216000100_assinatura_relatorio.sql. Roda depois do 21 (usa os usuários dos testes anteriores; não depende do 20).
-- Inclui as correções da REVISÃO DE SEGURANÇA 1 (marcadas [A1], [A2], [M1], [M2], [M4], [B1]–[B7], [I1] nas mensagens).
-- PARTE 1 — numa ÚNICA transação desfeita no fim (o banco volta como estava):
--   S1 senha de assinatura: triviais recusadas; CRIAR com a senha de LOGIN (conferida contra o resumo do GoTrue) — a senha nasce
--      AGUARDANDO LIBERAÇÃO [A1]: não assina (recusa própria, antes do bcrypt, sem contar erro), avisa o servidor e quem libera
--      (dfp_notificacoes), aparece na equipe/pendências; só terceiro libera (chefia imediata, direção, administração; nunca a
--      própria), com motivo e trilha; TROCAR exige a senha de ASSINATURA atual [A1] (a de login não basta; erro conta nos
--      mesmos limites); erro/indisponível/limite da senha de login; ninguém lê a tabela (nem o próprio, a chefia, o
--      administrador ou o papel de serviço) nem recebe o resumo; a pimenta faz parte do resumo; a trilha nunca leva a senha
--   S2 assinatura: só o fiscal responsável; ficha sem fiscal, não concluída, com evidência não enviada, sem conferência,
--      conteúdo diferente do conferido, sem a declaração exata, senha errada (não levanta exceção: conta o erro), sem senha;
--      registro completo; toque duplo (com e sem chave) não gera duas; chave reaproveitada; RLS e leitura REST só das colunas
--      do app [B6]; registro do PDF (uma vez, só o signatário, só com o arquivo ENVIADO por ele ao armazenamento [B2]);
--      registro permanente (nem o dono numa sessão comum altera ou apaga)
--   S3 trava: nenhuma mudança de conteúdo por dfp_salvar_demanda, REST do fiscal, da chefia e do administrador, papel de
--      serviço e rotina sem sessão (inclusive exclusão); imagem (dataUrl) e arquivo (path) das evidências [M1]; cópias de
--      status/fiscal/número no payload [M2]; marcas "_" nunca gravadas [B4]; regravação idêntica (sincronização), PDF,
--      validação, coordenação, departamento continuam livres; ficha antiga (nunca assinada) continua editável;
--      redistribuição de ficha concluída aguardando assinatura só reabrindo [I1]
--   S4 validação só depois da assinatura (regra 7, no banco): ficha concluída a partir da vigência e nunca assinada é
--      recusada (gravação e REST da chefia, ficha nova gravada já concluída e "Validada", conclusão de ficha já "Validada");
--      ficha concluída ANTES da vigência e ficha ainda não concluída continuam validáveis; eu.pode_validar espelha a regra
--   S5 pedido para alterar: só o fiscal, justificativa 15+, um pendente por ficha, chefia imediata decide (direção só na
--      ausência — indisponível ou férias), ninguém decide o próprio, motivo, reabertura da ficha validada, destrava UMA vez
--      (v2), recusa, cancelamento, ficha destravada não é validada antes da nova assinatura
--   S6 devolução da chefia destrava sem pedido (encerra o pedido pendente) e exige nova assinatura (v3); parecer mínimo e papel
--      na trilha [B1]; chave de assinatura substituída não volta como "ok" [B3]; PDF só da assinatura válida [B2]; ninguém
--      devolve nem valida a PRÓPRIA ficha no regime [A2]; a chefia que é fiscal da ficha devolvida reenvia como "Pendente" [M4]
--   S7 bloqueio após 5 erros (também na troca [A1]); bloqueada não troca; quem desbloqueia; limite por minuto e por 24 h; zerar
--      só pela administração (nunca a própria; o administrador não define a senha de ninguém); zerar desfaz a liberação [A1]
--   S8 isolamento entre municípios, visibilidade, verificação interna por código (sem oráculo), sandbox e anon; devolução sem
--      sessão não é atribuída a ninguém [B5]
--   S9 pendências; S10 catálogo (SECURITY DEFINER, search_path, privilégios por coluna, RLS, trava do sandbox, expurgo [B7]);
--      S11 JSON canônico (vetor igual ao da referência JavaScript do contrato); S12 migração reaplicada 2x com dados (e o job
--      de expurgo no pg_cron simulado, sem duplicar [B7]); S13 PROVA POR MUTAÇÃO
-- PARTE 2 — concorrência REAL (dblink): três toques simultâneos em "Assinar" (dois com a mesma chave, um sem) → uma assinatura.
-- =====================================================================
\set ON_ERROR_STOP 1

reset role;
select set_config('request.jwt.claim.sub', '', false);

-- ------------------------------------------------------------------ utilitários (esquema teste)
create or replace function teste.v22(p boolean, p_msg text) returns void language plpgsql as $$
begin
  if p is distinct from true then raise exception 'FALHOU: %', p_msg; end if;
  if coalesce(current_setting('t22.quieto', true), '') <> 'on' then raise notice 'ok: %', p_msg; end if;
end $$;
-- troca o usuário da sessão: null = dono sem sessão (rotina interna); senão papel authenticated com o usuário do servidor
create or replace function teste.como22(p_id text) returns void language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claim.sub', coalesce((select s.auth_user_id::text from public.dfp_servidores s where s.id = p_id), ''), false);
  if p_id is not null then execute 'set role authenticated'; end if;
end $$;
-- a chamada TEM de falhar com o SQLSTATE e o trecho esperado (na mensagem ou na dica — a dica é o código estável do contrato)
create or replace function teste.falha22(p_sql text, p_estado text, p_contem text, p_msg text) returns void language plpgsql as $$
declare st text; m text; h text;
begin
  begin
    execute p_sql;
  exception when others then
    get stacked diagnostics st = returned_sqlstate, m = message_text, h = pg_exception_hint;
    if st is distinct from p_estado or position(lower(p_contem) in lower(m || ' ' || coalesce(h, ''))) = 0 then
      raise exception 'FALHOU: % — erro inesperado [%] % (dica %)', p_msg, st, m, h;
    end if;
    if coalesce(current_setting('t22.quieto', true), '') <> 'on' then
      raise notice 'ok: % [% %]', p_msg, st, coalesce(nullif(h, ''), left(m, 60));
    end if;
    return;
  end;
  raise exception 'FALHOU: % — deveria ter sido recusado: %', p_msg, left(p_sql, 200);
end $$;
-- dados de uma assinatura "como o app manda": declaração do usuário da sessão, resumo e versão da ficha gravada
create or replace function teste.dados22(p_demanda text, p_pin text, p_extra jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_me public.dfp_servidores; d public.dfp_demandas;
begin
  select * into v_me from public.dfp_servidores s where s.auth_user_id = auth.uid();
  select * into d from public.dfp_demandas x where x.id = p_demanda;
  return jsonb_build_object('demanda_id', p_demanda, 'senha', p_pin, 'confirmo', true, 'declaracao', app.relatorio_declaracao(v_me),
    'conteudo_sha256', app.relatorio_conteudo_sha256(d), 'versao_ficha', d.versao) || coalesce(p_extra, '{}'::jsonb);
end $$;
create or replace function teste.hash22(p_demanda text) returns text language sql security definer set search_path = '' as $$
  select app.relatorio_conteudo_sha256(d) from public.dfp_demandas d where d.id = p_demanda $$;
create or replace function teste.payload22(p_demanda text) returns jsonb language sql security definer set search_path = '' as $$
  select d.payload from public.dfp_demandas d where d.id = p_demanda $$;
create or replace function teste.ficha22c(p_demanda text) returns jsonb language sql security definer set search_path = '' as $$
  select to_jsonb(d) - 'payload' from public.dfp_demandas d where d.id = p_demanda $$;
create or replace function teste.assin22(p_demanda text) returns jsonb language sql security definer set search_path = '' as $$
  select coalesce(jsonb_agg(to_jsonb(a) - 'conteudo' order by a.versao), '[]'::jsonb) from public.dfp_relatorio_assinaturas a where a.demanda_id = p_demanda $$;
create or replace function teste.ped22(p_demanda text) returns jsonb language sql security definer set search_path = '' as $$
  select coalesce(jsonb_agg(to_jsonb(r) order by r.criado_em, r.id), '[]'::jsonb) from public.dfp_relatorio_pedidos r where r.demanda_id = p_demanda $$;
create or replace function teste.senha22(p_servidor text) returns jsonb language sql security definer set search_path = '' as $$
  select to_jsonb(s) - 'resumo' || jsonb_build_object('tem_resumo', s.resumo is not null) from app.assinatura_senhas s where s.servidor_id = p_servidor $$;
create or replace function teste.aud22(p_acao text, p_entidade text) returns bigint language sql security definer set search_path = '' as $$
  select count(*) from public.dfp_auditoria a where a.id > current_setting('t22.aud')::bigint and a.acao = p_acao and a.entidade_id = p_entidade $$;
create or replace function teste.aud_contem22(p_texto text) returns bigint language sql security definer set search_path = '' as $$
  select count(*) from public.dfp_auditoria a where a.id > current_setting('t22.aud')::bigint
     and (a.detalhes::text like '%' || p_texto || '%' or coalesce(a.user_agent, '') like '%' || p_texto || '%'
          or coalesce(a.dispositivo_id, '') like '%' || p_texto || '%') $$;
-- "esfria" a limitação por tempo (as tentativas vão para 3 dias atrás) — usada entre cenários
create or replace function teste.esfriar22() returns void language sql security definer set search_path = '' as $$
  update app.assinatura_tentativas set em = em - interval '3 days' $$;
create or replace function teste.tentativas22(p_servidor text) returns bigint language sql security definer set search_path = '' as $$
  select count(*) from app.assinatura_tentativas t where t.servidor_id = p_servidor and t.tipo = 'assinatura' and t.em > clock_timestamp() - interval '1 hour' $$;
create or replace function teste.decisores22(p_servidor text) returns text[] language sql security definer set search_path = '' as $$
  select app.relatorio_decisores(p_servidor) $$;
-- ficha "como o app grava" (dados fictícios); p_extra sobrepõe chaves
create or replace function teste.ficha22(p_id text, p_extra jsonb default '{}'::jsonb) returns jsonb language sql immutable as $$
  select jsonb_build_object('id', p_id, 'data', '2026-12-03', 'horario', '10:00', 'canal', 'Ofício', 'tipoAcao', 'Vistoria de rotina',
    'razaoSocial', 'Padaria Fictícia Vinte e Dois Ltda', 'endereco', 'Rua Fictícia, 22', 'bairro', 'Centro',
    'irregularidades', jsonb_build_array('Funcionamento sem alvará'), 'notificado', true, 'notificadoNum', 'N-22/2026',
    'relatorio', 'Constatado funcionamento sem alvará (dados fictícios).', 'status', 'Concluída',
    'fotos', jsonb_build_array(jsonb_build_object('name', 'fachada.jpg', 'type', 'image/jpeg', 'size', 1200, 'width', 800, 'height', 600,
                                                  'caption', 'Fachada', 'sha256', repeat('a', 64), 'stored', true,
                                                  'path', 'niteroi-rj/fotos/t22/fachada.jpg')),
    'docsFiscais', '[]'::jsonb) || coalesce(p_extra, '{}'::jsonb) $$;
-- mutação: troca um trecho da definição de uma função (falha se o trecho não existir — a mutação precisa valer)
create or replace function teste.mutar22(p_fn regprocedure, p_de text, p_para text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(p_fn);
begin
  if position(p_de in d) = 0 then raise exception 'FALHOU: mutação: trecho não encontrado em %: %', p_fn, p_de; end if;
  execute replace(d, p_de, p_para);
end $$;
-- prova por mutação: a prova passa no código original e FALHA com o mutante (tudo desfeito; o banco volta como estava)
create or replace function teste.mutante22(p_msg text, p_mutacao text, p_prova text) returns void language plpgsql as $$
declare m text;
begin
  perform teste.como22(null);
  begin
    perform set_config('t22.quieto', 'on', false);
    execute p_prova;
    raise exception 'T22_DESFAZER';
  exception when others then
    get stacked diagnostics m = message_text;
    if m <> 'T22_DESFAZER' then raise exception 'FALHOU: a prova da mutação "%" não passa no código original: %', p_msg, m; end if;
  end;
  begin
    perform set_config('t22.quieto', 'on', false);
    execute p_mutacao;
    execute p_prova;
    raise exception 'T22_VIVO';
  exception when others then
    get stacked diagnostics m = message_text;
    if m = 'T22_VIVO' then raise exception 'FALHOU: mutante SOBREVIVEU — %', p_msg; end if;
    if m like 'FALHOU: mutação: trecho%' then raise exception '%', m; end if;
    raise notice 'ok: mutante morto — % (%)', p_msg, left(regexp_replace(m, '\s+', ' ', 'g'), 110);
  end;
end $$;
-- [A1] libera a senha de p_alvo como p_por (pela RPC); devolve o resultado. A sessão fica com p_por.
create or replace function teste.liberar22(p_alvo text, p_por text) returns jsonb language plpgsql as $$
begin
  perform teste.como22(p_por);
  return public.dfp_assinatura_liberar_senha(jsonb_build_object('servidor_id', p_alvo, 'motivo', 'Confirmado pessoalmente com o servidor (t22).'));
end $$;
-- [A1] avisos (dfp_notificacoes) recebidos por p_dest, do tipo p_tipo, sobre p_ref
create or replace function teste.notif22(p_dest text, p_tipo text, p_ref text) returns bigint language sql security definer set search_path = '' as $$
  select count(*) from public.dfp_notificacoes n where n.servidor_id = p_dest and n.tipo = p_tipo and n.referencia_id = p_ref $$;
-- [B2] arquivo no armazenamento (balde dfp-documentos), enviado pelo usuário de p_servidor (owner_id = auth.uid, como o Storage grava)
create or replace function teste.objeto22(p_path text, p_servidor text) returns void language sql security definer set search_path = '' as $$
  insert into storage.objects (bucket_id, name, owner, owner_id)
  select 'dfp-documentos', p_path, s.auth_user_id, s.auth_user_id::text from public.dfp_servidores s where s.id = p_servidor $$;
-- a senha de assinatura gravada de p_servidor é p_pin?
create or replace function teste.pin_ok22(p_servidor text, p_pin text) returns boolean language sql security definer set search_path = '' as $$
  select extensions.crypt(app.assinatura_pin_material(p_servidor, p_pin), s.resumo) = s.resumo from app.assinatura_senhas s where s.servidor_id = p_servidor $$;
-- auditoria (desde o início do teste) com o detalhe pedido
create or replace function teste.aud_det22(p_acao text, p_entidade text) returns jsonb language sql security definer set search_path = '' as $$
  select a.detalhes from public.dfp_auditoria a where a.id > current_setting('t22.aud')::bigint and a.acao = p_acao and a.entidade_id = p_entidade
   order by a.id desc limit 1 $$;
grant execute on function teste.v22(boolean, text), teste.como22(text), teste.falha22(text, text, text, text),
  teste.dados22(text, text, jsonb), teste.hash22(text), teste.payload22(text), teste.ficha22c(text), teste.assin22(text), teste.ped22(text),
  teste.senha22(text), teste.aud22(text, text), teste.aud_contem22(text), teste.esfriar22(), teste.tentativas22(text),
  teste.decisores22(text), teste.ficha22(text, jsonb), teste.liberar22(text, text), teste.notif22(text, text, text),
  teste.objeto22(text, text), teste.aud_det22(text, text), teste.pin_ok22(text, text)
  to authenticated, service_role, anon;

-- vigência da assinatura = agora (o rodar_testes.sh a põe no futuro para as suítes 02–21, que testam o regime de antes):
-- as fichas das suítes anteriores ficam "concluídas antes da vigência" (como as antigas de uma instalação real)
update app.assinatura_parametros set valor = to_jsonb(now()) where chave = 'vigencia_desde';

-- =====================================================================================================================
-- PARTE 1 — transação desfeita
-- =====================================================================================================================
begin;
select set_config('t22.aud', (select coalesce(max(id), 0)::text from public.dfp_auditoria), false);
-- senhas de LOGIN (resumo bcrypt como o GoTrue grava; custo baixo só para o teste ser rápido)
update auth.users u set encrypted_password = extensions.crypt('Login#' || s.id || '#2026', extensions.gen_salt('bf', 4))
  from public.dfp_servidores s where s.auth_user_id = u.id and s.id in ('u_fa', 'u_fb', 'u_fc', 'u_coord', 'u_dir', 'u_admin', 'm_fis', 'm_admin');
-- ninguém da chefia ausente hoje (o cenário de ausência é montado no S5)
delete from public.dfp_disponibilidade where servidor_id in ('u_coord', 'u_dir', 'u_admin');
update public.dfp_ferias set status = 'CANCELADA' where servidor_id in ('u_coord', 'u_dir', 'u_admin') and status = 'APROVADA';

-- fichas pelo caminho do app (dfp_salvar_demanda)
select teste.como22('u_fa');
select public.dfp_salvar_demanda(teste.ficha22('t22_a')) is not null;
select public.dfp_salvar_demanda(teste.ficha22('t22_b')) is not null;
select public.dfp_salvar_demanda(teste.ficha22('t22_m')) is not null;
select public.dfp_salvar_demanda(teste.ficha22('t22_e', '{"status":"Em atendimento"}')) is not null;
select public.dfp_salvar_demanda(teste.ficha22('t22_x', '{"fotos":[{"name":"sem-resumo.jpg","caption":"Foto ainda não enviada"}]}')) is not null;
-- [M1] foto com resumo mas ainda SEM o arquivo no armazenamento (sem path): assina; o path chega depois
select public.dfp_salvar_demanda(teste.ficha22('t22_p', jsonb_build_object('fotos', jsonb_build_array(jsonb_build_object('name', 'balcao.jpg',
  'type', 'image/jpeg', 'size', 900, 'caption', 'Balcão', 'sha256', repeat('a', 64), 'stored', false))))) is not null;
select public.dfp_salvar_demanda(teste.ficha22('t22_i')) is not null;                                     -- [I1] concluída, aguardando assinatura
select teste.como22('u_fc');
select public.dfp_salvar_demanda(teste.ficha22('t22_c')) is not null;
select teste.como22('u_fb');
select public.dfp_salvar_demanda(teste.ficha22('t22_fb')) is not null;
select teste.como22('u_coord');
select public.dfp_salvar_demanda(teste.ficha22('t22_s', '{"coord":"Licenciamento"}')) is not null;          -- sem fiscal (fila)
select public.dfp_salvar_demanda(teste.ficha22('t22_cf', '{"fiscalId":"u_coord"}')) is not null;          -- ficha da própria chefia
select public.dfp_salvar_demanda(teste.ficha22('t22_ce', '{"fiscalId":"u_coord","status":"Em atendimento"}')) is not null;   -- idem, não concluída
select teste.como22('m_fis');
select public.dfp_salvar_demanda(teste.ficha22('t22_mn')) is not null;
select teste.como22(null);
select teste.v22((select count(*) = 6 from public.dfp_demandas where id in ('t22_a', 't22_b', 't22_m', 't22_c', 't22_fb', 't22_mn')
                    and status = 'Concluída' and coalesce(numero_ficha, '') <> '' and concluida_em is not null),
  'fichas de teste concluídas pelo caminho do app, com número definitivo');

-- ------------------------------------------------------------------ S1. senha de assinatura
select teste.como22('u_fa');
select teste.v22((public.dfp_assinatura_minha_senha()->>'criada')::boolean = false
  and public.dfp_assinatura_minha_senha()->>'declaracao' = 'Confirmo que sou FISCAL A, matrícula 1.000.000-3, e assino este relatório.',
  'S1: sem senha ainda; o servidor devolve a declaração exata (nome e matrícula do cadastro)');
do $$ declare p text; begin
  foreach p in array array['123456', '654321', '890123', '111111', '121212', '123123', '112233', '111222', '135531', '000003', '159753',
                           '12345', '1234567', 'abcdef', ''] loop
    perform teste.falha22(format($f$select public.dfp_assinatura_definir_senha('{"senha_login":"Login#u_fa#2026","nova_senha":"%s"}'::jsonb)$f$, p),
      '22023', 'DFP_SENHA_FRACA', format('S1: senha de assinatura trivial/fora do formato recusada: "%s"', p));
  end loop;
end $$;
select teste.falha22($q$select public.dfp_assinatura_definir_senha('{"senha_login":"Login#u_fa#2026","nova_senha":"482915","confirmacao":"482916"}'::jsonb)$q$,
  '22023', 'DFP_SENHA_CONFIRMACAO', 'S1: confirmação diferente recusada');
do $$ declare r jsonb := public.dfp_assinatura_definir_senha('{"senha_login":"senha-errada","nova_senha":"482915"}'::jsonb); begin
  perform teste.v22(r->>'status' = 'recusado' and r->>'codigo' = 'SENHA_LOGIN_INCORRETA' and (r->>'tentativas_restantes')::int = 4
    and (public.dfp_assinatura_minha_senha()->>'criada')::boolean = false,
    'S1: senha de LOGIN errada → recusado SENHA_LOGIN_INCORRETA (sem exceção: o erro fica contado), nada criado: ' || r::text);
end $$;
do $$ declare r jsonb := public.dfp_assinatura_definir_senha('{"senha_login":"Login#u_fa#2026","nova_senha":"482915","confirmacao":"482915","contexto":{"dispositivo_id":"aparelho-t22","lat":-22.9}}'::jsonb); begin
  perform teste.v22(r->>'status' = 'ok' and r->>'acao' = 'criada' and (public.dfp_assinatura_minha_senha()->>'criada')::boolean
    and (r->>'aguardando_liberacao')::boolean,
    'S1: logado + senha de login certa → senha de assinatura criada, AGUARDANDO LIBERAÇÃO [A1]: ' || r::text);
end $$;
select teste.v22(teste.aud22('ASSINATURA_SENHA_CRIADA', 'u_fa') = 1 and teste.aud22('ASSINATURA_SENHA_LOGIN_ERRO', 'u_fa') = 1
  and teste.aud_det22('ASSINATURA_SENHA_CRIADA', 'u_fa')->>'confirmacao' = 'senha_login'
  and (teste.aud_det22('ASSINATURA_SENHA_CRIADA', 'u_fa')->>'aguardando_liberacao')::boolean,
  'S1: criação (aguardando liberação) e erro da senha de login na trilha de auditoria');
-- [A1] senha criada e não liberada: não assina (antes do bcrypt, sem contar erro — nem com a senha errada)
do $$ declare m jsonb := public.dfp_assinatura_minha_senha(); s jsonb := public.dfp_relatorio_situacao('t22_a'); begin
  perform teste.v22((m->>'aguardando_liberacao')::boolean and m->>'liberada_em' is null
    and (select array_agg(x->>'id') from jsonb_array_elements(m->'liberadores') x) @> array['u_coord', 'u_dir', 'u_admin']
    and not (select array_agg(x->>'id') from jsonb_array_elements(m->'liberadores') x) && array['u_fa', 'u_fc', 'u_fb', 'm_admin']
    and (s->'eu'->'senha'->>'aguardando_liberacao')::boolean,
    '[A1] S1: minha_senha e situacao.eu.senha mostram "aguardando liberação" e quem pode liberar: ' || m::text);
end $$;
do $$ declare r1 jsonb := public.dfp_relatorio_assinar(teste.dados22('t22_a', '482915'));
              r2 jsonb := public.dfp_relatorio_assinar(teste.dados22('t22_a', '000001')); begin
  perform teste.v22(r1->>'status' = 'recusado' and r1->>'codigo' = 'SENHA_AGUARDANDO_LIBERACAO' and r1->>'criada_em' is not null
    and r2->>'codigo' = 'SENHA_AGUARDANDO_LIBERACAO' and teste.tentativas22('u_fa') = 0
    and (public.dfp_assinatura_minha_senha()->>'erros_seguidos')::int = 0 and teste.assin22('t22_a') = '[]'::jsonb,
    '[A1] S1: senha aguardando liberação → recusado SENHA_AGUARDANDO_LIBERACAO (certa ou errada), sem tentativa nem erro contado: ' || r1::text);
end $$;
select teste.v22(teste.notif22('u_fa', 'ASSINATURA_SENHA_CRIADA', 'u_fa') = 1 and teste.notif22('u_coord', 'ASSINATURA_SENHA_LIBERAR', 'u_fa') = 1
  and teste.notif22('u_dir', 'ASSINATURA_SENHA_LIBERAR', 'u_fa') = 1 and teste.notif22('u_admin', 'ASSINATURA_SENHA_LIBERAR', 'u_fa') = 1
  and teste.notif22('u_fc', 'ASSINATURA_SENHA_LIBERAR', 'u_fa') = 0 and teste.notif22('m_admin', 'ASSINATURA_SENHA_LIBERAR', 'u_fa') = 0
  and teste.notif22('u_fa', 'ASSINATURA_SENHA_LIBERAR', 'u_fa') = 0,
  '[A1] S1: a criação avisa o próprio servidor e quem pode liberar (chefia imediata, direção, administração), mais ninguém');
-- [A1] TROCAR exige a senha de ASSINATURA atual (a de login não basta); o erro conta nos mesmos limites
select teste.falha22($q$select public.dfp_assinatura_definir_senha('{"senha_login":"Login#u_fa#2026","nova_senha":"736481"}'::jsonb)$q$,
  '22023', 'DFP_SENHA_ATUAL', '[A1] S1: trocar só com a senha de LOGIN é recusado (sem a senha de assinatura atual)');
do $$ declare r jsonb := public.dfp_assinatura_definir_senha('{"senha_login":"Login#u_fa#2026","senha_atual":"000001","nova_senha":"736481"}'::jsonb); begin
  perform teste.v22(r->>'status' = 'recusado' and r->>'codigo' = 'SENHA_INCORRETA' and (r->>'tentativas_restantes')::int = 4
    and (public.dfp_assinatura_minha_senha()->>'erros_seguidos')::int = 1 and teste.tentativas22('u_fa') = 1
    and teste.aud_det22('ASSINATURA_SENHA_ERRO', 'u_fa')->>'finalidade' = 'troca'
    and teste.pin_ok22('u_fa', '482915'),
    '[A1] S1: senha ATUAL errada (mesmo com a de login certa) → SENHA_INCORRETA, erro contado como na assinatura, senha não trocada: ' || r::text);
end $$;
do $$ declare r jsonb := public.dfp_assinatura_definir_senha('{"senha_atual":"482915","nova_senha":"736481","confirmacao":"736481"}'::jsonb); begin
  perform teste.v22(r->>'status' = 'ok' and r->>'acao' = 'trocada' and (r->>'aguardando_liberacao')::boolean
    and teste.aud22('ASSINATURA_SENHA_TROCADA', 'u_fa') = 1 and teste.aud_det22('ASSINATURA_SENHA_TROCADA', 'u_fa')->>'confirmacao' = 'senha_assinatura_atual'
    and (public.dfp_assinatura_minha_senha()->>'erros_seguidos')::int = 0,
    '[A1] S1: o próprio fiscal troca a senha com a senha de assinatura ATUAL (continua aguardando liberação): ' || r::text);
end $$;
-- [A1] liberação: só terceiro que pode gerir (nunca a própria), com motivo e trilha
select teste.falha22($q$select public.dfp_assinatura_liberar_senha('{"servidor_id":"u_fa","motivo":"Eu mesmo libero a minha."}'::jsonb)$q$,
  '42501', 'DFP_SEM_PERMISSAO', '[A1] S1: ninguém libera a própria senha');
select teste.como22('u_fc');
select teste.falha22($q$select public.dfp_assinatura_liberar_senha('{"servidor_id":"u_fa","motivo":"Colega fiscal liberando."}'::jsonb)$q$,
  '42501', 'DFP_SEM_PERMISSAO', '[A1] S1: colega fiscal não libera');
select teste.como22('m_admin');
select teste.falha22($q$select public.dfp_assinatura_liberar_senha('{"servidor_id":"u_fa","motivo":"Outro município liberando."}'::jsonb)$q$,
  '22023', 'DFP_SERVIDOR_NAO_ENCONTRADO', '[A1] S1: administração de outro município não alcança');
select teste.como22('u_coord');
select teste.v22((select bool_or(x->>'servidor_id' = 'u_fa' and (x->>'aguardando_liberacao')::boolean and (x->>'pode_liberar')::boolean
                             and x->>'criada_em' is not null) from jsonb_array_elements(public.dfp_assinatura_senhas_equipe()) x)
  and (select bool_or(x->>'servidor_id' = 'u_fa') from jsonb_array_elements(public.dfp_relatorio_pendencias()->'senhas_aguardando_liberacao') x),
  '[A1] S1: a chefia imediata vê a senha aguardando liberação (equipe e "Precisa de você")');
select teste.falha22($q$select public.dfp_assinatura_liberar_senha('{"servidor_id":"u_fa","motivo":"curto"}'::jsonb)$q$,
  '22023', 'DFP_MOTIVO', '[A1] S1: liberação exige motivo');
select teste.falha22($q$select public.dfp_assinatura_liberar_senha('[]'::jsonb)$q$, '22023', 'DFP_ENTRADA_INVALIDA', '[A1] S1: entrada inválida');
do $$ declare r jsonb := public.dfp_assinatura_liberar_senha('{"servidor_id":"u_fa","motivo":"Confirmei por telefone com a fiscal que foi ela."}'::jsonb);
              r2 jsonb := public.dfp_assinatura_liberar_senha('{"servidor_id":"u_fa","motivo":"Confirmei por telefone com a fiscal que foi ela."}'::jsonb); begin
  perform teste.v22(r->>'status' = 'ok' and (r->>'liberada')::boolean and not (r2->>'liberada')::boolean
    and teste.aud22('ASSINATURA_SENHA_LIBERADA', 'u_fa') = 1 and teste.aud_det22('ASSINATURA_SENHA_LIBERADA', 'u_fa')->>'por' = 'u_coord'
    and teste.aud_det22('ASSINATURA_SENHA_LIBERADA', 'u_fa')->>'papel' = 'coordenador'
    and teste.notif22('u_fa', 'ASSINATURA_SENHA_LIBERADA', 'u_fa') = 1
    and (select not bool_or(x->>'servidor_id' = 'u_fa') from jsonb_array_elements(public.dfp_relatorio_pendencias()->'senhas_aguardando_liberacao') x) is not true,
    '[A1] S1: a chefia imediata libera (motivo e trilha; avisa o servidor); liberar de novo não faz nada: ' || r::text);
end $$;
select teste.como22('u_fa');
select teste.v22(not (public.dfp_assinatura_minha_senha()->>'aguardando_liberacao')::boolean and public.dfp_assinatura_minha_senha()->>'liberada_em' is not null
  and public.dfp_assinatura_minha_senha()->>'liberada_por_nome' = 'COORD TESTE' and public.dfp_assinatura_minha_senha()->'liberadores' = 'null'::jsonb,
  '[A1] S1: liberada — minha_senha mostra quando e por quem');
select teste.como22('u_fb');
select public.dfp_assinatura_definir_senha('{"senha_login":"Login#u_fb#2026","nova_senha":"730184"}'::jsonb)->>'status' = 'ok';
select (teste.liberar22('u_fb', 'u_dir')->>'liberada')::boolean;
select teste.como22('u_coord');
select public.dfp_assinatura_definir_senha('{"senha_login":"Login#u_coord#2026","nova_senha":"615283"}'::jsonb)->>'status' = 'ok';
select teste.v22(not (select bool_or(x->>'id' = 'u_coord') from jsonb_array_elements(public.dfp_assinatura_minha_senha()->'liberadores') x)
  and teste.notif22('u_coord', 'ASSINATURA_SENHA_LIBERAR', 'u_coord') = 0 and teste.notif22('u_dir', 'ASSINATURA_SENHA_LIBERAR', 'u_coord') = 1,
  '[A1] S1: a senha do coordenador é liberada pela direção/administração (ele não está entre os próprios liberadores)');
select (teste.liberar22('u_coord', 'u_dir')->>'liberada')::boolean;
select teste.como22('m_fis');
select public.dfp_assinatura_definir_senha('{"senha_login":"Login#m_fis#2026","nova_senha":"508217"}'::jsonb)->>'status' = 'ok';
select (teste.liberar22('m_fis', 'm_admin')->>'liberada')::boolean;
-- limite da senha de login (5 erros em 15 min) e resumo de login indisponível (falha fechada)
select teste.como22('u_dir');
do $$ declare r jsonb; i int; begin
  for i in 1..5 loop r := public.dfp_assinatura_definir_senha('{"senha_login":"chute","nova_senha":"948172"}'::jsonb); end loop;
  r := public.dfp_assinatura_definir_senha('{"senha_login":"Login#u_dir#2026","nova_senha":"948172"}'::jsonb);
  perform teste.v22(r->>'codigo' = 'AGUARDE' and (r->>'aguarde_segundos')::int = 900 and (public.dfp_assinatura_minha_senha()->>'criada')::boolean = false,
    'S1: 5 erros da senha de login em 15 min → "aguarde" (até com a senha certa): ' || r::text);
end $$;
select teste.como22(null);
update auth.users set encrypted_password = '$argon2id$v=19$m=65536,t=3,p=4$ZmljdGljaW8$ZmljdGljaW8' where id = (select auth_user_id from public.dfp_servidores where id = 'u_fc');
select teste.como22('u_fc');
select teste.v22(public.dfp_assinatura_definir_senha('{"senha_login":"Login#u_fc#2026","nova_senha":"394857"}'::jsonb)->>'codigo' = 'SENHA_LOGIN_INDISPONIVEL',
  'S1: resumo de login que não é bcrypt (outro algoritmo/conta sem senha) → falha FECHADA (SENHA_LOGIN_INDISPONIVEL)');
-- ninguém lê o resumo
select teste.como22('u_fa');
select teste.falha22('select count(*) from app.assinatura_senhas', '42501', 'permission denied', 'S1: o próprio fiscal não lê a tabela de senhas');
select teste.como22('u_admin');
select teste.falha22('select resumo from app.assinatura_senhas', '42501', 'permission denied', 'S1: o administrador não lê a tabela de senhas');
select teste.falha22('select count(*) from app.assinatura_tentativas', '42501', 'permission denied', 'S1: nem a de tentativas');
select teste.v22(public.dfp_assinatura_senhas_equipe()::text !~ '\$2[abxy]\$' and public.dfp_assinatura_senhas_equipe()::text not like '%resumo%'
  and public.dfp_assinatura_minha_senha()::text not like '%resumo%', 'S1: nenhuma RPC devolve o resumo');
reset role;
set role service_role;
select teste.falha22('select count(*) from app.assinatura_senhas', '42501', 'permission denied', 'S1: nem o papel de serviço');
reset role;
set role anon;
select teste.falha22('select count(*) from app.assinatura_senhas', '42501', 'permission denied', 'S1: nem anon');
select teste.como22(null);
select teste.v22((select bool_and(not has_table_privilege(r, t, 'SELECT') and not has_table_privilege(r, t, 'UPDATE'))
                    from unnest(array['anon', 'authenticated', 'service_role']) r,
                         unnest(array['app.assinatura_senhas', 'app.assinatura_tentativas', 'app.assinatura_parametros']) t)
  and (select bool_and(c.relrowsecurity) from pg_class c where c.oid in ('app.assinatura_senhas'::regclass, 'app.assinatura_tentativas'::regclass))
  and not exists (select 1 from pg_policy p where p.polrelid in ('app.assinatura_senhas'::regclass, 'app.assinatura_tentativas'::regclass)),
  'S1: tabelas da senha sem privilégio para anon/authenticated/service_role, com RLS e sem política');
select teste.v22((select resumo ~ '^\$2a\$12\$' and extensions.crypt('736481', resumo) <> resumo
                     and extensions.crypt(app.assinatura_pin_material('u_fa', '736481'), resumo) = resumo
                     and extensions.crypt(app.assinatura_pin_material('u_fb', '736481'), resumo) <> resumo
                    from app.assinatura_senhas where servidor_id = 'u_fa'),
  'S1: resumo bcrypt custo 12 de HMAC(pimenta, servidor, senha) — a senha sozinha não confere, nem o mesmo número de outro servidor');
select teste.v22(teste.aud_contem22('482915') = 0 and teste.aud_contem22('736481') = 0 and teste.aud_contem22('Login#u_fa#2026') = 0
  and teste.aud_contem22('chute') = 0, 'S1: a trilha de auditoria nunca leva a senha de assinatura nem a de login');
select teste.v22((select count(*) from public.dfp_auditoria a where a.id > current_setting('t22.aud')::bigint and a.acao = 'ASSINATURA_SENHA_CRIADA'
                    and a.entidade_id = 'u_fa' and a.dispositivo_id = 'aparelho-t22' and a.latitude is null) = 1,
  'S1: contexto do aparelho na trilha (identificador), sem coordenada solta');

-- ------------------------------------------------------------------ S2. assinatura
select teste.esfriar22();   -- (a troca do S1 conferiu a senha atual: tentativa recente)
select teste.como22('u_fa');
do $$ declare r jsonb := public.dfp_relatorio_situacao('t22_a'); begin
  perform teste.v22((r->'eu'->>'pode_assinar')::boolean and r->'eu'->>'impedimento' is null and not (r->>'assinada')::boolean
    and (r->>'aguardando_assinatura')::boolean and r->>'conteudo_sha256' = teste.hash22('t22_a') and (r->'eu'->'senha'->>'criada')::boolean
    and r->'conteudo'->>'formato' = 'dfp-relatorio-1' and r->'conteudo'->>'ficha_id' = 't22_a'
    and (select array_agg(k order by k) from jsonb_object_keys(r->'conteudo'->'conteudo'->'fotos'->0) k) = array['caption', 'name', 'sha256', 'type']
    and not (r->'conteudo'->'conteudo' ?| array['validacaoStatus', 'coord', 'pdfPath', 'fiscalizacao', 'id'])
    and r->'conteudo'->'conteudo'->>'numeroFicha' = (teste.ficha22c('t22_a')->>'numero_ficha'),
    'S2: situação antes de assinar (pode assinar, resumo do servidor, conteúdo canônico sem as partes livres): ' || left(r::text, 200));
end $$;
select teste.v22(not (public.dfp_relatorio_situacao('d_leg1')->>'aguardando_assinatura')::boolean,
  'S2: ficha antiga (concluída antes da 2.14.2) não aparece como "aguardando assinatura"');
select teste.como22('u_coord');
select teste.falha22($q$select public.dfp_relatorio_assinar(teste.dados22('t22_a', '615283'))$q$, '42501', 'DFP_NAO_E_O_FISCAL',
  'S2: a chefia que vê a ficha (e tem senha) não assina pelo fiscal');
select teste.falha22($q$select public.dfp_relatorio_assinar(teste.dados22('t22_s', '615283'))$q$, '22023', 'DFP_SEM_FISCAL',
  'S2: ficha sem fiscal designado não é assinada (a chefia designa antes)');
select teste.como22('u_fb');
select teste.falha22($q$select public.dfp_relatorio_assinar(teste.dados22('t22_a', '730184'))$q$, '22023', 'DFP_FICHA_NAO_ENCONTRADA',
  'S2: fiscal que não vê a ficha: "ficha não encontrada"');
select teste.como22('u_fa');
select teste.falha22($q$select public.dfp_relatorio_assinar(teste.dados22('t22_e', '736481'))$q$, '22023', 'DFP_NAO_CONCLUIDA', 'S2: ficha não concluída');
select teste.falha22($q$select public.dfp_relatorio_assinar(teste.dados22('t22_x', '736481'))$q$, '22023', 'DFP_EVIDENCIA_SEM_RESUMO',
  'S2: foto ainda não enviada (sem resumo SHA-256) impede a assinatura');
select teste.falha22($q$select public.dfp_relatorio_assinar(teste.dados22('t22_a', '736481') - 'conteudo_sha256' - 'versao_ficha')$q$, '22023',
  'DFP_CONFERENCIA_AUSENTE', 'S2: sem a conferência (resumo/versão que o fiscal viu) não assina');
select teste.falha22($q$select public.dfp_relatorio_assinar(teste.dados22('t22_a', '736481', jsonb_build_object('conteudo_sha256', repeat('0', 64))))$q$,
  '22023', 'DFP_FICHA_ALTERADA', 'S2: resumo enviado pelo aparelho diferente do calculado no servidor → recusado');
select teste.falha22($q$select public.dfp_relatorio_assinar(teste.dados22('t22_a', '736481', '{"versao_ficha":999}'::jsonb))$q$,
  '22023', 'DFP_FICHA_ALTERADA', 'S2: versão da ficha diferente da gravada → recusado');
select teste.falha22($q$select public.dfp_relatorio_assinar(teste.dados22('t22_a', '736481', '{"confirmo":false}'::jsonb))$q$,
  '22023', 'DFP_DECLARACAO', 'S2: sem marcar "Confirmo que sou..." não assina');
select teste.falha22($q$select public.dfp_relatorio_assinar(teste.dados22('t22_a', '736481', '{"declaracao":"Confirmo que sou FISCAL C, matrícula 1.000.000-7, e assino este relatório."}'::jsonb))$q$,
  '22023', 'DFP_DECLARACAO', 'S2: declaração com nome/matrícula de outro servidor recusada');
select teste.falha22($q$select public.dfp_relatorio_assinar(teste.dados22('t22_a', '736481', '{"chave_idempotencia":"x y"}'::jsonb))$q$,
  '22023', 'DFP_ENTRADA_INVALIDA', 'S2: chave de idempotência fora do formato');
select teste.v22(teste.tentativas22('u_fa') = 0, 'S2: nenhuma recusa acima gastou tentativa de senha');
do $$ declare r jsonb := public.dfp_relatorio_assinar(teste.dados22('t22_a', '482915')); begin
  perform teste.v22(r->>'status' = 'recusado' and r->>'codigo' = 'SENHA_INCORRETA' and (r->>'tentativas_restantes')::int = 4
    and (public.dfp_assinatura_minha_senha()->>'erros_seguidos')::int = 1 and teste.assin22('t22_a') = '[]'::jsonb
    and teste.aud22('ASSINATURA_SENHA_ERRO', 'u_fa') = 2,   -- (o 1º foi a senha atual errada na troca, no S1)
    'S2: senha errada (a antiga, depois da troca) → recusado SENHA_INCORRETA sem exceção, erro contado, nada assinado: ' || r::text);
end $$;
select teste.como22('u_fc');
select teste.v22(public.dfp_relatorio_assinar(teste.dados22('t22_c', '394857'))->>'codigo' = 'SENHA_NAO_CRIADA',
  'S2: fiscal sem senha de assinatura → SENHA_NAO_CRIADA');
select teste.como22('u_fa');
do $$ declare r jsonb := public.dfp_relatorio_assinar(teste.dados22('t22_a', '736481',
          '{"chave_idempotencia":"t22-toque-0001","contexto":{"dispositivo_id":"aparelho-t22","user_agent":"Teste/22","lat":-22.9}}'::jsonb));
        a jsonb := r->'assinatura'; f jsonb := teste.ficha22c('t22_a'); begin
  perform teste.v22(r->>'status' = 'ok' and not (r->>'repetida')::boolean and (a->>'versao')::int = 1 and a->>'situacao' = 'valida'
    and a->>'codigo' ~ '^[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}$' and a->>'servidor_id' = 'u_fa'
    and a->>'servidor_nome' = 'FISCAL A' and a->>'servidor_matricula' = '1.000.000-3' and a->>'conteudo_sha256' = teste.hash22('t22_a')
    and (a->>'ficha_versao')::int = (f->>'versao')::int and a->>'numero_ficha' = f->>'numero_ficha'
    and a->>'bloco_pdf' like 'Assinado eletronicamente por FISCAL A, matrícula 1.000.000-3, em %' and a->>'bloco_pdf' like '%' || (a->>'codigo') || '%'
    and a->>'bloco_pdf' like '%sem validade pública%' and a->>'bloco_pdf' like '%SEI%'
    and (public.dfp_assinatura_minha_senha()->>'erros_seguidos')::int = 0,
    'S2: assinado (v1): servidor, nome e matrícula do momento, hora do servidor, versão, resumo do conteúdo, código, bloco do PDF: ' || left(r::text, 300));
  perform set_config('t22.cod1', a->>'codigo', false);
  perform set_config('t22.ass1', a->>'id', false);
end $$;
select teste.v22((select (x->>'registro_sha256') ~ '^[0-9a-f]{64}$' and x->>'chave_idempotencia' = 't22-toque-0001' from jsonb_array_elements(teste.assin22('t22_a')) x),
  'S2: o registro guarda o resumo do próprio registro e a chave de idempotência');
select teste.v22(teste.aud22('RELATORIO_ASSINADO', 't22_a') = 1
  and (select count(*) from public.dfp_auditoria a where a.id > current_setting('t22.aud')::bigint and a.acao = 'RELATORIO_ASSINADO'
         and a.entidade_id = 't22_a' and a.detalhes->>'codigo' = current_setting('t22.cod1') and a.user_agent = 'Teste/22' and a.latitude is null) = 1,
  'S2: assinatura na trilha (código, resumo, aparelho)');
do $$ declare r1 jsonb := public.dfp_relatorio_assinar(teste.dados22('t22_a', '000000', '{"chave_idempotencia":"t22-toque-0001"}'::jsonb));
              r2 jsonb := public.dfp_relatorio_assinar(teste.dados22('t22_a', '736481')); begin
  perform teste.v22(r1->>'status' = 'ok' and (r1->>'repetida')::boolean and r1->'assinatura'->>'id' = current_setting('t22.ass1')
    and r2->>'status' = 'ok' and (r2->>'repetida')::boolean and r2->'assinatura'->>'id' = current_setting('t22.ass1')
    and jsonb_array_length(teste.assin22('t22_a')) = 1 and teste.tentativas22('u_fa') = 2,
    'S2: toque duplo — mesma chave (nem confere a senha) ou mesma ficha sem chave → devolve a mesma assinatura, sem criar outra');
end $$;
select teste.falha22($q$select public.dfp_relatorio_assinar(teste.dados22('t22_m', '736481', '{"chave_idempotencia":"t22-toque-0001"}'::jsonb))$q$,
  '22023', 'DFP_CHAVE_REUSADA', 'S2: chave de idempotência de outra assinatura recusada');
-- leitura (RLS) e gravação direta
select teste.v22((select count(*) from public.dfp_relatorio_assinaturas where demanda_id = 't22_a') = 1, 'S2: o fiscal lê a assinatura da sua ficha');
-- [B6] leitura REST só das colunas que o app usa (carregarValidas); conteúdo, declaração, resumo do registro e chave ficam no servidor
select teste.v22((select count(*) from (select id, demanda_id, versao, codigo, situacao, servidor_id, servidor_nome, servidor_matricula, assinado_em,
                                               pdf_path, pdf_sha256 from public.dfp_relatorio_assinaturas where demanda_id = 't22_a' and situacao = 'valida') x) = 1
  and (select count(*) from (select id, demanda_id, assinatura_id, solicitante_id, situacao, criado_em, decidido_em from public.dfp_relatorio_pedidos) x) >= 0,
  '[B6] S2: as colunas lidas pelo app (carregarValidas) continuam legíveis');
do $$ declare c text; begin
  foreach c in array array['conteudo', 'declaracao', 'registro_sha256', 'chave_idempotencia', 'conteudo_sha256', 'tenant_id', '*'] loop
    perform teste.falha22(format('select %s from public.dfp_relatorio_assinaturas', c), '42501', 'permission denied',
      format('[B6] S2: REST não lê dfp_relatorio_assinaturas.%s', c));
  end loop;
  foreach c in array array['justificativa', 'motivo_decisao', 'decidido_por', '*'] loop
    perform teste.falha22(format('select %s from public.dfp_relatorio_pedidos', c), '42501', 'permission denied',
      format('[B6] S2: REST não lê dfp_relatorio_pedidos.%s (a RPC devolve a quem pode ver)', c));
  end loop;
end $$;
select teste.falha22($q$update public.dfp_relatorio_assinaturas set situacao = 'substituida' where demanda_id = 't22_a'$q$, '42501', 'permission denied',
  'S2: ninguém grava direto na tabela de assinaturas (REST)');
select teste.falha22($q$insert into public.dfp_relatorio_assinaturas (tenant_id, demanda_id, versao, servidor_id, servidor_nome, servidor_matricula, declaracao, ficha_versao, numero_ficha, conteudo, conteudo_sha256, codigo, registro_sha256) values ('niteroi-rj', 't22_m', 1, 'u_fa', 'x', 'x', 'x', 1, 'x', '{}', repeat('0', 64), 'AAAA-AAAA-AAAA', repeat('0', 64))$q$,
  '42501', 'permission denied', 'S2: nem insere assinatura sem a RPC');
select teste.falha22($q$delete from public.dfp_relatorio_assinaturas$q$, '42501', 'permission denied', 'S2: nem apaga');
select teste.como22('u_coord');
select teste.v22((select count(*) from public.dfp_relatorio_assinaturas where demanda_id = 't22_a') = 1, 'S2: a chefia da coordenação lê a assinatura');
select teste.como22('u_fb');
select teste.v22((select count(*) from public.dfp_relatorio_assinaturas where demanda_id = 't22_a') = 0, 'S2: fiscal de outra coordenação não lê');
-- registro do PDF
select teste.como22('u_coord');
select teste.falha22(format($q$select public.dfp_relatorio_registrar_pdf('{"codigo":"%s","pdf_sha256":"%s"}'::jsonb)$q$, current_setting('t22.cod1'), repeat('b', 64)),
  '42501', 'DFP_SEM_PERMISSAO', 'S2: só quem assinou registra o PDF');
select teste.como22('u_fa');
select teste.falha22(format($q$select public.dfp_relatorio_registrar_pdf('{"codigo":"%s","pdf_sha256":"xyz"}'::jsonb)$q$, current_setting('t22.cod1')),
  '22023', 'DFP_ENTRADA_INVALIDA', 'S2: resumo do PDF inválido');
select teste.falha22(format($q$select public.dfp_relatorio_registrar_pdf('{"codigo":"%s","pdf_sha256":"%s","pdf_path":"niteroi-rj/despachos/t22_b/r.pdf"}'::jsonb)$q$,
  current_setting('t22.cod1'), repeat('b', 64)), '22023', 'DFP_ENTRADA_INVALIDA', 'S2: caminho do PDF fora da pasta da ficha');
-- [B2] o PDF precisa estar no armazenamento, enviado pelo próprio signatário
select teste.falha22(format($q$select public.dfp_relatorio_registrar_pdf('{"codigo":"%s","pdf_sha256":"%s"}'::jsonb)$q$, current_setting('t22.cod1'), repeat('b', 64)),
  '22023', 'DFP_ENTRADA_INVALIDA', '[B2] S2: sem o caminho do PDF enviado não registra');
select teste.falha22(format($q$select public.dfp_relatorio_registrar_pdf('{"codigo":"%s","pdf_sha256":"%s","pdf_path":"niteroi-rj/despachos/t22_a/relatorio-v1.pdf"}'::jsonb)$q$,
  current_setting('t22.cod1'), repeat('b', 64)), '22023', 'DFP_PDF_NAO_ENCONTRADO', '[B2] S2: arquivo que não existe no armazenamento não é registrado');
select teste.objeto22('niteroi-rj/despachos/t22_a/de-outro.pdf', 'u_coord');
select teste.falha22(format($q$select public.dfp_relatorio_registrar_pdf('{"codigo":"%s","pdf_sha256":"%s","pdf_path":"niteroi-rj/despachos/t22_a/de-outro.pdf"}'::jsonb)$q$,
  current_setting('t22.cod1'), repeat('b', 64)), '22023', 'DFP_PDF_NAO_ENCONTRADO', '[B2] S2: arquivo enviado por OUTRO usuário não é registrado');
select teste.objeto22('niteroi-rj/despachos/t22_a/relatorio-v1.pdf', 'u_fa');
do $$ declare r jsonb := public.dfp_relatorio_registrar_pdf(jsonb_build_object('codigo', lower(current_setting('t22.cod1')), 'pdf_sha256', repeat('b', 64),
                                                                      'pdf_path', 'niteroi-rj/despachos/t22_a/relatorio-v1.pdf'));
              r2 jsonb := public.dfp_relatorio_registrar_pdf(jsonb_build_object('assinatura_id', current_setting('t22.ass1'), 'pdf_sha256', repeat('B', 64))); begin
  perform teste.v22(r->>'status' = 'ok' and not (r->>'repetida')::boolean and r->'assinatura'->>'pdf_sha256' = repeat('b', 64)
    and r->'assinatura'->>'pdf_path' = 'niteroi-rj/despachos/t22_a/relatorio-v1.pdf' and (r2->>'repetida')::boolean
    and teste.aud22('RELATORIO_PDF_REGISTRADO', 't22_a') = 1,
    'S2: o signatário registra o SHA-256 do PDF (repetir o mesmo resumo é aceito como repetição)');
end $$;
select teste.falha22(format($q$select public.dfp_relatorio_registrar_pdf('{"assinatura_id":"%s","pdf_sha256":"%s"}'::jsonb)$q$, current_setting('t22.ass1'), repeat('c', 64)),
  '22023', 'DFP_PDF_JA_REGISTRADO', 'S2: o PDF é registrado uma única vez');
select teste.como22(null);
select teste.falha22($q$update public.dfp_relatorio_assinaturas set conteudo_sha256 = repeat('0', 64) where demanda_id = 't22_a'$q$, '42501', 'permanente',
  'S2: nem o dono numa sessão comum altera o registro da assinatura');
select teste.falha22($q$update public.dfp_relatorio_assinaturas set pdf_sha256 = repeat('d', 64) where demanda_id = 't22_a'$q$, '42501', 'permanente',
  'S2: nem troca o resumo do PDF já registrado');
select teste.falha22($q$delete from public.dfp_relatorio_assinaturas where demanda_id = 't22_a'$q$, '42501', 'permanente', 'S2: nem apaga a assinatura');
reset role;
set role service_role;
select teste.falha22($q$update public.dfp_relatorio_assinaturas set situacao = 'substituida'$q$, '42501', 'permission denied', 'S2: nem o papel de serviço');
select teste.falha22($q$truncate public.dfp_relatorio_assinaturas cascade$q$, '42501', 'permission denied', 'S2: nem esvazia a tabela (TRUNCATE)');
select teste.como22(null);

-- ------------------------------------------------------------------ S3. trava da ficha assinada
select teste.como22('u_fa');
select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_a') || '{"relatorio":"Relatório alterado depois de assinado."}'::jsonb)$q$,
  '42501', 'DFP_FICHA_ASSINADA', 'S3: fiscal não altera o relatório assinado pelo app (dfp_salvar_demanda)');
select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_a') || jsonb_build_object('fotos', jsonb_set(teste.payload22('t22_a')->'fotos', '{0,caption}', '"Outra legenda"')))$q$,
  '42501', 'Pedir para alterar', 'S3: nem a legenda de uma foto');
select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_a') || jsonb_build_object('fotos', (teste.payload22('t22_a')->'fotos') || jsonb_build_array(jsonb_build_object('name', 'nova.jpg', 'sha256', repeat('e', 64)))))$q$,
  '42501', 'DFP_FICHA_ASSINADA', 'S3: nem acrescenta foto');
select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_a') || '{"campoNovoDoApp":"x"}'::jsonb)$q$,
  '42501', 'DFP_FICHA_ASSINADA', 'S3: chave nova do payload nasce travada (negação por padrão)');
select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_a') || '{"status":"Em atendimento"}'::jsonb)$q$,
  '42501', 'DFP_FICHA_ASSINADA', 'S3: nem reabre o status');
select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_a') - 'irregularidades')$q$,
  '42501', 'DFP_FICHA_ASSINADA', 'S3: nem remove constatação');
select teste.falha22($q$update public.dfp_demandas set razao_social = 'Outra Razão Social' where id = 't22_a'$q$,
  '42501', 'DFP_FICHA_ASSINADA', 'S3: REST direto do fiscal (coluna) recusado');
select teste.falha22($q$update public.dfp_demandas set payload = jsonb_set(payload, '{relatorio}', '"x"') where id = 't22_a'$q$,
  '42501', 'DFP_FICHA_ASSINADA', 'S3: REST direto do fiscal (payload) recusado');
do $$ declare v0 int := (teste.ficha22c('t22_a')->>'versao')::int; r jsonb; begin
  r := public.dfp_salvar_demanda(jsonb_set(teste.payload22('t22_a'), '{fotos,0,dataUrl}', '"data:image/jpeg;base64,AAAA"') || '{"_pendente":true,"_rascunhoTela":"x"}'::jsonb);
  r := public.dfp_salvar_demanda(jsonb_set(teste.payload22('t22_a'), '{fotos,0,width}', '1024') || '{"pdfPath":"niteroi-rj/despachos/t22_a/relatorio-v1.pdf"}'::jsonb);
  perform teste.v22((teste.ficha22c('t22_a')->>'versao')::int = v0 + 2 and teste.ficha22c('t22_a')->>'pdf_path' = 'niteroi-rj/despachos/t22_a/relatorio-v1.pdf'
    and teste.hash22('t22_a') = (teste.assin22('t22_a')->0->>'conteudo_sha256') and not (teste.payload22('t22_a') ?| array['_pendente', '_rascunhoTela'])
    and not (teste.payload22('t22_a')->'fotos'->0 ? 'dataUrl'),
    'S3: regravar a MESMA ficha (sincronização, com dataUrl/marcas do aparelho) e mudar só o PDF/dimensões da foto continua permitido');
end $$;
-- [M1] o que o app mostra e baixa de cada evidência: o arquivo (path) e a imagem embutida (dataUrl)
select teste.falha22($q$select public.dfp_salvar_demanda(jsonb_set(teste.payload22('t22_a'), '{fotos,0,path}', '"niteroi-rj/fotos/t22/outra.jpg"'))$q$,
  '42501', 'DFP_FICHA_ASSINADA', '[M1] S3: trocar o arquivo (path) de uma foto da ficha assinada é recusado');
select teste.falha22($q$update public.dfp_demandas set payload = jsonb_set(payload, '{fotos,0,path}', '""') where id = 't22_a'$q$,
  '42501', 'DFP_FICHA_ASSINADA', '[M1] S3: nem apagar o caminho');
select teste.falha22($q$update public.dfp_demandas set payload = jsonb_set(payload, '{fotos,0,dataUrl}', '"data:image/jpeg;base64,QkJCQg=="') where id = 't22_a'$q$,
  '42501', 'DFP_FICHA_ASSINADA', '[M1] S3: injetar outra imagem (dataUrl) pela API REST é recusado');
-- t22_p: foto com resumo e SEM arquivo ainda; uma imagem embutida gravada (REST) antes da assinatura
update public.dfp_demandas set payload = jsonb_set(payload, '{fotos,0,dataUrl}', '"data:image/jpeg;base64,QUFBQQ=="') where id = 't22_p';
select teste.v22(teste.payload22('t22_p')->'fotos'->0->>'dataUrl' = 'data:image/jpeg;base64,QUFBQQ==',
  '[M1] S3: o banco não tira o dataUrl numa gravação comum de ficha não assinada (fichas antigas continuam como estão)');
select teste.esfriar22();
select (public.dfp_relatorio_assinar(teste.dados22('t22_p', '736481'))->'assinatura'->>'versao')::int = 1;
select teste.falha22($q$update public.dfp_demandas set payload = jsonb_set(payload, '{fotos,0,dataUrl}', '"data:image/jpeg;base64,QkJCQg=="') where id = 't22_p'$q$,
  '42501', 'DFP_FICHA_ASSINADA', '[M1] S3: trocar a imagem embutida da ficha assinada é recusado');
select teste.falha22($q$select public.dfp_salvar_demanda(jsonb_set(teste.payload22('t22_p'), '{fotos,0,path}', '"niteroi-rj/t22_p/outro.jpg"'))$q$,
  '42501', 'DFP_FICHA_ASSINADA', '[M1] S3: arquivo ainda não enviado só recebe o caminho do próprio resumo (<município>/<ficha>/<sha256>.<ext>)');
select teste.falha22(format($q$select public.dfp_salvar_demanda(jsonb_set(teste.payload22('t22_p'), '{fotos,0,path}', '"niteroi-rj/t22_a/%s.jpg"'))$q$, repeat('a', 64)),
  '42501', 'DFP_FICHA_ASSINADA', '[M1] S3: nem o caminho de outra ficha');
select public.dfp_salvar_demanda(jsonb_set(teste.payload22('t22_p'), '{fotos,0,path}', to_jsonb('niteroi-rj/t22_p/' || repeat('a', 64) || '.jpg'))) is not null;
select teste.v22(teste.payload22('t22_p')->'fotos'->0->>'path' = 'niteroi-rj/t22_p/' || repeat('a', 64) || '.jpg'
  and not (teste.payload22('t22_p')->'fotos'->0 ? 'dataUrl') and teste.hash22('t22_p') = (teste.assin22('t22_p')->0->>'conteudo_sha256'),
  '[M1] S3: sincronizar depois do envio grava o caminho do arquivo (de vazio para o do resumo) e tira a imagem embutida — permitido');
select teste.falha22($q$update public.dfp_demandas set payload = jsonb_set(payload, '{fotos,0,dataUrl}', '"data:image/jpeg;base64,QUFBQQ=="') where id = 't22_p'$q$,
  '42501', 'DFP_FICHA_ASSINADA', '[M1] S3: a imagem embutida não volta (nem a mesma)');
select teste.falha22(format($q$update public.dfp_demandas set payload = jsonb_set(payload, '{fotos,0,path}', '"niteroi-rj/t22_p/%s.png"') where id = 't22_p'$q$, repeat('a', 64)),
  '42501', 'DFP_FICHA_ASSINADA', '[M1] S3: caminho já gravado não é trocado (nem por outra extensão)');
-- [B4] marcas do aparelho ("_") nunca são gravadas (o app leria um "_relatorio" falso como situação da assinatura)
with u as (update public.dfp_demandas set payload = payload || '{"_relatorio":{"assinada":true,"codigo":"FALS-OFAL-SOFA"},"_x":1}'::jsonb where id = 't22_m' returning 1)
select teste.v22((select count(*) from u) = 1 and not (teste.payload22('t22_m') ?| array['_relatorio', '_x']),
  '[B4] S3: "_relatorio" e outras marcas "_" gravadas pela API REST são descartadas (ficha não assinada)');
with u as (update public.dfp_demandas set payload = payload || '{"_relatorio":{"assinada":false}}'::jsonb where id = 't22_a' returning 1)
select teste.v22((select count(*) from u) = 1 and not (teste.payload22('t22_a') ? '_relatorio'), '[B4] S3: idem na ficha assinada (sem mudança: a trava não recusa)');
-- [M2] cópias de status, fiscal e número no payload (o app as lê)
select teste.falha22($q$update public.dfp_demandas set payload = payload || '{"status":"Em atendimento"}'::jsonb where id = 't22_a'$q$,
  '42501', 'DFP_FICHA_ASSINADA', '[M2] S3: payload.status da ficha assinada não muda pela API REST');
select teste.falha22($q$update public.dfp_demandas set payload = payload || '{"fiscalId":"u_fc"}'::jsonb where id = 't22_a'$q$,
  '42501', 'DFP_FICHA_ASSINADA', '[M2] S3: nem payload.fiscalId');
select teste.falha22($q$update public.dfp_demandas set payload = payload || '{"numeroFicha":"OUTRO-1"}'::jsonb where id = 't22_a'$q$,
  '42501', 'DFP_FICHA_ASSINADA', '[M2] S3: nem payload.numeroFicha');
with u as (update public.dfp_demandas set payload = payload || jsonb_build_object('status', status, 'fiscalId', fiscal_id, 'numeroFicha', numero_ficha)
             where id = 't22_a' returning 1)
select teste.v22((select count(*) from u) = 1, '[M2] S3: gravar o MESMO valor (o da coluna) continua livre');
select teste.como22('u_coord');
select teste.falha22($q$update public.dfp_demandas set payload = payload || '{"irregularidades":[]}'::jsonb where id = 't22_a'$q$,
  '42501', 'DFP_FICHA_ASSINADA', 'S3: REST direto da chefia recusado');
select teste.falha22($q$update public.dfp_demandas set fiscal_id = 'u_fc' where id = 't22_a'$q$,
  '42501', 'DFP_FICHA_ASSINADA', 'S3: redistribuir ficha assinada recusado (o signatário é o responsável)');
select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_a') || '{"relatorio":"Chefia reescreveu."}'::jsonb)$q$,
  '42501', 'DFP_FICHA_ASSINADA', 'S3: chefia pelo app também não altera');
do $$ declare r jsonb := public.dfp_salvar_demanda(teste.payload22('t22_a') || '{"validacaoStatus":"Validada","validacaoParecer":"Conferido pela chefia (t22)."}'::jsonb); begin
  perform teste.v22(teste.ficha22c('t22_a')->>'validacao_status' = 'Validada' and teste.hash22('t22_a') = (teste.assin22('t22_a')->0->>'conteudo_sha256'),
    'S3: a chefia VALIDA a ficha assinada (validação é livre; o conteúdo assinado continua igual)');
end $$;
select teste.como22('u_admin');
select teste.falha22($q$delete from public.dfp_demandas where id = 't22_a'$q$, '42501', 'DFP_FICHA_ASSINADA', 'S3: administrador não exclui ficha assinada (REST)');
select teste.v22((public.dfp_admin_salvar_coordenacao('Licenciamento T22', 'Licenciamento')) is not null
  and (public.dfp_admin_salvar_coordenacao('Licenciamento', 'Licenciamento T22')) is not null
  and teste.ficha22c('t22_a')->>'coordenacao' = 'Licenciamento' and teste.payload22('t22_a')->>'coord' = 'Licenciamento',
  'S3: renomear coordenação (que regrava as fichas) não esbarra em ficha assinada');
reset role;
set role service_role;
select teste.falha22($q$update public.dfp_demandas set bairro = 'Icaraí' where id = 't22_a'$q$, '42501', 'DFP_FICHA_ASSINADA', 'S3: papel de serviço recusado');
select teste.como22(null);
select teste.falha22($q$update public.dfp_demandas set payload = payload || '{"relatorio":"rotina"}'::jsonb where id = 't22_a'$q$,
  '42501', 'DFP_FICHA_ASSINADA', 'S3: rotina sem sessão (dono do banco) recusada');
select teste.falha22($q$delete from public.dfp_demandas where id = 't22_a'$q$, '42501', 'DFP_FICHA_ASSINADA', 'S3: nem exclui');
update public.dfp_demandas set payload = payload || '{"fiscalizacao":"posturas"}'::jsonb where id = 't22_a';
select teste.v22(teste.payload22('t22_a')->>'fiscalizacao' = 'posturas', 'S3: ajuste do departamento (sistema) continua livre');
select teste.como22('u_fa');
with u as (update public.dfp_demandas set payload = payload || '{"relatorio":"Ajuste em ficha antiga (t22)."}'::jsonb where id = 'd_leg1' returning 1)
select teste.v22((select count(*) from u) = 1, 'S3: ficha ANTIGA (nunca assinada) continua editável');
with u as (update public.dfp_demandas set payload = payload || '{"relatorio":"Ajuste antes de assinar."}'::jsonb where id = 't22_m' returning 1)
select teste.v22((select count(*) from u) = 1, 'S3: ficha nova ainda não assinada continua editável');
-- [I1] ficha CONCLUÍDA aguardando assinatura não passa a outro fiscal continuando concluída (o novo assinaria o texto do outro)
select teste.como22('u_coord');
select teste.falha22($q$update public.dfp_demandas set fiscal_id = 'u_fc', payload = payload || '{"fiscalId":"u_fc"}'::jsonb where id = 't22_i'$q$,
  '22023', 'DFP_REDISTRIBUICAO_CONCLUIDA', '[I1] S3: redistribuir ficha concluída aguardando assinatura (REST da chefia) é recusado');
select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_i') || '{"fiscalId":"u_fc"}'::jsonb)$q$,
  '22023', 'DFP_REDISTRIBUICAO_CONCLUIDA', '[I1] S3: nem pelo app (dfp_salvar_demanda)');
select public.dfp_salvar_demanda(teste.payload22('t22_s') || '{"fiscalId":"u_fa"}'::jsonb) is not null;
select teste.v22(teste.ficha22c('t22_s')->>'fiscal_id' = 'u_fa', '[I1] S3: designar o PRIMEIRO fiscal de ficha concluída sem fiscal continua permitido');
select public.dfp_salvar_demanda(teste.payload22('t22_i') || '{"fiscalId":"u_fc","status":"Em atendimento"}'::jsonb) is not null;
select teste.v22(teste.ficha22c('t22_i')->>'fiscal_id' = 'u_fc' and teste.ficha22c('t22_i')->>'status' = 'Em atendimento',
  '[I1] S3: reabrindo a ficha (status diferente de "Concluída") na mesma gravação, a chefia redistribui');
select teste.como22('u_fa');

-- ------------------------------------------------------------------ S4. validação só depois da assinatura (regra 7)
select teste.como22('u_coord');
select teste.v22(not (public.dfp_relatorio_situacao('t22_b')->'eu'->>'pode_validar')::boolean
  and (public.dfp_relatorio_situacao('d_leg1')->'eu'->>'pode_validar')::boolean,
  'S4: eu.pode_validar = falso na ficha nova não assinada e verdadeiro na ficha concluída antes da vigência');
select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_b') || '{"validacaoStatus":"Validada"}'::jsonb)$q$,
  '22023', 'DFP_AGUARDANDO_ASSINATURA', 'S4: ficha concluída depois da vigência e NUNCA assinada não é validada (app 2.14.1 ou chamada direta)');
select teste.falha22($q$update public.dfp_demandas set validacao_status = 'Validada', payload = payload || '{"validacaoStatus":"Validada"}'::jsonb where id = 't22_b'$q$,
  '22023', 'DFP_AGUARDANDO_ASSINATURA', 'S4: nem pelo REST da chefia');
select teste.falha22($q$select public.dfp_salvar_demanda(teste.ficha22('t22_nv', '{"fiscalId":"u_fa","validacaoStatus":"Validada"}'))$q$,
  '22023', 'DFP_AGUARDANDO_ASSINATURA', 'S4: nem ficha NOVA gravada já como "Validada"');
select teste.v22(teste.ficha22c('t22_b')->>'validacao_status' is distinct from 'Validada' and teste.ficha22c('t22_nv') is null,
  'S4: nada foi gravado nas recusas');
select public.dfp_salvar_demanda(teste.payload22('d_leg1') || '{"validacaoStatus":"Validada","validacaoParecer":"Ficha antiga (t22)."}'::jsonb) is not null;
select teste.v22(teste.ficha22c('d_leg1')->>'validacao_status' = 'Validada',
  'S4: ficha concluída ANTES da vigência (antiga, nunca assinada) continua podendo ser validada');
select public.dfp_salvar_demanda(teste.payload22('t22_e') || '{"validacaoStatus":"Validada","validacaoParecer":"Validada em atendimento (t22)."}'::jsonb) is not null;
select teste.v22(teste.ficha22c('t22_e')->>'validacao_status' = 'Validada' and teste.ficha22c('t22_e')->>'status' = 'Em atendimento',
  'S4: ficha ainda NÃO concluída continua podendo ser validada, como sempre (não há relatório a assinar)');
select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_e') || '{"status":"Concluída"}'::jsonb)$q$,
  '22023', 'DFP_AGUARDANDO_ASSINATURA', 'S4: mas concluir a ficha já "Validada" sem assinatura é recusado (não fica validada e concluída sem relatório assinado)');
select teste.falha22($q$update public.dfp_demandas set status = 'Concluída', payload = payload || '{"status":"Concluída"}'::jsonb where id = 't22_e'$q$,
  '22023', 'DFP_AGUARDANDO_ASSINATURA', 'S4: nem pelo REST da chefia');
select teste.v22(teste.ficha22c('t22_e')->>'status' = 'Em atendimento', 'S4: nada foi gravado');

-- ------------------------------------------------------------------ S5. pedido para alterar
select teste.falha22($q$select public.dfp_relatorio_pedir_alteracao('{"demanda_id":"t22_a","justificativa":"A chefia quer mudar o texto."}'::jsonb)$q$,
  '42501', 'DFP_SEM_PERMISSAO', 'S5: só o fiscal responsável pede');
select teste.como22('u_fa');
select teste.falha22($q$select public.dfp_relatorio_pedir_alteracao('{"demanda_id":"t22_m","justificativa":"Ficha não assinada ainda."}'::jsonb)$q$,
  '22023', 'DFP_NAO_ASSINADA', 'S5: ficha não assinada não precisa de pedido');
select teste.falha22($q$select public.dfp_relatorio_pedir_alteracao('{"demanda_id":"t22_a","justificativa":"  Corrigir númer  "}'::jsonb)$q$,
  '22023', 'DFP_JUSTIFICATIVA', 'S5: justificativa com 14 caracteres recusada');
do $$ declare r jsonb := public.dfp_relatorio_pedir_alteracao('{"demanda_id":"t22_a","justificativa":"Corrigir número"}'::jsonb); begin
  perform teste.v22(r->>'status' = 'ok' and r->'pedido'->>'situacao' = 'pendente' and r->'pedido'->>'justificativa' = 'Corrigir número'
    and r->'decisores' = '[{"id":"u_coord","nome":"COORD TESTE","papel":"coordenador"}]'::jsonb,
    'S5: pedido com 15 caracteres aceito; decide a chefia imediata (coordenador da coordenação): ' || r::text);
  perform set_config('t22.ped1', r->'pedido'->>'id', false);
end $$;
select teste.v22((public.dfp_relatorio_pedir_alteracao('{"demanda_id":"t22_a","justificativa":"Corrigir número"}'::jsonb)->>'repetido')::boolean,
  'S5: repetir o mesmo pedido (toque duplo) devolve o pendente');
select teste.falha22($q$select public.dfp_relatorio_pedir_alteracao('{"demanda_id":"t22_a","justificativa":"Outro pedido para a mesma ficha."}'::jsonb)$q$,
  '22023', 'DFP_PEDIDO_PENDENTE', 'S5: um pedido pendente por ficha');
select teste.falha22($q$insert into public.dfp_relatorio_pedidos (tenant_id, demanda_id, assinatura_id, solicitante_id, justificativa) select tenant_id, demanda_id, id, servidor_id, 'Pedido direto pela API REST.' from public.dfp_relatorio_assinaturas where demanda_id = 't22_a'$q$,
  '42501', 'permission denied', 'S5: ninguém cria pedido sem a RPC');
do $$ declare r jsonb := public.dfp_relatorio_situacao('t22_a'); begin
  perform teste.v22(r->'pedido_pendente'->>'id' = current_setting('t22.ped1') and not (r->'eu'->>'pode_pedir_alteracao')::boolean
    and (r->'eu'->>'pode_cancelar_pedido')::boolean and not (r->'eu'->>'pode_decidir_pedido')::boolean, 'S5: situação do fiscal com pedido pendente');
end $$;
select teste.falha22(format($q$select public.dfp_relatorio_decidir_pedido('{"pedido_id":"%s","autorizar":true,"motivo":"Eu mesmo autorizo."}'::jsonb)$q$, current_setting('t22.ped1')),
  '42501', 'DFP_SEM_PERMISSAO', 'S5: ninguém decide o próprio pedido');
select teste.como22('u_fc');
select teste.falha22(format($q$select public.dfp_relatorio_decidir_pedido('{"pedido_id":"%s","autorizar":true,"motivo":"Colega autorizando."}'::jsonb)$q$, current_setting('t22.ped1')),
  '42501', 'DFP_SEM_PERMISSAO', 'S5: colega fiscal não decide');
select teste.v22(public.dfp_relatorio_pedidos_pendentes() = '[]'::jsonb, 'S5: fiscal não recebe a lista de pedidos da equipe');
select teste.como22('u_dir');
select teste.falha22(format($q$select public.dfp_relatorio_decidir_pedido('{"pedido_id":"%s","autorizar":true,"motivo":"Direção autorizando."}'::jsonb)$q$, current_setting('t22.ped1')),
  '42501', 'DFP_SEM_PERMISSAO', 'S5: a direção NÃO decide com a chefia imediata presente');
select teste.v22((select bool_and(not (x->>'pode_decidir')::boolean) and count(*) = 1 from jsonb_array_elements(public.dfp_relatorio_pedidos_pendentes()) x
                   where x->>'demanda_id' = 't22_a'), 'S5: a direção vê o pedido, sem poder decidir (acompanhamento)');
select teste.como22('u_admin');
select teste.falha22(format($q$select public.dfp_relatorio_decidir_pedido('{"pedido_id":"%s","autorizar":true,"motivo":"Admin autorizando."}'::jsonb)$q$, current_setting('t22.ped1')),
  '42501', 'DFP_SEM_PERMISSAO', 'S5: a administração também não (chefia presente)');
select teste.como22('m_admin');
select teste.falha22(format($q$select public.dfp_relatorio_decidir_pedido('{"pedido_id":"%s","autorizar":true,"motivo":"Outro município."}'::jsonb)$q$, current_setting('t22.ped1')),
  '22023', 'DFP_PEDIDO_NAO_ENCONTRADO', 'S5: outro município: "pedido não encontrado"');
select teste.v22(public.dfp_relatorio_pedidos_pendentes() = '[]'::jsonb, 'S5: outro município não vê os pedidos');
select teste.como22('u_coord');
select teste.v22((select count(*) = 1 and bool_and((x->>'pode_decidir')::boolean) and bool_and(x->>'solicitante_matricula' = '1.000.000-3')
                    from jsonb_array_elements(public.dfp_relatorio_pedidos_pendentes()) x where x->>'demanda_id' = 't22_a')
  and (public.dfp_relatorio_situacao('t22_a')->'eu'->>'pode_decidir_pedido')::boolean,
  'S5: a chefia imediata lista o pedido da equipe e pode decidir');
select teste.falha22($q$update public.dfp_relatorio_pedidos set situacao = 'autorizado'$q$, '42501', 'permission denied', 'S5: nem a chefia decide pela API REST');
select teste.falha22(format($q$select public.dfp_relatorio_decidir_pedido('{"pedido_id":"%s","autorizar":true,"motivo":"ok"}'::jsonb)$q$, current_setting('t22.ped1')),
  '22023', 'DFP_MOTIVO', 'S5: decisão exige motivo');
select teste.falha22(format($q$select public.dfp_relatorio_decidir_pedido('{"pedido_id":"%s","motivo":"Motivo suficiente."}'::jsonb)$q$, current_setting('t22.ped1')),
  '22023', 'DFP_ENTRADA_INVALIDA', 'S5: decisão exige autorizar true/false');
do $$ declare r jsonb := public.dfp_relatorio_decidir_pedido(jsonb_build_object('pedido_id', current_setting('t22.ped1'), 'autorizar', true,
                                                                        'motivo', 'Correção de endereço procedente.'));
              a jsonb := teste.assin22('t22_a')->0; s jsonb := public.dfp_relatorio_situacao('t22_a'); begin
  perform teste.v22(r->>'status' = 'ok' and (r->>'destravada')::boolean and (r->>'validacao_reaberta')::boolean
    and r->'pedido'->>'situacao' = 'autorizado' and r->'pedido'->>'decidido_por' = 'u_coord'
    and a->>'situacao' = 'substituida' and a->>'substituida_motivo' = 'alteracao_autorizada' and a->>'substituida_pedido_id' = current_setting('t22.ped1')
    and a->>'pdf_sha256' = repeat('b', 64) and teste.ficha22c('t22_a')->>'validacao_status' = 'Pendente'
    and not (s->>'assinada')::boolean and not (s->>'travada')::boolean and (s->>'aguardando_nova_assinatura')::boolean
    and not (s->'eu'->>'pode_validar')::boolean
    and teste.aud22('RELATORIO_ALTERACAO_PEDIDA', 't22_a') = 1 and teste.aud22('RELATORIO_ALTERACAO_AUTORIZADA', 't22_a') = 1
    and teste.aud22('RELATORIO_DESTRAVADO', 't22_a') = 1,
    'S5: chefia autoriza → assinatura v1 "substituída" (PDF antigo preservado), ficha validada volta a Pendente e destrava; tudo na trilha');
end $$;
select teste.falha22(format($q$select public.dfp_relatorio_decidir_pedido('{"pedido_id":"%s","autorizar":false,"motivo":"Decidindo de novo."}'::jsonb)$q$, current_setting('t22.ped1')),
  '22023', 'DFP_PEDIDO_DECIDIDO', 'S5: pedido decidido não é decidido de novo');
select teste.como22(null);
select teste.falha22(format($q$update public.dfp_relatorio_pedidos set motivo_decisao = 'reescrito' where id = '%s'$q$, current_setting('t22.ped1')),
  '42501', 'permanente', 'S5: pedido decidido é permanente (nem o dono altera)');
select teste.como22('u_fa');
select public.dfp_salvar_demanda(teste.payload22('t22_a') || '{"relatorio":"Relatório corrigido (endereço).","endereco":"Rua Fictícia, 222"}'::jsonb) is not null;
select teste.v22(teste.payload22('t22_a')->>'endereco' = 'Rua Fictícia, 222', 'S5: destravada, o fiscal corrige a ficha');
-- 2.14.4 (2ª revisão de segurança, item 4): antes de assinar de novo, o fiscal vê o que mudou desde a versão assinada
select teste.v22((select m->>'versao' = '1' and m->>'motivo' = 'alteracao_autorizada'
                         and m->'campos' @> '[{"campo": "endereco", "depois": "Rua Fictícia, 222"}]'::jsonb
                         and m->'campos' @> '[{"campo": "relatorio", "depois": "Relatório corrigido (endereço)."}]'::jsonb
                         and not (m->'campos' @> '[{"campo": "razaoSocial"}]'::jsonb)
                    from (select public.dfp_relatorio_situacao('t22_a')->'mudancas_desde_assinada' as m) x),
  'S5 (2.14.4): a situação lista o que mudou desde a v1 assinada (endereço e relatório), e só isso');
select teste.como22('u_coord');
select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_a') || '{"validacaoStatus":"Validada"}'::jsonb)$q$,
  '22023', 'DFP_AGUARDANDO_ASSINATURA', 'S5: ficha destravada não é validada antes da nova assinatura do fiscal');
select teste.como22('u_fa');
select teste.esfriar22();
select teste.falha22(format($q$select public.dfp_relatorio_assinar(teste.dados22('t22_a', '736481', '{"conteudo_sha256":"%s"}'::jsonb) - 'versao_ficha')$q$,
  teste.assin22('t22_a')->0->>'conteudo_sha256'), '22023', 'DFP_FICHA_ALTERADA', 'S5: assinar com o resumo da v1 (tela velha) é recusado');
do $$ declare r jsonb := public.dfp_relatorio_assinar(teste.dados22('t22_a', '736481', '{"chave_idempotencia":"t22-toque-0002"}'::jsonb));
              h jsonb := public.dfp_relatorio_situacao('t22_a')->'historico'; begin
  perform teste.v22(r->>'status' = 'ok' and (r->'assinatura'->>'versao')::int = 2 and r->'assinatura'->>'codigo' <> current_setting('t22.cod1')
    and jsonb_array_length(h) = 2 and h->0->>'situacao' = 'valida' and h->1->>'situacao' = 'substituida' and (h->1->>'versao')::int = 1
    and h->1->>'pdf_sha256' = repeat('b', 64),
    'S5: o fiscal assina de novo → versão 2 (novo código); histórico com a v1 substituída e o PDF antigo');
  perform set_config('t22.cod2', r->'assinatura'->>'codigo', false);
end $$;
select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_a') || '{"relatorio":"Mais uma mudança."}'::jsonb)$q$,
  '42501', 'DFP_FICHA_ASSINADA', 'S5: destravou UMA vez — assinada de novo, trava de novo');
-- recusa
do $$ declare p jsonb := public.dfp_relatorio_pedir_alteracao('{"demanda_id":"t22_a","justificativa":"Quero trocar a legenda da foto da fachada."}'::jsonb); begin
  perform set_config('t22.ped2', p->'pedido'->>'id', false);
end $$;
select teste.como22('u_coord');
select teste.v22(public.dfp_relatorio_decidir_pedido(jsonb_build_object('pedido_id', current_setting('t22.ped2'), 'autorizar', false,
                   'motivo', 'Legenda está adequada; manter.'))->'pedido'->>'situacao' = 'recusado'
  and (public.dfp_relatorio_situacao('t22_a')->>'assinada')::boolean and teste.aud22('RELATORIO_ALTERACAO_RECUSADA', 't22_a') = 1,
  'S5: recusa com motivo — a ficha continua assinada e travada');
-- cancelamento
select teste.como22('u_fa');
do $$ declare p jsonb := public.dfp_relatorio_pedir_alteracao('{"demanda_id":"t22_a","justificativa":"Incluir observação sobre o horário de funcionamento."}'::jsonb); begin
  perform set_config('t22.ped3', p->'pedido'->>'id', false);
end $$;
select teste.como22('u_coord');
select teste.falha22(format($q$select public.dfp_relatorio_cancelar_pedido('{"pedido_id":"%s"}'::jsonb)$q$, current_setting('t22.ped3')),
  '22023', 'DFP_PEDIDO_NAO_ENCONTRADO', 'S5: só o solicitante cancela');
select teste.como22('u_fa');
select teste.v22(public.dfp_relatorio_cancelar_pedido(jsonb_build_object('pedido_id', current_setting('t22.ped3')))->'pedido'->>'situacao' = 'cancelado'
  and teste.aud22('RELATORIO_ALTERACAO_CANCELADA', 't22_a') = 1, 'S5: o fiscal cancela o próprio pedido');
select teste.como22('u_coord');
select teste.falha22(format($q$select public.dfp_relatorio_decidir_pedido('{"pedido_id":"%s","autorizar":true,"motivo":"Tarde demais aqui."}'::jsonb)$q$, current_setting('t22.ped3')),
  '22023', 'DFP_PEDIDO_DECIDIDO', 'S5: pedido cancelado não é decidido');
-- ausência da chefia imediata: a direção decide; sem direção presente, a administração
select teste.como22('u_fa');
do $$ declare p jsonb := public.dfp_relatorio_pedir_alteracao('{"demanda_id":"t22_a","justificativa":"Ajustar o nome fantasia do estabelecimento."}'::jsonb); begin
  perform set_config('t22.ped4', p->'pedido'->>'id', false);
end $$;
select teste.como22(null);
insert into public.dfp_disponibilidade (servidor_id, tenant_id, status, observacao, atualizado_por) values ('u_coord', 'niteroi-rj', 'INDISPONIVEL', 'Licença (t22)', 'u_admin');
select teste.v22(teste.decisores22('u_fa') = array['u_dir'], 'S5: coordenador indisponível → decide a direção');
select teste.como22('u_coord');
select teste.falha22(format($q$select public.dfp_relatorio_decidir_pedido('{"pedido_id":"%s","autorizar":true,"motivo":"Decidindo de licença."}'::jsonb)$q$, current_setting('t22.ped4')),
  '42501', 'DFP_SEM_PERMISSAO', 'S5: a chefia ausente não decide');
select teste.como22('u_dir');
select teste.v22((public.dfp_relatorio_situacao('t22_a')->'eu'->>'pode_decidir_pedido')::boolean
  and public.dfp_relatorio_decidir_pedido(jsonb_build_object('pedido_id', current_setting('t22.ped4'), 'autorizar', false,
        'motivo', 'Não há necessidade de ajuste.'))->'pedido'->>'decidido_papel' = 'diretor',
  'S5: na ausência da chefia imediata, a direção decide');
select teste.como22(null);
delete from public.dfp_disponibilidade where servidor_id = 'u_coord';
insert into public.dfp_ferias (tenant_id, servidor_id, inicio, fim, status) values ('niteroi-rj', 'u_coord', app.hoje('niteroi-rj') - 1, app.hoje('niteroi-rj') + 5, 'APROVADA');
select teste.v22(teste.decisores22('u_fa') = array['u_dir'], 'S5: coordenador em férias aprovadas → decide a direção');
insert into public.dfp_ferias (tenant_id, servidor_id, inicio, fim, status) values ('niteroi-rj', 'u_dir', app.hoje('niteroi-rj'), app.hoje('niteroi-rj') + 5, 'APROVADA');
select teste.v22(teste.decisores22('u_fa') = array['u_admin'], 'S5: coordenador e direção ausentes → a administração');
update public.dfp_ferias set status = 'CANCELADA' where servidor_id in ('u_coord', 'u_dir') and status = 'APROVADA';
select teste.v22(teste.decisores22('u_fa') = array['u_coord'] and teste.decisores22('u_fb') = array['u_dir']
  and teste.decisores22('u_coord') = array['u_dir'] and teste.decisores22('u_dir') = array['u_admin'] and teste.decisores22('u_admin') = array['u_dir']
  and teste.decisores22('m_fis') = array['m_admin'],
  'S5: cadeia — fiscal → coordenador da coordenação (fiscal sem coordenador → direção); coordenador → direção; direção → administração; admin → direção');

-- ------------------------------------------------------------------ S6. devolução da chefia
select teste.como22('u_fa');
do $$ declare p jsonb := public.dfp_relatorio_pedir_alteracao('{"demanda_id":"t22_a","justificativa":"Corrigir o prazo concedido ao estabelecimento."}'::jsonb); begin
  perform set_config('t22.ped5', p->'pedido'->>'id', false);
end $$;
select teste.como22('u_coord');
select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_a') || '{"validacaoStatus":"Não Validada","validacaoParecer":"Refazer."}'::jsonb)$q$,
  '22023', 'DFP_PARECER_DEVOLUCAO', '[B1] S6: devolver ficha ASSINADA exige parecer de 15+ caracteres (a devolução destrava o relatório)');
select teste.falha22($q$update public.dfp_demandas set validacao_status = 'Não Validada', payload = (payload || '{"validacaoStatus":"Não Validada"}'::jsonb) - 'validacaoParecer' where id = 't22_a'$q$,
  '22023', 'DFP_PARECER_DEVOLUCAO', '[B1] S6: nem pela API REST sem parecer');
select public.dfp_salvar_demanda(teste.payload22('t22_a') || '{"validacaoStatus":"Não Validada","validacaoParecer":"Faltou descrever a irregularidade."}'::jsonb) is not null;
select teste.v22(teste.aud_det22('RELATORIO_DESTRAVADO_DEVOLUCAO', 't22_a')->>'por' = 'u_coord'
  and teste.aud_det22('RELATORIO_DESTRAVADO_DEVOLUCAO', 't22_a')->>'papel' = 'coordenador'
  and teste.aud_det22('RELATORIO_DESTRAVADO_DEVOLUCAO', 't22_a')->>'parecer' = 'Faltou descrever a irregularidade.'
  and teste.assin22('t22_a')->1->>'substituida_por' = 'u_coord',
  '[B1/B5] S6: a trilha da devolução leva quem devolveu (o servidor da SESSÃO), o papel e o parecer');
select teste.v22((teste.assin22('t22_a')->1->>'situacao') = 'substituida' and (teste.assin22('t22_a')->1->>'substituida_motivo') = 'devolucao_chefia'
  and (select x->>'situacao' = 'cancelado' and x->>'decidido_papel' = 'devolucao' from jsonb_array_elements(teste.ped22('t22_a')) x where x->>'id' = current_setting('t22.ped5'))
  and teste.aud22('RELATORIO_DESTRAVADO_DEVOLUCAO', 't22_a') = 1 and not (public.dfp_relatorio_situacao('t22_a')->>'assinada')::boolean,
  'S6: devolução ("Não Validada") destrava sem pedido: v2 substituída (devolução), pedido pendente encerrado, trilha');
select teste.como22('u_fa');
select teste.esfriar22();
select teste.falha22($q$select public.dfp_relatorio_assinar(teste.dados22('t22_a', '736481', '{"chave_idempotencia":"t22-toque-0002"}'::jsonb))$q$,
  '22023', 'DFP_ASSINATURA_SUBSTITUIDA', '[B3] S6: repetir a chave da assinatura v2 (já substituída pela devolução) não volta como "ok"');
select teste.objeto22('niteroi-rj/despachos/t22_a/relatorio-v2.pdf', 'u_fa');
select teste.falha22(format($q$select public.dfp_relatorio_registrar_pdf('{"codigo":"%s","pdf_sha256":"%s","pdf_path":"niteroi-rj/despachos/t22_a/relatorio-v2.pdf"}'::jsonb)$q$,
  current_setting('t22.cod2'), repeat('d', 64)), '22023', 'DFP_ASSINATURA_SUBSTITUIDA', '[B2] S6: PDF não é registrado para assinatura substituída');
select teste.v22(teste.tentativas22('u_fa') = 0, '[B3] S6: as recusas acima não gastaram tentativa de senha');
select teste.falha22($q$select public.dfp_relatorio_assinar(teste.dados22('t22_a', '736481'))$q$, '22023', 'DFP_DEVOLVIDA',
  'S6: devolvida, o fiscal corrige e conclui antes de assinar');
select public.dfp_salvar_demanda(teste.payload22('t22_a') || '{"relatorio":"Relatório corrigido após devolução: irregularidade descrita."}'::jsonb) is not null;
select teste.v22((public.dfp_relatorio_assinar(teste.dados22('t22_a', '736481'))->'assinatura'->>'versao')::int = 3
  and jsonb_array_length(teste.assin22('t22_a')) = 3, 'S6: corrigida e reenviada → nova assinatura (v3)');
select teste.como22('u_coord');
select public.dfp_salvar_demanda(teste.payload22('t22_a') || '{"validacaoStatus":"Validada","validacaoParecer":"Agora sim."}'::jsonb) is not null;
select teste.v22(teste.ficha22c('t22_a')->>'validacao_status' = 'Validada', 'S6: a chefia valida a v3 (ordem: assinar → validar)');
-- [A2] a chefia que é a fiscal da ficha não devolve nem valida a PRÓPRIA ficha (destravaria sem pedido / autovalidação)
select teste.esfriar22();
select teste.como22('u_coord');
select (public.dfp_relatorio_assinar(teste.dados22('t22_cf', '615283'))->'assinatura'->>'versao')::int = 1;
select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_cf') || '{"validacaoStatus":"Não Validada","validacaoParecer":"Quero corrigir o meu próprio relatório."}'::jsonb)$q$,
  '42501', 'DFP_PROPRIA_FICHA', '[A2] S6: a chefia que é a fiscal da ficha não DEVOLVE a própria ficha assinada (o caminho é "Pedir para alterar")');
select teste.falha22($q$update public.dfp_demandas set validacao_status = 'Não Validada', payload = payload || '{"validacaoStatus":"Não Validada","validacaoParecer":"Devolução pela API REST."}'::jsonb where id = 't22_cf'$q$,
  '42501', 'DFP_PROPRIA_FICHA', '[A2] S6: nem pela API REST');
select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_cf') || '{"validacaoStatus":"Validada","validacaoParecer":"Autovalidação."}'::jsonb)$q$,
  '42501', 'DFP_PROPRIA_FICHA', '[A2] S6: nem VALIDA a própria ficha');
select teste.v22((teste.assin22('t22_cf')->0->>'situacao') = 'valida' and teste.ficha22c('t22_cf')->>'validacao_status' = 'Pendente', '[A2] S6: nada foi gravado');
select public.dfp_salvar_demanda(teste.payload22('t22_ce') || '{"validacaoStatus":"Validada","validacaoParecer":"Fora do regime (t22)."}'::jsonb) is not null;
select teste.v22(teste.ficha22c('t22_ce')->>'validacao_status' = 'Validada',
  '[A2] S6: fora do regime da assinatura (ficha não concluída) nada muda');
select teste.como22('u_dir');
select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_cf') || '{"validacaoStatus":"Não Validada","validacaoParecer":"Refazer."}'::jsonb)$q$,
  '22023', 'DFP_PARECER_DEVOLUCAO', '[B1] S6: a direção também precisa do parecer');
select public.dfp_salvar_demanda(teste.payload22('t22_cf') || '{"validacaoStatus":"Não Validada","validacaoParecer":"Descrever melhor a irregularidade constatada."}'::jsonb) is not null;
select teste.v22(teste.assin22('t22_cf')->0->>'situacao' = 'substituida' and teste.assin22('t22_cf')->0->>'substituida_por' = 'u_dir'
  and teste.aud_det22('RELATORIO_DESTRAVADO_DEVOLUCAO', 't22_cf')->>'papel' = 'diretor',
  '[A2] S6: quem devolve a ficha da chefia é a chefia DELA (direção), com o papel na trilha');
-- [M4] a chefia que é a fiscal da ficha devolvida corrige e reenvia: volta a "Pendente" (antes ficava "Não Validada" e não assinava)
select teste.como22('u_coord');
select public.dfp_salvar_demanda(teste.payload22('t22_cf') || '{"relatorio":"Irregularidade descrita com detalhes (t22)."}'::jsonb) is not null;
select teste.v22(teste.ficha22c('t22_cf')->>'validacao_status' = 'Pendente' and teste.payload22('t22_cf')->>'validacaoStatus' = 'Pendente',
  '[M4] S6: ficha "Não Validada" regravada "Concluída" pela PRÓPRIA fiscal (papel coordenador) volta a "Pendente"');
select teste.esfriar22();
select teste.v22((public.dfp_relatorio_assinar(teste.dados22('t22_cf', '615283'))->'assinatura'->>'versao')::int = 2,
  '[M4] S6: e assina de novo (v2)');
select teste.como22('u_dir');
select public.dfp_salvar_demanda(teste.payload22('t22_cf') || '{"validacaoStatus":"Validada","validacaoParecer":"Conferido pela direção (t22)."}'::jsonb) is not null;
select teste.v22(teste.ficha22c('t22_cf')->>'validacao_status' = 'Validada', '[A2] S6: a direção valida a ficha da chefia');

-- ------------------------------------------------------------------ S7. bloqueio, limites por tempo, desbloqueio e zeramento
select teste.como22('u_fb');
select teste.esfriar22();
do $$ declare r jsonb; i int; v text := ''; begin
  for i in 1..4 loop
    r := public.dfp_relatorio_assinar(teste.dados22('t22_fb', '000001'));
    v := v || (r->>'tentativas_restantes');
  end loop;
  r := public.dfp_relatorio_assinar(teste.dados22('t22_fb', '000001'));
  perform teste.v22(v = '4321' and r->>'codigo' = 'SENHA_BLOQUEADA' and (public.dfp_assinatura_minha_senha()->>'bloqueada')::boolean
    and teste.aud22('ASSINATURA_SENHA_BLOQUEADA', 'u_fb') = 1, 'S7: 5 erros SEGUIDOS → assinatura bloqueada (restantes 4,3,2,1)');
  r := public.dfp_relatorio_assinar(teste.dados22('t22_fb', '730184'));
  perform teste.v22(r->>'codigo' = 'SENHA_BLOQUEADA' and teste.assin22('t22_fb') = '[]'::jsonb, 'S7: bloqueada, nem a senha certa assina');
  r := public.dfp_assinatura_definir_senha('{"senha_atual":"730184","nova_senha":"920374"}'::jsonb);
  perform teste.v22(r->>'status' = 'recusado' and r->>'codigo' = 'SENHA_BLOQUEADA'
    and teste.pin_ok22('u_fb', '730184'),
    '[A1] S7: bloqueada, nem troca a senha (nem com a senha atual certa) — trocar não desbloqueia: ' || r::text);
end $$;
select teste.falha22($q$select public.dfp_assinatura_desbloquear_senha('{"servidor_id":"u_fb","motivo":"Eu mesmo desbloqueio."}'::jsonb)$q$,
  '42501', 'DFP_SEM_PERMISSAO', 'S7: ninguém desbloqueia a própria');
select teste.como22('u_fa');
select teste.falha22($q$select public.dfp_assinatura_desbloquear_senha('{"servidor_id":"u_fb","motivo":"Colega desbloqueando."}'::jsonb)$q$,
  '42501', 'DFP_SEM_PERMISSAO', 'S7: colega fiscal não desbloqueia');
select teste.como22('u_coord');
select teste.falha22($q$select public.dfp_assinatura_desbloquear_senha('{"servidor_id":"u_fb","motivo":"Coordenador de outra coordenação."}'::jsonb)$q$,
  '42501', 'DFP_SEM_PERMISSAO', 'S7: coordenador de OUTRA coordenação não desbloqueia');
select teste.v22((select bool_and(x->>'papel' = 'fiscal' and x->>'coord' = 'Licenciamento') and bool_or(x->>'servidor_id' = 'u_fa')
                    and bool_or(x->>'servidor_id' = 'u_fc') and not bool_or(x->>'servidor_id' in ('u_fb', 'u_dir', 'u_coord', 'u_admin', 'u_f16o'))
                    from jsonb_array_elements(public.dfp_assinatura_senhas_equipe()) x),
  'S7: a chefia vê (e desbloqueia) só os fiscais da sua coordenação');
select teste.como22('m_admin');
select teste.falha22($q$select public.dfp_assinatura_desbloquear_senha('{"servidor_id":"u_fb","motivo":"Outro município desbloqueando."}'::jsonb)$q$,
  '22023', 'DFP_SERVIDOR_NAO_ENCONTRADO', 'S7: administração de outro município não alcança');
select teste.como22('u_dir');
select teste.falha22($q$select public.dfp_assinatura_desbloquear_senha('{"servidor_id":"u_fb","motivo":"curto"}'::jsonb)$q$,
  '22023', 'DFP_MOTIVO', 'S7: desbloqueio exige motivo');
select teste.v22((public.dfp_assinatura_desbloquear_senha('{"servidor_id":"u_fb","motivo":"Servidor confirmou identidade pessoalmente."}'::jsonb)->>'desbloqueada')::boolean
  and teste.aud22('ASSINATURA_SENHA_DESBLOQUEADA', 'u_fb') = 1, 'S7: a direção desbloqueia (fiscal sem coordenador), com motivo e registro');
select teste.como22('u_fb');
select teste.esfriar22();
select teste.v22(public.dfp_assinatura_definir_senha('{"senha_atual":"730184","nova_senha":"920374"}'::jsonb)->>'acao' = 'trocada',
  '[A1] S7: desbloqueado, troca a senha (com a senha atual)');
select teste.v22((public.dfp_relatorio_assinar(teste.dados22('t22_fb', '920374'))->'assinatura'->>'versao')::int = 1,
  'S7: e assina com a senha nova');
-- [A1] o erro da senha atual na troca conta nos mesmos erros seguidos: o 5º bloqueia
select teste.como22(null);
update app.assinatura_senhas set erros_seguidos = 4 where servidor_id = 'u_coord';
select teste.como22('u_coord');
select teste.esfriar22();
do $$ declare r jsonb := public.dfp_assinatura_definir_senha('{"senha_atual":"000001","nova_senha":"592047"}'::jsonb); begin
  perform teste.v22(r->>'codigo' = 'SENHA_BLOQUEADA' and (public.dfp_assinatura_minha_senha()->>'bloqueada')::boolean
    and teste.aud_det22('ASSINATURA_SENHA_BLOQUEADA', 'u_coord')->>'finalidade' = 'troca',
    '[A1] S7: 5º erro seguido na TROCA (senha atual errada) bloqueia a assinatura: ' || r::text);
end $$;
select teste.como22('u_dir');
select (public.dfp_assinatura_desbloquear_senha('{"servidor_id":"u_coord","motivo":"Coordenador confirmou a identidade."}'::jsonb)->>'desbloqueada')::boolean;
-- limite por minuto e por 24 h (antes de conferir; não conta erro)
select teste.como22(null);
insert into app.assinatura_tentativas (servidor_id, tenant_id, tipo, ok) select 'u_fa', 'niteroi-rj', 'assinatura', true from generate_series(1, 5);
select teste.como22('u_fa');
do $$ declare r jsonb := public.dfp_relatorio_assinar(teste.dados22('t22_m', '736481')); begin
  perform teste.v22(r->>'codigo' = 'AGUARDE' and (r->>'aguarde_segundos')::int = 60 and (public.dfp_assinatura_minha_senha()->>'erros_seguidos')::int = 0
    and teste.assin22('t22_m') = '[]'::jsonb, 'S7: mais de 5 tentativas no minuto → "aguarde" (sem contar erro, sem assinar)');
end $$;
select teste.esfriar22();
select teste.como22(null);
insert into app.assinatura_tentativas (servidor_id, tenant_id, tipo, ok, em) select 'u_fa', 'niteroi-rj', 'assinatura', false, clock_timestamp() - interval '2 hours' from generate_series(1, 15);
select teste.como22('u_fa');
select teste.v22(public.dfp_relatorio_assinar(teste.dados22('t22_m', '736481'))->>'aguarde_segundos' = '3600',
  'S7: 15 erros em 24 h (mesmo com desbloqueios no meio) → "aguarde"');
select teste.esfriar22();
-- a chefia imediata desbloqueia o fiscal da coordenação
select teste.como22(null);
update app.assinatura_senhas set bloqueada_em = now(), erros_seguidos = 5 where servidor_id = 'u_fa';
select teste.como22('u_coord');
select teste.v22((public.dfp_assinatura_desbloquear_senha('{"servidor_id":"u_fa","motivo":"Fiscal da equipe, identidade conferida."}'::jsonb)->>'desbloqueada')::boolean,
  'S7: a chefia imediata (coordenador) desbloqueia o fiscal da coordenação');
-- zerar
select teste.falha22($q$select public.dfp_assinatura_zerar_senha('{"servidor_id":"u_fa","motivo":"Coordenador tentando zerar."}'::jsonb)$q$,
  '42501', 'DFP_SEM_PERMISSAO', 'S7: só a administração zera');
select teste.como22('u_dir');
select teste.falha22($q$select public.dfp_assinatura_zerar_senha('{"servidor_id":"u_fa","motivo":"Direção tentando zerar."}'::jsonb)$q$,
  '42501', 'DFP_SEM_PERMISSAO', 'S7: nem a direção');
select teste.como22('u_admin');
select teste.falha22($q$select public.dfp_assinatura_zerar_senha('{"servidor_id":"u_admin","motivo":"Zerando a minha própria."}'::jsonb)$q$,
  '42501', 'DFP_SEM_PERMISSAO', 'S7: o administrador não zera a própria (troca com a senha de assinatura atual)');
select teste.falha22($q$select public.dfp_assinatura_zerar_senha('{"servidor_id":"u_fa","motivo":"curto"}'::jsonb)$q$, '22023', 'DFP_MOTIVO', 'S7: zerar exige motivo');
select teste.v22((public.dfp_assinatura_zerar_senha('{"servidor_id":"u_fa","motivo":"Servidor relatou suspeita de vazamento."}'::jsonb)->>'zerada')::boolean
  and teste.aud22('ASSINATURA_SENHA_ZERADA', 'u_fa') = 1 and not (teste.senha22('u_fa')->>'tem_resumo')::boolean
  and teste.senha22('u_fa')->>'liberada_em' is null and (teste.aud_det22('ASSINATURA_SENHA_ZERADA', 'u_fa')->>'estava_liberada')::boolean,
  'S7: a administração zera a senha de outro (com motivo e registro)');
select public.dfp_assinatura_definir_senha('{"senha_login":"Login#u_admin#2026","nova_senha":"839164","servidor_id":"u_fa"}'::jsonb)->>'status' = 'ok';
select teste.v22(not (teste.senha22('u_fa')->>'tem_resumo')::boolean and (teste.senha22('u_admin')->>'tem_resumo')::boolean,
  'S7: o administrador não define a senha de outro (a RPC só mexe na de quem chama)');
select teste.como22('u_fa');
select teste.v22(public.dfp_relatorio_assinar(teste.dados22('t22_m', '736481'))->>'codigo' = 'SENHA_NAO_CRIADA'
  and public.dfp_assinatura_minha_senha()->>'zerada_em' is not null, 'S7: zerada, a senha antiga não vale mais');
select teste.v22(public.dfp_assinatura_definir_senha('{"senha_login":"Login#u_fa#2026","nova_senha":"619374"}'::jsonb)->>'acao' = 'criada',
  'S7: o próprio fiscal cria outra (com a senha de login)');
select teste.esfriar22();
select teste.v22(public.dfp_relatorio_assinar(teste.dados22('t22_m', '619374'))->>'codigo' = 'SENHA_AGUARDANDO_LIBERACAO'
  and teste.notif22('u_coord', 'ASSINATURA_SENHA_LIBERAR', 'u_fa') = 2,
  '[A1] S7: criada depois de zerada, a senha volta a aguardar liberação (e avisa a chefia de novo)');
select (teste.liberar22('u_fa', 'u_coord')->>'liberada')::boolean;

-- ------------------------------------------------------------------ S8. isolamento, visibilidade, verificação interna, sandbox, anon
select teste.como22('m_fis');
select teste.esfriar22();
do $$ declare r jsonb := public.dfp_relatorio_assinar(teste.dados22('t22_mn', '508217')); begin
  perform teste.v22(r->>'status' = 'ok', 'S8: fiscal de Manaus assina a ficha dele');
  perform set_config('t22.codm', r->'assinatura'->>'codigo', false);
end $$;
select teste.como22('m_admin');
select teste.falha22($q$select public.dfp_relatorio_situacao('t22_a')$q$, '22023', 'DFP_FICHA_NAO_ENCONTRADA', 'S8: outro município não consulta a ficha');
select teste.v22(public.dfp_relatorio_verificar(current_setting('t22.cod1')) = '{"encontrada":false}'::jsonb
  and (select count(*) from public.dfp_relatorio_assinaturas) = 1 and (select count(*) from public.dfp_relatorio_pedidos) = 0
  and (public.dfp_relatorio_verificar(current_setting('t22.codm'))->>'encontrada')::boolean,
  'S8: outro município não verifica nem lê assinaturas/pedidos de Niterói (vê só as suas)');
select teste.como22('u_admin');
select teste.v22(public.dfp_relatorio_verificar(current_setting('t22.codm')) = '{"encontrada":false}'::jsonb
  and (select count(*) from public.dfp_relatorio_assinaturas where demanda_id = 't22_mn') = 0,
  'S8: e Niterói não vê as de Manaus');
select teste.como22('u_fb');
select teste.v22(public.dfp_relatorio_verificar(current_setting('t22.cod2')) = '{"encontrada":false}'::jsonb
  and public.dfp_relatorio_verificar('ZZZZ-ZZZZ-ZZZZ') = '{"encontrada":false}'::jsonb and public.dfp_relatorio_verificar('x') = '{"encontrada":false}'::jsonb,
  'S8: quem não vê a ficha recebe a mesma resposta de código inexistente (sem oráculo)');
select teste.falha22($q$select public.dfp_relatorio_situacao('t22_a')$q$, '22023', 'DFP_FICHA_NAO_ENCONTRADA', 'S8: nem a situação');
select teste.como22('u_coord');
do $$ declare r jsonb := public.dfp_relatorio_verificar(lower(replace(current_setting('t22.cod1'), '-', '')), repeat('b', 64));
              r2 jsonb := public.dfp_relatorio_verificar(current_setting('t22.cod1'), repeat('c', 64)); begin
  perform teste.v22((r->>'encontrada')::boolean and r->'assinatura'->>'situacao' = 'substituida' and (r->>'pdf_confere')::boolean
    and not (r->>'conteudo_atual_confere')::boolean and not (r2->>'pdf_confere')::boolean and r->'ficha'->>'demanda_id' = 't22_a',
    'S8: verificação interna por código (com ou sem hífen): v1 substituída, PDF confere/não confere, conteúdo atual mudou');
end $$;
select teste.como22('u_sandbox_mplaranja');
select teste.falha22($q$select public.dfp_relatorio_situacao('t22_a')$q$, '42501', 'sandbox', 'S8: usuário de testes (sandbox) recusado');
select teste.falha22($q$select public.dfp_assinatura_definir_senha('{}'::jsonb)$q$, '42501', 'sandbox', 'S8: sandbox não cria senha');
select teste.v22((select count(*) from public.dfp_relatorio_assinaturas) = 0 and (select count(*) from public.dfp_relatorio_pedidos) = 0,
  'S8: sandbox não lê assinaturas nem pedidos');
reset role;
set role anon;
select teste.falha22($q$select public.dfp_relatorio_verificar('ABCD-EFGH-JKLM')$q$, '42501', 'permission denied', 'S8: anon não chama a verificação (não é validador público)');
select teste.falha22($q$select count(*) from public.dfp_relatorio_assinaturas$q$, '42501', 'permission denied', 'S8: anon não lê assinaturas');
select teste.como22(null);
-- [B5] devolução sem sessão de servidor (rotina, dono do banco): não é atribuída ao último editor — fica nula, a trilha diz "sistema"
update public.dfp_demandas set validacao_status = 'Não Validada',
       payload = payload || '{"validacaoStatus":"Não Validada","validacaoParecer":"Devolução por rotina interna (t22)."}'::jsonb where id = 't22_mn';
select teste.v22(teste.assin22('t22_mn')->0->>'situacao' = 'substituida' and teste.assin22('t22_mn')->0->>'substituida_por' is null
  and teste.ficha22c('t22_mn')->>'atualizado_por' = 'm_fis'
  and teste.aud_det22('RELATORIO_DESTRAVADO_DEVOLUCAO', 't22_mn')->>'por' = 'sistema'
  and teste.aud_det22('RELATORIO_DESTRAVADO_DEVOLUCAO', 't22_mn')->>'papel' = 'sistema',
  '[B5] S8: devolução sem sessão: substituida_por nulo e trilha "sistema" (não herda o último editor, m_fis)');

-- ------------------------------------------------------------------ S9. pendências
select teste.como22('u_fa');
do $$ declare r jsonb := public.dfp_relatorio_pendencias(); begin
  perform teste.v22((select array_agg(x->>'demanda_id') from jsonb_array_elements(r->'aguardando_assinatura') x) @> array['t22_b', 't22_m', 't22_x']
    and not (select array_agg(x->>'demanda_id') from jsonb_array_elements(r->'aguardando_assinatura') x) && array['t22_a', 't22_e', 'd_leg1', 't22_c']
    and jsonb_array_length(r->'meus_pedidos') = 5, 'S9: "Precisa de você": fichas concluídas aguardando assinatura (não as antigas nem a assinada): ' || left(r::text, 200));
end $$;
select teste.como22('u_coord');
select public.dfp_salvar_demanda(teste.payload22('t22_a') || '{"validacaoStatus":"Não Validada","validacaoParecer":"Nova devolução (t22)."}'::jsonb) is not null;
select teste.como22('u_fa');
select teste.v22((select x->>'motivo' from jsonb_array_elements(public.dfp_relatorio_pendencias()->'aguardando_assinatura') x where x->>'demanda_id' = 't22_a') = 'devolucao_chefia',
  'S9: ficha devolvida aparece aguardando a nova assinatura, com o motivo');

-- ------------------------------------------------------------------ S10. catálogo
select teste.como22(null);
select teste.v22((select bool_and(p.prosecdef and p.proconfig @> array['search_path=""'] and not has_function_privilege('anon', p.oid, 'EXECUTE')
                                  and not has_function_privilege('service_role', p.oid, 'EXECUTE') and has_function_privilege('authenticated', p.oid, 'EXECUTE')
                                  and not exists (select 1 from aclexplode(p.proacl) a where a.grantee = 0))
                         and count(*) = 15
                    from pg_proc p where p.oid in ('public.dfp_assinatura_definir_senha(jsonb)'::regprocedure, 'public.dfp_assinatura_minha_senha()'::regprocedure,
      'public.dfp_assinatura_desbloquear_senha(jsonb)'::regprocedure, 'public.dfp_assinatura_zerar_senha(jsonb)'::regprocedure,
      'public.dfp_assinatura_senhas_equipe()'::regprocedure, 'public.dfp_relatorio_assinar(jsonb)'::regprocedure,
      'public.dfp_relatorio_registrar_pdf(jsonb)'::regprocedure, 'public.dfp_relatorio_pedir_alteracao(jsonb)'::regprocedure,
      'public.dfp_relatorio_cancelar_pedido(jsonb)'::regprocedure, 'public.dfp_relatorio_decidir_pedido(jsonb)'::regprocedure,
      'public.dfp_relatorio_situacao(text)'::regprocedure, 'public.dfp_relatorio_pedidos_pendentes()'::regprocedure,
      'public.dfp_relatorio_pendencias()'::regprocedure, 'public.dfp_relatorio_verificar(text, text)'::regprocedure,
      'public.dfp_assinatura_liberar_senha(jsonb)'::regprocedure)),
  'S10: 15 RPCs (com a liberação da senha [A1]): SECURITY DEFINER, search_path vazio, só authenticated executa (nem PUBLIC, anon ou papel de serviço)');
select teste.v22((select p.prosecdef and p.proconfig @> array['search_path=""'] and not has_function_privilege('authenticated', p.oid, 'EXECUTE')
                         and not has_function_privilege('anon', p.oid, 'EXECUTE') and has_function_privilege('service_role', p.oid, 'EXECUTE')
                         and not exists (select 1 from aclexplode(p.proacl) a where a.grantee = 0)
                    from pg_proc p where p.oid = 'public.dfp_srv_assinatura_tentativas_expurgar()'::regprocedure),
  '[B7] S10: expurgo das tentativas só para o dono (pg_cron) e o papel de serviço');
select teste.v22((select bool_and(p.proconfig @> array['search_path=""'] and not has_function_privilege('authenticated', p.oid, 'EXECUTE')
                                  and not has_function_privilege('anon', p.oid, 'EXECUTE') and not has_function_privilege('service_role', p.oid, 'EXECUTE'))
                         and count(*) >= 35
                    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname = 'app' and (p.proname like 'relatorio\_%' or p.proname like 'assinatura\_%' or p.proname = 'json_canonico')),
  'S10: funções internas fora do alcance de authenticated/anon/papel de serviço, com search_path vazio');
select teste.v22((select bool_and(c.relrowsecurity and exists (select 1 from pg_trigger t where t.tgrelid = c.oid and t.tgname = 'zz_trava_sandbox')
                                  and not has_table_privilege('anon', c.oid, 'SELECT') and not has_table_privilege('authenticated', c.oid, 'INSERT')
                                  and not has_table_privilege('authenticated', c.oid, 'UPDATE') and not has_table_privilege('authenticated', c.oid, 'DELETE')
                                  and not has_table_privilege('service_role', c.oid, 'UPDATE') and not has_table_privilege('authenticated', c.oid, 'SELECT')
                                  and has_any_column_privilege('authenticated', c.oid, 'SELECT') and not has_any_column_privilege('anon', c.oid, 'SELECT'))
                    from pg_class c where c.oid in ('public.dfp_relatorio_assinaturas'::regclass, 'public.dfp_relatorio_pedidos'::regclass)),
  'S10: tabelas novas com RLS, trava do sandbox, só leitura (por coluna [B6]) para authenticated, nada para anon/papel de serviço');
select teste.v22((select array_agg(a.attname::text order by a.attname) from pg_attribute a
                   where a.attrelid = 'public.dfp_relatorio_assinaturas'::regclass and a.attnum > 0 and not a.attisdropped
                     and has_column_privilege('authenticated', a.attrelid, a.attnum, 'SELECT'))
                 = array['assinado_em', 'codigo', 'demanda_id', 'id', 'pdf_path', 'pdf_sha256', 'servidor_id', 'servidor_matricula', 'servidor_nome', 'situacao', 'versao']
  and (select array_agg(a.attname::text order by a.attname) from pg_attribute a
        where a.attrelid = 'public.dfp_relatorio_pedidos'::regclass and a.attnum > 0 and not a.attisdropped
          and has_column_privilege('authenticated', a.attrelid, a.attnum, 'SELECT'))
      = array['assinatura_id', 'criado_em', 'decidido_em', 'demanda_id', 'id', 'situacao', 'solicitante_id'],
  '[B6] S10: colunas legíveis pela API REST = exatamente as do app');
select teste.v22((select string_agg(t.tgname, ',' order by t.tgname) from pg_trigger t where t.tgrelid = 'public.dfp_demandas'::regclass and not t.tgisinternal
                    and t.tgtype & 2 = 2 and t.tgtype & 1 = 1) like '%dfp_demandas_zz_trava_assinatura'
  and not exists (select 1 from pg_trigger t where t.tgrelid = 'public.dfp_demandas'::regclass and not t.tgisinternal and t.tgtype & 2 = 2 and t.tgtype & 1 = 1
                    and t.tgname > 'dfp_demandas_zz_trava_assinatura' and t.tgname <> 'zz_trava_sandbox'),
  'S10: a trava é o ÚLTIMO gatilho BEFORE de linha da ficha (vê o valor final que os outros gatilhos calculam)');
select teste.v22((select string_agg(t.tgname, ',' order by t.tgname) from pg_trigger t where t.tgrelid = 'public.dfp_demandas'::regclass and not t.tgisinternal
                    and t.tgname like 'dfp_demandas_zz_%') = 'dfp_demandas_zz_assinatura_ajustes,dfp_demandas_zz_assinatura_devolucao,dfp_demandas_zz_trava_assinatura'
  and (select t.tgtype & 2 = 2 and t.tgtype & 4 = 4 and t.tgtype & 16 = 16 from pg_trigger t where t.tgrelid = 'public.dfp_demandas'::regclass and t.tgname = 'dfp_demandas_zz_assinatura_ajustes'),
  '[B4/M4] S10: o gatilho de ajustes (BEFORE INSERT/UPDATE) roda logo antes da trava');

-- ------------------------------------------------------------------ S11. JSON canônico (mesmo vetor do contrato, conferido com a referência JavaScript)
select teste.v22(app.json_canonico($j${"b":[1,2.5,true,null,"x\"y\n\t\u0001/é\\"],"a":{"z":"","Z":-0.25,"n":1000},"ç":"ã","�":"r","😀":"e","A b":[],"o":{}}$j$::jsonb)
                   = $t${"A b":[],"a":{"Z":-0.25,"n":1000,"z":""},"b":[1,2.5,true,null,"x\"y\n\t\u0001/é\\"],"o":{},"ç":"ã","�":"r","😀":"e"}$t$
  and app.sha256_hex(app.json_canonico($j${"b":[1,2.5,true,null,"x\"y\n\t\u0001/é\\"],"a":{"z":"","Z":-0.25,"n":1000},"ç":"ã","�":"r","😀":"e","A b":[],"o":{}}$j$::jsonb))
                   = '20b43cd29d329464b6a429da97b96d1855fcda632c0e446fe1d0839d2f46e868'
  and app.json_canonico('[1.50,-0.0,10.0,1e3,0.000100,-22.9012345]'::jsonb) = '[1.5,0,10,1000,0.0001,-22.9012345]',
  'S11: JSON canônico e SHA-256 iguais ao vetor da referência JavaScript (ordem por ponto de código, escapes, números sem zeros à direita)');

-- ------------------------------------------------------------------ S12. migração reaplicada 2x com dados
select teste.como22(null);
select set_config('t22.vig', (select valor #>> '{}' from app.assinatura_parametros where chave = 'vigencia_desde'), false);
select set_config('t22.pim', encode(app.segredo('dfp_assinatura_pepper'), 'hex'), false);
select set_config('t22.notif', (select count(*)::text from public.dfp_notificacoes where tipo like 'ASSINATURA_SENHA_%'), false);
-- [B7] pg_cron SIMULADO (o banco de testes não tem a extensão; some no rollback): a migração agenda o expurgo diário onde há
-- pg_cron. Já existe um job de mesmo nome com outro horário (agendamento antigo) e um job alheio.
create schema cron;
create table cron.job (jobid bigserial primary key, schedule text not null, command text not null, jobname text, active boolean not null default true);
create function cron.schedule(job_name text, schedule text, command text) returns bigint language sql as $$
  insert into cron.job (jobname, schedule, command) values (job_name, schedule, command) returning jobid $$;   -- sem "upsert": duplicaria
create function cron.unschedule(job_id bigint) returns boolean language sql as $$ delete from cron.job where jobid = job_id returning true $$;
insert into cron.job (jobname, schedule, command) values ('dfp-assinatura-tentativas-expurgo', '0 0 * * *', 'select 1'), ('dfp-outro-job-22', '7 4 1 * *', 'select 2');
set client_min_messages = warning;
\ir ../migrations/20261216000100_assinatura_relatorio.sql
\ir ../migrations/20261216000100_assinatura_relatorio.sql
reset client_min_messages;
select teste.v22((select valor #>> '{}' from app.assinatura_parametros where chave = 'vigencia_desde') = current_setting('t22.vig')
  and encode(app.segredo('dfp_assinatura_pepper'), 'hex') = current_setting('t22.pim')
  and jsonb_array_length(teste.assin22('t22_a')) = 3 and (select count(*) from pg_trigger where tgrelid = 'public.dfp_demandas'::regclass and tgname like 'dfp_demandas_zz_%') = 3
  and (select count(*)::text from public.dfp_notificacoes where tipo like 'ASSINATURA_SENHA_%') = current_setting('t22.notif')
  and (select count(*) from app.assinatura_senhas where liberada_em is not null) >= 4,
  'S12: migração reaplicada 2x com dados: vigência, pimenta, assinaturas, liberações, avisos e gatilhos preservados (sem duplicar)');
select teste.v22((select array_agg(jobname || '|' || schedule || '|' || command order by jobname) from cron.job)
                 = array['dfp-assinatura-tentativas-expurgo|27 3 * * *|select public.dfp_srv_assinatura_tentativas_expurgar()', 'dfp-outro-job-22|7 4 1 * *|select 2'],
  '[B7] S12: onde há pg_cron, a migração agenda o expurgo diário — UM job (o antigo de mesmo nome substituído, reaplicada 2x), os outros intactos');
drop schema cron cascade;
-- [B7] expurgo: tentativas com mais de 90 dias saem (job diário e, para o próprio servidor, a cada conferência de senha)
insert into app.assinatura_tentativas (servidor_id, tenant_id, tipo, ok, em) values
  ('u_fb', 'niteroi-rj', 'assinatura', false, clock_timestamp() - interval '91 days'),
  ('u_fb', 'niteroi-rj', 'login', true, clock_timestamp() - interval '120 days'),
  ('u_fa', 'niteroi-rj', 'assinatura', false, clock_timestamp() - interval '95 days'),
  ('u_fb', 'niteroi-rj', 'assinatura', true, clock_timestamp() - interval '89 days');
do $$ declare r jsonb := public.dfp_srv_assinatura_tentativas_expurgar(); begin
perform teste.v22((r->>'removidos')::int >= 3
  and not exists (select 1 from app.assinatura_tentativas where em < clock_timestamp() - interval '90 days')
  and exists (select 1 from app.assinatura_tentativas where servidor_id = 'u_fb' and em < clock_timestamp() - interval '88 days'),
  '[B7] S12: o expurgo tira as tentativas com mais de 90 dias e mantém as mais novas: ' || r::text);
end $$;
insert into app.assinatura_tentativas (servidor_id, tenant_id, tipo, ok, em) values ('u_fa', 'niteroi-rj', 'assinatura', false, clock_timestamp() - interval '100 days');
select teste.como22('u_fb');
select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_fb') || '{"relatorio":"Depois da reaplicação."}'::jsonb)$q$,
  '42501', 'DFP_FICHA_ASSINADA', 'S12: a trava continua depois da reaplicação');
select teste.como22('u_fa');
select teste.esfriar22();
select teste.v22((public.dfp_relatorio_assinar(teste.dados22('t22_m', '619374'))->'assinatura'->>'versao')::int = 1,
  'S12: a senha criada antes da reaplicação continua valendo (pimenta não trocada)');
select teste.como22(null);
select teste.v22((select count(*) from app.assinatura_tentativas where servidor_id = 'u_fa' and em < clock_timestamp() - interval '90 days') = 0,
  '[B7] S12: a conferência da senha também tira as tentativas antigas do próprio servidor (instalação sem pg_cron)');

-- ------------------------------------------------------------------ S13. PROVA POR MUTAÇÃO (cada mutante é aplicado e desfeito numa subtransação)
-- estado de partida: t22_a v4 válida (devolvida no S9, corrigida e assinada aqui; v1 com a chave t22-toque-0001, substituída);
-- t22_m v1 válida (u_fa, sem PDF); t22_fb v1 válida (u_fb); t22_cf v2 válida e validada (u_coord é a fiscal); t22_n concluída e
-- não assinada (u_fa); t22_e não concluída. Senhas (todas liberadas): u_fa 619374, u_fb 920374, u_coord 615283; u_dir sem senha.
select teste.como22('u_fa');
select public.dfp_salvar_demanda(teste.payload22('t22_a') || '{"relatorio":"Base para as provas de mutação."}'::jsonb) is not null;
select teste.esfriar22();
select (public.dfp_relatorio_assinar(teste.dados22('t22_a', '619374'))->'assinatura'->>'versao')::int = 4;
select teste.como22(null);
-- t22_n: ficha concluída, não assinada, do u_fa (alvo das provas de assinatura)
select teste.como22('u_fa');
select public.dfp_salvar_demanda(teste.ficha22('t22_n')) is not null;
-- t22_r: concluída (com número) e reaberta pelo fiscal ("Em atendimento")
select public.dfp_salvar_demanda(teste.ficha22('t22_r')) is not null;
select public.dfp_salvar_demanda(teste.payload22('t22_r') || '{"status":"Em atendimento"}'::jsonb) is not null;
select teste.como22(null);
select teste.v22((teste.ficha22c('t22_r')->>'status') = 'Em atendimento' and coalesce(teste.ficha22c('t22_r')->>'numero_ficha', '') <> '',
  'S13: ficha reaberta mantém o número (alvo da mutação "só concluída")');
create or replace function teste.prova22_assinar_n(p_quem text, p_pin text, p_extra jsonb, p_estado text, p_contem text) returns void language plpgsql as $$
begin
  perform teste.esfriar22();
  perform teste.como22(p_quem);
  perform teste.falha22(format('select public.dfp_relatorio_assinar(teste.dados22(%L, %L, %L::jsonb))', 't22_n', p_pin, p_extra), p_estado, p_contem, 'prova');
end $$;
create or replace function teste.prova22_recusa_n(p_quem text, p_pin text, p_codigo text) returns void language plpgsql as $$
declare r jsonb;
begin
  perform teste.esfriar22();
  perform teste.como22(p_quem);
  r := public.dfp_relatorio_assinar(teste.dados22('t22_n', p_pin));
  perform teste.v22(r->>'codigo' = p_codigo and teste.assin22('t22_n') = '[]'::jsonb, 'prova: ' || p_codigo || ' ' || r::text);
end $$;
create or replace function teste.prova22_pedido(p_quem_decide text, p_aut boolean) returns void language plpgsql as $$
declare v_id text;
begin
  perform teste.como22('u_fa');
  v_id := public.dfp_relatorio_pedir_alteracao('{"demanda_id":"t22_a","justificativa":"Pedido para a prova de mutação."}'::jsonb)->'pedido'->>'id';
  perform teste.como22(p_quem_decide);
  perform teste.falha22(format('select public.dfp_relatorio_decidir_pedido(%L::jsonb)', jsonb_build_object('pedido_id', v_id, 'autorizar', p_aut, 'motivo', 'Decisão da prova de mutação.')),
    '42501', 'DFP_SEM_PERMISSAO', 'prova');
end $$;
create or replace function teste.prova22_ausencia() returns void language plpgsql as $$
declare v_id text;
begin
  perform teste.como22('u_fa');
  v_id := public.dfp_relatorio_pedir_alteracao('{"demanda_id":"t22_a","justificativa":"Pedido para a prova de ausência."}'::jsonb)->'pedido'->>'id';
  perform teste.como22(null);
  insert into public.dfp_disponibilidade (servidor_id, tenant_id, status, observacao, atualizado_por) values ('u_coord', 'niteroi-rj', 'INDISPONIVEL', 'prova', 'u_admin');
  perform teste.como22('u_dir');
  perform teste.v22(public.dfp_relatorio_decidir_pedido(jsonb_build_object('pedido_id', v_id, 'autorizar', false, 'motivo', 'Direção decide na ausência.'))->>'status' = 'ok', 'prova');
end $$;
create or replace function teste.prova22_trava(p_sql text) returns void language plpgsql as $$
begin
  perform teste.como22('u_coord');
  perform teste.falha22(p_sql, '42501', 'DFP_FICHA_ASSINADA', 'prova');
end $$;
create or replace function teste.prova22_bloqueio() returns void language plpgsql as $$
declare r jsonb;
begin
  perform teste.esfriar22();
  perform teste.como22(null);
  update app.assinatura_senhas set erros_seguidos = 4 where servidor_id = 'u_fa';
  perform teste.como22('u_fa');
  r := public.dfp_relatorio_assinar(teste.dados22('t22_n', '000001'));
  perform teste.v22(r->>'codigo' = 'SENHA_BLOQUEADA' and (public.dfp_assinatura_minha_senha()->>'bloqueada')::boolean, 'prova: 5º erro bloqueia ' || r::text);
end $$;
create or replace function teste.prova22_bloqueada() returns void language plpgsql as $$
begin
  perform teste.como22(null);
  update app.assinatura_senhas set erros_seguidos = 5, bloqueada_em = now() where servidor_id = 'u_fa';
  perform teste.prova22_recusa_n('u_fa', '619374', 'SENHA_BLOQUEADA');
end $$;
create or replace function teste.prova22_por_minuto(p_n int, p_ok boolean, p_atras interval, p_seg text) returns void language plpgsql as $$
declare r jsonb;
begin
  perform teste.esfriar22();
  perform teste.como22(null);
  insert into app.assinatura_tentativas (servidor_id, tenant_id, tipo, ok, em) select 'u_fa', 'niteroi-rj', 'assinatura', p_ok, clock_timestamp() - p_atras from generate_series(1, p_n);
  perform teste.como22('u_fa');
  r := public.dfp_relatorio_assinar(teste.dados22('t22_n', '619374'));
  perform teste.v22(r->>'codigo' = 'AGUARDE' and r->>'aguarde_segundos' = p_seg, 'prova: ' || r::text);
end $$;
create or replace function teste.prova22_devolucao() returns void language plpgsql as $$
begin
  perform teste.como22('u_dir');
  perform public.dfp_salvar_demanda(teste.payload22('t22_fb') || '{"validacaoStatus":"Não Validada","validacaoParecer":"Devolução da prova."}'::jsonb);
  perform teste.v22(teste.assin22('t22_fb')->0->>'situacao' = 'substituida', 'prova: devolução substitui a assinatura');
  perform teste.como22('u_fb');
  perform public.dfp_salvar_demanda(teste.payload22('t22_fb') || '{"relatorio":"Corrigido depois da devolução."}'::jsonb);
end $$;
create or replace function teste.prova22_aguardando() returns void language plpgsql as $$
declare v_id text;
begin
  perform teste.como22('u_fa');
  v_id := public.dfp_relatorio_pedir_alteracao('{"demanda_id":"t22_a","justificativa":"Pedido para a prova de validação."}'::jsonb)->'pedido'->>'id';
  perform teste.como22('u_coord');
  perform public.dfp_relatorio_decidir_pedido(jsonb_build_object('pedido_id', v_id, 'autorizar', true, 'motivo', 'Autorizado para a prova.'));
  perform teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_a') || '{"validacaoStatus":"Validada"}'::jsonb)$q$,
    '22023', 'DFP_AGUARDANDO_ASSINATURA', 'prova');
end $$;
create or replace function teste.prova22_bloqueio_proprio(p_quem text, p_alvo text) returns void language plpgsql as $$
begin
  perform teste.como22(null);
  insert into app.assinatura_senhas (servidor_id, tenant_id, erros_seguidos, bloqueada_em) values (p_alvo, 'niteroi-rj', 5, now())
    on conflict (servidor_id) do update set erros_seguidos = 5, bloqueada_em = now();
  perform teste.como22(p_quem);
  perform teste.falha22(format('select public.dfp_assinatura_desbloquear_senha(%L::jsonb)', jsonb_build_object('servidor_id', p_alvo, 'motivo', 'Desbloqueio da prova de mutação.')),
    '42501', 'DFP_SEM_PERMISSAO', 'prova');
end $$;
-- [M4] a chefia é a fiscal de uma ficha devolvida e a regrava concluída: volta a "Pendente"
create or replace function teste.prova22_m4() returns void language plpgsql as $$
begin
  perform teste.como22('u_coord');
  perform public.dfp_salvar_demanda(teste.ficha22('t22_m4', '{"fiscalId":"u_coord","validacaoStatus":"Não Validada","validacaoParecer":"Devolvida (prova)."}'));
  perform teste.v22(teste.ficha22c('t22_m4')->>'validacao_status' = 'Não Validada', 'prova: devolvida');
  perform public.dfp_salvar_demanda(teste.payload22('t22_m4') || '{"relatorio":"Corrigido pela própria chefia-fiscal."}'::jsonb);
  perform teste.v22(teste.ficha22c('t22_m4')->>'validacao_status' = 'Pendente', 'prova: reenviada volta a Pendente');
end $$;
-- [A1] senha de u_fa volta a "aguardando liberação" (como depois de criada)
create or replace function teste.prova22_sem_liberacao() returns void language sql security definer set search_path = '' as $$
  update app.assinatura_senhas set liberada_em = null, liberada_por = null where servidor_id = 'u_fa' $$;
grant execute on all functions in schema teste to authenticated;

select teste.mutante22('M1 só o fiscal responsável assina (a chefia, que vê a ficha e tem senha, assinaria)',
  $m$select teste.mutar22('app.relatorio_impedimento(public.dfp_servidores, public.dfp_demandas)', $$when d.fiscal_id is distinct from p_me.id then$$, $$when false then$$)$m$,
  $p$select teste.prova22_assinar_n('u_coord', '615283', '{}', '42501', 'DFP_NAO_E_O_FISCAL')$p$);
select teste.mutante22('M2 trava do CONTEÚDO da ficha assinada (fiscal mudaria o relatório pelo app)',
  $m$select teste.mutar22('app.relatorio_trava()', $$if app.relatorio_conteudo(new) is distinct from app.relatorio_conteudo(old)$$, $$if false$$)$m$,
  $p$select teste.prova22_trava($q$update public.dfp_demandas set payload = payload || '{"relatorio":"REST da chefia"}'::jsonb where id = 't22_a'$q$)$p$);
select teste.mutante22('M3 trava das COLUNAS da ficha assinada (razão social pela API REST)',
  $m$select teste.mutar22('app.relatorio_trava()', $$or app.relatorio_colunas(new) is distinct from app.relatorio_colunas(old)$$, $$$$)$m$,
  $p$select teste.prova22_trava($q$update public.dfp_demandas set razao_social = 'Trocada pela REST' where id = 't22_a'$q$)$p$);
select teste.mutante22('M4 trava inteira desligada (gatilho removido)',
  $m$drop trigger dfp_demandas_zz_trava_assinatura on public.dfp_demandas$m$,
  $p$select teste.prova22_trava($q$update public.dfp_demandas set payload = payload || '{"relatorio":"sem trava"}'::jsonb where id = 't22_a'$q$)$p$);
select teste.mutante22('M5 exclusão de ficha assinada (a chave estrangeira segura, mas sem a mensagem/dica do contrato)',
  $m$select teste.mutar22('app.relatorio_trava()', $$if tg_op = 'DELETE' then$$, $$if tg_op = 'DELETE' then return old; end if; if false then$$)$m$,
  $p$select teste.como22(null); select teste.falha22($q$delete from public.dfp_demandas where id = 't22_a'$q$, '42501', 'DFP_FICHA_ASSINADA', 'prova')$p$);
select teste.mutante22('M6 autoautorização (o fiscal decidiria o próprio pedido)',
  $m$select teste.mutar22('public.dfp_relatorio_decidir_pedido(jsonb)', $$if r.solicitante_id = v_me.id or not (v_me.id = any (app.relatorio_decisores(r.solicitante_id))) then$$, $$if false then$$)$m$,
  $p$select teste.prova22_pedido('u_fa', true)$p$);
select teste.mutante22('M7 só a chefia imediata decide (colega fiscal autorizaria)',
  $m$select teste.mutar22('public.dfp_relatorio_decidir_pedido(jsonb)', $$or not (v_me.id = any (app.relatorio_decisores(r.solicitante_id)))$$, $$$$)$m$,
  $p$select teste.prova22_pedido('u_fc', true)$p$);
select teste.mutante22('M8 a direção só decide na AUSÊNCIA da chefia imediata',
  $m$select teste.mutar22('app.relatorio_decisores(text)', $$v_niveis := case s.role when 'fiscal' then array['coordenador', 'diretor', 'admin']$$, $$v_niveis := case s.role when 'fiscal' then array['diretor', 'coordenador', 'admin']$$)$m$,
  $p$select teste.prova22_pedido('u_dir', true)$p$);
select teste.mutante22('M9 ausência da chefia (indisponível) passa a decisão para a direção',
  $m$select teste.mutar22('app.relatorio_decisores(text)', $$and not app.relatorio_ausente(c.id, v_dia)$$, $$$$)$m$,
  $p$select teste.prova22_ausencia()$p$);
select teste.mutante22('M10 limite de 5 erros seguidos (vira 50)',
  $m$select teste.mutar22('app.assinatura_conferir(public.dfp_servidores, text, text)', $$v_err >= 5$$, $$v_err >= 50$$)$m$,
  $p$select teste.prova22_bloqueio()$p$);
select teste.mutante22('M11 senha bloqueada respeitada (a senha certa assinaria)',
  $m$select teste.mutar22('app.assinatura_conferir(public.dfp_servidores, text, text)', $$if s.bloqueada_em is not null then return app.assinatura_recusa('SENHA_BLOQUEADA'); end if;$$, $$$$)$m$,
  $p$select teste.prova22_bloqueada()$p$);
select teste.mutante22('M12 limite por minuto',
  $m$select teste.mutar22('app.assinatura_conferir(public.dfp_servidores, text, text)', $$if v_n >= 5 then return app.assinatura_recusa('AGUARDE', jsonb_build_object('aguarde_segundos', 60))$$, $$if false then return null$$)$m$,
  $p$select teste.prova22_por_minuto(5, true, '0 seconds', '60')$p$);
select teste.mutante22('M13 limite de erros em 24 h',
  $m$select teste.mutar22('app.assinatura_conferir(public.dfp_servidores, text, text)', $$if v_n >= 15 then$$, $$if false then$$)$m$,
  $p$select teste.prova22_por_minuto(15, false, '2 hours', '3600')$p$);
select teste.mutante22('M14 conferência da senha de assinatura (qualquer senha valeria)',
  $m$select teste.mutar22('app.assinatura_conferir(public.dfp_servidores, text, text)', $$extensions.crypt(app.assinatura_pin_material(p_me.id, p_pin), s.resumo) = s.resumo$$, $$true$$)$m$,
  $p$select teste.prova22_recusa_n('u_fa', '000001', 'SENHA_INCORRETA')$p$);
select teste.mutante22('M15 conferência da senha de LOGIN para CRIAR',
  $m$select teste.mutar22('app.assinatura_conferir_login(public.dfp_servidores, text)', $$extensions.crypt(p_senha, v_h) = v_h$$, $$true$$)$m$,
  $p$select teste.esfriar22(); select teste.como22('u_dir'); select teste.v22(public.dfp_assinatura_definir_senha('{"senha_login":"errada","nova_senha":"592047"}'::jsonb)->>'codigo' = 'SENHA_LOGIN_INCORRETA', 'prova')$p$);
select teste.mutante22('M16 senha trivial recusada',
  $m$select teste.mutar22('public.dfp_assinatura_definir_senha(jsonb)', $$if app.assinatura_pin_trivial(v_nova, v_me.matricula) then$$, $$if false then$$)$m$,
  $p$select teste.como22('u_coord'); select teste.falha22($q$select public.dfp_assinatura_definir_senha('{"senha_login":"Login#u_coord#2026","nova_senha":"123456"}'::jsonb)$q$, '22023', 'DFP_SENHA_FRACA', 'prova')$p$);
select teste.mutante22('M17 ninguém lê a tabela de senhas (privilégio + RLS abertos)',
  $m$alter table app.assinatura_senhas disable row level security; grant usage on schema app to authenticated; grant select on app.assinatura_senhas to authenticated$m$,
  $p$select teste.como22('u_admin'); select teste.falha22('select count(*) from app.assinatura_senhas', '42501', 'permission denied', 'prova')$p$);
select teste.mutante22('M18 devolução da chefia destrava a ficha assinada',
  $m$drop trigger dfp_demandas_zz_assinatura_devolucao on public.dfp_demandas$m$,
  $p$select teste.prova22_devolucao()$p$);
select teste.mutante22('M19 ficha destravada não é validada antes da nova assinatura',
  $m$select teste.mutar22('app.relatorio_trava()', $$and (old.validacao_status is distinct from 'Validada' or new.concluida_em$$, $$and false and (old.validacao_status is distinct from 'Validada' or new.concluida_em$$)$m$,
  $p$select teste.prova22_aguardando()$p$);
select teste.mutante22('M20 verificação por código só para quem vê a ficha',
  $m$select teste.mutar22('public.dfp_relatorio_verificar(text, text)', $$if not app.relatorio_ve_ficha(v_me, d) and a.servidor_id <> v_me.id then$$, $$if false then$$)$m$,
  $p$select teste.como22('u_fb'); select teste.v22(public.dfp_relatorio_verificar(current_setting('t22.cod2')) = '{"encontrada":false}'::jsonb, 'prova')$p$);
select teste.mutante22('M21 verificação por código isolada por município (sem o filtro e sem a regra de visibilidade)',
  $m$select teste.mutar22('public.dfp_relatorio_verificar(text, text)', $$where x.codigo = v_cod and x.tenant_id = v_me.tenant_id$$, $$where x.codigo = v_cod$$);
     select teste.mutar22('public.dfp_relatorio_verificar(text, text)', $$if not app.relatorio_ve_ficha(v_me, d) and a.servidor_id <> v_me.id then$$, $$if false then$$)$m$,
  $p$select teste.como22('m_admin'); select teste.v22(public.dfp_relatorio_verificar(current_setting('t22.cod2')) = '{"encontrada":false}'::jsonb, 'prova')$p$);
select teste.mutante22('M22 situação da ficha só para quem a vê',
  $m$select teste.mutar22('public.dfp_relatorio_situacao(text)', $$if d.id is null or not app.relatorio_ve_ficha(v_me, d) then$$, $$if d.id is null then$$)$m$,
  $p$select teste.como22('u_fb'); select teste.falha22($q$select public.dfp_relatorio_situacao('t22_a')$q$, '22023', 'DFP_FICHA_NAO_ENCONTRADA', 'prova')$p$);
select teste.mutante22('M23 RLS das assinaturas por município/visibilidade',
  $m$drop policy dfp_relatorio_assinaturas_ler on public.dfp_relatorio_assinaturas; create policy dfp_relatorio_assinaturas_ler on public.dfp_relatorio_assinaturas for select to authenticated using (true)$m$,
  $p$select teste.como22('m_admin'); select teste.v22((select count(*) from public.dfp_relatorio_assinaturas where demanda_id = 't22_a') = 0, 'prova')$p$);
select teste.mutante22('M24 justificativa com 15+ caracteres (a restrição da tabela segura, sem a mensagem/dica do contrato)',
  $m$select teste.mutar22('public.dfp_relatorio_pedir_alteracao(jsonb)', $$if length(v_just) < 15 then$$, $$if length(v_just) < 1 then$$)$m$,
  $p$select teste.como22('u_fa'); select teste.falha22($q$select public.dfp_relatorio_pedir_alteracao('{"demanda_id":"t22_a","justificativa":"Corrigir númer"}'::jsonb)$q$, '22023', 'DFP_JUSTIFICATIVA', 'prova')$p$);
select teste.mutante22('M25 resumo do conteúdo conferido pelo servidor (aparelho com ficha diferente assinaria)',
  $m$select teste.mutar22('public.dfp_relatorio_assinar(jsonb)', $$(v_hash_cli is not null and v_hash_cli is distinct from v_hash) or $$, $$$$)$m$,
  $p$select teste.como22(null); select teste.prova22_assinar_n('u_fa', '619374', jsonb_build_object('conteudo_sha256', repeat('0', 64), 'versao_ficha', null), '22023', 'DFP_FICHA_ALTERADA')$p$);
select teste.mutante22('M26 PDF registrado só pelo signatário',
  $m$select teste.mutar22('public.dfp_relatorio_registrar_pdf(jsonb)', $$if a.servidor_id <> v_me.id then$$, $$if false then$$)$m$,
  $p$select teste.como22('u_coord'); select teste.falha22(format($q$select public.dfp_relatorio_registrar_pdf('{"codigo":"%s","pdf_sha256":"%s"}'::jsonb)$q$, current_setting('t22.cod2'), repeat('f', 64)), '42501', 'DFP_SEM_PERMISSAO', 'prova')$p$);
select teste.mutante22('M27 PDF registrado uma vez (o gatilho de imutabilidade segura, sem a mensagem/dica do contrato)',
  $m$select teste.mutar22('public.dfp_relatorio_registrar_pdf(jsonb)', $$if a.pdf_sha256 is not null then$$, $$if false then$$)$m$,
  $p$select teste.como22('u_fa'); select teste.falha22(format($q$select public.dfp_relatorio_registrar_pdf('{"codigo":"%s","pdf_sha256":"%s"}'::jsonb)$q$, current_setting('t22.cod1'), repeat('c', 64)), '22023', 'DFP_PDF_JA_REGISTRADO', 'prova')$p$);
select teste.mutante22('M28 registro da assinatura imutável (gatilho removido: o dono reescreveria o resumo)',
  $m$drop trigger dfp_relatorio_assinaturas_imutavel on public.dfp_relatorio_assinaturas$m$,
  $p$select teste.como22(null); select teste.falha22(format($q$update public.dfp_relatorio_assinaturas set conteudo_sha256 = repeat('0', 64) where codigo = '%s'$q$, current_setting('t22.cod2')), '42501', 'permanente', 'prova')$p$);
select teste.mutante22('M29 ninguém desbloqueia a própria assinatura',
  $m$select teste.mutar22('app.assinatura_pode_gerir(public.dfp_servidores, public.dfp_servidores)', $$ and p_me.id <> p_alvo.id$$, $$$$)$m$,
  $p$select teste.prova22_bloqueio_proprio('u_dir', 'u_dir')$p$);
select teste.mutante22('M30 coordenador só desbloqueia fiscal da própria coordenação',
  $m$select teste.mutar22('app.assinatura_pode_gerir(public.dfp_servidores, public.dfp_servidores)', $$and lower(btrim(p_alvo.coord)) = lower(btrim(p_me.coord))$$, $$$$)$m$,
  $p$select teste.prova22_bloqueio_proprio('u_coord', 'u_fb')$p$);
select teste.mutante22('M31 só a administração zera a senha de outro',
  $m$select teste.mutar22('public.dfp_assinatura_zerar_senha(jsonb)', $$if v_me.role <> 'admin' then$$, $$if false then$$)$m$,
  $p$select teste.como22('u_dir'); select teste.falha22($q$select public.dfp_assinatura_zerar_senha('{"servidor_id":"u_fa","motivo":"Direção tentando zerar."}'::jsonb)$q$, '42501', 'DFP_SEM_PERMISSAO', 'prova')$p$);
select teste.mutante22('M32 toque duplo sem chave devolve a assinatura existente',
  $m$select teste.mutar22('public.dfp_relatorio_assinar(jsonb)', $$if a.servidor_id = v_me.id and a.conteudo_sha256 = v_hash then$$, $$if false then$$)$m$,
  $p$select teste.como22('u_fa'); select teste.v22((public.dfp_relatorio_assinar(teste.dados22('t22_a', '619374'))->>'repetida')::boolean, 'prova')$p$);
select teste.mutante22('M33 declaração com o nome e a matrícula EXATOS do cadastro',
  $m$select teste.mutar22('public.dfp_relatorio_assinar(jsonb)', $$or regexp_replace(btrim(coalesce(p->>'declaracao', '')), '\s+', ' ', 'g') <> app.relatorio_declaracao(v_me)$$, $$$$)$m$,
  $p$select teste.como22(null); select teste.prova22_assinar_n('u_fa', '619374', '{"declaracao":"Confirmo que sou OUTRA PESSOA, matrícula 0, e assino este relatório."}', '22023', 'DFP_DECLARACAO')$p$);
select teste.mutante22('M34 marca "Confirmo" obrigatória',
  $m$select teste.mutar22('public.dfp_relatorio_assinar(jsonb)', $$(p->'confirmo') is distinct from 'true'::jsonb$$, $$false$$)$m$,
  $p$select teste.como22(null); select teste.prova22_assinar_n('u_fa', '619374', '{"confirmo":false}', '22023', 'DFP_DECLARACAO')$p$);
select teste.mutante22('M35 assinatura só de ficha concluída',
  $m$select teste.mutar22('app.relatorio_impedimento(public.dfp_servidores, public.dfp_demandas)', $$when coalesce(d.status, '') <> 'Concluída' then$$, $$when false then$$)$m$,
  $p$select teste.esfriar22(); select teste.como22('u_fa'); select teste.falha22($q$select public.dfp_relatorio_assinar(teste.dados22('t22_r', '619374'))$q$, '22023', 'DFP_NAO_CONCLUIDA', 'prova')$p$);
select teste.mutante22('M36 validação de ficha nunca assinada concluída depois da vigência (regra 7)',
  $m$select teste.mutar22('app.relatorio_exige_assinatura(text, timestamptz)', $$or (app.assinatura_vigencia() <= now()$$, $$or (false$$)$m$,
  $p$select teste.como22('u_coord'); select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_b') || '{"validacaoStatus":"Validada"}'::jsonb)$q$, '22023', 'DFP_AGUARDANDO_ASSINATURA', 'prova')$p$);
select teste.mutante22('M38 ficha já "Validada" não é concluída sem assinatura',
  $m$select teste.mutar22('app.relatorio_trava()', $$or new.concluida_em is distinct from old.concluida_em$$, $$$$)$m$,
  $p$select teste.como22('u_coord'); select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_e') || '{"status":"Concluída"}'::jsonb)$q$, '22023', 'DFP_AGUARDANDO_ASSINATURA', 'prova')$p$);
select teste.mutante22('M37 ficha nova não entra já "Validada" (trava também no INSERT)',
  $m$select teste.mutar22('app.relatorio_trava()', $$if new.validacao_status = 'Validada' and app.relatorio_exige_assinatura(new.id, new.concluida_em) then$$, $$if false then$$)$m$,
  $p$select teste.como22('u_coord'); select teste.falha22($q$select public.dfp_salvar_demanda(teste.ficha22('t22_nv2', '{"fiscalId":"u_fa","validacaoStatus":"Validada"}'))$q$, '22023', 'DFP_AGUARDANDO_ASSINATURA', 'prova')$p$);
select teste.mutante22('M39 [A1] TROCAR confere a senha de assinatura ATUAL (conferência removida: qualquer "senha atual" trocaria)',
  $m$select teste.mutar22('public.dfp_assinatura_definir_senha(jsonb)', $$v_r := app.assinatura_conferir(v_me, v_atual, 'troca');$$, $$v_r := jsonb_build_object('status', 'ok');$$)$m$,
  $p$select teste.esfriar22(); select teste.como22('u_coord'); select teste.v22(public.dfp_assinatura_definir_senha('{"senha_login":"Login#u_coord#2026","senha_atual":"000001","nova_senha":"592047"}'::jsonb)->>'codigo' = 'SENHA_INCORRETA', 'prova')$p$);
select teste.mutante22('M40 [A1] TROCAR não aceita a senha de LOGIN (a de login só cria)',
  $m$select teste.mutar22('public.dfp_assinatura_definir_senha(jsonb)', $$if v_criada then
    v_r := app.assinatura_conferir_login$$, $$if true then
    v_r := app.assinatura_conferir_login$$)$m$,
  $p$select teste.esfriar22(); select teste.como22('u_coord'); select teste.v22(public.dfp_assinatura_definir_senha('{"senha_login":"Login#u_coord#2026","senha_atual":"000001","nova_senha":"592047"}'::jsonb)->>'codigo' = 'SENHA_INCORRETA', 'prova')$p$);
select teste.mutante22('M41 [A1] senha aguardando liberação não assina',
  $m$select teste.mutar22('app.assinatura_conferir(public.dfp_servidores, text, text)', $$if p_finalidade = 'assinatura' and s.liberada_em is null then$$, $$if false then$$)$m$,
  $p$select teste.prova22_sem_liberacao(); select teste.prova22_recusa_n('u_fa', '619374', 'SENHA_AGUARDANDO_LIBERACAO')$p$);
select teste.mutante22('M42 [A1] ninguém libera a própria senha (só chefia imediata, direção, administração)',
  $m$select teste.mutar22('public.dfp_assinatura_liberar_senha(jsonb)', $$if not app.assinatura_pode_gerir(v_me, v_alvo) then$$, $$if false then$$)$m$,
  $p$select teste.prova22_sem_liberacao(); select teste.como22('u_fa'); select teste.falha22($q$select public.dfp_assinatura_liberar_senha('{"servidor_id":"u_fa","motivo":"Libero a minha própria."}'::jsonb)$q$, '42501', 'DFP_SEM_PERMISSAO', 'prova')$p$);
select teste.mutante22('M43 [A2] a fiscal da ficha (mesmo sendo chefia) não devolve a própria ficha assinada',
  $m$select teste.mutar22('app.relatorio_trava()', $$if v_eu is not null and (v_eu = old.fiscal_id or v_eu = new.fiscal_id)$$, $$if false and (v_eu = old.fiscal_id or v_eu = new.fiscal_id)$$)$m$,
  $p$select teste.como22('u_coord'); select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_cf') || '{"validacaoStatus":"Não Validada","validacaoParecer":"Quero destravar o meu relatório."}'::jsonb)$q$, '42501', 'DFP_PROPRIA_FICHA', 'prova')$p$);
select teste.mutante22('M44 [M1] arquivo (path) das evidências da ficha assinada',
  $m$select teste.mutar22('app.relatorio_trava()', $$if not app.relatorio_anexos_guarda_ok(old.payload, new.payload, old.tenant_id, old.id) then$$, $$if false then$$)$m$,
  $p$select teste.prova22_trava($q$update public.dfp_demandas set payload = jsonb_set(payload, '{fotos,0,path}', '"niteroi-rj/fotos/t22/trocada.jpg"') where id = 't22_a'$q$)$p$);
select teste.mutante22('M45 [M1] imagem embutida (dataUrl) das evidências da ficha assinada',
  $m$select teste.mutar22('app.relatorio_anexos_guarda_ok(jsonb, jsonb, text, text)', $$and (vn->'dataUrl') is distinct from (vo->'dataUrl') then$$, $$and false then$$)$m$,
  $p$select teste.prova22_trava($q$update public.dfp_demandas set payload = jsonb_set(payload, '{fotos,0,dataUrl}', '"data:image/png;base64,QkJC"') where id = 't22_a'$q$)$p$);
select teste.mutante22('M46 [M2] status/fiscal/número no payload da ficha assinada',
  $m$select teste.mutar22('app.relatorio_trava()', $$if exists (select 1 from (values ('status', new.status)$$, $$if false and exists (select 1 from (values ('status', new.status)$$)$m$,
  $p$select teste.prova22_trava($q$update public.dfp_demandas set payload = payload || '{"status":"Em atendimento"}'::jsonb where id = 't22_a'$q$)$p$);
select teste.mutante22('M47 [M4] ficha devolvida reenviada pela própria fiscal (chefia) volta a Pendente',
  $m$select teste.mutar22('app.relatorio_ajustes()', $$if v_eu is not null and v_eu = new.fiscal_id then$$, $$if false then$$)$m$,
  $p$select teste.prova22_m4()$p$);
select teste.mutante22('M48 [B1] devolução de ficha assinada exige parecer',
  $m$select teste.mutar22('app.relatorio_trava()', $$'\s+', ' ', 'g')) < 15 then$$, $$'\s+', ' ', 'g')) < 0 then$$)$m$,
  $p$select teste.como22('u_dir'); select teste.falha22($q$select public.dfp_salvar_demanda(teste.payload22('t22_fb') || '{"validacaoStatus":"Não Validada","validacaoParecer":"Refazer."}'::jsonb)$q$, '22023', 'DFP_PARECER_DEVOLUCAO', 'prova')$p$);
select teste.mutante22('M49 [B2] PDF registrado só se o arquivo do signatário está no armazenamento',
  $m$select teste.mutar22('public.dfp_relatorio_registrar_pdf(jsonb)', $$if v_dono is null or v_dono is distinct from auth.uid()::text then$$, $$if false then$$)$m$,
  $p$select teste.como22('u_fa'); select teste.falha22(format($q$select public.dfp_relatorio_registrar_pdf('{"assinatura_id":"%s","pdf_sha256":"%s","pdf_path":"niteroi-rj/despachos/t22_m/sem-arquivo.pdf"}'::jsonb)$q$, teste.assin22('t22_m')->0->>'id', repeat('e', 64)), '22023', 'DFP_PDF_NAO_ENCONTRADO', 'prova')$p$);
select teste.mutante22('M50 [B3] chave de assinatura substituída não devolve "ok"',
  $m$select teste.mutar22('public.dfp_relatorio_assinar(jsonb)', $$if a.situacao <> 'valida' then$$, $$if false then$$)$m$,
  $p$select teste.como22('u_fa'); select teste.falha22($q$select public.dfp_relatorio_assinar(teste.dados22('t22_a', '619374', '{"chave_idempotencia":"t22-toque-0001"}'::jsonb))$q$, '22023', 'DFP_ASSINATURA_SUBSTITUIDA', 'prova')$p$);
select teste.mutante22('M51 [B4] marcas "_" (ex.: _relatorio falso) nunca são gravadas',
  $m$select teste.mutar22('app.relatorio_ajustes()', $$where left(e.key, 1) <> '_'$$, $$where true$$)$m$,
  $p$select teste.como22('u_fa'); update public.dfp_demandas set payload = payload || '{"_relatorio":{"assinada":true}}'::jsonb where id = 't22_n'; select teste.v22(not (teste.payload22('t22_n') ? '_relatorio'), 'prova')$p$);
select teste.mutante22('M52 [I1] ficha concluída aguardando assinatura não muda de fiscal sem reabrir',
  $m$select teste.mutar22('app.relatorio_trava()', $$if coalesce(old.fiscal_id, '') <> '' and new.fiscal_id is distinct from old.fiscal_id$$, $$if false and new.fiscal_id is distinct from old.fiscal_id$$)$m$,
  $p$select teste.como22('u_coord'); select teste.falha22($q$update public.dfp_demandas set fiscal_id = 'u_fc', payload = payload || '{"fiscalId":"u_fc"}'::jsonb where id = 't22_n'$q$, '22023', 'DFP_REDISTRIBUICAO_CONCLUIDA', 'prova')$p$);

rollback;

-- =====================================================================================================================
-- PARTE 2 — concorrência REAL: três toques simultâneos em "Assinar" (dois com a mesma chave, um sem chave) → UMA assinatura
-- Dados confirmados com prefixo t22c_ e apagados no fim (a trilha de auditoria fica, como nos testes 02/03/21).
-- =====================================================================================================================
reset role;
select teste.como22(null);
do $$ begin
  if exists (select 1 from pg_extension where extname = 'dblink') then execute 'alter extension dblink set schema teste';
  else create extension dblink schema teste; end if;
end $$;
create table teste.t22c_ini as select (select encrypted_password from auth.users where id = (select auth_user_id from public.dfp_servidores where id = 'u_fa')) as senha_login;
update auth.users set encrypted_password = extensions.crypt('Login#u_fa#2026', extensions.gen_salt('bf', 4)) where id = (select auth_user_id from public.dfp_servidores where id = 'u_fa');
select teste.como22('u_fa');
select public.dfp_salvar_demanda(teste.ficha22('t22c_f')) is not null;
select public.dfp_assinatura_definir_senha('{"senha_login":"Login#u_fa#2026","nova_senha":"619374"}'::jsonb)->>'status' = 'ok';
select (teste.liberar22('u_fa', 'u_coord')->>'liberada')::boolean;   -- [A1] a senha criada só assina depois de liberada
select teste.como22(null);
create or replace function teste.chamar22(p_sql text) returns text language plpgsql as $$
declare r text; st text; msg text;
begin
  perform pg_advisory_xact_lock_shared(hashtext('t22_barreira'));
  execute p_sql into r;
  return 'OK ' || coalesce(r, '<null>');
exception when others then
  get stacked diagnostics st = returned_sqlstate, msg = message_text;
  return 'ERRO ' || st || ' ' || left(msg, 200);
end $$;
grant execute on function teste.chamar22(text) to authenticated;
do $$
declare v_con text := format('dbname=%s user=%s port=%s host=%s', current_database(), current_user, current_setting('port'),
                             coalesce(nullif(split_part(current_setting('unix_socket_directories'), ',', 1), ''), 'localhost'));
        v_sub text := (select auth_user_id::text from public.dfp_servidores where id = 'u_fa');
        v_dados jsonb;
        v_sql text[]; k int; c text; v_res text[] := '{}'; r text;
begin
  -- dados22 usa a sessão: monta a declaração com o u_fa
  perform set_config('request.jwt.claim.sub', v_sub, false);
  v_dados := teste.dados22('t22c_f', '619374') - 'versao_ficha';
  perform set_config('request.jwt.claim.sub', '', false);
  v_sql := array[format('select public.dfp_relatorio_assinar(%L::jsonb)::text', v_dados || '{"chave_idempotencia":"t22c-toque-1"}'),
                 format('select public.dfp_relatorio_assinar(%L::jsonb)::text', v_dados || '{"chave_idempotencia":"t22c-toque-1"}'),
                 format('select public.dfp_relatorio_assinar(%L::jsonb)::text', v_dados)];
  perform pg_advisory_lock(hashtext('t22_barreira'));
  for k in 1..3 loop
    c := 't22w' || k;
    perform teste.dblink_connect(c, v_con);
    perform teste.dblink_exec(c, 'set role authenticated');
    perform teste.dblink_exec(c, format('set request.jwt.claim.sub = %L', v_sub));
    perform teste.dblink_send_query(c, format('select teste.chamar22(%L)', v_sql[k]));
  end loop;
  perform pg_sleep(0.3);
  perform pg_advisory_unlock(hashtext('t22_barreira'));
  for k in 1..3 loop
    c := 't22w' || k;
    select x into r from teste.dblink_get_result(c) as t(x text);
    v_res := v_res || r;
    perform teste.dblink_disconnect(c);
  end loop;
  perform teste.v22((select count(*) from unnest(v_res) x where x like 'OK {%"status": "ok"%') = 3
    and (select count(*) from unnest(v_res) x where x like '%"repetida": false%') = 1
    and (select count(*) from unnest(v_res) x where x like '%"repetida": true%') = 2
    and (select count(*) from public.dfp_relatorio_assinaturas where demanda_id = 't22c_f') = 1
    and (select count(distinct substring(x from '"id": "([0-9a-f-]{36})"')) from unnest(v_res) x) = 1,
    'PARTE 2: três toques SIMULTÂNEOS em "Assinar" (sessões reais) → uma única assinatura; os outros recebem a mesma, como repetição');
exception when others then
  perform pg_advisory_unlock_all();
  raise;
end $$;
-- limpeza (dados confirmados do teste): assinaturas são permanentes pelos gatilhos — só o dono, desligando-os nesta sessão
set session_replication_role = replica;
delete from public.dfp_relatorio_assinaturas where demanda_id = 't22c_f';
delete from public.dfp_demandas where id = 't22c_f';
set session_replication_role = origin;
delete from app.assinatura_tentativas where servidor_id = 'u_fa';
delete from app.assinatura_senhas where servidor_id = 'u_fa';
delete from public.dfp_notificacoes where referencia_id = 'u_fa' and tipo in ('ASSINATURA_SENHA_CRIADA', 'ASSINATURA_SENHA_LIBERAR', 'ASSINATURA_SENHA_LIBERADA');
update auth.users set encrypted_password = (select senha_login from teste.t22c_ini) where id = (select auth_user_id from public.dfp_servidores where id = 'u_fa');
drop table teste.t22c_ini;
drop function teste.chamar22(text);
drop extension dblink;
do $$ begin
  if exists (select 1 from public.dfp_demandas where id like 't22%') or exists (select 1 from public.dfp_relatorio_assinaturas)
     or exists (select 1 from app.assinatura_senhas)
     or exists (select 1 from public.dfp_notificacoes where tipo in ('ASSINATURA_SENHA_CRIADA', 'ASSINATURA_SENHA_LIBERAR', 'ASSINATURA_SENHA_LIBERADA')) then
    raise exception 'FALHOU: o teste 22 deixou dados para trás';
  end if;
  raise notice 'ok: teste 22 concluído (dados confirmados da parte 2 apagados; trilha de auditoria preservada)';
end $$;
