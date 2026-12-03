# Arquitetura e modelo de segurança — DFP Campo v2.4 (SaaS — Fase 1)

## Princípio

**O navegador não decide nada que importe.** Na v1, login, papéis, numeração, auditoria e integridade rodavam no aparelho e podiam ser alterados pelo console. Na v2:

- o Supabase Auth autentica;
- o Postgres autoriza (RLS) e aplica as regras de negócio;
- as Edge Functions guardam os segredos.

O app cuida da experiência de uso e do trabalho offline.

**v2.1 — portável entre prefeituras:** o código não conhece nenhum município. Tudo o que é local é **dado**:

- cadastro do município (`dfp_tenants`): nomes, brasão, fuso, prefixos da numeração, bairros e canais;
- tabela de valores por vigência;
- base jurídica (`app/municipios/<id>/base-juridica.json`).

A mesma versão roda:

- no Supabase gerenciado;
- no **servidor próprio** da prefeitura (kit `deploy/` sobre o Supabase auto-hospedado oficial);
- no computador do desenvolvedor, com o **município de demonstração** e IA/e-mail **simulados**.

| Camada | Arquivo | Conteúdo |
|---|---|---|
| Esquema-base | `supabase/migrations/20261128000100_dfp_base.sql` | tabelas, RLS, funções, gatilhos, buckets — genérico |
| Município | `supabase/municipios/<id>.sql` | dados públicos do órgão |
| Demonstração | `supabase/seed.sql` | município fictício, logins de teste |
| Legado v1 | `supabase/legado/migrar_v1.sql` | migração de um banco v1 (informa o município dos dados antigos) |

```mermaid
flowchart LR
  subgraph Aparelho do fiscal (PWA)
    UI[index.html] --- SW[Service Worker<br/>app + base jurídica em cache]
    UI --- IDB[(IndexedDB<br/>fila AES-GCM + fotos)]
    UI --- TAL[Talão digital<br/>faixas reservadas]
  end
  UI -- JWT do usuário --> AUTH[Supabase Auth]
  UI -- RPC / select (RLS) --> PG[(Postgres<br/>RLS + gatilhos + funções)]
  UI -- upload gravação única --> ST[(Storage privado<br/>dfp-documentos / dfp-evidencias)]
  UI -- JWT --> LD[Edge: ler-documento<br/>IA + e-mail oficial<br/>gemini ou simulado]
  CID[Cidadão / QR Code] --> VD[Edge: validar-documento<br/>público, nº + código + município]
  LD --> GEM[Gemini API]
  LD --> RES[Provedor de e-mail]
  PG -- outbox --> WH[Edge: despachar-webhooks<br/>HMAC + reenvio] --> EXT[SEI / BIC / sistemas]
  CRON[Agendador diário] --> ML[Edge: monitorar-leis<br/>SHA-256 do texto oficial] -- ALTERADA --> PG
  VD --> PG
  LD --> PG
```

## Camadas de proteção

