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

   São 3 cenários de instalação e 74 verificações de segurança.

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
npx supabase functions deploy ler-documento validar-documento despachar-webhooks
npx supabase secrets set \
  DFP_AMBIENTE=producao DFP_ALLOWED_ORIGINS="https://dfp.niteroi.rj.gov.br" \
  DFP_IA_PROVEDOR=gemini GEMINI_API_KEY=... GEMINI_MODEL=gemini-2.5-flash \
  DFP_EMAIL_PROVEDOR=resend RESEND_API_KEY=... DFP_EMAIL_FROM="Fiscalização de Posturas <nao-responda@fazenda.niteroi.rj.gov.br>" \
  DFP_CRON_SECRET="$(openssl rand -hex 32)"
```

Em homologação:

```
DFP_AMBIENTE=homologacao DFP_EMAIL_SANDBOX_PARA=caixa-de-teste@fazenda.niteroi.rj.gov.br
```

Para não gastar IA, use também `DFP_IA_PROVEDOR=simulado`.

- O `supabase/config.toml` já define `verify_jwt`. `validar-documento` e `despachar-webhooks` ficam públicas: a primeira por natureza, a segunda protegida pelo segredo do cron. `ler-documento` exige sessão de servidor.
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
