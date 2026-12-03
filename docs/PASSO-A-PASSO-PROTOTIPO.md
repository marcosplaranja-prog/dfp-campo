# Passo a passo: publicar o protótipo do DFP Campo e colocá-lo em teste

Este guia é para você, que vai demonstrar e testar o sistema **sem depender da prefeitura**. Ninguém da prefeitura precisa fazer nada, e não entra nenhum dado real.

Ao final você terá:

- o sistema rodando no seu computador, para você conhecer e demonstrar;
- o sistema publicado na internet, com endereço próprio, para outras pessoas testarem pelo celular;
- um roteiro de testes e uma forma de recolher as observações.

> **Regra de ouro do protótipo:** só dados fictícios. Nada de nomes, CPFs, CNPJs ou fotos reais. O seed de demonstração já traz um "Município de Demonstração" com servidores, empresas e fichas inventados. A tabela de valores e a legislação usadas como exemplo são as normas **públicas** de Niterói.

---

## Etapa 0. O que você precisa (uma vez)

| Item | Para quê | Custo |
|---|---|---|
| Computador com **Docker Desktop** (Windows/Mac) ou Docker (Linux) | rodar o banco e o sistema localmente | grátis |
| **Node.js 20+** | rodar o comando `npx supabase` | grátis |
| Conta no **Supabase** (supabase.com) | banco + login + arquivos na nuvem, para os testadores | plano gratuito basta |
| Conta na **Cloudflare** (pages.cloudflare.com) ou Netlify | publicar o aplicativo com HTTPS | grátis |
| (Opcional) conta no **Resend** (resend.com) | enviar o código de "Primeiro acesso" por e-mail para testadores | plano gratuito basta |

Descompacte o pacote numa pasta, por exemplo `C:\dfp` ou `~/dfp`. Todos os comandos abaixo são executados **dentro dessa pasta**.

---

## Etapa 1. Rodar no seu computador (cerca de 20 minutos)

1. Abra o Docker Desktop e espere ficar "running".
2. No terminal, dentro da pasta do pacote:

   ```bash
   npx supabase start
   ```

   Na primeira vez ele baixa as imagens, o que leva alguns minutos. No fim, aplica sozinho a migração (`supabase/migrations/`) e os dados de demonstração (`supabase/seed.sql`).
3. Em **outro** terminal, suba as funções (IA e e-mail **simulados**):

   ```bash
   npx supabase functions serve --env-file supabase/functions/.env.demo
   ```

4. Em um **terceiro** terminal, sirva o aplicativo:

   ```bash
   npx serve app -l 8080
   ```

5. Abra **http://127.0.0.1:8080** e entre com um destes logins (a senha de todos é `Demo-DFP-2026`):

   | E-mail | Perfil |
   |---|---|
   | `fiscal.ana@dfp-demo.test` | fiscal (Licenciamento) |
   | `fiscal.bruno@dfp-demo.test` | fiscal (Publicidade) |
   | `coord.demo@dfp-demo.test` | coordenação (Licenciamento) |
   | `direcao.demo@dfp-demo.test` | direção |
   | `admin.demo@dfp-demo.test` | administrador |

O que você deve ver: a faixa azul **"AMBIENTE DE DEMONSTRAÇÃO"** no rodapé e o selo **DEMO** no topo. A fiscal Ana vê só as 2 fichas dela; o administrador vê as 7.

**Ferramentas locais úteis:**

- **Painel do banco** (Studio): http://127.0.0.1:54323
- **Caixa de e-mails falsa** (Mailpit): http://127.0.0.1:54324. Para testar o "Primeiro acesso" localmente, entre como administrador, cadastre um servidor com qualquer e-mail, use "Primeiro acesso" e pegue o código aqui.
- **Zerar tudo** e voltar aos dados de demonstração: `npx supabase db reset`
- **Desligar**: `npx supabase stop`

---

## Etapa 2. Publicar na internet para testadores (cerca de 1 hora)

### 2.1 Criar o projeto de demonstração no Supabase

1. Em supabase.com → **New project**:
   - nome `dfp-demo`;
   - região **South America (São Paulo)**;
   - anote a senha do banco.
2. Quando o projeto ficar pronto, anote dois valores em **Project Settings → API**:
   - a **Project URL** (`https://xxxx.supabase.co`);
   - a chave **publishable** (`sb_publishable_...`). Essa chave é pública por definição; quem protege os dados é o banco.