| Ameaça (v1) | Mitigação (v2) | Onde |
|---|---|---|
| Virar admin editando o `localStorage` | Sessão = JWT do Supabase Auth; papel lido do banco | `app.*_atual()`, RLS |
| Login sem senha (modal oculto), senha provisória = matrícula | Modal removido; 1º acesso por código no e-mail; senha ≥ 10, nunca guardada no aparelho | migração §3, `03_auth` |
| Banco aberto (`using (true)` + `grant all to anon`) | RLS por município, papel e coordenação; `anon` só acessa o validador | migração §14, §17 |
| Leitura de `senha_hash` de todos | Sem senhas no banco do app; `dfp_usuarios` fechada e zerada | migração §1 |
| PDFs públicos, com caminho previsível, sobrescrevíveis | Buckets privados; pasta por município; sem UPDATE/DELETE; links assinados de 10 min | migração §15 |
| Disparo de e-mail "oficial" por qualquer pessoa | Edge exige JWT de servidor ativo; PDF lido do storage (não enviado pelo cliente); texto fixo; limite por hora; comprovante com hash | `ler-documento` |
| Validador aceitava código vazio e comparava no navegador | Código obrigatório (10 caracteres aleatórios, ~50 bits); conferência no banco; bloqueio após 10 falhas/h por número e 30/h por IP; dados mínimos | `dfp_validar_documento` |
| Numeração duplicada (contador local) e "PENDENTE-OFFLINE" | Contador atômico no banco + talão digital: o número impresso já é o definitivo; reutilização barrada por índice único | §5, `dfp_emitir_documento` |
| "Imutável" que era editável | Sem escrita direta; gatilho bloqueia alterações de conteúdo, exclusão e transições de situação inválidas; retificação por novo ato | §7 |
| Auditoria escrita pelo cliente | Gatilhos no banco registram as mudanças; identidade e horário vêm do servidor; hash SHA-256 encadeado; verificação sob demanda | §4, §13 |
| Segredo HMAC no navegador | Segredo em tabela sem acesso pelo app; assinatura e reenvio no servidor | §11, `despachar-webhooks` |
| Município (tenant) escolhido pelo aparelho | Município vem do cadastro do servidor, na RLS | `app.tenant_atual()` |
| (v2.0) Terceiro "travava" a validação de um documento errando o código 10× | Bloqueio por **número + IP**; o IP vem da Edge Function (o anônimo não chama a função do banco direto) | `dfp_validar_documento` |
| (v2.0) Validador sem município: o mesmo número existe em várias prefeituras | QR Code leva `&m=<município>`; busca e tentativas por município | `dfp_validar_documento`, app |
| (v2.0) Política do storage `A and B or C and D`: chefia de qualquer município lia o bucket legado; fiscal lia PDFs/fotos de fichas alheias | Parênteses + leitura igual à RLS das fichas (dono, chefia ou quem enxerga o documento/demanda); bucket legado só para o município da v1 | §15 da migração |
| (v2.0) Evento de webhook preso em `ENVIANDO` se a função caísse | Reserva atômica (`FOR UPDATE SKIP LOCKED`), devolução automática após 5 min, orçamento de tempo por execução | `dfp_fila_reservar_eventos`, `despachar-webhooks` |
| (v2.0) Fuso, prefixos e valores "2026/2027" fixos no código | Fuso e numeração por município; valor da vigência na data do fato | `app.hoje()`, `app.prefixo()`, `dfp_valor_vigente` |
| (v2.0) Salvar o município pelo painel apagava brasão/nomes | Mescla com o cadastro atual | `formTenantConfig` |
| Faixas de talão nunca usadas deixavam "buracos" sem explicação | Relatório de números não usados + inutilização motivada de faixas vencidas | `dfp_relatorio_talao`, `dfp_inutilizar_faixas_vencidas` |
| Bibliotecas de CDN de terceiros em tempo de execução | Bibliotecas em `app/vendor/` e CSS Tailwind compilado; nenhum terceiro para abrir o app | `index.html`, `scripts/compilar-css.sh` |
| IA com "reincidência" fixa | Contexto real (tipo da ação, histórico, flagrante explícito) + confirmação obrigatória; sugestão e revisão gravadas no documento | `IaEnquadramento`, `ia_sugestao` |
| Fotos no `localStorage` (5 MB) e não enviadas | IndexedDB local + upload para bucket privado por hash (deduplicado e verificável) | `EvidenceStore` |
| Dados locais sobrescritos pela nuvem ao abrir | Envia primeiro o que está pendente, depois mescla; conflito de versão resolvido pelo usuário | `syncDemandasFromCloud` |
| pdf.js com CVE-2024-4367; SheetJS com CVEs | pdf.js 4.10 (ESM) com `isEvalSupported: false`; SheetJS 0.20.3; carga sob demanda | `loadLib`, `loadPdfJs` |

## Fluxos críticos

**Emissão (online ou offline — mesmo caminho):**
1. Consome um número do talão digital, que é uma faixa reservada no servidor para este fiscal.
2. Gera o código verificador com `crypto.getRandomValues`.
3. Monta o PDF já com o número definitivo, o código e o QR.
4. Calcula os hashes e grava tudo na fila criptografada **antes** de qualquer envio.
5. Com rede, envia o PDF ao storage e chama `dfp_emitir_documento`. A função confere se o número é de uma reserva **dele**, se o arquivo existe e foi enviado **por ele**, e repete as validações jurídicas. Depois grava.
6. O registro é idempotente: reenviar o mesmo documento não duplica.

**Controle de concorrência das fichas:** cada ficha tem `versao`. O app envia a versão que conhece. Se outra pessoa gravou antes, o banco devolve `conflito` sem sobrescrever, e o usuário escolhe "manter a minha" (a anterior fica na trilha) ou "usar a do servidor".

**Modo campo offline:** sem rede, o servidor entra com a mesma senha do último acesso online, até 12 horas depois. A verificação usa um hash PBKDF2 com 210 mil iterações guardado no aparelho. Nesse modo nada vai ao servidor: a fila sobe quando a sessão é renovada.

## Modelo de dados (principais)

