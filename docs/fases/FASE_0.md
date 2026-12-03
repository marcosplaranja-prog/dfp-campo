# Fase 0 — Diagnóstico e base de segurança (PLANO para aprovação)

> Roteiro: `docs/ROTEIRO_EVOLUCAO.md`. Branch: `fase-0-diagnostico`.
> **Situação: aguardando aprovação.** Nada além deste plano e da cópia do roteiro foi alterado.

## Modelo e esforço

| | Recomendado pelo roteiro | Sessão atual | Troca necessária? |
|---|---|---|---|
| Modelo | Opus 5.5 | Opus 5.5 | Não |
| Esforço | alto | extra-alto (acima de alto) | Não |

## Linha de base (regra 1): todos os testes rodados antes da fase

- Data: 03/12/2026.
- Código: branch `master`, commit `bf00e57` (2.14.0 publicada + banco da 2.15 em andamento).
- Máquina: local, Postgres 16 de teste, Chromium sem interface.

| Suíte | Comando | Resultado |
|---|---|---|
| Banco (segurança, RLS, regras): testes SQL 01–20 | `DFP_TEST_DB=<banco> bash supabase/tests/rodar_testes.sh` | **1.242 verificações, 0 falhas** |
| Edge Functions e bibliotecas (Deno) | `deno test … tests/` | **176 passaram, 0 falharam**, 2 ignorados (rodam à parte, com banco) |
| Importador de demandas (Node) | `node --test tests/importador/` | **40/40** |
| Agente do município | `cd agente && deno task testar` | **45 passaram**, 2 ignorados (rodam com banco + e-Cidade) |
| Novidades da versão | `node scripts/conferir-novidades.mjs` | ok (2.14.0) |
| Ponta a ponta no navegador | `python3 tests/e2e/run_*.py` (13 suítes) | **191 verificações, 0 erros de JavaScript**; inclui `run_sw` (PWA offline: 3) — corrigido: a soma anterior, "200", estava errada |
| Integração completa (DFP + Edge + agente + cópia real do e-Cidade + simulador do SEI) | `bash tests/integracao/rodar.sh` | **8 testes / 51 etapas, 0 falhas** |

Registro bruto: `scratchpad/v214/final.out` (vai copiado para `docs/fases/FASE_0_LINHA_DE_BASE.md` na execução).

## O que o diagnóstico já mostra (antes de começar)

A seção "Estrutura atual" do roteiro descreve uma versão antiga. O repositório real (2.14.0) é bem maior:

| Roteiro diz | Repositório hoje |
|---|---|
| 3 Edge Functions (ler-documento, validar-documento, despachar-webhooks) | **15 Edge Functions** (inclui assinatura, ciência, férias, leis-ia, integração e-Cidade/SEI) + **agente do município** (`agente/`) |
| `supabase/seed/` com carga CONFIDENCIAL | A carga confidencial fica **fora do repositório** (`/home/user/CONFIDENCIAL-fora-do-pacote`); `.gitignore` bloqueia `*.CONFIDENCIAL.*` |
| 40 testes de segurança | **1.242 verificações SQL em 20 arquivos** |
| 17 e2e + 1 offline | **13 suítes e2e (191 verificações)**, incluindo o offline, mais as suítes Deno, Node, agente e ponta a ponta |
| index.html único | index.html com ~17 mil linhas, já com 2 módulos separados (`integracoes.js`, `importador.js`) carregados sob demanda com SRI |

Várias entregas de fases futuras **já existem em parte**:
- **Fase 2:** `tenants`, planos, módulos, leis por município, valores por município.
- **Fase 3:** e-Cidade, SEI, webhooks HMAC, conferência de assinatura gov.br/ICP.
- **Fase 4:** kit de servidor próprio em `deploy/`, IA com provedor configurável.
- **Fase 5:** mapa de calor, rota, portal público, produtividade.

O DIAGNÓSTICO vai medir, fase a fase, **o que já existe, o que falta e o que precisa ser refeito**. A ideia é não reconstruir o que já funciona: o roteiro pede "nada de regressão".

## Entregas da Fase 0

1. **`docs/DIAGNOSTICO.md`**
   - Mapa de módulos e funções do `index.html` (por aba e tela, com linhas).
   - Mapa dos 2 módulos separados e do service worker.
   - Tabelas, políticas RLS e funções `SECURITY DEFINER`, levantadas a partir de um banco montado do zero.
   - As 15 Edge Functions e o agente.
   - Dependências externas: bibliotecas em `app/vendor` com versão e SRI, Supabase, Cloudflare Pages, provedores de IA e e-mail, gov.br/ICP, e-Cidade, SEI.
   - Dívidas técnicas, aproveitando o parecer técnico de 02/12 e a revisão independente da 2.14, com os itens ainda abertos.
   - **Análise de lacunas** do roteiro: para cada fase de 1 a 6, o que já está pronto, o que falta e o risco.
