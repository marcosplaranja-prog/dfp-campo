-- =====================================================================
-- DFP Campo 2.14.0 — Migração A: BASE DA INTEGRAÇÃO (e-Cidade/DBSeller por agente na rede do município + SEI LESTE)
-- Comum aos dois sistemas. Idempotente (aplicar 2x seguidas não muda nada); sem begin/commit (pode ser reaplicada
-- dentro de uma transação de teste). As migrações B (cobrança/e-Cidade) e C (SEI) dependem desta.
--
--  1. Módulos de plano próprios (integracao_ecidade, integracao_sei): o fluxo SEI deixa de depender de api_webhooks (B12).
--  2. Catálogos: eventos (§2.5/§2.9/§2.11 da síntese + auto.simular e sei.processo_consultar), tipos de pendência
--     (síntese + CRITICA E2/E4/E5/E9/E12/J1/J3) e códigos de erro (§2.12 + CRITICA). B e C acrescentam linhas com
--     "insert … on conflict do nothing" (nunca alteram as restrições desta migração).
--  3. Conectores v2: sistema (GENERICO/ECIDADE/SEI), modo (PUSH/PULL/DIRETO/MANUAL), config sem segredos, versão do
--     contrato, último contato, pausa e desvio de relógio. B1: tipo PROCESSO_SEI/SEI → sistema SEI. Um conector ativo
--     por sistema e município (duplicados antigos são desativados e auditados antes do índice único).
--  4. Segredos fora da leitura do app: HMAC por conector com rotação (anterior vale 24 h); chave de acesso do SEI no Vault
--     do Supabase quando existir (E18), senão em coluna sem nenhum GRANT ao app.
--  5. Fila de saída v2 (outbox): UUID, chave de idempotência, sequência por entidade, entregas, ack, conclusão, SHA-256 do
--     payload (preservado no expurgo, LGPD L-02). Leitura pelo app sem payload nem resposta (só colunas de controle).
--     E6: a reserva do push (dfp_fila_reservar_eventos) pega SÓ conector PUSH não pausado — nunca PULL/DIRETO/MANUAL.
--     E3: evento de ESCRITA (auto.definitivo, cancelamento, sei.* de escrita) não entra na fila nem é entregue enquanto o
--     conector não está liberado (e-Cidade em simulação/sem homologação; SEI sem contrato do WSDL verificado, sem
--     hipótese legal, sem órgão ou sem homologação) — a simulação usa auto.simular e nunca consome a chave do real.
--     E11: ENTREGUE sem retorno além do prazo (config.entregue_max_horas, padrão 26 h) volta à fila (e-Cidade é idempotente
--     pela chave) ou vira INCERTO + pendência SEI_INCERTO (SEI não é idempotente).
--     E17: "Regerar e reenviar" remonta o snapshot atual (gancho da migração B/C), novo evento_uuid com a mesma chave.
--     Ack amarrado à entrega (DEFEITO-J-3 do teste ponta a ponta): cada reserva é uma entrega nova (entrega_seq, que só
--     cresce) e vai no envelope como `tentativa`; o executor a devolve no ack e o de uma entrega vencida é ignorado
--     (dfp_srv_fila_ack) — com dois agentes do mesmo conector, a escrita no SEI não se repete.
--  6. Caixa de entrada (inbox) somente acréscimo; vínculos externos; pendências humanas (painel); nonces; reconciliações;
--     diagnósticos (desvio de relógio, impressões digitais aprovadas × recebidas). Mensagens de pendência e de problema em
--     linguagem do usuário; o técnico (evento, código, erro cru) em campo separado (codigo, detalhe.evento/tecnico).
--  7. RPCs do serviço (service_role: Edge Functions integracao-fila/-retorno/-pdf, sei-direto, pg_cron) e do app
--     (admin/chefia), todas SECURITY DEFINER com search_path = '' e isolamento por município.
-- Ganchos opcionais (criados pelas migrações B/C; esta migração os chama só se existirem e nunca os sobrescreve):
--   app.integracao_aplicar_ecidade/_sei(p_conector text, p_tipo text, p_entidade text, p_payload jsonb) returns text
--     (stubs aqui, criados só se ausentes; p_payload = envelope de retorno completo e validado)
--   app.cobranca_rotina(text) / app.sei_rotina(text) returns jsonb
--   app.integracao_regerar_payload_ecidade/_sei(public.dfp_eventos_saida) returns jsonb
--   app.integracao_evento_descartado_ecidade/_sei(public.dfp_eventos_saida, text) returns void
--   app.integracao_resolver_pendencia_ecidade/_sei(public.dfp_integracao_pendencias, text, jsonb) returns jsonb
--   app.validar_config_ecidade_extra/app.validar_config_sei_extra(jsonb) returns text[]
-- =====================================================================

-- ---------------------------------------------------------------------------------------------- 1. módulos de plano
insert into public.features (key, name, category, is_addon_eligible, description) values
  ('integracao_ecidade', 'Integração e-Cidade', 'enterprise', true,
   'Lançamento do auto definitivo no e-Cidade por agente na rede do município e retorno da cobrança (pago, parcelado, dívida ativa, CDA, execução).'),
  ('integracao_sei', 'Integração SEI', 'enterprise', true,
   'Processo e documentos no SEI (SEI LESTE / SEI Municípios RJ e outras instâncias): modo manual, agente ou direto; andamentos e retorno de assinatura.')
on conflict (key) do update set name = excluded.name, category = excluded.category,
  is_addon_eligible = excluded.is_addon_eligible, description = excluded.description;
insert into public.plan_features (plan_id, feature_key, enabled)
values ('enterprise', 'integracao_ecidade', true), ('enterprise', 'integracao_sei', true)
on conflict (plan_id, feature_key) do nothing;

-- ---------------------------------------------------------------------------------------------- 2. utilitários
-- módulo de plano exigido por sistema de conector (genérico continua no API e Webhooks)
create or replace function app.integracao_modulo(p_sistema text) returns text
language sql immutable set search_path = ''
as $$ select case upper(coalesce(p_sistema, '')) when 'ECIDADE' then 'integracao_ecidade' when 'SEI' then 'integracao_sei' else 'api_webhooks' end $$;

create or replace function app.integracao_modulo_nome(p_sistema text) returns text
language sql immutable set search_path = ''
as $$ select case upper(coalesce(p_sistema, '')) when 'ECIDADE' then 'Integração e-Cidade' when 'SEI' then 'Integração SEI' else 'API e Webhooks' end $$;

create or replace function app.integracao_tem_modulo(p_tenant text, p_sistema text) returns boolean
language sql stable security definer set search_path = ''
as $$ select app.tem_modulo(p_tenant, app.integracao_modulo(p_sistema)) $$;

-- data/hora ISO 8601 com o fuso do município (2026-12-01T14:35:00-03:00)
create or replace function app.iso_tz(p_ts timestamptz, p_tenant text) returns text
language plpgsql stable security definer set search_path = ''
as $$
declare z text := app.fuso(p_tenant); s integer;
begin
  if p_ts is null then return null; end if;
  s := extract(epoch from ((p_ts at time zone z) - (p_ts at time zone 'UTC')))::integer;
  return to_char(p_ts at time zone z, 'YYYY-MM-DD"T"HH24:MI:SS') || case when s < 0 then '-' else '+' end
      || lpad((abs(s) / 3600)::text, 2, '0') || ':' || lpad(((abs(s) % 3600) / 60)::text, 2, '0');
end $$;