| Tabela | Conteúdo | Acesso pelo app |
|---|---|---|
| `dfp_tenants`, `dfp_coordenacoes` | Município (identidade, fuso, numeração, território, canais) e estrutura | leitura do próprio município; escrita só admin via RPC |
| `dfp_servidores` | Diretório (sem senha), vínculo `auth_user_id` | leitura; escrita só admin via RPC |
| `dfp_demandas` | Fichas/demandas, com `versao` | RLS por papel; gravação via `dfp_salvar_demanda` |
| `dfp_documentos` | Intimações e autos (imutáveis) | leitura por RLS; escrita só via RPC |
| `dfp_numeracao`, `dfp_numeracao_reservas` | Contadores e talões | reservas: leitura própria/chefia |
| `dfp_auditoria` | Trilha encadeada | leitura direção/admin (e eventos próprios) |
| `dfp_comunicacoes` | Envios (e-mail, WhatsApp, entrega) com hash | leitura por RLS |
| `dfp_legislacao`, `dfp_tabela_valores` | Base jurídica e valores por vigência | leitura; escrita admin |
| `dfp_conectores`, `dfp_eventos_saida` | Integrações e fila de saída (v2.14: sistema, modo, configuração, UUID, chave de idempotência, ordem por documento) | só admin; segredos inacessíveis; fila lida sem payload |
| `dfp_eventos_entrada`, `dfp_integracao_vinculos`, `dfp_integracao_pendencias` | Caixa de entrada dos retornos, vínculos externos (numpre, processo SEI), pendências humanas | entrada sem acesso pelo app; vínculos e pendências: chefia |
| `dfp_auto_constituicao`, `dfp_auto_cobranca`, `dfp_ecidade_mapa_infracao` | Constituição definitiva (gravação única), cobrança, de-para infração × procedência | leitura chefia/fiscal autor; escrita só por RPC |
| `dfp_sei_processos`, `dfp_sei_documentos`, `dfp_sei_comandos` | Processo, documentos e andamentos no SEI | chefia; fiscal pelas RPCs |

## Limites conhecidos e próximos passos técnicos

- **Monólito:** o `index.html` (~600 KB, ~10 mil linhas) ainda concentra a interface. O Tailwind já é compilado (v2.1). O próximo passo é modularizar com Vite e cobrir os módulos com testes unitários.
- **jsPDF 2.5.1:** mantido por compatibilidade. Atualizar para 3.x exige um teste visual dos PDFs.
- **Assinatura:** a assinatura no canvas continua sendo simples. A integração com a API de assinatura do Gov.br (avançada/qualificada) depende do credenciamento do município.
- **Hash do PDF:** é calculado no aparelho e gravado uma única vez. Para uma prova mais forte, a Edge Function pode recalcular o hash ao receber o arquivo e aplicar carimbo do tempo ICP-Brasil.
- **IA:** os prompts e esquemas da Edge Function seguem o contrato do app, mas precisam de avaliação com casos reais antes do uso amplo. Recomendo um conjunto de ~50 casos de referência revisados pela chefia.
- **Antes de produção:** fazer testes de carga e um pentest externo.

## SaaS multi-município (Fase 1)

Duas camadas ligadas 1:1 pelo identificador do município:

| Camada | Tabela | Papel |
|---|---|---|
| Operacional | `dfp_tenants` (id texto, ex. `niteroi-rj`) | identidade, numeração, fuso, canais, território — já usada por todas as tabelas de campo |
| Comercial | `tenants` (uuid, `slug` = `dfp_tenants.id`) | plano, situação (`trial/active/suspended/canceled`), avaliação, IBGE, `settings` (preferências de tela, pacote da base jurídica) |

