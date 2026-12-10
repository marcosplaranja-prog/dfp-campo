import sys, os
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'harness'))
import h
from playwright.sync_api import sync_playwright
procs = h.subir()
try:
    with sync_playwright() as p:
        b = h.navegador(p)
        ctx = h.contexto(b, 412, 915)
        page = ctx.new_page(); erros = []; cons = []
        h.espiar(page, erros, cons)
        h.entrar(page, h.email('u_fiscal'))
        page.screenshot(path=os.path.join(h.AUD, 'capturas', 'smoke_fiscal.png'))
        print('tab', page.evaluate("() => JSON.parse(localStorage.getItem('dfp_campo_estado_v2')).currentTab"), 'erros', erros)
        print([c for c in cons if 'error' in c][:10])
        b.close()
finally:
    h.descer(procs)