### 2.2 Aplicar a migração e os dados de demonstração

**Opção A, pelo terminal (recomendado):**

```bash
npx supabase login
npx supabase link --project-ref xxxx               # o "xxxx" da Project URL
npx supabase db push --include-seed                # esquema-base + município de demonstração
```

**Opção B, sem terminal:**

```bash
bash scripts/montar-sql.sh demo                    # gera build/demo.sql
```

Depois, no painel do Supabase → **SQL Editor**, cole o conteúdo de `build/demo.sql` e clique em **Run**.

Para conferir: em **Table Editor → dfp_demandas** devem aparecer 7 fichas.

### 2.3 Configurar o login (Authentication)

No painel → **Authentication**:

| Onde | O que colocar |
|---|---|
| Sign In / Providers → Email | ativo, **Confirm email** ligado |
| URL Configuration → Site URL | o endereço do app da etapa 2.5 (ex.: `https://dfp-demo.pages.dev/`) |
| URL Configuration → Redirect URLs | o mesmo endereço |
| Sign In / Providers → senha | mínimo **10** caracteres, **letras e números** |
| Emails → Templates → **Magic Link** e **Confirm signup** | corpo: o conteúdo de `supabase/templates/codigo-acesso.html` (o app pede o **código** `{{ .Token }}`) |

> O e-mail embutido do Supabase envia **poucos e-mails por hora**. Para testadores usarem o "Primeiro acesso", configure um SMTP em **Authentication → Emails → SMTP Settings**. O Resend gratuito serve. Se os testadores usarem só os logins prontos da tabela acima, nada disso é necessário.

### 2.4 Publicar as funções (IA e e-mail simulados)

```bash
npx supabase functions deploy ler-documento validar-documento despachar-webhooks monitorar-leis verificar-assinatura email-eventos confirmar-recebimento leis-ia sei-retorno ferias conferir-qsa \
  integracao-fila integracao-retorno integracao-pdf sei-direto
npx supabase secrets set DFP_AMBIENTE=demonstracao DFP_IA_PROVEDOR=simulado DFP_EMAIL_PROVEDOR=simulado \
  DFP_ALLOWED_ORIGINS=https://dfp-demo.pages.dev DFP_CRON_SECRET=$(openssl rand -hex 32)
```

(Troque `https://dfp-demo.pages.dev` pelo endereço real do passo 2.5. Se ainda não souber, rode o `secrets set` de novo depois.)

Na demonstração, a conferência do QSA (`conferir-qsa`) usa um quadro de sócios **fictício** e nunca consulta a rede; a ciência por S1 e gov.br já vem liberada (fundamentos fictícios de demonstração). Agendamentos da v2.11: `supabase/nuvem/agendar-eletronico-sem-confirmacao.sql` (ver `docs/IMPLANTACAO.md`, seção v2.11). Da v2.14 (e-Cidade e SEI): `supabase/sql/agendar_integracao.sql`; na demonstração não há agente nem e-Cidade, e o SEI pode ser mostrado no modo manual (ver `docs/IMPLANTACAO.md`, seção v2.14.0).

Com IA "simulada", toda resposta vem marcada **[SIMULADO]**. Assim você demonstra o fluxo completo sem custo e sem enviar nada a terceiros. Quando quiser mostrar a IA de verdade: `npx supabase secrets set DFP_IA_PROVEDOR=anthropic ANTHROPIC_API_KEY=...` (Claude; lê fotos e PDFs). O ditado por áudio só funciona se você também informar `GEMINI_API_KEY`; sem ele, use o microfone do teclado do celular.

### 2.5 Publicar o aplicativo

1. Edite `app/config.js` com os dados do projeto na nuvem:

   ```js
   supabaseUrl: 'https://xxxx.supabase.co',
   supabaseAnonKey: 'sb_publishable_...',
   ambiente: 'demonstracao',
   tenantPadrao: 'demo',
   ```

