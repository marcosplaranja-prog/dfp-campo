# DFP Campo v2 — Fiscalização de Posturas (SMF / FIPO Niterói)

Sistema de fiscalização em campo e gestão, agora com segurança de nível de produção. A segurança e as regras jurídicas ficam no **banco** (Supabase/Postgres com RLS), não no navegador.

```
app/                      PWA (publicar no domínio oficial)
  index.html              aplicativo
  config.js               configuração POR AMBIENTE (URL + chave pública)
  sw.js, manifest.webmanifest, icons/   app instalável e offline
  data/base-juridica.json normas, catálogo de infrações e tabela de valores
  _headers                cabeçalhos de segurança / CSP
supabase/
  migrations/…_dfp_v2_seguranca.sql   migração (idempotente; migra a v1)
  functions/              ler-documento · validar-documento · despachar-webhooks
  seed/…CONFIDENCIAL.sql  carga inicial do diretório (dados pessoais — não publicar)
  sql/agendar_webhooks.sql
  tests/                  ambiente simulado + 40 testes de segurança
tests/e2e/                testes ponta a ponta (Chrome headless + Postgres)
scripts/                  SRI e hospedagem local das bibliotecas
docs/                     implantação, arquitetura, checklist jurídico/LGPD
```

## Começar

1. Leia `docs/IMPLANTACAO.md` e siga a ordem: banco → Auth → Edge Functions → app.
2. Leve `docs/CHECKLIST-JURIDICO-LGPD.md` à Procuradoria e ao Encarregado de Dados.
3. Para entender o modelo de segurança, veja `docs/ARQUITETURA.md`. Para a lista de mudanças, `CHANGELOG.md`.

## Testes

```bash
# Segurança do banco (Postgres 15+ local; NUNCA no projeto real)
PGHOST=localhost PGPORT=5432 PGUSER=postgres supabase/tests/rodar_testes.sh

# Ponta a ponta (requer Python + Playwright e os pacotes npm pdfjs-dist e pdf-lib)
PGHOST=localhost PGPORT=5432 python3 tests/e2e/run_e2e.py
python3 tests/e2e/run_sw.py
```

Resultado na entrega: **40/40** testes de segurança, **17/17** testes ponta a ponta sem erro de JavaScript e PWA reabrindo offline.
