#!/usr/bin/env python3
"""SERVICE WORKER: (A) resposta de erro da navegação (503 de proxy/CDN/implantação) fica guardada como index.html e é o que abre sem sinal;
(B) sinal fraco: navegação "rede primeiro" sem tempo-limite — o app instalado demora o tempo da rede para abrir, mesmo com tudo em cache.
Servidor: harness/srv.py (cópia do app) com o modo controlado pelo arquivo harness/_modo."""
import os
import subprocess
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'harness'))
import h  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

PORTA = 8864
URL = f'http://127.0.0.1:{PORTA}/index.html'
MODO = os.path.join(h.HARN, '_modo')


def modo(m):
    open(MODO, 'w').write(m)


def main():
    modo('normal')
    h.preparar_banco()
    procs = h.subir()
    srv = subprocess.Popen([sys.executable, os.path.join(h.HARN, 'srv.py'), str(PORTA), h.APPC], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(0.8)
    try:
        with sync_playwright() as p:
            b = h.navegador(p)
            ctx = b.new_context(service_workers='allow', viewport={'width': 412, 'height': 915}, is_mobile=True, has_touch=True)
            page = ctx.new_page()
            page.on('dialog', lambda d: d.accept())
            page.goto(URL)
            page.wait_for_selector('#loginScreen:not(.hidden)', timeout=20000)
            page.fill('#loginEmailInput', h.email('u_fiscal'))
            page.fill('#loginSenhaInput', h.SENHA[h.email('u_fiscal')])
            page.click('#formTelaLogin button[type=submit]')
            page.wait_for_selector('#loginScreen', state='hidden', timeout=20000)
            page.wait_for_timeout(4000)
            print('[0] SW controlando a página?', page.evaluate('!!navigator.serviceWorker.controller'), '| caches:', page.evaluate('caches.keys()'))
            # (B) sinal fraco: a navegação demora 25 s para responder
            ctx.set_offline(True)
            t0 = time.time()
            page.reload()
            page.wait_for_selector('#view-minhas-demandas:not(.hidden), #loginScreen:not(.hidden)', timeout=60000)
            print(f'[1] sem sinal (rede recusa na hora): app aberto em {time.time() - t0:.1f}s (do cache)')
            ctx.set_offline(False)
            modo('lento:25')
            t0 = time.time()
            page.reload(timeout=90000)
            page.wait_for_selector('#view-minhas-demandas:not(.hidden), #loginScreen:not(.hidden)', timeout=90000)
            print(f'[2] sinal fraco (servidor responde em 25 s): app aberto em {time.time() - t0:.1f}s — tudo estava em cache')
            # (A) 503 vira o index.html guardado
            modo('503')
            page.reload()
            page.wait_for_timeout(1500)
            print('[3] servidor em pane (503) com rede: página mostrada =', page.inner_text('body')[:80].replace('\n', ' '))
            modo('normal')
            ctx.set_offline(True)
            page.reload()
            page.wait_for_timeout(2500)
            txt = page.inner_text('body')[:120].replace('\n', ' ')
            print('[4] depois, SEM sinal (servidor já normal): página aberta =', txt)
            print('    o app abriu?', page.evaluate("!!document.getElementById('formFichaVistoria')"))
            page.screenshot(path=os.path.join(h.AUD, 'capturas', 'sw_503_guardado_offline.png'))
            ctx.set_offline(False)
            page.reload()
            page.wait_for_timeout(2500)
            print('[5] com sinal de novo: o app abriu?', page.evaluate("!!document.getElementById('formFichaVistoria')"))
            b.close()
    finally:
        modo('normal')
        srv.terminate()
        h.descer(procs)


if __name__ == '__main__':
    main()
