-- =====================================================================
-- DFP Campo 2.14.1 — CORREÇÕES URGENTES (Fase 0.5, parte de banco). Plano: docs/fases/FASE_0_5.md.
-- Idempotente (aplicar 2x seguidas não muda nada); sem begin/commit (pode ser reaplicada dentro de uma transação de teste);
-- SEGURA COMANDO A COMANDO: o deploy/atualizar.sh aplica cada comando confirmado sozinho, com o app em uso — nenhuma ordem
-- intermediária deixa evento de auditoria sem elo nem abre brecha (ver 3); a reversão (fim do arquivo) também.
-- Termina com app.instalar_trava_sandbox(). Depende só do esquema-base, da SaaS Fase 1 e do sandbox (Fase 2); funciona com
-- ou sem as migrações da 2.14/2.15. A REVERSÃO está comentada no fim do arquivo.
--
--  1. APP-CONF-1 (servidor): GATILHO em dfp_demandas (vale para a RPC dfp_salvar_demanda E para a gravação direta pela API
--     REST): recusa, com mensagem para o usuário (22023), fiscal, coordenação e autor ("criadoPor") que não sejam do município
--     da ficha. O que NÃO muda numa ficha existente não é reconferido (dados antigos). Sem sessão de usuário (rotinas internas,
--     agendador, migração v1) não confere. dfp_salvar_demanda volta a ser a da base (a regra mora no gatilho).
--     Coordenação (B8 novo): o FISCAL não muda a coordenação de ficha existente (42501, com mensagem); a ficha nova dele recebe
--     a coordenação dele. Coordenador, direção e administração continuam mudando (redistribuição).
--  1a. Formato do id (N1): gatilhos dfp_demandas_formato e dfp_documentos_formato (22023, com mensagem).
--     Apreensão e lacre: id de ficha/documento que não é do município (de outro município OU inexistente — mesma resposta,
--     sem oráculo) é aceito SEM vínculo e guardado como "vínculo pendente de conferência"; quando a ficha/documento chega ao
--     MESMO município (sincronização), o vínculo é feito sozinho.
--  2. SRV-1: índice em dfp_documentos(demanda_id). Medido com a carga da auditoria (40 mil fichas e 160 mil documentos em
--     Niterói): dfp_painel_indicadores > 60 s → 0,85 s (diretor) / 0,4 s (coordenador). Nenhum outro índice se justificou
--     (as demais lentidões da chefia são de consulta — SRV-5 — e não de índice).
--  3. SRV-2: a trilha de auditoria continua encadeada por município (mesmo hash, mesma verificação), mas o elo é feito no
--     COMMIT (gatilho de restrição adiado), e não mais no meio da transação de negócio: a trava da cadeia passa a ser a
--     ÚLTIMA trava pedida pela transação e fica só o tempo de encadear os eventos dela. Acaba o deadlock "linha × cadeia"
--     (chefia redistribuindo × fiscal sincronizando) e a espera de um fiscal pela transação longa de outro.
--     Ordem de instalação: imutabilidade nova → gatilho do commit → verificação → SÓ ENTÃO o gatilho de inserção passa a deixar
--     o evento pendente (enquanto o gatilho antigo encadeia na hora, o do commit encontra o evento já encadeado e sai).
--     Reparo automático: o commit encadeia também evento do município que uma transação já encerrada tenha deixado sem elo.
--     O elo só pode ser preenchido pelo próprio gatilho do commit (nenhum papel o preenche ou altera à mão; ver 3c).
--     Consequências: dentro da transação que gravou, o evento ainda não tem seq_cadeia/hash (fica 0/''); ocorrido_em continua
--     sendo a hora da gravação, então a ordem da cadeia (commit) pode diferir em milissegundos da ordem de ocorrido_em entre
--     transações simultâneas; um ALTER TABLE em dfp_auditoria não pode rodar na MESMA transação depois de gravar auditoria
--     ("pending trigger events") — migrações futuras devem alterar a tabela antes de auditar algo.
--  4. Telemetria de erros do cliente (LGPD): tabela dfp_erros_cliente (RLS ligada, sem acesso direto), registro saneado no
--     servidor (dfp_registrar_erro_cliente), painel do admin (dfp_admin_erros_cliente) e expurgo de 90 dias AGENDADO EM TODA
--     INSTALAÇÃO (job dfp-erros-cliente-expurgo, ver 4b): esta migração agenda sozinha onde há pg_cron; na nuvem também
--     supabase/nuvem/agendar-eletronico-sem-confirmacao.sql (obrigatório desde a v2.11), supabase/sql/agendar_webhooks.sql e
--     supabase/sql/agendar_integracao.sql (o mesmo nome: reagendar substitui, nunca duplica); no servidor próprio o
--     deploy/instalar.sh instala a linha no crontab (bash deploy/agendar-webhooks.sh basico).
-- SRV-12 (rotina mensal da 2.15 numa transação só) NÃO entra aqui: o tempo está nas chamadas por linha de app.prod_cfg dentro
-- de app.prod_apurar (não falta índice) e a correção exige transações por servidor chamadas pelo agendador (SRV-4).
-- Revisão de segurança independente da Fase 0.5 (corrigido aqui): M1 (janela do deploy na cadeia), M3 (REST direto em
-- dfp_demandas), B2 (elo forjável com variável de sessão), B3 (oráculo de ficha de outro município em lacre/apreensão),
-- B4 (saneamento da telemetria e expurgo agendado).
-- Reconferência de segurança (corrigido aqui, parte de banco):
--   N1 (XSS armazenado pelo id da ficha): o id de dfp_demandas e de dfp_documentos tem formato ^[A-Za-z0-9_.:-]{1,120}$ em
--      qualquer gravação nova (RPC, REST direto, rotina interna) — gatilho dfp_*_formato (1a); número da ficha e referência
--      (que vão para listas, PDF e a mensagem do despacho) sem caracteres de controle e com tamanho limitado; apreensão e lacre
--      não guardam referência pendente fora do formato. Fichas e documentos ANTIGOS fora do padrão continuam como estão
--      (consulta de conferência em 1a). O escape no app é da equipe do app (esta é a segunda barreira).
--   A1 da 3ª reconferência (o mesmo ataque pelo payload.lat/lng, que o app mostrava sem escape): latitude e longitude da ficha
--      só como número JSON ou texto numérico, na faixa (-90..90 / -180..180) — mesmo gatilho (1a), só valor novo; a migração
--      avisa (WARNING) quantos dados antigos estão fora do formato: ids, números da ficha, referências e coordenadas.
--   B8 novo (N3: o fiscal tirava a ficha da visão do próprio coordenador trocando a coordenação): só a chefia muda a
--      coordenação de uma ficha existente; a ficha nova do fiscal recebe a coordenação dele (1, gatilho dfp_demandas_municipio_ref).
--   N8 (expurgo só agendado com os arquivos da integração): ver 4 e 4b.
-- =====================================================================