- Todo município novo em `dfp_tenants` ganha o tenant comercial por gatilho (Essencial, avaliação de 30 dias, Posturas ativa); demonstração nasce no Personalizado com tudo.
- **Catálogo:** `plans`, `features` (core/gestão/enterprise/add-on), `plan_features`; personalização por município em `tenant_feature_overrides` (justificativa obrigatória, validade opcional, autor e data pelo banco).
- **Precedência fail-closed** (`app.modulo_efetivo`): situação do tenant → personalização vigente → matriz do plano → desligado. Funções públicas: `is_platform_admin()`, `get_my_tenant_id()`, `get_my_role()`, `is_sandbox_user()`, `is_tenant_active()`, `tenant_has_feature()` (só o próprio município, salvo plataforma), `current_tenant_has_feature()`, `get_my_entitlements()`; `dfp_srv_tem_modulo()` só para as Edge Functions.
- **Bloqueio em 3 lugares:** (1) `app.exigir_servidor()` — toda RPC de campo recusa município sem contrato ativo ou sem `campo_core`; (2) políticas RLS **restritivas** por módulo nas tabelas operacionais (`campo_core`, `api_webhooks`); (3) Edge Functions conferem o módulo por ação (`ler-documento`, `verificar-assinatura`, `despachar-webhooks`, `leis-ia`). O app só esconde o que não foi contratado.
- **Administração da plataforma:** `platform_admins` sem política alguma (só SQL Editor/service_role). Tabelas comerciais: leitura e escrita só por `is_platform_admin()`; o usuário comum recebe apenas os próprios direitos por `get_my_entitlements()`.
- **Usuários:** `tenant_users` é sincronizada por gatilho a partir de `dfp_servidores` (admin → `admin_municipio`); `is_sandbox` nasce falso (Fase 2).
- **Trilha comercial** `feature_audit_log`: só acrescenta (gatilho bloqueia UPDATE/DELETE), hash SHA-256 encadeado; registra plano, situação, personalizações e fiscalizações.
- **Multi-fiscalizações:** `fiscalizacao_tipos` (posturas padrão; obras, meio ambiente, vigilância sanitária disponíveis; tributos *a desenvolver*) e `tenant_fiscalizacoes` (≥ 1 ativa; > 1 ativa exige `multi_fiscalizacoes`; tipo *a desenvolver* só desativado).
- **Legislação versionada:** `tenant_leis` (geral do município ou específica da fiscalização; `upload_manual` ou `busca_automatica`; `pendente_revisao → ativa → revogada`; hash único por município) e `tenant_lei_dispositivos` (artigo, seção, fiscalizações relacionadas, admite intimação prévia, prazo, penalidade, palavras-chave, `tsvector` português com índice GIN). Arquivos no bucket privado `dfp-leis/<municipio>/…`. Fiscal só lê o que foi aprovado.
- **`leis-ia`:** `classificar` (divide em artigos; Claude com saída estruturada quando há IA contratada, senão classificador por palavras-chave, explicável e sem custo) e `buscar` (ferramenta de busca na web do Claude → organização em JSON → só entram normas cuja URL veio de uma fonte realmente consultada → sem duplicadas → fila). Limites por município e por hora.
- **Zero dado municipal no código:** canais de denúncia, exemplo do nº do processo e o pacote da base jurídica vêm de `tenants.settings`; a base jurídica de Niterói mora em `app/municipios/niteroi-rj/` e pode ser importada para as tabelas normativas (`scripts/importar-base-juridica.py`).

## Ambiente de testes — sandbox (Fase 2)

- `dfp_servidores.sandbox` → `tenant_users.is_sandbox` (gatilho de sincronia) → `public.is_sandbox_user()`.
- **Escrita:** gatilho `zz_trava_sandbox` (BEFORE INSERT/UPDATE/DELETE, por comando) em **todas** as tabelas do esquema public, instalado por `app.instalar_trava_sandbox()`; vale também dentro das funções SECURITY DEFINER (o `auth.uid()` continua sendo o do usuário).
- **Leitura:** políticas restritivas `*_sandbox` nas tabelas operacionais e pessoais e em `storage.objects`; diretório de servidores só com o próprio cadastro.
- **Funções:** `app.exigir_servidor()` recusa o sandbox; `app.servidor_da_sessao()` (sem a recusa) atende apenas `dfp_meu_perfil()`. Edge Functions recusam `dfp_servidores.sandbox`.
- **App:** `cloudReady()` é falso para o sandbox; demandas com `isTest`, talão `TESTE-*`, PDF com selo de simulação, trilha só local, nada na fila criptografada. Faixa fixa com **Resetar Simulação**.

## Documentos fiscais (Fase 3)

- `dfp_emitir_documento` valida a natureza: TERMO DE ORIENTAÇÃO (orientação, sem prazo), NOTIFICAÇÃO (fato cientificado; prazo/exigência proibidos), INTIMAÇÃO (exigência, base legal, prazo 1–365 → `prazo_vencimento` por `app.vencimento`), AUTO (hipótese A: intimação do mesmo contribuinte com prazo vencido antes da data do fato; B: fundamento + dispositivo, se informado, com `admite_intimacao_previa = false`).
- Colunas novas de gravação única (`prazo_dias`, `prazo_vencimento`, `auto_hipotese`, `intimacao_vinculada_id`, `dispositivo_autuacao_id`, `fundamento_autuacao_direta`).
- `dfp_revistorias` (PENDENTE → CUMPRIDA pelo fiscal, DESCUMPRIDA pelo auto A, CANCELADA pela chefia).
- Produtividade: `dfp_produtividade(mes)` soma atos válidos × `app.pesos_produtividade` (padrão + `tenants.settings.produtividade_pesos`); `dfp_atividades_externas` é a única entrada manual.
- Preferências do município: `dfp_admin_salvar_preferencias` (chaves permitidas e validadas em `tenants.settings`).

