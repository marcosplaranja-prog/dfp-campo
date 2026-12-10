# Fase 0 — Linha de base dos testes

> Regra 1 do roteiro: antes de mexer, rodar todos os testes e registrar.
> Esta é a linha de base da Fase 0, obtida com o script que o CI também usa (`scripts/ci-local.sh`).
> Ela substitui o registro bruto citado no plano (`docs/fases/FASE_0.md`).

- **Data:** 03/12/2026.
- **Código:** branch `fase-0-diagnostico`, commit `ca777a6` (= `bf00e57`, a 2.14.0 publicada + banco da 2.15, mais o plano da fase), com os arquivos da Fase 0 ainda sem commit.
- **App, banco, Edge Functions e agente:** sem nenhuma alteração.
- **Máquina:** Ubuntu 24.04.5, 4 CPUs, máquina compartilhada (uma suíte pesada por vez).

## Como reproduzir

```bash
npm ci                                       # ESLint, Prettier (só desenvolvimento)
export PGHOST=/tmp PGPORT=5433 PGUSER=postgres PGTZ=America/Sao_Paulo    # Postgres 16 LOCAL de teste (nunca o Supabase real)
export DENO=/caminho/do/deno DFP_CHROME=/caminho/do/chromium              # opcionais (padrão: deno no PATH; Chromium do Playwright)
bash scripts/ci-local.sh --com-integracao    # todas as etapas do CI + a integração com o e-Cidade (esta máquina tem o cluster)
```

Logs de cada etapa em `build/ci-logs/` (resumo em `build/ci-logs/resumo.txt`).

### Comandos exatos de cada etapa (o que o script roda)

| Etapa | Comando |
|---|---|
| lint | `npx eslint .` · `npx prettier --check .` · relatório: `deno lint supabase/functions ferramentas 'tests/**/*.ts'`, `deno fmt --check` (idem), `cd agente && deno lint && deno fmt --check` |
| sql | `DFP_TEST_DB=dfp_ci bash supabase/tests/rodar_testes.sh` (depois apaga `dfp_ci`, `dfp_ci_novo`, `dfp_ci_v1`) |
| deno | `python3 tests/assinatura/gerar_fixtures.py <tmp>/fixtures` e `DFP_FIXTURES=<tmp>/fixtures NO_COLOR=1 deno test --allow-env --allow-read --allow-net --allow-run=pdftotext,openssl --allow-write tests/` |
| importador | `node --test tests/importador/` |
| agente | `cd agente && deno task testar` |
| novidades | `node scripts/conferir-novidades.mjs` e `node scripts/gerar-icones.mjs --conferir` (as duas conferências do `preparar-publicacao.sh`) |
| e2e | `timeout 900 python3 tests/e2e/<suíte>.py`, uma por vez, nas 13 suítes (ordem: `run_e2e`, `run_entrega_ciencia`, `run_documentos`, `run_fase3`, `run_fase4`, `run_fase5`, `run_fase6`, `run_menu_usuario`, `run_sw`, `run_consulta_campo`, `run_novidades`, `run_integracoes`, `run_importacao`) |
| integracao (fora do CI) | `DENO=<deno> bash tests/integracao/rodar.sh` |

## Resultado

Rodada completa: `bash scripts/ci-local.sh --com-integracao`, das 04:10 às 04:21 (UTC) de 03/12/2026. Comparada com a tabela do plano (`docs/fases/FASE_0.md`, rodada anterior do mesmo dia, mesmo código):