-- booleano de um campo JSON (true/false ou "true"/"false"); ausente/nulo → null; outro valor → erro
create or replace function app.integracao_bool(p jsonb, p_nome text default 'campo') returns boolean
language plpgsql immutable set search_path = ''
as $$ begin
  if p is null or jsonb_typeof(p) = 'null' then return null; end if;
  if jsonb_typeof(p) = 'boolean' then return (p #>> '{}')::boolean; end if;
  if jsonb_typeof(p) = 'string' and lower(p #>> '{}') in ('true', 'false') then return lower(p #>> '{}')::boolean; end if;
  raise exception 'DFP: % deve ser verdadeiro ou falso', p_nome using errcode = '22023';
end $$;

-- inteiro opcional de um campo JSON dentro dos limites (ausente/nulo = válido)
create or replace function app.integracao_json_inteiro(p jsonb, p_min bigint default 1, p_max bigint default 2147483647) returns boolean
language sql immutable set search_path = ''
as $$ select p is null or jsonb_typeof(p) = 'null'
          or (jsonb_typeof(p) = 'number' and (p #>> '{}') ~ '^[0-9]{1,12}$' and (p #>> '{}')::bigint between p_min and p_max) $$;

-- chaves que parecem segredo em qualquer nível da configuração (segredo nunca fica em config: §4.1, §7.11, E18)
create or replace function app.integracao_chaves_proibidas(p jsonb, p_caminho text default '') returns text[]
language plpgsql immutable set search_path = ''
as $$
declare k text; v jsonb; r text[] := '{}';
begin
  if jsonb_typeof(p) = 'object' then
    for k, v in select x.key, x.value from jsonb_each(p) x loop
      if lower(k) ~ '(segredo|secret|senha|password|passwd|token|chave_acesso|chave_sei|identificacao_servico|identificacaoservico|api_?key|private|privad|dsn|credencial|credential)' then
        r := r || (p_caminho || k);
      end if;
      r := r || app.integracao_chaves_proibidas(v, p_caminho || k || '.');
    end loop;
  elsif jsonb_typeof(p) = 'array' then
    for v in select x.value from jsonb_array_elements(p) x loop
      r := r || app.integracao_chaves_proibidas(v, p_caminho || '[].');
    end loop;
  end if;
  return r;
end $$;

-- ---------------------------------------------------------------------------------------------- 3. catálogos
-- 3.1 eventos (saída DFP → conector; entrada conector → DFP). status_origem: o que o retorno faz com o evento de saída
--     de origem (em_resposta_a). escrita: grava no sistema externo (só sai com o conector liberado: E3/S1/B-00).
--     regeravel: "Regerar e reenviar" remonta o snapshot (E17) pelo gancho do sistema. sequenciado: entra na ordem por documento
--     (o pull entrega um por documento); a simulação (auto.simular) não segura nada — nem o lançamento real.
create table if not exists public.dfp_integracao_eventos (
  evento text primary key check (evento ~ '^[a-z][a-z0-9_]*([.][a-z][a-z0-9_]*)+$' and length(evento) <= 80),
  sentido text not null check (sentido in ('SAIDA', 'ENTRADA')),
  sistema text not null check (sistema in ('GENERICO', 'ECIDADE', 'SEI')),
  descricao text not null,
  status_origem text check (status_origem is null or status_origem in ('CONCLUIDO', 'REJEITADO', 'INCERTO')),
  escrita boolean not null default false,
  regeravel boolean not null default false
);
alter table public.dfp_integracao_eventos add column if not exists sequenciado boolean not null default true;
insert into public.dfp_integracao_eventos (evento, sentido, sistema, descricao, status_origem, escrita, regeravel) values
  ('documento.emitido', 'SAIDA', 'GENERICO', 'Documento emitido (webhook genérico, sem dados pessoais).', null, false, false),
  ('documento.assinado', 'SAIDA', 'GENERICO', 'Documento assinado (webhook genérico).', null, false, false),
  ('documento.enviado', 'SAIDA', 'GENERICO', 'Documento enviado ao autuado (webhook genérico).', null, false, false),
  ('documento.cancelado', 'SAIDA', 'GENERICO', 'Documento cancelado (webhook genérico).', null, false, false),
  ('documento.retificado', 'SAIDA', 'GENERICO', 'Documento retificado (webhook genérico).', null, false, false),
  ('documento.rascunho', 'SAIDA', 'GENERICO', 'Documento voltou a rascunho (webhook genérico).', null, false, false),
  ('documento.assinatura_sei_solicitada', 'SAIDA', 'GENERICO', 'Legado: pedido de assinatura ao middleware SEI do município.', null, false, false),
  ('multa.definitiva', 'SAIDA', 'GENERICO', 'Legado 2.13: multa definitiva ao conector do sistema tributário (PUSH).', null, false, false),
  ('contribuinte.verificar', 'SAIDA', 'ECIDADE', 'Verifica o contribuinte (CGM, inscrições) no e-Cidade sem gravar nada.', null, false, true),
  ('auto.definitivo', 'SAIDA', 'ECIDADE', 'Lança o auto definitivo no e-Cidade (débito em Diversos).', null, true, true),
  ('auto.simular', 'SAIDA', 'ECIDADE', 'Simulação (dry-run) do lançamento: executa e desfaz; nunca consome a chave do lançamento real.', null, false, true),
  ('auto.cancelamento_solicitado', 'SAIDA', 'ECIDADE', 'Cancela o débito lançado (anulação, redução, decisão).', null, true, true),
  ('ecidade.situacao_solicitada', 'SAIDA', 'ECIDADE', 'Pede a situação atual do débito (botão Atualizar).', null, false, false),
  ('ecidade.reconciliacao_solicitada', 'SAIDA', 'ECIDADE', 'Reconciliação diária dos vínculos ativos.', null, false, false),
  ('ecidade.diagnostico_solicitado', 'SAIDA', 'ECIDADE', 'Diagnóstico do pacote dfp_integracao (botão Testar).', null, false, false),
  ('sei.documento_registrar', 'SAIDA', 'SEI', 'Inclui o documento (PDF assinado) no processo SEI, abrindo o processo se preciso.', null, true, true),
  ('sei.andamento_lancar', 'SAIDA', 'SEI', 'Lança andamento no processo SEI.', null, true, false),
  ('sei.processo_enviar', 'SAIDA', 'SEI', 'Envia o processo à unidade de julgamento/recurso.', null, true, false),
  ('sei.processo_concluir', 'SAIDA', 'SEI', 'Conclui o processo no SEI.', null, true, false),
  ('sei.processo_verificar', 'SAIDA', 'SEI', 'Confere no SEI um número de processo informado à mão.', null, false, false),
  ('sei.processo_consultar', 'SAIDA', 'SEI', 'Consulta o processo no SEI pelo número (importação de demanda).', null, false, false),
  ('sei.descoberta_solicitada', 'SAIDA', 'SEI', 'Testar e descobrir: unidades, tipos, séries, hipóteses legais e teste de contrato do WSDL.', null, false, false),
  ('ecidade.contribuinte_verificado', 'ENTRADA', 'ECIDADE', 'Resultado da verificação do contribuinte.', 'CONCLUIDO', false, false),
  ('ecidade.debito_lancado', 'ENTRADA', 'ECIDADE', 'Débito lançado no e-Cidade (numpre).', 'CONCLUIDO', false, false),
  ('ecidade.lancamento_simulado', 'ENTRADA', 'ECIDADE', 'Simulação do lançamento concluída (nada gravado).', 'CONCLUIDO', false, false),
  ('ecidade.lancamento_rejeitado', 'ENTRADA', 'ECIDADE', 'Lançamento recusado pelo e-Cidade.', 'REJEITADO', false, false),
  ('ecidade.situacao_atualizada', 'ENTRADA', 'ECIDADE', 'Situação do débito mudou (pago, parcelado, dívida ativa...).', 'CONCLUIDO', false, false),
  ('ecidade.debito_cancelado', 'ENTRADA', 'ECIDADE', 'Débito cancelado no e-Cidade.', 'CONCLUIDO', false, false),
  ('ecidade.cancelamento_rejeitado', 'ENTRADA', 'ECIDADE', 'Cancelamento recusado (pago, inscrito, ajuizado...).', 'REJEITADO', false, false),
  ('ecidade.reconciliacao_resultado', 'ENTRADA', 'ECIDADE', 'Resultado da reconciliação diária.', 'CONCLUIDO', false, false),
  ('ecidade.diagnostico', 'ENTRADA', 'ECIDADE', 'Diagnóstico do pacote no banco do e-Cidade.', 'CONCLUIDO', false, false),
  ('sei.processo_registrado', 'ENTRADA', 'SEI', 'Processo criado no SEI.', 'CONCLUIDO', false, false),
  ('sei.documento_registrado', 'ENTRADA', 'SEI', 'Documento incluído no SEI.', 'CONCLUIDO', false, false),
  ('sei.documento_assinado', 'ENTRADA', 'SEI', 'Documento assinado/autenticado no SEI.', 'CONCLUIDO', false, false),
  ('sei.andamento_lancado', 'ENTRADA', 'SEI', 'Andamento lançado no processo SEI.', 'CONCLUIDO', false, false),
  ('sei.processo_enviado', 'ENTRADA', 'SEI', 'Processo enviado à unidade de destino.', 'CONCLUIDO', false, false),
  ('sei.processo_concluido', 'ENTRADA', 'SEI', 'Processo concluído no SEI.', 'CONCLUIDO', false, false),
  ('sei.processo_verificado', 'ENTRADA', 'SEI', 'Resultado da conferência de processo informado.', 'CONCLUIDO', false, false),
  ('sei.processo_consultado', 'ENTRADA', 'SEI', 'Dados do processo consultado no SEI.', 'CONCLUIDO', false, false),
  ('sei.operacao_rejeitada', 'ENTRADA', 'SEI', 'Operação recusada pelo SEI (Fault de acesso, negócio ou infraestrutura).', 'REJEITADO', false, false),
  ('sei.operacao_incerta', 'ENTRADA', 'SEI', 'Tempo esgotado depois do envio: não se sabe se o SEI gravou.', 'INCERTO', false, false),
  ('sei.descoberta', 'ENTRADA', 'SEI', 'Resultado do Testar e descobrir (inclui o teste de contrato do WSDL).', 'CONCLUIDO', false, false)
on conflict (evento) do update set sentido = excluded.sentido, sistema = excluded.sistema, descricao = excluded.descricao,
  status_origem = excluded.status_origem, escrita = excluded.escrita, regeravel = excluded.regeravel;
update public.dfp_integracao_eventos set sequenciado = false where evento = 'auto.simular' and sequenciado;

-- 3.2 tipos de pendência humana (painel de erros). acoes: o que a tela oferece em "Resolver".
create table if not exists public.dfp_integracao_pendencia_tipos (
  tipo text primary key check (tipo ~ '^[A-Z][A-Z0-9_]{2,60}$'),
  sistema text check (sistema is null or sistema in ('ECIDADE', 'SEI')),
  titulo text not null,
  orientacao text not null,
  acoes text[] not null default array['MARCAR_RESOLVIDA', 'DESCARTAR']
    check (acoes <@ array['INFORMAR_NUMCGM', 'CONFIRMAR_VALOR', 'CONFIRMAR_SUJEITO', 'INFORMAR_PROTOCOLO_SEI', 'REENVIAR', 'DESCARTAR', 'MARCAR_RESOLVIDA']::text[])
);
insert into public.dfp_integracao_pendencia_tipos (tipo, sistema, titulo, orientacao, acoes) values
  ('CGM_AMBIGUO', 'ECIDADE', 'Contribuinte com mais de um cadastro (CGM) no e-Cidade', 'Confirme com a Fazenda qual é o CGM do autuado, informe o número aqui e o lançamento é reenviado.', array['INFORMAR_NUMCGM', 'REENVIAR', 'MARCAR_RESOLVIDA', 'DESCARTAR']),
  ('CGM_INCOMPLETO', 'ECIDADE', 'Cadastro (CGM) incompleto no e-Cidade', 'Complete o CGM no e-Cidade (ou informe o número de um CGM correto) e reenvie.', array['INFORMAR_NUMCGM', 'REENVIAR', 'MARCAR_RESOLVIDA', 'DESCARTAR']),
  ('CNPJ_ALFANUMERICO', 'ECIDADE', 'CNPJ alfanumérico sem suporte no e-Cidade', 'Lance o débito na tela do e-Cidade e registre a cobrança no DFP, ou aguarde a versão do e-Cidade com suporte.', array['MARCAR_RESOLVIDA', 'DESCARTAR']),
  ('MAPA_AUSENTE', 'ECIDADE', 'Infração sem receita/procedência mapeada', 'Cadastre o de-para da infração (Integrações › De-para) e reenvie.', array['REENVIAR', 'MARCAR_RESOLVIDA', 'DESCARTAR']),
  ('DADOS_INCOMPLETOS', null, 'Dados do auto incompletos para o lançamento', 'Confirme o sujeito passivo (CPF/CNPJ, nome e domicílio com município) e o valor; depois reenvie.', array['CONFIRMAR_SUJEITO', 'REENVIAR', 'MARCAR_RESOLVIDA', 'DESCARTAR']),
  ('VALOR_A_CONFIRMAR', null, 'Valor da multa precisa de confirmação', 'O valor foi extraído do texto do auto: confira o valor e a memória de cálculo antes do lançamento.', array['CONFIRMAR_VALOR', 'MARCAR_RESOLVIDA']),
  ('LANCAMENTO_REJEITADO', 'ECIDADE', 'Lançamento recusado pelo e-Cidade', 'Veja o código e a mensagem, corrija a causa e use Reenviar (o DFP remonta os dados atuais quando preciso).', array['REENVIAR', 'MARCAR_RESOLVIDA', 'DESCARTAR']),
  ('DUPLICIDADE_SUSPEITA', 'ECIDADE', 'Possível débito já lançado à mão no e-Cidade', 'Confira com a Fazenda se o débito do auto já existe; não lance de novo sem certeza.', array['MARCAR_RESOLVIDA', 'DESCARTAR', 'REENVIAR']),
  ('CANCELAMENTO_BLOQUEADO', 'ECIDADE', 'Cancelamento recusado: débito com pagamento', 'Houve pagamento: a restituição é rito próprio da Fazenda.', array['MARCAR_RESOLVIDA']),
  ('REQUER_ATO_PROCURADORIA', 'ECIDADE', 'Cancelamento depende de ato da Procuradoria', 'O débito está parcelado, inscrito em dívida ou ajuizado: encaminhe o ofício à Procuradoria.', array['MARCAR_RESOLVIDA']),
  ('SEI_INCERTO', 'SEI', 'Operação no SEI sem confirmação', 'Confira no SEI se o processo/documento foi criado: informe o protocolo, ou reenvie depois de 1 hora (risco de duplicar).', array['INFORMAR_PROTOCOLO_SEI', 'REENVIAR', 'MARCAR_RESOLVIDA', 'DESCARTAR']),
  ('SEI_REJEITADO', 'SEI', 'Operação recusada pelo SEI', 'Veja a mensagem do SEI (unidade, tipo, série, permissão), corrija a configuração e reenvie.', array['REENVIAR', 'MARCAR_RESOLVIDA', 'DESCARTAR']),
  ('CONFIG_INVALIDA', null, 'Configuração da integração com problema', 'Veja as falhas do diagnóstico, corrija a configuração e use Testar de novo.', array['MARCAR_RESOLVIDA']),
  ('DIVERGENCIA_RECONCILIACAO', 'ECIDADE', 'Divergência entre o DFP e o e-Cidade', 'Confira o débito no e-Cidade e no DFP; registre a correção e marque como resolvida.', array['MARCAR_RESOLVIDA', 'DESCARTAR']),
  ('DEAD_LETTER', null, 'Evento não entregue depois de várias tentativas', 'Verifique o agente/sistema de destino e use Reenviar ou Descartar.', array['REENVIAR', 'MARCAR_RESOLVIDA', 'DESCARTAR']),
  ('CONECTOR_SEM_CONTATO', null, 'Agente sem contato com o DFP', 'Verifique o serviço dfp-agente na rede do município (ligado, rede de saída, relógio). A pendência fecha sozinha no próximo contato.', array['MARCAR_RESOLVIDA']),
  ('CONFIG_DIVERGENTE', 'ECIDADE', 'Configuração do DFP difere dos parâmetros gravados no e-Cidade', 'Instituição, usuário, departamento ou procedência enviados não conferem com o que o DBA gravou no e-Cidade: alinhe e reenvie.', array['REENVIAR', 'MARCAR_RESOLVIDA', 'DESCARTAR']),
  ('PROCDIVER_NAO_AUTORIZADA', 'ECIDADE', 'Procedência não autorizada no e-Cidade', 'A procedência (procdiver) não está na lista autorizada pelo DBA: corrija o de-para ou peça a inclusão.', array['REENVIAR', 'MARCAR_RESOLVIDA', 'DESCARTAR']),
  ('VALOR_ACIMA_DO_LIMITE', 'ECIDADE', 'Valor acima do teto aceito pelo e-Cidade', 'Confirme o valor com a Fazenda; o teto é parâmetro do e-Cidade (DBA). Lance à mão se for o caso.', array['REENVIAR', 'MARCAR_RESOLVIDA', 'DESCARTAR']),
  ('TITULAR_ALTERADO', 'ECIDADE', 'Débito passou a outro titular no e-Cidade', 'A multa é pessoal do autuado: não inscreva em dívida contra o novo titular; trate com a Procuradoria.', array['MARCAR_RESOLVIDA']),
  ('PROCEDENCIA_DIVIDA_MANUAL', 'ECIDADE', 'Procedência da dívida escolhida à mão na inscrição', 'Esta versão do e-Cidade não vincula receita e procedência: siga o procedimento da Fazenda na inscrição em dívida.', array['MARCAR_RESOLVIDA']),
  ('PROCEDENCIA_DIVIDA_INCOMPATIVEL', 'ECIDADE', 'Multa inscrita em procedência tributária', 'A CDA sairia com natureza e fundamento errados: avise a Procuradoria (ofício pronto no detalhe).', array['MARCAR_RESOLVIDA']),
  ('VERIFICAR_PETICAO', 'SEI', 'Petição no SEI depois da ciência: confira antes de constituir', 'Há documento incluído por usuário externo no processo: registre a defesa/recurso se for o caso.', array['MARCAR_RESOLVIDA']),
  ('DOMICILIO_NAO_CONFIRMADO', 'ECIDADE', 'Domicílio do autuado não confirmado', 'O endereço do ato não é domicílio: confirme o domicílio (cadastro mobiliário, BrasilAPI, declarado) antes de criar o CGM.', array['CONFIRMAR_SUJEITO', 'MARCAR_RESOLVIDA']),
  ('CANCELAMENTO_REQUER_BAIXA_BOLETO', 'ECIDADE', 'Cancelamento com boleto ou PIX emitido', 'Peça à Fazenda a baixa do boleto/PIX registrado no banco e reenvie o cancelamento.', array['REENVIAR', 'MARCAR_RESOLVIDA']),
  ('FINGERPRINT_DIVERGENTE', 'ECIDADE', 'e-Cidade atualizado: funções oficiais mudaram', 'Lançamentos suspensos. Rode a bateria de homologação na versão nova e aprove as impressões digitais.', array['MARCAR_RESOLVIDA']),
  ('CALCULO_INDISPONIVEL', 'ECIDADE', 'Valor atualizado indisponível', 'O cálculo do e-Cidade devolveu erro: o valor atualizado não é mostrado até o próximo cálculo válido.', array['MARCAR_RESOLVIDA']),
  ('RETORNO_REJEITADO', null, 'Retorno do sistema externo não aplicado', 'O DFP recebeu o retorno mas não conseguiu aplicá-lo: corrija a causa e use Reenviar (reaplica o retorno guardado).', array['REENVIAR', 'MARCAR_RESOLVIDA', 'DESCARTAR']),
  ('RELOGIO_DESSINCRONIZADO', null, 'Relógio do servidor do agente fora de hora', 'Ajuste o NTP do servidor do agente: pedidos fora de ±5 minutos são recusados.', array['MARCAR_RESOLVIDA']),
  ('CONECTOR_PAUSADO', null, 'Conector pausado (acesso negado)', 'Corrija a credencial/permissão no sistema externo e use Retomar no conector.', array['MARCAR_RESOLVIDA']),
  ('SEI_PROCESSO_INEXISTENTE', 'SEI', 'Processo SEI informado não encontrado', 'Confira o número do processo no SEI e informe de novo.', array['INFORMAR_PROTOCOLO_SEI', 'MARCAR_RESOLVIDA', 'DESCARTAR']),
  ('SEI_ASSINATURA_DIVERGENTE', 'SEI', 'Assinatura no SEI por usuário diferente do fiscal', 'O documento foi assinado no SEI por outra pessoa: a autoria não é reconhecida.', array['MARCAR_RESOLVIDA'])
on conflict (tipo) do update set sistema = excluded.sistema, titulo = excluded.titulo, orientacao = excluded.orientacao, acoes = excluded.acoes;

-- 3.3 códigos de erro padronizados (§2.12 + CRITICA). prefixo: GERAARRECAD_<n>, CALCULO_INDISPONIVEL_<n>.
create table if not exists public.dfp_integracao_codigos (
  codigo text primary key check (codigo ~ '^[A-Z][A-Z0-9_]{2,60}$'),
  sistema text check (sistema is null or sistema in ('ECIDADE', 'SEI')),
  descricao text not null,
  pendencia_tipo text references public.dfp_integracao_pendencia_tipos(tipo),
  definitivo boolean not null default true,
  prefixo boolean not null default false
);
insert into public.dfp_integracao_codigos (codigo, sistema, descricao, pendencia_tipo, definitivo, prefixo) values
  ('CONTRATO_VERSAO_NAO_SUPORTADA', null, 'Versão do contrato (envelope/esquema) não suportada pelo destino.', null, true, false),
  ('ESQUEMA_INVALIDO', null, 'Mensagem fora do esquema do contrato v2.', null, true, false),
  ('SESSAO_INCOMPLETA', 'ECIDADE', 'Sessão do e-Cidade incompleta (instituição/usuário/departamento).', 'CONFIG_INVALIDA', true, false),
  ('CONFIG_PROCDIVER', 'ECIDADE', 'Procedência de diversos inválida (tipo, validade ou instituição).', 'CONFIG_INVALIDA', true, false),
  ('CONFIG_PROCED_TRIBUTARIA', 'ECIDADE', 'Procedência da dívida é tributária (a multa exige não tributária).', 'CONFIG_INVALIDA', true, false),
  ('CONFIG_FISCALPROC', 'ECIDADE', 'Procedência fiscal (modo AUTO) inválida.', 'CONFIG_INVALIDA', true, false),
  ('CONFIG_INFLATOR', 'ECIDADE', 'Inflator do ano ausente (modo AUTO).', 'CONFIG_INVALIDA', true, false),
  ('CGM_AMBIGUO', 'ECIDADE', 'Mais de um CGM para o documento.', 'CGM_AMBIGUO', true, false),
  ('CGM_INCOMPLETO', 'ECIDADE', 'CGM sem campos obrigatórios.', 'CGM_INCOMPLETO', true, false),
  ('CNPJ_ALFANUMERICO_SEM_SUPORTE_ECIDADE', 'ECIDADE', 'CNPJ alfanumérico não suportado pelo e-Cidade.', 'CNPJ_ALFANUMERICO', true, false),
  ('MUNICIPIO_IBGE_NAO_ENCONTRADO', 'ECIDADE', 'Município (código IBGE) do domicílio não encontrado no e-Cidade.', 'DADOS_INCOMPLETOS', true, false),
  ('DOCUMENTO_INVALIDO', null, 'CPF/CNPJ inválido.', 'DADOS_INCOMPLETOS', true, false),
  ('CARACTERE_INVALIDO', 'ECIDADE', 'Texto com caractere fora do Latin-1.', 'DADOS_INCOMPLETOS', true, false),
  ('VALOR_PRECISAO', 'ECIDADE', 'Valor perderia centavos no modo AUTO (real).', 'LANCAMENTO_REJEITADO', true, false),
  ('GERAARRECAD', 'ECIDADE', 'fc_geraarrecad devolveu erro (o número indica o código oficial).', 'LANCAMENTO_REJEITADO', true, true),
  ('AUTODEINFRACAO_TEXTO', 'ECIDADE', 'fc_autodeinfracao não confirmou o cálculo.', 'LANCAMENTO_REJEITADO', true, false),
  ('POS_VERIFICACAO_FALHOU', 'ECIDADE', 'Conferência posterior do lançamento divergiu (desfeito).', 'LANCAMENTO_REJEITADO', true, false),
  ('DUPLICIDADE_SUSPEITA', 'ECIDADE', 'Já existe diverso com o marcador do documento sem vínculo.', 'DUPLICIDADE_SUSPEITA', true, false),
  ('CANCELAMENTO_BLOQUEADO_PAGO', 'ECIDADE', 'Débito com pagamento não é cancelado.', 'CANCELAMENTO_BLOQUEADO', true, false),
  ('REQUER_ATO_PROCURADORIA', 'ECIDADE', 'Débito parcelado/inscrito/ajuizado: cancelamento é ato da Procuradoria.', 'REQUER_ATO_PROCURADORIA', true, false),
  ('NAO_ENCONTRADO', null, 'Registro não encontrado no sistema externo.', null, true, false),
  ('FINGERPRINT_DIVERGENTE', 'ECIDADE', 'Funções oficiais do e-Cidade diferentes das aprovadas.', 'FINGERPRINT_DIVERGENTE', false, false),
  ('ERRO_INTERNO', null, 'Erro interno no destino (transitório).', null, false, false),
  ('CONFIG_DIVERGENTE', 'ECIDADE', 'Parâmetros enviados divergem dos gravados no e-Cidade (E2).', 'CONFIG_DIVERGENTE', true, false),
  ('PROCDIVER_NAO_AUTORIZADA', 'ECIDADE', 'Procedência fora da lista autorizada no e-Cidade (E2).', 'PROCDIVER_NAO_AUTORIZADA', true, false),
  ('VALOR_ACIMA_DO_LIMITE', 'ECIDADE', 'Valor acima do teto gravado no e-Cidade (E2).', 'VALOR_ACIMA_DO_LIMITE', true, false),
  ('TITULAR_ALTERADO', 'ECIDADE', 'O débito passou a outro titular (E4).', 'TITULAR_ALTERADO', true, false),
  ('PROCEDENCIA_DIVIDA_MANUAL', 'ECIDADE', 'Versão sem vínculo receita × procedência (E5).', 'PROCEDENCIA_DIVIDA_MANUAL', true, false),
  ('PROCEDENCIA_DIVIDA_INCOMPATIVEL', 'ECIDADE', 'Dívida inscrita com procedência tributária (E5).', 'PROCEDENCIA_DIVIDA_INCOMPATIVEL', true, false),
  ('CANCELAMENTO_REQUER_BAIXA_BOLETO', 'ECIDADE', 'Há recibo/boleto/PIX emitido para o débito (E12).', 'CANCELAMENTO_REQUER_BAIXA_BOLETO', true, false),
  ('CALCULO_INDISPONIVEL', 'ECIDADE', 'fc_calcula devolveu código de erro (E9).', 'CALCULO_INDISPONIVEL', false, true),
  ('DOMICILIO_NAO_CONFIRMADO', 'ECIDADE', 'Domicílio vindo do local da infração não cria CGM (J3).', 'DOMICILIO_NAO_CONFIRMADO', true, false),
  ('MAPA_AUSENTE', 'ECIDADE', 'Infração sem de-para vigente.', 'MAPA_AUSENTE', true, false),
  ('DADOS_INCOMPLETOS', null, 'Dados obrigatórios ausentes no documento.', 'DADOS_INCOMPLETOS', true, false),
  ('ENTREGAS_ESGOTADAS', null, 'O evento foi entregue o número máximo de vezes sem conclusão.', 'DEAD_LETTER', true, false),
  ('SEI_ACESSO_NEGADO', 'SEI', 'O SEI recusou o acesso (serviço, chave, IP ou permissão).', 'CONFIG_INVALIDA', true, false),
  ('SEI_REGRA_NEGOCIO', 'SEI', 'O SEI recusou a operação por regra de negócio.', 'SEI_REJEITADO', true, false),
  ('SEI_INDISPONIVEL', 'SEI', 'SEI indisponível (infraestrutura).', 'SEI_REJEITADO', false, false),
  ('SEI_TIMEOUT_APOS_ENVIO', 'SEI', 'Tempo esgotado depois do envio (operação incerta).', 'SEI_INCERTO', false, false)
on conflict (codigo) do update set sistema = excluded.sistema, descricao = excluded.descricao, pendencia_tipo = excluded.pendencia_tipo,
  definitivo = excluded.definitivo, prefixo = excluded.prefixo;

-- código → linha do catálogo (exato; senão por prefixo: GERAARRECAD_9 → GERAARRECAD)
create or replace function app.integracao_codigo(p_codigo text) returns public.dfp_integracao_codigos
language sql stable security definer set search_path = ''
as $$ select k from public.dfp_integracao_codigos k
       where k.codigo = upper(btrim(coalesce(p_codigo, '')))
          or (k.prefixo and upper(btrim(coalesce(p_codigo, ''))) like k.codigo || '\_%')
       order by (k.codigo = upper(btrim(coalesce(p_codigo, '')))) desc limit 1 $$;

-- ---------------------------------------------------------------------------------------------- 4. conectores v2
alter table public.dfp_conectores
  add column if not exists sistema text not null default 'GENERICO',
  add column if not exists modo text not null default 'PUSH',
  add column if not exists config jsonb not null default '{}'::jsonb,
  add column if not exists versao_contrato smallint not null default 1,
  add column if not exists ultimo_contato_em timestamptz,
  add column if not exists pausado_motivo text,
  add column if not exists pausado_em timestamptz,
  add column if not exists desvio_relogio_s integer,
  add column if not exists desvio_medido_em timestamptz;
alter table public.dfp_conectores alter column endpoint_url drop not null;
alter table public.dfp_conectores drop constraint if exists dfp_conectores_endpoint_url_check;   -- era endpoint_url ~ '^https://' (B15)

-- normaliza antes de gravar: maiúsculas, versão 2 obrigatória fora do PUSH legado, endpoint vazio = nulo
create or replace function app.conectores_normalizar() returns trigger
language plpgsql security definer set search_path = ''
as $$ begin
  new.sistema := upper(btrim(coalesce(new.sistema, 'GENERICO')));
  new.modo := upper(btrim(coalesce(new.modo, 'PUSH')));
  new.config := coalesce(new.config, '{}'::jsonb);
  if new.sistema = 'ECIDADE' or new.modo <> 'PUSH' then new.versao_contrato := 2; end if;
  if btrim(coalesce(new.endpoint_url, '')) = '' then new.endpoint_url := null; end if;
  if new.pausado_motivo is null then new.pausado_em := null; end if;
  return new;
end $$;
drop trigger if exists dfp_conectores_normalizar on public.dfp_conectores;
create trigger dfp_conectores_normalizar before insert or update on public.dfp_conectores
  for each row execute function app.conectores_normalizar();

-- B1: o conector SEI criado pela tela da 2.13 (tipo PROCESSO_SEI) ou à mão (tipo SEI) passa a ser do sistema SEI. Um ativo por
-- sistema e município: fica ativo o mais recente (ou o SEI v2 que já existir); os demais são desativados e auditados.
do $$
declare r record;
begin
  for r in select c.id, c.tenant_id, c.ativo from public.dfp_conectores c
            where upper(btrim(c.tipo)) in ('SEI', 'PROCESSO_SEI') and c.sistema = 'GENERICO' order by c.updated_at desc, c.id loop
    if r.ativo and exists (select 1 from public.dfp_conectores k where k.tenant_id = r.tenant_id and k.sistema = 'SEI' and k.ativo and k.id <> r.id) then
      update public.dfp_conectores set sistema = 'SEI', ativo = false where id = r.id;
      perform app.auditar('CONECTOR_DESATIVADO_DUPLICADO', 'conector', r.id,
        jsonb_build_object('sistema', 'SEI', 'motivo', 'só um conector ativo por sistema (2.14): o mais recente continua ativo'), r.tenant_id);
      raise notice 'DFP 2.14: conector SEI % (%) desativado: já havia outro conector SEI ativo no município', r.id, r.tenant_id;
    else
      update public.dfp_conectores set sistema = 'SEI' where id = r.id;
    end if;
  end loop;
end $$;
update public.dfp_conectores set versao_contrato = 2 where (sistema = 'ECIDADE' or modo <> 'PUSH') and versao_contrato <> 2;

alter table public.dfp_conectores drop constraint if exists dfp_conectores_sistema_ck;
alter table public.dfp_conectores add constraint dfp_conectores_sistema_ck check (sistema in ('GENERICO', 'ECIDADE', 'SEI'));
alter table public.dfp_conectores drop constraint if exists dfp_conectores_modo_ck;
alter table public.dfp_conectores add constraint dfp_conectores_modo_ck check (
  (sistema = 'GENERICO' and modo = 'PUSH') or (sistema = 'ECIDADE' and modo in ('PULL', 'PUSH', 'MANUAL'))
  or (sistema = 'SEI' and modo in ('PULL', 'PUSH', 'DIRETO', 'MANUAL')));
alter table public.dfp_conectores drop constraint if exists dfp_conectores_endpoint_ck;
alter table public.dfp_conectores add constraint dfp_conectores_endpoint_ck check (
  (modo <> 'PUSH' or endpoint_url is not null) and (endpoint_url is null or endpoint_url ~ '^https://[^[:space:]]+$'));
alter table public.dfp_conectores drop constraint if exists dfp_conectores_config_ck;
alter table public.dfp_conectores add constraint dfp_conectores_config_ck check (jsonb_typeof(config) = 'object' and octet_length(config::text) <= 65536);
alter table public.dfp_conectores drop constraint if exists dfp_conectores_versao_ck;
alter table public.dfp_conectores add constraint dfp_conectores_versao_ck check (
  versao_contrato in (1, 2) and (sistema = 'GENERICO' or modo = 'PUSH' or versao_contrato = 2) and (sistema <> 'ECIDADE' or versao_contrato = 2));
alter table public.dfp_conectores drop constraint if exists dfp_conectores_pausa_ck;
alter table public.dfp_conectores add constraint dfp_conectores_pausa_ck check (pausado_motivo is null or length(pausado_motivo) between 1 and 500);

-- um conector ATIVO por sistema e município (o genérico pode ter vários). Duplicados antigos: fica o mais recente.
do $$
declare r record;
begin
  for r in select x.id, x.tenant_id, x.sistema from (
             select c.id, c.tenant_id, c.sistema, row_number() over (partition by c.tenant_id, c.sistema order by c.updated_at desc, c.id) as n
               from public.dfp_conectores c where c.ativo and c.sistema <> 'GENERICO') x
            where x.n > 1 loop
    update public.dfp_conectores set ativo = false, updated_at = now() where id = r.id;
    perform app.auditar('CONECTOR_DESATIVADO_DUPLICADO', 'conector', r.id,
      jsonb_build_object('sistema', r.sistema, 'motivo', 'só um conector ativo por sistema (2.14): o mais recente continua ativo'), r.tenant_id);
    raise notice 'DFP 2.14: conector % (%/%) desativado: já havia outro conector ativo do mesmo sistema', r.id, r.tenant_id, r.sistema;
  end loop;
end $$;
create unique index if not exists dfp_conectores_sistema_ativo_uq on public.dfp_conectores (tenant_id, sistema)
  where ativo and sistema <> 'GENERICO';

-- ---------------------------------------------------------------------------------------------- 5. segredos
alter table public.dfp_conectores_segredos
  add column if not exists hmac_secret_anterior text,
  add column if not exists anterior_expira_em timestamptz,
  add column if not exists sei_chave_acesso text,           -- só sem Vault (servidor próprio); nunca lida pelo app
  add column if not exists sei_chave_vault_id uuid,         -- E18: com Vault, só a referência fica aqui
  add column if not exists rotacionado_em timestamptz;
alter table public.dfp_conectores_segredos alter column hmac_secret drop not null;   -- SEI DIRETO/MANUAL não usa HMAC

-- Vault do Supabase (supabase_vault) presente?
create or replace function app.vault_disponivel() returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                      where n.nspname = 'vault' and p.proname = 'create_secret')
          and to_regclass('vault.decrypted_secrets') is not null $$;

-- chave de acesso do SEI (IdentificacaoServico) do conector — só para o serviço (sei-direto); nunca para o app
create or replace function app.sei_chave(p_conector text) returns text
language plpgsql stable security definer set search_path = ''
as $$
declare s public.dfp_conectores_segredos; v text;
begin
  select * into s from public.dfp_conectores_segredos k where k.conector_id = p_conector;
  if s.conector_id is null then return null; end if;
  if s.sei_chave_vault_id is not null and app.vault_disponivel() then
    execute 'select decrypted_secret from vault.decrypted_secrets where id = $1' into v using s.sei_chave_vault_id;
    return v;
  end if;
  return s.sei_chave_acesso;
end $$;

-- ---------------------------------------------------------------------------------------------- 6. fila de saída v2
alter table public.dfp_eventos_saida
  add column if not exists evento_uuid uuid not null default gen_random_uuid(),
  add column if not exists chave_idempotencia text,
  add column if not exists versao smallint not null default 1,
  add column if not exists sequencia_entidade integer,
  add column if not exists entregas integer not null default 0,
  add column if not exists entregue_em timestamptz,
  add column if not exists concluido_em timestamptz,
  add column if not exists resposta jsonb,
  add column if not exists payload_sha256 text,
  add column if not exists expurgado_em timestamptz,
  add column if not exists regerado_em timestamptz,
  add column if not exists adiamentos integer not null default 0,
  -- número da ENTREGA atual (DEFEITO-J-3): +1 a cada reserva do pull; nunca diminui (o ADIAR devolve a entrega sem gastá-la em
  -- "entregas", e o Reenviar zera "entregas", mas a entrega seguinte é sempre outra). Vai no envelope como `tentativa` e volta no ack:
  -- é o que amarra o ack à entrega a que ele se refere.
  add column if not exists entrega_seq integer not null default 0;
update public.dfp_eventos_saida set entrega_seq = entregas where entrega_seq < entregas;
update public.dfp_eventos_saida set payload_sha256 = encode(sha256(convert_to(payload::text, 'UTF8')), 'hex') where payload_sha256 is null;
create unique index if not exists dfp_eventos_saida_uuid_uq on public.dfp_eventos_saida (evento_uuid);
create unique index if not exists dfp_eventos_saida_chave_uq on public.dfp_eventos_saida (conector_id, chave_idempotencia)
  where chave_idempotencia is not null;
create index if not exists dfp_eventos_saida_pull_idx on public.dfp_eventos_saida (conector_id, status, proxima_tentativa_em);
create index if not exists dfp_eventos_saida_ent_idx on public.dfp_eventos_saida (conector_id, entidade_id, sequencia_entidade, id);
create index if not exists dfp_eventos_saida_expurgo_idx on public.dfp_eventos_saida (atualizado_em) where expurgado_em is null;
alter table public.dfp_eventos_saida drop constraint if exists dfp_eventos_saida_status_check;
alter table public.dfp_eventos_saida drop constraint if exists dfp_eventos_saida_status_ck;
alter table public.dfp_eventos_saida add constraint dfp_eventos_saida_status_ck check (status in
  ('PENDENTE', 'ENVIANDO', 'RESERVADO', 'SUCESSO', 'ENTREGUE', 'CONCLUIDO', 'REJEITADO', 'INCERTO', 'DEAD_LETTER', 'DESCARTADO'));
alter table public.dfp_eventos_saida drop constraint if exists dfp_eventos_saida_v2_ck;
alter table public.dfp_eventos_saida add constraint dfp_eventos_saida_v2_ck check (
  versao in (1, 2) and entregas >= 0 and adiamentos >= 0 and entrega_seq >= 0 and (sequencia_entidade is null or sequencia_entidade > 0)
  and (chave_idempotencia is null or length(chave_idempotencia) between 3 and 300)
  and (resposta is null or octet_length(resposta::text) <= 16384)
  and (payload_sha256 is null or payload_sha256 ~ '^[0-9a-f]{64}$'));
alter table public.dfp_eventos_saida drop constraint if exists dfp_eventos_saida_tamanho_ck;
alter table public.dfp_eventos_saida add constraint dfp_eventos_saida_tamanho_ck check (octet_length(payload::text) <= 65536) not valid;

-- SHA-256 do payload sempre calculado pelo banco; no expurgo (LGPD L-02) o hash do que foi enviado fica.
-- Isolamento: o evento é do município do conector; evento v2 de documento só de documento desse município.
create or replace function app.eventos_saida_v2() returns trigger
language plpgsql security definer set search_path = ''
as $$ begin
  if tg_op = 'INSERT' then
    if not exists (select 1 from public.dfp_conectores c where c.id = new.conector_id and c.tenant_id = new.tenant_id) then
      raise exception 'DFP: evento de saída com conector de outro município (isolamento da integração)' using errcode = '42501';
    end if;
    if new.versao = 2 and new.entidade_id is not null
       and not exists (select 1 from public.dfp_documentos d where d.id = new.entidade_id and d.tenant_id = new.tenant_id) then
      raise exception 'DFP: evento de saída com documento de outro município (isolamento da integração)' using errcode = '42501';
    end if;
  end if;
  if tg_op = 'UPDATE' and new.expurgado_em is not null and old.expurgado_em is null then
    new.payload_sha256 := old.payload_sha256;
  else
    new.payload_sha256 := encode(sha256(convert_to(new.payload::text, 'UTF8')), 'hex');
  end if;
  return new;
end $$;
drop trigger if exists dfp_eventos_saida_v2 on public.dfp_eventos_saida;
create trigger dfp_eventos_saida_v2 before insert or update of payload, payload_sha256, expurgado_em on public.dfp_eventos_saida
  for each row execute function app.eventos_saida_v2();

-- ---------------------------------------------------------------------------------------------- 7. caixa de entrada
create table if not exists public.dfp_eventos_entrada (
  id bigint generated always as identity primary key,
  tenant_id text not null references public.dfp_tenants(id),
  conector_id text not null references public.dfp_conectores(id),
  evento_uuid uuid not null,
  em_resposta_a uuid,
  evento_tipo text not null check (length(evento_tipo) between 3 and 80),
  entidade_id text,
  versao_externa bigint check (versao_externa is null or versao_externa >= 0),
  payload jsonb not null,
  payload_sha256 text not null check (payload_sha256 ~ '^[0-9a-f]{64}$'),
  recebido_em timestamptz not null default now(),
  processado_em timestamptz,
  resultado text check (resultado in ('APLICADO', 'IGNORADO_DUPLICADO', 'IGNORADO_ANTIGO', 'REJEITADO', 'PENDENCIA')),
  erro text check (erro is null or length(erro) <= 2000),
  expurgado_em timestamptz,
  reaplicacoes integer not null default 0,
  unique (conector_id, evento_uuid)
);
create index if not exists dfp_eventos_entrada_ent_idx on public.dfp_eventos_entrada (tenant_id, entidade_id, id);
create index if not exists dfp_eventos_entrada_resp_idx on public.dfp_eventos_entrada (conector_id, em_resposta_a) where em_resposta_a is not null;
create index if not exists dfp_eventos_entrada_expurgo_idx on public.dfp_eventos_entrada (processado_em) where expurgado_em is null;

-- somente acréscimo: identidade e conteúdo imutáveis; o resultado é gravado uma vez (reaplicação só de REJEITADO/PENDENCIA,
-- pela função própria); o payload só sai no expurgo (hash mantido); exclusão só no expurgo
create or replace function app.eventos_entrada_imutavel() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_exp boolean := coalesce(current_setting('dfp.integracao_expurgo', true), '') = '1';
        v_rea boolean := coalesce(current_setting('dfp.integracao_reaplicar', true), '') = '1';
begin
  if tg_op = 'DELETE' then
    if not v_exp then
      raise exception 'DFP: a caixa de entrada da integração é somente acréscimo (trilha dos retornos)' using errcode = '42501';
    end if;
    return old;
  end if;
  if (new.id, new.tenant_id, new.conector_id, new.evento_uuid, new.em_resposta_a, new.evento_tipo, new.entidade_id,
      new.versao_externa, new.recebido_em, new.payload_sha256)
     is distinct from (old.id, old.tenant_id, old.conector_id, old.evento_uuid, old.em_resposta_a, old.evento_tipo, old.entidade_id,
      old.versao_externa, old.recebido_em, old.payload_sha256) then
    raise exception 'DFP: retorno recebido é imutável' using errcode = '42501';
  end if;
  if new.payload is distinct from old.payload or new.expurgado_em is distinct from old.expurgado_em then
    if not (v_exp and old.expurgado_em is null and new.expurgado_em is not null and new.payload = '{"expurgado": true}'::jsonb) then
      raise exception 'DFP: o conteúdo do retorno só é apagado pelo expurgo (LGPD), com o hash preservado' using errcode = '42501';
    end if;
  end if;
  if (new.processado_em, new.resultado, new.erro, new.reaplicacoes) is distinct from (old.processado_em, old.resultado, old.erro, old.reaplicacoes)
     and old.processado_em is not null and not (v_rea and old.resultado in ('REJEITADO', 'PENDENCIA')) then
    raise exception 'DFP: o resultado do retorno já foi registrado' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists dfp_eventos_entrada_imutavel on public.dfp_eventos_entrada;
create trigger dfp_eventos_entrada_imutavel before update or delete on public.dfp_eventos_entrada
  for each row execute function app.eventos_entrada_imutavel();

-- ---------------------------------------------------------------------------------------------- 8. vínculos, pendências e apoio
create table if not exists public.dfp_integracao_vinculos (
  id bigint generated always as identity primary key,
  tenant_id text not null references public.dfp_tenants(id),
  conector_id text not null references public.dfp_conectores(id),
  documento_id text not null references public.dfp_documentos(id),
  sistema text not null check (sistema in ('ECIDADE', 'SEI')),
  versao smallint not null default 1 check (versao between 1 and 999),   -- e-Cidade: versao_constituicao; SEI: 1
  chave_externa text check (chave_externa is null or length(chave_externa) between 1 and 80),   -- numpre | protocolo
  dados jsonb not null default '{}'::jsonb check (jsonb_typeof(dados) = 'object'),
  situacao_externa text check (situacao_externa is null or length(situacao_externa) <= 40),
  versao_externa bigint not null default 0 check (versao_externa >= 0),    -- descarta retorno fora de ordem
  ativo boolean not null default true,                                       -- false quando cancelado/substituído
  sincronizado_em timestamptz,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  unique (sistema, documento_id, versao)
);
create unique index if not exists dfp_integracao_vinculos_chave_uq
  on public.dfp_integracao_vinculos (tenant_id, sistema, chave_externa) where ativo and chave_externa is not null;
create index if not exists dfp_integracao_vinculos_doc_idx on public.dfp_integracao_vinculos (tenant_id, documento_id);

create table if not exists public.dfp_integracao_pendencias (
  id bigint generated always as identity primary key,
  tenant_id text not null references public.dfp_tenants(id),
  conector_id text references public.dfp_conectores(id) on delete cascade,
  sistema text check (sistema is null or sistema in ('GENERICO', 'ECIDADE', 'SEI')),
  documento_id text references public.dfp_documentos(id),
  evento_saida_id bigint references public.dfp_eventos_saida(id) on delete set null,
  tipo text not null references public.dfp_integracao_pendencia_tipos(tipo),
  codigo text check (codigo is null or length(codigo) <= 80),
  mensagem text not null check (length(mensagem) between 1 and 2000),
  detalhe jsonb not null default '{}'::jsonb check (jsonb_typeof(detalhe) = 'object'),
  status text not null default 'ABERTA' check (status in ('ABERTA', 'RESOLVIDA', 'DESCARTADA')),
  ocorrencias integer not null default 1 check (ocorrencias >= 1),
  criada_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  resolvida_em timestamptz,
  resolvida_por text,
  resolucao jsonb
);
create unique index if not exists dfp_integracao_pendencias_aberta_uq
  on public.dfp_integracao_pendencias (tenant_id, coalesce(documento_id, ''), tipo, coalesce(conector_id, '')) where status = 'ABERTA';
create index if not exists dfp_integracao_pendencias_painel_idx on public.dfp_integracao_pendencias (tenant_id, status, criada_em desc);
create index if not exists dfp_integracao_pendencias_evento_idx on public.dfp_integracao_pendencias (evento_saida_id) where evento_saida_id is not null;

create table if not exists public.dfp_integracao_nonces (
  conector_id text not null references public.dfp_conectores(id) on delete cascade,
  nonce text not null check (length(nonce) between 16 and 64),
  visto_em timestamptz not null default now(),
  primary key (conector_id, nonce)
);
create index if not exists dfp_integracao_nonces_visto_idx on public.dfp_integracao_nonces (visto_em);

create table if not exists public.dfp_integracao_reconciliacoes (
  id bigint generated always as identity primary key,
  tenant_id text not null references public.dfp_tenants(id),
  conector_id text not null references public.dfp_conectores(id) on delete cascade,
  data_referencia date,
  iniciado_em timestamptz not null default now(),
  concluido_em timestamptz,
  total integer check (total is null or total >= 0),
  divergentes integer check (divergentes is null or divergentes >= 0),
  detalhes jsonb not null default '[]'::jsonb check (jsonb_typeof(detalhes) = 'array'),
  entrada_id bigint
);
create index if not exists dfp_integracao_reconciliacoes_idx on public.dfp_integracao_reconciliacoes (conector_id, id desc);

create table if not exists public.dfp_integracao_diagnosticos (
  id bigint generated always as identity primary key,
  tenant_id text not null references public.dfp_tenants(id),
  conector_id text not null references public.dfp_conectores(id) on delete cascade,
  recebido_em timestamptz not null default now(),
  ok boolean not null,
  resultado jsonb not null check (jsonb_typeof(resultado) = 'object'),
  versao_pacote text check (versao_pacote is null or length(versao_pacote) <= 40),
  desvio_relogio_s integer,
  falhas text[] not null default '{}',
  entrada_id bigint
);
create index if not exists dfp_integracao_diagnosticos_idx on public.dfp_integracao_diagnosticos (conector_id, id desc);

-- coerência entre município, conector e documento (nenhum caminho — nem das migrações B/C — mistura municípios)
create or replace function app.integracao_coerencia() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare c public.dfp_conectores; v_doc text;
begin
  if tg_table_name = 'dfp_integracao_pendencias' and new.conector_id is null then
    null;
  else
    select * into c from public.dfp_conectores k where k.id = new.conector_id;
    if c.id is null or c.tenant_id <> new.tenant_id then
      raise exception 'DFP: conector de outro município (isolamento da integração)' using errcode = '42501';
    end if;
  end if;
  if tg_table_name = 'dfp_integracao_vinculos' then
    if c.sistema <> new.sistema then raise exception 'DFP: vínculo % com conector do sistema %', new.sistema, c.sistema using errcode = '22023'; end if;
    v_doc := new.documento_id;
    new.atualizado_em := now();
  elsif tg_table_name = 'dfp_integracao_pendencias' then
    if c.id is not null then new.sistema := c.sistema; end if;
    v_doc := new.documento_id;
  elsif tg_table_name = 'dfp_eventos_entrada' then
    v_doc := new.entidade_id;
  end if;
  if v_doc is not null and not exists (select 1 from public.dfp_documentos d where d.id = v_doc and d.tenant_id = new.tenant_id) then
    raise exception 'DFP: documento de outro município (isolamento da integração)' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists dfp_integracao_vinculos_coerencia on public.dfp_integracao_vinculos;
create trigger dfp_integracao_vinculos_coerencia before insert or update on public.dfp_integracao_vinculos
  for each row execute function app.integracao_coerencia();
drop trigger if exists dfp_integracao_pendencias_coerencia on public.dfp_integracao_pendencias;
create trigger dfp_integracao_pendencias_coerencia before insert or update of tenant_id, conector_id, documento_id, sistema on public.dfp_integracao_pendencias
  for each row execute function app.integracao_coerencia();
drop trigger if exists dfp_eventos_entrada_coerencia on public.dfp_eventos_entrada;
create trigger dfp_eventos_entrada_coerencia before insert on public.dfp_eventos_entrada
  for each row execute function app.integracao_coerencia();
drop trigger if exists dfp_integracao_diagnosticos_coerencia on public.dfp_integracao_diagnosticos;
create trigger dfp_integracao_diagnosticos_coerencia before insert on public.dfp_integracao_diagnosticos
  for each row execute function app.integracao_coerencia();
drop trigger if exists dfp_integracao_reconciliacoes_coerencia on public.dfp_integracao_reconciliacoes;
create trigger dfp_integracao_reconciliacoes_coerencia before insert on public.dfp_integracao_reconciliacoes
  for each row execute function app.integracao_coerencia();

-- ---------------------------------------------------------------------------------------------- 9. núcleo interno
-- pendência humana: abre (ou atualiza a aberta do mesmo documento × tipo × conector, acumulando os eventos)
create or replace function app.integracao_pendencia_abrir(p_tenant text, p_tipo text, p_mensagem text, p_conector text default null,
  p_documento text default null, p_evento_saida_id bigint default null, p_codigo text default null, p_detalhe jsonb default '{}'::jsonb)
returns bigint language plpgsql security definer set search_path = ''
as $$
declare v_p public.dfp_integracao_pendencias; v_id bigint; v_det jsonb; v_ev jsonb;
begin
  v_det := case when jsonb_typeof(p_detalhe) = 'object' then p_detalhe else '{}'::jsonb end;
  v_det := v_det || jsonb_build_object('eventos', case when p_evento_saida_id is null then '[]'::jsonb else jsonb_build_array(p_evento_saida_id) end);
  loop
    select * into v_p from public.dfp_integracao_pendencias p
     where p.tenant_id = p_tenant and coalesce(p.documento_id, '') = coalesce(p_documento, '') and p.tipo = p_tipo
       and coalesce(p.conector_id, '') = coalesce(p_conector, '') and p.status = 'ABERTA'
     for update;
    if v_p.id is not null then
      select coalesce(jsonb_agg(x.v order by x.v desc), '[]'::jsonb) into v_ev
        from (select distinct y.v from jsonb_array_elements(coalesce(v_p.detalhe->'eventos', '[]'::jsonb) || (v_det->'eventos')) y(v)
              order by y.v desc limit 50) x;
      update public.dfp_integracao_pendencias set mensagem = left(coalesce(nullif(btrim(p_mensagem), ''), mensagem), 2000),
             codigo = coalesce(left(p_codigo, 80), codigo), detalhe = (detalhe || v_det) || jsonb_build_object('eventos', v_ev),
             evento_saida_id = coalesce(p_evento_saida_id, evento_saida_id), ocorrencias = ocorrencias + 1, atualizado_em = now()
       where id = v_p.id;
      return v_p.id;
    end if;
    insert into public.dfp_integracao_pendencias (tenant_id, conector_id, documento_id, evento_saida_id, tipo, codigo, mensagem, detalhe)
    values (p_tenant, p_conector, p_documento, p_evento_saida_id, p_tipo, left(p_codigo, 80),
            left(coalesce(nullif(btrim(p_mensagem), ''), p_tipo), 2000), v_det)
    on conflict (tenant_id, (coalesce(documento_id, '')), tipo, (coalesce(conector_id, ''))) where status = 'ABERTA' do nothing
    returning id into v_id;
    if v_id is not null then return v_id; end if;
  end loop;
end $$;

-- fecha as pendências abertas que casam (resolução automática: contato retomado, diagnóstico ok, evento concluído)
create or replace function app.integracao_pendencia_resolver(p_tenant text, p_tipo text, p_conector text default null,
  p_documento text default null, p_por text default 'integracao', p_resolucao jsonb default '{}'::jsonb)
returns integer language plpgsql security definer set search_path = ''
as $$
declare n integer;
begin
  update public.dfp_integracao_pendencias p set status = 'RESOLVIDA', resolvida_em = now(), resolvida_por = left(coalesce(p_por, 'integracao'), 80),
         resolucao = coalesce(p_resolucao, '{}'::jsonb) || jsonb_build_object('automatica', true), atualizado_em = now()
   where p.tenant_id = p_tenant and p.tipo = p_tipo and p.status = 'ABERTA'
     and (p_conector is null or p.conector_id = p_conector) and (p_documento is null or p.documento_id = p_documento);
  get diagnostics n = row_count;
  return n;
end $$;

-- pendências ligadas a um evento de saída (evento concluído, descartado ou reenviado)
create or replace function app.integracao_pendencias_evento_fechar(p_evento_id bigint, p_status text, p_por text, p_resolucao jsonb default '{}'::jsonb)
returns integer language plpgsql security definer set search_path = ''
as $$
declare n integer;
begin
  update public.dfp_integracao_pendencias p set status = p_status, resolvida_em = now(), resolvida_por = left(coalesce(p_por, 'integracao'), 80),
         resolucao = coalesce(p_resolucao, '{}'::jsonb), atualizado_em = now()
   where p.status = 'ABERTA' and p.tipo in ('DEAD_LETTER', 'LANCAMENTO_REJEITADO', 'SEI_REJEITADO', 'SEI_INCERTO')
     and (p.evento_saida_id = p_evento_id or p.detalhe->'eventos' @> to_jsonb(p_evento_id));
  get diagnostics n = row_count;
  return n;
end $$;

-- código de erro → tipo de pendência (catálogo; senão a genérica do sistema)
create or replace function app.integracao_pendencia_do_codigo(p_codigo text, p_sistema text) returns text
language sql stable security definer set search_path = ''
as $$ select coalesce((app.integracao_codigo(p_codigo)).pendencia_tipo,
                      case upper(coalesce(p_sistema, '')) when 'SEI' then 'SEI_REJEITADO' else 'LANCAMENTO_REJEITADO' end) $$;

-- Textos para pessoas (pedido do app na 2.14): a mensagem de pendência e de problema montada pelo servidor sai em linguagem do
-- usuário. O técnico fica em campo separado, para o suporte: na pendência, `codigo` + detalhe.evento / detalhe.operacao /
-- detalhe.tecnico (erro cru, SQLSTATE); no problema do painel, `evento`, `codigo` e `ultimo_erro` (a `mensagem` é a do usuário).
create or replace function app.integracao_evento_rotulo(p_evento text) returns text
language sql immutable set search_path = ''
as $$ select case p_evento
    when 'auto.definitivo' then 'lançamento da multa no e-Cidade'
    when 'auto.simular' then 'simulação do lançamento no e-Cidade'
    when 'auto.cancelamento_solicitado' then 'cancelamento do débito no e-Cidade'
    when 'contribuinte.verificar' then 'consulta do contribuinte (CGM) no e-Cidade'
    when 'ecidade.situacao_solicitada' then 'consulta da situação do débito no e-Cidade'
    when 'ecidade.reconciliacao_solicitada' then 'conferência diária com o e-Cidade'
    when 'ecidade.vinculo_manual_solicitado' then 'vínculo do débito lançado à mão no e-Cidade'
    when 'ecidade.diagnostico_solicitado' then 'teste do conector do e-Cidade'
    when 'sei.documento_registrar' then 'inclusão do documento no SEI'
    when 'sei.andamento_lancar' then 'registro de andamento no SEI'
    when 'sei.processo_enviar' then 'envio do processo a outra unidade no SEI'
    when 'sei.processo_concluir' then 'conclusão do processo no SEI'
    when 'sei.processo_verificar' then 'conferência do processo no SEI'
    when 'sei.processo_consultar' then 'consulta de processo no SEI'
    when 'sei.descoberta_solicitada' then 'teste e descoberta do SEI'
    when 'multa.definitiva' then 'envio da multa definitiva ao sistema tributário'
    when 'documento.assinatura_sei_solicitada' then 'pedido de assinatura ao SEI do município'
    when 'ecidade.contribuinte_verificado' then 'resultado da consulta do contribuinte'
    when 'ecidade.debito_lancado' then 'confirmação do lançamento'
    when 'ecidade.lancamento_simulado' then 'resultado da simulação do lançamento'
    when 'ecidade.lancamento_rejeitado' then 'recusa do lançamento'
    when 'ecidade.situacao_atualizada' then 'situação do débito'
    when 'ecidade.debito_cancelado' then 'confirmação do cancelamento'
    when 'ecidade.cancelamento_rejeitado' then 'recusa do cancelamento'
    when 'ecidade.reconciliacao_resultado' then 'resultado da conferência diária'
    when 'ecidade.diagnostico' then 'resultado do teste do conector'
    when 'sei.processo_registrado' then 'confirmação da abertura do processo'
    when 'sei.documento_registrado' then 'confirmação da inclusão do documento'
    when 'sei.documento_assinado' then 'assinatura do documento no SEI'
    when 'sei.andamento_lancado' then 'confirmação do andamento'
    when 'sei.processo_enviado' then 'confirmação do envio do processo'
    when 'sei.processo_concluido' then 'confirmação da conclusão do processo'
    when 'sei.processo_verificado' then 'resultado da conferência do processo'
    when 'sei.processo_consultado' then 'resultado da consulta do processo'
    when 'sei.operacao_rejeitada' then 'recusa do SEI'
    when 'sei.operacao_incerta' then 'operação do SEI sem confirmação'
    when 'sei.descoberta' then 'resultado do teste e descoberta do SEI'
    else case when p_evento like 'documento.%' then 'aviso de documento ao sistema do município'
              when p_evento like 'ecidade.%' then 'mensagem do e-Cidade'
              when p_evento like 'sei.%' then 'mensagem do SEI'
              else 'envio ao sistema do município' end
  end $$;

-- erro em linguagem do usuário: sem o prefixo "DFP: " nem o código ("CODIGO: "); erro interno do banco ou do runtime (inglês,
-- SQLSTATE, nome de coluna, função ou restrição) vira null — quem chama usa o próprio texto e guarda o cru em detalhe.tecnico
create or replace function app.integracao_texto_usuario(p_erro text) returns text
language sql immutable set search_path = ''
as $$ select case when x = '' then null
    when x ~* '(violat|constraint|column|relation|function|syntax|null value|operator|does not exist|permission denied|duplicate key|invalid input|sqlstate|out of range|division by zero|deadlock|could not|canceling statement|query returned|unexpected|undefined|exception|stack|[a-z0-9_]+[.][a-z0-9_]+[(])'
      then null
    else left(x, 300) end
  from (select btrim(regexp_replace(regexp_replace(coalesce(p_erro, ''), '^DFP: ', ''), '^[A-Z][A-Z0-9_]{2,60}: ', '')) as x) s $$;

-- pendência SEI_INCERTO (escrita no SEI sem confirmação): o MESMO texto e detalhe nos dois caminhos — o retorno sei.operacao_incerta
-- do executor (app.integracao_processar_entrada e app.integracao_aplicar_sei) e a rotina (E11: agente sem retorno no prazo do
-- ENTREGUE; DEFEITO-J-1). A mensagem diz o que ficou sem confirmação e traz o marcador [DFP tenant=… doc=…] (gravado na Observação do
-- processo) para a chefia procurar no SEI; o técnico (evento, operação do WSDL, origem) fica no detalhe.
create or replace function app.integracao_pendencia_sei_incerta(p_e public.dfp_eventos_saida, p_origem text, p_extra jsonb default '{}'::jsonb)
returns bigint language plpgsql security definer set search_path = ''
as $$
declare x jsonb; v_marc text; v_num text; v_prot text; v_abrir boolean; v_oq text; v_acao text; v_op text; v_causa text;
begin
  x := case when jsonb_typeof(p_extra) = 'object' then p_extra else '{}'::jsonb end;
  v_marc := nullif(left(btrim(coalesce(nullif(x->>'marcador', ''), p_e.payload->>'marcador', '')), 200), '');
  select d.numero_doc into v_num from public.dfp_documentos d where d.id = p_e.entidade_id and d.tenant_id = p_e.tenant_id;
  v_prot := nullif(left(btrim(coalesce(p_e.payload->'processo'->>'protocolo', p_e.payload->>'protocolo', '')), 60), '');
  v_abrir := p_e.evento_tipo = 'sei.documento_registrar' and jsonb_typeof(p_e.payload->'processo'->'abrir') = 'object';
  v_op := coalesce(nullif(left(x->>'operacao', 60), ''), case
            when v_abrir then 'gerarProcedimento' when p_e.evento_tipo = 'sei.documento_registrar' then 'incluirDocumento'
            when p_e.evento_tipo = 'sei.andamento_lancar' then 'lancarAndamento' when p_e.evento_tipo = 'sei.processo_enviar' then 'enviarProcesso'
            when p_e.evento_tipo = 'sei.processo_concluir' then 'concluirProcesso' end);
  v_oq := case
    when v_abrir then 'Abertura de processo no SEI' || coalesce(' para o ' || v_num, '')
    when p_e.evento_tipo = 'sei.documento_registrar' then 'Inclusão ' || coalesce('do ' || v_num, 'do documento') || coalesce(' no processo ' || v_prot, ' no SEI')
    when p_e.evento_tipo = 'sei.andamento_lancar' then 'Registro de andamento' || coalesce(' no processo ' || v_prot, ' no SEI')
    when p_e.evento_tipo = 'sei.processo_enviar' then 'Envio do processo' || coalesce(' ' || v_prot, '') || ' a outra unidade do SEI'
    when p_e.evento_tipo = 'sei.processo_concluir' then 'Conclusão do processo' || coalesce(' ' || v_prot, '') || ' no SEI'
    else 'Consulta ao SEI' || coalesce(' sobre o processo ' || v_prot, '') end;
  v_acao := case
    when v_abrir then ' e informe o protocolo'
    when p_e.evento_tipo = 'sei.documento_registrar' then ' e informe o número do documento no SEI'
    when p_e.evento_tipo in ('sei.andamento_lancar', 'sei.processo_enviar', 'sei.processo_concluir') then ' e confira se a operação foi feita'
    else '' end;
  v_causa := case when p_origem = 'rotina' and x->>'sem_retorno_horas' is not null
                  then ' (o agente do município ficou ' || (x->>'sem_retorno_horas') || ' h sem responder)' else '' end;
  return app.integracao_pendencia_abrir(p_e.tenant_id, 'SEI_INCERTO',
    v_oq || ' sem confirmação do SEI' || v_causa
      || case when v_marc is not null then ': procure no SEI pelo marcador ' || v_marc || v_acao
              when v_prot is not null then ': confira no processo ' || v_prot || v_acao
              else ': confira no SEI' || v_acao end,
    p_e.conector_id, p_e.entidade_id, p_e.id, coalesce(nullif(left(x->>'codigo', 80), ''), 'SEI_TIMEOUT_APOS_ENVIO'),
    jsonb_strip_nulls(jsonb_build_object('marcador', v_marc, 'operacao', v_op, 'evento', p_e.evento_tipo, 'origem', p_origem,
      'protocolo', v_prot, 'enviado_em', x->>'enviado_em', 'entrada_id', x->'entrada_id', 'sem_retorno_horas', x->'sem_retorno_horas')));
end $$;

-- mensagem de um envio com problema (painel e detalhe do documento), em linguagem do usuário; o técnico continua em evento/codigo/ultimo_erro
create or replace function app.integracao_problema_mensagem(p_e public.dfp_eventos_saida, p_sistema text) returns text
language sql stable security definer set search_path = ''
as $$ select upper(left(r, 1)) || substr(r, 2) || case p_e.status
    when 'DEAD_LETTER' then ': o pedido não foi concluído depois de várias tentativas — confira o '
                            || case p_sistema when 'GENERICO' then 'sistema de destino' else 'agente do município' end || ' e use Reenviar'
    -- recusa no ack: foi o executor (agente/sei-direto) que não aceitou o pedido — a descrição do código vem primeiro;
    -- recusa no retorno: foi o sistema externo — a mensagem dele vem primeiro
    when 'REJEITADO' then case when p_e.resposta->>'origem' = 'ack'
                               then ': o ' || case p_sistema when 'SEI' then 'executor do SEI' else 'agente do município' end || ' recusou o pedido'
                                    || coalesce(' — ' || coalesce(rtrim((app.integracao_codigo(p_e.resposta->>'codigo')).descricao, '.'),
                                                                  app.integracao_texto_usuario(p_e.resposta->>'mensagem')), '')
                               else ': o ' || case p_sistema when 'SEI' then 'SEI' when 'ECIDADE' then 'e-Cidade' else 'sistema de destino' end || ' recusou o pedido'
                                    || coalesce(' — ' || coalesce(app.integracao_texto_usuario(p_e.resposta->>'mensagem'),
                                                                  rtrim((app.integracao_codigo(p_e.resposta->>'codigo')).descricao, '.')), '') end
    when 'INCERTO' then ': sem confirmação do SEI — confira no SEI antes de reenviar (a operação não é repetida sozinha)'
    else '' end
  from (select app.integracao_evento_rotulo(p_e.evento_tipo) as r) x $$;

-- e-Cidade em simulação? (dry_run ausente = simulação; sem homologação = simulação: B-00/E3)
create or replace function app.integracao_dry_run(p_c public.dfp_conectores) returns boolean
language sql stable set search_path = ''
as $$ select p_c.sistema = 'ECIDADE' and (
            case when jsonb_typeof(p_c.config->'dry_run') = 'boolean' then (p_c.config->>'dry_run')::boolean else true end
            or coalesce(btrim(p_c.config->>'homologado_em'), '') = '') $$;

-- impedimentos para ATIVAR o conector (pull/descoberta/simulação passam a funcionar)
create or replace function app.integracao_bloqueios_ativacao(p_c public.dfp_conectores) returns text[]
language plpgsql stable security definer set search_path = ''
as $$
declare b text[] := '{}'; s public.dfp_conectores_segredos;
begin
  select * into s from public.dfp_conectores_segredos k where k.conector_id = p_c.id;
  if p_c.sistema <> 'GENERICO' and not app.integracao_tem_modulo(p_c.tenant_id, p_c.sistema) then
    b := b || ('módulo "' || app.integracao_modulo_nome(p_c.sistema) || '" não incluído no plano do município');
  end if;
  if p_c.sistema <> 'GENERICO' and p_c.modo in ('PULL', 'PUSH') and coalesce(s.hmac_secret, '') = '' then
    b := b || 'gere o segredo do conector (Rotacionar segredo) antes de ativar'::text;
  end if;
  if p_c.sistema = 'SEI' and p_c.modo = 'DIRETO' then
    if s.sei_chave_vault_id is null and coalesce(s.sei_chave_acesso, '') = '' then
      b := b || 'grave a chave de acesso do serviço no SEI (modo direto)'::text;
    end if;
    if coalesce(p_c.config->>'url_ws', '') !~ '^https://' then b := b || 'informe a URL HTTPS do SeiWS.php da instância (modo direto)'::text; end if;
  end if;
  if p_c.sistema = 'SEI' and p_c.modo = 'MANUAL'
     and coalesce(p_c.config->'numeracao'->>'regex', p_c.config->'numeracao'->>'preset', p_c.config->>'preset', '') = '' then
    b := b || 'informe a numeração da instância (preset, ex.: SEI_LESTE, ou regex) para validar os números informados'::text;
  end if;
  return b;
end $$;

-- impedimentos para OPERAR de verdade (eventos de escrita): e-Cidade fora da simulação; SEI liberado para gravar
create or replace function app.integracao_bloqueios_operacao(p_conector text) returns text[]
language plpgsql stable security definer set search_path = ''
as $$
declare c public.dfp_conectores; b text[] := '{}'; v_set jsonb; d public.dfp_integracao_diagnosticos; v_dry boolean;
begin
  select * into c from public.dfp_conectores k where k.id = p_conector;
  if c.id is null then return array['conector inexistente']; end if;
  if not c.ativo then b := b || 'conector inativo'::text; end if;
  if c.sistema = 'GENERICO' or c.modo = 'MANUAL' then return b; end if;
  if c.pausado_motivo is not null then b := b || ('conector pausado: ' || c.pausado_motivo); end if;
  if c.sistema = 'ECIDADE' then
    v_dry := case when jsonb_typeof(c.config->'dry_run') = 'boolean' then (c.config->>'dry_run')::boolean else true end;
    if v_dry then b := b || 'em simulação (dry_run): nada é gravado no e-Cidade'::text; end if;
    if coalesce(btrim(c.config->>'homologado_em'), '') = '' then
      b := b || 'sem homologação registrada (ata Fazenda + Procuradoria + TI)'::text;
    end if;
    select t.settings->'cobranca' into v_set from public.tenants t where t.slug = c.tenant_id;
    if coalesce(btrim(v_set->'fundamento'->>'lei_encargos'), btrim(v_set->'fundamento'->>'lei_encargos_nao_tributarios'), '') = '' then
      b := b || 'informe a lei dos encargos do crédito não tributário (Parâmetros jurídicos › fundamento.lei_encargos)'::text;
    end if;
    if c.modo in ('PULL', 'PUSH') then
      select * into d from public.dfp_integracao_diagnosticos x where x.conector_id = c.id order by x.id desc limit 1;
      if d.id is null then b := b || 'sem diagnóstico do agente (use Testar)'::text;
      elsif not d.ok then b := b || 'último diagnóstico com falhas'::text; end if;
    end if;
    if exists (select 1 from public.dfp_integracao_pendencias p where p.conector_id = c.id and p.status = 'ABERTA' and p.tipo = 'FINGERPRINT_DIVERGENTE') then
      b := b || 'funções do e-Cidade mudaram: aprove as novas impressões digitais depois da bateria de homologação'::text;
    end if;
  elsif c.sistema = 'SEI' and c.modo in ('PULL', 'DIRETO') then
    if coalesce(c.config->>'contrato_wsdl_sha256', '') !~ '^[0-9a-f]{64}$' or coalesce(btrim(c.config->>'contrato_verificado_em'), '') = '' then
      b := b || 'WSDL da instância sem teste de contrato verificado (use Testar e descobrir)'::text;
    end if;
    if coalesce(btrim(c.config->'orgao'->>'sigla'), '') = '' then b := b || 'informe a sigla do órgão na instância (ex.: NIT)'::text; end if;
    if coalesce(btrim(c.config->>'id_hipotese_legal'), btrim(c.config->'hipoteses'->>'PF'), '') = '' then
      b := b || 'configure a hipótese legal "Informação Pessoal" (sem ela o conector não grava no SEI)'::text;
    end if;
    if coalesce(btrim(c.config->>'homologado_em'), '') = '' then b := b || 'sem homologação registrada'::text; end if;
  end if;
  return b;
end $$;

create or replace function app.integracao_liberado_escrita(p_conector text) returns boolean
language sql stable security definer set search_path = ''
as $$ select cardinality(app.integracao_bloqueios_operacao(p_conector)) = 0 $$;

-- validação da configuração por sistema (lista de erros; vazia = válida) + gancho da migração B/C
create or replace function app.validar_config_conector(p_sistema text, p_config jsonb, p_modo text default null) returns text[]
language plpgsql stable security definer set search_path = ''
as $$
declare e text[] := '{}'; k text[]; v jsonb; x jsonb; s text := upper(coalesce(p_sistema, '')); m text := upper(coalesce(p_modo, '')); v_extra text[];
        v_set text[] := array['processo_da_demanda_ou_novo', 'por_auto', 'somente_anexar', 'por_fiscalizacao'];
begin
  if p_config is null or jsonb_typeof(p_config) <> 'object' then return array['a configuração deve ser um objeto JSON']; end if;
  k := app.integracao_chaves_proibidas(p_config);
  if cardinality(k) > 0 then
    e := e || ('segredo não pode ficar na configuração (use Rotacionar segredo, a chave SEI ou o config.toml do agente): ' || array_to_string(k, ', '));
  end if;
  if s = 'ECIDADE' then
    if coalesce(p_config->>'modo_lancamento', 'DIVERSOS') not in ('DIVERSOS', 'AUTO_FISCAL_LEGADO') then
      e := e || 'modo_lancamento: DIVERSOS ou AUTO_FISCAL_LEGADO (o módulo Fiscalização novo fica para a fase 2)'::text;
    end if;
    if coalesce(p_config->>'modo_leitura', 'BANCO') not in ('BANCO', 'REST') then e := e || 'modo_leitura: BANCO ou REST'::text; end if;
    foreach v in array array[p_config->'instit', p_config->'coddepto', p_config->'procdiver_padrao', p_config->'usuario_integracao'->'id_usuario',
                             p_config->'esperado'->'receita', p_config->'esperado'->'tipo_debito', p_config->'esperado'->'historico',
                             p_config->'esperado'->'proced_divida', p_config->'fiscal'->'historico_arrehist', p_config->'fiscal'->'tipofiscaliza'] loop
      if not app.integracao_json_inteiro(v) then e := e || ('código do e-Cidade inválido (inteiro positivo esperado): ' || left(v::text, 40)); end if;
    end loop;
    if p_config ? 'usuario_integracao' and jsonb_typeof(p_config->'usuario_integracao') <> 'object' then e := e || 'usuario_integracao deve ser objeto'::text; end if;
    if length(coalesce(p_config->'usuario_integracao'->>'login', '')) > 20 then e := e || 'usuario_integracao.login: até 20 caracteres (db_usuarios.login)'::text; end if;
    if p_config ? 'procdiver_permitidas' and (jsonb_typeof(p_config->'procdiver_permitidas') <> 'array'
        or exists (select 1 from jsonb_array_elements(p_config->'procdiver_permitidas') a(y) where not app.integracao_json_inteiro(a.y))) then
      e := e || 'procdiver_permitidas: lista de códigos inteiros'::text;
    end if;
    if p_config ? 'valor_maximo' and (jsonb_typeof(p_config->'valor_maximo') <> 'number' or (p_config->>'valor_maximo')::numeric <= 0) then
      e := e || 'valor_maximo: número positivo'::text;
    end if;
    if coalesce(p_config->>'origem_preferida', 'CGM') not in ('CGM', 'INSCRICAO_SE_TITULAR', 'MATRICULA_SE_PROPRIETARIO') then
      e := e || 'origem_preferida: CGM, INSCRICAO_SE_TITULAR ou MATRICULA_SE_PROPRIETARIO'::text;
    elsif coalesce(p_config->>'origem_preferida', 'CGM') <> 'CGM' and coalesce(btrim(p_config->>'parecer_origem'), btrim(p_config->'parecer_origem'->>'numero'), '') = '' then
      -- CRITICA E4: ligar o débito à inscrição/matrícula faz a multa "migrar" de devedor na troca de titular
      e := e || 'origem_preferida diferente de CGM exige parecer da Procuradoria (parecer_origem): a multa é pessoal do autuado'::text;
    end if;
    if p_config ? 'cgm' then
      if jsonb_typeof(p_config->'cgm') <> 'object' then e := e || 'cgm deve ser objeto'::text;
      else
        if coalesce(p_config->'cgm'->>'desempate', 'MANUAL') not in ('MANUAL', 'AUTOMATICO') then e := e || 'cgm.desempate: MANUAL ou AUTOMATICO'::text; end if;
        if coalesce(app.integracao_bool(p_config->'cgm'->'enviar_contatos', 'cgm.enviar_contatos'), false) then
          e := e || 'cgm.enviar_contatos deve ser falso: telefone e e-mail não vão ao e-Cidade (LGPD; a CDA os imprime)'::text;
        end if;
        perform app.integracao_bool(p_config->'cgm'->'criar_se_ausente', 'cgm.criar_se_ausente');
        perform app.integracao_bool(p_config->'cgm'->'respeitar_obrigatorios', 'cgm.respeitar_obrigatorios');
        foreach v in array array[p_config->'cgm'->'tipo_empresa_pf', p_config->'cgm'->'tipo_empresa_pj', p_config->'cgm'->'tipo_empresa_ambulante'] loop
          if not app.integracao_json_inteiro(v) then e := e || 'cgm.tipo_empresa_*: inteiro positivo'::text; end if;
        end loop;
      end if;
    end if;
    perform app.integracao_bool(p_config->'dry_run', 'dry_run');
    perform app.integracao_bool(p_config->'lancamento_automatico', 'lancamento_automatico');
    perform app.integracao_bool(p_config->'verificar_contribuinte_na_emissao', 'verificar_contribuinte_na_emissao');
    perform app.integracao_bool(p_config->'aceita_cnpj_alfanumerico', 'aceita_cnpj_alfanumerico');
    if p_config ? 'janela_lancamento' then
      x := p_config->'janela_lancamento';
      if jsonb_typeof(x) <> 'object' or jsonb_typeof(x->'dias') <> 'array' or jsonb_array_length(x->'dias') = 0
         or exists (select 1 from jsonb_array_elements(x->'dias') a(y) where not app.integracao_json_inteiro(a.y, 1, 7))
         or coalesce(x->>'inicio', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' or coalesce(x->>'fim', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
         or (x->>'inicio') >= (x->>'fim') then
        e := e || 'janela_lancamento: {"dias": [1..7, 1 = segunda], "inicio": "HH:MM", "fim": "HH:MM"} com início antes do fim'::text;
      end if;
    end if;
    if coalesce(p_config->>'encoding', 'LATIN1') not in ('LATIN1', 'UTF8') then e := e || 'encoding: LATIN1 ou UTF8'::text; end if;
    if p_config ? 'reconciliacao_hora' and coalesce(p_config->>'reconciliacao_hora', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then
      e := e || 'reconciliacao_hora: HH:MM'::text;
    end if;
    if p_config ? 'fingerprints_aprovados' and (jsonb_typeof(p_config->'fingerprints_aprovados') <> 'object'
        or exists (select 1 from jsonb_each(p_config->'fingerprints_aprovados') a where coalesce(a.value #>> '{}', '') !~ '^[0-9a-f]{64}$')) then
      e := e || 'fingerprints_aprovados: objeto {função: sha256}'::text;
    end if;
  elsif s = 'SEI' then
    foreach v in array array[p_config->'url_ws', p_config->'url_wsdl'] loop
      if v is not null and jsonb_typeof(v) <> 'null' then
        if jsonb_typeof(v) <> 'string' or (v #>> '{}') !~ '^https?://[^[:space:]]+$' then e := e || 'URL do SEI inválida'::text;
        elsif m = 'DIRETO' and (v #>> '{}') !~ '^https://' then e := e || 'modo direto exige URL HTTPS do SEI (chamada pela Internet)'::text;
        elsif m = 'DIRETO' and (v #>> '{}') ~* '^https://([^/?#@]*@)?(localhost|[^/?#:]*\.localhost|127\.[0-9.]+|0\.0\.0\.0|169\.254\.[0-9.]+|\[::1?\]|\[fe[89ab][0-9a-f]:[^]]*\])(:[0-9]+)?([/?#]|$)' then
          -- SSRF: no modo direto quem chama é a função do DFP; a máquina local e o link-local (169.254.169.254 = metadados da nuvem)
          -- nunca são o SEI. Redes privadas (10.x, 192.168.x…) são conferidas pela função, que sabe se roda na rede da prefeitura.
          e := e || 'modo direto: a URL do SEI não pode apontar para a própria máquina nem para endereço link-local'::text;
        end if;
      end if;
    end loop;
    if coalesce(p_config->>'estrategia_assinatura', 'externo_assinado_dfp') not in ('externo_assinado_dfp', 'gerado_bloco_sei') then
      e := e || 'estrategia_assinatura: externo_assinado_dfp ou gerado_bloco_sei'::text;
    end if;
    x := p_config->'granularidade_processo';
    if x is not null and jsonb_typeof(x) <> 'null' then
      if jsonb_typeof(x) = 'string' then
        if not ((x #>> '{}') = any (v_set)) then e := e || ('granularidade_processo: ' || array_to_string(v_set, ', ')); end if;
      elsif jsonb_typeof(x) = 'object' then
        if exists (select 1 from jsonb_each(x) a where not (coalesce(a.value #>> '{}', '') = any (v_set))) then
          e := e || ('granularidade_processo por tipo: ' || array_to_string(v_set, ', '));
        end if;
      else e := e || 'granularidade_processo: texto ou objeto por tipo de documento'::text;
      end if;
    end if;
    if coalesce(p_config->>'nivel_acesso', '1') not in ('0', '1') then
      e := e || 'nivel_acesso: 0 (público) ou 1 (restrito); sigiloso nunca é o padrão'::text;
    end if;
    if coalesce(p_config->>'conteudo_charset', 'UTF-8') not in ('UTF-8', 'ISO-8859-1') then e := e || 'conteudo_charset: UTF-8 ou ISO-8859-1'::text; end if;
    if not app.integracao_json_inteiro(p_config->'limite_inline_bytes', 1024, 52428800) then e := e || 'limite_inline_bytes: 1 KB a 50 MB'::text; end if;
    if not app.integracao_json_inteiro(p_config->'polling_min', 5, 1440) then e := e || 'polling_min: 5 a 1440 minutos'::text; end if;
    if p_config ? 'orgao' and (jsonb_typeof(p_config->'orgao') <> 'object'
        or coalesce(p_config->'orgao'->>'sigla', 'X') !~ '^[A-Z][A-Z0-9]{1,9}$') then
      e := e || 'orgao.sigla: sigla do órgão na instância (ex.: NIT)'::text;
    end if;
    if coalesce(p_config->>'sigla_sistema', 'DFP') !~ '^[A-Za-z0-9_]{2,30}$' then e := e || 'sigla_sistema: letras, dígitos e _'::text; end if;
    if p_config ? 'numeracao' then
      x := p_config->'numeracao';
      if jsonb_typeof(x) <> 'object' then e := e || 'numeracao deve ser objeto'::text;
      else
        if coalesce(x->>'regex', '') <> '' then
          begin
            perform '' ~ (x->>'regex');
            if length(x->>'regex') > 300 then e := e || 'numeracao.regex: até 300 caracteres'::text;
            elsif coalesce(x->>'exemplo', '') <> '' and (x->>'exemplo') !~ (x->>'regex') then
              e := e || 'numeracao.exemplo não confere com a regex'::text;
            end if;
          exception when others then e := e || 'numeracao.regex inválida'::text;
          end;
        end if;
        if x ? 'legados' then
          if jsonb_typeof(x->'legados') <> 'array' then e := e || 'numeracao.legados: lista'::text;
          else
            for v in select a.y from jsonb_array_elements(x->'legados') a(y) loop
              begin
                perform '' ~ coalesce(v->>'regex', '(');
                if coalesce(v->>'exemplo', '') <> '' and (v->>'exemplo') !~ (v->>'regex') then e := e || 'numeracao.legados: exemplo não confere'::text; end if;
              exception when others then e := e || 'numeracao.legados: regex inválida'::text;
              end;
            end loop;
          end if;
        end if;
      end if;
    end if;
    perform app.integracao_bool(p_config->'interessado_com_documento', 'interessado_com_documento');
    perform app.integracao_bool(p_config->'enviar_comprovante_ciencia', 'enviar_comprovante_ciencia');
    perform app.integracao_bool(p_config->'concluir_ao_encerrar', 'concluir_ao_encerrar');
    perform app.integracao_bool(p_config->'verificar_decisao_no_sei', 'verificar_decisao_no_sei');
  end if;
  if s in ('ECIDADE', 'SEI') then
    if not app.integracao_json_inteiro(p_config->'entregue_max_horas', 1, 168) then e := e || 'entregue_max_horas: 1 a 168'::text; end if;
    if not app.integracao_json_inteiro(p_config->'max_entregas', 3, 50) then e := e || 'max_entregas: 3 a 50'::text; end if;
    if not app.integracao_json_inteiro(p_config->'sem_contato_horas', 1, 72) then e := e || 'sem_contato_horas: 1 a 72'::text; end if;
    if not app.integracao_json_inteiro(p_config->'janela_assinatura_s', 60, 600) then e := e || 'janela_assinatura_s: 60 a 600 segundos'::text; end if;
    if to_regprocedure('app.validar_config_' || lower(s) || '_extra(jsonb)') is not null then
      execute format('select app.%I($1)', 'validar_config_' || lower(s) || '_extra') into v_extra using p_config;
      e := e || coalesce(v_extra, '{}'::text[]);
    end if;
  end if;
  return e;
exception when sqlstate '22023' then
  return e || regexp_replace(sqlerrm, '^DFP: ', '');
end $$;

-- envelope v2 de um evento de saída (o mesmo para o pull e para o push v2 do lote D)
create or replace function app.integracao_envelope(p_e public.dfp_eventos_saida) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare c public.dfp_conectores; v_num text;
begin
  select * into c from public.dfp_conectores k where k.id = p_e.conector_id;
  if p_e.entidade_id is not null then
    select d.numero_doc into v_num from public.dfp_documentos d where d.id = p_e.entidade_id and d.tenant_id = p_e.tenant_id;
  end if;
  return jsonb_build_object(
    'versao', 2, 'evento_uuid', p_e.evento_uuid, 'evento', p_e.evento_tipo, 'ocorrido_em', app.iso_tz(p_e.criado_em, p_e.tenant_id),
    'tenant_id', p_e.tenant_id, 'conector_id', p_e.conector_id,
    'entidade', case when p_e.entidade_id is null then null else jsonb_build_object('tipo', 'documento', 'id', p_e.entidade_id, 'numero', v_num) end,
    -- tentativa = número desta entrega (entrega_seq: só cresce). O executor a devolve no ack (DEFEITO-J-3) e a usa no UUID dos retornos
    'sequencia_entidade', p_e.sequencia_entidade, 'chave_idempotencia', p_e.chave_idempotencia, 'tentativa', greatest(p_e.entrega_seq, p_e.entregas),
    'dados', p_e.payload)
    || case when c.sistema = 'ECIDADE' then jsonb_build_object('dry_run', app.integracao_dry_run(c)) else '{}'::jsonb end
    -- SEI (S1; revisão da 2.14): a impressão do WSDL homologado VIGENTE no conector vai no envelope, decidida no pull (como o
    -- dry_run do e-Cidade). O executor confere o WSDL da instância contra ela antes de gravar — o agente não depende do
    -- próprio diário (reinstalação, troca de máquina) para saber qual WSDL foi homologado.
    || case when c.sistema = 'SEI' and coalesce(c.config->>'contrato_wsdl_sha256', '') ~ '^[0-9a-f]{64}$'
            then jsonb_build_object('contrato_wsdl_sha256', c.config->>'contrato_wsdl_sha256') else '{}'::jsonb end;
end $$;

-- enfileira um evento v2 para UM conector (devolve o id; null = não enfileirado: inativo, MANUAL, sem módulo, escrita
-- bloqueada ou chave já usada). Sequência monotônica por (conector, documento) sob trava consultiva.
create or replace function app.integracao_enfileirar_conector(p_conector text, p_evento text, p_documento_id text, p_chave text, p_dados jsonb)
returns bigint language plpgsql security definer set search_path = ''
as $$
declare c public.dfp_conectores; k public.dfp_integracao_eventos; v_seq integer; v_id bigint;
begin
  select * into c from public.dfp_conectores x where x.id = p_conector;
  if c.id is null then raise exception 'DFP: conector inexistente' using errcode = '22023'; end if;
  if c.sistema not in ('ECIDADE', 'SEI') then
    raise exception 'DFP: a fila v2 serve conectores ECIDADE/SEI (o genérico recebe pelo gatilho de documentos)' using errcode = '22023';
  end if;
  select * into k from public.dfp_integracao_eventos x where x.evento = p_evento;
  if k.evento is null or k.sentido <> 'SAIDA' or k.sistema <> c.sistema then
    raise exception 'DFP: evento "%" fora do catálogo de saída do sistema %', p_evento, c.sistema using errcode = '22023';
  end if;
  if coalesce(p_chave, '') = '' or length(p_chave) > 300 or left(p_chave, length(c.tenant_id) + 1) <> c.tenant_id || ':' then
    raise exception 'DFP: chave de idempotência inválida (deve começar por "%:")', c.tenant_id using errcode = '22023';
  end if;
  if p_dados is null or jsonb_typeof(p_dados) <> 'object' then raise exception 'DFP: os dados do evento devem ser um objeto JSON' using errcode = '22023'; end if;
  if octet_length(p_dados::text) > 61440 then
    raise exception 'DFP: dados do evento acima de 60 KB (o envelope tem limite de 64 KB; o PDF nunca vai no evento)' using errcode = '22023';
  end if;
  if p_documento_id is not null and not exists (select 1 from public.dfp_documentos d where d.id = p_documento_id and d.tenant_id = c.tenant_id) then
    raise exception 'DFP: documento não pertence ao município do conector' using errcode = '42501';
  end if;
  if not c.ativo or c.modo = 'MANUAL' or not app.integracao_tem_modulo(c.tenant_id, c.sistema) then return null; end if;
  -- E3/S1/B-00: escrita só com o conector liberado (a simulação do e-Cidade é auto.simular, com chave própria)
  if k.escrita and not app.integracao_liberado_escrita(c.id) then return null; end if;
  if p_documento_id is not null and k.sequenciado then
    perform pg_advisory_xact_lock(hashtext('dfp:integracao:seq:' || c.id || ':' || p_documento_id));
    select coalesce(max(e.sequencia_entidade), 0) + 1 into v_seq from public.dfp_eventos_saida e
     where e.conector_id = c.id and e.entidade_id = p_documento_id;
  end if;
  insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload, versao, chave_idempotencia, sequencia_entidade)
  values (c.tenant_id, c.id, p_evento, p_documento_id, p_dados, 2, p_chave, v_seq)
  on conflict (conector_id, chave_idempotencia) where chave_idempotencia is not null do nothing
  returning id into v_id;
  return v_id;
end $$;

-- assinatura da síntese (§5.2): enfileira para o conector ATIVO do sistema no município; devolve 0 ou 1
create or replace function app.integracao_enfileirar(p_tenant text, p_sistema text, p_evento text, p_documento_id text, p_chave text, p_dados jsonb)
returns integer language plpgsql security definer set search_path = ''
as $$
declare v_con text;
begin
  if upper(coalesce(p_sistema, '')) not in ('ECIDADE', 'SEI') then raise exception 'DFP: sistema de integração inválido (ECIDADE ou SEI)' using errcode = '22023'; end if;
  select c.id into v_con from public.dfp_conectores c where c.tenant_id = p_tenant and c.sistema = upper(p_sistema) and c.ativo;
  if v_con is null then return 0; end if;
  return case when app.integracao_enfileirar_conector(v_con, p_evento, p_documento_id, p_chave, p_dados) is null then 0 else 1 end;
end $$;

-- pausa (401/403 no push, Fault de ACESSO no SEI): a fila do conector para até a retomada
create or replace function app.integracao_pausar(p_conector text, p_motivo text, p_por text, p_abrir_pendencia boolean default true)
returns void language plpgsql security definer set search_path = ''
as $$
declare c public.dfp_conectores;
begin
  select * into c from public.dfp_conectores k where k.id = p_conector for update;
  if c.id is null then return; end if;
  update public.dfp_conectores set pausado_motivo = left(coalesce(nullif(btrim(p_motivo), ''), 'acesso negado'), 500), pausado_em = now() where id = c.id;
  if p_abrir_pendencia then
    perform app.integracao_pendencia_abrir(c.tenant_id, 'CONECTOR_PAUSADO', 'Conector pausado: ' || left(coalesce(p_motivo, ''), 400), c.id);
  end if;
  perform app.auditar('CONECTOR_PAUSADO', 'conector', c.id, jsonb_build_object('motivo', left(p_motivo, 500), 'por', p_por), c.tenant_id);
end $$;

-- registro de diagnóstico (ecidade.diagnostico / sei.descoberta): falhas, impressões digitais e relógio
create or replace function app.integracao_registrar_diagnostico(p_c public.dfp_conectores, p_res jsonb, p_entrada bigint default null)
returns bigint language plpgsql security definer set search_path = ''
as $$
declare v_ok boolean; v_div jsonb := '[]'::jsonb; v_desvio integer; v_falhas text[]; v_id bigint; v_res jsonb;
begin
  v_res := case when jsonb_typeof(p_res) = 'object' then p_res else '{}'::jsonb end;
  v_ok := case when jsonb_typeof(v_res->'ok') = 'boolean' then (v_res->>'ok')::boolean
               when jsonb_typeof(v_res->'contrato_ok') = 'boolean' then (v_res->>'contrato_ok')::boolean
               when p_c.sistema = 'SEI' then true else false end;
  select coalesce(array_agg(left(f #>> '{}', 200)), '{}') into v_falhas
    from jsonb_array_elements(case when jsonb_typeof(v_res->'falhas') = 'array' then v_res->'falhas' else '[]'::jsonb end) f;
  if p_c.sistema = 'ECIDADE' and jsonb_typeof(p_c.config->'fingerprints_aprovados') = 'object' and jsonb_typeof(v_res->'fingerprints') = 'object' then
    select coalesce(jsonb_agg(a.key), '[]'::jsonb) into v_div from jsonb_each_text(p_c.config->'fingerprints_aprovados') a
     where (v_res->'fingerprints'->>a.key) is distinct from a.value;
  end if;
  if jsonb_array_length(v_div) > 0 then v_ok := false; v_falhas := v_falhas || 'FINGERPRINT_DIVERGENTE'::text; end if;
  v_desvio := case when jsonb_typeof(v_res->'desvio_relogio_s') = 'number' then round((v_res->>'desvio_relogio_s')::numeric)::integer end;
  insert into public.dfp_integracao_diagnosticos (tenant_id, conector_id, ok, resultado, versao_pacote, desvio_relogio_s, falhas, entrada_id)
  values (p_c.tenant_id, p_c.id, v_ok, v_res, left(coalesce(v_res->>'versao_pacote', v_res->>'versao_sei'), 40), v_desvio, v_falhas, p_entrada)
  returning id into v_id;
  if v_ok then
    -- só as pendências do PRÓPRIO diagnóstico (sem documento). As de rejeição de evento por documento (LANCAMENTO_REAL_DESABILITADO,
    -- PRIVILEGIO_INSUFICIENTE, CONFIG_PROCDIVER…) ficam abertas até o reenvio: o evento continua REJEITADO e a chefia precisa vê-lo.
    update public.dfp_integracao_pendencias p set status = 'RESOLVIDA', resolvida_em = now(), resolvida_por = 'integracao',
           resolucao = jsonb_build_object('diagnostico_id', v_id, 'automatica', true), atualizado_em = now()
     where p.tenant_id = p_c.tenant_id and p.tipo = 'CONFIG_INVALIDA' and p.status = 'ABERTA' and p.conector_id = p_c.id and p.documento_id is null;
  else
    -- cada falha em linguagem do usuário: código conhecido → descrição do catálogo; texto livre → o próprio texto (sem erro cru)
    perform app.integracao_pendencia_abrir(p_c.tenant_id, 'CONFIG_INVALIDA',
      'O teste do conector ' || case p_c.sistema when 'SEI' then 'do SEI' else 'do e-Cidade' end || ' encontrou problemas: '
        || coalesce(nullif((select string_agg(distinct coalesce(rtrim((app.integracao_codigo(f)).descricao, '.'), app.integracao_texto_usuario(f),
                                                              'falha interna (o suporte vê o detalhe)'), '; ')
                              from unnest(v_falhas) f), ''), 'veja o detalhe do diagnóstico'),
      p_c.id, null, null, 'DIAGNOSTICO',
      jsonb_build_object('diagnostico_id', v_id, 'falhas', to_jsonb(v_falhas)));
  end if;
  if p_c.sistema = 'ECIDADE' and jsonb_typeof(v_res->'fingerprints') = 'object' and jsonb_typeof(p_c.config->'fingerprints_aprovados') = 'object' then
    if jsonb_array_length(v_div) > 0 then
      perform app.integracao_pendencia_abrir(p_c.tenant_id, 'FINGERPRINT_DIVERGENTE',
        'Funções oficiais do e-Cidade diferentes das aprovadas: ' || (select string_agg(x #>> '{}', ', ') from jsonb_array_elements(v_div) x),
        p_c.id, null, null, 'FINGERPRINT_DIVERGENTE', jsonb_build_object('funcoes', v_div, 'diagnostico_id', v_id));
    else
      perform app.integracao_pendencia_resolver(p_c.tenant_id, 'FINGERPRINT_DIVERGENTE', p_c.id, null, 'integracao', jsonb_build_object('diagnostico_id', v_id));
    end if;
  end if;
  if v_desvio is not null then
    update public.dfp_conectores set desvio_relogio_s = v_desvio, desvio_medido_em = now() where id = p_c.id;
    if abs(v_desvio) > 120 then
      perform app.integracao_pendencia_abrir(p_c.tenant_id, 'RELOGIO_DESSINCRONIZADO',
        'Relógio do servidor do agente com desvio de ' || v_desvio || ' s (limite da assinatura: ±300 s)', p_c.id, null, null, 'RELOGIO',
        jsonb_build_object('desvio_relogio_s', v_desvio));
    else
      perform app.integracao_pendencia_resolver(p_c.tenant_id, 'RELOGIO_DESSINCRONIZADO', p_c.id, null, 'integracao', jsonb_build_object('desvio_relogio_s', v_desvio));
    end if;
  end if;
  return v_id;
end $$;

-- registro da reconciliação diária: resumo + pendências (por documento; sem documento, uma agregada)
create or replace function app.integracao_registrar_reconciliacao(p_c public.dfp_conectores, p_dados jsonb, p_entrada bigint default null)
returns bigint language plpgsql security definer set search_path = ''
as $$
declare v_div jsonb; v_id bigint; d jsonb; v_tipo text; v_doc text; v_sem jsonb := '[]'::jsonb; n integer := 0;
begin
  v_div := case when jsonb_typeof(p_dados->'divergencias') = 'array' then p_dados->'divergencias' else '[]'::jsonb end;
  insert into public.dfp_integracao_reconciliacoes (tenant_id, conector_id, data_referencia, concluido_em, total, divergentes, detalhes, entrada_id)
  values (p_c.tenant_id, p_c.id, case when coalesce(p_dados->>'data', '') ~ '^\d{4}-\d{2}-\d{2}$' then (p_dados->>'data')::date end, now(),
          case when jsonb_typeof(p_dados->'total') = 'number' then greatest(0, (p_dados->>'total')::numeric)::integer end,
          jsonb_array_length(v_div), (select coalesce(jsonb_agg(x), '[]'::jsonb) from (select y from jsonb_array_elements(v_div) y limit 1000) z(x)), p_entrada)
  returning id into v_id;
  for d in select y from jsonb_array_elements(v_div) y limit 1000 loop
    v_tipo := upper(coalesce(d->>'tipo', ''));
    if v_tipo not in ('SO_NO_DFP', 'SO_NO_ECIDADE', 'SITUACAO_DIFERENTE', 'VALOR_DIFERENTE', 'TITULAR_ALTERADO') then continue; end if;
    select x.id into v_doc from public.dfp_documentos x where x.id = d->>'documento_id' and x.tenant_id = p_c.tenant_id;
    if v_doc is not null then
      perform app.integracao_pendencia_abrir(p_c.tenant_id, case v_tipo when 'TITULAR_ALTERADO' then 'TITULAR_ALTERADO' else 'DIVERGENCIA_RECONCILIACAO' end,
        'Conferência diária com o e-Cidade: ' || case v_tipo
           when 'SO_NO_DFP' then 'o débito vinculado no DFP não foi achado no e-Cidade'
           when 'SO_NO_ECIDADE' then 'há débito no e-Cidade com o marcador do auto e sem vínculo no DFP'
           when 'SITUACAO_DIFERENTE' then 'a situação do débito no e-Cidade é diferente da registrada no DFP'
           when 'VALOR_DIFERENTE' then 'o valor do débito no e-Cidade é diferente do registrado no DFP'
           else 'o titular do débito mudou no e-Cidade' end
          || coalesce(' — ' || app.integracao_texto_usuario(left(d->>'detalhe', 300)), ''), p_c.id, v_doc, null, v_tipo,
        jsonb_build_object('divergencia', d, 'reconciliacao_id', v_id));
      n := n + 1;
    else
      v_sem := v_sem || jsonb_build_array(d);
    end if;
  end loop;
  if jsonb_array_length(v_sem) > 0 then
    perform app.integracao_pendencia_abrir(p_c.tenant_id, 'DIVERGENCIA_RECONCILIACAO',
      'Reconciliação: ' || jsonb_array_length(v_sem) || ' divergência(s) sem documento no DFP (ex.: débito com marcador lançado à mão)',
      p_c.id, null, null, 'SO_NO_ECIDADE',
      jsonb_build_object('itens', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (select y from jsonb_array_elements(v_sem) y limit 200) z(x)), 'reconciliacao_id', v_id));
  end if;
  return v_id;
end $$;

-- aplicadores por sistema: STUBS criados só se ausentes (as migrações B e C os substituem; reaplicar esta migração
-- nunca apaga a implementação delas). Devem aceitar também os eventos de registro da base (diagnóstico, descoberta,
-- reconciliação: devolver 'APLICADO').
do $$ begin
  if to_regprocedure('app.integracao_aplicar_ecidade(text,text,text,jsonb)') is null then
    execute $f$
      create function app.integracao_aplicar_ecidade(p_conector text, p_tipo text, p_entidade text, p_payload jsonb) returns text
      language plpgsql security definer set search_path = ''
      as $b$ begin
        if p_tipo in ('ecidade.diagnostico', 'ecidade.reconciliacao_resultado') then return 'APLICADO'; end if;
        return 'PENDENCIA';   -- aplicador da cobrança não instalado (migração 20261213000200): o retorno fica guardado para reaplicar
      end $b$ $f$;
  end if;
  if to_regprocedure('app.integracao_aplicar_sei(text,text,text,jsonb)') is null then
    execute $f$
      create function app.integracao_aplicar_sei(p_conector text, p_tipo text, p_entidade text, p_payload jsonb) returns text
      language plpgsql security definer set search_path = ''
      as $b$ begin
        if p_tipo = 'sei.descoberta' then return 'APLICADO'; end if;
        return 'PENDENCIA';   -- aplicador do SEI não instalado (migração 20261213000300)
      end $b$ $f$;
  end if;
end $$;

-- processa um retorno guardado na caixa de entrada: registros da base, aplicador do sistema, evento de origem, auditoria
create or replace function app.integracao_processar_entrada(p_entrada_id bigint, p_por text default 'integracao') returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare r public.dfp_eventos_entrada; c public.dfp_conectores; k public.dfp_integracao_eventos; v_res text; v_err text; v_dados jsonb;
        s public.dfp_eventos_saida; v_cod text; v_msg text; v_def boolean; v_status_saida text;
begin
  select * into r from public.dfp_eventos_entrada x where x.id = p_entrada_id for update;
  select * into c from public.dfp_conectores x where x.id = r.conector_id;
  select * into k from public.dfp_integracao_eventos x where x.evento = r.evento_tipo and x.sentido = 'ENTRADA';
  v_dados := case when jsonb_typeof(r.payload->'dados') = 'object' then r.payload->'dados' else '{}'::jsonb end;
  begin
    if k.evento is null or k.sistema <> c.sistema then
      v_res := 'REJEITADO';
      v_err := 'evento de retorno desconhecido para o sistema ' || c.sistema || ': ' || r.evento_tipo || ' (atualize o DFP e reaplique)';
    else
      if r.evento_tipo in ('ecidade.diagnostico', 'sei.descoberta') then perform app.integracao_registrar_diagnostico(c, v_dados, r.id); end if;
      if r.evento_tipo = 'ecidade.reconciliacao_resultado' then perform app.integracao_registrar_reconciliacao(c, v_dados, r.id); end if;
      if r.evento_tipo = 'sei.operacao_rejeitada' and upper(coalesce(v_dados->>'classe', '')) = 'ACESSO' then
        perform app.integracao_pausar(c.id, 'SEI recusou o acesso: ' || left(coalesce(v_dados->>'fault_string', ''), 300), 'integracao', false);
      end if;
      if c.sistema = 'ECIDADE' then v_res := app.integracao_aplicar_ecidade(c.id, r.evento_tipo, r.entidade_id, r.payload);
      else v_res := app.integracao_aplicar_sei(c.id, r.evento_tipo, r.entidade_id, r.payload); end if;
      v_res := coalesce(v_res, 'APLICADO');
      if v_res not in ('APLICADO', 'IGNORADO_ANTIGO', 'REJEITADO', 'PENDENCIA') then
        v_err := 'resultado inválido do aplicador: ' || left(v_res, 60); v_res := 'REJEITADO';
      end if;
    end if;
  exception when others then
    v_res := 'REJEITADO'; v_err := left(regexp_replace(sqlerrm, '^DFP: ', ''), 1000);
  end;
  update public.dfp_eventos_entrada set processado_em = now(), resultado = v_res, erro = v_err,
         reaplicacoes = reaplicacoes + case when processado_em is null then 0 else 1 end
   where id = r.id;
  if v_res = 'REJEITADO' then
    perform app.integracao_pendencia_abrir(c.tenant_id, 'RETORNO_REJEITADO',
      'Uma resposta do ' || case c.sistema when 'SEI' then 'SEI' else 'e-Cidade' end || ' (' || app.integracao_evento_rotulo(r.evento_tipo)
        || ') não pôde ser aplicada no DFP' || coalesce(': ' || app.integracao_texto_usuario(v_err), ''),
      c.id, r.entidade_id, null, 'RETORNO', jsonb_build_object('entrada_id', r.id, 'evento', r.evento_tipo, 'tecnico', left(v_err, 500)));
  elsif r.processado_em is not null then
    update public.dfp_integracao_pendencias p set status = 'RESOLVIDA', resolvida_em = now(), resolvida_por = left(p_por, 80),
           resolucao = jsonb_build_object('reaplicado', true, 'resultado', v_res), atualizado_em = now()
     where p.tenant_id = c.tenant_id and p.tipo = 'RETORNO_REJEITADO' and p.status = 'ABERTA' and p.detalhe->>'entrada_id' = r.id::text;
  end if;
  -- o evento de saída que originou o retorno (em_resposta_a): CONCLUIDO, REJEITADO ou INCERTO conforme o catálogo
  if r.em_resposta_a is not null and k.status_origem is not null then
    select * into s from public.dfp_eventos_saida x where x.conector_id = c.id and x.evento_uuid = r.em_resposta_a for update;
    if s.id is not null and s.status in ('PENDENTE', 'ENVIANDO', 'RESERVADO', 'ENTREGUE', 'INCERTO') then
      v_status_saida := k.status_origem;
      v_cod := upper(left(coalesce(v_dados->>'codigo', case when r.evento_tipo = 'sei.operacao_rejeitada' then
                 case upper(coalesce(v_dados->>'classe', '')) when 'ACESSO' then 'SEI_ACESSO_NEGADO' when 'INFRA' then 'SEI_INDISPONIVEL' else 'SEI_REGRA_NEGOCIO' end
                 when r.evento_tipo = 'sei.operacao_incerta' then 'SEI_TIMEOUT_APOS_ENVIO' end), 80));
      v_msg := left(coalesce(v_dados->>'mensagem', v_dados->>'fault_string', v_dados->>'motivo', ''), 500);
      v_def := coalesce(case when jsonb_typeof(v_dados->'definitivo') = 'boolean' then (v_dados->>'definitivo')::boolean end,
                        (app.integracao_codigo(v_cod)).definitivo, true);
      update public.dfp_eventos_saida set status = v_status_saida, reservado_em = null, atualizado_em = now(),
             concluido_em = case when v_status_saida in ('CONCLUIDO', 'REJEITADO') then now() end,
             entregue_em = coalesce(entregue_em, now()),
             ultimo_erro = case when v_status_saida = 'CONCLUIDO' then null else left(coalesce(v_cod, v_status_saida) || coalesce(': ' || nullif(v_msg, ''), ''), 500) end,
             resposta = jsonb_strip_nulls(jsonb_build_object('origem', 'retorno', 'evento', r.evento_tipo, 'entrada_id', r.id, 'codigo', v_cod,
                          'mensagem', nullif(v_msg, ''), 'definitivo', case when v_status_saida = 'REJEITADO' then v_def end))
       where id = s.id;
      if v_status_saida = 'CONCLUIDO' then
        perform app.integracao_pendencias_evento_fechar(s.id, 'RESOLVIDA', 'integracao', jsonb_build_object('concluido_por', r.evento_tipo));
      elsif v_status_saida = 'REJEITADO' then
        -- o código fica na coluna `codigo` (e a mensagem crua do sistema externo em detalhe.tecnico); a mensagem diz o que foi recusado
        perform app.integracao_pendencia_abrir(c.tenant_id, app.integracao_pendencia_do_codigo(v_cod, c.sistema),
          'O ' || case c.sistema when 'SEI' then 'SEI' else 'e-Cidade' end || ' recusou o pedido (' || app.integracao_evento_rotulo(s.evento_tipo)
            || '): ' || coalesce(app.integracao_texto_usuario(v_msg), (app.integracao_codigo(v_cod)).descricao, 'veja o código e use Reenviar depois de corrigir'),
          c.id, s.entidade_id, s.id, v_cod,
          jsonb_strip_nulls(jsonb_build_object('evento', s.evento_tipo, 'definitivo', v_def, 'entrada_id', r.id, 'tecnico', nullif(left(v_msg, 500), ''))));
      else
        perform app.integracao_pendencia_sei_incerta(s, 'retorno', jsonb_build_object('marcador', v_dados->>'marcador', 'operacao', v_dados->>'operacao',
          'enviado_em', v_dados->>'enviado_em', 'entrada_id', r.id, 'codigo', v_cod));
      end if;
    end if;
  end if;
  perform app.auditar(case when r.processado_em is null then 'INTEGRACAO_RETORNO' else 'INTEGRACAO_RETORNO_REAPLICADO' end,
    case when r.entidade_id is null then 'conector' else 'documento' end, coalesce(r.entidade_id, c.id),
    jsonb_build_object('conector', c.id, 'evento', r.evento_tipo, 'evento_uuid', r.evento_uuid, 'em_resposta_a', r.em_resposta_a,
                       'resultado', v_res, 'erro', v_err, 'entrada_id', r.id, 'por', p_por), c.tenant_id);
  return jsonb_strip_nulls(jsonb_build_object('resultado', v_res, 'erro', v_err, 'entrada_id', r.id,
    'evento_origem', case when s.id is not null then jsonb_build_object('evento_uuid', s.evento_uuid, 'status', v_status_saida) end));
end $$;

-- ações possíveis sobre um evento (painel e RPCs usam a MESMA regra)
create or replace function app.integracao_acoes_evento(p_e public.dfp_eventos_saida) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare c public.dfp_conectores; k public.dfp_integracao_eventos; v_reg boolean; v_def boolean; v_rep boolean; v_motivo text;
begin
  select * into c from public.dfp_conectores x where x.id = p_e.conector_id;
  select * into k from public.dfp_integracao_eventos x where x.evento = p_e.evento_tipo;
  v_reg := coalesce(k.regeravel, false) and c.sistema in ('ECIDADE', 'SEI')
           and to_regprocedure('app.integracao_regerar_payload_' || lower(c.sistema) || '(public.dfp_eventos_saida)') is not null
           and p_e.status in ('REJEITADO', 'DEAD_LETTER');
  v_def := coalesce(case when jsonb_typeof(p_e.resposta->'definitivo') = 'boolean' then (p_e.resposta->>'definitivo')::boolean end, true);
  v_rep := p_e.status in ('DEAD_LETTER', 'REJEITADO', 'INCERTO');
  if v_rep and p_e.expurgado_em is not null then v_rep := false; v_motivo := 'conteúdo expurgado (LGPD): use Regerar'; end if;
  if v_rep and p_e.status = 'INCERTO' and p_e.atualizado_em > now() - interval '1 hour' then
    v_rep := false; v_motivo := 'aguarde 1 hora de reconciliação antes de reenviar uma operação incerta';
  end if;
  if v_rep and p_e.status = 'REJEITADO' and v_def and coalesce(k.regeravel, false) then
    v_rep := false; v_motivo := 'recusa definitiva: use Regerar e reenviar (remonta os dados atuais)';
  end if;
  return jsonb_strip_nulls(jsonb_build_object('reprocessar', v_rep, 'regerar', v_reg, 'descartar', p_e.status in ('DEAD_LETTER', 'REJEITADO', 'INCERTO'),
    'motivo', v_motivo));
end $$;

-- ---------------------------------------------------------------------------------------------- 10. gatilho genérico + reserva do push
-- v2: documento.* só para conectores GENERICO (L-01: dados de autos não vão a conector genérico; ECIDADE/SEI usam a fila v2),
--     com chave de idempotência (o mesmo status do mesmo documento não sai duas vezes para o mesmo conector)
create or replace function app.documentos_enfileirar_eventos() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_evento text;
begin
  v_evento := case when tg_op = 'INSERT' then 'documento.emitido' else 'documento.' || lower(new.status_doc) end;
  if tg_op = 'UPDATE' and new.status_doc is not distinct from old.status_doc then return null; end if;
  insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload, chave_idempotencia, versao)
  select new.tenant_id, c.id, v_evento, new.id,
         jsonb_build_object('evento', v_evento, 'tenant_id', new.tenant_id, 'documento_id', new.id, 'numero', new.numero_doc,
                            'tipo', new.tipo, 'situacao', new.status_doc, 'data_fato', new.data_fato, 'emitido_em', new.emitido_em),
         new.tenant_id || ':' || new.id || ':' || v_evento || ':v1', 1
    from public.dfp_conectores c
   where c.tenant_id = new.tenant_id and c.ativo and c.sistema = 'GENERICO' and (v_evento = any(c.eventos) or 'documento.*' = any(c.eventos))
  on conflict (conector_id, chave_idempotencia) where chave_idempotencia is not null do nothing;
  return null;
end $$;
drop trigger if exists dfp_documentos_eventos on public.dfp_documentos;
create trigger dfp_documentos_eventos after insert or update on public.dfp_documentos
  for each row execute function app.documentos_enfileirar_eventos();

-- reserva do push (despachar-webhooks): CRITICA E6 — só conectores PUSH (nunca PULL/DIRETO/MANUAL), não pausados; eventos v2
-- respeitam a ordem por documento e a liberação de escrita. Presos em ENVIANDO há mais de 5 min voltam para a fila.
create or replace function public.dfp_fila_reservar_eventos(p_lote integer default 20)
returns setof public.dfp_eventos_saida language plpgsql volatile security definer set search_path = ''
as $$
begin
  update public.dfp_eventos_saida e set status = 'PENDENTE', reservado_em = null, atualizado_em = now(),
         ultimo_erro = coalesce(e.ultimo_erro, 'envio interrompido — reenfileirado')
   where e.status = 'ENVIANDO' and coalesce(e.reservado_em, e.atualizado_em) < now() - interval '5 minutes';
  return query
  update public.dfp_eventos_saida e set status = 'ENVIANDO', reservado_em = now(), atualizado_em = now()
   where e.id in (
     select x.id from public.dfp_eventos_saida x join public.dfp_conectores c on c.id = x.conector_id
      where x.status = 'PENDENTE' and x.proxima_tentativa_em <= now()
        and c.modo = 'PUSH' and c.pausado_motivo is null
        and (x.versao < 2 or c.sistema = 'GENERICO'
             or not coalesce((select k.escrita from public.dfp_integracao_eventos k where k.evento = x.evento_tipo), false)
             or app.integracao_liberado_escrita(c.id))
        and (x.sequencia_entidade is null or x.entidade_id is null or not exists (
              select 1 from public.dfp_eventos_saida a
               where a.conector_id = x.conector_id and a.entidade_id = x.entidade_id and a.sequencia_entidade is not null
                 and a.status not in ('SUCESSO', 'CONCLUIDO', 'REJEITADO', 'DESCARTADO', 'DEAD_LETTER')
                 and (a.sequencia_entidade < x.sequencia_entidade or (a.sequencia_entidade = x.sequencia_entidade and a.id < x.id))))
      order by x.id limit least(greatest(coalesce(p_lote, 20), 1), 100)
      for update of x skip locked)
  returning e.*;
end $$;

-- ---------------------------------------------------------------------------------------------- 11. funções do serviço (service_role)
-- autenticação do conector (Edge Functions): segredos para conferir o HMAC; NÃO marca contato (só depois do HMAC válido,
-- em dfp_srv_nonce_registrar — E18). Conector inexistente: {existe:false} (a Edge responde 401 sem distinguir).
create or replace function public.dfp_srv_integracao_autenticar(p_conector text) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare c public.dfp_conectores; s public.dfp_conectores_segredos; v_jan integer;
begin
  select * into c from public.dfp_conectores k where k.id = p_conector;
  if c.id is null then return jsonb_build_object('existe', false); end if;
  select * into s from public.dfp_conectores_segredos k where k.conector_id = c.id;
  v_jan := app.cfg_int(c.config, 'janela_assinatura_s', 300, 60, 600);
  return jsonb_build_object('existe', true, 'conector_id', c.id, 'tenant_id', c.tenant_id, 'sistema', c.sistema, 'modo', c.modo, 'ativo', c.ativo,
    'pausado_motivo', c.pausado_motivo, 'versao_contrato', c.versao_contrato, 'segredo', s.hmac_secret,
    'segredo_anterior', case when s.anterior_expira_em > now() then s.hmac_secret_anterior end,
    'anterior_expira_em', case when s.anterior_expira_em > now() then s.anterior_expira_em end,
    'modulo_ativo', case when c.sistema = 'GENERICO' then public.dfp_srv_tem_modulo(c.tenant_id, 'api_webhooks')
                         else app.integracao_tem_modulo(c.tenant_id, c.sistema) end,
    'janela_s', v_jan, 'nonce_ttl_s', greatest(600, 2 * v_jan), 'agora', now());
end $$;

-- nonce inédito? (chamar SÓ depois de validar o HMAC e a janela: E18). Marca o contato do conector.
create or replace function public.dfp_srv_nonce_registrar(p_conector text, p_nonce text) returns boolean
language plpgsql security definer set search_path = ''
as $$
declare c public.dfp_conectores; v_ttl integer; v_ok boolean := false;
begin
  select * into c from public.dfp_conectores k where k.id = p_conector;
  if c.id is null or coalesce(p_nonce, '') !~ '^[A-Za-z0-9_-]{16,64}$' then return false; end if;
  v_ttl := greatest(600, 2 * app.cfg_int(c.config, 'janela_assinatura_s', 300, 60, 600));
  delete from public.dfp_integracao_nonces n where n.conector_id = c.id and n.visto_em < now() - make_interval(secs => v_ttl);
  insert into public.dfp_integracao_nonces (conector_id, nonce) values (c.id, p_nonce) on conflict do nothing returning true into v_ok;
  if coalesce(v_ok, false) then
    update public.dfp_conectores set ultimo_contato_em = now() where id = c.id;
    perform app.integracao_pendencia_resolver(c.tenant_id, 'CONECTOR_SEM_CONTATO', c.id, null, 'integracao', '{"motivo": "contato retomado"}'::jsonb);
  end if;
  return coalesce(v_ok, false);
end $$;

-- pull: devolve envelopes v2 reservados (um por documento, o de menor sequência ainda não terminal, em ordem)
create or replace function public.dfp_srv_fila_pull(p_conector text, p_limite integer default 20) returns setof jsonb
language plpgsql security definer set search_path = ''
as $$
declare c public.dfp_conectores; v_lim integer := least(greatest(coalesce(p_limite, 20), 1), 100); v_max integer; v_lib boolean; r record;
begin
  select * into c from public.dfp_conectores k where k.id = p_conector for update;   -- serializa os pulls do mesmo conector
  if c.id is null or not c.ativo or c.modo not in ('PULL', 'DIRETO') or c.sistema not in ('ECIDADE', 'SEI') then
    raise exception 'DFP: conector inexistente, inativo ou fora do modo PULL/DIRETO' using errcode = '42501';
  end if;
  if not app.integracao_tem_modulo(c.tenant_id, c.sistema) then
    raise exception 'DFP: módulo "%" inativo no município', app.integracao_modulo_nome(c.sistema) using errcode = '42501';
  end if;
  update public.dfp_conectores set ultimo_contato_em = now() where id = c.id;
  perform app.integracao_pendencia_resolver(c.tenant_id, 'CONECTOR_SEM_CONTATO', c.id, null, 'integracao', '{"motivo": "contato retomado"}'::jsonb);
  if c.pausado_motivo is not null then return; end if;
  -- reservas sem confirmação (ack) há mais de 10 minutos voltam à fila
  update public.dfp_eventos_saida e set status = 'PENDENTE', reservado_em = null, atualizado_em = now(),
         ultimo_erro = 'reserva expirada: o agente não confirmou em 10 min'
   where e.conector_id = c.id and e.status = 'RESERVADO' and e.reservado_em < now() - interval '10 minutes';
  -- entregue vezes demais sem conclusão → DEAD_LETTER + pendência
  v_max := app.cfg_int(c.config, 'max_entregas', 10, 3, 50);
  for r in update public.dfp_eventos_saida e set status = 'DEAD_LETTER', atualizado_em = now(), reservado_em = null,
                  ultimo_erro = 'entregue ' || e.entregas || ' vezes sem conclusão'
            where e.conector_id = c.id and e.status = 'PENDENTE' and e.entregas >= v_max
           returning e.id, e.entidade_id, e.evento_tipo, e.entregas loop
    perform app.integracao_pendencia_abrir(c.tenant_id, 'DEAD_LETTER',
      upper(left(app.integracao_evento_rotulo(r.evento_tipo), 1)) || substr(app.integracao_evento_rotulo(r.evento_tipo), 2)
        || coalesce(' do ' || (select d.numero_doc from public.dfp_documentos d where d.id = r.entidade_id and d.tenant_id = c.tenant_id), '')
        || ': o agente do município recebeu o pedido ' || r.entregas || ' vezes e não respondeu. Confira o agente e use Reenviar',
      c.id, r.entidade_id, r.id, 'ENTREGAS_ESGOTADAS', jsonb_build_object('evento', r.evento_tipo, 'tecnico', 'entregue ' || r.entregas || ' vezes sem conclusão'));
  end loop;
  v_lib := app.integracao_liberado_escrita(c.id);
  return query
  with sel as (
    select x.id from public.dfp_eventos_saida x
     where x.conector_id = c.id and x.status = 'PENDENTE' and x.proxima_tentativa_em <= now()
       and (v_lib or not coalesce((select k.escrita from public.dfp_integracao_eventos k where k.evento = x.evento_tipo), false))
       and (x.entidade_id is null or x.sequencia_entidade is null or not exists (
             select 1 from public.dfp_eventos_saida a
              where a.conector_id = x.conector_id and a.entidade_id = x.entidade_id and a.sequencia_entidade is not null
                and a.status not in ('SUCESSO', 'CONCLUIDO', 'REJEITADO', 'DESCARTADO', 'DEAD_LETTER')
                and (a.sequencia_entidade < x.sequencia_entidade or (a.sequencia_entidade = x.sequencia_entidade and a.id < x.id))))
     order by x.id limit v_lim
     for update of x skip locked),
  upd as (
    update public.dfp_eventos_saida e set status = 'RESERVADO', reservado_em = now(), entregas = e.entregas + 1,
           entrega_seq = greatest(e.entrega_seq, e.entregas) + 1, atualizado_em = now()
      from sel where e.id = sel.id
    returning e as ev)
  select app.integracao_envelope(u.ev) from upd u
   order by (u.ev).entidade_id nulls first, (u.ev).sequencia_entidade nulls first, (u.ev).id;
end $$;

-- ack do executor: [{evento_uuid, tentativa, status: ENTREGUE|REJEITADO|ADIAR, codigo?, motivo?, adiar_segundos?}] — idempotente, só do
-- próprio conector. O ack é AMARRADO À ENTREGA (DEFEITO-J-3 do ponta a ponta): `tentativa` é a do envelope (número da entrega,
-- entrega_seq — cada reserva é uma entrega nova). Com dois agentes do mesmo conector e uma reserva vencida (10 min), o ack atrasado
-- da entrega anterior nunca vale para a entrega de outro agente:
--   · tentativa diferente da entrega atual → IGNORADO (codigo ENTREGA_VENCIDA): nada muda;
--   · ENTREGUE só sobre RESERVADO; repetido na mesma entrega (resposta perdida) → JA_REGISTRADO;
--   · REJEITADO/ADIAR só da entrega atual: sobre RESERVADO, ou sobre o ENTREGUE confirmado por ESSA MESMA entrega (o executor que
--     confirmou recusa ou adia o que não chegou a gravar — p.ex. comando do SEI fora do contrato);
--   · reserva vencida que voltou à fila (PENDENTE) → IGNORADO (ENTREGA_VENCIDA): o evento sai de novo, com tentativa nova;
--   · sem `tentativa` (executor anterior a esta regra; a sei-direto do modo DIRETO): ENTREGUE sobre ENTREGUE de ESCRITA do SEI →
--     IGNORADO (TENTATIVA_AUSENTE) e não JA_REGISTRADO — não se sabe de qual entrega é, e escrita no SEI nunca se repete;
--     REJEITADO/ADIAR só sobre RESERVADO, salvo no modo DIRETO: lá o executor é a própria Edge Function, numa execução de no máximo
--     ~2,5 min (bem menor que a reserva de 10 min), e nenhuma outra entrega cabe no meio.
create or replace function public.dfp_srv_fila_ack(p_conector text, p_itens jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare c public.dfp_conectores; it jsonb; e public.dfp_eventos_saida; v_uuid uuid; v_st text; v_res text; v_out jsonb := '[]'::jsonb;
        v_cod text; v_mot text; v_seg integer; n integer := 0; v_tent integer; v_com_tent boolean; v_motivo text; v_esc_sei boolean;
        v_pos_entrega boolean;
begin
  select * into c from public.dfp_conectores k where k.id = p_conector;
  if c.id is null or not c.ativo then raise exception 'DFP: conector inexistente ou inativo' using errcode = '42501'; end if;
  if jsonb_typeof(p_itens) <> 'array' then raise exception 'DFP: ESQUEMA_INVALIDO: itens deve ser uma lista' using errcode = '22023'; end if;
  if jsonb_array_length(p_itens) > 100 then raise exception 'DFP: ESQUEMA_INVALIDO: no máximo 100 itens por confirmação' using errcode = '22023'; end if;
  for it in select y from jsonb_array_elements(p_itens) y loop
    v_res := null; e := null; v_motivo := null; v_tent := null;
    begin v_uuid := (it->>'evento_uuid')::uuid; exception when others then v_uuid := null; end;
    v_st := upper(coalesce(it->>'status', ''));
    v_cod := upper(left(nullif(btrim(it->>'codigo'), ''), 80)); v_mot := left(nullif(btrim(it->>'motivo'), ''), 500);
    v_com_tent := jsonb_typeof(it->'tentativa') is not null and jsonb_typeof(it->'tentativa') <> 'null';
    if v_com_tent and app.integracao_json_inteiro(it->'tentativa', 0, 1000000) then v_tent := (it->>'tentativa')::integer; end if;
    if v_uuid is null or v_st not in ('ENTREGUE', 'REJEITADO', 'ADIAR') then
      v_res := 'INVALIDO';
    elsif v_com_tent and v_tent is null then
      v_res := 'INVALIDO'; v_motivo := 'TENTATIVA_INVALIDA';
    else
      select * into e from public.dfp_eventos_saida x where x.evento_uuid = v_uuid and x.conector_id = c.id for update;
      if e.id is null then v_res := 'NAO_ENCONTRADO';
      elsif v_tent is not null and v_tent <> greatest(e.entrega_seq, e.entregas) then
        v_res := 'IGNORADO'; v_motivo := 'ENTREGA_VENCIDA';   -- ack de outra entrega (reserva vencida e reentregue)
      else
        v_esc_sei := c.sistema = 'SEI' and coalesce((select k.escrita from public.dfp_integracao_eventos k where k.evento = e.evento_tipo), false);
        -- REJEITADO/ADIAR depois do ENTREGUE: só de quem confirmou ESTA entrega (tentativa conferida) — ou da sei-direto (DIRETO)
        v_pos_entrega := e.status = 'ENTREGUE' and (v_tent is not null or c.modo = 'DIRETO');
        if v_st = 'ENTREGUE' then
          if e.status = 'ENTREGUE' then
            if v_tent is null and v_esc_sei then v_res := 'IGNORADO'; v_motivo := 'TENTATIVA_AUSENTE';
            else v_res := 'JA_REGISTRADO'; end if;
          elsif e.status = 'RESERVADO' then
            update public.dfp_eventos_saida set status = 'ENTREGUE', entregue_em = now(), reservado_em = null, atualizado_em = now() where id = e.id;
            v_res := 'ENTREGUE';
          else
            v_res := 'IGNORADO'; v_motivo := case when e.status = 'PENDENTE' then 'ENTREGA_VENCIDA' end;
          end if;
        elsif v_st = 'REJEITADO' then
          if e.status = 'REJEITADO' then v_res := 'JA_REGISTRADO';
          elsif e.status = 'RESERVADO' or v_pos_entrega then
            update public.dfp_eventos_saida set status = 'REJEITADO', concluido_em = now(), reservado_em = null, atualizado_em = now(),
                   ultimo_erro = left(coalesce(v_cod, 'REJEITADO') || coalesce(': ' || v_mot, ''), 500),
                   resposta = jsonb_strip_nulls(jsonb_build_object('origem', 'ack', 'codigo', v_cod, 'mensagem', v_mot, 'definitivo', true))
             where id = e.id;
            perform app.integracao_pendencia_abrir(c.tenant_id, app.integracao_pendencia_do_codigo(v_cod, c.sistema),
              'O ' || case c.sistema when 'SEI' then 'executor do SEI' else 'agente do município' end || ' recusou o pedido ('
                || app.integracao_evento_rotulo(e.evento_tipo) || '): '
                || coalesce((app.integracao_codigo(v_cod)).descricao, app.integracao_texto_usuario(v_mot), 'veja o código e use Reenviar depois de corrigir'),
              c.id, e.entidade_id, e.id, v_cod,
              jsonb_strip_nulls(jsonb_build_object('evento', e.evento_tipo, 'origem', 'ack', 'tecnico', v_mot)));
            v_res := 'REJEITADO';
          else
            v_res := 'IGNORADO'; v_motivo := case when e.status = 'ENTREGUE' then 'TENTATIVA_AUSENTE' when e.status = 'PENDENTE' then 'ENTREGA_VENCIDA' end;
          end if;
        else  -- ADIAR (ex.: impressões digitais divergentes): volta à fila sem gastar entrega (a próxima entrega é outra tentativa)
          if e.status = 'RESERVADO' or v_pos_entrega then
            v_seg := least(greatest(coalesce(case when (it->>'adiar_segundos') ~ '^[0-9]{1,6}$' then (it->>'adiar_segundos')::integer end, 3600), 30), 86400);
            update public.dfp_eventos_saida set status = 'PENDENTE', reservado_em = null, entregue_em = null, atualizado_em = now(),
                   proxima_tentativa_em = now() + make_interval(secs => v_seg), entregas = greatest(entregas - 1, 0), adiamentos = adiamentos + 1,
                   ultimo_erro = left('adiado pelo agente' || coalesce(': ' || v_cod, '') || coalesce(' — ' || v_mot, ''), 500)
             where id = e.id;
            v_res := 'ADIADO';
          else
            v_res := 'IGNORADO'; v_motivo := case when e.status = 'ENTREGUE' then 'TENTATIVA_AUSENTE' when e.status = 'PENDENTE' then 'ENTREGA_VENCIDA' end;
          end if;
        end if;
      end if;
    end if;
    if v_res in ('ENTREGUE', 'REJEITADO', 'ADIADO') then n := n + 1; end if;
    v_out := v_out || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('evento_uuid', it->>'evento_uuid', 'resultado', v_res,
             'codigo', v_motivo, 'status', (select x.status from public.dfp_eventos_saida x where x.id = e.id))));
  end loop;
  return jsonb_build_object('itens', v_out, 'aplicados', n);
end $$;

-- retorno (conector → DFP): valida o envelope, guarda na caixa de entrada (idempotente) e aplica.
-- O município vem SEMPRE do conector autenticado; o documento tem de ser desse município (corrige B8; caso F9).
create or replace function public.dfp_srv_integracao_retorno(p_conector text, p_envelope jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare c public.dfp_conectores; v_uuid uuid; v_resp uuid; v_ev text; v_doc text; v_vext bigint; v_id bigint; v_sha text; x public.dfp_eventos_entrada;
begin
  select * into c from public.dfp_conectores k where k.id = p_conector;
  if c.id is null or not c.ativo or c.sistema not in ('ECIDADE', 'SEI') or c.modo = 'MANUAL' then
    raise exception 'DFP: conector inexistente, inativo ou sem retorno automático' using errcode = '42501';
  end if;
  if not app.integracao_tem_modulo(c.tenant_id, c.sistema) then
    raise exception 'DFP: módulo "%" inativo no município', app.integracao_modulo_nome(c.sistema) using errcode = '42501';
  end if;
  if p_envelope is null or jsonb_typeof(p_envelope) <> 'object' then raise exception 'DFP: ESQUEMA_INVALIDO: envelope deve ser objeto' using errcode = '22023'; end if;
  if octet_length(p_envelope::text) > 262144 then raise exception 'DFP: ESQUEMA_INVALIDO: envelope acima de 256 KB' using errcode = '22023'; end if;
  if coalesce(p_envelope->>'versao', '') <> '2' then
    raise exception 'DFP: CONTRATO_VERSAO_NAO_SUPORTADA: o DFP aceita a versão 2 do contrato' using errcode = '22023';
  end if;
  begin v_uuid := (p_envelope->>'evento_uuid')::uuid; exception when others then v_uuid := null; end;
  if v_uuid is null then raise exception 'DFP: ESQUEMA_INVALIDO: evento_uuid' using errcode = '22023'; end if;
  v_ev := lower(coalesce(p_envelope->>'evento', ''));
  if v_ev !~ '^(ecidade|sei)[.][a-z][a-z0-9_]{2,60}$' or split_part(v_ev, '.', 1) <> lower(c.sistema) then
    raise exception 'DFP: ESQUEMA_INVALIDO: evento "%" não é retorno do sistema %', v_ev, c.sistema using errcode = '22023';
  end if;
  if p_envelope ? 'dados' and jsonb_typeof(p_envelope->'dados') not in ('object', 'null') then
    raise exception 'DFP: ESQUEMA_INVALIDO: dados deve ser objeto' using errcode = '22023';
  end if;
  if jsonb_typeof(p_envelope->'entidade') = 'object' then
    if coalesce(p_envelope->'entidade'->>'tipo', 'documento') <> 'documento' then raise exception 'DFP: ESQUEMA_INVALIDO: entidade.tipo' using errcode = '22023'; end if;
    v_doc := nullif(btrim(p_envelope->'entidade'->>'id'), '');
    if v_doc is not null and not exists (select 1 from public.dfp_documentos d where d.id = v_doc and d.tenant_id = c.tenant_id) then
      raise exception 'DFP: documento não pertence ao município do conector' using errcode = '42501';
    end if;
  elsif p_envelope ? 'entidade' and jsonb_typeof(p_envelope->'entidade') <> 'null' then
    raise exception 'DFP: ESQUEMA_INVALIDO: entidade' using errcode = '22023';
  end if;
  if p_envelope ? 'versao_externa' and jsonb_typeof(p_envelope->'versao_externa') <> 'null' then
    if not app.integracao_json_inteiro(p_envelope->'versao_externa', 0, 9000000000000000) then
      raise exception 'DFP: ESQUEMA_INVALIDO: versao_externa' using errcode = '22023';
    end if;
    v_vext := (p_envelope->>'versao_externa')::bigint;
  end if;
  if coalesce(p_envelope->>'em_resposta_a', '') <> '' then
    begin v_resp := (p_envelope->>'em_resposta_a')::uuid; exception when others then
      raise exception 'DFP: ESQUEMA_INVALIDO: em_resposta_a' using errcode = '22023';
    end;
    if exists (select 1 from public.dfp_eventos_saida e where e.evento_uuid = v_resp and e.conector_id <> c.id) then
      raise exception 'DFP: em_resposta_a é evento de outro conector' using errcode = '42501';
    end if;
  end if;
  v_sha := encode(sha256(convert_to(p_envelope::text, 'UTF8')), 'hex');
  insert into public.dfp_eventos_entrada (tenant_id, conector_id, evento_uuid, em_resposta_a, evento_tipo, entidade_id, versao_externa, payload, payload_sha256)
  values (c.tenant_id, c.id, v_uuid, v_resp, v_ev, v_doc, v_vext, p_envelope, v_sha)
  on conflict (conector_id, evento_uuid) do nothing
  returning id into v_id;
  if v_id is null then
    select * into x from public.dfp_eventos_entrada k where k.conector_id = c.id and k.evento_uuid = v_uuid;
    return jsonb_strip_nulls(jsonb_build_object('resultado', 'IGNORADO_DUPLICADO', 'entrada_id', x.id, 'resultado_original', x.resultado,
      'payload_divergente', case when x.payload_sha256 <> v_sha then true end));
  end if;
  return app.integracao_processar_entrada(v_id, 'integracao');
end $$;

-- PDF para o executor do SEI (B10 + revisão da 2.14): só o arquivo que um sei.documento_registrar DESTE conector, em andamento,
-- manda incluir — mesmo documento, mesmo papel (ATO ou COMPROVANTE_CIENCIA). Não sai:
--   · para o conector do e-Cidade (lista fechada L-01/L-08: o tributário nunca recebe o ato nem o comprovante de ciência);
--   · por causa de andamento, verificação, envio ou conclusão do processo (não levam arquivo);
--   · com o evento INCERTO, concluído, rejeitado ou ainda na fila (o reenvio da chefia gera nova entrega, que libera de novo).
-- "Em andamento" = RESERVADO (pull) ou ENTREGUE (ack antes de gravar); no PUSH também ENVIANDO (o middleware busca o PDF
-- enquanto atende o webhook).
create or replace function public.dfp_srv_integracao_pdf(p_conector text, p_documento_id text, p_papel text default 'ATO') returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare c public.dfp_conectores; d public.dfp_documentos; v_cc public.dfp_ciencia_comprovantes; v_papel text := upper(btrim(coalesce(p_papel, 'ATO')));
begin
  select * into c from public.dfp_conectores k where k.id = p_conector;
  if c.id is null or not c.ativo or c.sistema not in ('ECIDADE', 'SEI') then raise exception 'DFP: conector inexistente ou inativo' using errcode = '42501'; end if;
  if c.sistema <> 'SEI' then
    raise exception 'DFP: PDF disponível só para o conector do SEI (o sistema tributário não recebe o ato nem o comprovante)' using errcode = '42501';
  end if;
  if v_papel not in ('ATO', 'COMPROVANTE_CIENCIA') then
    raise exception 'DFP: papel do arquivo inválido (ATO ou COMPROVANTE_CIENCIA)' using errcode = '22023';
  end if;
  select * into d from public.dfp_documentos x where x.id = p_documento_id and x.tenant_id = c.tenant_id;
  if d.id is null or not exists (
       select 1 from public.dfp_eventos_saida e
        where e.conector_id = c.id and e.entidade_id = d.id and e.evento_tipo = 'sei.documento_registrar'
          and (e.status in ('RESERVADO', 'ENTREGUE') or (c.modo = 'PUSH' and e.status = 'ENVIANDO'))
          and jsonb_typeof(e.payload->'arquivo') = 'object'
          and upper(coalesce(e.payload->'arquivo'->>'papel', 'ATO')) = v_papel) then
    raise exception 'DFP: PDF disponível só para documento com envio de arquivo (sei.documento_registrar) deste conector em andamento' using errcode = '42501';
  end if;
  if v_papel = 'COMPROVANTE_CIENCIA' then
    select * into v_cc from public.dfp_ciencia_comprovantes k where k.documento_id = d.id order by k.gerado_em desc limit 1;
    if v_cc.ciencia_id is null then raise exception 'DFP: documento sem comprovante de ciência' using errcode = '22023'; end if;
    return jsonb_build_object('bucket', 'dfp-documentos', 'path', v_cc.path, 'sha256', v_cc.sha256,
      'nome', regexp_replace(v_cc.numero, '[^A-Za-z0-9._-]', '-', 'g') || '.pdf', 'assinado', false, 'papel', 'COMPROVANTE_CIENCIA');
  end if;
  if coalesce(d.pdf_assinado_path, d.pdf_path, '') = '' then raise exception 'DFP: documento sem PDF' using errcode = '22023'; end if;
  return jsonb_build_object('bucket', 'dfp-documentos', 'path', coalesce(d.pdf_assinado_path, d.pdf_path),
    'sha256', case when d.pdf_assinado_path is not null then d.hash_pdf_assinado_sha256 else d.hash_pdf_sha256 end,
    'nome', regexp_replace(d.numero_doc, '[^A-Za-z0-9._-]', '-', 'g') || '.pdf', 'assinado', d.pdf_assinado_path is not null, 'papel', 'ATO');
end $$;

-- diagnóstico recebido fora do envelope (compatibilidade da síntese)
create or replace function public.dfp_srv_integracao_diagnostico(p_conector text, p_resultado jsonb) returns void
language plpgsql security definer set search_path = ''
as $$
declare c public.dfp_conectores;
begin
  select * into c from public.dfp_conectores k where k.id = p_conector;
  if c.id is null or c.sistema not in ('ECIDADE', 'SEI') then raise exception 'DFP: conector inexistente' using errcode = '42501'; end if;
  perform app.integracao_registrar_diagnostico(c, p_resultado, null);
end $$;

-- envelope v2 de um evento (push v2 do despachar-webhooks)
create or replace function public.dfp_srv_integracao_envelope(p_evento_id bigint) returns jsonb
language sql stable security definer set search_path = ''
as $$ select app.integracao_envelope(e) from public.dfp_eventos_saida e where e.id = p_evento_id $$;

-- chave de acesso do SEI (IdentificacaoServico) para o sei-direto: só conector SEI DIRETO ativo
create or replace function public.dfp_srv_sei_chave(p_conector text) returns text
language plpgsql stable security definer set search_path = ''
as $$
declare c public.dfp_conectores;
begin
  select * into c from public.dfp_conectores k where k.id = p_conector;
  if c.id is null or c.sistema <> 'SEI' or c.modo <> 'DIRETO' or not c.ativo then
    raise exception 'DFP: chave do SEI só para conector SEI ativo no modo direto' using errcode = '42501';
  end if;
  return app.sei_chave(c.id);
end $$;

-- pausa pelo serviço (push 401/403; SEI acesso negado no sei-direto)
create or replace function public.dfp_srv_conector_pausar(p_conector text, p_motivo text) returns jsonb
language plpgsql security definer set search_path = ''
as $$ begin
  if not exists (select 1 from public.dfp_conectores k where k.id = p_conector) then raise exception 'DFP: conector inexistente' using errcode = '42501'; end if;
  perform app.integracao_pausar(p_conector, p_motivo, 'servico', true);
  return jsonb_build_object('pausado', true);
end $$;

-- desvio de relógio medido pela Edge Function (pedido com HMAC válido e carimbo fora da janela) — E18
create or replace function public.dfp_srv_integracao_relogio(p_conector text, p_desvio_s integer) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare c public.dfp_conectores;
begin
  select * into c from public.dfp_conectores k where k.id = p_conector;
  if c.id is null or p_desvio_s is null then raise exception 'DFP: conector inexistente ou desvio ausente' using errcode = '22023'; end if;
  update public.dfp_conectores set desvio_relogio_s = p_desvio_s, desvio_medido_em = now() where id = c.id;
  if abs(p_desvio_s) > 120 then
    perform app.integracao_pendencia_abrir(c.tenant_id, 'RELOGIO_DESSINCRONIZADO',
      'Relógio do servidor do agente com desvio de ' || p_desvio_s || ' s (limite da assinatura: ±' || app.cfg_int(c.config, 'janela_assinatura_s', 300, 60, 600) || ' s)',
      c.id, null, null, 'RELOGIO', jsonb_build_object('desvio_relogio_s', p_desvio_s));
  else
    perform app.integracao_pendencia_resolver(c.tenant_id, 'RELOGIO_DESSINCRONIZADO', c.id, null, 'integracao', jsonb_build_object('desvio_relogio_s', p_desvio_s));
  end if;
  return jsonb_build_object('desvio_relogio_s', p_desvio_s, 'agora', now());
end $$;

-- rotina (pg_cron a cada 15 min): nonces, reservas presas, ENTREGUE vencido (E11), cobrança (B) e SEI (C), DEAD_LETTER → pendência,
-- conector sem contato, expurgo LGPD (L-02). Cada etapa dos ganchos roda isolada: uma falha não desfaz o resto.
create or replace function public.dfp_srv_integracao_rotina() returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v jsonb := '{}'::jsonb; n integer; r record; v_erros jsonb := '[]'::jsonb; v_h jsonb; v_nome text; v_txt text; v_lote integer := 5000;
begin
  if not pg_try_advisory_xact_lock(hashtext('dfp:integracao:rotina')) then return jsonb_build_object('ocupado', true); end if;
  -- 1. nonces vencidos
  delete from public.dfp_integracao_nonces x using public.dfp_conectores c
   where c.id = x.conector_id and x.visto_em < now() - make_interval(secs => greatest(600, 2 * app.cfg_int(c.config, 'janela_assinatura_s', 300, 60, 600)));
  get diagnostics n = row_count; v := v || jsonb_build_object('nonces_apagados', n);
  -- 2. reservas do pull sem ack (10 min) e envios do push interrompidos (5 min)
  update public.dfp_eventos_saida e set status = 'PENDENTE', reservado_em = null, atualizado_em = now(),
         ultimo_erro = 'reserva expirada: o agente não confirmou em 10 min'
   where e.status = 'RESERVADO' and e.reservado_em < now() - interval '10 minutes';
  get diagnostics n = row_count; v := v || jsonb_build_object('reservas_devolvidas', n);
  update public.dfp_eventos_saida e set status = 'PENDENTE', reservado_em = null, atualizado_em = now(),
         ultimo_erro = coalesce(e.ultimo_erro, 'envio interrompido — reenfileirado')
   where e.status = 'ENVIANDO' and coalesce(e.reservado_em, e.atualizado_em) < now() - interval '5 minutes';
  -- 3. E11: ENTREGUE sem retorno além do prazo — e-Cidade volta à fila (idempotente pela chave); SEI vira INCERTO
  n := 0;
  for r in select e.id, e.tenant_id, e.conector_id, e.entidade_id, e.evento_tipo, c.sistema,
                  app.cfg_int(c.config, 'entregue_max_horas', 26, 1, 168) as horas
             from public.dfp_eventos_saida e join public.dfp_conectores c on c.id = e.conector_id
            where e.status = 'ENTREGUE' and e.entregue_em < now() - make_interval(hours => app.cfg_int(c.config, 'entregue_max_horas', 26, 1, 168))
            for update of e skip locked loop
    if r.sistema = 'SEI' then
      update public.dfp_eventos_saida set status = 'INCERTO', atualizado_em = now(),
             ultimo_erro = 'sem retorno do agente em ' || r.horas || ' h: operação do SEI incerta (não é repetida sozinha)' where id = r.id;
      -- DEFEITO-J-1: o mesmo texto e detalhe do retorno sei.operacao_incerta (com o marcador do processo para a chefia procurar no SEI)
      perform app.integracao_pendencia_sei_incerta(x, 'rotina', jsonb_build_object('sem_retorno_horas', r.horas))
         from public.dfp_eventos_saida x where x.id = r.id;
    else
      update public.dfp_eventos_saida set status = 'PENDENTE', entregue_em = null, reservado_em = null, atualizado_em = now(), proxima_tentativa_em = now(),
             ultimo_erro = 'sem retorno do agente em ' || r.horas || ' h: reentregue (o e-Cidade é idempotente pela chave)' where id = r.id;
    end if;
    n := n + 1;
  end loop;
  v := v || jsonb_build_object('entregues_vencidos', n);
  -- 4. ganchos da cobrança (B) e do SEI (C)
  foreach v_nome in array array['cobranca_rotina', 'sei_rotina'] loop
    if to_regprocedure('app.' || v_nome || '(text)') is not null then
      begin
        execute format('select app.%I(null::text)::text', v_nome) into v_txt;   -- jsonb ou void: o texto basta para o resumo
        begin v_h := v_txt::jsonb; exception when others then v_h := to_jsonb(left(coalesce(v_txt, ''), 500)); end;
        v := v || jsonb_build_object(v_nome, coalesce(v_h, '"ok"'::jsonb));
      exception when others then
        v_erros := v_erros || jsonb_build_array(jsonb_build_object('etapa', v_nome, 'erro', left(sqlerrm, 300)));
        raise warning 'DFP integração: % falhou: %', v_nome, sqlerrm;
      end;
    end if;
  end loop;
  -- 5. DEAD_LETTER sem pendência (inclusive os do push) — nunca reabre a de um evento já tratado
  n := 0;
  for r in select e.id, e.tenant_id, e.conector_id, e.entidade_id, e.evento_tipo, e.ultimo_erro
             from public.dfp_eventos_saida e
            where e.status = 'DEAD_LETTER' and e.atualizado_em > now() - interval '30 days'
              and not exists (select 1 from public.dfp_integracao_pendencias p
                               where p.tenant_id = e.tenant_id and p.tipo = 'DEAD_LETTER'
                                 and (p.evento_saida_id = e.id or p.detalhe->'eventos' @> to_jsonb(e.id)))
            limit 500 loop
    perform app.integracao_pendencia_abrir(r.tenant_id, 'DEAD_LETTER',
      upper(left(app.integracao_evento_rotulo(r.evento_tipo), 1)) || substr(app.integracao_evento_rotulo(r.evento_tipo), 2)
        || coalesce(' do ' || (select d.numero_doc from public.dfp_documentos d where d.id = r.entidade_id and d.tenant_id = r.tenant_id), '')
        || ': não foi entregue ao sistema do município depois de várias tentativas. Confira o sistema de destino e use Reenviar',
      r.conector_id, r.entidade_id, r.id, null,
      jsonb_strip_nulls(jsonb_build_object('evento', r.evento_tipo, 'tecnico', left(coalesce(r.ultimo_erro, 'tentativas esgotadas'), 500))));
    n := n + 1;
  end loop;
  v := v || jsonb_build_object('dead_letter_pendencias', n);
  -- 6. agente/direto sem contato
  n := 0;
  for r in select c.id, c.tenant_id, c.ultimo_contato_em, app.cfg_int(c.config, 'sem_contato_horas', 2, 1, 72) as horas
             from public.dfp_conectores c
            where c.ativo and c.modo in ('PULL', 'DIRETO') and c.sistema in ('ECIDADE', 'SEI')
              and coalesce(c.ultimo_contato_em, c.updated_at) < now() - make_interval(hours => app.cfg_int(c.config, 'sem_contato_horas', 2, 1, 72)) loop
    perform app.integracao_pendencia_abrir(r.tenant_id, 'CONECTOR_SEM_CONTATO',
      'Sem contato do agente há mais de ' || r.horas || ' h' || coalesce(' (último: ' || app.iso_tz(r.ultimo_contato_em, r.tenant_id) || ')', ' (nunca conectou)'),
      r.id, null, null, null, jsonb_build_object('ultimo_contato_em', r.ultimo_contato_em));
    n := n + 1;
  end loop;
  v := v || jsonb_build_object('sem_contato', n);
  -- 7. expurgo LGPD (L-02): conteúdo apagado, hash, destino e resultado mantidos. Concluídos: retenção do município
  --    (cobranca.lgpd.outbox_retencao_dias, padrão 30); falhas guardadas para reenvio: 3× a retenção.
  with alvo as (
    select e.id from public.dfp_eventos_saida e join public.tenants t on t.slug = e.tenant_id
     where e.expurgado_em is null and e.payload <> '{"expurgado": true}'::jsonb
       and ((e.status in ('CONCLUIDO', 'SUCESSO', 'DESCARTADO')
             and coalesce(e.concluido_em, e.atualizado_em) < now() - make_interval(days => app.cfg_int(t.settings->'cobranca'->'lgpd', 'outbox_retencao_dias', 30, 7, 3650)))
         or (e.status in ('REJEITADO', 'DEAD_LETTER')
             and e.atualizado_em < now() - make_interval(days => 3 * app.cfg_int(t.settings->'cobranca'->'lgpd', 'outbox_retencao_dias', 30, 7, 3650))))
     limit v_lote)
  update public.dfp_eventos_saida e set payload = '{"expurgado": true}'::jsonb, expurgado_em = now() from alvo where e.id = alvo.id;
  get diagnostics n = row_count; v := v || jsonb_build_object('saida_expurgados', n);
  perform set_config('dfp.integracao_expurgo', '1', true);
  with alvo as (
    select x.id from public.dfp_eventos_entrada x join public.tenants t on t.slug = x.tenant_id
     where x.expurgado_em is null and x.processado_em is not null
       and x.processado_em < now() - make_interval(days => app.cfg_int(t.settings->'cobranca'->'lgpd', 'outbox_retencao_dias', 30, 7, 3650))
     limit v_lote)
  update public.dfp_eventos_entrada x set payload = '{"expurgado": true}'::jsonb, expurgado_em = now() from alvo where x.id = alvo.id;
  get diagnostics n = row_count; v := v || jsonb_build_object('entrada_expurgados', n);
  perform set_config('dfp.integracao_expurgo', '', true);
  return v || jsonb_build_object('erros', v_erros, 'executado_em', now());
end $$;

-- ---------------------------------------------------------------------------------------------- 12. RPCs do app
-- conector do município da sessão, com o papel exigido e o módulo do sistema
create or replace function app.integracao_conector_do_admin(p_me public.dfp_servidores, p_conector text, p_chefia boolean default false)
returns public.dfp_conectores language plpgsql stable security definer set search_path = ''
as $$
declare c public.dfp_conectores;
begin
  if p_chefia then
    if p_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: restrito à chefia' using errcode = '42501'; end if;
  elsif p_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501';
  end if;
  select * into c from public.dfp_conectores k where k.id = p_conector and k.tenant_id = p_me.tenant_id;
  if c.id is null then raise exception 'DFP: conector não encontrado' using errcode = '42501'; end if;
  if c.sistema <> 'GENERICO' then perform app.exigir_modulo(p_me.tenant_id, app.integracao_modulo(c.sistema), app.integracao_modulo_nome(c.sistema)); end if;
  return c;
end $$;

-- v2 (B2, B15, B1): sistema, modo e config; eventos só para o genérico; chaves controladas pelo sistema preservadas;
-- ativação e lançamento real com as travas (módulo, segredo, homologação, lei dos encargos, diagnóstico, contrato do WSDL)
create or replace function public.dfp_admin_salvar_conector(p jsonb, p_segredo text default null)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor();
        v_id text := coalesce(nullif(btrim(p->>'id'), ''), 'con_' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 12));
        v_old public.dfp_conectores; v_new public.dfp_conectores; v_tipo text; v_sis text; v_modo text; v_url text; v_cfg jsonb; v_ev text[];
        v_ativo boolean; v_err text[]; v_bloq text[]; v_avisos text[] := '{}'; v_metodo text; v_nome text; v_bool text; v_min integer;
begin
  if v_me.role <> 'admin' then raise exception 'DFP: apenas administradores' using errcode = '42501'; end if;
  if p is null or jsonb_typeof(p) <> 'object' then raise exception 'DFP: dados do conector inválidos' using errcode = '22023'; end if;
  if v_id !~ '^[A-Za-z0-9_-]{3,64}$' then raise exception 'DFP: identificador do conector inválido' using errcode = '22023'; end if;
  select * into v_old from public.dfp_conectores k where k.id = v_id for update;
  if v_old.id is not null and v_old.tenant_id <> v_me.tenant_id then raise exception 'DFP: conector de outro município' using errcode = '42501'; end if;
  v_tipo := coalesce(nullif(btrim(p->>'tipo'), ''), v_old.tipo);
  v_sis := upper(coalesce(nullif(btrim(p->>'sistema'), ''), v_old.sistema,
                          case when upper(btrim(coalesce(v_tipo, ''))) in ('SEI', 'PROCESSO_SEI') then 'SEI' else 'GENERICO' end));
  if v_sis not in ('GENERICO', 'ECIDADE', 'SEI') then raise exception 'DFP: sistema inválido (GENERICO, ECIDADE ou SEI)' using errcode = '22023'; end if;
  if v_old.id is not null and v_old.sistema <> v_sis then
    raise exception 'DFP: o sistema do conector não muda depois de criado (crie outro conector)' using errcode = '22023';
  end if;
  if v_sis <> 'GENERICO' then perform app.exigir_modulo(v_me.tenant_id, app.integracao_modulo(v_sis), app.integracao_modulo_nome(v_sis)); end if;
  v_tipo := coalesce(v_tipo, case v_sis when 'GENERICO' then 'WEBHOOK_GENERICO' else v_sis end);
  if length(v_tipo) > 40 then raise exception 'DFP: tipo do conector longo demais' using errcode = '22023'; end if;
  v_nome := coalesce(nullif(btrim(p->>'nome'), ''), v_old.nome, 'Conector');
  if length(v_nome) > 120 then raise exception 'DFP: nome do conector longo demais' using errcode = '22023'; end if;
  -- sem modo informado: o atual; senão PUSH quando vier endpoint (tela da 2.13: middleware do município), PULL no e-Cidade, MANUAL no SEI
  v_modo := upper(coalesce(nullif(btrim(p->>'modo'), ''), v_old.modo,
                           case when v_sis = 'GENERICO' or nullif(btrim(p->>'endpoint_url'), '') is not null then 'PUSH'
                                when v_sis = 'ECIDADE' then 'PULL' else 'MANUAL' end));
  if not ((v_sis = 'GENERICO' and v_modo = 'PUSH') or (v_sis = 'ECIDADE' and v_modo in ('PULL', 'PUSH', 'MANUAL'))
          or (v_sis = 'SEI' and v_modo in ('PULL', 'PUSH', 'DIRETO', 'MANUAL'))) then
    raise exception 'DFP: modo % não serve ao sistema % (e-Cidade: PULL, PUSH ou MANUAL; SEI: PULL, DIRETO, MANUAL ou PUSH legado)', v_modo, v_sis using errcode = '22023';
  end if;
  v_url := case when p ? 'endpoint_url' then nullif(btrim(p->>'endpoint_url'), '') else v_old.endpoint_url end;
  if v_modo = 'PUSH' then
    if coalesce(v_url, '') !~ '^https://[^[:space:]]+$' then raise exception 'DFP: endpoint precisa ser HTTPS' using errcode = '22023'; end if;
  else v_url := null;
  end if;
  v_metodo := upper(coalesce(nullif(btrim(p->>'metodo'), ''), v_old.metodo, 'POST'));
  if v_metodo not in ('POST', 'PUT') then raise exception 'DFP: método HTTP inválido (POST ou PUT)' using errcode = '22023'; end if;
  -- B2: eventos só no genérico (os conectores de sistema recebem pela fila v2, independentemente de "eventos")
  if v_sis = 'GENERICO' then
    if p ? 'eventos' then
      if jsonb_typeof(p->'eventos') <> 'array' then raise exception 'DFP: eventos deve ser uma lista' using errcode = '22023'; end if;
      select coalesce(array_agg(distinct btrim(x)), '{}') into v_ev from jsonb_array_elements_text(p->'eventos') x where btrim(x) <> '';
    else v_ev := coalesce(v_old.eventos, array['documento.emitido']); end if;
    if cardinality(v_ev) = 0 or cardinality(v_ev) > 30
       or exists (select 1 from unnest(v_ev) x where x !~ '^([*]|[a-z][a-z0-9_]*([.]([a-z][a-z0-9_]*|[*]))*)$') then
      raise exception 'DFP: eventos inválidos (ex.: documento.*, documento.emitido, multa.definitiva)' using errcode = '22023';
    end if;
    v_cfg := '{}'::jsonb;
  else
    v_ev := '{}'::text[];
    v_cfg := case when p ? 'config' then p->'config' else coalesce(v_old.config, '{}'::jsonb) end;
    if v_cfg is null or jsonb_typeof(v_cfg) <> 'object' then raise exception 'DFP: config deve ser um objeto JSON' using errcode = '22023'; end if;
    -- chaves controladas pelo sistema (homologação, impressões digitais, contrato do WSDL) não vêm da tela
    v_cfg := v_cfg - 'homologado_em' - 'homologacao' - 'fingerprints_aprovados' - 'contrato_wsdl_sha256' - 'contrato_verificado_em';
    v_cfg := v_cfg || jsonb_strip_nulls(jsonb_build_object('homologado_em', v_old.config->'homologado_em', 'homologacao', v_old.config->'homologacao',
               'fingerprints_aprovados', v_old.config->'fingerprints_aprovados', 'contrato_wsdl_sha256', v_old.config->'contrato_wsdl_sha256',
               'contrato_verificado_em', v_old.config->'contrato_verificado_em'));
    if v_sis = 'SEI' and v_old.id is not null and ((v_old.config->>'url_ws') is distinct from (v_cfg->>'url_ws')
                                                   or (v_old.config->>'url_wsdl') is distinct from (v_cfg->>'url_wsdl')) then
      v_cfg := v_cfg - 'contrato_wsdl_sha256' - 'contrato_verificado_em' - 'homologado_em' - 'homologacao';
      v_avisos := v_avisos || 'instância do SEI alterada: refaça o Testar e descobrir (contrato do WSDL) e a homologação'::text;
    end if;
    if v_sis = 'ECIDADE' then   -- padrões seguros: simulação, débito no CGM do autuado (E4), não criar CGM sozinho (J3), sem contatos
      if not v_cfg ? 'dry_run' then v_cfg := v_cfg || '{"dry_run": true}'::jsonb; end if;
      if not v_cfg ? 'origem_preferida' then v_cfg := v_cfg || '{"origem_preferida": "CGM"}'::jsonb; end if;
      if jsonb_typeof(v_cfg->'cgm') is distinct from 'object' then v_cfg := v_cfg || '{"cgm": {}}'::jsonb; end if;
      v_cfg := jsonb_set(v_cfg, '{cgm}', '{"criar_se_ausente": false, "desempate": "MANUAL", "enviar_contatos": false}'::jsonb || (v_cfg->'cgm'));
    end if;
    v_err := app.validar_config_conector(v_sis, v_cfg, v_modo);
    if cardinality(v_err) > 0 then raise exception 'DFP: configuração inválida: %', array_to_string(v_err, '; ') using errcode = '22023'; end if;
    -- booleanos gravados como JSON booleano ("false" em texto viraria simulação silenciosa)
    for v_bool in select x from unnest(array['dry_run', 'lancamento_automatico', 'verificar_contribuinte_na_emissao', 'aceita_cnpj_alfanumerico',
                                             'interessado_com_documento', 'enviar_comprovante_ciencia', 'concluir_ao_encerrar', 'verificar_decisao_no_sei']) x loop
      if v_cfg ? v_bool and jsonb_typeof(v_cfg->v_bool) <> 'null' then
        v_cfg := jsonb_set(v_cfg, array[v_bool], to_jsonb(app.integracao_bool(v_cfg->v_bool, v_bool)));
      end if;
    end loop;
  end if;
  v_ativo := coalesce(app.integracao_bool(p->'ativo', 'ativo'), v_old.ativo, false);
  v_min := case when v_sis = 'GENERICO' then 24 else 32 end;
  if nullif(p_segredo, '') is not null and length(p_segredo) < v_min then
    raise exception 'DFP: o segredo HMAC deve ter ao menos % caracteres', v_min using errcode = '22023';
  end if;
  begin
    insert into public.dfp_conectores (id, tenant_id, tipo, nome, endpoint_url, metodo, eventos, ativo, sistema, modo, config)
    values (v_id, v_me.tenant_id, v_tipo, v_nome, v_url, v_metodo, v_ev, v_ativo, v_sis, v_modo, v_cfg)
    on conflict (id) do update set tipo = excluded.tipo, nome = excluded.nome, endpoint_url = excluded.endpoint_url, metodo = excluded.metodo,
       eventos = excluded.eventos, ativo = excluded.ativo, modo = excluded.modo, config = excluded.config, updated_at = now()
    returning * into v_new;
  exception when unique_violation then
    raise exception 'DFP: já existe outro conector ATIVO do sistema % no município: desative-o antes de ativar este', v_sis using errcode = '22023';
  end;
  if nullif(p_segredo, '') is not null then
    insert into public.dfp_conectores_segredos (conector_id, hmac_secret, rotacionado_em) values (v_id, p_segredo, now())
    on conflict (conector_id) do update set hmac_secret = excluded.hmac_secret, rotacionado_em = now(), atualizado_em = now();
  end if;
  if v_new.ativo then
    v_bloq := app.integracao_bloqueios_ativacao(v_new);
    if cardinality(v_bloq) > 0 then raise exception 'DFP: o conector não pode ser ativado: %', array_to_string(v_bloq, '; ') using errcode = '22023'; end if;
    if v_sis = 'ECIDADE' and v_modo <> 'MANUAL' and v_new.config->'dry_run' = 'false'::jsonb then   -- pedido explícito de lançamento real
      v_bloq := app.integracao_bloqueios_operacao(v_new.id);
      if cardinality(v_bloq) > 0 then
        raise exception 'DFP: o lançamento real (dry_run = false) ainda não pode ser ligado: %', array_to_string(v_bloq, '; ') using errcode = '22023';
      end if;
    end if;
  end if;
  perform app.auditar('CONECTOR_SALVO', 'conector', v_id, jsonb_build_object('sistema', v_sis, 'modo', v_modo, 'tipo', v_tipo,
    'endpoint', v_url, 'ativo', v_ativo, 'segredo_alterado', nullif(p_segredo, '') is not null, 'eventos', to_jsonb(v_ev), 'config', v_cfg,
    'novo', v_old.id is null), v_me.tenant_id);
  return jsonb_build_object('status', 'ok', 'id', v_id, 'sistema', v_sis, 'modo', v_modo, 'ativo', v_new.ativo,
    'tem_segredo', exists (select 1 from public.dfp_conectores_segredos s where s.conector_id = v_id and coalesce(s.hmac_secret, '') <> ''),
    'avisos', to_jsonb(v_avisos),
    'bloqueios_operacao', case when v_sis = 'GENERICO' then '[]'::jsonb else to_jsonb(app.integracao_bloqueios_operacao(v_id)) end);
end $$;

-- rotação do segredo HMAC: o novo é devolvido UMA vez; o anterior continua aceito por 24 h (o agente troca sem parar)
create or replace function public.dfp_admin_rotacionar_segredo(p_conector text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); c public.dfp_conectores; v_novo text; v_ate timestamptz;
begin
  c := app.integracao_conector_do_admin(v_me, p_conector);
  v_novo := encode(extensions.gen_random_bytes(32), 'hex');
  insert into public.dfp_conectores_segredos as s (conector_id, hmac_secret, rotacionado_em) values (c.id, v_novo, now())
  on conflict (conector_id) do update set
     hmac_secret_anterior = case when coalesce(s.hmac_secret, '') <> '' then s.hmac_secret end,
     anterior_expira_em = case when coalesce(s.hmac_secret, '') <> '' then now() + interval '24 hours' end,
     hmac_secret = excluded.hmac_secret, rotacionado_em = now(), atualizado_em = now()
  returning s.anterior_expira_em into v_ate;
  perform app.auditar('CONECTOR_SEGREDO_ROTACIONADO', 'conector', c.id, jsonb_build_object('anterior_valido_ate', v_ate), c.tenant_id);
  return jsonb_build_object('segredo', v_novo, 'anterior_valido_ate', v_ate,
    'aviso', 'Copie agora para o config.toml do agente: o segredo não é mostrado de novo.');
end $$;

-- chave de acesso do SEI (IdentificacaoServico, modo direto): no Vault quando houver; nunca devolvida ao app
create or replace function public.dfp_admin_salvar_chave_sei(p_conector text, p_chave text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); c public.dfp_conectores; s public.dfp_conectores_segredos; v_vid uuid;
        v_nome text; v_onde text;
begin
  c := app.integracao_conector_do_admin(v_me, p_conector);
  if c.sistema <> 'SEI' then raise exception 'DFP: chave de acesso só para conector do SEI' using errcode = '22023'; end if;
  if nullif(p_chave, '') is not null and (length(p_chave) not between 8 and 512 or p_chave !~ '^[[:print:]]+$' or p_chave ~ '[[:space:]]') then
    raise exception 'DFP: chave de acesso inválida' using errcode = '22023';
  end if;
  insert into public.dfp_conectores_segredos (conector_id) values (c.id) on conflict (conector_id) do nothing;
  select * into s from public.dfp_conectores_segredos k where k.conector_id = c.id for update;
  v_nome := 'dfp_sei_' || c.id;
  if nullif(p_chave, '') is null then
    if c.ativo and c.modo = 'DIRETO' then
      raise exception 'DFP: o conector ativo no modo direto depende da chave: grave a chave de acesso nova ou mude o modo antes de removê-la' using errcode = '22023';
    end if;
    if s.sei_chave_vault_id is not null and app.vault_disponivel() then
      execute 'delete from vault.secrets where id = $1' using s.sei_chave_vault_id;
    end if;
    update public.dfp_conectores_segredos set sei_chave_acesso = null, sei_chave_vault_id = null, atualizado_em = now() where conector_id = c.id;
    v_onde := 'removida';
  elsif app.vault_disponivel() then
    v_vid := s.sei_chave_vault_id;
    if v_vid is null then execute 'select id from vault.secrets where name = $1' into v_vid using v_nome; end if;
    if v_vid is not null then
      execute 'select vault.update_secret($1, $2)' using v_vid, p_chave;
    else
      execute 'select vault.create_secret($1, $2, $3)' into v_vid using p_chave, v_nome, 'Chave de acesso do SEI (IdentificacaoServico) — DFP Campo';
    end if;
    update public.dfp_conectores_segredos set sei_chave_vault_id = v_vid, sei_chave_acesso = null, atualizado_em = now() where conector_id = c.id;
    v_onde := 'vault';
  else
    update public.dfp_conectores_segredos set sei_chave_acesso = p_chave, sei_chave_vault_id = null, atualizado_em = now() where conector_id = c.id;
    v_onde := 'banco';
  end if;
  perform app.auditar('CONECTOR_CHAVE_SEI_ALTERADA', 'conector', c.id, jsonb_build_object('armazenamento', v_onde), c.tenant_id);
  return jsonb_build_object('status', 'ok', 'armazenamento', v_onde);
end $$;

-- painel de erros e acompanhamento (admin/chefia): conectores, fila, problemas (sem payload), pendências, diagnóstico e reconciliação
create or replace function public.dfp_admin_integracao_painel(p_conector text default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v_sis text[];
begin
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: painel da integração restrito à chefia' using errcode = '42501'; end if;
  select coalesce(array_agg(s), '{}') into v_sis from unnest(array['GENERICO', 'ECIDADE', 'SEI']) s where app.integracao_tem_modulo(v_me.tenant_id, s);
  if cardinality(v_sis) = 0 then raise exception 'DFP: módulo de integração não incluído no plano do município' using errcode = '42501'; end if;
  if p_conector is not null and not exists (select 1 from public.dfp_conectores c where c.id = p_conector and c.tenant_id = v_me.tenant_id and c.sistema = any (v_sis)) then
    raise exception 'DFP: conector não encontrado' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'conectores', coalesce((select jsonb_agg(jsonb_build_object(
        'id', c.id, 'nome', c.nome, 'tipo', c.tipo, 'sistema', c.sistema, 'modo', c.modo, 'ativo', c.ativo, 'versao_contrato', c.versao_contrato,
        'pausado_motivo', c.pausado_motivo, 'pausado_em', c.pausado_em, 'ultimo_contato_em', c.ultimo_contato_em,
        'sem_contato_min', case when c.ultimo_contato_em is not null then floor(extract(epoch from now() - c.ultimo_contato_em) / 60)::integer end,
        'desvio_relogio_s', c.desvio_relogio_s, 'config', c.config,
        'dry_run', case when c.sistema = 'ECIDADE' then app.integracao_dry_run(c) end,
        'homologado_em', c.config->>'homologado_em',
        'tem_segredo', exists (select 1 from public.dfp_conectores_segredos s where s.conector_id = c.id and coalesce(s.hmac_secret, '') <> ''),
        'segredo_anterior_ate', (select s.anterior_expira_em from public.dfp_conectores_segredos s where s.conector_id = c.id and s.anterior_expira_em > now()),
        'tem_chave_sei', exists (select 1 from public.dfp_conectores_segredos s where s.conector_id = c.id
                                  and (s.sei_chave_vault_id is not null or coalesce(s.sei_chave_acesso, '') <> '')),
        'bloqueios_ativacao', case when c.sistema = 'GENERICO' then '[]'::jsonb else to_jsonb(app.integracao_bloqueios_ativacao(c)) end,
        'bloqueios_operacao', case when c.sistema = 'GENERICO' then '[]'::jsonb else to_jsonb(app.integracao_bloqueios_operacao(c.id)) end,
        'fila', coalesce((select jsonb_object_agg(q.status, q.n) from (select e.status, count(*) as n from public.dfp_eventos_saida e
                          where e.conector_id = c.id group by e.status) q), '{}'::jsonb),
        'pendentes_atrasados', (select count(*) from public.dfp_eventos_saida e where e.conector_id = c.id and e.status = 'PENDENTE'
                                and e.criado_em < now() - interval '1 hour'),
        'ultimo_diagnostico', (select jsonb_build_object('id', d.id, 'recebido_em', d.recebido_em, 'ok', d.ok, 'versao_pacote', d.versao_pacote,
                                  'desvio_relogio_s', d.desvio_relogio_s, 'falhas', to_jsonb(d.falhas))
                                 from public.dfp_integracao_diagnosticos d where d.conector_id = c.id order by d.id desc limit 1),
        'ultima_reconciliacao', (select jsonb_build_object('id', r.id, 'data_referencia', r.data_referencia, 'concluido_em', r.concluido_em,
                                   'total', r.total, 'divergentes', r.divergentes)
                                  from public.dfp_integracao_reconciliacoes r where r.conector_id = c.id order by r.id desc limit 1))
      order by c.sistema, c.nome)
      from public.dfp_conectores c where c.tenant_id = v_me.tenant_id and c.sistema = any (v_sis) and (p_conector is null or c.id = p_conector)), '[]'::jsonb),
    'problemas', coalesce((select jsonb_agg(x.j order by x.atualizado_em desc) from (
        select e.atualizado_em, jsonb_build_object('id', e.id, 'evento_uuid', e.evento_uuid, 'evento', e.evento_tipo, 'conector_id', e.conector_id,
          'rotulo', app.integracao_evento_rotulo(e.evento_tipo), 'mensagem', app.integracao_problema_mensagem(e, c.sistema),
          'sistema', c.sistema, 'documento_id', e.entidade_id, 'numero', d.numero_doc, 'status', e.status, 'tentativas', e.tentativas, 'entregas', e.entregas,
          'ultimo_erro', e.ultimo_erro, 'codigo', e.resposta->>'codigo', 'definitivo', e.resposta->'definitivo', 'criado_em', e.criado_em,
          'atualizado_em', e.atualizado_em, 'expurgado', e.expurgado_em is not null, 'acoes', app.integracao_acoes_evento(e)) as j
          from public.dfp_eventos_saida e join public.dfp_conectores c on c.id = e.conector_id
          left join public.dfp_documentos d on d.id = e.entidade_id and d.tenant_id = e.tenant_id
         where e.tenant_id = v_me.tenant_id and c.sistema = any (v_sis) and e.status in ('DEAD_LETTER', 'REJEITADO', 'INCERTO')
           and (p_conector is null or e.conector_id = p_conector)
         order by e.atualizado_em desc limit 200) x), '[]'::jsonb),
    'pendencias', coalesce((select jsonb_agg(x.j order by x.criada_em desc) from (
        select p.criada_em, jsonb_build_object('id', p.id, 'tipo', p.tipo, 'titulo', t.titulo, 'orientacao', t.orientacao, 'acoes', to_jsonb(t.acoes),
          'sistema', coalesce(p.sistema, t.sistema), 'conector_id', p.conector_id, 'documento_id', p.documento_id, 'numero', d.numero_doc,
          'evento_saida_id', p.evento_saida_id, 'codigo', p.codigo, 'mensagem', p.mensagem, 'detalhe', p.detalhe, 'ocorrencias', p.ocorrencias,
          'criada_em', p.criada_em, 'atualizado_em', p.atualizado_em) as j
          from public.dfp_integracao_pendencias p join public.dfp_integracao_pendencia_tipos t on t.tipo = p.tipo
          left join public.dfp_documentos d on d.id = p.documento_id and d.tenant_id = p.tenant_id
         where p.tenant_id = v_me.tenant_id and p.status = 'ABERTA' and (p.sistema is null or p.sistema = any (v_sis))
           and (p_conector is null or p.conector_id = p_conector)
         order by p.criada_em desc limit 300) x), '[]'::jsonb),
    'retornos_nao_aplicados', coalesce((select jsonb_agg(x.j order by x.id desc) from (
        select r.id, jsonb_build_object('id', r.id, 'evento', r.evento_tipo, 'conector_id', r.conector_id, 'documento_id', r.entidade_id, 'numero', d.numero_doc,
          'recebido_em', r.recebido_em, 'resultado', r.resultado, 'erro', r.erro, 'reaplicacoes', r.reaplicacoes,
          'pode_reaplicar', r.expurgado_em is null) as j
          from public.dfp_eventos_entrada r join public.dfp_conectores c on c.id = r.conector_id
          left join public.dfp_documentos d on d.id = r.entidade_id and d.tenant_id = r.tenant_id
         where r.tenant_id = v_me.tenant_id and r.resultado in ('REJEITADO', 'PENDENCIA') and c.sistema = any (v_sis)
           and (p_conector is null or r.conector_id = p_conector)
         order by r.id desc limit 100) x), '[]'::jsonb),
    'totais', jsonb_build_object(
      'pendencias_abertas', (select count(*) from public.dfp_integracao_pendencias p where p.tenant_id = v_me.tenant_id and p.status = 'ABERTA'
                              and (p.sistema is null or p.sistema = any (v_sis)) and (p_conector is null or p.conector_id = p_conector)),
      'problemas', (select count(*) from public.dfp_eventos_saida e join public.dfp_conectores c on c.id = e.conector_id
                     where e.tenant_id = v_me.tenant_id and c.sistema = any (v_sis) and e.status in ('DEAD_LETTER', 'REJEITADO', 'INCERTO')
                       and (p_conector is null or e.conector_id = p_conector))),
    'pode_administrar', v_me.role = 'admin', 'gerado_em', now());
end $$;

-- reprocessar: DEAD_LETTER (mesmo evento_uuid: o agente devolve o resultado guardado, sem duplicar), REJEITADO não definitivo
-- e INCERTO depois de 1 h (novo evento_uuid, mesma chave). Recusa definitiva de evento regerável → Regerar (E17).
create or replace function public.dfp_admin_reprocessar_evento(p_id bigint) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); e public.dfp_eventos_saida; c public.dfp_conectores; a jsonb; v_uuid uuid;
begin
  select * into e from public.dfp_eventos_saida x where x.id = p_id and x.tenant_id = v_me.tenant_id for update;
  if e.id is null then raise exception 'DFP: evento não encontrado' using errcode = '42501'; end if;
  c := app.integracao_conector_do_admin(v_me, e.conector_id);
  a := app.integracao_acoes_evento(e);
  if not coalesce((a->>'reprocessar')::boolean, false) then
    raise exception 'DFP: o evento não pode ser reenviado assim (%): %', e.status, coalesce(a->>'motivo', 'só DEAD_LETTER, REJEITADO ou INCERTO') using errcode = '22023';
  end if;
  v_uuid := case when e.status = 'DEAD_LETTER' then e.evento_uuid else gen_random_uuid() end;
  update public.dfp_eventos_saida set status = 'PENDENTE', entregas = 0, tentativas = 0, proxima_tentativa_em = now(), reservado_em = null,
         entregue_em = null, concluido_em = null, evento_uuid = v_uuid, ultimo_erro = 'reenviado por ' || v_me.nome, atualizado_em = now(),
         resposta = coalesce(resposta, '{}'::jsonb) || jsonb_build_object('reprocessado_em', now(), 'uuid_anterior', e.evento_uuid)
   where id = e.id;
  perform app.integracao_pendencias_evento_fechar(e.id, 'RESOLVIDA', v_me.id, jsonb_build_object('acao', 'REENVIAR'));
  perform app.auditar('INTEGRACAO_EVENTO_REPROCESSADO', case when e.entidade_id is null then 'conector' else 'documento' end, coalesce(e.entidade_id, c.id),
    jsonb_build_object('evento_id', e.id, 'evento', e.evento_tipo, 'status_anterior', e.status, 'uuid_anterior', e.evento_uuid, 'uuid', v_uuid), c.tenant_id);
  return jsonb_build_object('status', 'PENDENTE', 'evento_uuid', v_uuid);
end $$;

-- E17: "Regerar e reenviar" — remonta o snapshot atual pelo gancho do sistema (B: auto.definitivo, cancelamento, contribuinte;
-- C: sei.documento_registrar), grava o novo payload/hash, novo evento_uuid com a MESMA chave. Só depois de recusa (nada gravado
-- no destino) ou DEAD_LETTER.
create or replace function public.dfp_admin_regerar_evento(p_id bigint) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); e public.dfp_eventos_saida; c public.dfp_conectores; a jsonb; v_novo jsonb;
        v_uuid uuid := gen_random_uuid(); v_sha_ant text;
begin
  select * into e from public.dfp_eventos_saida x where x.id = p_id and x.tenant_id = v_me.tenant_id for update;
  if e.id is null then raise exception 'DFP: evento não encontrado' using errcode = '42501'; end if;
  c := app.integracao_conector_do_admin(v_me, e.conector_id);
  a := app.integracao_acoes_evento(e);
  if not coalesce((a->>'regerar')::boolean, false) then
    raise exception 'DFP: o evento não pode ser regerado (só recusado ou não entregue, de tipo regerável, com a migração do sistema instalada)' using errcode = '22023';
  end if;
  execute format('select app.%I($1)', 'integracao_regerar_payload_' || lower(c.sistema)) into v_novo using e;
  if v_novo is null or jsonb_typeof(v_novo) <> 'object' then raise exception 'DFP: não foi possível remontar os dados do evento' using errcode = '22023'; end if;
  if octet_length(v_novo::text) > 61440 then raise exception 'DFP: dados regerados acima de 60 KB' using errcode = '22023'; end if;
  v_sha_ant := e.payload_sha256;
  update public.dfp_eventos_saida set payload = v_novo, expurgado_em = null, evento_uuid = v_uuid, status = 'PENDENTE', entregas = 0, tentativas = 0,
         proxima_tentativa_em = now(), reservado_em = null, entregue_em = null, concluido_em = null, regerado_em = now(), atualizado_em = now(),
         ultimo_erro = 'regerado por ' || v_me.nome,
         resposta = coalesce(resposta, '{}'::jsonb) || jsonb_build_object('regerado_em', now(), 'uuid_anterior', e.evento_uuid, 'sha256_anterior', v_sha_ant)
   where id = e.id;
  perform app.integracao_pendencias_evento_fechar(e.id, 'RESOLVIDA', v_me.id, jsonb_build_object('acao', 'REGERAR'));
  perform app.auditar('PAYLOAD_REGERADO', case when e.entidade_id is null then 'conector' else 'documento' end, coalesce(e.entidade_id, c.id),
    jsonb_build_object('evento_id', e.id, 'evento', e.evento_tipo, 'chave', e.chave_idempotencia, 'uuid_anterior', e.evento_uuid, 'uuid', v_uuid,
      'sha256_anterior', v_sha_ant, 'sha256', (select x.payload_sha256 from public.dfp_eventos_saida x where x.id = e.id)), c.tenant_id);
  return jsonb_build_object('status', 'PENDENTE', 'evento_uuid', v_uuid,
    'payload_sha256', (select x.payload_sha256 from public.dfp_eventos_saida x where x.id = e.id));
end $$;

create or replace function public.dfp_admin_descartar_evento(p_id bigint, p_motivo text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); e public.dfp_eventos_saida; c public.dfp_conectores;
begin
  select * into e from public.dfp_eventos_saida x where x.id = p_id and x.tenant_id = v_me.tenant_id for update;
  if e.id is null then raise exception 'DFP: evento não encontrado' using errcode = '42501'; end if;
  c := app.integracao_conector_do_admin(v_me, e.conector_id);
  if e.status not in ('DEAD_LETTER', 'REJEITADO', 'INCERTO') then
    raise exception 'DFP: só se descarta evento não entregue, recusado ou incerto (situação: %)', e.status using errcode = '22023';
  end if;
  if length(btrim(coalesce(p_motivo, ''))) < 10 then raise exception 'DFP: informe o motivo do descarte (mínimo 10 caracteres)' using errcode = '22023'; end if;
  update public.dfp_eventos_saida set status = 'DESCARTADO', concluido_em = now(), reservado_em = null, atualizado_em = now(),
         ultimo_erro = left('descartado por ' || v_me.nome || ': ' || btrim(p_motivo), 500) where id = e.id;
  perform app.integracao_pendencias_evento_fechar(e.id, 'DESCARTADA', v_me.id, jsonb_build_object('acao', 'DESCARTAR_EVENTO', 'motivo', left(btrim(p_motivo), 500)));
  if c.sistema in ('ECIDADE', 'SEI') and to_regprocedure('app.integracao_evento_descartado_' || lower(c.sistema) || '(public.dfp_eventos_saida,text)') is not null then
    execute format('select app.%I($1, $2)', 'integracao_evento_descartado_' || lower(c.sistema)) using e, btrim(p_motivo);
  end if;
  perform app.auditar('INTEGRACAO_EVENTO_DESCARTADO', case when e.entidade_id is null then 'conector' else 'documento' end, coalesce(e.entidade_id, c.id),
    jsonb_build_object('evento_id', e.id, 'evento', e.evento_tipo, 'status_anterior', e.status, 'motivo', left(btrim(p_motivo), 500)), c.tenant_id);
  return jsonb_build_object('status', 'DESCARTADO');
end $$;

-- reaplica um retorno guardado que não foi aplicado (REJEITADO/PENDENCIA), p. ex. depois de instalar a migração B/C
create or replace function public.dfp_admin_reaplicar_retorno(p_entrada_id bigint) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); r public.dfp_eventos_entrada; c public.dfp_conectores; v jsonb;
begin
  select * into r from public.dfp_eventos_entrada x where x.id = p_entrada_id and x.tenant_id = v_me.tenant_id;
  if r.id is null then raise exception 'DFP: retorno não encontrado' using errcode = '42501'; end if;
  c := app.integracao_conector_do_admin(v_me, r.conector_id, true);
  if r.resultado not in ('REJEITADO', 'PENDENCIA') then raise exception 'DFP: só se reaplica retorno recusado ou pendente (situação: %)', r.resultado using errcode = '22023'; end if;
  if r.expurgado_em is not null then raise exception 'DFP: retorno expurgado (LGPD): peça o reenvio ao sistema de origem' using errcode = '22023'; end if;
  perform set_config('dfp.integracao_reaplicar', '1', true);
  v := app.integracao_processar_entrada(r.id, v_me.id);
  perform set_config('dfp.integracao_reaplicar', '', true);
  return v;
end $$;

-- resolve pendência: REENVIAR (evento: reenviar/regerar; retorno: reaplicar), DESCARTAR, MARCAR_RESOLVIDA (com justificativa) e as ações
-- de domínio (INFORMAR_NUMCGM, CONFIRMAR_VALOR, CONFIRMAR_SUJEITO → migração B; INFORMAR_PROTOCOLO_SEI → migração C)
create or replace function public.dfp_admin_resolver_pendencia(p_id bigint, p_acao text, p_dados jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); p public.dfp_integracao_pendencias; t public.dfp_integracao_pendencia_tipos;
        v_acao text := upper(btrim(coalesce(p_acao, ''))); v_dados jsonb := case when jsonb_typeof(p_dados) = 'object' then p_dados else '{}'::jsonb end;
        v_just text; v_res jsonb := '{}'::jsonb; v_sis text; e public.dfp_eventos_saida; a jsonb; v_status text := 'RESOLVIDA';
begin
  if v_me.role not in ('coordenador', 'diretor', 'admin') then raise exception 'DFP: pendências da integração são tratadas pela chefia' using errcode = '42501'; end if;
  select * into p from public.dfp_integracao_pendencias x where x.id = p_id and x.tenant_id = v_me.tenant_id for update;
  if p.id is null then raise exception 'DFP: pendência não encontrada' using errcode = '42501'; end if;
  if p.status <> 'ABERTA' then raise exception 'DFP: pendência já tratada (%)', p.status using errcode = '22023'; end if;
  select * into t from public.dfp_integracao_pendencia_tipos x where x.tipo = p.tipo;
  v_sis := coalesce(p.sistema, t.sistema);
  if v_sis in ('ECIDADE', 'SEI') then perform app.exigir_modulo(v_me.tenant_id, app.integracao_modulo(v_sis), app.integracao_modulo_nome(v_sis)); end if;
  if not (v_acao = any (t.acoes)) then
    raise exception 'DFP: ação % não se aplica a % (possíveis: %)', v_acao, p.tipo, array_to_string(t.acoes, ', ') using errcode = '22023';
  end if;
  v_just := btrim(coalesce(v_dados->>'justificativa', ''));
  if v_acao = 'MARCAR_RESOLVIDA' then
    if length(v_just) < 15 then raise exception 'DFP: descreva como foi resolvida (mínimo 15 caracteres)' using errcode = '22023'; end if;
  elsif v_acao = 'DESCARTAR' then
    if length(v_just) < 10 then raise exception 'DFP: informe o motivo do descarte (mínimo 10 caracteres)' using errcode = '22023'; end if;
    v_status := 'DESCARTADA';
  elsif v_acao = 'REENVIAR' then
    if p.tipo = 'RETORNO_REJEITADO' then
      if not exists (select 1 from public.dfp_eventos_entrada x where x.id = (p.detalhe->>'entrada_id')::bigint and x.tenant_id = p.tenant_id) then
        raise exception 'DFP: retorno da pendência não encontrado' using errcode = '22023';
      end if;
      perform set_config('dfp.integracao_reaplicar', '1', true);
      v_res := app.integracao_processar_entrada((p.detalhe->>'entrada_id')::bigint, v_me.id);
      perform set_config('dfp.integracao_reaplicar', '', true);
    elsif p.evento_saida_id is not null then
      select * into e from public.dfp_eventos_saida x where x.id = p.evento_saida_id and x.tenant_id = v_me.tenant_id for update;
      a := app.integracao_acoes_evento(e);
      if coalesce((a->>'regerar')::boolean, false) and e.status = 'REJEITADO' and not coalesce((a->>'reprocessar')::boolean, false) then
        execute 'select public.dfp_admin_regerar_evento($1)' into v_res using e.id;
      elsif coalesce((a->>'reprocessar')::boolean, false) then
        execute 'select public.dfp_admin_reprocessar_evento($1)' into v_res using e.id;
      else
        raise exception 'DFP: o evento desta pendência não pode ser reenviado agora: %', coalesce(a->>'motivo', e.status) using errcode = '22023';
      end if;
    elsif p.documento_id is not null and coalesce(v_sis, 'ECIDADE') = 'ECIDADE'
          and to_regprocedure('app.integracao_reenviar_pendencia_ecidade(public.dfp_integracao_pendencias)') is not null then
      -- pendência de dados do lançamento sem evento (MAPA_AUSENTE, DADOS_INCOMPLETOS, CNPJ_ALFANUMERICO, VALOR_A_CONFIRMAR…):
      -- a migração da cobrança reconstitui e envia agora; {manter_aberta: true} = ainda não deu (a pendência continua aberta)
      execute 'select app.integracao_reenviar_pendencia_ecidade($1)' into v_res using p;
      if coalesce((v_res->>'manter_aberta')::boolean, false) then
        perform app.auditar('INTEGRACAO_PENDENCIA_TRATADA', 'documento', p.documento_id,
          jsonb_build_object('pendencia_id', p.id, 'tipo', p.tipo, 'acao', v_acao, 'resultado', v_res), p.tenant_id);
        return jsonb_build_object('status', 'ABERTA', 'resultado', v_res);
      end if;
    else
      raise exception 'DFP: pendência sem evento para reenviar' using errcode = '22023';
    end if;
  else
    v_sis := case when v_acao = 'INFORMAR_PROTOCOLO_SEI' then 'SEI' else 'ECIDADE' end;
    if to_regprocedure('app.integracao_resolver_pendencia_' || lower(v_sis) || '(public.dfp_integracao_pendencias,text,jsonb)') is null then
      raise exception 'DFP: a ação % depende da migração da integração % (não instalada)', v_acao, v_sis using errcode = '22023';
    end if;
    execute format('select app.%I($1, $2, $3)', 'integracao_resolver_pendencia_' || lower(v_sis)) into v_res using p, v_acao, v_dados;
    if coalesce((v_res->>'manter_aberta')::boolean, false) then
      perform app.auditar('INTEGRACAO_PENDENCIA_TRATADA', case when p.documento_id is null then 'pendencia' else 'documento' end, coalesce(p.documento_id, p.id::text),
        jsonb_build_object('pendencia_id', p.id, 'tipo', p.tipo, 'acao', v_acao, 'resultado', v_res), p.tenant_id);
      return jsonb_build_object('status', 'ABERTA', 'resultado', v_res);
    end if;
  end if;
  update public.dfp_integracao_pendencias set status = v_status, resolvida_em = now(), resolvida_por = v_me.id, atualizado_em = now(),
         resolucao = jsonb_strip_nulls(jsonb_build_object('acao', v_acao, 'justificativa', nullif(v_just, ''), 'dados', v_dados - 'justificativa', 'resultado', v_res))
   where id = p.id and status = 'ABERTA';
  perform app.auditar('INTEGRACAO_PENDENCIA_RESOLVIDA', case when p.documento_id is null then 'pendencia' else 'documento' end, coalesce(p.documento_id, p.id::text),
    jsonb_build_object('pendencia_id', p.id, 'tipo', p.tipo, 'acao', v_acao, 'status', v_status, 'justificativa', nullif(v_just, '')), p.tenant_id);
  return jsonb_build_object('status', v_status, 'resultado', v_res);
end $$;

-- "Testar" (e-Cidade: diagnóstico) / "Testar e descobrir" (SEI: descoberta + teste de contrato): um pedido pendente por vez
create or replace function public.dfp_admin_solicitar_diagnostico(p_conector text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); c public.dfp_conectores; v_ev text; v_u uuid := gen_random_uuid(); v_id bigint;
        e public.dfp_eventos_saida;
begin
  c := app.integracao_conector_do_admin(v_me, p_conector);
  if c.sistema not in ('ECIDADE', 'SEI') then raise exception 'DFP: diagnóstico só para conector e-Cidade ou SEI' using errcode = '22023'; end if;
  if c.modo = 'MANUAL' then raise exception 'DFP: o modo manual não tem agente: configure PULL ou DIRETO para testar' using errcode = '22023'; end if;
  if c.modo = 'PUSH' then raise exception 'DFP: o modo PUSH (legado) não tem diagnóstico automático' using errcode = '22023'; end if;
  if not c.ativo then raise exception 'DFP: ative o conector (em simulação) para o agente receber o pedido de teste' using errcode = '22023'; end if;
  v_ev := case c.sistema when 'ECIDADE' then 'ecidade.diagnostico_solicitado' else 'sei.descoberta_solicitada' end;
  select * into e from public.dfp_eventos_saida x where x.conector_id = c.id and x.evento_tipo = v_ev and x.status in ('PENDENTE', 'RESERVADO', 'ENTREGUE')
   order by x.id desc limit 1;
  if e.id is not null then return jsonb_build_object('evento_uuid', e.evento_uuid, 'status', e.status, 'ja_pendente', true); end if;
  v_id := app.integracao_enfileirar_conector(c.id, v_ev, null,
            c.tenant_id || '::' || case c.sistema when 'ECIDADE' then 'ecidade.diagnostico' else 'sei.descoberta' end || ':' || v_u::text, '{}'::jsonb);
  if v_id is null then raise exception 'DFP: o pedido de teste não entrou na fila (conector inativo ou sem módulo)' using errcode = '22023'; end if;
  perform app.auditar('INTEGRACAO_DIAGNOSTICO_SOLICITADO', 'conector', c.id, jsonb_build_object('evento', v_ev), c.tenant_id);
  return jsonb_build_object('evento_uuid', (select x.evento_uuid from public.dfp_eventos_saida x where x.id = v_id), 'status', 'PENDENTE', 'ja_pendente', false);
end $$;

-- homologação (ata Fazenda + Procuradoria + TI): libera o lançamento real/escrita no SEI; p_ata nula revoga (volta à simulação)
create or replace function public.dfp_admin_homologar_conector(p_conector text, p_ata jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); c public.dfp_conectores; d public.dfp_integracao_diagnosticos; v_cfg jsonb;
begin
  c := app.integracao_conector_do_admin(v_me, p_conector);
  if c.sistema not in ('ECIDADE', 'SEI') then raise exception 'DFP: homologação só para conector e-Cidade ou SEI' using errcode = '22023'; end if;
  if p_ata is null or jsonb_typeof(p_ata) = 'null' then
    v_cfg := (c.config - 'homologado_em' - 'homologacao') || case when c.sistema = 'ECIDADE' then '{"dry_run": true}'::jsonb else '{}'::jsonb end;
    update public.dfp_conectores set config = v_cfg, updated_at = now() where id = c.id;
    perform app.auditar('CONECTOR_HOMOLOGACAO_REVOGADA', 'conector', c.id, jsonb_build_object('anterior', c.config->'homologacao'), c.tenant_id);
    return jsonb_build_object('homologado', false);
  end if;
  if jsonb_typeof(p_ata) <> 'object' or length(btrim(coalesce(p_ata->>'referencia', ''))) < 3
     or coalesce(p_ata->>'data', '') !~ '^\d{4}-\d{2}-\d{2}$' then
    raise exception 'DFP: informe a ata da homologação: {"referencia": "Ata nº …", "data": "AAAA-MM-DD", "participantes": "Fazenda, Procuradoria, TI"}' using errcode = '22023';
  end if;
  if (p_ata->>'data')::date > app.hoje(c.tenant_id) then raise exception 'DFP: data da ata no futuro' using errcode = '22023'; end if;
  if c.sistema = 'ECIDADE' and c.modo in ('PULL', 'PUSH') then
    select * into d from public.dfp_integracao_diagnosticos x where x.conector_id = c.id order by x.id desc limit 1;
    if d.id is null or not d.ok then raise exception 'DFP: homologação exige o último diagnóstico do agente sem falhas' using errcode = '22023'; end if;
  end if;
  if c.sistema = 'SEI' and c.modo in ('PULL', 'DIRETO')
     and (coalesce(c.config->>'contrato_wsdl_sha256', '') !~ '^[0-9a-f]{64}$' or coalesce(c.config->>'contrato_verificado_em', '') = '') then
    raise exception 'DFP: homologação do SEI exige o teste de contrato do WSDL da instância (Testar e descobrir)' using errcode = '22023';
  end if;
  v_cfg := c.config || jsonb_build_object('homologado_em', app.iso_tz(now(), c.tenant_id),
             'homologacao', jsonb_build_object('referencia', left(btrim(p_ata->>'referencia'), 200), 'data', p_ata->>'data',
               'participantes', left(coalesce(p_ata->>'participantes', ''), 300), 'registrado_por', v_me.id));
  update public.dfp_conectores set config = v_cfg, updated_at = now() where id = c.id;
  perform app.auditar('CONECTOR_HOMOLOGADO', 'conector', c.id, v_cfg->'homologacao', c.tenant_id);
  return jsonb_build_object('homologado', true, 'homologado_em', v_cfg->>'homologado_em',
    'bloqueios_operacao', to_jsonb(app.integracao_bloqueios_operacao(c.id)));
end $$;

-- aprova as impressões digitais das funções oficiais do e-Cidade do último diagnóstico (depois da bateria de homologação)
create or replace function public.dfp_admin_aprovar_fingerprints(p_conector text, p_justificativa text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); c public.dfp_conectores; d public.dfp_integracao_diagnosticos;
begin
  c := app.integracao_conector_do_admin(v_me, p_conector);
  if c.sistema <> 'ECIDADE' then raise exception 'DFP: impressões digitais só no conector do e-Cidade' using errcode = '22023'; end if;
  if length(btrim(coalesce(p_justificativa, ''))) < 15 then
    raise exception 'DFP: informe a bateria de homologação executada (mínimo 15 caracteres)' using errcode = '22023';
  end if;
  select * into d from public.dfp_integracao_diagnosticos x where x.conector_id = c.id and jsonb_typeof(x.resultado->'fingerprints') = 'object'
   order by x.id desc limit 1;
  if d.id is null or exists (select 1 from jsonb_each(d.resultado->'fingerprints') a where coalesce(a.value #>> '{}', '') !~ '^[0-9a-f]{64}$') then
    raise exception 'DFP: nenhum diagnóstico com impressões digitais válidas' using errcode = '22023';
  end if;
  update public.dfp_conectores set config = config || jsonb_build_object('fingerprints_aprovados', d.resultado->'fingerprints'), updated_at = now() where id = c.id;
  perform app.integracao_pendencia_resolver(c.tenant_id, 'FINGERPRINT_DIVERGENTE', c.id, null, v_me.id, jsonb_build_object('diagnostico_id', d.id));
  perform app.auditar('CONECTOR_FINGERPRINTS_APROVADOS', 'conector', c.id, jsonb_build_object('anteriores', c.config->'fingerprints_aprovados',
    'aprovados', d.resultado->'fingerprints', 'diagnostico_id', d.id, 'justificativa', left(btrim(p_justificativa), 500)), c.tenant_id);
  return jsonb_build_object('aprovados', d.resultado->'fingerprints');
end $$;

create or replace function public.dfp_admin_retomar_conector(p_conector text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); c public.dfp_conectores;
begin
  c := app.integracao_conector_do_admin(v_me, p_conector);
  update public.dfp_conectores set pausado_motivo = null, pausado_em = null, updated_at = now() where id = c.id;
  perform app.integracao_pendencia_resolver(c.tenant_id, 'CONECTOR_PAUSADO', c.id, null, v_me.id, '{"acao": "RETOMAR"}'::jsonb);
  perform app.auditar('CONECTOR_RETOMADO', 'conector', c.id, jsonb_build_object('motivo_anterior', c.pausado_motivo), c.tenant_id);
  return jsonb_build_object('pausado', false);
end $$;

-- detalhe do documento › Integrações: vínculos, linha do tempo de saída e entrada (sem payload) e pendências abertas
create or replace function public.dfp_documento_integracoes(p_documento_id text) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_me public.dfp_servidores := app.exigir_servidor(); v public.dfp_documentos; v_sis text[];
begin
  v := app.doc_visivel(v_me, p_documento_id);
  select coalesce(array_agg(s), '{}') into v_sis from unnest(array['ECIDADE', 'SEI']) s where app.integracao_tem_modulo(v_me.tenant_id, s);
  return jsonb_build_object(
    'documento_id', v.id, 'numero', v.numero_doc,
    'vinculos', coalesce((select jsonb_agg(jsonb_build_object('sistema', l.sistema, 'versao', l.versao, 'chave_externa', l.chave_externa,
        'situacao_externa', l.situacao_externa, 'dados', l.dados, 'ativo', l.ativo, 'sincronizado_em', l.sincronizado_em) order by l.sistema, l.versao)
      from public.dfp_integracao_vinculos l where l.documento_id = v.id and l.tenant_id = v.tenant_id and l.sistema = any (v_sis)), '[]'::jsonb),
    'saida', coalesce((select jsonb_agg(jsonb_build_object('evento', e.evento_tipo, 'rotulo', app.integracao_evento_rotulo(e.evento_tipo),
        'sistema', c.sistema, 'status', e.status,
        'criado_em', e.criado_em, 'entregue_em', e.entregue_em, 'concluido_em', e.concluido_em, 'sequencia', e.sequencia_entidade,
        'mensagem', case when e.status in ('REJEITADO', 'DEAD_LETTER', 'INCERTO') then app.integracao_problema_mensagem(e, c.sistema) end,
        'erro', case when e.status in ('REJEITADO', 'DEAD_LETTER', 'INCERTO') then e.ultimo_erro end) order by e.id)
      from public.dfp_eventos_saida e join public.dfp_conectores c on c.id = e.conector_id
     where e.entidade_id = v.id and e.tenant_id = v.tenant_id and c.sistema = any (v_sis)), '[]'::jsonb),
    'entrada', coalesce((select jsonb_agg(jsonb_build_object('evento', x.evento_tipo, 'recebido_em', x.recebido_em, 'resultado', x.resultado,
        'erro', x.erro) order by x.id)
      from public.dfp_eventos_entrada x join public.dfp_conectores c on c.id = x.conector_id
     where x.entidade_id = v.id and x.tenant_id = v.tenant_id and c.sistema = any (v_sis)), '[]'::jsonb),
    'pendencias', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'tipo', p.tipo, 'titulo', t.titulo, 'mensagem', p.mensagem,
        'codigo', p.codigo, 'criada_em', p.criada_em) order by p.id)
      from public.dfp_integracao_pendencias p join public.dfp_integracao_pendencia_tipos t on t.tipo = p.tipo
     where p.documento_id = v.id and p.tenant_id = v.tenant_id and p.status = 'ABERTA' and (p.sistema is null or p.sistema = any (v_sis))), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------------------------------------- 13. RLS e privilégios
-- tabelas só do serviço (sem acesso pelo app): caixa de entrada, nonces, diagnósticos, reconciliações, segredos
do $$
declare t text;
begin
  foreach t in array array['dfp_eventos_entrada', 'dfp_integracao_nonces', 'dfp_integracao_diagnosticos', 'dfp_integracao_reconciliacoes',
                           'dfp_conectores_segredos'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from anon, authenticated', t);
  end loop;
end $$;

-- sequências das tabelas novas: nada ao app (os privilégios padrão do Supabase dão ALL em sequências a anon/authenticated)
do $$
declare t text; q text;
begin
  foreach t in array array['dfp_eventos_entrada', 'dfp_integracao_vinculos', 'dfp_integracao_pendencias', 'dfp_integracao_reconciliacoes',
                           'dfp_integracao_diagnosticos'] loop
    q := pg_get_serial_sequence('public.' || t, 'id');
    if q is not null then execute format('revoke all on sequence %s from anon, authenticated', q); end if;
  end loop;
end $$;

-- catálogos: leitura por qualquer usuário logado (rótulos do painel); escrita só pelas migrações
do $$
declare t text;
begin
  foreach t in array array['dfp_integracao_eventos', 'dfp_integracao_pendencia_tipos', 'dfp_integracao_codigos'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from anon, authenticated', t);
    execute format('grant select on table public.%I to authenticated', t);
    execute format('drop policy if exists %I on public.%I', t || '_ler', t);
    execute format('create policy %I on public.%I for select to authenticated using (true)', t || '_ler', t);
  end loop;
end $$;

-- vínculos e pendências: leitura pela chefia do município, com o módulo do sistema e fora do ambiente de testes
alter table public.dfp_integracao_vinculos enable row level security;
revoke all on table public.dfp_integracao_vinculos from anon, authenticated;
grant select on table public.dfp_integracao_vinculos to authenticated;
drop policy if exists dfp_integracao_vinculos_ler on public.dfp_integracao_vinculos;
create policy dfp_integracao_vinculos_ler on public.dfp_integracao_vinculos for select to authenticated using (
  tenant_id = (select app.tenant_atual()) and (select app.eh_chefia())
  and ((sistema = 'ECIDADE' and (select public.current_tenant_has_feature('integracao_ecidade')))
    or (sistema = 'SEI' and (select public.current_tenant_has_feature('integracao_sei')))));
drop policy if exists dfp_integracao_vinculos_sandbox on public.dfp_integracao_vinculos;
create policy dfp_integracao_vinculos_sandbox on public.dfp_integracao_vinculos as restrictive for select to authenticated
  using (not (select public.is_sandbox_user()));

alter table public.dfp_integracao_pendencias enable row level security;
revoke all on table public.dfp_integracao_pendencias from anon, authenticated;
grant select on table public.dfp_integracao_pendencias to authenticated;
drop policy if exists dfp_integracao_pendencias_ler on public.dfp_integracao_pendencias;
create policy dfp_integracao_pendencias_ler on public.dfp_integracao_pendencias for select to authenticated using (
  tenant_id = (select app.tenant_atual()) and (select app.eh_chefia())
  and (sistema is null or sistema = 'GENERICO'
    or (sistema = 'ECIDADE' and (select public.current_tenant_has_feature('integracao_ecidade')))
    or (sistema = 'SEI' and (select public.current_tenant_has_feature('integracao_sei')))));
drop policy if exists dfp_integracao_pendencias_sandbox on public.dfp_integracao_pendencias;
create policy dfp_integracao_pendencias_sandbox on public.dfp_integracao_pendencias as restrictive for select to authenticated
  using (not (select public.is_sandbox_user()));

-- fila de saída: o app (admin) lê só as colunas de controle — nunca o payload (dados pessoais) nem a resposta do destino
revoke select on table public.dfp_eventos_saida from authenticated;
revoke all on table public.dfp_eventos_saida from anon;
revoke insert, update, delete, truncate, references, trigger on table public.dfp_eventos_saida from authenticated;
grant select (id, tenant_id, conector_id, evento_tipo, entidade_id, status, tentativas, proxima_tentativa_em, http_status, ultimo_erro,
              criado_em, atualizado_em, reservado_em, evento_uuid, chave_idempotencia, versao, sequencia_entidade, entregas, entregue_em,
              concluido_em, payload_sha256, expurgado_em, regerado_em, adiamentos)
  on public.dfp_eventos_saida to authenticated;
revoke insert, update, delete, truncate, references, trigger on table public.dfp_conectores from anon, authenticated;

-- funções: nada ao anônimo; internas (app.*) só pelo banco; serviço só service_role; RPCs do app para usuários logados
do $$
declare f text;
begin
  foreach f in array array['app.integracao_modulo(text)', 'app.integracao_modulo_nome(text)', 'app.integracao_tem_modulo(text, text)',
      'app.iso_tz(timestamptz, text)', 'app.integracao_bool(jsonb, text)', 'app.integracao_json_inteiro(jsonb, bigint, bigint)',
      'app.integracao_chaves_proibidas(jsonb, text)', 'app.integracao_codigo(text)', 'app.conectores_normalizar()', 'app.vault_disponivel()',
      'app.sei_chave(text)', 'app.eventos_saida_v2()', 'app.eventos_entrada_imutavel()', 'app.integracao_coerencia()',
      'app.integracao_pendencia_abrir(text, text, text, text, text, bigint, text, jsonb)',
      'app.integracao_pendencia_resolver(text, text, text, text, text, jsonb)', 'app.integracao_pendencias_evento_fechar(bigint, text, text, jsonb)',
      'app.integracao_pendencia_do_codigo(text, text)', 'app.integracao_dry_run(public.dfp_conectores)',
      'app.integracao_evento_rotulo(text)', 'app.integracao_texto_usuario(text)',
      'app.integracao_pendencia_sei_incerta(public.dfp_eventos_saida, text, jsonb)',
      'app.integracao_problema_mensagem(public.dfp_eventos_saida, text)',
      'app.integracao_bloqueios_ativacao(public.dfp_conectores)', 'app.integracao_bloqueios_operacao(text)', 'app.integracao_liberado_escrita(text)',
      'app.validar_config_conector(text, jsonb, text)', 'app.integracao_envelope(public.dfp_eventos_saida)',
      'app.integracao_enfileirar_conector(text, text, text, text, jsonb)', 'app.integracao_enfileirar(text, text, text, text, text, jsonb)',
      'app.integracao_pausar(text, text, text, boolean)', 'app.integracao_registrar_diagnostico(public.dfp_conectores, jsonb, bigint)',
      'app.integracao_registrar_reconciliacao(public.dfp_conectores, jsonb, bigint)', 'app.integracao_aplicar_ecidade(text, text, text, jsonb)',
      'app.integracao_aplicar_sei(text, text, text, jsonb)', 'app.integracao_processar_entrada(bigint, text)',
      'app.integracao_acoes_evento(public.dfp_eventos_saida)', 'app.documentos_enfileirar_eventos()',
      'app.integracao_conector_do_admin(public.dfp_servidores, text, boolean)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
  foreach f in array array['public.dfp_srv_integracao_autenticar(text)', 'public.dfp_srv_nonce_registrar(text, text)',
      'public.dfp_srv_fila_pull(text, integer)', 'public.dfp_srv_fila_ack(text, jsonb)', 'public.dfp_srv_integracao_retorno(text, jsonb)',
      'public.dfp_srv_integracao_pdf(text, text, text)', 'public.dfp_srv_integracao_diagnostico(text, jsonb)',
      'public.dfp_srv_integracao_envelope(bigint)', 'public.dfp_srv_sei_chave(text)', 'public.dfp_srv_conector_pausar(text, text)',
      'public.dfp_srv_integracao_relogio(text, integer)', 'public.dfp_srv_integracao_rotina()', 'public.dfp_fila_reservar_eventos(integer)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
  foreach f in array array['public.dfp_admin_salvar_conector(jsonb, text)', 'public.dfp_admin_rotacionar_segredo(text)',
      'public.dfp_admin_salvar_chave_sei(text, text)', 'public.dfp_admin_integracao_painel(text)', 'public.dfp_admin_reprocessar_evento(bigint)',
      'public.dfp_admin_regerar_evento(bigint)', 'public.dfp_admin_descartar_evento(bigint, text)', 'public.dfp_admin_reaplicar_retorno(bigint)',
      'public.dfp_admin_resolver_pendencia(bigint, text, jsonb)', 'public.dfp_admin_solicitar_diagnostico(text)',
      'public.dfp_admin_homologar_conector(text, jsonb)', 'public.dfp_admin_aprovar_fingerprints(text, text)',
      'public.dfp_admin_retomar_conector(text)', 'public.dfp_documento_integracoes(text)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
end $$;

select app.instalar_trava_sandbox();

notify pgrst, 'reload schema';
