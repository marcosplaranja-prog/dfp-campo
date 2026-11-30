#!/usr/bin/env python3
"""Fase 7 — conferência REAL da tela: entra no app publicado (pasta build/publicar/<nome>, servida localmente e ligada ao
Supabase de demonstração) como coordenador e fiscal, no celular (390x844) e no computador (1440x900):
  - as abas/painéis seguem o plano do município (essencial x todos os módulos);
  - nenhuma aba tem rolagem lateral; capturas de tela em --saida.
Uso: python3 tests/nuvem/checklist_tela.py --municipio sao-paulo --esperado todos --saida /tmp/capturas
Senhas: ACESSOS-DEMO.CONFIDENCIAL.txt (fora do git). Só leitura: não preenche nem envia formulários."""
import argparse, functools, http.server, os, re, sys, threading
from playwright.sync_api import sync_playwright

RAIZ = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
VIEWS = {'celular': dict(viewport={'width': 390, 'height': 844}, is_mobile=True, has_touch=True),
         'computador': dict(viewport={'width': 1440, 'height': 900})}
# o que cada papel deve ver conforme o plano
ESPERADO = {
    'todos': {'coord': {'ferias', 'pos-campo', 'estatisticas', '#painelFiscal'}, 'fiscal': {'ferias', 'pos-campo'}},
    'essencial': {'coord': {'pos-campo'}, 'fiscal': {'pos-campo'}},   # v2.10: entregas pendentes são do núcleo
}
CONTROLADOS = {'ferias', 'pos-campo', 'estatisticas', '#painelFiscal'}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--municipio', default='sao-paulo')
    ap.add_argument('--esperado', choices=ESPERADO, required=True)
    ap.add_argument('--pasta', default=os.path.join(RAIZ, 'build', 'publicar', 'dfp-demo'))
    ap.add_argument('--saida', default=os.path.join(RAIZ, 'build', 'capturas-fase7'))
    a = ap.parse_args()
    os.makedirs(a.saida, exist_ok=True)
    senhas = dict(re.findall(r'(\S+@\S+\.dfp-demo\.test)\s+(Dfp-\S+)', open(os.path.join(RAIZ, 'ACESSOS-DEMO.CONFIDENCIAL.txt'), encoding='utf-8').read()))
    dom = f'{a.municipio}.dfp-demo.test'
    contas = {'admin': f'admin@{dom}', 'coord': f'coord@{dom}', 'fiscal': next(e for e in senhas if e.startswith('fiscal.') and e.endswith(dom))}

    class Silencioso(http.server.SimpleHTTPRequestHandler):
        def log_message(self, *args):
            pass
    srv = http.server.ThreadingHTTPServer(('127.0.0.1', 8799), functools.partial(Silencioso, directory=a.pasta))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    proxy = os.environ.get('HTTPS_PROXY') or os.environ.get('https_proxy')
    falhas, erros = [], []
    with sync_playwright() as p:
        b = p.chromium.launch(executable_path=os.environ.get('DFP_CHROME') or None, args=['--no-sandbox'],
                              **({'proxy': {'server': proxy, 'bypass': '127.0.0.1,localhost'}} if proxy else {}))
        for papel, email in contas.items():
            for vista, opc in VIEWS.items():
                ctx = b.new_context(service_workers='block', **opc)
                pg = ctx.new_page()
                pg.on('pageerror', lambda e, k=f'{papel}/{vista}': erros.append(f'{k}: {e}'))
                pg.on('dialog', lambda d: d.dismiss())
                pg.goto('http://127.0.0.1:8799/index.html', wait_until='domcontentloaded')
                pg.fill('#loginEmailInput', email)
                pg.fill('#loginSenhaInput', senhas[email])
                pg.click('#formTelaLogin button[type=submit]')
                pg.wait_for_selector('#loginScreen', state='hidden', timeout=45000)
                pg.wait_for_timeout(5000)
                abas = pg.eval_on_selector_all('[data-tab]', 'els => [...new Set(els.filter(e => e.offsetParent !== null).map(e => e.dataset.tab))]')
                visto = set(abas) & CONTROLADOS
                if pg.is_visible('#painelFiscal'):
                    visto.add('#painelFiscal')
                exp = ESPERADO[a.esperado].get(papel)
                ok = exp is None or visto == exp   # admin: só a rolagem lateral (o menu dele depende do assunto escolhido)
                exp = exp if exp is not None else visto
                print(f"  {'✓' if ok else '✗'} {papel}/{vista}: abas {abas}; controladas pelo plano visíveis = {sorted(visto) or 'nenhuma'}")
                if not ok:
                    falhas.append(f'{papel}/{vista}: esperado {sorted(exp)}, visto {sorted(visto)}')
                pg.screenshot(path=os.path.join(a.saida, f'{a.esperado}_{papel}_{vista}_inicio.png'))
                for aba in abas:
                    pg.locator(f'[data-tab="{aba}"]:visible').first.click()
                    pg.wait_for_timeout(1200)
                    larg, vis = pg.evaluate('() => [document.documentElement.scrollWidth, window.innerWidth]')
                    if larg > vis + 1:
                        falhas.append(f'{papel}/{vista}/{aba}: rolagem lateral ({larg} > {vis})')
                        print(f'  ✗ {papel}/{vista}/{aba}: rolagem lateral ({larg} > {vis})')
                    pg.screenshot(path=os.path.join(a.saida, f'{a.esperado}_{papel}_{vista}_{aba}.png'))
                print(f'    sem rolagem lateral em {len(abas)} aba(s)' if not any(f.startswith(f'{papel}/{vista}/') for f in falhas) else '')
                ctx.close()
        b.close()
    srv.shutdown()
    if erros:
        print('ERROS DE JAVASCRIPT:', erros)
    print(f"\n== {'OK' if not falhas and not erros else 'FALHOU'}: tela com plano '{a.esperado}' — {len(falhas)} divergência(s), {len(erros)} erro(s) de JavaScript; capturas em {a.saida}")
    sys.exit(1 if falhas or erros else 0)


if __name__ == '__main__':
    main()
