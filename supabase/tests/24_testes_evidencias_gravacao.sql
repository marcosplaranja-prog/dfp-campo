-- =====================================================================
-- Testes 2.14.4 — 2ª revisão de segurança da Fase 0.6 (migração 20261218000100_evidencias_gravacao.sql e ajustes da 20261216000100).
-- Roda depois do 23 (usa os usuários dos testes anteriores). Dados fictícios. Tudo numa transação desfeita no fim.
--   E1 dfp-evidencias: a pasta da ficha só recebe arquivo de quem pode gravar a ficha (regra do UPDATE de dfp_demandas);
--      ficha nova (ainda não no servidor) aceita; ficha de outro município ou caminho sem pasta da ficha, não;
--      dfp-documentos como antes; PROVA: com a política da 2.14.3 o "ocupar o caminho" passava
--   E2 (com a 0.6) de onde veio a criação da senha de assinatura: aparelho, hora e se o aparelho já era usado pelo servidor
--   E3 (com a 0.6) o que mudou desde a última versão assinada: campos antes → agora e anexos que entraram/saíram
-- =====================================================================
\set ON_ERROR_STOP 1

reset role;
select set_config('request.jwt.claim.sub', '', false);

create or replace function teste.v24(p boolean, p_msg text) returns void language plpgsql as $$
begin
  if p is distinct from true then raise exception 'FALHOU: %', p_msg; end if;
  raise notice 'ok: %', p_msg;
end $$;
create or replace function teste.como24(p_id text) returns void language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claim.sub', coalesce((select s.auth_user_id::text from public.dfp_servidores s where s.id = p_id), ''), false);
  if p_id is not null then execute 'set role authenticated'; end if;
end $$;
-- tenta gravar o arquivo como p_quem; devolve true se gravou (e desfaz a gravação)
create or replace function teste.grava24(p_quem text, p_bucket text, p_nome text) returns boolean language plpgsql as $$
declare ok boolean := false;
begin
  perform teste.como24(p_quem);
  begin
    insert into storage.objects (bucket_id, name, owner_id) values (p_bucket, p_nome, p_quem);
    ok := true;
    raise exception 'desfazer' using errcode = 'P0001', hint = 'T24_DESFAZER';
  exception when others then
    if ok then null; elsif sqlstate <> '42501' then raise; end if;
  end;
  execute 'reset role';
  return ok;
end $$;

begin;

-- fichas fictícias: uma do u_fa (Licenciamento, criada por ele) e uma do u_fb (Publicidade, criada por ele), e uma de Manaus
insert into public.dfp_demandas (id, tenant_id, fiscal_id, coordenacao, criado_por, payload)
values ('t24_fa', 'niteroi-rj', 'u_fa', 'Licenciamento', 'u_fa', '{}'::jsonb),
       ('t24_fb', 'niteroi-rj', 'u_fb', 'Publicidade', 'u_fb', '{}'::jsonb),
       ('t24_man', 'manaus-am', 'm_fis', 'Geral', 'm_fis', '{}'::jsonb);
insert into storage.buckets (id, name) values ('dfp-evidencias', 'dfp-evidencias'), ('dfp-documentos', 'dfp-documentos') on conflict do nothing;

-- E1 ------------------------------------------------------------------------------------------------------------------
select teste.v24(teste.grava24('u_fa', 'dfp-evidencias', 'niteroi-rj/t24_fa/' || repeat('a', 64) || '.jpg'), 'E1: o fiscal da ficha envia a foto dela');
select teste.v24(not teste.grava24('u_fb', 'dfp-evidencias', 'niteroi-rj/t24_fa/' || repeat('a', 64) || '.jpg'),
  'E1: fiscal de outra coordenação NÃO ocupa o caminho de uma foto da ficha alheia');
select teste.v24(not teste.grava24('u_fc', 'dfp-evidencias', 'niteroi-rj/t24_fa/' || repeat('b', 64) || '.jpg'),
  'E1: fiscal da mesma coordenação, que não é o da ficha, também não');
select teste.v24(teste.grava24('u_coord', 'dfp-evidencias', 'niteroi-rj/t24_fa/' || repeat('c', 64) || '.jpg'),
  'E1: o coordenador da coordenação da ficha envia');