| Etapa / suíte | Plano (rodada anterior) | Fase 0 (`ci-local.sh`) | Igual? |
|---|---|---|---|
| lint (novo) | — | ESLint **0 erros**, 12 avisos · Prettier ok · relatório Deno: `deno lint` 35 + 0, `deno fmt` 85/86 + 2/57 | novo |
| sql: banco (segurança, RLS, regras), testes 01–20 | 1.242 verificações, 0 falhas | **1.242 verificações, 0 falhas** (20 s) | sim |
| deno: Edge Functions e bibliotecas | 176 passaram, 0 falharam, 2 ignorados | **176 passaram, 0 falharam, 2 ignorados** (25 s) | sim |
| importador (Node) | 40/40 | **40 passaram, 0 falharam** | sim |
| agente do município | 45 passaram, 2 ignorados | **45 passaram, 0 falharam, 2 ignorados** (5 s) | sim |
| novidades da versão | ok (2.14.0) | **ok** (2.14.0: 12 destaques, 3 versões) + **ícones ok** (108 usados, todos no pacote) | sim |
| e2e: 13 suítes no Chrome sem interface | "200 verificações" (ver nota) | **191 verificações, 0 erros de JavaScript**; suíte a suíte, iguais à rodada anterior | sim |
| integração (fora do CI) | 8 testes / 51 etapas, 0 falhas | **8 passaram (51 etapas), 0 falharam** (1min22s de cenários; 127 s com a preparação) | sim |

**Nota sobre as 200 verificações.** A tabela do plano diz "200 verificações" nas suítes de tela. A soma das 13 suítes no registro bruto da própria rodada anterior é **191**: 55 + 23 + 11 + 9 + 8 + 12 + 8 + 6 + 3 + 13 + 14 + 20 + 9. As contagens suíte a suíte são idênticas às de agora, então o "200" foi erro de soma no plano. A linha de base correta é **191**.

### Suítes de tela, uma a uma

| Suíte | Verificações | Observação |
|---|---|---|
| `run_e2e` | 55 | Passou na **repetição**: a 1ª tentativa parou em 44, ver abaixo. Nas rodadas de 03:50 e da manhã passou de primeira. |
| `run_entrega_ciencia` | 23 | |
| `run_documentos` | 11 | |
| `run_fase3` | 9 | |
| `run_fase4` | 8 | |
| `run_fase5` | 12 | |
| `run_fase6` | 8 | |
| `run_menu_usuario` | 6 | |
| `run_sw` (PWA offline) | 3 | |
| `run_consulta_campo` | 13 | |
| `run_novidades` | 14 | |
| `run_integracoes` | 20 | |
| `run_importacao` | 9 | Na rodada completa **não rodou**: a porta 8862 estava ocupada pela ferramenta de outra equipe, e o script avisou e não executou. Rodou sozinha às 04:25, com a porta livre: 9/9, 0 erros de JavaScript. Também 9/9 às 04:02. |
| **Total** | **191** | 0 erros de JavaScript em todas |

### Intermitência em `run_e2e` (registrada, como manda o plano)

- **O que aconteceu.** Na 1ª tentativa, a suíte parou depois de 44 verificações, no Painel da Plataforma (`tests/e2e/run_e2e.py`, linhas 676–678):
  1. o teste grava a troca de plano;
  2. espera **o banco** confirmar;
  3. clica em "Ligar" no módulo `contencioso`.
- **A causa provável.** Sob carga (o navegador de outra equipe rodava ao mesmo tempo), a resposta da troca de plano redesenhou o painel de módulos **depois** do clique. O formulário de justificativa recém-aberto sumiu, e o botão "Confirmar" ficou invisível até o tempo esgotar.
- **A repetição passou** (55/55). É corrida do teste (espera o banco, não a tela), não do app.
- **Sugestão para a Fase 1:** esperar a tela redesenhar antes do clique. Na Fase 0, `tests/` não muda.
- O `ci-local.sh` repete uma vez a suíte que falha e registra a repetição no resumo e no log `e2e_run_e2e.falha1.log`.

### Resumo impresso pelo script (rodada completa)

