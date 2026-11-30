/* DFP Campo v2 — Service Worker
 * - App shell em cache; a base jurídica do município (municipios/<id>/…) entra no cache no 1º uso: o app abre e funciona sem sinal.
 * - Bibliotecas de CDN em cache (stale-while-revalidate).
 * - NUNCA guarda em cache chamadas ao Supabase (dados, autenticação, storage, Edge Functions).
 */
const VERSAO = 'dfp-campo-v2.11.0';
const SHELL = `${VERSAO}-shell`;
const RUNTIME = `${VERSAO}-runtime`;
const SHELL_FILES = ['./', './index.html', './config.js', './manifest.webmanifest', './data/faq.json', './icons/icon-192.png', './icons/icon-512.png',
  // v2.1: bibliotecas hospedadas no próprio domínio (necessárias para abrir sem sinal)
  './vendor/tailwind.css', './vendor/leaflet.css', './vendor/leaflet.js', './vendor/chart.umd.js', './vendor/lucide.min.js',
  './vendor/jspdf.umd.min.js', './vendor/qrcode.js', './vendor/supabase.js'];
const CDN_HOSTS = ['cdn.sheetjs.com', 'cdn.jsdelivr.net', 'tessdata.projectnaptha.com']; // só bibliotecas sob demanda (planilha, OCR)

self.addEventListener('install', (event) => {
  event.waitUntil(caches.open(SHELL).then((c) => c.addAll(SHELL_FILES)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => !k.startsWith(VERSAO)).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

function ehSupabase(url) {
  return /\.supabase\.(co|in)$/.test(url.hostname) || url.pathname.startsWith('/rest/v1') || url.pathname.startsWith('/auth/v1')
    || url.pathname.startsWith('/storage/v1') || url.pathname.startsWith('/functions/v1');
}

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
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