## Painel do Gestor (Fase 4)

- `dfp_demandas` ganha `tipo_vistoria`, `complexidade`, `origem_critica`, `fiscalizacao_tipo_key`, marcos `distribuida_em` / `campo_inicio_em` / `concluida_em`, `devolucoes` (gatilho `app.demandas_fase4`; o fiscal não altera a triagem) e colunas geradas `lat`, `lng`, `endereco_norm` para o radar.
- `dfp_painel_fiscais(p)` e `dfp_painel_indicadores(p)`: 1 chamada por tela, escopo por papel (coordenador = coordenação; direção = município) e módulo `painel_gestor` exigido no servidor (`app.painel_exigir`).
- `dfp_rebalancear_demandas(ids, destino, motivo)`: só pendentes, auditoria `DEMANDAS_REBALANCEADAS` com origens, destino e motivo.
- Status operacional: `dfp_disponibilidade` (núcleo) + `dfp_ferias` (módulo `escalas_ferias`, bloqueada por política restritiva sem o módulo) → `app.status_operacional`.

## Módulos estratégicos (Fase 5)

- Padrão de proteção: `app.politicas_modulo(tabela, modulo, regra)` cria leitura por município + política **restritiva** `current_tenant_has_feature(modulo)` + bloqueio do sandbox; toda função chama `app.exigir_modulo`.
- Dossiê: `dfp_alvos` + `alvo_id` em demandas e documentos (gatilhos `app.demandas_alvo` / `app.documentos_alvo`; resolução CNPJ > inscrição > endereço normalizado). `dfp_dossie()` devolve linha do tempo e alertas.
- Ciência: `dfp_ciencias` (gravação única, SHA-256); intimação com ciência posterior recalcula `dfp_revistorias.previsto_para`.
- Portal: `dfp_portal_tokens` (só SHA-256), `dfp_portal_envios` + `dfp_portal_arquivos` (bytea ≤ 3 MB, sem acesso direto); decisão em `dfp_portal_decidir`.
- Custódia: `dfp_apreensoes`, `dfp_apreensao_itens`, `dfp_lacres`, `dfp_custodia_eventos` (gravação única, `hash_anterior` → `hash_sha256`).
- Contencioso: `dfp_contencioso` (1ª/2ª instância); `app.situacao_auto` (AGUARDANDO_CIENCIA, CIENCIA_A_RENOVAR, EM_PRAZO_DE_DEFESA, SUSPENSO, DECIDIDO_AGUARDANDO_CIENCIA, DEFINITIVO, ANULADO, LANCADO); lançamento enfileira `multa.definitiva` em `dfp_eventos_saida` **só** para conector do tributário (`app.conector_tributario`: TRIBUTARIO, ECIDADE ou CADASTRO_BIC_REGIN que assine a multa) e recusa sem nenhum.
  - v2.13.1 (`20261213000050_correcao_definitivo.sql`): decisão IMPROCEDENTE/PARCIAL → DECIDIDO_AGUARDANDO_CIENCIA (nunca DEFINITIVO até a ciência da decisão e o prazo recursal; revelia continua DEFINITIVO). Critério único de "lançado": `app.auto_lancado(doc, tenant)` (MULTA_LANCADA com conectores ≠ 0 e sem `MULTA_LANCAMENTO_RETIRADO` posterior), usado em `situacao_auto`, `dfp_contencioso_lancar`, `dfp_ciencia_abrir_renovacao` e `dfp_ciencia_relatorio_nao_vigentes`. Ação de auditoria `MULTA_LANCAMENTO_RETIRADO` quando a correção retirou da fila os eventos enviados a conectores genéricos.
- Campanhas: `dfp_campanhas` + `dfp_demandas.campanha_id`.

## Departamento do fiscal (v2.13.1)

- `dfp_servidores.fiscalizacao_tipo_key` (FK `fiscalizacao_tipos`, padrão `posturas`; gatilho confere fiscalização ativa do município). Alteração só pela chefia (`dfp_servidor_definir_departamento`, coordenador só a própria equipe) ou `dfp_admin_salvar_servidor`; auditoria `SERVIDOR_DEPARTAMENTO_ALTERADO`; demandas em aberto acompanham.
- Gatilho `dfp_demandas_fiscalizacao` (depois de `antes_gravar` e fase 4): com fiscal designado, `dfp_demandas.fiscalizacao_tipo_key` = departamento do fiscal (o enviado pelo app é ignorado); sem fiscal, o informado pela chefia ou o dela; concluída com o mesmo fiscal guarda o da época. Redistribuição auditada como `DEMANDA_DEPARTAMENTO_ALTERADO`. GUC local `dfp.departamento_sync = '1'` preserva `versao`/`updated_at` em realinhamentos em massa (evita "conflito" no aparelho sem sinal).
- Leitura: a política-base já limita o fiscal às próprias demandas. `dfp_historico_contribuinte` e `dfp_dossie` filtram pelo departamento quando quem consulta é fiscal (documento de outro departamento aparece no dossiê só com data, tipo, número, situação e departamento); a chefia vê todos. `dfp_meu_perfil` informa o departamento.

