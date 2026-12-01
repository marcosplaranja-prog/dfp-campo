#!/usr/bin/env node
// v2.13 — LEVEZA: gera app/vendor/lucide-dfp.js só com os ícones que o app usa (o pacote completo do Lucide tem ~1.700 ícones
// e 356 KB; o app usa cerca de 1/10). Mesma API do Lucide (window.lucide.createIcons), mesmo SVG, mesmas classes.
// Uso: node scripts/gerar-icones.mjs   — rode depois de usar um ícone novo (data-lucide="...") no app ou na FAQ.
// Para conferir: node scripts/gerar-icones.mjs --conferir  (falha se algum ícone usado não estiver no arquivo gerado).
// Fonte: app/vendor/lucide.min.js (Lucide, licença ISC) — o arquivo completo continua no repositório como origem.
import { readFileSync, writeFileSync, readdirSync, statSync } from 'node:fs';
import { join } from 'node:path';
import vm from 'node:vm';

const RAIZ = new URL('../app/', import.meta.url).pathname;
const FONTE = join(RAIZ, 'vendor/lucide.min.js');
const SAIDA = join(RAIZ, 'vendor/lucide-dfp.js');

const fonte = readFileSync(FONTE, 'utf8');
const versao = (fonte.match(/lucide v([0-9.]+)/) || [])[1] || '?';
const ctx = { window: {}, self: {} }; ctx.globalThis = ctx; vm.createContext(ctx);
vm.runInContext(fonte, ctx);
const icones = (ctx.lucide || ctx.window.lucide).icons;
const pascal = (n) => n.replace(/(\w)(\w*)(_|-|\s*)/g, (d, c, p) => c.toUpperCase() + p.toLowerCase());

// todos os textos do app onde um nome de ícone pode aparecer: o HTML/JS principal e os JSON de dados (ex.: "icone" da FAQ)
const textos = [];
(function varrer(d) {
  for (const n of readdirSync(d)) {
    const p = join(d, n);
    if (n === 'vendor' || n === 'icons') continue;
    if (statSync(p).isDirectory()) varrer(p);
    else if (/\.(html|js|json)$/.test(n)) textos.push(readFileSync(p, 'utf8'));
  }
})(RAIZ);
const usados = new Set();
for (const t of textos) {
  // nomes literais entre aspas/crases (cobre data-lucide="x", icon: 'x', expressões como cond ? 'a' : 'b' e "icone": "x")
  for (const m of t.matchAll(/["'`]([a-z][a-z0-9]*(?:-[a-z0-9]+)*)["'`]/g)) if (icones[pascal(m[1])]) usados.add(m[1]);
  for (const m of t.matchAll(/data-lucide="([a-z0-9-]+)"/g)) if (icones[pascal(m[1])]) usados.add(m[1]);
}
const nomes = [...usados].sort();
const faltando = [];
for (const t of textos) for (const m of t.matchAll(/data-lucide="([a-z0-9-]+)"/g)) if (!icones[pascal(m[1])]) faltando.push(m[1]);
if (faltando.length) { console.error('Ícones inexistentes no Lucide:', [...new Set(faltando)].join(', ')); process.exit(1); }

if (process.argv.includes('--conferir')) {
  const atual = readFileSync(SAIDA, 'utf8');
  const sem = nomes.filter((n) => !atual.includes(`"${pascal(n)}":`));
  if (sem.length) { console.error('lucide-dfp.js desatualizado; faltam:', sem.join(', '), '\nRode: node scripts/gerar-icones.mjs'); process.exit(1); }
  console.log(`ok: ${nomes.length} ícones usados, todos em lucide-dfp.js`);
  process.exit(0);
}

const PADRAO = JSON.stringify({ xmlns: 'http://www.w3.org/2000/svg', width: 24, height: 24, viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', 'stroke-width': 2, 'stroke-linecap': 'round', 'stroke-linejoin': 'round' });
const mapa = {};
for (const n of nomes) {
  const [, attrs, filhos] = icones[pascal(n)];
  mapa[pascal(n)] = JSON.stringify(attrs) === PADRAO ? filhos : [filhos, attrs];
}
const js = `/*! lucide v${versao} — ISC License (https://lucide.dev/license). Subconjunto com os ${nomes.length} ícones usados pelo DFP Campo,
   gerado por scripts/gerar-icones.mjs a partir de lucide.min.js. Mesma API: lucide.createIcons({ nameAttr, attrs }). */
(function () {
  'use strict';
  var PADRAO = ${PADRAO};
  var I = ${JSON.stringify(mapa)};
  var NS = 'http://www.w3.org/2000/svg';
  function pascal(n) { return n.replace(/(\\w)(\\w*)(_|-|\\s*)/g, function (d, c, p) { return c.toUpperCase() + p.toLowerCase(); }); }
  function el(tag, attrs, filhos) {
    var e = document.createElementNS(NS, tag);
    Object.keys(attrs).forEach(function (k) { e.setAttribute(k, String(attrs[k])); });
    (filhos || []).forEach(function (f) { e.appendChild(el(f[0], f[1], f[2])); });
    return e;
  }
  function classes(lista) {
    var out = [];
    lista.forEach(function (c) { String(c || '').split(' ').forEach(function (x) { x = x.trim(); if (x && out.indexOf(x) < 0) out.push(x); }); });
    return out.join(' ');
  }
  function trocar(alvo, nomeAttr, extras) {
    var nome = alvo.getAttribute(nomeAttr); if (nome == null) return;
    var ic = I[pascal(nome)];
    if (!ic) { if (window.console) console.warn('[DFP] ícone fora do pacote (rode scripts/gerar-icones.mjs): ' + nome); return; }
    var filhos = Array.isArray(ic[0]) && typeof ic[0][0] !== 'string' ? ic[0] : ic;
    var base = filhos === ic ? PADRAO : ic[1];
    var proprios = {}; Array.prototype.forEach.call(alvo.attributes, function (a) { proprios[a.name] = a.value; });
    var attrs = {}; [base, { 'data-lucide': nome }, extras, proprios].forEach(function (o) { Object.keys(o).forEach(function (k) { attrs[k] = o[k]; }); });
    var cls = classes(['lucide', 'lucide-' + nome, proprios['class'], extras['class']]);
    if (cls) attrs['class'] = cls;
    if (alvo.parentNode) alvo.parentNode.replaceChild(el('svg', attrs, filhos), alvo);
  }
  window.lucide = {
    icons: I,
    createIcons: function (o) {
      o = o || {}; var nomeAttr = o.nameAttr || 'data-lucide'; var extras = o.attrs || {};
      Array.prototype.forEach.call(document.querySelectorAll('[' + nomeAttr + ']'), function (t) { trocar(t, nomeAttr, extras); });
    },
  };
})();
`;
writeFileSync(SAIDA, js);
console.log(`lucide-dfp.js: ${nomes.length} ícones, ${(js.length / 1024).toFixed(1)} KB (completo: ${(fonte.length / 1024).toFixed(0)} KB)`);
