#!/usr/bin/env node
// Gera os hashes SRI (sha384) das bibliotecas de CDN usadas pelo DFP Campo.
// Uso (máquina com internet): node scripts/gerar-sri.mjs > sri.json
// Depois copie o objeto "sri" para o config.js e os atributos integrity para as tags <script> do index.html.
import { createHash } from 'node:crypto';

const LIBS = {
  supabase: 'https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.47.10/dist/umd/supabase.min.js',
  leaflet: 'https://unpkg.com/leaflet@1.9.4/dist/leaflet.js',
  chartjs: 'https://cdn.jsdelivr.net/npm/chart.js@4.4.1/dist/chart.umd.min.js',
  lucide: 'https://unpkg.com/lucide@0.460.0/dist/umd/lucide.min.js',
  jspdf: 'https://cdn.jsdelivr.net/npm/jspdf@2.5.1/dist/jspdf.umd.min.js',
  qrcode: 'https://cdn.jsdelivr.net/npm/qrcode-generator@1.4.4/qrcode.min.js',
  pdflib: 'https://cdn.jsdelivr.net/npm/pdf-lib@1.17.1/dist/pdf-lib.min.js',
  xlsx: 'https://cdn.sheetjs.com/xlsx-0.20.3/package/dist/xlsx.full.min.js',
  tesseract: 'https://cdn.jsdelivr.net/npm/tesseract.js@5.1.1/dist/tesseract.min.js'
};

const sri = {};
for (const [nome, url] of Object.entries(LIBS)) {
  const res = await fetch(url);
  if (!res.ok) { console.error(`falhou ${nome}: HTTP ${res.status}`); process.exitCode = 1; continue; }
  const buf = Buffer.from(await res.arrayBuffer());
  sri[nome] = 'sha384-' + createHash('sha384').update(buf).digest('base64');
  console.error(`${nome.padEnd(10)} ${sri[nome]}`);
}
console.log(JSON.stringify({ sri }, null, 2));
