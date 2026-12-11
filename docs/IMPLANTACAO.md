# Implantação do DFP Campo v2.1 — guia técnico para a prefeitura

Este é o roteiro para a equipe de TI colocar o DFP Campo em **homologação** e depois em **produção**. Faça tudo primeiro em homologação.

| Escolha | Quando usar | Guia |
|---|---|---|
| **A. Nuvem (Supabase gerenciado)** | a prefeitura aceita um serviço gerenciado (região São Paulo, dados no Brasil) e quer menos operação | este documento, §1 a §8 |
| **B. Servidor próprio (Docker no datacenter da prefeitura)** | a política exige hospedagem própria, ou a rede é restrita | `docs/INSTALACAO-SERVIDOR-PROPRIO.md` (o banco, o login e o app são os mesmos; muda só onde rodam) |

O código não tem nenhum município embutido. Tudo o que é local fica em `supabase/municipios/<id>.sql` e `app/municipios/<id>/`:

- nomes oficiais e brasão;
- fuso horário;
- prefixos da numeração;
- bairros;
- tabela de valores por vigência;
- endereço de atendimento.

Para outra prefeitura, siga `docs/NOVO-MUNICIPIO.md`.

## 0. Como o banco é montado (camadas)

| Ordem | Arquivo | O que faz | Onde roda |
|---|---|---|---|
| 1 | `supabase/migrations/20261128000100_dfp_base.sql` | esquema-base **genérico**: tabelas, RLS, funções, gatilhos, buckets. Idempotente | sempre |
| 2a | `supabase/municipios/<id>.sql` | dados **públicos** do município | homologação e produção |
| 2b | `supabase/seed.sql` | **município de demonstração** com dados fictícios e logins com senha conhecida | **só** em demonstração; nunca na prefeitura |
| — | `supabase/legado/migrar_v1.sql` | só se já existir um banco da **v1** com dados: informa o município dos dados antigos e roda 1 + 2a | uma vez, na migração da v1 |

**Mudanças futuras** entram como **novos** arquivos em `supabase/migrations/` (ex.: `20270115000100_ajuste_x.sql`). Nunca edite um arquivo já aplicado em produção. O `supabase db push` e o `deploy/atualizar.sh` aplicam só os novos.

> **Se a v1 já está com dados reais:** as políticas da v1 (`using (true)`) deixam o banco aberto a qualquer pessoa que tenha o HTML. Rode a migração (§2, caso v1) o quanto antes. Depois dela o app v1 para de gravar: combine a janela de troca com a equipe.

## 1. Dois projetos (homologação e produção)

- Crie `dfp-homologacao` e `dfp-producao` na região **South America (São Paulo)**.
- Cada um tem seu `config.js` (§6). Homologação **nunca** aponta para o banco de produção.

## 2. Banco

1. Faça backup (Database → Backups, ou `pg_dump`).
2. Aplique o esquema e o município. Escolha **um** dos caminhos:

   ```bash
   # com Supabase CLI (recomendado)
   npx supabase link --project-ref <REF>
   npx supabase db push                                   # aplica supabase/migrations/
   psql "$DATABASE_URL" -f supabase/municipios/niteroi-rj.sql
   ```

   **Sem terminal:** gere `build/instalar_niteroi-rj.sql` com `bash scripts/montar-sql.sh instalar niteroi-rj` e cole no SQL Editor.

   **Banco da v1 com dados:**

   ```bash
   psql "$DATABASE_URL" -v municipio=niteroi-rj -f supabase/legado/migrar_v1.sql
   ```

   Sem psql, use `bash scripts/montar-sql.sh legado niteroi-rj` e cole o arquivo gerado no SQL Editor.

   O que a migração da v1 faz:
   - migra `dfp_usuarios` → `dfp_servidores` **sem senhas**, apaga os hashes antigos e fecha a tabela;
   - fecha o bucket público `dfp_despachos`. Só a chefia **do município da v1** lê os PDFs antigos; os documentos da v1 continuam validáveis por número + código;
   - avisos `WARNING` de números duplicados indicam colisões da numeração local da v1. Corrija e rode de novo para criar os índices únicos;
   - se o banco tiver dados da v1 e você esquecer o município, a migração **para** com uma mensagem clara e não grava nada.
3. **Diretório de servidores:**
   - **Banco novo:** cadastre o 1º administrador direto no banco:

     ```sql
     insert into public.dfp_servidores (id, tenant_id, nome, matricula, coord, role, email)
     values ('u_admin1', 'niteroi-rj', 'NOME COMPLETO', '1.234.567-8', 'Direção Geral', 'admin', 'nome@fazenda.niteroi.rj.gov.br');
     ```

     Os demais servidores são cadastrados pelo próprio app (Administração → Equipe). Se houver uma carga inicial confidencial (planilha de servidores), rode-a **depois** do arquivo do município. Ela tem dados pessoais: não publique nem versione.
   - **Banco migrado da v1:** os servidores já vieram de `dfp_usuarios`. Confira quem é `admin`.
4. **Testes do banco** (opcional, num Postgres **local**, nunca no projeto real):

   ```bash
   supabase/tests/rodar_testes.sh
   ```

   São 3 cenários de instalação e 74 verificações de segurança (na v2.14.0, os arquivos de teste 01 a 19 somam 972 verificações com o banco recriado do zero).

## 3. Autenticação (Authentication)

| Configuração | Valor |
|---|---|
| Provedor E-mail | ativo, com **Confirm email** ligado |
| Allow new users to sign up | **Ligado**. O 1º acesso cria o usuário, e o gatilho do banco recusa qualquer e-mail que não esteja em `dfp_servidores`. Alternativa: desligar e convidar pelo painel |
| Templates **Magic Link** e **Confirm signup** | o conteúdo de `supabase/templates/codigo-acesso.html` (o app pede o código `{{ .Token }}`) |
| Site URL / Redirect URLs | `https://dfp.niteroi.rj.gov.br/` (e a URL de homologação no outro projeto) |
| Senha | mínimo 10 caracteres, letras + números; ativar *Leaked password protection* (plano Pro) |
| **SMTP próprio** | **obrigatório em produção**. O SMTP embutido do Supabase envia poucos e-mails por hora. Use o SMTP institucional ou um provedor (Resend, SES) com SPF/DKIM no domínio da prefeitura |
| Sessão | expiração do JWT: 1 h; rotação do refresh token: ligada |

## 4. Edge Functions

```bash
npx supabase functions deploy ler-documento validar-documento despachar-webhooks monitorar-leis verificar-assinatura email-eventos confirmar-recebimento leis-ia sei-retorno ferias conferir-qsa
npx supabase secrets set \
  DFP_AMBIENTE=producao DFP_ALLOWED_ORIGINS="https://dfp.niteroi.rj.gov.br" \
  DFP_IA_PROVEDOR=anthropic ANTHROPIC_API_KEY=... ANTHROPIC_MODEL=claude-opus-5-5 \
  DFP_EMAIL_PROVEDOR=resend RESEND_API_KEY=... DFP_EMAIL_FROM="Fiscalização de Posturas <nao-responda@fazenda.niteroi.rj.gov.br>" \
  DFP_CRON_SECRET="$(openssl rand -hex 32)"
```

Em homologação:

```
DFP_AMBIENTE=homologacao DFP_EMAIL_SANDBOX_PARA=caixa-de-teste@fazenda.niteroi.rj.gov.br
```

Para não gastar IA, use também `DFP_IA_PROVEDOR=simulado`.

> **v2.14.0:** publique também `integracao-fila`, `integracao-retorno`, `integracao-pdf` e `sei-direto` (novas) e de novo `despachar-webhooks` e `sei-retorno` (alteradas). Variáveis novas e agendamentos: seção **v2.14.0**, abaixo.

- O `supabase/config.toml` já define `verify_jwt`. `validar-documento`, `despachar-webhooks` e `monitorar-leis` ficam públicas: a primeira por natureza, as outras protegidas pelo segredo do cron (`x-dfp-cron-secret`). Agende `monitorar-leis` 1x por dia (`supabase/nuvem/agendar-monitor-leis.sql` no Supabase hospedado; `deploy/agendar-webhooks.sh` em servidor próprio). Ela só precisa alcançar os sites oficiais de legislação cadastrados. `ler-documento` exige sessão de servidor.
- **Provedores simulados** (`DFP_IA_PROVEDOR=simulado`, `DFP_EMAIL_PROVEDOR=simulado`) servem para demonstração e homologação. As funções **recusam** o modo simulado quando `DFP_AMBIENTE=producao`.
- **IP no validador:** por padrão as funções usam `cf-connecting-ip`, `x-real-ip` ou o 1º valor de `x-forwarded-for`. Atrás de outro proxy, defina `DFP_IP_CABECALHO` com o cabeçalho que **o seu** proxy preenche.
- Use a **API paga do Gemini**. Os termos do Google para serviços pagos dizem que prompts e respostas não são usados para melhorar produtos. Confirme isso na contratação, porque o tema entra no RIPD.

## 5. Fila de webhooks (opcional, só se houver integração com SEI/BIC/outros)

