# Registro da publicação de demonstração (sem segredos)

| Item | Valor |
|---|---|
| Projeto Supabase | `uzvcibmiuaocljzdldti`, região **São Paulo (sa-east-1)** — só demonstração, dados fictícios |
| API | `https://uzvcibmiuaocljzdldti.supabase.co` |
| Chave pública do app | `sb_publishable_9a4BYNyWeh4erRCcwu9tsw_62XNTsFV` (pública por definição; a proteção é a RLS) |
| Banco | esquema-base v2.1 em 7 migrações (`dfp_base_01…07`); impressão digital idêntica à de referência (59 funções, 20 políticas, RLS em todas as tabelas, nada executável pelo anônimo, buckets privados) |
| Dados | município `demo` (fictício): 6 servidores/logins, 7 fichas, 12 valores. Senhas dos logins: aleatórias e desconhecidas até rodar `supabase/nuvem/senhas-aleatorias-demo.sql` no SQL Editor |
| Funções | `ler-documento` v2 (IA + e-mail com aviso de entrega), `verificar-assinatura` (exige login), `validar-documento` (pública), `confirmar-recebimento` (pública, token), `email-eventos` (assinatura do provedor), `despachar-webhooks` e `monitorar-leis` (segredo do cron) |
| Banco v2.3 | migração `dfp_assinaturas_email` aplicada e conferida (mesma impressão digital do teste local) |
| Situação em 30/11 | servidor saudável, **nenhum acesso registrado**: o app ainda não foi publicado; `URL do validador` do município demo vazia |
| Banco v2.2 | migração `dfp_monitor_leis` aplicada e conferida (mesma impressão digital do teste local); prazos legais do município demo preenchidos |
| Revisão de segurança do Supabase | sem erros; avisos intencionais (funções RPC do app para usuários logados, que conferem o perfil por dentro; tabelas só do servidor, sem acesso direto); proteção contra senha vazada exige plano Pro |
| Banco v2.4 (SaaS Fase 1) | migração `saas_fase1` aplicada em 30/11; município `demo` no plano **Personalizado (Sem Cobrança)** com os 12 módulos da época (**14 a partir da 2.14.0**: Integração e-Cidade e Integração SEI, que no Personalizado precisam de personalização própria — rode de novo o arquivo do município ou ligue em Plataforma → Módulos), Posturas ativa, base jurídica de exemplo (pacote de Niterói); conferido como fiscal (não vê nada comercial e opera) e como administrador da plataforma |
| Administração da plataforma | 1 login (e-mail do responsável pelo projeto), servidor `u_plataforma` no município `demo`; senha inicial provisória marcada para troca (`trocar_senha`) — trocar no 1º acesso |
| Funções v2.4 | `leis-ia` (nova), `ler-documento` v3, `verificar-assinatura` v2 e `despachar-webhooks` v2 (conferem o módulo do município) |
| App | `build/publicar/dfp-demo` (gerado por `scripts/preparar-publicacao.sh`), ambiente `demonstracao` |
| Projeto antigo | `gezyjuzpubqveljhjjzy` (us-east-2) pausado — apagar pelo painel |

## Pendências (só pelo painel)
1. Projeto antigo: abrir `gezyjuzpubqveljhjjzy` → Settings → General → **Delete project**.
2. SQL Editor (projeto novo) → `senhas-aleatorias-demo.sql` → guardar as senhas num cofre.
3. Edge Functions → **Secrets** → Add new secret, um por linha:
   - `DFP_AMBIENTE` = `demonstracao`
   - `DFP_IA_PROVEDOR` = `anthropic` (ou `simulado` para testar sem IA)
   - `ANTHROPIC_API_KEY` = chave criada em platform.claude.com → API Keys (cole só no painel)
   - `DFP_EMAIL_PROVEDOR` = `simulado`
   - `DFP_CRON_SECRET` = 64 caracteres aleatórios (gerador de senhas ou `openssl rand -hex 32`)
   - `DFP_ALLOWED_ORIGINS` = endereço do app (ex.: `https://dfp-demo.pages.dev`)
   - opcionais: `ANTHROPIC_MODEL` (padrão `claude-opus-5-5`), `ANTHROPIC_EFFORT` (`low`/`medium`/`high`), `GEMINI_API_KEY` (só para ditado por áudio)
4. SQL Editor → `supabase/nuvem/agendar-monitor-leis.sql`, trocando `COLE_AQUI_O_DFP_CRON_SECRET` pelo mesmo segredo do passo 3 (não salve o arquivo preenchido).
5. Cloudflare Pages → publicar a pasta `dfp-demo` (versão 2.3.0). O endereço gerado (ex.: `https://dfp-demo.pages.dev`) é o caminho de acesso; use-o também em `DFP_ALLOWED_ORIGINS` e na URL do validador (passo 9).
6. Authentication: Site URL e Redirect URL = endereço do app; Confirm email; senha ≥ 10 com letras e números; modelos Magic Link e Confirm signup = `supabase/templates/codigo-acesso.html`.
7. Settings → API Keys → desativar as chaves legadas (anon/service_role) e testar o validador logo depois.
8. Conta Supabase com verificação em duas etapas.
9. No app (admin) → Administração → Município → URL oficial do validador = endereço do app.

10. (Opcional) Resend → Webhooks → `https://uzvcibmiuaocljzdldti.supabase.co/functions/v1/email-eventos` e segredo `RESEND_WEBHOOK_SECRET` (aviso de entrega).
11. Administração → Município → Endereço do chat de suporte = página do chatbot (MyChatBot).

## Publicação automática (desde a 2.14.4)

O fluxo `.github/workflows/publicar-demo.yml` publica a demonstração sozinho: quando o CI termina verde num commit da `master`, ele
gera o pacote com `scripts/preparar-publicacao.sh` e envia com o Wrangler para o projeto `dfp-demo` que já existe (mesmo endereço).
O projeto foi criado por envio direto (arrastar o zip), e o Cloudflare não liga esse tipo de projeto ao GitHub; por isso o envio sai
do GitHub Actions. Precisa de dois segredos no repositório: `CLOUDFLARE_API_TOKEN` (permissão "Account › Cloudflare Pages › Edit")
e `CLOUDFLARE_ACCOUNT_ID`. Se o "Production branch" do projeto no Cloudflare não for `main`, crie a variável
`DFP_DEMO_BRANCH_PRODUCAO` com o nome certo. As migrações do banco continuam manuais e vêm antes do app.