-- ---------------------------------------------------------------------------------------------- 1. APP-CONF-1 (servidor)
-- Referências da ficha ao município DELA (new.tenant_id — o gatilho app.demandas_antes_gravar, que roda antes, já garante
-- que é o município de quem grava). Fiscal inexistente e fiscal de outro município recebem a MESMA resposta (sem oráculo).
-- Confere a coluna e o payload (o app lê fiscalId/coord do payload). Valor "novo" = que a ficha ainda não tinha (na coluna
-- ou no payload); o que já estava (dado antigo, ficha da v1) não é reconferido.
-- COORDENAÇÃO (reconferência de segurança, B8 novo / N3): a coordenação decide qual coordenador vê e supervisiona a ficha
-- (RLS pela coluna coordenacao). Só a CHEFIA (coordenador, diretor, admin) muda a coordenação de uma ficha existente — como o
-- fiscal_id ("redistribuição é atribuição da chefia", app.demandas_antes_gravar). Para o FISCAL:
--   * ficha NOVA: recebe a coordenação dele (a que vier no pedido é trocada pela dele, antes da conferência do município);
--   * ficha EXISTENTE: coordenação diferente da que a ficha tem → recusa (42501, mensagem para o usuário: o fiscal não muda; levar a
--     ficha para outra coordenação é com a direção ou a administração — o coordenador, pela RLS, não leva para outra coordenação a
--     ficha que supervisiona); a mesma de antes, vazia
--     ou completada pela RPC numa ficha antiga sem "coord" no payload (o fiscal não escolheu nada) → a ficha fica com a coordenação
--     que tinha (coluna), e o payload acompanha; ficha SEM coordenação → só a dele.
--   A recusa do nome antigo de coordenação renomeada (conferência do município, acima) vem antes: o app já trata essa mensagem.
create or replace function app.demandas_referencias_municipio() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v text; v_papel text; v_minha text; v_atual text;
begin
  -- sem sessão de usuário (rotinas internas, agendador, migração v1, papel de serviço): como app.demandas_antes_gravar
  if auth.uid() is null then return new; end if;
  for v in select distinct x from unnest(array[new.fiscal_id, new.payload->>'fiscalId']) x where coalesce(btrim(x), '') <> '' loop
    if (tg_op = 'INSERT' or v is distinct from old.fiscal_id and v is distinct from (old.payload->>'fiscalId'))
       and not exists (select 1 from public.dfp_servidores s where s.id = v and s.tenant_id = new.tenant_id) then
      raise exception 'DFP: o fiscal indicado na ficha não pertence ao seu município — a ficha não foi gravada. Escolha um fiscal da sua equipe.'
        using errcode = '22023';
    end if;
  end loop;
  for v in select distinct x from unnest(array[new.payload->>'criadoPor', new.payload->>'criado_por']) x where coalesce(btrim(x), '') <> '' loop
    if (tg_op = 'INSERT' or v is distinct from (old.payload->>'criadoPor') and v is distinct from (old.payload->>'criado_por')
                         and v is distinct from old.criado_por)
       and not exists (select 1 from public.dfp_servidores s where s.id = btrim(v) and s.tenant_id = new.tenant_id) then
      raise exception 'DFP: o autor indicado na ficha não pertence ao seu município — a ficha não foi gravada.' using errcode = '22023';
    end if;
  end loop;
  select s.role, nullif(btrim(s.coord), '') into v_papel, v_minha
    from public.dfp_servidores s where s.auth_user_id = auth.uid() and s.ativo limit 1;
  -- [B8] ficha nova do fiscal: a coordenação dele
  if tg_op = 'INSERT' and v_papel = 'fiscal' and v_minha is not null then
    new.coordenacao := v_minha;
    new.payload := coalesce(new.payload, '{}'::jsonb) || jsonb_build_object('coord', v_minha);
  end if;
  -- coordenação cadastrada no município ou usada por algum servidor dele (ativo ou não)
  for v in select distinct x from unnest(array[new.coordenacao, new.payload->>'coord']) x where coalesce(btrim(x), '') <> '' loop
    if (tg_op = 'INSERT' or v is distinct from old.coordenacao and v is distinct from (old.payload->>'coord'))
       and not exists (select 1 from public.dfp_coordenacoes c where c.tenant_id = new.tenant_id and lower(btrim(c.nome)) = lower(btrim(v)))
       and not exists (select 1 from public.dfp_servidores s where s.tenant_id = new.tenant_id and lower(btrim(s.coord)) = lower(btrim(v))) then
      raise exception 'DFP: a coordenação "%" não está cadastrada no seu município — a ficha não foi gravada. Escolha uma coordenação da lista (Equipe › Coordenações).',
        left(v, 80) using errcode = '22023';
    end if;
  end loop;
  -- [B8] ficha existente: o fiscal não muda a coordenação (vale para a RPC e para o PATCH direto)
  if tg_op = 'UPDATE' and v_papel = 'fiscal' then
    v_atual := coalesce(nullif(btrim(old.coordenacao), ''), nullif(btrim(old.payload->>'coord'), ''));
    for v in select distinct x from unnest(array[new.coordenacao, new.payload->>'coord']) x where coalesce(btrim(x), '') <> '' loop
      if lower(btrim(v)) in (lower(btrim(coalesce(old.coordenacao, ''))), lower(btrim(coalesce(old.payload->>'coord', '')))) then
        null;                                                   -- a mesma que a ficha já tinha (o app devolve o que leu)
      elsif v_atual is not null and coalesce(btrim(old.payload->>'coord'), '') = '' then
        null;                                                   -- ficha antiga sem "coord" no payload: a RPC completou com a do fiscal
      elsif v_atual is null and lower(btrim(v)) = lower(v_minha) then
        null;                                                   -- ficha sem coordenação: recebe a do fiscal, como a ficha nova
      else
        -- (3ª reconferência, I4: mensagem precisa. A anterior incluía a coordenação entre quem muda — mas, pela RLS, o coordenador
        -- não leva para outra coordenação a ficha que supervisiona; na prática quem leva é a direção ou a administração. A regra não
        -- mudou: este gatilho só barra o fiscal.)
        raise exception 'DFP: o fiscal não muda a coordenação de uma ficha — a ficha não foi gravada. Mantenha a coordenação "%" ou peça a mudança à sua chefia (levar a ficha para outra coordenação é com a direção ou a administração).',
          left(coalesce(v_atual, v_minha, 'sem coordenação'), 80) using errcode = '42501';
      end if;
    end loop;
    if v_atual is not null then
      -- a ficha continua com a coordenação que tinha (a coluna decide a supervisão); o payload acompanha
      new.coordenacao := case when coalesce(btrim(old.coordenacao), '') <> '' then old.coordenacao else v_atual end;
    elsif coalesce(btrim(new.coordenacao), '') <> '' or coalesce(btrim(new.payload->>'coord'), '') <> '' then
      new.coordenacao := v_minha;
    end if;
    if coalesce(btrim(new.coordenacao), '') <> '' and new.payload->>'coord' is distinct from new.coordenacao then
      new.payload := coalesce(new.payload, '{}'::jsonb) || jsonb_build_object('coord', new.coordenacao);
    end if;
  end if;
  return new;
end $$;
do $$ begin
  -- depois de dfp_demandas_antes_gravar (ordem alfabética dos gatilhos BEFORE), que confere sessão e município
  if not exists (select 1 from pg_trigger t where t.tgrelid = 'public.dfp_demandas'::regclass and t.tgname = 'dfp_demandas_municipio_ref') then
    create trigger dfp_demandas_municipio_ref before insert or update of fiscal_id, coordenacao, payload on public.dfp_demandas
      for each row execute function app.demandas_referencias_municipio();
  end if;
end $$;
-- dfp_salvar_demanda: a da base (a regra acima vale para ela também). Se uma versão anterior desta migração (2.14.1 de
-- desenvolvimento) deixou as conferências dentro da função, elas só repetem a do gatilho, com a mesma mensagem.

