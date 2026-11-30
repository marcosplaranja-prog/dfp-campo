#!/usr/bin/env python3
"""Fase 7 — conferência REAL do usuário de testes (sandbox) mplaranja/cloud7 no app publicado ligado ao Supabase:
  - login curto entra no AMBIENTE DE TESTES com demandas fictícias;
  - ficha + intimação simuladas no aparelho (PDF com selo de simulação) e "Resetar Simulação";
  - TODA requisição que sai do navegador é registrada: nenhuma tentativa de gravação no banco, no armazenamento
    nem nas Edge Functions (o banco ainda recusaria, pela trava do sandbox);
  - nenhum resto do antigo "Modo Teste" no pacote publicado.
Uso: python3 tests/nuvem/checklist_sandbox.py   (a senha do sandbox é a combinada para o ambiente de testes)"""
import functools, http.server, os, pathlib, re, sys, threading
from playwright.sync_api import sync_playwright

RAIZ = pathlib.Path(__file__).resolve().parents[2]
PASTA = RAIZ / 'build' / 'publicar' / 'dfp-demo'
LEITURA_RPC = re.compile(r'/rpc/(get_my_entitlements|dfp_.*(consultar|painel|calendario|minhas|listar|fila|base|meu|config|tem_modulo)|current_tenant_has_feature|is_|tenant_has_feature)')


def main():
    falhas = []

    def ok(c, t):
        print(f"  {'✓' if c else '✗'} {t}")
        if not c:
            falhas.append(t)

    restos = [str(p.relative_to(PASTA)) for p in PASTA.rglob('*') if p.is_file() and p.suffix in ('.html', '.js', '.json')
              and re.search(r'modo teste|btnToggleAdminTest|adminTestModeBanner', p.read_text(errors='ignore'), re.I)]
    ok(not restos, f'pacote publicado sem restos do antigo "Modo Teste" ({restos or "nenhum arquivo"})')

    class Silencioso(http.server.SimpleHTTPRequestHandler):
        def log_message(self, *a):
            pass
    srv = http.server.ThreadingHTTPServer(('127.0.0.1', 8798), functools.partial(Silencioso, directory=str(PASTA)))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    proxy = os.environ.get('HTTPS_PROXY') or os.environ.get('https_proxy')
    reqs, erros = [], []
    with sync_playwright() as p:
        b = p.chromium.launch(executable_path=os.environ.get('DFP_CHROME') or None, args=['--no-sandbox'],
                              **({'proxy': {'server': proxy, 'bypass': '127.0.0.1,localhost'}} if proxy else {}))
        ctx = b.new_context(service_workers='block', viewport={'width': 390, 'height': 844}, is_mobile=True, has_touch=True)
        pg = ctx.new_page()
        pg.on('request', lambda r: reqs.append((r.method, r.url)) if 'supabase.co' in r.url else None)
        pg.on('pageerror', lambda e: erros.append(str(e)))
        pg.on('dialog', lambda d: d.accept())
        pg.goto('http://127.0.0.1:8798/index.html', wait_until='domcontentloaded')
        pg.fill('#loginEmailInput', 'mplaranja')
        pg.fill('#loginSenhaInput', 'cloud7')
        pg.click('#formTelaLogin button[type=submit]')
        pg.wait_for_selector('#sandboxBar:not(.hidden)', timeout=45000)
        barra = pg.inner_text('#sandboxBar')
        pg.wait_for_selector('#view-minhas-demandas:not(.hidden)', timeout=20000)
        lista = pg.inner_text('#view-minhas-demandas')
        ok('AMBIENTE DE TESTES' in barra and 'sem gravação no banco oficial' in barra and 'Retorno vencido' in lista,
           'login curto "mplaranja" entra no AMBIENTE DE TESTES com demandas fictícias')
        pg.screenshot(path=str(RAIZ / 'build' / 'capturas-fase7' / 'sandbox_celular_inicio.png'))
        pg.click('#btnNovaOficio')
        pg.wait_for_selector('#view-ficha:not(.hidden)')
        pg.fill('#fvRazaoSocial', 'Comércio da Simulação Ltda')
        pg.fill('#fvEndereco', 'Rua do Teste, 7')
        pg.fill('#fvIrregularidades', 'Mercadorias expostas no passeio')
        pg.click('#btnSalvarRascunho')
        pg.wait_for_timeout(800)
        pg.click('#btnEmitirDocFicha')
        pg.wait_for_selector('#modalEmitirDoc:not(.hidden)')
        pg.select_option('#edTipo', 'INTIMAÇÃO')
        pg.fill('#edExigencia', 'Retirar as mercadorias do passeio')
        pg.fill('#edBaseLegal', 'Artigo de teste')
        pg.fill('#edPrazo', '5')
        pg.click('#edContingencia summary')
        pg.click('[data-ciencia="RECUSOU"]')
        with pg.expect_download():
            pg.click('#btnEdGerarPdf')
        pg.wait_for_timeout(800)
        num = pg.input_value('#edNumero')
        pg.click('#btnFecharEmitirDoc')
        ok(num.startswith('TESTE-INT-'), f'intimação simulada no aparelho ({num}), sem número oficial')
        pg.click('#btnResetarSimulacao')
        pg.wait_for_timeout(800)
        ok('Comércio da Simulação' not in pg.inner_text('#view-minhas-demandas'), '"Resetar Simulação" recomeça com as demandas de exemplo')
        pg.wait_for_timeout(3000)
        ctx.close()
        b.close()
    srv.shutdown()
    escritas = [(m, u.split('.co', 1)[1][:90]) for m, u in reqs
                if not (m in ('GET', 'HEAD', 'OPTIONS') or '/auth/v1/' in u or LEITURA_RPC.search(u))]
    print(f'    requisições ao Supabase durante o fluxo: {len(reqs)}  (gravação: {len(escritas)})')
    for e in escritas:
        print('     ', e)
    ok(not escritas, 'ZERO tentativas de gravação no banco, no armazenamento ou nas Edge Functions durante todo o sandbox')
    ok(not erros, f'sem erros de JavaScript ({erros[:2]})')
    print(f"\n== {'OK' if not falhas else 'FALHOU'}: sandbox real, {len(falhas)} divergência(s)")
    sys.exit(1 if falhas else 0)


if __name__ == '__main__':
    main()