1. Ative as extensões `pg_cron` e `pg_net`.
2. Guarde o `DFP_CRON_SECRET` no Vault.
3. Rode `supabase/sql/agendar_webhooks.sql`.

Os receptores validam o cabeçalho:

```
X-DFP-Assinatura: t=<unix>,v1=<HMAC-SHA256(segredo, "t.corpo")>
```

A v2.1 reserva os eventos de forma atômica. Eventos interrompidos voltam à fila em 5 minutos; após 8 falhas vão para `DEAD_LETTER`.

Desde a v2.14.0, a fila serve só conectores no modo **PUSH** (os do e-Cidade e do SEI no modo PULL são puxados pelo agente), e o despachante classifica as respostas: 2xx e 409 = entregue; 400/422 = `DEAD_LETTER` na hora; 401/403 = conector pausado (pendência no painel); 404, 408, 425, 429, 5xx e falha de rede = nova tentativa. O destino é conferido pelo texto e pelo DNS: endereço local ou privado só com `DFP_WEBHOOK_REDE_INTERNA=sim`. Para o e-Cidade e o SEI, rode também `supabase/sql/agendar_integracao.sql` (seção v2.14.0).

## 6. Publicação do app

1. Publique a pasta `app/` em um **domínio oficial** (ex.: `dfp.niteroi.rj.gov.br`) com HTTPS. O validador público e o QR Code dependem disso: um validador fora do domínio da prefeitura pode ser clonado para fraude.
2. Crie o `config.js` do ambiente a partir de `app/config.exemplo.js` com:
   - `supabaseUrl` e a chave **publishable/anon**;
   - `ambiente`;
   - `tenantPadrao` (id do município);
   - `dominioEmail`;
   - `validacaoBaseUrl`.

   O `config.js` que vem no pacote aponta para o protótipo local.
3. As bibliotecas vêm **no pacote** (`app/vendor/`) e o CSS é compilado (`scripts/compilar-css.sh`). O app não depende de CDN para abrir. Exceções sob demanda: importação/exportação de planilhas (SheetJS) e OCR (modelo de idioma do Tesseract).
4. Cabeçalhos de segurança:
   - Cloudflare Pages / Netlify: o arquivo `app/_headers` já vem pronto. Troque `SEU-PROJETO`.
   - nginx: use `deploy/app/nginx.conf`, que já evita a armadilha do `add_header` por `location`.
   - A CSP começa em *Report-Only*. Passe para obrigatória depois de 1–2 semanas sem violações.
5. No app, entre como admin → **Administração → Município** e confira:
   - nomes oficiais;
   - fuso;
   - bairros;
   - endereço de atendimento;
   - URL oficial do validador.

## 7. Teste de aceite (homologação)

- [ ] 1º acesso de um fiscal: código por e-mail, definição de senha e entrada.
- [ ] E-mail fora do diretório é recusado.
- [ ] Fiscal só vê as próprias fichas **e só abre os PDFs e fotos delas**. Coordenador vê a coordenação dele. Diretor e admin veem tudo.
- [ ] Emitir uma intimação online: número no padrão do município (ex.: `INT-AAAA-NNNN`), PDF com o brasão e os nomes oficiais, registro no validador.
- [ ] Modo avião: emitir um auto. O número sai definitivo. Ao voltar a rede, o documento é registrado com o **mesmo** número.
- [ ] Validador público (QR Code com `&m=<município>`): sem código não valida; com o código, mostra dados mínimos e o link temporário do PDF. Errar o código de propósito em **outro** aparelho **não** bloqueia quem tem o código certo.
- [ ] Envio por e-mail em homologação: vai só para a caixa de teste (sandbox).
- [ ] Multa no auto: o valor é o da **vigência na data do fato**. Teste uma data de outro ano.
- [ ] Admin → **Verificar integridade** da trilha: "Trilha íntegra".
- [ ] Sair: o aparelho fica sem cache de fichas e sem diretório.

## 8. Operação

- **Aparelho perdido:**
  1. Desative o servidor (Administração → Desativar).
  2. Revogue as sessões dele no painel Auth.
  3. Inutilize as faixas de talão abertas com `select public.dfp_inutilizar_reserva('<id>', 'aparelho extraviado');`.
- **Talões:**
  - `select public.dfp_relatorio_talao();` (chefia) lista as faixas, os números usados e os **não usados**;
  - `select public.dfp_inutilizar_faixas_vencidas();` (admin) inutiliza, com motivo registrado, as faixas mais antigas que `numeracao.talao_validade_dias` (padrão 45). Assim a série oficial não fica com "buracos" sem explicação. Rode mensalmente.
- **Webhooks:** acompanhe eventos `DEAD_LETTER` em `dfp_eventos_saida`.
- **Trilha de auditoria:** verifique a integridade uma vez por mês e exporte a trilha para o arquivo institucional. A tabela é append-only, mas um superusuário ainda pode truncá-la.
- **Novo ano / nova resolução de valores:** inclua linhas novas em `dfp_tabela_valores` com a nova vigência e atualize `vigencias`/`ref_values` na base jurídica do app (`docs/NOVO-MUNICIPIO.md` §4). Nunca altere valores antigos.
- **Rollback:** restaure o backup do §2. A v1 continua utilizável a partir do backup.


## v2.3 — Assinatura digital conferida pelo servidor e e-mail com aviso de entrega

### Assinaturas digitais (gov.br / ICP-Brasil)
- O app não registra mais PDF assinado sozinho: a função `verificar-assinatura` baixa o arquivo do armazenamento, calcula o SHA-256 no servidor e confere **integridade** (resumo assinado × bytes do /ByteRange), **cobertura** (nada acrescentado depois da assinatura), **vínculo** (o PDF assinado contém, byte a byte, o PDF emitido), **validade do certificado** na data da assinatura, **cadeia** até raiz confiável e **assinante = fiscal responsável**. Recusado → o arquivo é apagado e o motivo volta para a tela. Cada verificação fica em `dfp_verificacoes_assinatura` (só acrescenta, com hash) e na auditoria.
- **Raízes de confiança:** baixe os certificados raiz das fontes oficiais (repositório da AC Raiz do ITI para ICP-Brasil; cadeia da AC do Governo Federal para assinaturas gov.br), **confira a impressão digital SHA-256 publicada pelo ITI** e gere o arquivo: `bash scripts/instalar-raizes.sh <arquivos .crt>`; depois publique de novo a função. Alternativa: segredo `DFP_RAIZES_CONFIANCA_PEM`.
- `DFP_ASSINATURA_EXIGIR_CADEIA` (padrão `sim` em produção): sem raízes configuradas, a assinatura é recusada em produção; em demonstração fica "íntegra, cadeia não conferida".
- `DFP_ASSINATURA_EXIGIR_ORIGINAL` (padrão `sim`): exige assinatura incremental (o assinador gov.br e os assinadores ICP-Brasil usuais acrescentam a assinatura sem regravar o arquivo). Só use `nao` se o assinador adotado regravar o PDF.
- **Não consultado:** revogação (LCR/OCSP) e carimbo de tempo de terceiros — o resultado registra `revogacao_consultada: false`.

### E-mail oficial
- Envio pelo servidor com: 1 destinatário validado, texto sem caracteres de controle (sem injeção de cabeçalho), anexo conferido com o hash registrado (envio bloqueado se divergir), resumo SHA-256 no corpo, aviso anti-golpe, `reply_to` do município, cabeçalhos de pedido de confirmação de leitura, chave de idempotência (sem duplicidade) e limites (3 por documento e 10 por endereço a cada 24 h).
- **Aviso de entrega:** na Resend, Webhooks → endpoint `https://<API>/functions/v1/email-eventos`, eventos `email.sent`, `email.delivered`, `email.delivery_delayed`, `email.bounced`, `email.complained`, `email.failed`. Copie o segredo `whsec_…` para `RESEND_WEBHOOK_SECRET`. Os avisos são aceitos só com assinatura válida e até 5 minutos de idade; repetidos não duplicam. Abertura/clique não são rastreados (LGPD).
- **Confirmação de recebimento:** o e-mail traz um link `?confirmar=<token>` (256 bits, uso único, 60 dias; no banco só o SHA-256). A página do app mostra o documento e só registra quando o contribuinte toca em **Confirmo que recebi** (robôs que abrem links não confirmam). Ficam gravados data, hora, IP e navegador.
- **Domínio do remetente:** configure SPF, DKIM e DMARC (`p=quarantine` ou `p=reject`) do domínio de `DFP_EMAIL_FROM` no provedor de DNS da prefeitura.
- Servidor próprio: a URL de `email-eventos` precisa ser alcançável pela Resend (só esse caminho, por HTTPS).

### Correção importante
- As chamadas do app às funções de IA e de e-mail iam com a chave pública no lugar da sessão do usuário e eram recusadas pelo servidor. Agora vão com o token da sessão.


