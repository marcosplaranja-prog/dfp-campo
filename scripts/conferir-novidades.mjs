#!/usr/bin/env node
// v2.13.1 — "Sempre que atualizar, mostrar o que mudou": confere app/novidades.json antes de publicar.
// Recusa (sai com erro) se a versão do app — service worker (app/sw.js), código (VERSAO_APP em app/index.html) e padrão do
// config (DFP_CONFIG.versao) — não for a mesma ou não tiver entrada em novidades.json; ou se o arquivo estiver mal formado:
// mais recente primeiro, data AAAA-MM-DD, título, destaques com ícone existente no Lucide, texto de até 160 caracteres (linguagem
// do usuário), papéis válidos (fiscal, chefia, admin) e ação válida ("aba" com alvo conhecido — na Administração, opcionalmente o
// assunto em "grupo" (v2.14) — ou "menu") e, opcionalmente (v2.14), "modulos": o destaque só aparece no município que
// contratou pelo menos um deles (chaves de public.features). Também exige que o
// service worker guarde novidades.json (o painel abre sem sinal). Revisão da 2.13.1: confere também a versão gravada nos
// arquivos de configuração que scripts/nova-versao.sh atualiza (app/config.js, app/config.exemplo.js, deploy/app/gerar-config.sh
// e a imagem em deploy/docker-compose.dfp.yml) — o config.js sobrescreve o padrão do código e a instalação em servidor próprio
// mostraria a versão antiga em Administração › Ambiente.
// Uso: node scripts/conferir-novidades.mjs     (chamado por scripts/preparar-publicacao.sh)
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import vm from 'node:vm';

const RAIZ = new URL('../app/', import.meta.url).pathname;
const erros = [];
const ler = (f) => readFileSync(join(RAIZ, f), 'utf8');