select teste.v24(not teste.grava24('u_coord', 'dfp-evidencias', 'niteroi-rj/t24_fb/' || repeat('c', 64) || '.jpg'),
  'E1: o coordenador NÃO envia para ficha de outra coordenação que ele não criou');
select teste.v24(teste.grava24('u_dir', 'dfp-evidencias', 'niteroi-rj/t24_fb/' || repeat('d', 64) || '.jpg')
             and teste.grava24('u_admin', 'dfp-evidencias', 'niteroi-rj/t24_fb/' || repeat('e', 64) || '.jpg'),
  'E1: direção e administração enviam para qualquer ficha do município');
select teste.v24(teste.grava24('u_fb', 'dfp-evidencias', 'niteroi-rj/t24_nova_' || md5(random()::text) || '/' || repeat('f', 64) || '.jpg'),
  'E1: ficha nova, ainda não enviada (as fotos sobem antes dela), aceita');
select teste.v24(not teste.grava24('u_fb', 'dfp-evidencias', 'niteroi-rj/t24_man/' || repeat('a', 64) || '.jpg'),
  'E1: id de ficha de OUTRO município na pasta do meu: recusado');
select teste.v24(not teste.grava24('u_fa', 'dfp-evidencias', 'manaus-am/t24_man/' || repeat('a', 64) || '.jpg'),
  'E1: pasta de outro município: recusado (como antes)');
select teste.v24(not teste.grava24('u_fa', 'dfp-evidencias', 'niteroi-rj/' || repeat('a', 64) || '.jpg'),
  'E1: arquivo solto, sem a pasta da ficha: recusado');
select teste.v24(not teste.grava24('u_f16o', 'dfp-evidencias', 'niteroi-rj/t24_nova_x/' || repeat('a', 64) || '.jpg'),
  'E1: servidor inativo: recusado');
select teste.v24(teste.grava24('u_fb', 'dfp-documentos', 'niteroi-rj/despachos/t24_fa/' || 'x.pdf'),
  'E1: dfp-documentos continua como na 2.14.3 (a regra nova é só das evidências)');
select teste.v24(not has_function_privilege('anon', 'app.pode_gravar_evidencia(text)', 'execute'), 'E1: anon não executa a função');

-- PROVA: com a política da 2.14.3 (só o município), o caminho alheio era ocupado — o teste acima pega o defeito
savepoint prova;
drop policy dfp_storage_insert on storage.objects;
create policy dfp_storage_insert on storage.objects for insert to authenticated with check (
  bucket_id in ('dfp-documentos', 'dfp-evidencias') and (storage.foldername(name))[1] = (select app.tenant_atual()));
select teste.v24(teste.grava24('u_fb', 'dfp-evidencias', 'niteroi-rj/t24_fa/' || repeat('a', 64) || '.jpg'),
  'E1 PROVA: na regra antiga, o fiscal de outra coordenação ocupava o caminho da foto (o teste detecta a volta do defeito)');
rollback to savepoint prova;

