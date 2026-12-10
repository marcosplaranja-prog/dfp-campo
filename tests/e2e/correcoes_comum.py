#!/usr/bin/env python3
"""Arnês comum das suítes da Fase 0.5 (v2.14.1, correções urgentes): banco com DOIS municípios (niteroi-rj e cidade-teste-sp,
este gerado do modelo do repositório), seis servidores com senha, ponte (bridge.py) e o app servido de app/ (ou de DFP_E2E_APP,
para provar que o teste FALHA no app anterior e nas mutações). Banco e portas por variável de ambiente (run_e2e.py).
Funciona também com o app 2.14.0 (sem as marcas de depuração novas): os auxiliares leem o formato antigo quando o novo não existe."""
import json
import os
import subprocess
import sys
import time
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run_e2e as R  # noqa: E402

SUPA = R.SUPA
USUARIOS = [
    # id, município, nome, matrícula, coordenação, papel, e-mail, senha (todos fictícios)
    ('u_admin', 'niteroi-rj', 'ADMIN E2E', '1.111.111-1', 'Inteligência e Atendimento', 'admin', 'admin.e2e@fazenda.niteroi.rj.gov.br', 'AdminForte2026'),
    ('u_coord', 'niteroi-rj', 'COORD E2E', '1.222.222-2', 'Licenciamento', 'coordenador', 'coord.e2e@fazenda.niteroi.rj.gov.br', 'CoordForte2026'),
    ('u_fiscal', 'niteroi-rj', 'FISCAL E2E', '1.333.333-3', 'Licenciamento', 'fiscal', 'fiscal.e2e@fazenda.niteroi.rj.gov.br', 'FiscalForte2026'),
    ('u_fiscal2', 'niteroi-rj', 'FISCAL DOIS E2E', '1.444.444-4', 'Licenciamento', 'fiscal', 'fiscal2.e2e@fazenda.niteroi.rj.gov.br', 'FiscalDois2026'),
    ('u_t2_coord', 'cidade-teste-sp', 'COORD CIDADE TESTE', '9.111.111-1', 'Geral', 'coordenador', 'coord@teste.sp.gov.br', 'CoordTeste2026'),
    ('u_t2_fiscal', 'cidade-teste-sp', 'FISCAL CIDADE TESTE', '9.222.222-2', 'Geral', 'fiscal', 'fiscal@teste.sp.gov.br', 'FiscalTeste2026'),
]
EMAIL = {u[0]: u[6] for u in USUARIOS}
SENHA = {u[0]: u[7] for u in USUARIOS}
TENANT = {u[0]: u[1] for u in USUARIOS}
CNPJ_OK = '11.222.333/0001-81'
CNPJ_RUIM = '11.222.333/0001-80'
ok = R.ok
sql = R.sql


def preparar_banco():
    """migrações reais + Niterói + 2º município (do modelo) + seis servidores com conta"""
    R.preparar_banco()   # cria u_admin, u_coord, u_fiscal (Niterói)
    mod = open(os.path.join(SUPA, 'municipios', '_modelo.sql'), encoding='utf-8').read().replace('meu-municipio-uf', 'cidade-teste-sp') \
        .replace("'Nome do Município', 'UF'", "'Cidade Teste', 'SP'").replace("'prefeitura.uf.gov.br'", "'teste.sp.gov.br'")
    subprocess.run(R.PSQL + ['-d', R.DB], input=mod, text=True, check=True, capture_output=True)
    novos = [u for u in USUARIOS if u[0] not in ('u_admin', 'u_coord', 'u_fiscal')]
    sql('insert into dfp_servidores (id, tenant_id, nome, matricula, coord, role, email) values '
        + ', '.join(f"('{u[0]}','{u[1]}','{u[2]}','{u[3]}','{u[4]}','{u[5]}','{u[6]}')" for u in novos))
    sql("insert into auth.users (email) values " + ', '.join(f"('{u[6]}')" for u in USUARIOS if u[0] != 'u_admin' and u[0] != 'u_coord'))