const sw = ler('sw.js');
const html = ler('index.html');
const vSw = (sw.match(/^const VERSAO = 'dfp-campo-v([0-9]+\.[0-9]+\.[0-9]+)';/m) || [])[1];
// versão do código: "const VERSAO_PADRAO = { versao: 'X.Y.Z' }" (a linha que scripts/nova-versao.sh atualiza) ou "const VERSAO_APP = 'X.Y.Z'"
const vApp = (html.match(/const VERSAO_PADRAO = \{ versao: '([0-9]+\.[0-9]+\.[0-9]+)' \}/) || html.match(/const VERSAO_APP = '([0-9]+\.[0-9]+\.[0-9]+)';/) || [])[1];
// padrão do config (DFP_CONFIG.versao): literal ou a própria VERSAO_APP
const vCfg = /\bversao: VERSAO_APP,/.test(html) ? vApp : (html.match(/\bversao: '([0-9]+\.[0-9]+\.[0-9]+)',/) || [])[1];
if (!vSw) erros.push('app/sw.js: não achei "const VERSAO = \'dfp-campo-vX.Y.Z\';"');
if (!vApp) erros.push('app/index.html: não achei a versão do código (const VERSAO_PADRAO = { versao: \'X.Y.Z\' })');
if (!vCfg) erros.push('app/index.html: não achei a versão padrão do config (versao: VERSAO_APP)');
if (vSw && vApp && vSw !== vApp) erros.push(`versões diferentes: service worker ${vSw} × código (VERSAO_APP) ${vApp}`);
if (vSw && vCfg && vSw !== vCfg) erros.push(`versões diferentes: service worker ${vSw} × config padrão (DFP_CONFIG.versao) ${vCfg}`);
if (!/['"]\.\/novidades\.json['"]/.test(sw)) erros.push('app/sw.js: "./novidades.json" precisa estar no app shell (SHELL_FILES) para abrir sem sinal');

// a mesma versão nos arquivos de configuração (os que scripts/nova-versao.sh troca); arquivo ausente no pacote não é conferido
const REPO = new URL('../', import.meta.url).pathname;
const lerRepo = (f) => { try { return readFileSync(join(REPO, f), 'utf8'); } catch (e) { return null; } };
const novaVersao = vSw ? ` — rode: bash scripts/nova-versao.sh ${vSw}` : '';
for (const f of ['app/config.js', 'app/config.exemplo.js', 'deploy/app/gerar-config.sh']) {
  const t = lerRepo(f); if (t === null) continue;
  const v = (t.match(/\bversao: '([0-9]+\.[0-9]+\.[0-9]+)'/) || [])[1];
  if (!v) erros.push(`${f}: não achei "versao: 'X.Y.Z'"`);
  else if (vSw && v !== vSw) erros.push(`${f}: versão ${v} diferente da do service worker (${vSw})${novaVersao}`);
}
// v2.14: módulos do app carregados sob demanda (o app recusa módulo de outra versão — ver loadLib em app/index.html)
for (const f of ['app/importador.js', 'app/integracoes.js']) {
  const t = lerRepo(f); if (t === null) continue;
  const v = (t.match(/^  const VERSAO = '([0-9]+\.[0-9]+\.[0-9]+)';/m) || [])[1];
  if (!v) erros.push(`${f}: não achei "const VERSAO = 'X.Y.Z';"`);
  else if (vSw && v !== vSw) erros.push(`${f}: versão ${v} diferente da do service worker (${vSw})${novaVersao}`);
}
if (!/\.\/importador\.js\?v=' \+ V_APP/.test(sw)) erros.push('app/sw.js: "./importador.js?v=" + V_APP precisa estar no app shell (importação 1 clique sem sinal)');
{
  const t = lerRepo('deploy/docker-compose.dfp.yml');
  const v = t === null ? null : (t.match(/dfp-campo-app:([0-9]+\.[0-9]+\.[0-9]+)/) || [])[1];
  if (v && vSw && v !== vSw) erros.push(`deploy/docker-compose.dfp.yml: imagem dfp-campo-app:${v} diferente da versão ${vSw}${novaVersao}`);
}

// ícones do Lucide (a mesma fonte do gerador de ícones)
const fonte = ler('vendor/lucide.min.js');
const ctx = { window: {}, self: {} }; ctx.globalThis = ctx; vm.createContext(ctx);
vm.runInContext(fonte, ctx);
const icones = (ctx.lucide || ctx.window.lucide).icons;
const pascal = (n) => n.replace(/(\w)(\w*)(_|-|\s*)/g, (d, c, p) => c.toUpperCase() + p.toLowerCase());

const ABAS = ['distribuicao', 'repositorio', 'estatisticas', 'contribuintes', 'legislacao', 'equipe', 'minhas-demandas', 'ficha', 'ferias',
  'documentos', 'pos-campo'];
const PAINEIS = ['pendencias', 'consultar', 'estatisticas'];
// v2.14: assunto da Administração (aba "equipe") que a ação abre
const GRUPOS = ['equipe', 'municipio', 'leis', 'seguranca', 'integracoes'];
const PAPEIS = ['fiscal', 'chefia', 'admin'];
// v2.14: módulos contratáveis (chaves de public.features); o app esconde o destaque do município sem nenhum deles
const MODULOS = ['campo_core', 'painel_gestor', 'dossie_reincidencia', 'ciencia_revistoria', 'ia_enquadramento', 'portal_autorregularizacao',
  'contencioso', 'roteirizacao_campanhas', 'multi_fiscalizacoes', 'api_webhooks', 'apreensao_deposito', 'escalas_ferias',
  'integracao_ecidade', 'integracao_sei'];
const semver = (v) => String(v).split('.').map((x) => parseInt(x, 10));
const cmp = (a, b) => { const x = semver(a), y = semver(b); for (let i = 0; i < 3; i++) if (x[i] !== y[i]) return x[i] < y[i] ? -1 : 1; return 0; };

let lista = null;
try { lista = JSON.parse(ler('novidades.json')); } catch (e) { erros.push(`app/novidades.json: JSON inválido (${e.message})`); }
if (lista !== null) {
  if (!Array.isArray(lista) || !lista.length) erros.push('app/novidades.json: precisa ser uma lista com pelo menos uma versão');
  else {
    const vistas = new Set();
    lista.forEach((v, i) => {
      const onde = `novidades.json[${i}]${v && v.versao ? ` (${v.versao})` : ''}`;
      if (!v || typeof v !== 'object') { erros.push(`${onde}: entrada inválida`); return; }
      if (!/^\d+\.\d+\.\d+$/.test(String(v.versao || ''))) erros.push(`${onde}: "versao" no formato X.Y.Z`);
      else {
        if (vistas.has(v.versao)) erros.push(`${onde}: versão repetida`);
        vistas.add(v.versao);
        if (i > 0 && /^\d+\.\d+\.\d+$/.test(String(lista[i - 1].versao || '')) && cmp(lista[i - 1].versao, v.versao) <= 0) erros.push(`${onde}: a lista vai da versão mais recente para a mais antiga`);
      }
      if (!/^\d{4}-\d{2}-\d{2}$/.test(String(v.data || ''))) erros.push(`${onde}: "data" no formato AAAA-MM-DD`);
      if (!String(v.titulo || '').trim() || String(v.titulo).length > 160) erros.push(`${onde}: "titulo" obrigatório (até 160 caracteres)`);
      if (!Array.isArray(v.destaques) || !v.destaques.length) { erros.push(`${onde}: "destaques" precisa ter pelo menos um item`); return; }
      v.destaques.forEach((x, j) => {
        const o = `${onde}.destaques[${j}]`;
        if (!x || typeof x !== 'object') { erros.push(`${o}: item inválido`); return; }
        if (!x.icone || !icones[pascal(String(x.icone))]) erros.push(`${o}: ícone "${x.icone}" não existe no Lucide`);
        const t = String(x.texto || '').trim();
        if (!t) erros.push(`${o}: "texto" obrigatório`);
        else if ([...t].length > 160) erros.push(`${o}: texto com ${[...t].length} caracteres (máximo 160, linguagem do usuário)`);
        if (/<[a-z/]/i.test(t)) erros.push(`${o}: texto simples, sem HTML`);
        if (x.papeis !== undefined && (!Array.isArray(x.papeis) || !x.papeis.length || x.papeis.some((p) => !PAPEIS.includes(p)))) erros.push(`${o}: "papeis" só com ${PAPEIS.join(', ')}`);
        if (x.modulos !== undefined && (!Array.isArray(x.modulos) || !x.modulos.length || x.modulos.some((m) => !MODULOS.includes(m)))) erros.push(`${o}: "modulos" só com ${MODULOS.join(', ')}`);
        if (x.acao !== undefined) {
          const a = x.acao || {};
          if (a.tipo === 'aba') {
            if (!ABAS.includes(a.alvo)) erros.push(`${o}: ação "aba" com alvo desconhecido "${a.alvo}" (use ${ABAS.join(', ')})`);
            if (a.painel !== undefined && (a.alvo !== 'documentos' || !PAINEIS.includes(a.painel))) erros.push(`${o}: "painel" só na aba documentos (${PAINEIS.join(', ')})`);
            if (a.grupo !== undefined && (a.alvo !== 'equipe' || !GRUPOS.includes(a.grupo))) erros.push(`${o}: "grupo" só na aba equipe (${GRUPOS.join(', ')})`);
            if (a.grupo !== undefined && !new RegExp(`data-admin-ir="${String(a.grupo).replace(/[^\w-]/g, '')}"`).test(html)) erros.push(`${o}: "grupo" sem botão na Administração (${a.grupo})`);
            if (a.foco !== undefined && !new RegExp(`id="${String(a.foco).replace(/[^\w-]/g, '')}"`).test(html)) erros.push(`${o}: "foco" aponta para um elemento que não existe (${a.foco})`);
          } else if (a.tipo !== 'menu') erros.push(`${o}: ação com "tipo" "aba" ou "menu"`);
        }
      });
    });
    if (vSw && !vistas.has(vSw)) erros.push(`a versão ${vSw} não tem entrada em app/novidades.json — escreva o que mudou (em linguagem do usuário) antes de publicar`);
    if (vSw && vistas.size && cmp(lista[0].versao, vSw) > 0) erros.push(`app/novidades.json começa por ${lista[0].versao}, mais nova que a do app (${vSw})`);
  }
}

if (erros.length) {
  console.error('ERRO: novidades da versão — publicação recusada:\n  - ' + erros.join('\n  - '));
  process.exit(1);
}
const atual = lista.find((v) => v.versao === vSw);
console.log(`ok: novidades da versão ${vSw} (${atual.destaques.length} destaque(s); ${lista.length} versão(ões) em novidades.json)`);
