# DFP — Diligência e Fiscalização Pública

*Fiscal e cidade do mesmo lado.*

**DFP Campo** é o app do fiscal (demandas, vistoria, emissão, ciência); **DFP Gestão** é o nome que a chefia e a administração veem (distribuição, validação, produtividade, escalas e férias, contencioso, estatísticas). Os dois são o mesmo aplicativo: o nome muda pelo papel de quem entra. Em edital e decreto: "Sistema DFP de Diligência, Fiscalização e Gestão Pública".

Sistema de fiscalização em campo e gestão (PWA + Supabase/PostgreSQL). A segurança e as regras jurídicas ficam no **banco** (RLS, funções e gatilhos), não no navegador.

**Pronto para qualquer prefeitura:** o código não tem município embutido. Nomes oficiais, brasão, fuso, numeração, bairros, valores e legislação são **dados** do município. O mesmo pacote roda:

- **no seu computador**, como protótipo: município de demonstração, dados fictícios, IA e e-mail simulados;
- **no Supabase gerenciado** (região São Paulo);
- **no servidor próprio da prefeitura** (Docker, kit `deploy/`).

```
app/                         PWA (publicar no domínio oficial)
  index.html                 aplicativo
  config.js                  configuração da publicação (o do pacote aponta para o protótipo local)
  config.exemplo.js          modelo para homologação/produção
  vendor/                    bibliotecas e CSS compilado (o app não depende de CDN)
  municipios/<id>/           pacote de cada município: brasão e base-juridica.json (o de Niterói é o exemplo completo)
  municipios/<id>/           brasão (e base jurídica própria) de cada município
  sw.js, manifest, icons/    app instalável e offline
supabase/
  migrations/…_dfp_base.sql  esquema-base genérico (idempotente)
  municipios/<id>.sql        dados públicos de cada município (+ _modelo.sql)
  seed.sql                   município de DEMONSTRAÇÃO (dados fictícios) — só protótipo
  legado/migrar_v1.sql       migração de um banco da v1
  functions/                 ler-documento (IA + e-mail) · validar-documento · despachar-webhooks
  config.toml, templates/    Supabase local (supabase start) e e-mail do código de acesso
  tests/                     74 verificações do banco em 3 cenários de instalação
deploy/                      kit de instalação em servidor próprio (Docker): instalar, 1º admin, backup, atualizar
scripts/                     montar SQL para o SQL Editor, compilar CSS, atualizar bibliotecas, SRI
tests/e2e/                   testes ponta a ponta (Chrome headless) e do PWA offline
docs/                        guias (abaixo)
```

## Por onde começar

| Você quer… | Leia |
|---|---|
| **Rodar, publicar e testar o protótipo** (sem a prefeitura) | `docs/PASSO-A-PASSO-PROTOTIPO.md` |
| Implantar numa prefeitura (TI) | `docs/IMPLANTACAO.md` |
| Hospedar no datacenter da prefeitura | `docs/INSTALACAO-SERVIDOR-PROPRIO.md` |
| Preparar outra prefeitura | `docs/NOVO-MUNICIPIO.md` |
| Entender o modelo de segurança | `docs/ARQUITETURA.md` |
| Procuradoria e Encarregado de Dados | `docs/CHECKLIST-JURIDICO-LGPD.md` |

Protótipo local em 3 comandos (Docker e Node.js instalados):

```bash
npx supabase start                                                  # banco + login + arquivos + dados fictícios
npx supabase functions serve --env-file supabase/functions/.env.demo # IA e e-mail simulados
npx serve app -l 8080                                               # http://127.0.0.1:8080  (fiscal.ana@dfp-demo.test / Demo-DFP-2026)
```

## Testes e integração contínua

Um script roda todas as suítes, na mesma ordem e com os mesmos comandos do CI. O banco é sempre um **Postgres 16 local de teste**, nunca o projeto Supabase real.

```bash
npm ci                                                   # ESLint e Prettier (só desenvolvimento; nada vai para o app publicado)
bash scripts/ci-local.sh                                 # todas as etapas do CI
bash scripts/ci-local.sh --so sql,e2e                    # só algumas: lint sql deno importador agente novidades e2e
bash scripts/ci-local.sh --com-integracao                # + tests/integracao (precisa do cluster com a cópia do e-Cidade)
```

- **Padrões:**
  - banco: `PGHOST=/tmp PGPORT=5433 PGUSER=postgres PGTZ=America/Sao_Paulo`;
  - Deno: `DENO=<binário>`;
  - Chrome: `DFP_CHROME=<binário>`;
  - logs: `build/ci-logs/`, mais o resumo em `resumo.txt`.
- **Precisa de:** Node 22, Deno 2, Python 3 com Playwright e Chromium, `psql`, `openssl`, `pdftotext` (poppler-utils) e o pacote Python `cryptography`. Este último gera as fixtures fictícias de assinatura.
- **Código de saída:** 0 só se tudo passar.
- **CI** (`.github/workflows/ci.yml`): roda a cada push e pull request, em jobs paralelos, e cada job chama o mesmo script:
  - lint: ESLint e Prettier, com relatório de `deno lint` e `deno fmt`;
  - banco: suíte SQL num Postgres 16 em container;
  - Deno: Edge Functions e bibliotecas;
  - Node: importador;
  - agente;
  - novidades da versão;
  - ponta a ponta: 13 suítes no Chromium sem interface, incluindo o PWA offline.
  - Não usa segredos. Quando falha, guarda os logs e as capturas de tela como artefatos.
- **Fora do CI:** `tests/integracao`, que precisa da cópia do banco do e-Cidade (~1 GB, fora do repositório). Rode `bash scripts/ci-local.sh --com-integracao` antes de cada publicação.
- **Mais detalhes:**
  - linha de base e contagens: `docs/fases/FASE_0_LINHA_DE_BASE.md`;
  - pendências do lint: `docs/fases/FASE_0_LINT_PENDENCIAS.md`.

Histórico — na entrega da v2.1: **74/74** verificações do banco, **17/17** ponta a ponta sem erro de JavaScript e PWA reabrindo offline. Também foram testados:

- contra o **Supabase local real** (`supabase start`): login, RLS, talão, emissão, validador, IA e e-mail simulados;
- na **instalação de servidor próprio** (`deploy/instalar.sh`, duas execuções): login, RLS, app no navegador, 1º admin, backup e restauração.

## Dados pessoais

Nenhum dado pessoal vem no pacote. A carga inicial de servidores de uma prefeitura é um arquivo **confidencial** à parte. Ele roda depois de `municipios/<id>.sql`, nunca vai para o repositório (`.gitignore`: `*.CONFIDENCIAL.*`) e nunca é publicado.