## Férias e CI (Fase 6)

- `dfp_ferias` (estendida): `status` PENDENTE_CONFIRMACAO → APROVADA/INDEFERIDA/CANCELADA, `ci_numero`, `ci_texto`, `ci_hash_solicitante`, `ci_hash_aprovador` (SHA-256 encadeado ao do solicitante), `ci_codigo`, `ci_pdf_path`/`ci_pdf_sha256`, `quebra_justificativa`.
- Regras no banco: `app.ferias_aprovadores` (roteamento por cargo), `app.ferias_limite` / `app.ferias_ocupacao` (lotação por coordenação), `app.ferias_bloqueio` (`dfp_ferias_bloqueios`).
- `dfp_notificacoes` (chave de deduplicação única; e-mail PENDENTE → ENVIADO/SIMULADO/FALHA). `app.ferias_alertas_previstos` alimenta a simulação (`dfp_ferias_alertas_simular`) e a geração (`dfp_srv_ferias_alertas`, só service_role, chamada pelo pg_cron e pela função).
- Edge Function `ferias`: `emitir_ci` (JWT do servidor; PDF com `_shared/ci_pdf.ts`) e `alertas` (cabeçalho `x-dfp-cron-secret`).

## Ciência com nível mínimo do recebedor (v2.11)

- Regra do município em `tenants.settings.ciencia` (lida por `app.cfg_ciencia`, que ignora chaves extintas); cada gravação gera uma versão em `dfp_ciencia_regras_versoes` (gravação única). Na emissão, `dfp_documentos` guarda `sujeito_natureza`, `ciencia_regra` e `ciencia_regra_versao` (gravação única); `app.regra_do_documento` devolve a regra congelada.
- Níveis: `app.nivel_rank` (S1 = 1; M2, A2, N2 = 2; Q3 = 3). Disponibilidade por documento: `app.ciencia_disponibilidade` (decreto, transição, formas presenciais, nível do e-mail e do WhatsApp, pressupostos do edital).
- Registro: `app.registrar_ciencia` (versão com nível e qualidade; a de 5 argumentos recusa) grava `dfp_ciencias` com nível, mínimo, natureza, qualidade, recebedor (HMAC + máscara), versão da regra, fundamento, `prazo_inicio` (`app.prazo_inicio`: 1º dia útil seguinte) e hash encadeado; gatilho `app.ciencia_meio_vigente` recusa meios extintos. Renovação: `renova_registro_id` / `ciencia_anterior_registro_id`.
- Trilha: `app.registrar_entrega` → `dfp_entregas` (hash encadeado por documento; CPF, telefone, e-mail, IP, navegador e localização retirados dos detalhes e gravados cifrados em `dfp_entrega_pii`). Provas da qualidade: `dfp_recebedor_provas`. Declarações versionadas: `dfp_ciencia_declaracoes`. Comprovantes: `dfp_ciencia_comprovantes`. Âncora diária: `dfp_ancoras`. Todas de gravação única.
- Segredos: `app.segredos` (`dfp_cpf_pepper` para `app.doc_hmac`; `dfp_pii_chave` para `app.pii_cifrar`/`app.pii_decifrar`), sem acesso para os papéis do app.
- Leitura: `select` direto em `dfp_entregas`, `dfp_ciencias` e `dfp_entrega_pii` revogado; o app usa `dfp_entrega_situacao`, `dfp_entregas_pendentes` e as demais RPCs; dados completos só por `dfp_pii_ler` (chefia, motivo, auditoria `PII_LIDA`).
- Página pública: Edge Function `confirmar-recebimento` → `dfp_srv_ciencia_eletronica` / `dfp_srv_ciencia_assinada` (service_role), com limite em `dfp_ciencia_acessos`. QSA: `conferir-qsa` → `dfp_srv_recebedor_prova`. Comprovante: `validar-documento` → `dfp_srv_comprovante_dados` / `dfp_srv_comprovante_registrar`.
- Agendados (pg_cron): `dfp_srv_eletronico_sem_confirmacao`, `dfp_srv_ancora_diaria`, `dfp_srv_config_ciencia_pendente` e `dfp_srv_pii_anonimizar`. Contrato completo das funções: `supabase/tests/13_testes_nivel_ciencia.sql` (exemplos de chamada).

