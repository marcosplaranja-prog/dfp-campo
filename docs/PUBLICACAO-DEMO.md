# Registro da publicação de demonstração (sem segredos)

| Item | Valor |
|---|---|
| Projeto Supabase | `gezyjuzpubqveljhjjzy` (organização FIPO), região us-east-2 — **só demonstração** (produção: projeto novo em São Paulo) |
| API | `https://gezyjuzpubqveljhjjzy.supabase.co` |
| Chave pública do app | `sb_publishable_dGuApupnKmqODM6Z4k-tKw_cfYJ45hY` (pública por definição; a proteção é a RLS) |
| Banco | v1 e tabelas de outro sistema apagadas em 2026-11-29; esquema-base v2.1 em 7 migrações (`dfp_base_01…07`); impressão digital idêntica à de referência (59 funções, 20 políticas, RLS em todas as tabelas, nada executável pelo anônimo) |
| Dados | município `demo` (fictício): 6 servidores/logins, 7 fichas, 12 valores. Senhas dos logins: aleatórias e desconhecidas até rodar `supabase/nuvem/senhas-aleatorias-demo.sql` no SQL Editor |
| Funções | `ler-documento` v11 (exige login; substituiu a da v1, que estava aberta), `validar-documento` v1 (pública), `despachar-webhooks` v1 (segredo do cron) |
| Revisão de segurança do Supabase | sem erros; avisos intencionais (funções RPC do app para usuários logados; tabelas sem acesso direto); proteção contra senha vazada exige plano Pro |
| App | `build/publicar/dfp-demo` (gerado por `scripts/preparar-publicacao.sh`), ambiente `demonstracao` |

## Pendências (só pelo painel)
1. SQL Editor → `senhas-aleatorias-demo.sql` → guardar as senhas num cofre.
2. Edge Functions → Secrets: `DFP_AMBIENTE=demonstracao`, `DFP_IA_PROVEDOR=simulado`, `DFP_EMAIL_PROVEDOR=simulado`, `DFP_CRON_SECRET=<64 caracteres aleatórios>`, `DFP_ALLOWED_ORIGINS=<endereço do app>`.
3. Cloudflare Pages → publicar a pasta `dfp-demo`.
4. Authentication: Site URL e Redirect URL = endereço do app; Confirm email; senha ≥ 10 com letras e números; modelos Magic Link e Confirm signup = `supabase/templates/codigo-acesso.html`.
5. Storage → apagar os arquivos e o bucket `dfp_despachos` (v1).
6. Settings → API Keys → desativar as chaves legadas (anon/service_role) e testar o validador logo depois.
7. Conta Supabase com verificação em duas etapas.
8. No app (admin) → Administração → Município → URL oficial do validador = endereço do app.
