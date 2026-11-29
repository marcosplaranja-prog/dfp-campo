#!/usr/bin/env python3
"""Teste do Service Worker: instala, guarda o app shell e reabre a página SEM rede."""
import subprocess
import sys
import time

from playwright.sync_api import sync_playwright

import os
APP = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), 'app')
CHROME = os.environ.get('DFP_CHROME')
web = subprocess.Popen([sys.executable, '-m', 'http.server', '8767', '--bind', '127.0.0.1', '--directory', APP],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
time.sleep(0.8)
try:
    with sync_playwright() as p:
        b = p.chromium.launch(**({'executable_path': CHROME} if CHROME else {}), args=['--no-sandbox'])
        ctx = b.new_context()
        # CDNs externas indisponíveis neste ambiente: respondem vazio (o teste foca no app shell)
        ctx.route(lambda u: not u.startswith('http://localhost'), lambda r: r.fulfill(status=200, body='', content_type='application/javascript'))
        page = ctx.new_page()
        page.goto('http://localhost:8767/index.html')
        page.wait_for_function("() => navigator.serviceWorker && navigator.serviceWorker.controller !== undefined", timeout=5000)
        page.evaluate("navigator.serviceWorker.ready")
        page.wait_for_timeout(800)
        chaves = page.evaluate("caches.keys()")
        n = page.evaluate("(async () => { const c = await caches.open((await caches.keys()).find(k => k.endsWith('-shell'))); return (await c.keys()).map(r => r.url.split('/').pop()); })()")
        assert any(k.endswith('-shell') for k in chaves), chaves
        assert {'index.html', 'config.js', 'faq.json', 'manifest.webmanifest'} <= set(n), n
        print('  ✓ Service Worker instalado; app shell em cache:', ', '.join(sorted(set(n))))
        # base jurídica do município (pacote municipios/<id>/): entra no cache no 1º uso e abre sem rede
        assert page.evaluate("fetch('municipios/niteroi-rj/base-juridica.json').then(r => r.ok)")
        page.wait_for_timeout(500)
        n = page.evaluate("(async () => { const c = await caches.open((await caches.keys()).find(k => k.endsWith('-shell'))); return (await c.keys()).map(r => r.url.split('/').pop()); })()")
        assert 'base-juridica.json' in n, n
        print('  ✓ base jurídica do pacote do município guardada no aparelho no 1º uso')
        page.reload()
        page.wait_for_timeout(500)
        ctx.set_offline(True)
        page.reload()
        page.wait_for_selector('#loginScreen', state='attached', timeout=5000)
        assert 'DFP Campo' in page.title()
        assert page.evaluate("fetch('municipios/niteroi-rj/base-juridica.json').then(r => r.json()).then(j => j.legal_docs.length)") == 5
        print('  ✓ sem rede, a página e a base jurídica do município abrem a partir do cache (campo sem sinal)')
        b.close()
finally:
    web.terminate()