## Controle de documentos fiscais (v2.12–v2.13)

- Aba **Documentos fiscais** no app (módulo `DocsFiscais`), separada das fichas. O banco decide o alcance: `app.doc_visivel` / política de `dfp_documentos` (fiscal: os que lavrou; chefia: o município).
- `dfp_documentos_consulta(p)` — busca por número, sujeito (tokens sem acento; CPF/CNPJ mascarado na saída), tipo, situação, período, origem (app ou **papel**, das marcações da ficha) e fiscal; `%`/`_` literais.
- `dfp_documentos_proximas_acoes()` — fila do fiscal: ASSINAR → ENTREGAR → ACOMPANHAR e PRAZO_VENCIDO (intimação ciente, vencida, sem auto A nem revistoria encerrada), na ordem de urgência; alimenta as Pendências, o cartão "próxima ação" e o contador da aba.
- `dfp_documentos_mesmo_alvo(p)` — aviso ao lavrar: mesmo CPF/CNPJ, inscrição, nome (`app.razao_norm`) ou endereço (`app.endereco_chave` = logradouro + número; ou prefixo do endereço normalizado), no município; de outro fiscal só tipo, número, data, situação e nome do fiscal.
- `dfp_documento_detalhe(id)` — linha do tempo, entregas, recursos (`dfp_contencioso`), cobrança, vínculos (hipótese A, retificações).
- `dfp_auto_cobranca` + `dfp_cobranca_registrar` (chefia; só auto não cancelado; processo obrigatório a partir da cobrança administrativa; auditoria `COBRANCA_ATUALIZADA`).
- `dfp_documentos_estatisticas(p)` (chefia) — totais, por mês e tipo, situação, ciência por meio, tempos, autos (multas por `app.valor_multa`, recursos, cobrança), bairros, resumo por fiscal e pontos `[lat, lng, tipo]` do mapa de calor (coordenadas da ficha ou do alvo).
- Leveza (v2.13): ícones de `vendor/lucide-dfp.js` (gerado), Chart.js sob demanda (`garantirGraficos`), jsPDF/QR com `defer`, `preconnect` ao servidor do município e `Link: rel=preconnect` no `_headers` (Early Hints). Detalhes: `docs/LEVEZA-REDE-E-METODO.md`.

## Integração v2 — e-Cidade e SEI (v2.14)

Guias de operação: `docs/INTEGRACAO-ECIDADE.md` e `docs/INTEGRACAO-SEI.md`. Contrato técnico: `contratos/integracao/v2/README.md`.

```mermaid
flowchart LR
  subgraph DFP["DFP Campo (nuvem ou servidor próprio)"]
    PG[(Postgres<br/>fila v2, caixa de entrada,<br/>pendências, vínculos)]
    FILA[Edge integracao-fila<br/>pull / ack]
    RET[Edge integracao-retorno]
    PDF[Edge integracao-pdf<br/>URL 5 min, só SEI]
    SD[Edge sei-direto<br/>modo DIRETO]
    ROT[Rotina 15 min<br/>dfp_srv_integracao_rotina]
    PG --> FILA
    RET --> PG
    ROT --> PG
    SD --> PG
  end
  subgraph MUN["Rede da prefeitura"]
    AG[dfp-agente<br/>diário cifrado] -- só funções dfp_integracao.* --> EC[(e-Cidade)]
    AG -- SOAP SeiWS.php --> SEI[SEI LESTE]
  end
  AG -- HTTPS de saída, HMAC --> FILA
  AG -- HTTPS de saída --> RET
  AG -- HTTPS de saída --> PDF
  SD -. só se a instância aceitar Internet .-> SEI
```