-- Apreensão e lacre (levantamento das RPCs que recebem id de fora: dfp_apreensao_registrar e dfp_lacre_registrar gravavam
-- demanda_id/documento_id do payload sem conferir o município). O app manda o id da ficha ABERTA (que pode ainda não ter
-- sincronizado), então id desconhecido não pode ser recusado; e recusar só o de outro município revelaria que ele existe
-- (ids d_<ms> são fáceis de adivinhar). Decisão (revisão B3): id que não é de ficha/documento do MESMO município — inexistente
-- ou de outro município, sem distinção — é aceito SEM vínculo (demanda_id/documento_id nulos) e fica em
-- demanda_ref_pendente/documento_ref_pendente ("vínculo pendente de conferência"); a resposta é a mesma nos dois casos e nada de
-- outro município é vinculado. Quando a ficha (ou o documento) com aquele id é gravada no MESMO município, o vínculo é feito
-- sozinho (gatilho abaixo). Gatilho (não muda as RPCs): vale para qualquer caminho de gravação.
do $$
declare t text;
begin
  -- (só quando falta: reaplicar não trava a tabela)
  foreach t in array array['dfp_apreensoes', 'dfp_lacres'] loop
    if to_regclass('public.' || t) is not null then
      if not exists (select 1 from pg_attribute a where a.attrelid = ('public.' || t)::regclass and a.attname = 'documento_ref_pendente' and not a.attisdropped) then
        execute format('alter table public.%I add column if not exists demanda_ref_pendente text, add column if not exists documento_ref_pendente text', t);
      end if;
      if to_regclass('public.' || t || '_ref_pendente_idx') is null then
        execute format('create index if not exists %I on public.%I (tenant_id) where demanda_ref_pendente is not null or documento_ref_pendente is not null',
                       t || '_ref_pendente_idx', t);
      end if;
    end if;
  end loop;
end $$;
-- Reconferência (N1): a referência pendente vai aparecer no painel de custódia do app; id fora do formato dos ids de ficha e
-- de documento (1a) nunca vai corresponder a uma ficha/documento novo — é recusado (a mesma resposta exista ou não em outro
-- município: o formato é público, não há oráculo). Ficha/documento ANTIGO do próprio município fora do padrão continua vinculando.
create or replace function app.referencias_do_municipio() returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if coalesce(new.demanda_id, '') <> '' and (tg_op = 'INSERT' or new.demanda_id is distinct from old.demanda_id) then
    if exists (select 1 from public.dfp_demandas d where d.id = new.demanda_id and d.tenant_id = new.tenant_id) then
      if new.demanda_ref_pendente = new.demanda_id then new.demanda_ref_pendente := null; end if;
    elsif new.demanda_id !~ '^[A-Za-z0-9_.:-]{1,120}$' then
      raise exception 'DFP: identificador da ficha inválido — use só letras sem acento, números e os sinais _ . : - (até 120 caracteres). Nada foi gravado.'
        using errcode = '22023';
    else
      new.demanda_ref_pendente := left(new.demanda_id, 120);
      new.demanda_id := null;
    end if;
  end if;
  if coalesce(new.documento_id, '') <> '' and (tg_op = 'INSERT' or new.documento_id is distinct from old.documento_id) then
    if exists (select 1 from public.dfp_documentos d where d.id = new.documento_id and d.tenant_id = new.tenant_id) then
      if new.documento_ref_pendente = new.documento_id then new.documento_ref_pendente := null; end if;
    elsif new.documento_id !~ '^[A-Za-z0-9_.:-]{1,120}$' then
      raise exception 'DFP: identificador do documento inválido — use só letras sem acento, números e os sinais _ . : - (até 120 caracteres). Nada foi gravado.'
        using errcode = '22023';
    else
      new.documento_ref_pendente := left(new.documento_id, 120);
      new.documento_id := null;
    end if;
  end if;
  return new;
end $$;
-- a ficha/documento chegou ao município: liga as apreensões e os lacres DESTE município que o citavam (pendentes)
create or replace function app.vincular_referencias_pendentes() returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if tg_table_name = 'dfp_demandas' then
    if exists (select 1 from public.dfp_apreensoes a where a.tenant_id = new.tenant_id and a.demanda_ref_pendente = new.id) then
      update public.dfp_apreensoes a set demanda_id = new.id where a.tenant_id = new.tenant_id and a.demanda_ref_pendente = new.id;
    end if;
    if exists (select 1 from public.dfp_lacres l where l.tenant_id = new.tenant_id and l.demanda_ref_pendente = new.id) then
      update public.dfp_lacres l set demanda_id = new.id where l.tenant_id = new.tenant_id and l.demanda_ref_pendente = new.id;
    end if;
  else
    if exists (select 1 from public.dfp_apreensoes a where a.tenant_id = new.tenant_id and a.documento_ref_pendente = new.id) then
      update public.dfp_apreensoes a set documento_id = new.id where a.tenant_id = new.tenant_id and a.documento_ref_pendente = new.id;
    end if;
    if exists (select 1 from public.dfp_lacres l where l.tenant_id = new.tenant_id and l.documento_ref_pendente = new.id) then
      update public.dfp_lacres l set documento_id = new.id where l.tenant_id = new.tenant_id and l.documento_ref_pendente = new.id;
    end if;
  end if;
  return null;
end $$;
do $$
declare t text;
begin
  if to_regclass('public.dfp_apreensoes') is null or to_regclass('public.dfp_lacres') is null then return; end if;
  foreach t in array array['dfp_apreensoes', 'dfp_lacres'] loop
    if not exists (select 1 from pg_trigger g where g.tgrelid = ('public.' || t)::regclass and g.tgname = t || '_municipio_ref') then
      execute format('create trigger %I before insert or update of demanda_id, documento_id on public.%I for each row execute function app.referencias_do_municipio()',
                     t || '_municipio_ref', t);
    end if;
  end loop;
  foreach t in array array['dfp_demandas', 'dfp_documentos'] loop
    if not exists (select 1 from pg_trigger g where g.tgrelid = ('public.' || t)::regclass and g.tgname = t || '_vincular_pendentes') then
      execute format('create trigger %I after insert on public.%I for each row execute function app.vincular_referencias_pendentes()',
                     t || '_vincular_pendentes', t);
    end if;
  end loop;
end $$;