2. Em `app/_headers`, troque `SEU-PROJETO.supabase.co` por `xxxx.supabase.co`.
3. Na Cloudflare: **Workers & Pages → Create → Pages → Upload assets**. Dê o nome `dfp-demo` e arraste a **pasta `app`**. O endereço será `https://dfp-demo.pages.dev`. Na Netlify, use "Deploy manually" e arraste a pasta `app`.
4. Volte ao passo 2.3 (Site URL) e ao 2.4 (`DFP_ALLOWED_ORIGINS`) se o endereço mudou.

### 2.6 Conferir antes de chamar os testadores

Abra o endereço publicado no celular e faça este teste rápido (10 minutos):

- [ ] Entrar como `fiscal.ana@dfp-demo.test`. Aparecem a faixa "DEMONSTRAÇÃO" e as 2 fichas.
- [ ] Abrir uma ficha, preencher e **emitir uma Intimação**. Sai um número `INT-AAAA-0001` e o PDF com QR Code.
- [ ] Ler o QR Code com outro celular. Abre o validador e mostra "DOCUMENTO AUTÊNTICO", com o aviso de demonstração.
- [ ] Ativar o **modo avião** e emitir um **Auto de Infração**. O número sai definitivo mesmo sem sinal.
- [ ] Desativar o modo avião. O auto é registrado com o **mesmo** número.
- [ ] Entrar como `coord.demo@dfp-demo.test` e **validar** a ficha da Ana.
- [ ] Entrar como `admin.demo@dfp-demo.test` → Administração → **Verificar integridade**. Deve aparecer "Trilha íntegra".
- [ ] Instalar no celular (seção **Instalar no celular**, abaixo), fechar, ativar o modo avião e abrir pelo ícone: o app abre sem internet.

---

## Instalar no celular

O DFP Campo é um **PWA**, um aplicativo instalado pelo navegador. Não precisa de Play Store nem de App Store.

**Antes de instalar:** use o endereço **publicado com HTTPS** da Etapa 2 (ex.: `https://dfp-demo.pages.dev`). O endereço `http://127.0.0.1:8080` da Etapa 1 só existe no seu computador: o celular não o enxerga. Pelo IP da rede (`http://192.168…`) o celular abre a página, mas sem HTTPS o navegador não instala o app nem libera câmera e GPS.

**Android (Chrome):**
1. Abra o endereço no Chrome.
2. Toque em **⋮** (canto superior direito) → **Instalar app** ou **Adicionar à tela inicial** → **Instalar**.
3. O ícone "DFP Campo" aparece na tela inicial e o app abre em tela cheia, sem a barra do navegador.

**iPhone (iOS 16.4 ou mais recente):**
1. Abra o endereço no **Safari**.
2. Toque em **Compartilhar** (quadrado com seta) → **Adicionar à Tela de Início** → **Adicionar**.
3. Abra pelo ícone da tela inicial, não pelo Safari. Instalado, ele guarda os dados de forma mais estável.

**Na primeira abertura (com internet):**
- [ ] Entre com o login.
- [ ] Permita **câmera**, **localização** e **microfone** quando o app pedir. Se negar sem querer: Android → Configurações → Apps → DFP Campo → Permissões; iPhone → Ajustes → Safari → Câmera/Localização.
- [ ] Espere a tela inicial carregar. Nesse momento o app guarda no aparelho o próprio app, a base jurídica e o talão de numeração.

**Uso sem sinal (campo):**
- Funciona se você entrou **com internet** no próprio aparelho nas últimas **12 horas**. O app reabre, emite com o número definitivo do talão e guarda tudo criptografado.
- Ao voltar o sinal, a fila sobe sozinha. O indicador no topo mostra o que está pendente.
- Antes de **sair** (logout), sincronize: sair apaga os dados locais do aparelho (proteção LGPD para celular compartilhado).

**Atualizações:** quando você publica uma versão nova, o app no celular se atualiza na próxima vez que for aberto com internet. Se parecer antigo, feche-o por completo e abra de novo.

**Para os testadores:** mande o endereço junto com as instruções acima. O app instalado leva o selo **DEMO** e a faixa de demonstração, então ninguém confunde com um sistema oficial.

---

## Etapa 3. Colocar em teste com outras pessoas

1. **Quem chamar:** de 3 a 8 pessoas, idealmente fiscais e chefias que conheçam a rotina. Antes, combine que é um protótipo com dados fictícios.
2. **O que enviar a cada uma:**
   - o endereço;
   - um login da tabela (um perfil por pessoa; se faltar, o admin cadastra mais pela tela **Equipe**);
   - o roteiro abaixo;
   - o link do formulário de observações.
