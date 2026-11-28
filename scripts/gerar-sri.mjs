#!/usr/bin/env node
// Gera app/vendor/SHA384SUMS (hash SRI de cada biblioteca hospedada no próprio domínio) para conferência e auditoria.
// Uso: node scripts/gerar-sri.mjs   — rode depois de atualizar app/vendor/. Compare com o arquivo da versão anterior.
import { createHash } from 'node:crypto';
import { readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { join, relative } from 'node:path';

const raiz = new URL('../app/vendor/', import.meta.url).pathname;
const arquivos = [];
(function varrer(d) {
  for (const n of readdirSync(d).sort()) {
    const p = join(d, n);
    if (statSync(p).isDirectory()) varrer(p); else if (n !== 'SHA384SUMS') arquivos.push(p);
  }
})(raiz);
const linhas = arquivos.map((p) => `sha384-${createHash('sha384').update(readFileSync(p)).digest('base64')}  ${relative(raiz, p)}`);
writeFileSync(join(raiz, 'SHA384SUMS'), linhas.join('\n') + '\n');
console.log(linhas.join('\n'));