```
== RESUMO (03/12/2026 04:21, 11min09s)
   lint        ok          3s  ESLint 0 erro(s), 12 aviso(s) · Prettier ok · relatório Deno: lint 35+0 problemas, fmt 85/86+2/57 arquivos
   sql         ok         20s  1242 verificações, 0 falhas
   deno        ok         30s  ok | 176 passed | 0 failed | 2 ignored (25s)
   importador  ok          0s  40 passaram, 0 falharam
   agente      ok          6s  ok | 45 passed | 0 failed | 2 ignored (5s)
   novidades   ok          0s  ok: novidades da versão 2.14.0 (12 destaque(s); 3 versão(ões) em novidades.json) · ícones ok
   e2e         FALHOU    483s  13 suítes, 182 verificações; repetidas (1ª tentativa falhou): run_e2e; falharam: run_importacao (…)
   integracao  ok        127s  ok | 8 passed (51 steps) | 0 failed (1m22s) · passos (t.step): 51 ok, 0 com falha, 0 ignorados (DEFEITO-J-n e afins)
== RESULTADO: 1 etapa(s) falharam

(04:25) E2E_SUITES=run_importacao bash scripts/ci-local.sh --so e2e
   run_importacao: ok, 9 verificações | == RESULTADO IMPORTAÇÃO 1 CLIQUE (celular 360x740 e 412x915): 9 verificações passaram, 0 erros de JavaScript
== RESULTADO: todas as etapas passaram
```

A rodada anterior desta fase (03:50–04:00) deu os mesmos números em todas as etapas. `run_e2e` passou de primeira e `run_importacao` esbarrou na mesma porta ocupada (ver Observações, item 4).

## Ambiente

| Ferramenta | Versão |
|---|---|
| PostgreSQL | 16.15 (Ubuntu), locale `C.UTF-8`, extensões do contrib (`pgcrypto`, `dblink`) |
| Deno | 2.9.6 |
| Node.js / npm | 22.23.5 / 10.9.9 |
| Python | 3.13.18, com Playwright 1.65.2 e cryptography 50.0.1 |
| Navegador | Chrome for Testing 158.0.8127.36 (Chromium do Playwright, `chromium-1243`), sem interface |
| openssl / pdftotext | 3.0.13 / 24.02.0 (poppler-utils) |
| PHP (só a integração) | 8.3.6 |
| ESLint / eslint-plugin-html / Prettier | 10.16.0 / 8.2.1 / 3.10.1 |

## Observações

1. **Fixtures de assinatura reproduzíveis.** As fixtures que o Deno usa (`DFP_FIXTURES`: PDFs assinados e certificados de uma AC fictícia) **não estão no repositório**: são geradas na hora por `tests/assinatura/gerar_fixtures.py`, com `openssl` e o pacote Python `cryptography`. O script gera os mesmos 46 arquivos da pasta usada na rodada de 03/12 (`fx211`), com chaves novas a cada execução. As datas fixas (o e-CPF vencido de 26/10 a 25/11/2025) estão no próprio gerador. Por isso o resultado não depende de pasta guardada em máquina nenhuma. Nada disso é certificado real.
2. **Ignorados (iguais à rodada de 03/12).** Esses testes só rodam à parte, quando as variáveis de banco estão definidas; nem o CI nem esta linha de base os rodam:
   - Deno, 2 testes: `tests/integracao_edge/funcoes_int_test.ts` e `tests/sei/integracao_banco_test.ts` precisam de banco com as Edge Functions;
   - agente, 2 testes: `agente/testes/integracao_ecidade.test.ts` e `integracao_sei.test.ts` precisam de banco-modelo do DFP e do e-Cidade.
3. **`deno.json` da raiz ganhou `"nodeModulesDir": "none"`.** Com um `package.json` na raiz (o do ESLint/Prettier), o Deno 2 passa a procurar os pacotes `npm:` em `node_modules/` e o `deno test tests/` quebra ("Could not find a matching package for 'npm:pkijs@4.0.1'"). A linha mantém o comportamento de antes: pacotes `npm:` do cache global do Deno, como sem `package.json`. Ela não muda nada nas Edge Functions publicadas, que não usam este arquivo.
   - O agente tem `deno.json` e `deno.lock` próprios e não foi afetado: 45 passaram, com e sem `package.json`.
   - A integração usa `tests/integracao/deno.json`: resolveu os módulos normalmente e passou, ver o resultado acima.