**Princípios**
- **Saída, nunca entrada.** O agente do município só faz conexões de saída (pull com confirmação, no padrão REDESIM). O DFP não alcança a rede da prefeitura. O modo DIRETO do SEI (a função `sei-direto` chama o SEI) só vale para instância aberta à Internet com chave.
- **Um conector por sistema e município** (`dfp_conectores.sistema` = `GENERICO` | `ECIDADE` | `SEI`; `modo` = `PUSH` | `PULL` | `DIRETO` | `MANUAL`). Segredos fora de `config` (`dfp_conectores_segredos`; chave do SEI no Vault). Módulos de plano próprios: `integracao_ecidade` e `integracao_sei`.
- **Contrato v2 único.** Envelope com `evento_uuid`, `chave_idempotencia` estável (`<município>:<documento>:<evento>:v<n>`), `sequencia_entidade` (um evento por documento por vez, na ordem) e esquemas JSON de lista fechada, conferidos pelo DFP **antes de sair** e **antes de gravar** o retorno, e pelo agente na chegada.
- **Assinatura por conector.** `HMAC-SHA256(segredo, "<t>.<nonce>.<MÉTODO> <caminho>.<corpo>")`, janela de ±300 s, nonce único gravado só depois do HMAC, rotação com o segredo anterior válido por 24 h, **resposta assinada** (o agente descarta resposta sem assinatura). O município vem do conector, nunca do corpo.
- **Idempotência em cinco camadas** (e-Cidade): chave única na fila; diário local do agente; vínculo com trava consultiva no banco do e-Cidade (`dfp_integracao.vinculo`); marcador `[DFP:<id>]` na observação do débito (`DUPLICIDADE_SUSPEITA`); reconciliação diária. No SEI, escrita sem resposta vira **INCERTO** e nunca é repetida sozinha.
- **Simulação que não consome o real** (CRITICA E3): `auto.simular` tem chave própria e fica fora da ordem do documento; o `dry_run` efetivo é o mais restritivo entre DFP (no pull), payload e agente, e o DBA tem a trava própria (`lancamento_real_habilitado`).
- **Fronteira de confiança no e-Cidade** (E2): instituição, usuário, departamento, procedências, origens e teto são parâmetros do DBA (`dfp_integracao.parametro`); o DFP só manda os mesmos valores para conferência. Funções com dono não superusuário e `search_path` fixo (E1).
- **Escrita só com o conector liberado:** e-Cidade fora da simulação, homologado, com a lei dos encargos, diagnóstico sem falha e impressões digitais aprovadas; SEI com o WSDL da instância verificado (S1), hipótese legal de PF, decisão de PJ (S3), unidades do órgão e homologação (`app.integracao_bloqueios_operacao`, `app.sei_conferir_config`).
- **Rede (SSRF):** destinos configurados pelo município (webhooks, SEI DIRETO) conferidos pelo texto e pelo DNS (`_shared/integracao/rede.ts`); rede interna só com `DFP_WEBHOOK_REDE_INTERNA=sim`.

**Banco (migrações 0100, 0200, 0300)**

| Migração | Conteúdo principal |
|---|---|
| `20261213000100_integracao_base.sql` | Catálogos de eventos, tipos de pendência e códigos; conectores v2; fila v2 (`dfp_eventos_saida`: UUID, chave, sequência, entregas, ack, conclusão, SHA-256, expurgo); `dfp_eventos_entrada` (só acrescenta); vínculos; pendências; nonces; reconciliações; diagnósticos; RPCs de serviço `dfp_srv_*` (pull, ack, retorno, PDF, relógio, rotina) e do app `dfp_admin_*` (salvar conector, rotacionar segredo, homologar, aprovar impressões digitais, painel, resolver pendência, reprocessar/regerar/descartar) |
| `20261213000200_integracao_cobranca.sql` | Situação processual do auto (`app.auto_processo`: ciência, defesa com tempestividade e conhecimento, decisão, ciência da decisão, prazo de recurso, reexame, termo de revelia, carência de protocolo J1, impedimentos); `dfp_auto_valor`, `dfp_auto_sujeito`, `dfp_auto_constituicao`; cobrança com máquina de estados e aplicador dos retornos do e-Cidade; cancelamento e substituição; de-para; parâmetros jurídicos (`app.cfg_cobranca`, `tenants.settings.cobranca`); painel do contencioso v3; retenção LGPD vinculada à cobrança |
| `20261213000300_integracao_sei.sql` | Presets de numeração (`dfp_sei_presets`, SEI LESTE com sigla do órgão); processos, documentos, comandos e consultas do SEI; `dfp_servidores.sei_sigla`; granularidade do processo; nível de acesso por natureza; modo MANUAL (pacote e checklist); aplicador dos retornos (`app.integracao_aplicar_sei`, assinatura L-05); rotina (catch-up, reconciliação de incerto, blocos, petição J1, polling) |

**Código compartilhado.** `supabase/functions/_shared/integracao/` (contrato, HMAC, autenticação, rede) e `supabase/functions/_shared/sei/` (cliente SOAP 1.1 RPC/encoded sem dependências, leitor de XML sem DTD, contrato do WSDL, executor, descoberta) são usados pelas Edge Functions **e** pelo agente (`agente/src`), sem duas implementações. O pacote do e-Cidade (`agente/sql/dfp_integracao_ecidade.sql`) reproduz a tela oficial de Diversos e é testado contra o dump oficial (variantes 2022 e 2024).

**Revisão independente da 2.14:** 13 achados, todos corrigidos com teste (lista no `CHANGELOG.md`, 2.14.0).