-- E2 e E3 (só com a assinatura do relatório, 0.6) ---------------------------------------------------------------------
do $t$
declare r jsonb; m jsonb; v_criada timestamptz := clock_timestamp();
begin
  if to_regprocedure('app.assinatura_criacao_aparelho(text, text, timestamptz)') is null then
    raise notice 'aviso: 0.6 ausente — E2 e E3 não executados';
    return;
  end if;
  -- E2: o u_fb usou o aparelho "dev-antigo" ontem; a senha foi criada no "dev-novo". (A trilha põe a hora do relógio em cada
  -- registro; aqui, só dentro desta transação desfeita, os gatilhos ficam de fora para datar os registros no passado.)
  set local session_replication_role = replica;
  insert into public.dfp_auditoria (tenant_id, servidor_id, papel, origem, acao, entidade_tipo, entidade_id, dispositivo_id, user_agent, ocorrido_em)
  values ('niteroi-rj', 'u_fb', 'fiscal', 'app', 'FICHA_SALVA', 'demanda', 't24_fb', 'dev-antigo-000111', 'Mozilla/5.0 (Linux; Android 14) Chrome/120 Mobile', now() - interval '1 day'),
         ('niteroi-rj', 'u_fb', 'fiscal', 'app', 'ASSINATURA_SENHA_CRIADA', 'assinatura_senha', 'u_fb', 'dev-novo-999888',
          'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) Version/17.0 Mobile/15E148 Safari/604.1', v_criada);
  set local session_replication_role = origin;
  r := app.assinatura_criacao_aparelho('niteroi-rj', 'u_fb', v_criada);
  perform teste.v24(r->>'dispositivo_id' = 'dev-novo-999888' and r->>'user_agent' like '%iPhone%' and (r->>'aparelho_conhecido')::boolean = false
                    and not (r ? 'aparelho_usado_desde') and r ? 'criada_em' and not (r ? 'latitude'),
    'E2: a criação mostra o aparelho, o navegador, a hora e que o aparelho é NOVO para o servidor (sem coordenada)');
  set local session_replication_role = replica;
  insert into public.dfp_auditoria (tenant_id, servidor_id, papel, origem, acao, entidade_tipo, entidade_id, dispositivo_id, user_agent, ocorrido_em)
  values ('niteroi-rj', 'u_fb', 'fiscal', 'app', 'FICHA_SALVA', 'demanda', 't24_fb', 'dev-novo-999888', 'x', now() - interval '2 days'),
         ('niteroi-rj', 'u_fa', 'fiscal', 'app', 'FICHA_SALVA', 'demanda', 't24_fa', 'dev-novo-999888', 'x', now() - interval '9 days');
  set local session_replication_role = origin;
  r := app.assinatura_criacao_aparelho('niteroi-rj', 'u_fb', v_criada);
  perform teste.v24((r->>'aparelho_conhecido')::boolean and (r->>'aparelho_usado_desde')::timestamptz::date = (now() - interval '2 days')::date,
    'E2: aparelho já usado pelo servidor antes da criação: "conhecido", com a data do primeiro uso DELE (o de outro servidor não conta)');
  perform teste.v24(app.assinatura_criacao_aparelho('niteroi-rj', 'u_fb', v_criada + interval '1 hour') is null,
    'E2: criação mais nova que a trilha (senha zerada e criada de novo sem registro): nada é inventado');
  perform teste.v24(app.assinatura_criacao_aparelho('manaus-am', 'u_fb', v_criada) is null, 'E2: outro município não lê a trilha deste');
  perform teste.v24(not has_function_privilege('authenticated', 'app.assinatura_criacao_aparelho(text, text, timestamptz)', 'execute'),
    'E2: a função não é chamável pelo app (só pelas consultas da chefia)');

  -- E3
  m := app.relatorio_mudancas(
    '{"conteudo": {"razaoSocial": "Loja A", "obs": "ok", "fotos": [{"sha256": "aa"}, {"sha256": "bb"}], "docsFiscais": []}}'::jsonb,
    '{"conteudo": {"razaoSocial": "Loja B", "area": 12, "fotos": [{"sha256": "aa"}, {"sha256": "cc"}, {"sha256": "dd"}], "docsFiscais": []}}'::jsonb);
  perform teste.v24(jsonb_array_length(m) = 4
      and m @> '[{"campo": "razaoSocial", "antes": "Loja A", "depois": "Loja B"}]'::jsonb
      and m @> '[{"campo": "area", "depois": "12"}]'::jsonb
      and m @> '[{"campo": "obs", "antes": "ok"}]'::jsonb
      and m @> '[{"campo": "fotos", "tipo": "anexos", "entraram": 2, "sairam": 1}]'::jsonb,
    'E3: campos alterados, incluídos e apagados (antes → agora) e fotos que entraram/saíram; o que não mudou fica de fora');
  perform teste.v24(app.relatorio_mudancas('{"conteudo": {"a": 1}}', '{"conteudo": {"a": 1}}') = '[]'::jsonb, 'E3: nada mudou → lista vazia');
  m := app.relatorio_mudancas('{"conteudo": {}}', jsonb_build_object('conteudo', jsonb_build_object('t', repeat('x', 1000))));
  perform teste.v24(length(m->0->>'depois') = 300, 'E3: texto longo cortado em 300 caracteres');
end $t$;

reset role;
rollback;
select teste.v24(not exists (select 1 from public.dfp_demandas where id like 't24\_%'), 'teste 24 desfeito por inteiro');
select set_config('request.jwt.claim.sub', '', false);
