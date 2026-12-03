#!/usr/bin/env python3
"""Menu do usuário (celular 390x844 e computador): aparência (tamanho do texto, alto contraste, menos animações) guardada no
aparelho; alterar senha exigindo a senha atual (errada é recusada; regra de senha forte; nova senha vale no próximo login) ou
confirmando com código enviado ao e-mail institucional (código errado é recusado);
encerrar sessão. Uso: PGHOST=... PGPORT=... PGUSER=postgres python3 tests/e2e/run_menu_usuario.py"""
import json
import os
import subprocess
import sys
import time
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run_e2e as R  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

EMAIL = 'coord.e2e@fazenda.niteroi.rj.gov.br'
SENHA = 'CoordForte2026'
NOVA = 'NovaSenhaForte2027'
NOVA2 = 'SenhaPorEmail2028'


def entrar(page, senha):
    page.goto(R.APP_URL + '/index.html')
    page.fill('#loginEmailInput', EMAIL)
    page.fill('#loginSenhaInput', senha)
    page.click('#formTelaLogin button[type=submit]')


def main():
    R.preparar_banco()
    bridge = subprocess.Popen([sys.executable, '-I', os.path.join(R.E2E, 'bridge.py'), R.DB, str(R.PORTA_PONTE)], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    bridge.stdout.readline()
    web = subprocess.Popen([sys.executable, '-m', 'http.server', str(R.PORTA_APP), '--bind', '127.0.0.1', '--directory', R.APP],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(0.8)
    urllib.request.urlopen(urllib.request.Request(R.PONTE_URL + '/__senha', data=json.dumps({'email': EMAIL, 'password': SENHA}).encode(), method='POST'))
    erros = []
    try:
        with sync_playwright() as p:
            b = p.chromium.launch(**({'executable_path': R.CHROME} if R.CHROME else {}), args=['--no-sandbox'])
            ctx = b.new_context(service_workers='block', viewport={'width': 390, 'height': 844}, has_touch=True, is_mobile=True)
            R.rotas(ctx, R.PONTE_URL)
            page = ctx.new_page()
            page.on('pageerror', lambda e: erros.append(str(e)))
            page.on('dialog', lambda d: d.accept())
            entrar(page, SENHA)
            page.wait_for_selector('#loginScreen', state='hidden', timeout=10000)
            assert page.query_selector('#btnToggleFontSize') is None and not page.is_visible('#btnAbrirLogin')
            alt = page.eval_on_selector('#btnMenuUsuario', 'e => e.getBoundingClientRect().height')
            assert page.inner_text('#menuUsuarioIniciais').strip() and alt >= 40, alt
            page.click('#btnMenuUsuario')
            assert page.is_visible('#menuUsuario') and page.get_attribute('#btnMenuUsuario', 'aria-expanded') == 'true'
            nome = page.inner_text('#menuUsuarioNome')
            assert nome and 'Coordenação' in page.inner_text('#menuUsuarioMeta'), (nome, page.inner_text('#menuUsuarioMeta'))
            alturas = page.eval_on_selector_all('#menuUsuario button, #menuUsuario label', 'els => els.filter(e => e.offsetParent).map(e => e.getBoundingClientRect().height)')
            assert min(alturas) >= 44, alturas
            page.keyboard.press('Escape')
            assert not page.is_visible('#menuUsuario')
            R.ok('menu do usuário no topo (iniciais + nome, papel e matrícula); abre/fecha (Esc), itens ≥ 44 px; A+ e Sair saíram do topo')

            page.click('#btnMenuUsuario')
            os.makedirs(os.path.join(R.RAIZ if hasattr(R, 'RAIZ') else '.', 'build', 'capturas-menu'), exist_ok=True)
            page.screenshot(path=os.path.join(R.RAIZ if hasattr(R, 'RAIZ') else '.', 'build', 'capturas-menu', 'menu_celular.png'))
            page.click('[data-pref-fonte="muito"]')
            page.check('#prefAltoContraste')
            page.check('#prefMenosAnimacao')
            cls = page.evaluate('() => document.documentElement.className')
            assert 'xlarge-text' in cls and 'alto-contraste' in cls and 'menos-animacao' in cls, cls
            page.mouse.click(5, 400)   # toque fora fecha
            assert not page.is_visible('#menuUsuario')
            # toda aba da barra de baixo alcançável DENTRO da tela, também com a letra máxima (A++) e com a fonte do celular (que não é a
            # Inter do computador de desenvolvimento): antes, com fonte mais larga, as últimas abas ficavam fora da tela, sem como tocar
            # v2.14.1 (layout do celular): com muitas abas (chefia), a faixa de baixo rola de lado em vez de espremer as abas (antes
            # chegavam a 27 px, com o rótulo cortado): a barra não passa da tela e TODA aba, levada à vista na faixa, fica inteira dentro
            # da tela, tocável (nada por cima), com alvo ≥ 44 px e o rótulo inteiro
            ABAS_JS = """(f) => { let s = null; if (f) { s = document.createElement('style'); s.id = '__fonteTeste';
                s.textContent = `html, body, #mobileBottomNav * { font-family: "${f}" !important; }`; document.head.appendChild(s); }
              const nav = document.getElementById('mobileBottomNav'); const ruins = [];
              const n = nav.getBoundingClientRect(); if (n.left < -0.5 || n.right > innerWidth + 0.5) ruins.push('barra passa da tela');
              for (const b of nav.querySelectorAll('[data-tab]')) {
                b.scrollIntoView({ block: 'nearest', inline: 'nearest', behavior: 'instant' });
                const r = b.getBoundingClientRect(); const e = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
                const rot = b.querySelector('span:last-child');
                if (r.left < -0.5 || r.right > innerWidth + 0.5) ruins.push(b.dataset.tab + ': fora da tela');
                else if (!e || !(e === b || b.contains(e))) ruins.push(b.dataset.tab + ': coberta');
                if (r.width < 44 || r.height < 44) ruins.push(b.dataset.tab + `: ${Math.round(r.width)}x${Math.round(r.height)}`);
                if (rot && rot.scrollWidth > rot.clientWidth + 1) ruins.push(b.dataset.tab + ': rótulo cortado');
              }
              if (s) s.remove(); return ruins; }"""
            fora = page.evaluate(ABAS_JS, '')
            assert not fora, ('abas da barra de baixo no celular', fora)
            for fonte in ('DejaVu Sans', 'FreeSans'):
                fora = page.evaluate(ABAS_JS, fonte)
                assert not fora, (f'abas da barra de baixo com a fonte {fonte}', fora)
            for aba in page.eval_on_selector_all('[data-tab]', 'els => [...new Set(els.filter(e => e.offsetParent).map(e => e.dataset.tab))]'):
                page.locator(f'[data-tab="{aba}"]:visible').first.click()
                page.wait_for_timeout(300)
                larg = page.evaluate('() => document.documentElement.scrollWidth')
                assert larg <= 392, (aba, larg)
            page.reload()
            page.wait_for_selector('#loginScreen', state='hidden', timeout=10000)
            cls = page.evaluate('() => document.documentElement.className')
            assert 'xlarge-text' in cls and 'alto-contraste' in cls, cls
            page.click('#btnMenuUsuario')
            assert page.get_attribute('[data-pref-fonte="muito"]', 'aria-checked') == 'true' and page.is_checked('#prefAltoContraste')
            page.click('[data-pref-fonte="normal"]'); page.uncheck('#prefAltoContraste'); page.uncheck('#prefMenosAnimacao')
            assert page.evaluate('() => document.documentElement.className').strip() in ('', 'lgpd-masked')
            R.ok('aparência: texto A/A+/A++, alto contraste e menos animações; guardado no aparelho e sem rolagem lateral no celular com a letra máxima')

            page.click('#btnMenuTrocarSenha')
            page.wait_for_selector('#dlgTrocarSenhaUsuario[open]')
            page.fill('#tsAtual', 'SenhaErrada999')
            page.fill('#tsNova', NOVA); page.fill('#tsConfirma', NOVA)
            page.click('#tsSalvar')
            page.wait_for_selector('#tsErro:not(.hidden)')
            assert 'Senha atual incorreta' in page.inner_text('#tsErro')
            page.fill('#tsAtual', SENHA); page.fill('#tsNova', 'curta1'); page.fill('#tsConfirma', 'curta1')
            page.click('#tsSalvar')
            assert '10 caracteres' in page.inner_text('#tsErro')
            page.fill('#tsNova', NOVA); page.fill('#tsConfirma', NOVA + 'x')
            page.click('#tsSalvar')
            assert 'não conferem' in page.inner_text('#tsErro')
            page.fill('#tsConfirma', NOVA)
            page.click('#tsSalvar')
            page.wait_for_selector('#dlgTrocarSenhaUsuario', state='hidden', timeout=8000)
            R.ok('alterar senha: exige a senha atual (errada é recusada), senha forte e confirmação; troca concluída')

            page.click('#btnMenuUsuario'); page.click('#btnMenuTrocarSenha')
            page.wait_for_selector('#dlgTrocarSenhaUsuario[open]')
            page.click('[data-ts-modo="email"]')
            assert page.is_visible('#tsBlocoEmail') and not page.is_visible('#tsAtual')
            assert '@fazenda.niteroi.rj.gov.br' in page.inner_text('#tsEmailMascarado') and 'coord.e2e' not in page.inner_text('#tsEmailMascarado')
            page.fill('#tsNova', NOVA2); page.fill('#tsConfirma', NOVA2)
            page.click('#tsSalvar')
            assert 'Enviar código' in page.inner_text('#tsErro'), page.inner_text('#tsErro')
            page.click('#tsEnviarCodigo')
            page.wait_for_selector('#tsCodigoInfo:not(.hidden)')
            page.fill('#tsCodigo', '000000')
            page.click('#tsSalvar')
            page.wait_for_function("() => document.getElementById('tsErro').textContent.includes('Código inválido')")
            page.fill('#tsCodigo', '123456')
            page.click('#tsSalvar')
            page.wait_for_selector('#dlgTrocarSenhaUsuario', state='hidden', timeout=8000)
            alturas = page.eval_on_selector_all('#dlgTrocarSenhaUsuario button', 'els => els.map(e => e.getBoundingClientRect().height)')
            R.ok('alterar senha com código por e-mail: e-mail mascarado, exige o envio do código, código errado é recusado, código certo troca a senha')

            page.click('#btnMenuUsuario'); page.click('#btnAbrirLogin')
            page.wait_for_selector('#loginScreen:not(.hidden)', timeout=8000)
            entrar(page, NOVA)
            page.wait_for_timeout(1500)
            assert page.is_visible('#loginScreen'), 'a senha anterior ainda entrou'
            entrar(page, NOVA2)
            page.wait_for_selector('#loginScreen', state='hidden', timeout=10000)
            R.ok('encerrar sessão pelo menu volta ao login; a senha anterior deixa de valer e a definida por e-mail entra')
            ctx.close()

            ctx = b.new_context(service_workers='block', viewport={'width': 1440, 'height': 900})
            R.rotas(ctx, R.PONTE_URL)
            page = ctx.new_page()
            page.on('pageerror', lambda e: erros.append(str(e)))
            entrar(page, NOVA2)
            page.wait_for_selector('#loginScreen', state='hidden', timeout=10000)
            page.click('#btnMenuUsuario')
            caixa = page.eval_on_selector('#menuUsuario', 'e => { const r = e.getBoundingClientRect(); return [r.left, r.right, innerWidth]; }')
            assert caixa[0] >= 0 and caixa[1] <= caixa[2], caixa
            R.ok('computador 1440x900: menu abre ancorado ao botão, dentro da tela')
            ctx.close()
            b.close()
    finally:
        bridge.terminate()
        web.terminate()
    if erros:
        print('ERROS DE JAVASCRIPT:', erros)
        sys.exit(1)
    print(f'\n== RESULTADO MENU DO USUÁRIO (celular 390x844 e computador 1440x900): {R.ok_count} verificações passaram, 0 erros de JavaScript')


if __name__ == '__main__':
    main()
