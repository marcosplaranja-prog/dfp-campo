/* DFP Campo v2 — Service Worker
 * - App shell em cache; a base jurídica do município (municipios/<id>/…) entra no cache no 1º uso: o app abre e funciona sem sinal.
 * - Bibliotecas de CDN em cache (stale-while-revalidate).
 * - v2.13.1: novidades.json no app shell; a versão nova avisa a página ("Nova versão disponível — Atualizar agora").
 * - v2.14: importador.js (importação 1 clique) no app shell; integracoes.js (telas do e-Cidade/SEI) entre os opcionais;
 *   "Compartilhar" do celular (Web Share Target, POST ./compartilhar): guarda título/texto/link num cache efêmero e abre
 *   ./#importar-compartilhado — o app lê, APAGA na hora e mostra a prévia (o texto não vai para a URL nem para o servidor).
 * - NUNCA guarda em cache chamadas ao Supabase (dados, autenticação, storage, Edge Functions).
 */
const VERSAO = 'dfp-campo-v2.14.0';
const V_APP = VERSAO.replace('dfp-campo-v', '');   // os módulos do app vão com a versão na URL (o index.html pede a mesma)
const SHELL = `${VERSAO}-shell`;
const RUNTIME = `${VERSAO}-runtime`;
const SHELL_FILES = ['./', './index.html', './config.js', './manifest.webmanifest', './data/faq.json', './icons/icon-192.png', './icons/icon-512.png',
  // v2.13.1: novidades da versão (o painel "Novidades da versão X" abre também sem sinal)
  './novidades.json',
  // v2.14: extrator da importação 1 clique (funciona sem sinal: colar e conferir)
  './importador.js?v=' + V_APP,
  // v2.1: bibliotecas hospedadas no próprio domínio (necessárias para abrir sem sinal)
  // v2.13: ícones só com os usados (lucide-dfp.js); os gráficos (chart.umd.js) e o mapa de calor saem da lista obrigatória
  './vendor/tailwind.css', './vendor/leaflet.css', './vendor/leaflet.js', './vendor/lucide-dfp.js',
  './vendor/jspdf.umd.min.js', './vendor/qrcode.js', './vendor/supabase.js'];
const OPCIONAIS = ['./vendor/pdfjs/pdf.min.mjs', './vendor/pdfjs/pdf.worker.min.mjs', './vendor/chart.umd.js', './vendor/leaflet-heat.js',
  './integracoes.js?v=' + V_APP];   // v2.14: telas da integração (só chefia/admin; baixadas sob demanda pelo app)
const COMPARTILHADO = 'dfp-compartilhado';   // efêmero: o app apaga ao ler (nunca guarda o texto)
const CDN_HOSTS = ['cdn.sheetjs.com', 'cdn.jsdelivr.net', 'tessdata.projectnaptha.com']; // só bibliotecas sob demanda (planilha, OCR)

self.addEventListener('install', (event) => {
  // cache: 'reload' — a versão nova do app sempre baixa os arquivos do servidor (nunca uma cópia antiga do cache HTTP do navegador)
  const novo = (u) => new Request(u, { cache: 'reload' });
  event.waitUntil(caches.open(SHELL).then((c) => c.addAll(SHELL_FILES.map(novo))
    // visualizador de PDF, gráficos e mapa de calor; se falhar, não impede a instalação
    .then(() => c.addAll(OPCIONAIS.map(novo)).catch(() => {}))).then(() => self.skipWaiting()));
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => !k.startsWith(VERSAO)).map((k) => caches.delete(k))))   // inclui o compartilhado não lido
      .then(() => self.clients.claim())
  );
});

function ehSupabase(url) {
  return /\.supabase\.(co|in)$/.test(url.hostname) || url.pathname.startsWith('/rest/v1') || url.pathname.startsWith('/auth/v1')
    || url.pathname.startsWith('/storage/v1') || url.pathname.startsWith('/functions/v1');
}

// v2.14: Web Share Target (manifest "share_target": POST ./compartilhar) → Nova Demanda preenchida para conferir
async function receberCompartilhado(req) {
  // revisão 2.14: só o "Compartilhar" do próprio celular (sem página de origem) ou o próprio app; POST vindo de outro site é ignorado
  let ref = '';
  try { ref = req.referrer && req.referrer !== 'about:client' ? new URL(req.referrer).origin : ''; } catch (e) { ref = 'invalido'; }
  if (ref && ref !== self.location.origin) return Response.redirect('./', 303);
  try {
    const fd = await req.formData();
    const campo = (n, max) => String(fd.get(n) || '').slice(0, max);
    const dados = { v: 2, origem: 'compartilhar', title: campo('title', 300), text: campo('text', 20000), url: campo('url', 1000), em: Date.now() };
    const c = await caches.open(COMPARTILHADO);
    await c.put('./__compartilhado.json', new Response(JSON.stringify(dados), { headers: { 'content-type': 'application/json' } }));
  } catch (e) { /* sem dados: o app avisa e oferece "Colar e preencher" */ }
  return Response.redirect('./#importar-compartilhado', 303);
}

self.addEventListener('fetch', (event) => {
  const req = event.request;
  const url = new URL(req.url);
  if (req.method === 'POST' && url.origin === self.location.origin && url.pathname.endsWith('/compartilhar')) {
    event.respondWith(receberCompartilhado(req));
    return;
  }
  if (req.method !== 'GET') return;
  if (ehSupabase(url)) return; // dados oficiais: sempre direto da rede

  // Navegação: rede primeiro (versão nova), cache como reserva offline
  if (req.mode === 'navigate') {
    event.respondWith(
      fetch(req).then((res) => {
        const copia = res.clone();
        caches.open(SHELL).then((c) => c.put('./index.html', copia));
        return res;
      }).catch(() => caches.match('./index.html'))
    );
    return;
  }

  // Mesma origem (config, base jurídica, ícones) e CDNs: stale-while-revalidate
  if (url.origin === self.location.origin || CDN_HOSTS.includes(url.hostname)) {
    event.respondWith(
      caches.match(req).then((emCache) => {
        const daRede = fetch(req).then((res) => {
          if (res && (res.ok || res.type === 'opaque')) {
            const copia = res.clone();
            caches.open(url.origin === self.location.origin ? SHELL : RUNTIME).then((c) => c.put(req, copia));
          }
          return res;
        }).catch(() => emCache);
        return emCache || daRede;
      })
    );
  }
});
