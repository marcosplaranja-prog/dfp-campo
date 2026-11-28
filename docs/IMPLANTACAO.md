# Implantação do DFP Campo v2

Roteiro para colocar a v2 em produção na SMF/Niterói. Faça primeiro tudo em **homologação**.

> **Atenção, se a v1 já está com dados reais:** as políticas da v1 (`using (true)`) deixam o banco aberto a qualquer pessoa que tenha o HTML. Rode a migração (passo 2) o quanto antes, mesmo antes de publicar o app novo. Depois de rodá-la, o app v1 para de gravar: combine a janela de troca com a equipe.

## 1. Dois projetos Supabase (produção e homologação)

- Crie `dfp-producao` e `dfp-homologacao`, de preferência na região **São Paulo (sa-east-1)**: o banco e os arquivos ficam no Brasil.
- Cada projeto tem o seu `config.js`. Homologação **nunca** aponta para o banco de produção.

## 2. Banco: migração de segurança

1. Faça backup (Database → Backups, ou `pg_dump`).
2. SQL Editor → cole e rode `supabase/migrations/20261128000100_dfp_v2_seguranca.sql`.
   - É idempotente: pode rodar de novo sem duplicar nada.
   - Migra `dfp_usuarios` → `dfp_servidores` **sem senhas**, apaga os hashes antigos e fecha a tabela.
   - Fecha o bucket `dfp_despachos`, que era público. Links públicos de PDFs da v1 deixam de abrir. Os documentos da v1 continuam validáveis pelo número e código.
   - Os avisos `WARNING` sobre números duplicados indicam colisões herdadas da numeração local da v1. Corrija-as e rode de novo para criar os índices únicos.
3. Diretório de servidores:
   - **Banco novo:** rode `supabase/seed/servidores_niteroi.CONFIDENCIAL.sql` (36 servidores). Confira antes quem deve ser `admin`.
   - **Banco migrado da v1:** os servidores já vieram de `dfp_usuarios`.
   - O arquivo tem dados pessoais. Não o publique nem o versione em repositório público.
4. Rode `supabase/tests/rodar_testes.sh` num Postgres **local** se quiser repetir a bateria de 40 testes de segurança. Nunca rode no projeto real: o script cria papéis e esquemas de teste.

## 3. Autenticação (Authentication → Settings)

| Configuração | Valor |
|---|---|
| Provedor E-mail | Ativo, com **Confirm email** ligado |
| Allow new users to sign up | **Ligado**. O 1º acesso cria o usuário, e o gatilho do banco recusa qualquer e-mail que não esteja em `dfp_servidores`. Alternativa: desligar e convidar pelo painel. |
| Template "Magic Link" | Incluir o código: `Seu código de acesso ao DFP Campo: {{ .Token }}`. O link `{{ .ConfirmationURL }}` também funciona. |
| Site URL / Redirect URLs | `https://dfp.niteroi.rj.gov.br/` (e a URL de homologação no outro projeto) |
| Senha | Mínimo 10 caracteres, letras + números; ativar *Leaked password protection* (plano Pro) |
| **SMTP próprio** | **Obrigatório em produção.** O SMTP embutido do Supabase envia poucos e-mails por hora. Use o SMTP institucional ou um provedor (Resend, SES) com SPF/DKIM no domínio da prefeitura. |
| Sessão | Expiração do JWT: 1 h; rotação do refresh token: ligada |

## 4. Edge Functions

```bash
supabase link --project-ref <REF>
supabase functions deploy ler-documento validar-documento despachar-webhooks
supabase secrets set \
  GEMINI_API_KEY=... GEMINI_MODEL=gemini-2.5-flash \
  RESEND_API_KEY=... DFP_EMAIL_FROM="Fiscalização de Posturas <nao-responda@fazenda.niteroi.rj.gov.br>" \
  DFP_ALLOWED_ORIGINS="https://dfp.niteroi.rj.gov.br" \
  DFP_AMBIENTE=producao DFP_CRON_SECRET="$(openssl rand -hex 32)"
# homologação: DFP_AMBIENTE=homologacao e DFP_EMAIL_SANDBOX_PARA=caixa-de-teste@fazenda.niteroi.rj.gov.br
```