-- ---------------------------------------------------------------------------------------------- 1a. [N1] formato dos identificadores
-- O app põe o id da ficha e do documento em atributos HTML (data-open-ficha="…", data-repo-view="…"), em seletores e em
-- caminhos do armazenamento. A RPC já conferia o formato (dfp_salvar_demanda: ^[A-Za-z0-9_.:-]+$, até 80; dfp_emitir_documento:
-- ^[A-Za-z0-9_-]{8,80}$), mas a gravação DIRETA pela API (o fiscal pode inserir a ficha dele em dfp_demandas — política
-- dfp_demandas_insert) aceitava qualquer texto: um id com aspas virava script na Distribuição do administrador (XSS armazenado).
-- Regra, em TODA gravação nova (RPC, REST direto e rotina interna sem sessão), também no id de documento (segunda barreira):
--   id: ^[A-Za-z0-9_.:-]{1,120}$. Formatos legítimos conferidos: app d_<ms>, d_test_<ms>_<n>, d_xlsx_<ms>_<n>, d_ret_<ms>,
--       doc_<hex32>; campanha (2.5) camp_<uuid>_<n>; demonstração demo_dNN, nit_demo_NN, sp_demo_NN; v1 d_leg1/doc_leg1;
--       testes t21_*, rev05_*, camp_*… — todos cabem (o "." e o ":" ficam para ids de integração; nenhum id legítimo usa outro sinal).
--   número da ficha (coluna numero_ficha e payload.numeroFicha) e referência (referencia_sei e payload.referencia): vão para
--       listas, PDF, nome de arquivo e para a MENSAGEM do despacho (WhatsApp, "Ficha Nº: *…*") — uma quebra de linha ou um
--       caractere de controle/direção (U+202A…U+202E, U+2066…U+2069, U+200E/F) forjaria linhas ou inverteria o texto. Sem
--       caracteres de controle; até 60 (número; os reais têm até ~20: <matrícula>-NNN, PROV-…, TESTE-NNN, números importados
--       da planilha) e 200 (referência; a coluna já é cortada em 120 pela RPC). O texto livre continua sendo escapado pelo app.
--   latitude e longitude (payload.lat e payload.lng — 3ª reconferência, A1): o app as punha sem escape no "Validar / Ver" da
--       chefia (o fiscal gravava '-22.9<img onerror=…>' pela RPC e o script rodava na sessão do administrador). Só número JSON
--       ou texto numérico (^-?\d{1,3}(\.\d{1,12})?$), na faixa -90..90 (lat) e -180..180 (lng); null, ausente ou "" = sem
--       coordenada. O app grava número (GPS do aparelho e endereço localizado no mapa; Nova Demanda, planilha, retorno, campanha
--       e demonstração gravam null ou o número). As colunas lat/lng de dfp_demandas são geradas do payload (app.num_seguro) e
--       não se gravam direto.
-- Só valor NOVO é conferido: ficha/documento antigo fora do padrão continua editável (o id não muda: app.demandas_antes_gravar).
-- Por que gatilho e não CHECK ... NOT VALID: o CHECK, mesmo NOT VALID, é conferido em TODO UPDATE da linha — uma ficha antiga
-- fora do padrão ficaria impossível de editar, e a recusa viria com a mensagem técnica da restrição (o gatilho dá a do DFP).
-- CONFERÊNCIA (dados antigos fora do padrão; a migração avisa quantos há de cada tipo — select app.registros_fora_do_padrao()):
--   select 'ficha' as tipo, tenant_id, id from public.dfp_demandas where id !~ '^[A-Za-z0-9_.:-]{1,120}$'
--   union all select 'documento', tenant_id, id from public.dfp_documentos where id !~ '^[A-Za-z0-9_.:-]{1,120}$';
--   select tenant_id, id, numero_ficha, referencia_sei, payload->'lat' as lat, payload->'lng' as lng from public.dfp_demandas
--    where not (app.linha_ok(numero_ficha, 60) and app.linha_ok(payload->>'numeroFicha', 60)
--               and app.linha_ok(referencia_sei, 200) and app.linha_ok(payload->>'referencia', 200)
--               and app.coordenada_ok(payload->'lat', 90) and app.coordenada_ok(payload->'lng', 180));
-- número da ficha / referência: uma linha, sem caracteres de controle nem de direção do texto, até p_max caracteres (vazio = ok)
create or replace function app.linha_ok(p text, p_max integer) returns boolean
language sql immutable set search_path = ''
as $$ select p is null or p = '' or (length(p) <= p_max and p !~ '[\x01-\x1F\x7F\u200E\u200F\u202A-\u202E\u2066-\u2069]') $$;
-- latitude/longitude do payload: número JSON ou texto numérico na faixa ±p_limite (null, ausente ou "" = sem coordenada)
create or replace function app.coordenada_ok(p jsonb, p_limite numeric) returns boolean
language sql immutable set search_path = ''
as $$
  select case
    when p is null or jsonb_typeof(p) = 'null' then true
    when jsonb_typeof(p) = 'number' then abs((p #>> '{}')::numeric) <= p_limite
    when jsonb_typeof(p) <> 'string' then false
    when (p #>> '{}') = '' then true
    when (p #>> '{}') ~ '^-?\d{1,3}(\.\d{1,12})?$' then abs((p #>> '{}')::numeric) <= p_limite
    else false
  end $$;
create or replace function app.registros_formato() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v text; k text;
  c_id constant text := '^[A-Za-z0-9_.:-]{1,120}$';
begin
  if (tg_op = 'INSERT' or new.id is distinct from old.id) and (new.id is null or new.id !~ c_id) then
    if tg_table_name = 'dfp_documentos' then
      raise exception 'DFP: identificador do documento inválido — use só letras sem acento, números e os sinais _ . : - (até 120 caracteres). O documento não foi gravado.'
        using errcode = '22023';
    end if;
    raise exception 'DFP: identificador da ficha inválido — use só letras sem acento, números e os sinais _ . : - (até 120 caracteres). A ficha não foi gravada.'
      using errcode = '22023';
  end if;
  if tg_table_name = 'dfp_demandas' then
    for v in select x from unnest(array[new.numero_ficha, new.payload->>'numeroFicha']) x where coalesce(x, '') <> '' loop
      if (tg_op = 'INSERT' or v is distinct from old.numero_ficha and v is distinct from (old.payload->>'numeroFicha'))
         and not app.linha_ok(v, 60) then
        raise exception 'DFP: número da ficha inválido (até 60 caracteres, sem quebra de linha nem caracteres de controle) — a ficha não foi gravada.'
          using errcode = '22023';
      end if;
    end loop;
    for v in select x from unnest(array[new.referencia_sei, new.payload->>'referencia']) x where coalesce(x, '') <> '' loop
      if (tg_op = 'INSERT' or v is distinct from old.referencia_sei and v is distinct from (old.payload->>'referencia'))
         and not app.linha_ok(v, 200) then
        raise exception 'DFP: referência (processo ou chamado) inválida (até 200 caracteres, sem quebra de linha nem caracteres de controle) — a ficha não foi gravada.'
          using errcode = '22023';
      end if;
    end loop;
    -- [A1 da 3ª reconferência] latitude/longitude: só número (o que não muda não é reconferido — dado antigo continua editável)
    foreach k in array array['lat', 'lng'] loop
      if (tg_op = 'INSERT' or (new.payload->k) is distinct from (old.payload->k))
         and not app.coordenada_ok(new.payload->k, case k when 'lat' then 90 else 180 end) then
        raise exception 'DFP: coordenada da ficha inválida — a latitude e a longitude têm de ser números (latitude entre -90 e 90, longitude entre -180 e 180). A ficha não foi gravada.'
          using errcode = '22023';
      end if;
    end loop;
  end if;
  return new;
end $$;
do $$ begin
  -- (só quando falta: reaplicar não trava as tabelas). A ordem entre os gatilhos BEFORE não importa: este só recusa, não muda nada
  if not exists (select 1 from pg_trigger t where t.tgrelid = 'public.dfp_demandas'::regclass and t.tgname = 'dfp_demandas_formato') then
    create trigger dfp_demandas_formato before insert or update of id, numero_ficha, referencia_sei, payload on public.dfp_demandas
      for each row execute function app.registros_formato();
  end if;
  if not exists (select 1 from pg_trigger t where t.tgrelid = 'public.dfp_documentos'::regclass and t.tgname = 'dfp_documentos_formato') then
    create trigger dfp_documentos_formato before insert or update of id on public.dfp_documentos
      for each row execute function app.registros_formato();
  end if;
end $$;
-- contagem dos dados ANTIGOS fora do formato (as mesmas regras do gatilho): ids de ficha e de documento, número da ficha,
-- referência e coordenadas (coluna ou payload). Para o aviso abaixo e para conferir depois: select app.registros_fora_do_padrao();
create or replace function app.registros_fora_do_padrao() returns jsonb
language sql stable set search_path = ''
as $$
  select jsonb_build_object(
    'fichas_id', (select count(*) from public.dfp_demandas d where d.id !~ '^[A-Za-z0-9_.:-]{1,120}$'),
    'documentos_id', (select count(*) from public.dfp_documentos d where d.id !~ '^[A-Za-z0-9_.:-]{1,120}$'),
    'numero_ficha', (select count(*) from public.dfp_demandas d
                      where not (app.linha_ok(d.numero_ficha, 60) and app.linha_ok(d.payload->>'numeroFicha', 60))),
    'referencia', (select count(*) from public.dfp_demandas d
                    where not (app.linha_ok(d.referencia_sei, 200) and app.linha_ok(d.payload->>'referencia', 200))),
    'coordenadas', (select count(*) from public.dfp_demandas d
                     where not (app.coordenada_ok(d.payload->'lat', 90) and app.coordenada_ok(d.payload->'lng', 180)))) $$;
-- aviso (não bloqueia): quanto dado antigo está fora do formato — continua como está e editável; corrija-o ou confira como o app
-- o mostra (consultas acima). O "Criar Retorno" do app copia número/referência numa linha só e a coordenada só se for número.
do $$
declare r jsonb := app.registros_fora_do_padrao();
begin
  if (r->>'fichas_id')::int + (r->>'documentos_id')::int + (r->>'numero_ficha')::int + (r->>'referencia')::int + (r->>'coordenadas')::int > 0 then
    raise warning 'DFP: dados ANTIGOS fora do formato que esta versão passa a exigir nas gravações novas: % ficha(s) e % documento(s) com identificador fora do padrão; % ficha(s) com número da ficha e % com referência fora do padrão (quebra de linha, caractere de controle ou longo demais); % ficha(s) com latitude/longitude que não é número. Continuam como estão e editáveis (só valor novo é conferido). Confira com  select app.registros_fora_do_padrao();  e as consultas da seção 1a de 20261215000100_correcoes_urgentes.sql.',
      r->>'fichas_id', r->>'documentos_id', r->>'numero_ficha', r->>'referencia', r->>'coordenadas';
  end if;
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
--       último elo já confirmado e preenche seq_cadeia, hash_anterior e hash (mesma fórmula: app.auditoria_hash) de todos os
--       eventos pendentes VISÍVEIS do município, na ordem de gravação: os desta transação e, se houver, os que uma transação já
--       encerrada deixou sem elo (reparo automático; os de transações em andamento não são visíveis e são encadeados no
--       commit delas);
--   (c) a imutabilidade (dfp_auditoria_imutavel) continua recusando UPDATE/DELETE, exceto o preenchimento único do elo de um
--       evento pendente feito DE DENTRO do gatilho do commit: o UPDATE tem de vir de um gatilho (pg_trigger_depth() > 1),
--       executando como o dono da função de encadeamento (SECURITY DEFINER; ninguém mais tem EXECUTE nela), e o elo tem de
--       ser exatamente o que o mecanismo calcularia (hash_anterior = último elo do município, seq maior que o último, hash
--       conferido, demais colunas iguais). Não depende de variável de sessão: nenhum papel (nem o de serviço, nem o dono numa
--       sessão comum) preenche ou altera elo à mão. O papel de serviço também perde UPDATE/DELETE/TRUNCATE/TRIGGER na tabela;
--   (d) a verificação percorre só os eventos com elo; os pendentes (desta transação — encadeados no commit — ou, se houver,
--       os deixados sem elo por transação encerrada — encadeados no próximo commit do município) são contados, não "violada".
-- ORDEM (segura comando a comando, com o app em uso): (c) → (b) → gatilhos → (d) → (a). Enquanto o app.auditoria_encadear antigo
-- encadeia na hora, o gatilho do commit encontra o evento já encadeado e sai; quando (a) entra, o gatilho do commit já existe.
create or replace function app.auditoria_imutavel() returns trigger
language plpgsql set search_path = ''
as $$
declare v_ult public.dfp_auditoria;
begin
  if tg_op = 'UPDATE'
     and pg_catalog.pg_trigger_depth() > 1                                          -- vem de dentro de um gatilho...
     and current_user = (select r.rolname from pg_catalog.pg_proc p join pg_catalog.pg_roles r on r.oid = p.proowner   -- ...o do commit
                          where p.oid = pg_catalog.to_regprocedure('app.auditoria_encadear_commit()'))
     and old.seq_cadeia = 0 and old.hash = '' and new.seq_cadeia > 0 and new.hash ~ '^[0-9a-f]{64}$'
     and new.hash = app.auditoria_hash(new)
     and (to_jsonb(new) - array['seq_cadeia', 'hash_anterior', 'hash']) = (to_jsonb(old) - array['seq_cadeia', 'hash_anterior', 'hash']) then
    select * into v_ult from public.dfp_auditoria x where x.tenant_id = new.tenant_id and x.seq_cadeia > 0 order by x.seq_cadeia desc limit 1;
    if new.hash_anterior is not distinct from v_ult.hash and new.seq_cadeia > coalesce(v_ult.seq_cadeia, 0) then
      return new;
    end if;
  end if;
  raise exception 'DFP: registro append-only (%), alteração/exclusão proibida', tg_table_name using errcode = '42501';
end $$;

create or replace function app.auditoria_encadear_commit() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare a public.dfp_auditoria; v_prev text;
begin
  -- a trava da cadeia é pedida no commit, depois de todas as travas de linha da transação
  perform pg_advisory_xact_lock(hashtext('dfp_auditoria:' || new.tenant_id));
  -- já encadeado (pelo gatilho antigo, ou junto com um evento anterior desta transação): nada a fazer
  if not exists (select 1 from public.dfp_auditoria x where x.id = new.id and x.seq_cadeia = 0 and x.hash = '') then return null; end if;
  select x.hash into v_prev from public.dfp_auditoria x
   where x.tenant_id = new.tenant_id and x.seq_cadeia > 0 order by x.seq_cadeia desc limit 1;
  for a in select * from public.dfp_auditoria x where x.tenant_id = new.tenant_id and x.seq_cadeia = 0 and x.hash = '' order by x.id loop
    a.seq_cadeia := nextval('public.dfp_auditoria_cadeia_seq');
    a.hash_anterior := v_prev;
    a.hash := app.auditoria_hash(a);
    update public.dfp_auditoria x set seq_cadeia = a.seq_cadeia, hash_anterior = a.hash_anterior, hash = a.hash where x.id = a.id;
    v_prev := a.hash;
  end loop;
  return null;
end $$;
-- só o dono executa (e só como gatilho): ninguém monta outro gatilho com ela
revoke all on function app.auditoria_encadear_commit() from public, anon, authenticated, service_role;
-- eventos pendentes (o gatilho do commit e a verificação procuram por eles): índice parcial, quase sempre vazio. Só quando falta
-- (reaplicar não trava a trilha). Em trilha muito grande, crie antes, fora da migração, com o MESMO nome:
--   create index concurrently if not exists dfp_auditoria_pendentes_idx on public.dfp_auditoria (tenant_id, id) where seq_cadeia = 0;
do $$ begin
  if to_regclass('public.dfp_auditoria_pendentes_idx') is null then
    create index if not exists dfp_auditoria_pendentes_idx on public.dfp_auditoria (tenant_id, id) where seq_cadeia = 0;
  end if;
end $$;

-- gatilhos só são (re)criados quando faltam ou estão diferentes: reaplicar a migração numa transação que já gravou auditoria
-- (eventos adiados pendentes) não esbarra em "pending trigger events". Troca da imutabilidade e criação do gatilho do commit
-- num comando só.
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
-- a trilha é append-only: o papel de serviço insere e lê, não altera, não apaga, não esvazia, não monta gatilho nela
revoke update, delete, truncate, trigger, references on table public.dfp_auditoria from service_role;

create or replace function public.dfp_verificar_cadeia_auditoria(p_limite integer default 20000)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare v public.dfp_servidores := app.exigir_servidor(); r public.dfp_auditoria; v_prev text; v_n integer := 0; v_pend integer;
        v_minha boolean := coalesce(current_setting('dfp.auditoria_pendente', true), '') = 'sim';
begin
  if v.role not in ('diretor', 'admin') then raise exception 'DFP: verificação restrita à direção/admin' using errcode = '42501'; end if;
  -- 2.14.1: evento ainda sem elo não faz parte da cadeia (é encadeado no commit — o desta transação — ou no próximo commit
  -- do município — o que uma transação encerrada deixou sem elo): contado à parte
  select count(*) into v_pend from public.dfp_auditoria a where a.tenant_id = v.tenant_id and a.seq_cadeia = 0 and a.hash = '';
  for r in select * from public.dfp_auditoria a where a.tenant_id = v.tenant_id and not (a.seq_cadeia = 0 and a.hash = '')
            order by a.seq_cadeia asc limit greatest(1, least(p_limite, 200000)) loop
    v_n := v_n + 1;
    if r.hash_anterior is distinct from v_prev or r.hash <> app.auditoria_hash(r) then
      return jsonb_build_object('status', 'violada', 'verificados', v_n, 'registro_id', r.id, 'ocorrido_em', r.ocorrido_em);
    end if;
    v_prev := r.hash;
  end loop;
  return jsonb_build_object('status', 'integra', 'verificados', v_n, 'ultimo_hash', v_prev)
      || case when v_pend > 0 then jsonb_build_object(case when v_minha then 'pendentes_desta_transacao' else 'pendentes_sem_elo' end, v_pend)
              else '{}'::jsonb end;
end $$;

-- POR ÚLTIMO: o gatilho de inserção passa a deixar o evento pendente (o gatilho do commit já existe)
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

-- ---------------------------------------------------------------------------------------------- 4. Telemetria de erros do cliente
-- Só dados técnicos: versão, tela, código, mensagem e pilha SANEADAS no servidor, navegador resumido (família/versão/sistema,
-- sem modelo do aparelho). O APP NÃO ENVIA TEXTO LIVRE (conteúdo de ficha, de formulário, argumentos de RPC): nome de pessoa
-- não é reconhecível com segurança por padrão; o saneamento do servidor é a segunda barreira e mascara o que reconhece (ver
-- app.erro_cliente_sanear). Base legal: execução de política pública / interesse legítimo (servidor público em serviço);
-- retenção de 90 dias.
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

-- Texto técnico sem dado pessoal reconhecível. Mascara: e-mail (também %40), JWT/Bearer, chave=valor sensível (token, senha,
-- CPF, RG, placa, CEP, lat/lng...), "nome:/endereço:/mãe: texto", valor de chave do Postgres (Key (x)=(...)), query string e
-- fragmento de URL, CNPJ/CPF com qualquer pontuação ou espaço, RG, CEP, coordenadas, placa (Mercosul e antiga), telefone (com e
-- sem DDD), endereço ("Rua/Av./Travessa ... nº"), trecho entre aspas que não seja identificador técnico ('length' fica),
-- prováveis nomes (depois de contribuinte/autuado/Sr./Sra., 2+ palavras em MAIÚSCULAS, "Nome de Sobrenome"), sequências longas
-- de letras+dígitos (10+) e de dígitos (6+). Não reconhece: nome isolado ou em minúsculas — por isso o app não envia texto livre.
create or replace function app.erro_cliente_sanear(p text, p_max integer) returns text
language plpgsql immutable set search_path = ''
as $$
declare
  v text := left(coalesce(p, ''), 8000); m text;
  -- fronteiras de palavra que não dependem do locale do banco (letras acentuadas contam como letra)
  c_antes constant text := '(?<![0-9A-Za-zÀ-ÖØ-öø-ÿ_])';
  c_depois constant text := '(?![0-9A-Za-zÀ-ÖØ-öø-ÿ_])';
  c_mai constant text := 'A-ZÀ-ÖØ-Ý';
  c_min constant text := 'a-zß-öø-ÿ';
begin
  v := regexp_replace(v, '[\x01-\x08\x0B\x0C\x0E-\x1F\x7F]', ' ', 'g');
  -- e-mail (também codificado em URL: %40)
  v := regexp_replace(v, '[A-Za-z0-9._%+-]+(@|%40)[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+', '[email]', 'gi');
  -- tokens (JWT, Bearer)
  v := regexp_replace(v, 'eyJ[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]*', '[token]', 'g');
  v := regexp_replace(v, '(bearer)\s+[A-Za-z0-9._~+/=-]{8,}', '\1 [token]', 'gi');
  -- valor de chave do Postgres: Key (coluna)=(valor)
  v := regexp_replace(v, '(key \([^)]{0,200}\)=\()[^)]*\)', '\1[oculto])', 'gi');
  -- chave=valor / chave: valor sensível (o valor até o próximo separador)
  v := regexp_replace(v, '(token|access_token|refresh_token|apikey|api_key|senha|password|secret|importar|cpf|cnpj|e-?mail|telefone|celular|whatsapp|'
                         || 'identidade|renavam|chassi|inscri[cç][aã]o|matr[ií]cula|latitude|longitude)(\s*[=:]\s*)[^\s&#,;"''<>)]+', '\1\2[oculto]', 'gi');
  v := regexp_replace(v, c_antes || '(rg|cnh|cep|placa|fone|lat|lng|lon|nis|pis)(\s*[=:]\s*)[^\s&#,;"''<>)]+', '\1\2[oculto]', 'gi');
  -- chave: texto livre (nome, endereço...) até o próximo separador
  v := regexp_replace(v, c_antes || '(nome|nome_?completo|m[ãa]e|pai|contribuinte|autuad[oa]|interessad[oa]|respons[áa]vel|propriet[áa]ri[oa]|raz[ãa]o_?social|'
                         || 'razaoSocial|endere[çc]o|logradouro|complemento|bairro)(\s*[=:]\s*)[^;,\n|"''<>(){}\[\]]+', '\1\2[oculto]', 'gi');
  -- query string e fragmento de URL (o caminho e a posição arquivo:linha:coluna ficam)
  v := regexp_replace(v, '((https?|wss?)://[^\s?#"''<>()]*)\?[^\s#"''<>():]*', '\1?[...]', 'gi');
  v := regexp_replace(v, '((https?|wss?)://[^\s?#"''<>()]*)#[^\s"''<>():]*', '\1#[...]', 'gi');
  -- CNPJ alfanumérico com máscara (12.ABC.345/01DE-35; com espaços, só em maiúsculas) e numérico com qualquer pontuação
  v := regexp_replace(v, '\m[0-9A-Za-z]{2}\.[0-9A-Za-z]{3}\.[0-9A-Za-z]{3}/[0-9A-Za-z]{4}-?[0-9]{2}\M', '[cnpj]', 'g');
  v := regexp_replace(v, '\m[0-9A-Z]{2}[.\s][0-9A-Z]{3}[.\s][0-9A-Z]{3}[/\s][0-9A-Z]{4}[-\s]?[0-9]{2}\M', '[cnpj]', 'g');
  v := regexp_replace(v, '\m[0-9]{2}[.\s/-]?[0-9]{3}[.\s/-]?[0-9]{3}[.\s/-]?[0-9]{4}[.\s/-]?[0-9]{2}\M', '[cnpj]', 'g');
  -- CPF com qualquer pontuação ou espaço entre os grupos (529.982.247-25, 123 456 789 09, 123-456-789/09)
  v := regexp_replace(v, '\m[0-9]{3}[.\s/-]?[0-9]{3}[.\s/-]?[0-9]{3}[.\s/-]?[0-9]{2}\M', '[cpf]', 'g');
  -- CNPJ alfanumérico sem máscara (só quando o dígito verificador confere)
  for m in select distinct x[1] from regexp_matches(v, '\m([0-9A-Z]{12}[0-9]{2})\M', 'g') x loop
    if m ~ '[A-Z]' and app.cnpj_valido(m) then v := replace(v, m, '[cnpj]'); end if;
  end loop;
  -- RG com pontuação (12.345.678-9, 1.234.567, 1234567-X)
  v := regexp_replace(v, '\m[0-9]{1,2}\.[0-9]{3}\.[0-9]{3}(-?[0-9Xx])?' || c_depois, '[rg]', 'g');
  v := regexp_replace(v, '\m[0-9]{5,9}-[0-9Xx]' || c_depois, '[rg]', 'g');
  -- CEP (24020-005, 24.020-005)
  v := regexp_replace(v, '\m[0-9]{2}\.?[0-9]{3}-[0-9]{3}\M', '[cep]', 'g');
  -- coordenadas: par (-22.9035,-43.2095 / -3,1190;-60,0217), valor com 4+ casas, valor negativo com 3+
  v := regexp_replace(v, '-?\m[0-9]{1,3}[.,][0-9]{3,}\s*[,;/ ]\s*-?[0-9]{1,3}[.,][0-9]{3,}\M', '[coord]', 'g');
  v := regexp_replace(v, '-?\m[0-9]{1,3}[.,][0-9]{4,}\M', '[coord]', 'g');
  v := regexp_replace(v, '(^|[^0-9A-Za-z_.])-[0-9]{1,3}[.,][0-9]{3,}\M', '\1[coord]', 'g');
  -- placa de veículo: Mercosul (ABC1D23) e antiga (ABC-1234, ABC 1234)
  v := regexp_replace(v, c_antes || '[A-Za-z]{3}-?[0-9][A-Za-z0-9][0-9]{2}' || c_depois, '[placa]', 'g');
  v := regexp_replace(v, c_antes || '[A-Z]{3}\s[0-9][A-Z0-9][0-9]{2}' || c_depois, '[placa]', 'g');
  -- telefone: (21) 99999-9999, 21 9999-9999, +55 21 99999 9999, 99999-9999, 2722-1234
  v := regexp_replace(v, '(\+?55[\s.-]?)?\(?\m[0-9]{2}\)?[\s.-]?9?[0-9]{4}[\s.-]?[0-9]{4}\M', '[telefone]', 'g');
  v := regexp_replace(v, '\m9?[0-9]{4}[\s.-][0-9]{4}\M', '[telefone]', 'g');
  -- endereço: "Rua/Av./Travessa/R. ... nº 12" (logradouro e número)
  v := regexp_replace(v, c_antes || '(rua|avenida|av|travessa|trav|tv|estrada|estr|rodovia|rod|alameda|al|pra[çc]a|largo|beco|ladeira|servid[ãa]o|viela)\.?\s+'
                         || '[^0-9\n;|,()"''<>\[\]{}]{1,60}(,?\s*(n[º°o]?\.?\s*)?[0-9]+[A-Za-z]?' || c_depois || ')?', '[endereco]', 'gi');
  v := regexp_replace(v, c_antes || 'R\.\s+[^0-9\n;|,()"''<>\[\]{}]{1,60}(,?\s*(n[º°o]?\.?\s*)?[0-9]+[A-Za-z]?' || c_depois || ')?', '[endereco]', 'g');
  -- trecho entre aspas que não é identificador técnico ('length', "dfp_demandas_pkey", "public.x" ficam): mascarado
  for m in select distinct x[1] from regexp_matches(v, '("[^"\n]{1,200}"|''[^''\n]{1,200}'')', 'g') x loop
    if substr(m, 2, length(m) - 2) !~ '^[a-z_$][A-Za-z0-9_$.]*$' then
      v := replace(v, m, left(m, 1) || '[texto]' || right(m, 1));
    end if;
  end loop;
  -- prováveis nomes: depois de contribuinte/autuado/Sr./Sra...; 2+ palavras em MAIÚSCULAS; "Nome de Sobrenome"
  v := regexp_replace(v, c_antes || '([Cc]ontribuinte|CONTRIBUINTE|[Aa]utuad[oa]|AUTUAD[OA]|[Ii]nteressad[oa]|INTERESSAD[OA]|[Rr]espons[áa]vel|RESPONS[ÁA]VEL|'
                         || '[Pp]ropriet[áa]ri[oa]|PROPRIET[ÁA]RI[OA]|[Rr]equerente|REQUERENTE|[Dd]enunciante|DENUNCIANTE|[Nn]otificad[oa]|NOTIFICAD[OA]|'
                         || '[Ss]rs?\.?|SRS?\.?|[Ss]ra\.?|SRA\.?|[Ss]enhora?|SENHORA?|[Dd]ona|DONA)\s+'
                         || '[' || c_mai || '][^\s,;:|()\[\]{}"''<>]*(\s+((d[aeo]s?|e|D[AEO]S?|E)\s+)?[' || c_mai || '][^\s,;:|()\[\]{}"''<>]*)*', '\1 [nome]', 'g');
  v := regexp_replace(v, c_antes || '[' || c_mai || ']{2,}(\s+(E\s+)?[' || c_mai || ']{2,})+' || c_depois, '[nome]', 'g');
  v := regexp_replace(v, c_antes || '[' || c_mai || '][' || c_min || ']+(\s+[' || c_mai || '][' || c_min || ']+)*(\s+(d[aeo]s?|e)\s+[' || c_mai || '][' || c_min || ']+)+'
                         || c_depois, '[nome]', 'g');
  -- sequências longas de letras e dígitos misturados (protocolo, chassi, inscrição, chave): 10+ caracteres
  v := regexp_replace(v, c_antes || '(?=[A-Za-z]*[0-9])(?=[0-9]*[A-Za-z])[A-Za-z0-9]{10,}' || c_depois, '[id]', 'g');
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

  -- expurgo (90 dias) também aqui, em lotes pequenos, aproveitando o registro — além do agendado (dfp_srv_erros_cliente_expurgar)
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

-- Expurgo completo (> 90 dias), AGENDADO uma vez por dia (03:17 UTC) em TODA instalação — ver 4b:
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

-- ---------------------------------------------------------------------------------------------- 4b. [N8] expurgo agendado em toda instalação
-- Antes o job só existia onde alguém rodava os arquivos da INTEGRAÇÃO (que pedem o segredo do Vault e o PROJECT_REF): um
-- município sem e-Cidade/SEI ficava só com o expurgo em lote feito a cada erro novo. Agora o MESMO job (nome
-- dfp-erros-cliente-expurgo, '17 3 * * *', select public.dfp_srv_erros_cliente_expurgar()) é agendado por:
--   * esta migração, quando o banco tem pg_cron (nuvem — toda instalação a partir da v2.11 o tem — ou servidor próprio que o
--     ativou): reagenda só se faltar ou estiver diferente; sem pg_cron, avisa (NOTICE) e segue;
--   * nuvem: supabase/nuvem/agendar-eletronico-sem-confirmacao.sql (agendamento obrigatório desde a v2.11, SQL puro),
--     supabase/sql/agendar_webhooks.sql e supabase/sql/agendar_integracao.sql — todos removem o job de mesmo nome antes de
--     agendar: rodar mais de um, ou de novo, deixa UM job;
--   * servidor próprio (sem pg_cron): deploy/instalar.sh chama "bash deploy/agendar-webhooks.sh basico", que instala a linha no
--     crontab de quem roda o Docker (troca qualquer linha "expurgo-erros" anterior; não instala se o pg_cron já tem o job).
--     Instalação já existente que só roda o deploy/atualizar.sh: rode uma vez  bash deploy/agendar-webhooks.sh basico.
-- Conferência: nuvem  select jobname, schedule, command from cron.job where jobname = 'dfp-erros-cliente-expurgo';
--              servidor próprio  crontab -l | grep expurgo-erros
do $$
declare v_cmd constant text := 'select public.dfp_srv_erros_cliente_expurgar()';
begin
  if to_regclass('cron.job') is null or to_regprocedure('cron.schedule(text, text, text)') is null then
    raise notice 'DFP: pg_cron ausente — o expurgo diário da telemetria (dfp-erros-cliente-expurgo) fica com o agendamento básico: nuvem supabase/nuvem/agendar-eletronico-sem-confirmacao.sql; servidor próprio bash deploy/agendar-webhooks.sh basico (o deploy/instalar.sh já chama).';
    return;
  end if;
  if exists (select 1 from cron.job j where j.jobname = 'dfp-erros-cliente-expurgo' and j.schedule = '17 3 * * *' and j.command = v_cmd)
     and (select count(*) from cron.job j where j.jobname = 'dfp-erros-cliente-expurgo') = 1 then
    return;
  end if;
  perform cron.unschedule(j.jobid) from cron.job j where j.jobname = 'dfp-erros-cliente-expurgo';
  perform cron.schedule('dfp-erros-cliente-expurgo', '17 3 * * *', v_cmd);
exception when insufficient_privilege then
  raise warning 'DFP: sem permissão para agendar no pg_cron — rode supabase/nuvem/agendar-eletronico-sem-confirmacao.sql (SQL Editor, papel postgres) para agendar o expurgo diário da telemetria.';
end $$;

-- ---------------------------------------------------------------------------------------------- 5. Privilégios
do $$
declare f text;
begin
  -- funções de gatilho: ninguém além do dono executa (EXECUTE é exigido para montar gatilho com elas)
  foreach f in array array['app.auditoria_encadear_commit()', 'app.auditoria_imutavel()', 'app.referencias_do_municipio()',
                           'app.demandas_referencias_municipio()', 'app.vincular_referencias_pendentes()', 'app.registros_formato()'] loop
    execute format('revoke all on function %s from public, anon, authenticated, service_role', f);
  end loop;
  -- internas (chamadas pela RPC, que é SECURITY DEFINER, ou pelo gatilho de formato): só o dono
  foreach f in array array['app.erro_cliente_sanear(text, integer)', 'app.erro_cliente_ua(text)', 'app.linha_ok(text, integer)',
                           'app.coordenada_ok(jsonb, numeric)', 'app.registros_fora_do_padrao()'] loop
    execute format('revoke all on function %s from public, anon, authenticated, service_role', f);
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
-- REVERSÃO (manual, no SQL Editor / psql, papel postgres; faça backup antes). Volta ao comportamento da 2.14.0.
-- Segura comando a comando (com o app em uso), nesta ordem: o gatilho de inserção volta a encadear na hora ANTES de o
-- gatilho do commit sair (os eventos pendentes de transações em andamento ainda são encadeados no commit delas; o DROP
-- TRIGGER espera essas transações terminarem).
--
--   -- 3. cadeia de auditoria (primeiro o gatilho de inserção, depois o do commit e a imutabilidade, por último a verificação)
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
--   do $f$ begin
--     drop trigger if exists dfp_auditoria_encadear_commit on public.dfp_auditoria;
--     drop trigger if exists dfp_auditoria_imutavel on public.dfp_auditoria;
--     create trigger dfp_auditoria_imutavel before update or delete on public.dfp_auditoria
--       for each row execute function app.bloquear_alteracao();
--   end $f$;
--   drop function if exists app.auditoria_encadear_commit();
--   drop function if exists app.auditoria_imutavel();
--   drop index if exists public.dfp_auditoria_pendentes_idx;
--   grant update, delete, truncate, trigger, references on table public.dfp_auditoria to service_role;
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
--   -- 4. telemetria (apaga os registros de erro — não há outro dado nela). Primeiro o agendamento do expurgo (4b): no pg_cron
--   --    (nuvem) sai aqui; no servidor próprio tire a linha "expurgo-erros" do crontab (crontab -e). Não rode mais os arquivos
--   --    de agendamento da 2.14.1 depois de reverter (eles agendariam de novo uma função que não existe).
--   do $f$ begin
--     if to_regclass('cron.job') is not null then
--       perform cron.unschedule(j.jobid) from cron.job j where j.jobname = 'dfp-erros-cliente-expurgo';
--     end if;
--   end $f$;
--   drop function if exists public.dfp_registrar_erro_cliente(jsonb);
--   drop function if exists public.dfp_admin_erros_cliente(integer);
--   drop function if exists public.dfp_srv_erros_cliente_expurgar();
--   drop function if exists app.erro_cliente_sanear(text, integer);
--   drop function if exists app.erro_cliente_ua(text);
--   drop table if exists public.dfp_erros_cliente;
--
--   -- 2. índice
--   drop index if exists public.dfp_documentos_demanda_idx;
--
--   -- 1a. formato do id, do número da ficha, da referência (N1) e das coordenadas (A1 da 3ª reconferência)
--   drop trigger if exists dfp_demandas_formato on public.dfp_demandas;
--   drop trigger if exists dfp_documentos_formato on public.dfp_documentos;
--   drop function if exists app.registros_formato();
--   drop function if exists app.registros_fora_do_padrao();
--   drop function if exists app.coordenada_ok(jsonb, numeric);
--   drop function if exists app.linha_ok(text, integer);
--
--   -- 1. APP-CONF-1: gatilho de dfp_demandas (com a regra da coordenação do B8) e vínculo de apreensão/lacre (as referências
--   --    pendentes de conferência se perdem: consulte antes  select tenant_id, numero, demanda_ref_pendente,
--   --    documento_ref_pendente from public.dfp_apreensoes where demanda_ref_pendente is not null or documento_ref_pendente
--   --    is not null;  e o mesmo em public.dfp_lacres)
--   drop trigger if exists dfp_demandas_municipio_ref on public.dfp_demandas;
--   drop function if exists app.demandas_referencias_municipio();
--   drop trigger if exists dfp_demandas_vincular_pendentes on public.dfp_demandas;
--   drop trigger if exists dfp_documentos_vincular_pendentes on public.dfp_documentos;
--   drop function if exists app.vincular_referencias_pendentes();
--   drop trigger if exists dfp_apreensoes_municipio_ref on public.dfp_apreensoes;
--   drop trigger if exists dfp_lacres_municipio_ref on public.dfp_lacres;
--   drop function if exists app.referencias_do_municipio();
--   alter table public.dfp_apreensoes drop column if exists demanda_ref_pendente, drop column if exists documento_ref_pendente;
--   alter table public.dfp_lacres drop column if exists demanda_ref_pendente, drop column if exists documento_ref_pendente;
--
--   notify pgrst, 'reload schema';
-- =====================================================================
