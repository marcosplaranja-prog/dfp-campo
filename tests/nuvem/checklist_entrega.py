#!/usr/bin/env python3
"""v2.10 — conferência REAL da entrega e ciência no Supabase de demonstração (dados fictícios):
a fiscal emite uma intimação → assina (assinatura simulada, só no município de demonstração) → entrega pessoal com
recebedor identificado (nome, CPF, responsável legal) → o recebedor confirma pelo QR Code na Edge Function pública
confirmar-recebimento (CPF errado é recusado) → ciência registrada, prazo e revistoria contados dela.
Uso: DFP_CHROME=/opt/pw-browsers/chromium python3 tests/nuvem/checklist_entrega.py [--municipio niteroi]"""
import argparse, functools, http.server, json, os, re, sys, threading, time, urllib.request
from playwright.sync_api import sync_playwright

RAIZ = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
URL = os.environ.get('DFP_URL', 'https://uzvcibmiuaocljzdldti.supabase.co')
CHAVE = os.environ.get('DFP_CHAVE', 'sb_publishable_9a4BYNyWeh4erRCcwu9tsw_62XNTsFV')


def confirmar(corpo):
    r = urllib.request.Request(f'{URL}/functions/v1/confirmar-recebimento', method='POST', data=json.dumps(corpo).encode(),
                               headers={'apikey': CHAVE, 'Authorization': 'Bearer ' + CHAVE, 'Content-Type': 'application/json'})
    with urllib.request.urlopen(r, timeout=60) as x:
        return json.loads(x.read())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--municipio', default='niteroi')
    ap.add_argument('--saida', default=os.path.join(RAIZ, 'build', 'capturas-v210'))
    a = ap.parse_args()
    os.makedirs(a.saida, exist_ok=True)
    senhas = dict(re.findall(r'(\S+@\S+\.dfp-demo\.test)\s+(Dfp-\S+)', open(os.path.join(RAIZ, 'ACESSOS-DEMO.CONFIDENCIAL.txt'), encoding='utf-8').read()))
    email = next(e for e in senhas if e.startswith('fiscal.') and e.endswith(f'{a.municipio}.dfp-demo.test'))
    falhas = []

    def ok(c, t):
        print(f"  {'✓' if c else '✗'} {t}")
        if not c:
            falhas.append(t)

    class Silencioso(http.server.SimpleHTTPRequestHandler):
        def log_message(self, *x):
            pass
    srv = http.server.ThreadingHTTPServer(('127.0.0.1', 8797), functools.partial(Silencioso, directory=os.path.join(RAIZ, 'build', 'publicar', 'dfp-demo')))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    proxy = os.environ.get('HTTPS_PROXY') or os.environ.get('https_proxy')
    erros = []
    with sync_playwright() as p:
        b = p.chromium.launch(executable_path=os.environ.get('DFP_CHROME') or None, args=['--no-sandbox'],
                              **({'proxy': {'server': proxy, 'bypass': '127.0.0.1,localhost'}} if proxy else {}))
        ctx = b.new_context(service_workers='block', viewport={'width': 390, 'height': 844}, is_mobile=True, has_touch=True, accept_downloads=True)
        pg = ctx.new_page()
        pg.on('pageerror', lambda e: erros.append(str(e)))
        pg.on('console', lambda m: print('CONSOLE', m.type, m.text[:200]) if m.type in ('error', 'warning') else None)
        pg.on('dialog', lambda d: d.accept())
        pg.goto('http://127.0.0.1:8797/index.html', wait_until='domcontentloaded')
        pg.fill('#loginEmailInput', email)
        pg.fill('#loginSenhaInput', senhas[email])
        pg.click('#formTelaLogin button[type=submit]')
        pg.wait_for_selector('#view-minhas-demandas:not(.hidden)', timeout=45000)
        pg.wait_for_timeout(6000)   # talão digital reservado no login
        sufixo = time.strftime('%H%M%S')
        pg.click('#btnNovaOficio')
        pg.wait_for_selector('#view-ficha:not(.hidden)')
        pg.fill('#fvRazaoSocial', f'Bar Conferência v2.10 {sufixo} (fictício)')
        pg.fill('#fvEndereco', 'Rua Fictícia da Conferência, 210')
        pg.fill('#fvCnpj', '11.444.777/0001-61')
        pg.fill('#fvIrregularidades', 'Mesas e cadeiras ocupando todo o passeio público, sem autorização')
        pg.click('#btnSalvarRascunho')
        pg.wait_for_timeout(1500)
        pg.click('#btnEmitirDocFicha')
        pg.wait_for_selector('#modalEmitirDoc:not(.hidden)')
        pg.select_option('#edTipo', 'INTIMAÇÃO')
        pg.fill('#edExigencia', 'Retirar as mesas e cadeiras do passeio público')
        pg.fill('#edBaseLegal', 'Art. 121 da Lei 2.624/2008 (fictício)')
        pg.fill('#edSancaoPrevista', 'Art. 150 da Lei 2.624/2008 (fictício)')
        pg.fill('#edPrazo', '10')
        try:
            with pg.expect_download(timeout=60000):
                pg.click('#btnEdGerarPdf')
        except Exception:
            pg.screenshot(path=os.path.join(a.saida, 'erro_emissao.png'))
            print('ALERTA:', pg.inner_text('#edValidationAlert') if pg.is_visible('#edValidationAlert') else '-')
            print('TALAO:', pg.evaluate("() => Object.keys(localStorage).filter(k => k.includes('talao')).map(k => k + '=' + localStorage.getItem(k).slice(0, 300))"))
            print('AVISOS:', pg.evaluate("() => [...document.querySelectorAll('#toastContainer *, [role=status]')].map(e => e.innerText).filter(Boolean).slice(-4)"))
            raise
        pg.wait_for_function("() => /falta assinar/.test(document.getElementById('edStatusBadge').textContent)", timeout=60000)
        numero = pg.input_value('#edNumero')
        ok(numero.startswith('INT-'), f'intimação {numero} emitida e registrada no servidor; aguarda assinatura (sem ciência e sem prazo correndo)')
        pg.wait_for_selector('#btnEdAssinarDemo:not(.hidden)', timeout=20000)
        pg.screenshot(path=os.path.join(a.saida, '1_emitida_falta_assinar.png'), full_page=False)
        pg.click('#btnEdAssinarDemo')
        pg.wait_for_selector('#edPassoEntregar:not(.hidden)', timeout=20000)
        ok(True, 'assinatura (simulada, município de demonstração) libera a entrega')
        pg.click('[data-entrega="presencial"]')
        pg.fill('#edRecNome', 'Recebedor Fictício da Silva')
        pg.fill('#edRecCpf', '529.982.247-25')
        pg.check('[name="edRecQualidade"][value="RESPONSAVEL"]')
        pg.check('[name="edRecForma"][value="CONFIRMACAO_CELULAR"]')
        pg.click('#edFormPresencial button[type=submit]')
        pg.wait_for_selector('#edEntregaQr:not(.hidden)', timeout=20000)
        pg.locator('#edEntregaQr').scroll_into_view_if_needed()
        pg.screenshot(path=os.path.join(a.saida, '2_qr_recebedor.png'), full_page=False)
        token = pg.get_attribute('#edEntregaQrImg', 'data-link').split('confirmar=')[1]
        r = confirmar({'acao': 'consultar', 'token': token})
        ok(r.get('status') == 'pendente' and r.get('canal') == 'PRESENCIAL' and r.get('recebedor') == 'Recebedor Fictício da Silva',
           f"página pública mostra o documento {r.get('numero')} e o recebedor identificado ({r.get('status')})")
        r = confirmar({'acao': 'confirmar', 'token': token, 'cpf': '11144477735'})
        ok(r.get('status') == 'cpf_nao_confere', 'CPF diferente do informado ao fiscal é recusado')
        r = confirmar({'acao': 'confirmar', 'token': token, 'cpf': '52998224725'})
        ok(r.get('status') == 'confirmado' and len(r.get('protocolo') or '') == 64, 'recebedor confirma com o próprio CPF → ciência registrada (protocolo SHA-256)')
        pg.click('#btnEdEntregaAtualizar')
        pg.wait_for_function("() => /ciente em/.test(document.getElementById('edEntregaSituacao').textContent)", timeout=20000)
        sit = pg.inner_text('#edEntregaSituacao')
        ok('prazo vence em' in sit, f'tela do fiscal: {sit.strip()}')
        pg.locator('#edPassoEntregar').scroll_into_view_if_needed()
        pg.screenshot(path=os.path.join(a.saida, '3_ciente.png'), full_page=False)
        r = confirmar({'acao': 'confirmar', 'token': token, 'cpf': '52998224725'})
        ok(r.get('status') == 'ja_confirmado', 'o link é de uso único')
        ctx.close()
        b.close()
    srv.shutdown()
    ok(not erros, f'sem erros de JavaScript {erros[:2]}')
    print(f"\n== {'OK' if not falhas else 'FALHOU'}: entrega e ciência reais, {len(falhas)} divergência(s); capturas em {a.saida}")
    sys.exit(1 if falhas else 0)


if __name__ == '__main__':
    main()