4. **Suítes de tela e portas.** As suítes usam o banco `dfp_e2e` e estas portas:
   - 8765 (app) e 8766 (ponte para o Postgres);
   - 8767 (`run_sw`) e 8768 (`run_novidades`);
   - 8862 e 8863 (`run_importacao`: cópia do app com service worker e "site de terceiro").

   O que aconteceu na rodada de 03:50:
   - `run_importacao` falhou duas vezes: 8 de 9 ok, tempo esgotado esperando a tela de login em `127.0.0.1:8862`.
   - A causa: a ferramenta de outra equipe (auditoria do app) ouvia na 8862 naquele momento.
   - Com a porta livre, passou sozinha (9/9) às 04:02 e às 04:25.

   O que mudou no `ci-local.sh` por causa disso:
   - antes de **cada** suíte, o script confere as portas que ela usa (lidas do próprio arquivo da suíte);
   - se alguma estiver ocupada por outro processo, diz qual e não executa a suíte, em vez de deixá-la esgotar o tempo. Foi o que aconteceu na rodada completa.
   - No CI isso não acontece: o runner é exclusivo do job.
5. **Simulação do job do banco, sem Docker.** O daemon do Docker não está disponível nesta máquina (`docker info`: "Cannot connect to the Docker daemon"). O job `banco` foi simulado assim:
   - um cluster Postgres 16 **novo**, criado do zero com `initdb --locale=C.UTF-8 --auth=trust` (o mesmo que o container `postgres:16` com `POSTGRES_HOST_AUTH_METHOD=trust` e `POSTGRES_INITDB_ARGS`);
   - conexão por **TCP** em `localhost:5544`, como no CI;
   - `bash scripts/ci-local.sh --so sql`.
   - Resultado: **1.242 verificações, 0 falhas**, incluindo o teste de concorrência com `dblink` (que conecta pelo socket do próprio servidor, como no container). No mesmo cluster, `run_menu_usuario` passou por TCP (6/6).
   - O cluster foi apagado no fim.
   - A validação com o container de verdade acontece no **primeiro push** ao GitHub.
6. **Lint:**
   - ESLint: 0 erros e 12 avisos (`no-unused-vars`); Prettier ok;
   - `deno lint`: 35 problemas na raiz, 0 no agente; `deno fmt --check`: 85/86 arquivos na raiz e 2/57 no agente, só relatório;
   - detalhes em `docs/fases/FASE_0_LINT_PENDENCIAS.md`.

## Validação do CI (`.github/workflows/ci.yml`)

- **`actionlint` 1.7.12**, com `shellcheck` 0.11.0 nos blocos `run:`: nenhum problema.
- **Prettier** no YAML: ok. **`shellcheck`** no `scripts/ci-local.sh`: nenhum problema.
- **Ações usadas** (majors conferidas nos repositórios oficiais em 03/12/2026):
  - `actions/checkout@v7`, `actions/setup-node@v7`, `actions/setup-python@v7`;
  - `actions/cache@v6`, `actions/upload-artifact@v7`;
  - `denoland/setup-deno@v2`, com Deno fixado em 2.9.6, o mesmo daqui.
- **Cada job chama `scripts/ci-local.sh --so <etapa>`.** O que foi validado aqui (as etapas e as contagens) é exatamente o que o CI roda.
- **Diferenças de ambiente que ficam:**
  - o Postgres do CI é a imagem oficial `postgres:16` (Debian), com o mesmo locale `C.UTF-8`;
  - o Chromium do CI é o que o Playwright 1.65.2 instala (build 1255). Aqui foi o 1243, que já estava na máquina. Nos dois casos é o Chromium completo em modo sem interface (`DFP_CHROME`), não o *headless shell*.
- **Só no primeiro push** (o repositório no GitHub ainda vai ser criado pelo cliente) se confirmam:
  - os serviços Postgres em container;
  - a instalação do Chromium com `playwright install --with-deps`;
  - os caches;
  - os artefatos de falha.
- **O que conferir no primeiro push:**
  - os 7 jobs verdes;
  - no resumo de cada job, as mesmas contagens da tabela acima;
  - o job `e2e` com as 13 suítes e 191 verificações.