def subir():
    bridge = subprocess.Popen([sys.executable, '-I', os.path.join(R.E2E, 'bridge.py'), R.DB, str(R.PORTA_PONTE)], stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, text=True)
    bridge.stdout.readline()
    web = subprocess.Popen([sys.executable, '-m', 'http.server', str(R.PORTA_APP), '--bind', '127.0.0.1', '--directory', R.APP],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(0.8)
    for u in USUARIOS:
        urllib.request.urlopen(urllib.request.Request(R.PONTE_URL + '/__senha', data=json.dumps({'email': u[6], 'password': u[7]}).encode(), method='POST'))
    return [bridge, web]


def descer(procs):
    for p in procs:
        try:
            p.terminate()
            p.wait(5)
        except Exception:  # noqa: BLE001
            pass


def chamadas():
    return json.loads(urllib.request.urlopen(R.PONTE_URL + '/__chamadas').read())


def rpc_como(uid, fn, args):
    """chamada direta à ponte como outro servidor ("outro aparelho")"""
    sub = sql(f"select auth_user_id from dfp_servidores where id = '{uid}'")
    if not sub:
        sub = sql(f"select id from auth.users where lower(email) = lower('{EMAIL[uid]}')")
    r = urllib.request.urlopen(urllib.request.Request(R.PONTE_URL + f'/rpc/{fn}', data=json.dumps({'args': args, 'sub': sub}).encode(), method='POST'))
    return json.loads(r.read())


# v2.14.2 (Fase 0.6): "Assinar e gerar relatório" — senhas de assinatura (6 dígitos, fictícias e não triviais) e a assinatura pela tela
PIN_ASSINATURA = {'u_fiscal': '482915', 'u_fiscal2': '730518', 'u_coord': '615384', 'u_admin': '927364'}


def criar_senha_assinatura(uid):
    """cria a senha de assinatura do servidor (como no menu "Senha de assinatura"), se ele ainda não tem"""
    if sql(f"select count(*) from app.assinatura_senhas where servidor_id = '{uid}' and resumo is not null") == '1':
        return
    r = rpc_como(uid, 'dfp_assinatura_definir_senha', {'p': {'senha_login': SENHA[uid], 'nova_senha': PIN_ASSINATURA[uid],
                                                              'confirmacao': PIN_ASSINATURA[uid]}})
    assert r.get('data') and r['data'].get('status') == 'ok', r
    # revisão de segurança 1 (A1): a senha criada nasce aguardando liberação — a administração a libera (como a chefia faria, com motivo)
    r = rpc_como('u_admin', 'dfp_assinatura_liberar_senha', {'p': {'servidor_id': uid, 'motivo': 'Confirmado com o servidor (teste).'}})
    assert r.get('data') and r['data'].get('status') == 'ok', r


def assinar_relatorio(page, uid, timeout=25000):
    """a tela de assinatura abriu ("Assinar e gerar relatório"): marca a declaração, digita a senha e assina. As tentativas CERTAS
    anteriores saem da conta do limite por minuto do servidor (5/min) — as suítes assinam muitas fichas em sequência"""
    page.wait_for_selector('#dlgAssinarRelatorio[open]', timeout=timeout)
    sql(f"delete from app.assinatura_tentativas where servidor_id = '{uid}' and tipo = 'assinatura' and ok")
    page.check('#arConfirmo')
    page.fill('#arSenha', PIN_ASSINATURA[uid])
    page.click('#arAssinar')
    page.wait_for_selector('#dlgAssinarRelatorio', state='hidden', timeout=30000)


def ficha_anterior_a_assinatura(did, dias=30):
    """v2.14.2: a ficha passa a ter sido concluída ANTES da vigência da assinatura (como as fichas antigas): é validada como antes,
    sem assinatura. Sem os gatilhos (o de concluida_em mantém a data antiga numa atualização)"""
    sql(f"set session_replication_role = replica; update dfp_demandas set concluida_em = now() - interval '{int(dias)} days' where id = '{did}'")


def navegador(p):
    return p.chromium.launch(**({'executable_path': R.CHROME} if R.CHROME else {}), args=['--no-sandbox'])


def contexto(b, largura=412, altura=915, sw='block', jspdf_real=False, tempo_limite=None):
    ctx = b.new_context(service_workers=sw, viewport={'width': largura, 'height': altura}, is_mobile=largura < 640, has_touch=largura < 640,
                        locale='pt-BR', timezone_id='America/Sao_Paulo', accept_downloads=True)
    # tempo_limite: {"padrao": 4000, …} — tempos-limite do app menores só neste contexto (o cenário não espera os 15 s de produção)
    R.rotas(ctx, R.PONTE_URL, f'window.DFP_CONFIG.tempoLimite={json.dumps(tempo_limite)};' if tempo_limite else '')
    if jspdf_real:   # o gerador de PDF de verdade (o mesmo que vai para produção), para conferir o texto do PDF
        arq = os.path.join(R.APP, 'vendor', 'jspdf.umd.min.js')
        ctx.route('**/*jspdf*', lambda r: r.fulfill(status=200, content_type='application/javascript', path=arq))
    return ctx


_PAGINAS = []


def pagina(ctx, erros):
    page = ctx.new_page()
    _PAGINAS.append(page)
    page.on('pageerror', lambda e: erros.append(f'pageerror: {e}'))
    page.on('dialog', lambda d: d.accept())
    return page


def entrar(page, uid, esperar=True, goto=True):
    if goto:
        page.goto(R.APP_URL + '/index.html')
    page.wait_for_selector('#loginScreen:not(.hidden)', timeout=15000)
    page.fill('#loginEmailInput', EMAIL[uid])
    page.fill('#loginSenhaInput', SENHA[uid])
    page.click('#formTelaLogin button[type=submit]')
    if esperar:
        page.wait_for_selector('#loginScreen', state='hidden', timeout=20000)
        page.wait_for_timeout(1500)


def sair(page, escolha='manter'):
    """sai pelo menu; com pendências a 2.14.1 pergunta ("Enviar agora" / "Manter para quando EU voltar"); a 2.14.0 usava confirm()"""
    page.evaluate("() => document.getElementById('btnAbrirLogin').click()")
    for _ in range(40):
        if page.is_visible('#loginScreen'):
            return
        if page.is_visible('#modalSairPendencias'):
            page.click('#btnSairManter' if escolha == 'manter' else '#btnSairEnviarAgora')
            escolha = None
        page.wait_for_timeout(150)
    page.wait_for_selector('#loginScreen:not(.hidden)', timeout=15000)


ESTADO_JS = """() => { if (window.__DFP_ARMAZ__) return window.__DFP_ARMAZ__.estado();
  try { return JSON.parse(localStorage.getItem('dfp_campo_estado_v2') || 'null'); } catch (e) { return null; } }"""
FILA_JS = """() => { if (window.__DFP_ARMAZ__) return window.__DFP_ARMAZ__.fila();
  try { return JSON.parse(localStorage.getItem('dfp_campo_offline_queue_v1') || '[]'); } catch (e) { return []; } }"""


def estado(page):
    return page.evaluate(ESTADO_JS) or {'demandas': []}


def fila(page):
    return page.evaluate(FILA_JS) or []


def ficha_local(page, razao):
    return next((d for d in estado(page).get('demandas', []) if d.get('razaoSocial') == razao), None)


def chaves_de_sessao(page):
    """chaves da sessão do Supabase que ficaram no aparelho (revisão de segurança 2.14.1, A1: depois de sair, nenhuma)"""
    return page.evaluate("() => Object.keys(localStorage).filter((k) => k.startsWith('dfp_campo_auth_v2'))")


def auth_uid(uid):
    return sql(f"select id from auth.users where lower(email) = lower('{EMAIL[uid]}')")


def toasts(page):
    return page.evaluate("() => [...document.querySelectorAll('#toastContainer > div')].map(t => t.textContent.trim())")


def fila_docs(page):
    return page.evaluate("() => window.__DFP_FILA__.listAll().then(l => l.map(i => ({status: i.status, owner: i.owner_id, tenant: i.tenant_id, label: i.label, erro: (i.conflict_info && i.conflict_info.error) || i.last_error})))")


def ir_aba(page, aba):
    page.evaluate("(a) => { const e = [...document.querySelectorAll(`[data-tab=\"${a}\"]`)].find((x) => x.offsetParent !== null"
                  " || getComputedStyle(x).position === 'fixed' || x.closest('#mobileBottomNav')); if (e) e.click(); }", aba)
    page.wait_for_selector(f'#view-{aba}:not(.hidden)', timeout=10000)


def botao_nova(page):
    if not page.is_visible('#btnNovaOficio'):
        ir_aba(page, 'minhas-demandas')
    page.click('#btnNovaOficio')
    page.wait_for_selector('#view-ficha:not(.hidden)')


def nova_ficha(page, razao, cnpj=CNPJ_OK, end='Rua Fictícia das Acácias, 100', irreg='Mesas no passeio sem autorização', salvar=True):
    botao_nova(page)
    page.fill('#fvRazaoSocial', razao)
    page.fill('#fvEndereco', end)
    if cnpj:
        page.fill('#fvCnpj', cnpj)
    page.fill('#fvIrregularidades', irreg)
    if salvar:
        page.click('#btnSalvarRascunho')
        page.wait_for_timeout(900)


def abrir_termo(page, cnpj=None, texto='Orientado a retirar as mesas do passeio público até o fim da semana.'):
    page.click('#btnEmitirDocFicha')
    page.wait_for_selector('#modalEmitirDoc:not(.hidden)')
    page.select_option('#edTipo', 'TERMO DE ORIENTAÇÃO')
    page.dispatch_event('#edTipo', 'change')
    if cnpj is not None:
        page.fill('#edCnpj', cnpj)
    page.fill('#edTextoInformativo', texto)


def _pausa(passo):
    # NUNCA time.sleep com página aberta: as rotas do Playwright (ctx.route) são atendidas em Python — dormir trava a rede da página
    for pg in reversed(_PAGINAS):
        try:
            if not pg.is_closed():
                pg.wait_for_timeout(int(passo * 1000))
                return
        except Exception:  # noqa: BLE001
            continue
    time.sleep(passo)


def esperar(cond, timeout=20.0, passo=0.25):
    t0 = time.time()
    while time.time() - t0 < timeout:
        v = cond()
        if v:
            return v
        _pausa(passo)
    return cond()


def disparar_sync(page):
    page.evaluate("() => window.dispatchEvent(new Event('online'))")


def talao(page, tipo='TERMO DE ORIENTAÇÃO'):
    t = page.evaluate("""() => { if (window.__DFP_ARMAZ__) return window.__DFP_ARMAZ__.talao();
      const k = Object.keys(localStorage).find((x) => x.startsWith('dfp_talao_v2_')); return k ? JSON.parse(localStorage.getItem(k) || '{}') : {}; }""")
    return [n['numero'] for n in (t or {}).get(tipo, [])]


def foto_jpeg(page, largura=1600, altura=1200, semente=1):
    """JPEG fictício gerado no próprio navegador (sem bibliotecas de imagem no CI): ruído colorido, ~0,5-1 MB"""
    import base64
    b64 = page.evaluate("""([w, h, s]) => new Promise((ok) => { const c = document.createElement('canvas'); c.width = w; c.height = h;
      const x = c.getContext('2d'); let r = s * 9973; const rnd = () => { r = (r * 1103515245 + 12345) % 2147483648; return r / 2147483648; };
      for (let i = 0; i < w; i += 8) for (let j = 0; j < h; j += 8) { x.fillStyle = `rgb(${rnd() * 255 | 0},${rnd() * 255 | 0},${rnd() * 255 | 0})`; x.fillRect(i, j, 8, 8); }
      c.toBlob((b) => { const f = new FileReader(); f.onload = () => ok(String(f.result).split(',')[1]); f.readAsDataURL(b); }, 'image/jpeg', 0.92); })""",
                        [largura, altura, semente])
    return base64.b64decode(b64)


class Suite:
    """contagem e relatório por suíte (falha = exceção; JS com erro = falha)"""

    def __init__(self, nome):
        self.nome = nome
        self.erros = []

    def fim(self):
        if self.erros:
            print('ERROS DE JAVASCRIPT:', self.erros[:10])
            sys.exit(1)
        print(f'\n== RESULTADO {self.nome}: {R.ok_count} verificações passaram, 0 erros de JavaScript')
