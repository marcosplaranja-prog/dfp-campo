#!/usr/bin/env python3
"""SONDA DA AUDITORIA F0 (só na cópia; portas 8871/8872, banco dfp_f0_qa_e2e): ficha NOVA gravando (pedido em voo) enquanto a
sincronização automática roda; em seguida a rede cai antes da resposta. A ficha some do aparelho? Reaparece? Fica na fila?"""
import json
import os
import subprocess
import sys
import time
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run_e2e as R  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

FISCAL = 'fiscal.e2e@fazenda.niteroi.rj.gov.br'
SENHA = 'FiscalForte2026'
NOME = 'Rascunho Corrida Sync'
ESTADO = """() => { const st = JSON.parse(localStorage.getItem('dfp_campo_estado_v2') || '{}');
  const d = (st.demandas || []).find((x) => x.razaoSocial === '%s');
  const fila = JSON.parse(localStorage.getItem('dfp_campo_offline_queue_v1') || '[]');
  return { no_aparelho: !!d, id: d ? d.id : null, versao: d ? d._versao : null, fila: fila.length, fila_ids: fila,
           irreg: d ? (d.irregularidades || '') : null }; }"""


def main():
    R.preparar_banco()
    R.sql(f"insert into auth.users (email) values ('{FISCAL}')")
    bridge = subprocess.Popen([sys.executable, '-I', os.path.join(R.E2E, 'bridge.py'), R.DB, '8872'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    bridge.stdout.readline()
    web = subprocess.Popen([sys.executable, '-m', 'http.server', '8871', '--bind', '127.0.0.1', '--directory', R.APP], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(0.8)
    urllib.request.urlopen(urllib.request.Request('http://127.0.0.1:8872/__senha', data=json.dumps({'email': FISCAL, 'password': SENHA}).encode(), method='POST'))
    res = {}
    try:
        with sync_playwright() as p:
            b = p.chromium.launch(**({'executable_path': R.CHROME} if R.CHROME else {}), args=['--no-sandbox'])
            ctx = b.new_context(service_workers='block', viewport={'width': 390, 'height': 844}, has_touch=True, is_mobile=True)
            R.rotas(ctx, 'http://127.0.0.1:8872')
            page = ctx.new_page()
            erros = []
            page.on('pageerror', lambda e: erros.append(str(e)))
            page.on('dialog', lambda d: d.accept())
            page.goto('http://127.0.0.1:8871/index.html')
            page.fill('#loginEmailInput', FISCAL)
            page.fill('#loginSenhaInput', SENHA)
            page.click('#formTelaLogin button[type=submit]')
            page.wait_for_selector('.view-section:not(.hidden)', timeout=15000)
            page.wait_for_timeout(1500)
            page.click('#btnNovaOficio')
            page.wait_for_selector('#view-ficha:not(.hidden)')
            page.fill('#fvRazaoSocial', NOME)
            # rede ruim: a gravação da ficha fica 3 s no ar e então a conexão cai (sem resposta)
            page.evaluate("""() => { const f0 = window.fetch.bind(window); window.__f0 = f0; window.fetch = async (u, o) => {
                if (String(u && u.url ? u.url : u).includes('/rpc/dfp_salvar_demanda')) { await new Promise((r) => setTimeout(r, 3000)); throw new TypeError('Failed to fetch'); }
                return f0(u, o); }; }""")
            page.click('#btnSalvarRascunho')
            res['0_logo_apos_salvar'] = page.evaluate(ESTADO % NOME)
            page.wait_for_timeout(300)
            # a sincronização automática (ao voltar ao app, a cada 2 min, ao reconectar) roda enquanto a gravação está no ar
            page.evaluate("() => window.dispatchEvent(new Event('online'))")   # dispara SyncAutomatico.executar('forcado') (app/index.html, SyncAutomatico)
            page.wait_for_timeout(1500)
            res['1_apos_sync_com_gravacao_no_ar'] = page.evaluate(ESTADO % NOME)
            page.wait_for_timeout(2500)
            res['2_apos_queda_da_gravacao'] = page.evaluate(ESTADO % NOME)
            # o fiscal continua preenchendo e salva de novo (a tela continua aberta)
            page.fill('#fvIrregularidades', 'Calçada obstruída — texto digitado DEPOIS')
            page.click('#btnSalvarRascunho')
            page.wait_for_timeout(4000)
            res['3_apos_continuar_e_salvar'] = page.evaluate(ESTADO % NOME)
            res['3_toasts'] = page.evaluate("() => (document.getElementById('toastContainer') || {}).innerText || ''")
            # a rede volta: fila e sincronização normais
            page.evaluate('() => { window.fetch = window.__f0; }')
            page.evaluate("() => window.dispatchEvent(new Event('online'))")
            page.wait_for_timeout(4000)
            res['4_rede_de_volta'] = page.evaluate(ESTADO % NOME)
            res['4_no_banco'] = R.sql(f"select count(*) || ' ficha(s) ' || coalesce(string_agg(coalesce(payload->>'irregularidades', ''), ' | '), '') from dfp_demandas where razao_social = '{NOME}'")
            res['erros_js'] = erros
            b.close()
    finally:
        bridge.terminate()
        web.terminate()
    print(json.dumps(res, ensure_ascii=False, indent=1))


if __name__ == '__main__':
    main()
