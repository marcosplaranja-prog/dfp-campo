# Fase 0 — Pendências do lint (ESLint e Deno)

> Levantamento de 03/12/2026 na branch `fase-0-diagnostico` (código da 2.14.0 + banco da 2.15).
> **Nada do app foi corrigido nesta fase** (regra da Fase 0: nenhum comportamento muda). Esta lista é o ponto de partida da Fase 1.
> Como reproduzir: `npm ci && npm run lint` (ESLint) e `bash scripts/ci-local.sh --so lint` (ESLint + Prettier + relatório Deno).

## Resumo

| Verificação | Resultado no código atual | Falha o CI? |
|---|---|---|
| ESLint — erros (regras de erro real) | **0 erros** (2 falsos positivos resolvidos na configuração, ver abaixo) | Sim: qualquer erro novo |
| ESLint — avisos (`no-unused-vars`, `no-constant-condition`) | **12 avisos**, todos `no-unused-vars` | Não |
| Prettier (`npm run format:check`) | ok: só arquivos novos são conferidos | Sim |
| `deno lint` (supabase/functions, tests, ferramentas) | 35 problemas (32 são `no-import-prefix`) | Não (só relatório nesta fase) |
| `deno lint` (agente, com a configuração dele) | 0 problemas | Não |
| `deno fmt --check` (raiz, sem configuração de formato) | 85 de 86 arquivos fora do padrão | Não (só relatório) |
| `deno fmt --check` (agente, `lineWidth` 160) | 2 de 57 arquivos fora do padrão | Não (só relatório) |

## ESLint

### O que é verificado

- `app/index.html` (os scripts embutidos, via `eslint-plugin-html`), `app/integracoes.js`, `app/importador.js`, `app/sw.js`, `app/config*.js`.
- `scripts/*.mjs`, `tests/importador/`, `tests/e2e/fake-supabase.js` e o próprio `eslint.config.js`.
- **Fora:** `app/vendor/`, `build/`, `node_modules/`, `deploy/supabase/` e o código Deno (`supabase/functions/`, `agente/`, `ferramentas/`, `tests/**/*.ts`), que fica com o `deno lint`.
- Globais declarados: navegador, Service Worker (`app/sw.js`), Node (scripts e testes) e as bibliotecas carregadas pelo app (`supabase`, `jspdf`, `Chart`, `L`, `lucide`, `pdfjsLib`, `PDFLib`, `Tesseract`, `QRCode`/`qrcode`, `XLSX`) mais os objetos que o próprio app publica em `window` (`DFP_CONFIG`, `DFP_Integracoes`, `ImportadorDemanda`, `DFP_VALIDADORES`).

### Regras (todas de erro real)

- **Erro** (falha o CI):
  - `no-undef`, `no-unreachable`, `no-unreachable-loop`, `no-fallthrough`;
  - `no-dupe-keys`, `no-dupe-args`, `no-dupe-else-if`, `no-dupe-class-members`, `no-duplicate-case`, `no-redeclare`;
  - `no-self-assign`, `no-self-compare`, `no-cond-assign` (exceto entre parênteses), `no-func-assign`, `no-import-assign`, `no-const-assign`, `no-class-assign`, `no-ex-assign`, `no-global-assign`, `no-shadow-restricted-names`;
  - `use-isnan`, `valid-typeof`, `no-compare-neg-zero`, `no-unsafe-negation`, `no-unsafe-finally`, `no-unsafe-optional-chaining`;
  - `getter-return`, `no-setter-return`, `no-async-promise-executor`, `for-direction`;
  - `no-sparse-arrays`, `no-obj-calls`, `no-new-native-nonconstructor`, `no-invalid-regexp`, `no-empty-character-class`, `no-misleading-character-class`, `no-loss-of-precision`, `no-debugger`.
- **Aviso** (não falha): `no-unused-vars` (argumentos e `catch` não contam) e `no-constant-condition` (laços `while (true)` não contam).
- Nenhuma regra de estilo: o estilo é do Prettier, e só para arquivos novos.

### Erros encontrados na primeira execução (todos falsos positivos)

| Arquivo:linha | Regra | Classificação | Tratamento |
|---|---|---|---|
| `app/index.html:12761` | `no-undef` (`DFP_VALIDADORES`) | **Falso positivo.** O próprio app publica `window.DFP_VALIDADORES = { validarCNPJ, validarCPF, validarDocumentoFiscal }` (linha 3155) e o uso vem protegido por `window.DFP_VALIDADORES && …`. No navegador, propriedade de `window` é global. | Declarado como global conhecido no `eslint.config.js` (o app não muda). |
| `app/index.html:12803` | `no-undef` (`DFP_VALIDADORES`) | Idem. | Idem. |

Com isso, **o código atual tem 0 erros** e o CI falha em qualquer erro, ou seja, só em erro **novo**.

- **Se uma regra nova** acusar erros antigos que não possam ser corrigidos na hora, use o baseline do próprio ESLint, e não comentários no `index.html`:
  - `npx eslint . --suppress-rule <regra>` grava `eslint-suppressions.json` (arquivo + regra + quantidade); o CI passa a falhar só com ocorrências além dessas;
  - depois de corrigir: `npx eslint . --prune-suppressions`.

### Avisos existentes (`no-unused-vars`) — pendências para a Fase 1

Nenhum é bug: são nomes que sobraram de versões anteriores. **Atenção:** dois dos módulos `(() => { … })()` abaixo (`Campanhas` e `SyncAutomatico`) **executam** ao carregar o app e registram eventos; só o nome não é usado. Neles, não remover o bloco, só o `const`.