- Mescle `supabase/config.toml`: `validar-documento` e `despachar-webhooks` ficam com `verify_jwt = false`. A primeira é pública por natureza e a segunda é protegida por segredo.
- Use a **API paga do Gemini**. Os termos do Google para serviços pagos dizem que prompts e respostas não são usados para melhorar produtos. Confirme isso na contratação, porque o tema entra no RIPD.
- O domínio do remetente precisa estar verificado no provedor de e-mail.

## 5. Fila de webhooks (opcional, só se houver integração)

Ative as extensões `pg_cron` e `pg_net`, guarde o `DFP_CRON_SECRET` no Vault e rode `supabase/sql/agendar_webhooks.sql`. Os receptores validam o cabeçalho `X-DFP-Assinatura: t=<unix>,v1=<HMAC-SHA256(segredo, "t.corpo")>`.

## 6. Publicação do app

1. Publique a pasta `app/` em um **domínio oficial** (ex.: `dfp.niteroi.rj.gov.br`) com HTTPS. O validador público e o QR Code dependem disso: um validador fora do domínio da prefeitura pode ser clonado para fraude.
2. Edite o `app/config.js` desse ambiente com `supabaseUrl`, a chave **publishable/anon**, `ambiente` e `validacaoBaseUrl`.
3. Cabeçalhos de segurança:
   - Cloudflare Pages / Netlify: o arquivo `app/_headers` já vem pronto. Troque `SEU-PROJETO`.
   - nginx: replique os mesmos cabeçalhos com `add_header`.
   - A CSP começa em *Report-Only*. Passe para obrigatória depois de 1–2 semanas sem violações.
4. No app, entre como admin → **Administração → Município** e grave a *URL oficial do validador*.
5. Recomendado: rode `bash scripts/vendorizar-libs.sh` e `node scripts/gerar-sri.mjs` numa máquina com internet. Assim as bibliotecas passam a sair do próprio domínio, com SRI.

## 7. Teste de aceite (homologação)

- [ ] 1º acesso de um fiscal: código por e-mail, definição de senha e entrada.
- [ ] E-mail fora do diretório é recusado.
- [ ] Fiscal só vê as próprias fichas. Coordenador vê a coordenação dele. Diretor e admin veem tudo.
- [ ] Emitir uma intimação online: número `INT-AAAA-NNNN`, PDF baixado e registro no validador.
- [ ] Modo avião: emitir um auto. O número sai definitivo. Ao voltar a rede, o documento é registrado com o **mesmo** número.
- [ ] Validador público sem código não valida; com o código, mostra dados mínimos e o link temporário do PDF.
- [ ] Envio por e-mail em homologação: vai só para a caixa de teste (sandbox).
- [ ] Admin → **Verificar integridade** da trilha: "Trilha íntegra".
- [ ] Sair: o aparelho fica sem cache de fichas e sem diretório.

## 8. Operação

- **Aparelho perdido:**
  1. Desative o servidor (Administração → Desativar).
  2. Revogue as sessões dele no painel Auth.
  3. Inutilize as faixas de talão abertas com `select public.dfp_inutilizar_reserva('<id>', 'aparelho extraviado');`. As reservas ficam em `dfp_numeracao_reservas`.
- **Webhooks:** acompanhe eventos `DEAD_LETTER` em `dfp_eventos_saida`.
- **Trilha de auditoria:** verifique a integridade uma vez por mês e exporte a trilha para o arquivo institucional, porque a tabela é append-only mas um superusuário ainda pode truncá-la.
- **Rollback:** restaure o backup do passo 2. A v1 continua utilizável a partir do backup.