2. **Linha de base** (`docs/fases/FASE_0_LINHA_DE_BASE.md`): a tabela acima, com os comandos exatos para reproduzir.
3. **Integração contínua** (`.github/workflows/ci.yml`), disparada em cada push e pull request:
   - banco: Postgres 16 em container rodando `supabase/tests/rodar_testes.sh`;
   - Deno, Node (importador) e agente;
   - ponta a ponta no Chrome sem interface (13 suítes, incluindo o `run_sw` do PWA offline);
   - novidades da versão e ESLint.
   - **Fora do CI:** a suíte `tests/integracao`, porque precisa da cópia do banco do e-Cidade (~1 GB, que não vai para o repositório). Fica documentada para rodar antes de cada publicação.
   - Junto, **`scripts/ci-local.sh`**, que roda exatamente as mesmas etapas aqui ou em qualquer máquina.
4. **ESLint + Prettier, sem alterar comportamento:**
   - ESLint (`eslint.config.js` + `eslint-plugin-html` para o JS dentro do `index.html`) só com regras que acusam erro real (variável não declarada, código inalcançável, chave duplicada etc.).
   - Os avisos existentes viram uma lista de pendências, sem corrigir nesta fase.
   - Prettier com configuração do projeto, aplicado só a arquivos novos. `index.html`, `integracoes.js`, `importador.js` e o vendor ficam em `.prettierignore`: reformatar 17 mil linhas geraria uma mudança enorme e arriscada, sem ganho de comportamento.
   - `package.json` na raiz só com dependências de desenvolvimento. Nada disso entra no pacote publicado (`build/`).
5. **`docs/adr/`** com:
   - o modelo de ADR;
   - **ADR-001 — Pilha atual:** PWA em arquivo único, Supabase (Postgres/RLS/Auth/Storage/Edge), Cloudflare Pages, Deno no servidor e no agente, provedores de IA configuráveis. Por que cada escolha e as consequências.
6. CHANGELOG atualizado e resumo final para você.

## Arquivos afetados

- **Novos:**
  - `docs/ROTEIRO_EVOLUCAO.md` (já salvo);
  - `docs/fases/FASE_0.md` e `FASE_0_LINHA_DE_BASE.md`;
  - `docs/DIAGNOSTICO.md`;
  - `docs/adr/0000-modelo.md` e `docs/adr/ADR-001-pilha-atual.md`;
  - `.github/workflows/ci.yml` e `scripts/ci-local.sh`;
  - `package.json`, `package-lock.json`, `eslint.config.js`, `.prettierrc.json` e `.prettierignore`.
- **Alterados:**
  - `CHANGELOG.md`;
  - `.gitignore` (só se precisar).
- **Sem mudanças:**
  - app, banco (nenhuma migração), Edge Functions e agente;
  - publicação na demonstração (nada é publicado nesta fase).

## Riscos e como reverter

| Risco | Como trato |
|---|---|
| O Postgres do CI não ter as extensões que os testes usam (o banco local tem extensões no padrão Supabase) | Verificar na execução. Se faltar alguma, usar imagem com as extensões ou criar só o que os testes precisam, sempre documentado. |
| Suíte de tela intermitente no CI (já houve uma: `run_novidades`) | Repetir só a suíte que falhou uma vez, registrando a repetição; corrigir a causa se reaparecer. |
| ESLint acusar muitos erros falsos no `index.html` (variáveis globais vindas das bibliotecas) | Declarar os globais conhecidos e manter só regras de erro real. |
| Nenhum risco ao sistema em uso | Nada do app, do banco ou da publicação muda. |

**Reversão:** a fase só acrescenta arquivos. Para desfazer, basta não juntar a branch, ou `git revert` do commit da fase.

## Decisões que preciso de você

1. **CI no GitHub.** O projeto DFP **não tem repositório no GitHub** (só git local). Sem ele, o GitHub Actions não roda.
   - **Proposta:** criar um repositório **privado** na sua conta (ex.: `dfp-campo`) e enviar as branches. Confiro antes que não vai nenhum segredo: o `.gitignore` já bloqueia `.env` e `*.CONFIDENCIAL.*`, e a chave publicável do Supabase é pública por natureza.
   - **Alternativa:** deixo o `ci.yml` pronto e o `scripts/ci-local.sh` funcionando aqui. O CI passa a rodar quando você criar o repositório.
2. **"Nunca rodar migração no Supabase real."**
   - Entendo que o projeto de **produção** é o do app `dfp-campo-fipo`, no qual nunca mexi.
   - O projeto da **demonstração** (dados fictícios, `dfp-demo`) é onde as versões vêm sendo publicadas, e ele também abriga o sistema de Alvará.
   - **Proposta:** daqui em diante, tratar a demonstração como **homologação** e só publicar nela ao fim de cada fase, com a sua aprovação.
   - Ou você prefere um projeto de homologação separado?
3. **O que estava na fila.** Estavam em andamento:
   - a **2.15**: telas da produtividade e das escalas; correções urgentes do parecer, como segundo fator no login, validador honesto e meio de ciência por tipo de ato;
   - a **auditoria de qualidade**.

   **Proposta:**
   - a auditoria de qualidade vira parte deste DIAGNÓSTICO;
   - as correções de segurança do parecer entram na fase do roteiro onde se encaixam (Fase 6, ou antes, se você quiser);
   - a 2.15 (produtividade) segue como **Fase 5.3 — Metas e produtividade**, que é o mesmo tema.

   Ou prefere terminar a 2.15 antes de começar o roteiro?