| Arquivo:linha | Nome | O que é | Sugestão (Fase 1) |
|---|---|---|---|
| `app/index.html:3006` | `SP_LIST_NAME` | constante da antiga integração SharePoint | remover |
| `app/index.html:3007` | `SP_DOCS_LIBRARY` | idem | remover |
| `app/index.html:3057` | `PDFJS_VERSION` | versão do pdf.js anotada, não usada (a versão real vem de `app/vendor/pdfjs`) | remover ou usar na carga |
| `app/index.html:3453` | `ci` | `Direitos.config('ciencia', {})` lido e não usado | conferir se a configuração de ciência deveria ser aplicada ali; senão remover |
| `app/index.html:4363` | `Campanhas` | **módulo que executa** (registra os eventos do botão "Campanha") | trocar `const Campanhas = (() => …)()` por `(() => …)()` |
| `app/index.html:4912` | `isAdminTestContext` | função nunca chamada | remover |
| `app/index.html:4922` | `fichaMapInstance` | variável atribuída e nunca lida | remover |
| `app/index.html:4923` | `fichaMarker` | idem | remover |
| `app/index.html:5093` | `me` | `getCurrentUser()` chamado e o resultado não usado | remover a variável (a chamada não tem efeito colateral relevante) |
| `app/index.html:8175` | `SyncAutomatico` | **módulo que executa** (sincronização periódica: `setInterval`, `visibilitychange`, `online`) | como `Campanhas` |
| `app/index.html:16467` | `ComunicacaoOficialEngine` | código morto: só define `record()` (registro local + RPC `dfp_registrar_comunicacao`), que **nada chama**. A entrega por WhatsApp/AR/e-mail hoje passa pelos RPCs `dfp_entrega_*` (2.10+). | confirmar que o registro foi mesmo substituído e remover o bloco inteiro |
| `app/integracoes.js:1283` | `muni` | `C.municipio()` lido e não usado | remover |

### Regras avaliadas e não adotadas (só estilo ou falso positivo neste código)

| Regra | Ocorrências | Por que ficou de fora |
|---|---|---|
| `no-useless-assignment` | 9 (`app/index.html` 5202, 5247, 6590, 8825, 10889, 10890; `app/importador.js:656`; `app/sw.js:52`) | Valor inicial (`let x = ''`) sobrescrito em todos os caminhos: inofensivo. |
| `no-promise-executor-return` | 3 (`app/index.html` 8571, 9251, 9712) | `new Promise((r) => setTimeout(r, n))`: o retorno é ignorado pelo `Promise`, sem efeito. |
| `no-control-regex` | 1 (`app/index.html:14455`) | Intencional: remove caracteres de controle de texto colado. |
| `no-use-before-define` | 740 | O app usa declarações de função "içadas" (hoisting) de propósito. |
| Demais do `eslint:recommended` testadas (`no-case-declarations`, `no-template-curly-in-string`, `array-callback-return`, `no-irregular-whitespace` etc.) | 0 | Sem ocorrência. As que apontam erro real entraram na lista acima. |

## Prettier

- **Configuração:** `.prettierrc.json` (160 colunas, a mesma largura do `deno fmt` do agente; aspas simples; ponto e vírgula).
- **Só arquivos novos** são conferidos. O `.prettierignore` lista:
  - os arquivos de código que já existiam antes da Fase 0 (`index.html`, `integracoes.js`, `importador.js`, `sw.js`, configs, JSON de dados, scripts e testes);
  - o vendor, o build e o lock do npm;
  - o código Deno (formatado por `deno fmt`);
  - o SQL;
  - o contrato de integração v2 (congelado);
  - o Markdown.
- **Markdown fica fora do Prettier** de propósito: são documentos de texto corrido com tabelas largas, editados por várias frentes em paralelo. Formatar não muda comportamento e só geraria diferenças grandes.

## Deno (só relatório nesta fase)

### `deno lint` — supabase/functions, tests, ferramentas (configuração da raiz: regras padrão)

| Regra | Qtde | Onde | Observação |
|---|---|---|---|
| `no-import-prefix` | 32 | imports `npm:`/`jsr:` direto no código (`_shared/*`, `ler-documento`, `leis-ia`, testes) | Escolha de projeto (as Edge Functions não usam mapa de imports). Decidir na Fase 1: mapa de imports no `deno.json` **ou** desligar a regra. |
| `no-unused-vars` | 1 | `supabase/functions/ler-documento/index.ts:12` (`type Esquema` importado e não usado) | Só tipo; sem efeito em execução. |
| `require-await` | 1 | `supabase/functions/ler-documento/index.ts:142` (`async function executarIa` sem `await`) | Sem efeito (continua devolvendo `Promise`). |
| `no-control-regex` | 1 | `supabase/functions/_shared/email_seguro.ts:19` | Intencional: limpa caracteres de controle do texto do e-mail. |

### `deno lint` — agente

- 0 problemas (com `no-explicit-any` desligada no `agente/deno.json`).

### `deno fmt --check`

- **Raiz:** 85 de 86 arquivos fora do padrão. A raiz **não tem** configuração de `fmt`, e o padrão do Deno é 80 colunas e aspas duplas; o código foi escrito com ~160 colunas. Decidir o estilo (provavelmente `lineWidth: 160`, como o agente) antes de formatar, numa mudança só de formato.
- **Agente:** 2 de 57 (`agente/README.md` e `agente/testes/integracao_sei.test.ts`).

### Para virar bloqueante (sugestão para a Fase 1)

1. Configurar `lint`/`fmt` no `deno.json` da raiz.
2. Formatar num commit separado, só de formato.
3. Trocar o relatório do `scripts/ci-local.sh` por verificação que falha.
