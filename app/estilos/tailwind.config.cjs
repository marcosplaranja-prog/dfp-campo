// Tailwind 3.4 — varre o index.html (inclusive as classes dentro dos templates JavaScript) e, desde a 2.14, as telas da
// integração carregadas sob demanda (integracoes.js).
module.exports = {
  content: ['./app/index.html', './app/integracoes.js'],
  theme: { extend: {} },
  plugins: [],
};
