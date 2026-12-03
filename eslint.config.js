// DFP Campo — ESLint (Fase 0: só VERIFICAÇÃO, sem alterar comportamento). Regras escolhidas só entre as que apontam erro real
// (variável não declarada, código inalcançável, chave duplicada…). Estilo fica com o Prettier (só arquivos novos: .prettierignore).
// Código Deno (supabase/functions, agente, tests/**/*.ts, ferramentas) fica com `deno lint` / `deno fmt` — não entra aqui.
// Na criação (Fase 0) o código já existente não tinha nenhum erro real por estas regras; os avisos e os falsos positivos estão
// em docs/fases/FASE_0_LINT_PENDENCIAS.md. O CI falha em qualquer ERRO (= erro novo); aviso não falha.
//   npm run lint                                   verifica (o que o CI roda)
// Se uma regra NOVA acusar erros em código antigo que não se possa corrigir na hora, use o baseline do próprio ESLint em vez de
// mexer no app: `npx eslint . --suppress-rule <regra>` grava eslint-suppressions.json (arquivo + regra + quantidade; o CI passa
// a falhar só com ocorrências além dessas) e, depois de corrigir, `npx eslint . --prune-suppressions` tira o que não ocorre mais.
'use strict';

const globals = require('globals');
const html = require('eslint-plugin-html');

// Só regras de erro real. no-unused-vars e no-constant-condition ficam como aviso (não falham o CI).
const REGRAS = {
  'no-undef': 'error',
  'no-unused-vars': ['warn', { args: 'none', caughtErrors: 'none', varsIgnorePattern: '^_', ignoreRestSiblings: true }],
  'no-unreachable': 'error',
  'no-dupe-keys': 'error',
  'no-dupe-args': 'error',
  'no-dupe-else-if': 'error',
  'no-dupe-class-members': 'error',
  'no-duplicate-case': 'error',
  'no-self-assign': 'error',
  'no-unsafe-finally': 'error',
  'no-unsafe-negation': 'error',
  'no-cond-assign': ['error', 'except-parens'],
  'no-func-assign': 'error',
  'no-import-assign': 'error',
  'no-const-assign': 'error',
  'no-class-assign': 'error',
  'no-ex-assign': 'error',
  'use-isnan': 'error',
  'valid-typeof': 'error',
  'no-redeclare': 'error',
  'getter-return': 'error',
  'no-setter-return': 'error',
  'no-compare-neg-zero': 'error',
  'no-sparse-arrays': 'error',
  'no-obj-calls': 'error',
  'no-new-native-nonconstructor': 'error',
  'no-invalid-regexp': 'error',
  'no-loss-of-precision': 'error',
  'no-unsafe-optional-chaining': 'error',
  'for-direction': 'error',
  'no-empty-character-class': 'error',
  'no-misleading-character-class': 'error',
  'no-global-assign': 'error',
  'no-shadow-restricted-names': 'error',
  'no-async-promise-executor': 'error',
  'no-unreachable-loop': 'error',
  'no-self-compare': 'error',
  'no-fallthrough': 'error',
  'no-debugger': 'error',
  'no-constant-condition': ['warn', { checkLoops: false }],
};

// Bibliotecas carregadas pelo index.html (app/vendor, sob demanda por loadLib) e objetos que o próprio app publica em window.
const BIBLIOTECAS = {
  supabase: 'readonly', // vendor/supabase.js
  jspdf: 'readonly', // vendor/jspdf.umd.min.js (window.jspdf.jsPDF)
  Chart: 'readonly', // vendor/chart.umd.js (garantirGraficos)
  L: 'readonly', // vendor/leaflet.js (+ leaflet-heat.js)
  lucide: 'readonly', // vendor/lucide-dfp.js
  pdfjsLib: 'readonly', // vendor/pdfjs (pdf.js 4.x)
  PDFLib: 'readonly', // vendor/pdf-lib.min.js
  Tesseract: 'readonly', // vendor/tesseract.min.js
  QRCode: 'readonly',
  qrcode: 'readonly', // vendor/qrcode.js
  XLSX: 'readonly', // SheetJS (sob demanda)
  DFP_CONFIG: 'readonly', // config.js
  DFP_Integracoes: 'readonly', // integracoes.js
  ImportadorDemanda: 'readonly', // importador.js
  DFP_VALIDADORES: 'readonly', // index.html publica window.DFP_VALIDADORES (validarCPF/validarCNPJ) e o usa como global
};

module.exports = [
  {
    // Fora do ESLint: terceiros, gerados, segredos locais e código Deno (deno lint).
    ignores: ['node_modules/**', 'build/**', 'app/vendor/**', 'deploy/supabase/**', 'supabase/functions/**', 'agente/**', 'ferramentas/**', '.wrangler/**'],
  },
  { linterOptions: { reportUnusedDisableDirectives: 'off' } },
  {
    // PWA: index.html (scripts embutidos, via eslint-plugin-html) e os módulos carregados sob demanda.
    files: ['app/**/*.html', 'app/**/*.js'],
    ignores: ['app/sw.js'],
    plugins: { html },
    languageOptions: {
      ecmaVersion: 'latest',
      sourceType: 'script',
      globals: { ...globals.browser, ...BIBLIOTECAS },
    },
    rules: REGRAS,
  },
  {
    // importador.js também roda no Node (testes: require) — formato UMD.
    files: ['app/importador.js'],
    languageOptions: { globals: { module: 'readonly' } },
  },
  {
    // Service Worker: só os globais do SW (window e document não existem lá).
    files: ['app/sw.js'],
    languageOptions: { ecmaVersion: 'latest', sourceType: 'script', globals: { ...globals.serviceworker } },
    rules: REGRAS,
  },
  {
    // Cliente Supabase simulado, injetado na página pelos testes ponta a ponta (roda no navegador).
    files: ['tests/e2e/**/*.js'],
    languageOptions: { ecmaVersion: 'latest', sourceType: 'script', globals: { ...globals.browser } },
    rules: REGRAS,
  },
  {
    files: ['scripts/**/*.mjs', '**/*.mjs'],
    languageOptions: { ecmaVersion: 'latest', sourceType: 'module', globals: { ...globals.node } },
    rules: REGRAS,
  },
  {
    files: ['tests/importador/**/*.js', '**/*.cjs', 'eslint.config.js'],
    languageOptions: { ecmaVersion: 'latest', sourceType: 'commonjs', globals: { ...globals.node } },
    rules: REGRAS,
  },
];