3. **Roteiro de testes por perfil** (cada pessoa leva de 30 a 40 minutos):

   | Perfil | Tarefas |
   |---|---|
   | Fiscal | fazer a vistoria de uma ficha com foto; emitir intimação; emitir auto em modo avião; consultar Legislação & Multas; usar a IA (simulada); enviar o documento por WhatsApp/e-mail (simulado); sair do app (o aparelho deve ficar limpo) |
   | Coordenação | distribuir a demanda sem fiscal ("Mercadinho Demonstração"); validar e devolver fichas para ajuste; ver a coordenação |
   | Direção/Admin | estatísticas e relatório gerencial; cadastrar um servidor; verificar a trilha; **Administração → Município**: trocar cores, bairros e endereço e ver o efeito no app e no PDF |
   | Qualquer pessoa | validar um documento pelo QR Code sem estar logada |

4. **Recolher observações:** um formulário simples (Google Forms/Microsoft Forms) com os campos:
   - perfil;
   - tela;
   - o que tentou fazer;
   - o que aconteceu;
   - gravidade (impede / atrapalha / sugestão);
   - print (opcional).

   Peça para **não** colocar dados reais nos prints.
5. **Durante o teste:** acompanhe em Supabase → **Logs** (Auth, Edge Functions) e na tabela `dfp_auditoria`. Tudo o que os testadores fazem fica na trilha.
6. **Zerar a demonstração** entre rodadas: no SQL Editor, apague as fichas e documentos de teste e rode de novo o `seed.sql`. O jeito mais simples é recriar o projeto `dfp-demo`. Os documentos emitidos são imutáveis de propósito, então não dá para apagá-los pelo app.

---

## Etapa 4. Depois do teste: o caminho até a prefeitura

1. **Consolidar as observações** numa lista priorizada (impede > atrapalha > sugestão).
2. **Preparar o município real**, ainda sem dados pessoais:
   - conferir `supabase/municipios/niteroi-rj.sql` (nomes oficiais, endereço de atendimento, bairros, tabela de valores);
   - conferir o brasão em `app/municipios/niteroi-rj/brasao.png`.

   Para outra prefeitura, siga `docs/NOVO-MUNICIPIO.md`.
3. **Levar à prefeitura três documentos:**
   - `docs/CHECKLIST-JURIDICO-LGPD.md`, para a Procuradoria e o Encarregado de Dados;
   - `docs/IMPLANTACAO.md`, para a TI (nuvem ou servidor próprio);
   - `docs/INSTALACAO-SERVIDOR-PROPRIO.md`, se a prefeitura quiser hospedar no próprio datacenter.
4. **Homologação na prefeitura** (o próximo marco):
   - projeto ou servidor **separado** da produção, com o município real e o 1º administrador (`deploy/primeiro-admin.sh` ou SQL);
   - o teste de aceite de `docs/IMPLANTACAO.md` §7;
   - só então a produção.

---

## Problemas comuns

| Sintoma | Causa provável e solução |
|---|---|
| "Servidor não configurado nesta publicação" | o `config.js` publicado está sem `supabaseUrl`/`supabaseAnonKey`. Edite e publique de novo |
| Login dá "e-mail não autorizado" | o e-mail não está cadastrado em `dfp_servidores` do município. O admin cadastra pela tela Equipe |
| IA ou envio de e-mail retorna erro de origem | `DFP_ALLOWED_ORIGINS` diferente do endereço do app. Corrija com `npx supabase secrets set ...` |
| Código do "Primeiro acesso" não chega | limite do e-mail embutido do Supabase. Configure um SMTP (passo 2.3) |
| O app no celular mostra versão antiga | feche e abra de novo com internet (o Service Worker atualiza na abertura) |
| Não aparece "Instalar app" no celular | o endereço não é HTTPS, ou você está num navegador dentro de outro app (WhatsApp, Instagram). Abra direto no Chrome (Android) ou no Safari (iPhone) |
| Câmera ou GPS não funcionam | permissão negada ou página sem HTTPS. Veja "Instalar no celular" |
| `npx supabase start` falha por porta ocupada | outro programa usa a porta 54321–54324. `npx supabase stop` e feche o outro programa |