### Suporte ao usuário (chatbot por município)
- Manual completo: `docs/MANUAL-COMPLETO.md` (cada seção ### vira um item da base do chatbot).
- Base do chatbot de um município: `python3 scripts/gerar-base-chatbot.py --municipio <id> [--base <base-juridica.json do município>]` → `build/chatbot/<id>.json` (manual + catálogo de infrações com os artigos citados + valores por vigência + índice das normas). Carregue no chatbot como base de perguntas e respostas (no MyChatBot: base de conhecimento FAQ) e gere de novo quando o manual ou a legislação mudar (o monitor de leis avisa).
- No app: Administração → Município → **Endereço do chat de suporte** (https). O botão **Falar com o suporte** (Ajuda) abre o chat do município do usuário em outra aba; antes do login vale o `suporteChatUrl` do `config.js` (`preparar-publicacao.sh --suporte https://…`). O app não envia nenhum dado ao chat e o chatbot não acessa o sistema.
- O chatbot é um serviço de terceiro: oriente a não enviar senhas, códigos ou dados de contribuintes (as instruções do assistente já recusam) e registre o serviço no inventário LGPD do município.

## v2.4 — SaaS, Fase 1 (planos, módulos, multi-fiscalizações e Central de Legislação)

1. **Banco:** aplique `supabase/migrations/20261201000100_saas_fase1.sql` (depois das anteriores) e rode de novo o arquivo do município (`supabase/municipios/<id>.sql`): ele preenche IBGE e preferências de tela e, no caso de Niterói, o plano **Personalizado (Sem Cobrança)** com todos os módulos. Município sem essa parte nasce no **Essencial em avaliação de 30 dias**.
2. **Administrador da plataforma** (quem vê o assunto *Plataforma*): só pelo SQL Editor, com o id do usuário no Auth:
   ```sql
   insert into public.platform_admins (user_id) select id from auth.users where email = 'pessoa@exemplo.gov.br';
   ```
   (para tirar: `delete from public.platform_admins where user_id = …`). Não há tela para isso, de propósito.
3. **Edge Function nova:** `npx supabase functions deploy leis-ia` (`verify_jwt = true`). Usa `ANTHROPIC_API_KEY` (busca na web e classificação); sem chave, a classificação usa o classificador por palavras-chave e a busca automática fica indisponível (em demonstração gera um item *[SIMULAÇÃO]* para testar a fila). Opcional: `LEIS_IA_MAX_BUSCAS` (padrão 6 pesquisas por busca).
4. **Leis do pacote do município → tabelas normativas** (opcional, recomendado): `bash scripts/montar-sql.sh leis <id>` → `build/leis_<id>.sql` → SQL Editor. Idempotente. As normas entram em vigor (já conferidas); leis novas seguem pela Central, sempre pela fila de aprovação.
5. **Publicação do app:** a base jurídica saiu do núcleo do app e mora no pacote do município (`app/municipios/<id>/base-juridica.json`), indicada em `tenants.settings.base_juridica_url` (ou no `config.js`). `preparar-publicacao.sh` já faz isso.
6. **Conferência rápida:** `select slug, plan_id, status, trial_ends_at from public.tenants;` e, logado como usuário do município, `select public.get_my_entitlements();`.
7. **O que muda para quem usa:** módulos fora do plano somem da tela e são recusados pelo servidor; município suspenso/cancelado/avaliação vencida não opera (mensagem na tela de login). Tudo o que muda no comercial fica em `feature_audit_log` (não apagável).

## v2.5 — Fase 2: usuário de testes (sandbox) e fim do Modo Teste

1. **Banco:** aplique `supabase/migrations/20261202000100_fase2_sandbox.sql`. Ela instala a trava em todas as tabelas do esquema public. **Toda migração futura que criar tabela deve terminar com** `select app.instalar_trava_sandbox();`.
2. **Usuário de testes:** SQL Editor → `supabase/nuvem/usuario-sandbox.sql` (troque município, login e senha nas três linhas marcadas, se quiser). Login no app: só o usuário (ex.: `mplaranja`); o app completa com `@sandbox.dfp-campo.test` (outro domínio: `dominioLoginCurto` no `config.js`).
3. **Funções:** publique de novo as que usam `_shared/comum.ts` (`ler-documento`, `verificar-assinatura`, `leis-ia`, `despachar-webhooks`) — elas passam a recusar o sandbox.
4. **Senha provisória:** ao criar uma conta com senha definida pela TI, marque `raw_user_meta_data = {"trocar_senha": true}`; o app exige a troca no 1º acesso.
5. **Conferência:** como o usuário de testes, nada do município aparece além do próprio cadastro, dos valores e da base jurídica; qualquer gravação responde *ambiente de testes (sandbox)*.

## v2.6 — Fase 3: documentos fiscais com regras jurídicas nativas

1. **Banco:** aplique `supabase/migrations/20261203000100_fase3_documentos.sql` (termina com `select app.instalar_trava_sandbox();`).
2. **Funções:** publique de novo `ler-documento` (IA com a natureza de cada documento e as hipóteses do auto).
3. **Numeração:** os novos talões usam os prefixos `NOT` e `TO` (ou os definidos em `dfp_tenants.numeracao.prefixos`).
4. **Preferências:** Administração → Município → *Preferências de campo* (prazos, feriados, fluxo de assinatura, modelo do despacho, pesos da produtividade).
5. **Atenção jurídica:** confira com a procuradoria a contagem dos prazos (corridos x úteis) e os feriados municipais antes de usar em produção.

## v2.7 — Fase 4: Demandas por Fiscal e Painel do Gestor

1. **Banco:** aplique `supabase/migrations/20261204000100_fase4_painel_gestor.sql` (colunas e índices novos em `dfp_demandas`, carga inicial sem disparar gatilhos de versão; termina com `select app.instalar_trava_sandbox();`).
2. **Funções:** nenhuma Edge Function muda nesta versão.
3. **Plano:** a tela aparece para a chefia com o módulo `painel_gestor`; os status de férias só com `escalas_ferias`.

### Registro — projeto de demonstração (30/11/2026)
- App 2.7.0 publicado no Cloudflare Pages (projeto `dfp-demo`), apontando para o Supabase de demonstração.
- Banco com as Fases 1 a 4; Niterói e São Paulo com dados fictícios (`supabase/nuvem/demo-niteroi-sao-paulo.sql`); base jurídica de Niterói importada (5 normas, 1.034 dispositivos).
- Publicação fora de um proxy corporativo: `npx wrangler@3 pages deploy build/publicar/dfp-demo --project-name dfp-demo` (token com *Cloudflare Pages: Edit*), ou envio do `.zip` no painel.

## v2.8 — Fase 5: módulos estratégicos

1. **Banco:** aplique `supabase/migrations/20261205000100_fase5_modulos.sql` (cria o cadastro de alvos e preenche os existentes; termina com `select app.instalar_trava_sandbox();`).
2. **Funções:** nenhuma Edge Function muda. O portal público usa duas funções do banco liberadas ao papel `anon` (`dfp_portal_consultar`, `dfp_portal_enviar`), protegidas pelo token de 128 bits e limite de 5 envios/dia por documento.
3. **Tributário:** para o lançamento automático, cadastre um conector **"Sistema tributário (multa definitiva)"** (tipo `TRIBUTARIO`) — ou `ECIDADE`, ou "Cadastro BIC / REGIN / e-Cidade" que assine `multa.definitiva`/`multa.*`. Desde a v2.13.1, conectores genéricos (webhook) **não recebem** a multa definitiva, e o lançamento é recusado se nenhum conector do tributário a receber.
4. **Prescrição:** o padrão é 1.095 dias parado; ajuste em `tenants.settings.prescricao_intercorrente_dias` conforme a lei municipal. **Mudou na v2.14.0:** sem lei municipal de prescrição intercorrente cadastrada (`cobranca.fundamento.lei_prescricao_intercorrente`), o painel não mostra mais "PRESCRITO", só o alerta de razoável duração (STJ, Tema 1.294). Ver `docs/PARAMETROS-JURIDICOS.md`, seção 9.
- 2.8.0 publicada (Fases 4 e 5 aplicadas no Supabase de demonstração; migração da Fase 5 aplicada a partir do arquivo do repositório).

## v2.9 — Fase 6: férias com CI de dupla assinatura

1. **Banco:** aplique `supabase/migrations/20261206000100_fase6_ferias.sql`.
2. **Função:** publique a Edge Function **`ferias`** (`verify_jwt = false`; ela confere a sessão do servidor ou o `DFP_CRON_SECRET`). E-mail pelo mesmo provedor do envio de documentos (`RESEND_API_KEY`, `DFP_EMAIL_FROM`); sem chave, o envio fica **SIMULADO** e registrado.
3. **Avisos D-1:** rode `supabase/nuvem/agendar-alertas-ferias.sql` (sino no app, todo dia às 07:07). Para os e-mails dos avisos, descomente a 2ª parte com o `DFP_CRON_SECRET`.
4. **Limites:** cada coordenação define o máximo de servidores de férias ao mesmo tempo na aba Férias (ou `tenants.settings.ferias_limites`).

- 2.9.0 publicada (Fase 6 aplicada no Supabase de demonstração; função `ferias` publicada; agendamento `dfp-ferias-alertas` ativo; teste real: CI-2026-0001 emitida com as duas assinaturas, e-mail SIMULADO por falta de chave do provedor).

## v2.9.1 — Fase 7: checklist ponta a ponta

Sem mudança de banco nem de Edge Function: só o app (barra de fiscalização abaixo do menu e limpeza de textos). Relatório e roteiros de conferência na nuvem: `docs/RELATORIO-FASE7.md` e `tests/nuvem/`.
- 2.9.1 publicada; checklist da Fase 7 aprovado no Supabase de demonstração (Niterói com Obras, Meio Ambiente e Vigilância Sanitária ativas; Tributos "a desenvolver").

## v2.10 — Entrega e ciência depois da emissão; assinatura juridicamente válida

1. **Banco:** aplique, nesta ordem, `supabase/migrations/20261207000100_entrega_ciencia_parte1.sql` e `20261207000200_entrega_ciencia_parte2.sql`.
   Documentos antigos são preservados: a ciência marcada no modelo anterior fica identificada como `LEGADO_*`.
2. **Funções:** publique de novo `ler-documento` (e-mail só de documento assinado + trilha da entrega), `confirmar-recebimento` (QR presencial, WhatsApp e gov.br do recebedor) e `verificar-assinatura`. Publique também a nova **`sei-retorno`** (`verify_jwt = false`; segredo `DFP_SEI_SEGREDO` compartilhado com o middleware do SEI).
3. **Agendamento:** na v2.10 era `supabase/nuvem/agendar-ciencia-tacita.sql`. **Substituído na v2.11** por `supabase/nuvem/agendar-eletronico-sem-confirmacao.sql` (a ciência tácita foi extinta; veja a seção v2.11).
4. **Município:** revise Administração → Preferências conforme `docs/PARAMETROS-JURIDICOS.md` (na v2.11 as opções de ciência tácita e de WhatsApp como ciência deixaram de existir).
5. **Talão:** aplique também `20261207000300_talao_limite.sql` (faixas inutilizadas pela chefia deixam de contar no limite diário de reservas).
- 2.10.0 publicada no projeto de demonstração: as três migrações foram aplicadas, as funções `ler-documento`, `confirmar-recebimento`, `verificar-assinatura` e `sei-retorno` publicadas e o agendamento `dfp-ciencia-tacita` ficou ativo (removido pela migração da v2.11).
  - Conferência real (`tests/nuvem/checklist_entrega.py`): INT-2026-0161 (fictícia) foi emitida, assinada (simulada), entregue pessoalmente e confirmada pelo QR Code com o CPF; o CPF errado foi recusado; ciência em 30/11/2026, prazo até 10/12/2026.
  - As faixas de talão reservadas pelos logins de teste automatizados foram inutilizadas pela coordenação, com motivo registrado.

## v2.14.5 — Importação: ficha sem data entra como "data não informada"

**Banco primeiro:** aplique `supabase/migrations/20261218000100_importacao_sem_data.sql` (depende da `20261217000100`; reaplicável) **antes** de publicar o app 2.14.5.

1. **O que muda:** a linha de "fichas" sem data legível (e sem "data padrão") deixa de ser recusada. A ficha entra com a data vazia e a marca `dataNaoInformada` no corpo, e o app mostra **data não informada**.
2. **Carimbos:** essa ficha entra **sem** `distribuida_em`, `campo_inicio_em` e `concluida_em`. Por isso não conta em período nenhum (painel e produtividade) e fica fora do regime da assinatura do relatório. O gatilho `dfp_demandas_zy_importacao` passa a rodar também no **UPDATE**, e só nas fichas com essa marca: mantém nulos os carimbos cujo evento já tinha ocorrido. Sem isso, a validação pela chefia ou a sincronização daria à ficha a data do dia da edição. Um evento novo, como redistribuir para outro fiscal, carimba normalmente.
3. **App:** o botão antigo **Importar XLSX** sai da tela Empresas, porque vistorias, empresas e documentos entram por **Importar planilha…**. Na Distribuição, ele passa a se chamar **Importar demandas (planilha)** (só demandas novas para distribuir). Ali, uma linha com fiscal informado e não encontrado na equipe não entra e aparece na prévia. Antes, ela ia em silêncio para o primeiro fiscal da lista.
4. **Conferência:** `select count(*) from dfp_demandas where payload->>'dataNaoInformada' = 'true' and concluida_em is not null;` deve dar **0**.

## v2.14.3 — Importar planilhas (empresas, fichas antigas e documentos em papel)

Tela do gestor em **Empresas › Importar planilha…** (XLS, XLSX, CSV). **Banco primeiro:** aplique `supabase/migrations/20261217000100_importacao_planilhas.sql` **antes** de publicar o app. A migração é reaplicável e **não depende** da assinatura do relatório (`20261216000100`): pode ir antes dela; quando a assinatura for aplicada, as fichas já importadas continuam fora do regime (concluídas antes da vigência).

1. **O que a migração cria:** colunas `endereco`, `bairro` e `origem` em `dfp_alvos`; a função `public.dfp_importar_lote` (só chefia; 500 linhas e 3 MB por chamada; uma trava por município); o gatilho `dfp_demandas_zy_importacao`, que só age dentro da importação e mantém a ficha antiga fora do regime da assinatura (`concluida_em` = data da vistoria, anterior à vigência).
2. **A carga real não é feita pela migração.** Depois de publicar, a chefia de Niterói abre **Empresas › Importar planilha…**, sobe o relatório consolidado de vistorias, escolhe a aba "Todas as Vistorias" (as abas por fiscal repetem as mesmas linhas; o app descarta a repetição), usa **Conferir** e só então **Importar**. Fichas entram **Pendentes**, com número `IMP-…` (ou o da planilha), e a empresa de cada uma entra no banco de empresas.
3. **Pontos de atenção:** (a) o resolvedor de empresas do banco, que já existia, regrava a razão social do alvo a cada ficha — a importação de **empresas** não sobrescreve, a de **fichas** sim, como qualquer ficha nova; (b) linhas sem data entram como **data não informada** desde a 2.14.5 (ou com a "data padrão", marcada como estimada, se o gestor a informar); (c) fiscal não encontrado pela matrícula/nome, ambíguo, ou data futura/posterior à vigência da assinatura é recusado; (d) a trilha `IMPORTACAO_PLANILHA` guarda só contagens.
4. **LGPD:** a planilha tem CPF de pessoas físicas, nomes e matrículas. Não a versione nem a anexe a e-mail; os testes do repositório usam apenas dados fictícios.
5. **Sem a biblioteca de planilhas** (SheetJS carregada da CDN, como no importador atual), só CSV funciona; em servidor próprio sem internet, use CSV ou hospede a biblioteca.
6. **Conferência depois de publicar:** importe um CSV de 2 linhas fictícias em **Conferir** (nada deve aparecer no banco) e depois em **Importar**; `select count(*) from dfp_alvos where origem is not null;`. **Reversão:** as fichas importadas têm id `imp_…` e número `IMP-…` e podem ser removidas por esse padrão (faça backup antes); a migração não derruba tabelas.

## v2.14.2 — Assinar e gerar relatório (Fase 0.6)

Assinatura eletrônica **interna** do relatório da ficha, trava da ficha assinada e pedido de alteração (`docs/fases/FASE_0_6.md` e `docs/fases/FASE_0_6_CONTRATO.md`). **Banco e app vão juntos, nesta ordem:**

1. **Banco primeiro:** aplique `supabase/migrations/20261216000100_assinatura_relatorio.sql` **antes** de publicar o app. O app 2.14.2 com o banco antigo continua gerando o PDF, mas só como rascunho NÃO ASSINADO; o app 2.14.1 com o banco novo esbarra na trava das fichas assinadas.
   - A migração cria a **pimenta** das senhas de assinatura em `app.segredos` (`dfp_assinatura_pepper`). **Inclua `app.segredos` no backup** e trate o backup como sigiloso (cifrado, acesso restrito): com o banco inteiro, a pimenta e os resumos vão juntos. Restaurar um backup sem ela invalida todas as senhas de assinatura: cada servidor cria outra (com a senha de login, e a chefia libera) e as assinaturas já feitas continuam válidas.
   - **Expurgo das tentativas de senha (LGPD, 90 dias):** onde há `pg_cron` (nuvem), a própria migração agenda o job diário `dfp-assinatura-tentativas-expurgo` (03:27 UTC; reaplicar não duplica). Sem `pg_cron` (servidor próprio), as tentativas antigas de cada servidor saem a cada conferência de senha dele; para o expurgo geral, rode de tempos em tempos, como dono do banco: `select public.dfp_srv_assinatura_tentativas_expurgar();`. Conferência na nuvem: `select jobname, schedule, active from cron.job where jobname = 'dfp-assinatura-tentativas-expurgo';`.
   - A vigência começa na aplicação da migração (`app.assinatura_vigencia()`): fichas concluídas antes dela continuam validáveis sem assinatura; as concluídas depois seguem **assinar → validar**, garantido pelo banco para qualquer acesso (app 2.14.1 ainda instalado, chamada direta à API). A chefia que tentar validar uma ficha concluída na vigência e ainda não assinada recebe "o relatório desta ficha ainda não foi assinado pelo fiscal"; a devolução ("Não Validada") e a validação de ficha ainda não concluída continuam como antes.
2. **Senha de assinatura — criar, liberar, trocar** (revisão de segurança 1, A1):
   - **Criar** (primeira vez ou depois de zerada) pede a senha de login; a senha nasce **aguardando liberação** e só assina depois que a chefia imediata, a direção ou a administração a **libera** (Menu › Assinaturas da equipe), depois de confirmar com o servidor, pessoalmente ou por telefone, que foi ele quem a criou. A criação avisa o servidor e quem pode liberar (sino de avisos). **Na implantação, combine com a chefia a rodada de liberações** logo depois que os fiscais criarem as senhas.
   - **Trocar** pede a senha de assinatura **atual** (não a de login). Esqueceu: a administração zera e o servidor cria outra, que volta a aguardar liberação.
   - **Recomendado (não obrigatório, não vem ligado no kit):** exigir reautenticação para trocar a senha de login no Auth — no Supabase hospedado, **Authentication › Providers › Email › "Secure password change"**; no servidor próprio, `GOTRUE_SECURITY_UPDATE_PASSWORD_REQUIRE_REAUTHENTICATION=true` no serviço `auth`. Motivo: sem isso, quem tem a sessão de outra pessoa troca a senha de login dela sem saber a atual. Ainda não é o padrão porque o app não trata o fluxo do código (nonce) dessa reautenticação: ligar antes de o app tratar faz "Alterar senha" falhar.
   - **Contas sem senha de login:** a senha de assinatura é criada com a senha de login conferida no servidor (resumo bcrypt do Auth). Conta que só entra por código de e-mail recebe "sua conta ainda não tem senha de login": peça para definir a senha em **Alterar senha** antes. Contas importadas com outro algoritmo de senha também falham fechado até a senha de login ser redefinida.
3. **Só HTTPS, sem registrar corpo de requisição:** a senha de login (ao criar a senha de assinatura) e a senha de assinatura (ao assinar e ao trocar) trafegam no corpo da chamada RPC, que o PostgREST passa ao Postgres como **parâmetro** (`$1`). Não registre corpos de requisição no proxy, no balanceador ou no Kong do servidor próprio. No Postgres:
   - não ligue `log_statement = 'all'` (nem `mod`);
   - **`log_min_duration_statement`**: a conferência da senha (bcrypt) leva cerca de 0,25 s; se o limiar estiver ligado e abaixo disso, o comando vai para o log **com os parâmetros** (`parameters: $1 = '{... "senha": ...}'`);
   - **`auto_explain`** com `auto_explain.log_parameter_max_length` diferente de 0 (o padrão do PG16 registra os parâmetros) também grava a chamada;
   - onde puder, defina para o papel do PostgREST: `alter role authenticator set log_parameter_max_length = 0; alter role authenticator set log_parameter_max_length_on_error = 0;` (e `auto_explain.log_parameter_max_length = 0` se usar o `auto_explain`). No Supabase hospedado, confira na configuração do banco que o registro de comandos lentos não está ligado com parâmetros.
4. **App:** publique o pacote 2.14.2 (`config.js`, `novidades.json` e o cache do `sw.js` já na versão). Nada a migrar no aparelho: a situação da assinatura vem sempre do servidor.
5. **Edge Functions:** sem mudança.
6. **Conferência depois de publicar:** com um usuário de teste, crie a senha de assinatura (menu do usuário), **libere-a com outro usuário da chefia** (Assinaturas da equipe), conclua uma ficha fictícia e toque em **Assinar e gerar relatório**; o PDF tem de trazer "Assinado eletronicamente por…" e o código; a ficha tem de abrir só para leitura; `select codigo, versao, situacao, pdf_sha256 is not null from dfp_relatorio_assinaturas order by assinado_em desc limit 1;` mostra a assinatura com o PDF registrado. Avise os fiscais de que cada um precisa criar a sua senha de assinatura antes de assinar, e a chefia de que precisa liberá-las.
7. **Reversão:** o bloco comentado no fim da migração (faça backup antes; apaga assinaturas, pedidos, senhas e os avisos da senha; desagenda o expurgo).

**Itens conhecidos, para fases seguintes** (da revisão de segurança 1; registrados, sem correção nesta versão):

- **Vínculo da conta com o servidor (I5, anterior).** O administrador municipal pode trocar o e-mail de um servidor que ainda não entrou no sistema (o vínculo com a conta é feito no primeiro acesso). Quem controla esse e-mail passa a ser o servidor — e pode criar a senha de assinatura dele (que ainda precisa ser liberada pela chefia). Sugestão: avisar o servidor e auditar a troca de e-mail. **Fase 6** (avisos por e-mail) ou próxima revisão do cadastro.
- **Erros da senha de login na criação da senha de assinatura (I6).** A criação confere a senha de login com limite próprio (5 erros em 15 min por servidor), fora dos limites do Auth; quem tem a sessão pode também bloquear a senha de assinatura da vítima errando a senha atual na troca. Sugestão: avisar o servidor **por e-mail** a cada bloqueio. **Fase 6** (avisos por e-mail).
- **Pimenta no mesmo banco (I4).** `dfp_assinatura_pepper` fica em `app.segredos`, no mesmo banco e no mesmo backup dos resumos: com um backup completo, a senha de um servidor sai por força bruta offline. Aceitável (o backup completo já é comprometimento total), mas **backup cifrado** é obrigatório e está no checklist LGPD (seção F). Mover para o Vault/servidor de segredos: **Fase 6**.
- **Verificador da senha de login no aparelho (B9, anterior).** O app guarda no `localStorage` um verificador PBKDF2 da senha de login (entrada sem rede). Quem copia o armazenamento do aparelho pode testar senhas de login offline. Com a correção A1, a senha de login não basta para assinar (criar exige liberação; trocar exige a senha atual de assinatura). Sugestão: verificador mais caro ou chave não exportável. **Fase do app** (próxima revisão do login offline).
- **Suítes antigas sob a regra "assinar → validar" (I2).** Com a vigência em "agora", as suítes SQL 19 e 20 passam; a 09 (linha 65) e a 16 (linha 360) param onde a chefia valida ficha concluída na própria suíte sem assinatura — exatamente a regra 7. Nenhuma rotina do servidor valida fichas sozinha. A bateria continua rodando 02–21 no regime antigo.

## v2.14.1 — Correções urgentes (Fase 0.5)

Versão de correção, sem funcionalidade nova (`docs/fases/FASE_0_5.md`). **Banco e app vão juntos:** aplique a migração antes de publicar o app.

1. **Banco:** aplique `supabase/migrations/20261215000100_correcoes_urgentes.sql`. Ela é idempotente e traz no fim o bloco de reversão, comentado. As recusas novas são:
   - ficha com fiscal, autor ou coordenação de outro município, também por gravação direta na API;
   - identificador de ficha ou de documento fora do formato `^[A-Za-z0-9_.:-]{1,120}$`, só em gravação nova;
   - número da ficha (até 60 caracteres) e referência (até 200) com quebra de linha, caractere de controle ou de direção de texto;
   - latitude e longitude da ficha que não sejam número (número JSON ou texto como `-22.9034`), ou fora da faixa (-90 a 90 e -180 a 180);
   - fiscal mudando a coordenação de uma ficha existente (levar a ficha para outra coordenação é com a direção ou a administração).

   Todas valem só para valor **novo**: registros antigos fora do formato continuam como estão e editáveis. **Aviso da migração:** se houver dados antigos fora do formato, ela emite um `WARNING` (não bloqueia) com cinco contagens:
   - fichas e documentos com **identificador** fora do padrão;
   - fichas com **número da ficha** e fichas com **referência** fora do padrão (quebra de linha, caractere de controle ou longo demais; confere a coluna e o payload);
   - fichas com **latitude/longitude** que não é número.

   Para ver as contagens de novo: `select app.registros_fora_do_padrao();` (como dono do banco). As consultas que listam cada registro estão na seção 1a da própria migração. O app 2.14.1 mostra esses dados antigos com segurança (coordenada que não é número aparece como "Não informado") e o "Criar Retorno" copia número e referência numa linha só.
2. **Agendamento básico (toda instalação):** o expurgo diário da telemetria de erros do app (`dfp-erros-cliente-expurgo`, 03:17, retenção de 90 dias) é agendado:
   - **Nuvem com `pg_cron`:** pela própria migração. Também está em `supabase/nuvem/agendar-eletronico-sem-confirmacao.sql`, `supabase/sql/agendar_webhooks.sql` e `agendar_integracao.sql`. Rodar qualquer um de novo não duplica o job.
   - **Servidor próprio:** pelo `deploy/instalar.sh` e pelo `deploy/atualizar.sh`, via `bash deploy/agendar-webhooks.sh basico` (ver `docs/INSTALACAO-SERVIDOR-PROPRIO.md`, §9). Ele só mexe na linha desta instalação (marcada com `# dfp:expurgo-erros <pasta da instalação>`; a de outra instalação do DFP no mesmo crontab fica, com aviso), guarda antes uma cópia do crontab em `deploy/backups/` e, se não conseguir ler o crontab, não mexe nele e avisa (o aviso se repete no fim da saída do `instalar.sh`/`atualizar.sh`).
   - **Conferência:** `select jobname, schedule, active from cron.job where jobname = 'dfp-erros-cliente-expurgo';` na nuvem, ou `crontab -l | grep 'dfp:expurgo-erros'` no servidor próprio.
3. **App:** publique o pacote 2.14.1. Na primeira entrada de cada servidor, o aparelho migra sozinho os dados locais do formato antigo para a partição dele. Nada não enviado é apagado.
4. **Edge Functions:** sem mudança.

**Itens conhecidos, para fases seguintes** (da 4ª revisão independente; nenhum abre falha de segurança):

- **Três regras de coordenada (I8).** O app (`coordenadasDe`, que desde a 4ª revisão aceita também vírgula decimal de dado antigo), a coluna gerada do painel (`app.num_seguro`) e o gatilho do banco (`app.coordenada_ok`) não aceitam exatamente o mesmo texto (espaço nas pontas, vírgula, mais de 12 casas). O app sempre grava **número**; para quem integra pela API, a regra é: **lat/lng só como número JSON**, na faixa.
- **Cópias do crontab (I11).** Cada vez que o `basico` muda o crontab, fica uma cópia em `deploy/backups/crontab-<data>-<hora>.txt` (600). O `backup.sh` só apaga pastas antigas: essas cópias se acumulam; apague as antigas à mão. Elas contêm só o que já está no crontab (numa instalação anterior à 2.14, inclusive o `x-dfp-cron-secret` das linhas antigas — troque essas linhas, como diz o §9 da instalação).
- **Nome de campanha pela API (I13).** O `dfp_campanha_criar` não normaliza o nome quando a API é chamada direto (o app normaliza): TAB faz a campanha ser recusada com mensagem de "referência inválida", e U+2028 é aceito. `app.linha_ok` e o app não pegam U+0085, U+2028, U+2029, U+061C nem U+200B.
- **Saída do servidor (I5.1).** A biblioteca do Supabase trata 401/403/404 do `/logout` como saída feita (a sessão já não existia no servidor).
- **Teto de linhas do PostgREST (I6).** `max_rows = 1000` (`supabase/config.toml`): consultas com `.limit()` maior voltam com até 1.000 linhas. Só importa acima de 1.000 registros pendentes num painel.
- **Migração `20261215000100` reaplicada (I15).** Ela foi alterada no lugar durante a revisão. Quem aplicou uma versão anterior dela (por nome de arquivo, no `atualizar.sh`, ou por versão, no `supabase db push`) não recebe o gatilho de lat/lng, o `registros_fora_do_padrao` nem a mensagem da coordenação: **reaplique o arquivo à mão** (é idempotente). Conferência: `select to_regprocedure('app.coordenada_ok(jsonb,numeric)') is not null;` deve dar `t`.

### Registro — projeto de demonstração (04/12/2026)
- 2.14.1 publicada com a aprovação do cliente. Aplicada **só** a `20261215000100_correcoes_urgentes.sql` (versão final, commit `42ba538`); a `20261214000100` (produtividade, 2.15) **não** foi aplicada.
- Antes: 42 fichas, nenhum id, número ou referência fora das regras novas; trilha de auditoria íntegra (demo 83, niteroi-rj 548, sao-paulo-sp 122 eventos, 0 quebras).
- Depois: funções, gatilhos e índice novos presentes; `dfp-erros-cliente-expurgo` agendado (03:17) pela própria migração; telemetria com RLS e sem acesso anônimo; trilha íntegra com os mesmos números e 0 eventos pendentes; nenhuma função temporária de publicação restante; esquema `alvara` intacto.
- App: `config.js`, `novidades.json` e o cache do `sw.js` na versão 2.14.1 em https://dfp-demo.pages.dev.

## v2.14.0 — Integração com o e-Cidade (cobrança do auto) e com o SEI LESTE

Guias completos: `docs/INTEGRACAO-ECIDADE.md` (TI e DBA) e `docs/INTEGRACAO-SEI.md`. Roteiros de homologação em `docs/integracao/`. Decisões jurídicas pendentes: `docs/integracao/PARECER-PROCURADORIA-QUESITOS.md`.

> **App e retaguarda vão juntos.** O app 2.13.1 funciona com o banco da 2.14, mas a chefia **não consegue registrar dívida ativa à mão** (faltam os campos da inscrição) e só registra cobrança de auto **definitivo**. Publique o banco, as funções e o app 2.14.0 na mesma janela. O **agente** do município também deve ser da mesma versão do DFP (o envelope do SEI ganhou um campo).

Pré-requisito: v2.13.1 aplicada (`20261213000040_departamento_fiscal.sql` e `20261213000050_correcao_definitivo.sql`).

1. **Backup** do banco (e, no servidor próprio, `bash deploy/backup.sh`).
2. **Banco**, nesta ordem (`npx supabase db push` ou `bash deploy/atualizar.sh`; idempotentes, sem `begin/commit`):
   - `supabase/migrations/20261213000100_integracao_base.sql` — módulos `integracao_ecidade` e `integracao_sei`; conectores v2 (sistema, modo, configuração sem segredos, pausa, homologação); fila com UUID, chave de idempotência, ordem por documento e SHA-256; caixa de entrada; pendências; nonces; diagnósticos. Conector SEI da tela antiga (`PROCESSO_SEI`) passa ao sistema SEI, modo PUSH: o middleware dele precisa do contrato v2 ou da transição de até 30 dias (passo 5). Se houver mais de um conector SEI (ou e-Cidade) ativo no município, fica o mais recente e os demais são desativados (auditado); conectores genéricos, inclusive os do tributário da 2.13.1, não são tocados;
   - `20261213000200_integracao_cobranca.sql` — situação processual do auto (ciência da decisão, prazo de recurso, carência de protocolo), constituição definitiva, valor numérico e sujeito estruturado, cobrança com máquina de estados, de-para, parâmetros jurídicos. Na primeira aplicação estrutura valor e sujeito dos autos já emitidos (aviso no final: os valores extraídos do texto aguardam confirmação da chefia);
   - `20261213000300_integracao_sei.sql` — presets de numeração (SEI LESTE), processos e documentos no SEI, modos MANUAL/PULL/DIRETO, consulta de processo.
3. **Módulos do plano.** Os dois módulos novos são do plano **Enterprise** (agora são **14 módulos**: 12 de plano + 2 add-ons). Município no **Personalizado (Sem Cobrança)**: rode de novo o arquivo do município (`supabase/municipios/<id>.sql`, idempotente) para criar as personalizações dos módulos novos — no caso de Niterói, ele também grava a numeração do SEI LESTE (órgão `NIT`). Alternativa: ligar os módulos em Plataforma → Módulos, com justificativa.
4. **Edge Functions** (nuvem: `npx supabase functions deploy …`; servidor próprio: `deploy/atualizar.sh` copia todas as pastas):
   - **novas**, todas com `verify_jwt = false` (autenticação própria do conector; já no `supabase/config.toml`): `integracao-fila` (pull e ack do agente), `integracao-retorno` (retornos do agente ou do middleware), `integracao-pdf` (URL de 5 min do PDF, só para o conector do SEI) e `sei-direto` (SEI no modo DIRETO, chamada pelo agendador com `DFP_CRON_SECRET`);
   - **alteradas**: `despachar-webhooks` (só PUSH, classificação das respostas, proteção contra SSRF) e `sei-retorno` (contrato v2 por conector; legado desligado por padrão).
   ```bash
   npx supabase functions deploy integracao-fila integracao-retorno integracao-pdf sei-direto despachar-webhooks sei-retorno
   ```
5. **Variáveis novas das funções** (nuvem: `npx supabase secrets set …`; servidor próprio: acrescente em `deploy/.env` e rode de novo `bash deploy/instalar.sh`, que é idempotente e copia as variáveis para `deploy/supabase/.env` — o `atualizar.sh` não copia variáveis):

   | Variável | Padrão | Quando mudar |
   |---|---|---|
   | `DFP_WEBHOOK_REDE_INTERNA` | `nao` | `sim` **só** no servidor próprio dentro da rede da prefeitura: libera destino local ou privado para webhooks **e** para o SEI no modo DIRETO. Na nuvem, nunca |
   | `DFP_SEI_LEGADO_ATE` | vazio (legado desligado) | Só se o middleware SEI da 2.13 ainda não usa o contrato v2: data `AAAA-MM-DD` a **no máximo 30 dias** de hoje. Data mais longe é recusada |
   | `DFP_SEI_SEGREDO` | vazio | Segredo antigo do middleware, só junto com `DFP_SEI_LEGADO_ATE`. Apague os dois quando o middleware migrar (`docs/INTEGRACAO-SEI.md`, seção 11) |

   `DFP_CRON_SECRET` já existia e agora protege também `sei-direto`.
6. **Agendamentos.**
   - **Nuvem:** com o segredo do agendador já no Vault (`dfp_cron_secret`, o mesmo do `agendar_webhooks.sql`), troque `<PROJECT_REF>` e rode `supabase/sql/agendar_integracao.sql`. Ele cria `dfp-integracao-rotina` (a cada 15 min, SQL puro) e `dfp-sei-direto` (a cada 5 min; só é preciso se algum município usar o SEI no modo DIRETO — para desligar: `select cron.unschedule('dfp-sei-direto');`). Conferência: `select jobname, schedule, active from cron.job where jobname like 'dfp-%';`.
   - **Servidor próprio:** `bash deploy/agendar-integracao.sh` imprime as linhas do crontab (com `flock`): rotina a cada 15 min e `sei-direto` a cada 5 min (opcional). Teste na hora com `bash deploy/agendar-integracao.sh rotina`.
   - **Mudou o `deploy/agendar-webhooks.sh`:** ele agora imprime linhas que chamam o próprio script (`despachar` e `monitorar-leis`); o segredo é lido do `.env` na hora e vai ao `curl` pela entrada padrão (exige curl 7.55+). **Quem instalou com as linhas antigas** (curl com `x-dfp-cron-secret` escrito no crontab) deve trocá-las: `crontab -e`, apague as linhas antigas do DFP e cole a saída de `bash deploy/agendar-webhooks.sh`. Como o segredo ficou visível no crontab e na lista de processos, considere trocar o `DFP_CRON_SECRET` (e o valor no Vault, na nuvem).
7. **Conectores do tributário.** Os conectores da 2.13.1 que recebem a multa (`TRIBUTARIO`, ou "Cadastro BIC / REGIN / e-Cidade" que assine `multa.*`) continuam reconhecidos (`multa.definitiva` v1), mas **não devolvem a situação nem recebem cancelamento**: a cobrança fica em ENVIADO até o registro manual, e a anulação vira a pendência `CANCELAR_NO_TRIBUTARIO`. Para o e-Cidade, cadastre o conector **e-Cidade** (sistema `ECIDADE`, modo PULL) e o agente, siga a homologação e só então desative o antigo. Com os dois ativos, o lançamento vai ao conector e-Cidade.
8. **Parâmetros jurídicos da cobrança** (Administração → **Integrações** → aba **Parâmetros da cobrança** → **Salvar parâmetros**; só o administrador grava; função `dfp_admin_salvar_cobranca`): ver `docs/PARAMETROS-JURIDICOS.md`, seção 9. **Sem a lei dos encargos do crédito não tributário, o lançamento real no e-Cidade não liga.**
9. **e-Cidade:** o DBA instala o pacote (`agente/sql/`), a TI instala o agente e o administrador cadastra o conector **em simulação** (`docs/INTEGRACAO-ECIDADE.md`, seções 4 a 7). O lançamento real só depois da ata (`docs/integracao/HOMOLOGACAO-ECIDADE.md`) e das três travas abertas.
10. **SEI:** o modo **MANUAL** pode ser ligado no dia 1 (numeração `SEI_LESTE`, órgão `NIT`). PULL ou DIRETO só depois da resposta da SETD/PRODERJ (`docs/integracao/OFICIO-PRODERJ.md`), do teste de contrato do WSDL e da homologação (`docs/integracao/HOMOLOGACAO-SEI-NITEROI.md`).
11. **App:** o pacote já vem na versão 2.14.0 (`app/sw.js` e `app/novidades.json`). Rode `bash scripts/preparar-publicacao.sh …`. A preparação recusa publicar sem a entrada da versão em `app/novidades.json` e roda os testes do agente (`agente/`, exige Deno 2; sem Deno, para com erro). O `app/importador.js` vai no pacote básico do app; o `app/integracoes.js` só é baixado por quem tem os módulos de integração.
12. **Conferência pós-implantação:**
    - [ ] `select public.dfp_srv_integracao_rotina();` (como `postgres`/`service_role`) devolve as contagens com `"erros": []` (ou `{"ocupado": true}` se o agendamento estiver rodando naquele instante).
    - [ ] `curl -s -X POST https://<API>/functions/v1/integracao-fila/pull` sem cabeçalhos responde **401** `NAO_AUTENTICADO`.
    - [ ] Os agendamentos aparecem (`cron.job` ou `crontab -l`) e o `ps` não mostra o segredo do agendador.
    - [ ] `select key from public.features where key like 'integracao_%';` devolve os dois módulos; `get_my_entitlements()` do município mostra os que ele contratou.
    - [ ] Administração → **Integrações** → aba **Painel** (ou, para a chefia, Pós-Campo → **Integrações (e-Cidade e SEI)**): nenhuma pendência inesperada; no cartão de cada conector PULL, "Último contato do agente" recente (aba **Conectores**).
13. **Testes locais** (opcional): `DFP_TEST_DB=<banco> bash supabase/tests/rodar_testes.sh` (972 verificações). Demais suítes (Edge Functions, SEI, agente, pacote do e-Cidade): `agente/README.md` §10 e `ferramentas/sei-simulador/README.md`. **Ponta a ponta** (DFP + agente + cópia do e-Cidade + simulador do SEI + middleware PHP, com dados fictícios): `DENO=<deno> bash tests/integracao/rodar.sh` — exige os dois clusters PostgreSQL (DFP e cópia do e-Cidade), Deno 2, PHP e as portas 8831-8839 livres; limpa tudo no fim; exit 0 = verde (8 testes, 48 etapas). Variáveis no cabeçalho do script.
14. **Rollback:** restaure o backup do passo 1. As migrações só acrescentam; não há caminho de volta automático para a 2.13.1.

## v2.13.1 — Consulta de documentos em campo, departamento do fiscal, novidades da versão e correção do auto definitivo

1. **Backup** do banco.
2. **Banco** (depois das migrações da v2.13), nesta ordem: `supabase/migrations/20261213000040_departamento_fiscal.sql` (coluna `dfp_servidores.fiscalizacao_tipo_key`; na primeira aplicação cada servidor recebe a fiscalização ativa mais frequente nas suas demandas em aberto) e `20261213000050_correcao_definitivo.sql` (auto com decisão desfavorável fica "Decidido — aguarda ciência da decisão" e não é lançado; `multa.definitiva` só para conector do tributário; eventos já na fila de conectores genéricos são retirados — o aviso da migração lista os autos afetados). Idempotentes.
3. **Integrações:** se o município lançava a multa por um conector genérico assinando `multa.*`, cadastre em Administração → Integrações um conector **"Sistema tributário (multa definitiva)"**; até lá, registre a cobrança no Processo de cobrança do auto.
4. **Departamentos:** com mais de uma fiscalização ativa, confira em Administração → Equipe o **departamento** de cada servidor (só a chefia altera; tudo é auditado). Município com uma só fiscalização: nada muda.
5. **App:** `bash scripts/nova-versao.sh 2.13.1` (já feito no pacote) e `bash scripts/preparar-publicacao.sh …`. A preparação chama `scripts/conferir-novidades.mjs` e **recusa publicar** se a versão não tiver entrada em `app/novidades.json`. Depois da atualização, cada usuário vê uma vez o painel "Novidades da versão".
6. Nenhuma Edge Function muda.

## v2.13 — Controle de documentos fiscais (aba Documentos), cobrança do auto, estatísticas; app mais leve

1. Banco (depois das migrações da v2.12, abaixo): aplique `supabase/migrations/20261212000300_controle_documentos.sql` (tabela `dfp_auto_cobranca` e as funções da aba Documentos: próximas ações, aviso de documentos anteriores, detalhe, cobrança e estatísticas). Idempotente.
2. App: `bash scripts/preparar-publicacao.sh …` e publique. O pacote publicado leva `vendor/lucide-dfp.js` (só os ícones usados); `lucide.min.js` fica só no repositório. Ao usar um ícone novo, rode `node scripts/gerar-icones.mjs` (a preparação recusa ícones desatualizados).
3. Servidor próprio (nginx/Apache): para o mesmo ganho do `_headers` da Cloudflare, envie em `/` e `/index.html` o cabeçalho `Link: <https://SEU-SERVIDOR-DE-DADOS>; rel=preconnect; crossorigin`.
4. Nada muda para os usuários além da aba nova: o fiscal vê só os documentos que lavrou; a chefia, os do município.

## v2.11.1 e v2.12 — PDF assinado, PDF na tela e sugestões na intimação

1. Banco: aplique `supabase/migrations/20261212000100_artigos_plural.sql` (só redefine `dfp_emitir_documento`: o dispositivo e a penalidade passam a aceitar "Arts. 191, 196" e "artigos 113 e 121"). Idempotente.
   Depois, `supabase/migrations/20261212000200_consulta_documentos.sql` (nova função `dfp_documentos_consulta` para a consulta de documentos — na v2.13, na aba Documentos fiscais). Idempotente.
2. Função `verificar-assinatura`: republique (v2.11.1 — só confere e só apaga o PDF assinado do próprio documento).
3. App: `bash scripts/preparar-publicacao.sh …` e publique. O pacote do município (`municipios/<id>/base-juridica.json`) ganhou `sancao_ids` nas regras de exigência (opcional; ver `docs/NOVO-MUNICIPIO.md`).

## v2.11 — Nível mínimo de ciência do recebedor; menu do usuário e troca de senha com código por e-mail

> **Atenção (publicação da demonstração):** aplique também `supabase/migrations/20261208000300_ciencia_bucket_imagens.sql` — o bucket `dfp-documentos` aceitava só PDF e recusava as fotos das provas (via assinada, AR, tentativa, página do DO). E cadastre o **endereço público do validador** do município (Administração → Município): sem ele o envio por e-mail é bloqueado, porque o contribuinte não teria como confirmar.

Regra jurídica, níveis (S1, N2, Q3) e configuração: `docs/PARAMETROS-JURIDICOS.md`. Dados pessoais: `docs/CHECKLIST-JURIDICO-LGPD.md`.

1. **Backup** do banco antes de tudo (a migração converte configurações e marca ciências antigas como "a renovar").
2. **Banco:** aplique, nesta ordem, `supabase/migrations/20261208000100_ciencia_nivel_minimo_parte1.sql` e `20261208000200_ciencia_nivel_minimo_parte2.sql` (`npx supabase db push` aplica as duas). Elas usam a extensão `pgcrypto` no esquema `extensions` (padrão do Supabase). O que fazem, uma única vez:
   - criam os **segredos no próprio banco** (item 3);
   - congelam a regra de ciência nos atos ainda sem regra;
   - retiram as chaves extintas (`eletronica_tacita_dias`, `whatsapp_envio_gera_ciencia`, `nivel_minimo_recebedor`, `otp`);
   - expiram os links de confirmação pendentes da v2.10 e passam os envios eletrônicos sem resposta para "eletrônico sem confirmação";
   - marcam como **ciência a renovar** as ciências antigas por meio não vigente (Notificação, Intimação e Auto ainda não lançados) e avisam a chefia;
   - gravam `transicao_ate` = hoje **+ 30 dias** nos municípios de produção sem o fundamento legal cadastrado; municípios de demonstração recebem fundamentos fictícios;
   - removem a tarefa `dfp-ciencia-tacita` do pg_cron, se existir.
3. **Segredos gerados no banco** — tabela `app.segredos`, sem acesso para nenhum papel do app (`anon`, `authenticated`, `service_role`):
   - `dfp_cpf_pepper`: chave do HMAC que identifica CPF, telefone e e-mail nas tabelas de trabalho;
   - `dfp_pii_chave`: chave que cifra o CPF, o telefone e o e-mail completos em `dfp_entrega_pii`.
   - São criados com 32 bytes aleatórios na primeira chamada e **nunca** saem do banco: não exporte, não copie para homologação, não registre em documento, chamado ou repositório. Homologação e produção têm segredos diferentes, de propósito.
   - **Não apague nem recrie** a tabela: sem os valores originais, os dados cifrados ficam ilegíveis e as comparações de CPF deixam de conferir. Os backups do banco contêm os segredos: proteja-os como dado sigiloso (cifrados, acesso restrito).
   - Em produção, os segredos podem migrar para o **Supabase Vault** numa migração futura que troque `app.segredo()` para ler do Vault, **mantendo os mesmos valores**.
4. **Edge Functions** (`npx supabase functions deploy ...`):
   - **nova** `conferir-qsa` (`verify_jwt = true`; exige sessão de servidor e o módulo de campo): confere o representante legal no QSA do CNPJ por dados abertos e grava a prova. Em município de demonstração usa o QSA fictício e nunca consulta a rede;
   - **alteradas:** `confirmar-recebimento` (reescrita: página de confirmação identificada, Termo de Ciência gov.br/ICP, comprovante, limite de 30 requisições por hora por link e 60 por IP), `ler-documento` (e-mail exige a origem do endereço, recusa e-mail da prefeitura e de servidor e não grava mais o link antigo), `validar-documento` (nova ação `comprovante`: gera o Comprovante de Ciência e Entrega uma única vez e depois devolve o mesmo arquivo) e `verificar-assinatura` (classifica o nível da assinatura e aplica a regra do decreto);
   - `sei-retorno` não muda de código: o banco recusa SEI sem decreto depois da transição.
   - **`DFP_QSA_URL`** (opcional): endereço do serviço público de dados abertos do CNPJ usado pela `conferir-qsa` (sem chave). O serviço precisa ser alcançável pelas funções e responder em até 5 s; se falhar, o resultado é *não conferido* e o fiscal usa a alternativa (foto do ato constitutivo). O CNPJ consultado vai a um terceiro: registre o serviço no inventário LGPD.
5. **Raízes de confiança com família:** cada raiz passa a ter a família **ICP** (cadeia ICP-Brasil → assinatura qualificada, Q3) ou **GOVBR** (AC final do Governo Federal → gov.br, A2). Gere de novo `supabase/functions/_shared/raizes_confianca.ts` com `scripts/instalar-raizes.sh`, informando a família de cada certificado (opção `--familia`; rode o script sem argumentos para ver o uso), confira a impressão digital SHA-256 com a publicada pelo ITI e publique de novo `confirmar-recebimento` e `verificar-assinatura`. Em produção a cadeia é obrigatória: sem a raiz GOVBR, nenhuma assinatura gov.br é aceita; sem as raízes ICP, nenhuma ICP-Brasil. Alternativa sem republicar o código: segredos `DFP_RAIZES_ICP_PEM` e `DFP_RAIZES_GOVBR_PEM` (PEM concatenados de cada família). A revogação (LCR/OCSP) do certificado do recebedor ainda **não** é consultada — o comprovante registra isso e a chefia pode renovar a ciência se a revogação for provada.
6. **Agendamento (pg_cron):** rode `supabase/nuvem/agendar-eletronico-sem-confirmacao.sql`. Ele **substitui** o antigo `agendar-ciencia-tacita.sql` (não rode mais o antigo) e:
   - remove `dfp-ciencia-tacita`;
   - agenda **diariamente** `dfp-eletronico-sem-confirmacao` (`dfp_srv_eletronico_sem_confirmacao(null)`: envio sem confirmação no prazo → avisa o fiscal), `dfp-ancora-diaria` (`dfp_srv_ancora_diaria(current_date - 1)`: âncora SHA-256 do dia por município) e `dfp-config-ciencia-pendente` (`dfp_srv_config_ciencia_pendente()`: avisa a chefia enquanto faltar o fundamento ou o decreto);
   - agenda **mensalmente** `dfp-pii-anonimizar` (`dfp_srv_pii_anonimizar()`: apaga os dados pessoais vencidos, salvo retenção suspensa).
   - O pg_cron do Supabase usa **UTC**. Confira que a âncora roda **depois da meia-noite no fuso do município** (para Brasília, UTC−3, a partir de 03:00 UTC); senão, os registros das últimas horas do dia ficam fora da âncora daquele dia.
   - Servidor próprio sem pg_cron: agende as mesmas chamadas com `psql` no crontab do servidor.
7. **Fundamento legal — obrigatório antes do fim da transição (30 dias):** o administrador cadastra em **Administração → Preferências → Ciência → Fundamento legal**:
   - a **lei do Código de Posturas** e o **artigo** que trata da ciência (sem eles, ao fim da transição, **a entrega de documentos é bloqueada**);
   - o **decreto do nível mínimo** de assinatura (Lei 14.063/2020, art. 5º; minuta em `docs/MODELO-DECRETO-NIVEL-MINIMO.md`). Sem ele: sem confirmação no celular nem gov.br do recebedor e, depois da transição, sem gov.br e SEI do fiscal (só ICP-Brasil);
   - se houver: lei municipal de processo administrativo, lei do domicílio eletrônico e autorização legal de edital logo após a recusa.
   - Município implantado **depois** da v2.11 não tem transição: cadastre tudo antes do primeiro documento.
8. **Revisão com a procuradoria:** nível mínimo por tipo e natureza, dias do edital, prazo de confirmação eletrônica, retenção dos dados e a lista de decisões de `docs/PARAMETROS-JURIDICOS.md`, item 7. Depois da migração, a chefia confere o painel **Ciências a renovar** (autos já lançados com ciência não vigente não são alterados: decisão da procuradoria).
9. **Menu do usuário e troca de senha:** sem banco novo. A troca com **código por e-mail** usa o mesmo envio de código do primeiro acesso (template `supabase/templates/codigo-acesso.html` e SMTP próprio do §3); o código só vai para conta que já existe. Confira se o template está aplicado e se o SMTP entrega no domínio institucional.
10. **Teste de aceite (homologação):**
    - [ ] Intimação de PF: a entrega pessoal não oferece colaborador; a via assinada com checklist, foto e data do recibo registra a ciência N2 e mostra "prazo começa no 1º dia útil seguinte".
    - [ ] Termo de Orientação (com o decreto cadastrado): confirmação no celular de **outro** aparelho com o CPF certo; no aparelho do fiscal, é recusada. Sem o decreto, a forma nem aparece.
    - [ ] E-mail sem origem é recusado; e-mail da prefeitura é recusado; envio sem confirmação passa a "eletrônico sem confirmação" no prazo.
    - [ ] AR sem data é recusado; com data do AR e do rastreamento, vale a mais tardia.
    - [ ] Edital pelo fiscal é recusado; pela chefia, só com os pressupostos.
    - [ ] Validador mostra nível × mínimo, iniciais do recebedor e baixa o comprovante de ciência.
    - [ ] Alterar senha com código por e-mail: o código chega, a senha muda e a auditoria registra *codigo_email*.
