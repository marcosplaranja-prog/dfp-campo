#!/usr/bin/env python3
"""Fase 0.5 (v2.14.1) — correções urgentes: APP PRESO EM CAMPO e DOCUMENTO ERRADO (reproduções das auditorias como suíte).
  CONF-5 fotos: 4 fotos grandes com o aparelho lento → as 4 gravadas (no aparelho, ao reabrir e no banco); dois anexos seguidos sem
         corrida; foto removida não volta
  CONF-6 service worker: depois de um 503 do servidor, o app (e não a página de erro) abre com e sem sinal
  CONF-7 "sinal sem internet": reabrir com a sessão salva e o login com a senha entram no modo campo (não deslogam); servidor que
         "aceita e não responde" (tempo esgotado, que o cliente real devolve com code "23") também não desloga, e o envio retoma sozinho
  CONF-8 emissão com o servidor pendurado: PDF na tela em poucos segundos, "Emitido (fila)", registrado depois com o mesmo número;
         serviços de terceiros pendurados (consulta de CNPJ, mapa do despacho) e abertura do app com a rede pendurada têm tempo-limite
  ERR-1  CNPJ com dígito errado e data do fato futura barrados NO APARELHO antes de numerar (número intacto, nenhum PDF); paridade
         das regras com o banco; ato recusado pelo servidor nunca abre como PDF válido
  ERR-5  toque duplo em "Gerar despacho" grava um despacho
  ERR-6  campo inválido em seção recolhida: a seção abre, a tela rola até o campo e diz o que corrigir
  ERR-10 emoji e letras fora do Latin-1: o fiscal vê o ajuste, o PDF oficial sai legível e o texto original fica no registro
Uso: PGHOST=… PGPORT=… PGUSER=postgres python3 tests/e2e/run_correcoes_campo.py   (DFP_E2E_DB / DFP_E2E_PORTA_* / DFP_E2E_APP opcionais)"""
import json
import os
import re
import shutil
import sys
import tempfile
import threading
import time
import zlib
from datetime import date, datetime, timedelta
from zoneinfo import ZoneInfo
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import correcoes_comum as C  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

ok, sql = C.ok, C.sql
PORTA_SW_FALHA = int(os.environ.get('DFP_E2E_PORTA_SW_FALHA', '8864'))


def texto_do_pdf(dados):
    """texto das strings "( … ) Tj" do PDF do jsPDF (fluxos comprimidos com Flate), sem bibliotecas externas"""
    partes = []
    for m in re.finditer(rb'stream\r?\n(.*?)\r?\nendstream', dados, re.S):
        bruto = m.group(1)
        try:
            bruto = zlib.decompress(bruto)
        except Exception:  # noqa: BLE001
            pass
        for s in re.findall(rb'\((.*?)(?<!\\)\)\s*Tj', bruto, re.S):
            partes.append(s.replace(rb'\(', b'(').replace(rb'\)', b')').decode('latin-1'))
        for arr in re.findall(rb'\[(.*?)\]\s*TJ', bruto, re.S):
            partes.append(''.join(x.decode('latin-1') for x in re.findall(rb'\((.*?)(?<!\\)\)', arr, re.S)))
    return '\n'.join(partes)


def emitir_e_baixar(page, timeout=20000):
    page.click('#btnEdGerarPdf')
    page.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=timeout)
    page.wait_for_timeout(500)
    with page.expect_download() as dl:
        page.click('#btnVerPdfSalvar')
    page.click('#btnVerPdfFechar')
    with open(dl.value.path(), 'rb') as f:
        return f.read()


# ------------------------------------------------------------------------------------------------------------------- CONF-5
def fotos(b, s):
    ctx = C.contexto(b, 412, 915)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    C.nova_ficha(page, 'Fotos Perdidas Ltda', C.CNPJ_OK)
    imgs = [C.foto_jpeg(page, 3000, 2250, i + 1) for i in range(4)]
    cdp = ctx.new_cdp_session(page)
    cdp.send('Emulation.setCPUThrottlingRate', {'rate': 4})   # aparelho intermediário: compressão bem mais lenta que o autossalvamento
    page.evaluate("() => document.querySelectorAll('#toastContainer > div').forEach((t) => t.remove())")
    page.set_input_files('#inputFotosDiligencia', files=[{'name': f'foto{i}.jpg', 'mimeType': 'image/jpeg', 'buffer': x} for i, x in enumerate(imgs)])
    page.wait_for_function("() => [...document.querySelectorAll('#toastContainer > div')].some(t => /comprimida/.test(t.textContent))", timeout=180000)
    cdp.send('Emulation.setCPUThrottlingRate', {'rate': 1})
    d = C.ficha_local(page, 'Fotos Perdidas Ltda')
    assert d and len(d.get('fotos') or []) == 4, ('CONF-5: as 4 fotos têm de estar GRAVADAS quando o aviso de sucesso aparece', len((d or {}).get('fotos') or []))
    did = d['id']
    page.reload()
    page.wait_for_selector('#loginScreen', state='hidden', timeout=20000)
    page.wait_for_timeout(1500)
    assert len(C.ficha_local(page, 'Fotos Perdidas Ltda').get('fotos') or []) == 4
    assert C.esperar(lambda: sql(f"select jsonb_array_length(coalesce(payload->'fotos', '[]')) from dfp_demandas where id = '{did}'") == '4', 40)
    ok('CONF-5: 4 fotos grandes com o aparelho lento — o aviso só aparece com as 4 gravadas; continuam 4 ao reabrir e no banco')
    # dois anexos seguidos (sem esperar o primeiro terminar): nenhum sobrescreve o outro
    page.click(f'[data-start-ficha="{did}"]')
    page.wait_for_selector('#view-ficha:not(.hidden)')
    page.wait_for_function("() => document.querySelectorAll('#listaFotosDiligencia img').length === 4", timeout=20000)
    extra = [C.foto_jpeg(page, 1200, 900, 20 + i) for i in range(2)]
    page.set_input_files('#inputFotosDiligencia', files=[{'name': 'a.jpg', 'mimeType': 'image/jpeg', 'buffer': extra[0]}])
    page.set_input_files('#inputFotosCamera', files=[{'name': 'b.jpg', 'mimeType': 'image/jpeg', 'buffer': extra[1]}])
    assert C.esperar(lambda: len((C.ficha_local(page, 'Fotos Perdidas Ltda') or {}).get('fotos') or []) == 6, 40), \
        len((C.ficha_local(page, 'Fotos Perdidas Ltda') or {}).get('fotos') or [])
    ok('CONF-5: dois anexos seguidos (galeria e câmera) entram os dois, sem corrida entre eles')
    # foto removida: a remoção é gravada na hora e não volta
    page.click('[data-rm-foto="0"]')
    page.wait_for_timeout(600)
    assert len(C.ficha_local(page, 'Fotos Perdidas Ltda').get('fotos') or []) == 5, 'CONF-5: a remoção tem de ser gravada na hora'
    assert C.esperar(lambda: sql(f"select jsonb_array_length(coalesce(payload->'fotos', '[]')) from dfp_demandas where id = '{did}'") == '5', 40)
    page.reload()
    page.wait_for_selector('#loginScreen', state='hidden', timeout=20000)
    page.wait_for_timeout(1500)
    assert len(C.ficha_local(page, 'Fotos Perdidas Ltda').get('fotos') or []) == 5
    ok('CONF-5: foto removida sai do aparelho e do banco (não volta ao reabrir)')
    ctx.close()


# ------------------------------------------------------------------------------------------------------------------- CONF-6
class _Falha:
    modo = 'normal'


def _servidor_com_falha(pasta):
    class H(SimpleHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def end_headers(self):
            self.send_header('Cache-Control', 'no-cache')
            super().end_headers()

        def do_GET(self):
            nav = self.path.split('?')[0] in ('/', '/index.html')
            if nav and _Falha.modo == 'pendurado':   # aceita a conexão e demora a responder ("sinal sem internet")
                time.sleep(30)
            if nav and _Falha.modo == '503':
                corpo = b'<!doctype html><html><body><h1>503 Service Unavailable</h1><p>upstream connect error (implantacao em andamento)</p></body></html>'
                self.send_response(503)
                self.send_header('Content-Type', 'text/html')
                self.send_header('Content-Length', str(len(corpo)))
                self.end_headers()
                self.wfile.write(corpo)
                return
            return super().do_GET()
    srv = ThreadingHTTPServer(('127.0.0.1', PORTA_SW_FALHA), partial(H, directory=pasta))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv


def sw_503(b, s):
    copia = tempfile.mkdtemp(prefix='dfp-sw503-')
    shutil.copytree(C.R.APP, copia, dirs_exist_ok=True)
    with open(os.path.join(copia, 'config.js'), 'w', encoding='utf-8') as f:
        f.write(f"window.DFP_CONFIG={{supabaseUrl:'{C.R.PONTE_URL}',supabaseAnonKey:'sb_publishable_teste',ambiente:'producao',tenantPadrao:'niteroi-rj',"
                "dominioEmail:'fazenda.niteroi.rj.gov.br',validacaoBaseUrl:'https://dfp.niteroi.rj.gov.br/',libs:{},sri:{}};")
    shutil.copy(os.path.join(C.R.E2E, 'fake-supabase.js'), os.path.join(copia, 'vendor', 'supabase.js'))
    srv = _servidor_com_falha(copia)
    url = f'http://127.0.0.1:{PORTA_SW_FALHA}/index.html'
    try:
        ctx = b.new_context(service_workers='allow', viewport={'width': 412, 'height': 915}, is_mobile=True, has_touch=True)
        ctx.route(lambda u: not u.startswith('http://127.0.0.1'), lambda r: r.fulfill(status=200, body='', content_type='application/javascript'))
        page = ctx.new_page()
        page.on('dialog', lambda d: d.accept())
        _Falha.modo = 'normal'
        page.goto(url)
        page.wait_for_selector('#loginScreen:not(.hidden)', timeout=20000)
        page.wait_for_function("() => navigator.serviceWorker && navigator.serviceWorker.controller !== null", timeout=15000)
        page.wait_for_function("() => caches.keys().then((k) => k.some((x) => x.endsWith('-shell')))", timeout=15000)
        page.wait_for_timeout(1500)
        _Falha.modo = '503'
        page.reload()
        page.wait_for_timeout(2000)
        assert page.evaluate("() => !!document.getElementById('formFichaVistoria')"), \
            ('CONF-6: com o servidor em 503, o app guardado tem de abrir (não a página de erro)', page.inner_text('body')[:120])
        ok('CONF-6: servidor respondendo 503 — o service worker abre o app guardado, não a página de erro')
        _Falha.modo = 'normal'
        ctx.set_offline(True)
        page.reload()
        page.wait_for_timeout(2500)
        assert page.evaluate("() => !!document.getElementById('formFichaVistoria')"), ('CONF-6: sem sinal depois do 503, o app tem de abrir', page.inner_text('body')[:120])
        assert '503' not in page.inner_text('body')[:300]
        ok('CONF-6: depois do 503, SEM sinal, o app abre (a resposta de erro nunca é guardada como o app)')
        # rede "com sinal" que aceita a conexão e não responde: o app guardado abre em poucos segundos (antes: esperava a rede)
        ctx.set_offline(False)
        _Falha.modo = 'pendurado'
        t0 = time.time()
        page.goto(url, timeout=25000)
        page.wait_for_function("() => !!document.getElementById('formFichaVistoria')", timeout=25000)
        dt = time.time() - t0
        assert dt < 14, ('CONF-7/8: com a rede pendurada, o app guardado tem de abrir em poucos segundos', round(dt, 1))
        ok(f'CONF-7/8: rede pendurada ao abrir o app — o app guardado abre em {dt:.1f} s (tempo-limite de 8 s no service worker)')
        ctx.close()
    finally:
        _Falha.modo = 'normal'
        srv.shutdown()
        shutil.rmtree(copia, ignore_errors=True)


# ------------------------------------------------------------------------------------------------------------------- CONF-7
def sinal_sem_internet(b, s):
    ctx = C.contexto(b, 412, 915)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    C.nova_ficha(page, 'Loja Sinal Fraco Ltda', C.CNPJ_OK)
    page.wait_for_timeout(1500)
    caiu = lambda r: r.abort('connectionfailed')   # noqa: E731 — o aparelho "tem sinal", mas o servidor não responde
    ctx.route(f'{C.R.PONTE_URL}/**', caiu)
    page.reload()
    page.wait_for_timeout(5000)
    assert not page.is_visible('#loginScreen'), ('CONF-7: reabrir com a sessão salva e o servidor inalcançável tem de entrar no modo campo', page.inner_text('#loginErrorMsg') if page.is_visible('#loginErrorMsg') else '')
    assert page.evaluate("() => !!localStorage.getItem('dfp_campo_auth_v2')"), 'CONF-7: a sessão não pode ser apagada por falha de rede'
    assert C.ficha_local(page, 'Loja Sinal Fraco Ltda'), 'a ficha do fiscal continua à mão no modo campo'
    ok('CONF-7: "sinal sem internet" ao reabrir o app — entra no modo campo com o último acesso válido e a sessão fica guardada')
    # login pelo formulário com o servidor inalcançável: entra no modo campo com a senha conferida no aparelho (a tela de entrada
    # aparece, por exemplo, depois de "Entrar com outra conta"; aqui ela é aberta direto, com o perfil offline válido no aparelho)
    page.evaluate("() => { localStorage.removeItem('dfp_campo_auth_v2'); document.getElementById('loginScreen').classList.remove('hidden'); }")
    page.wait_for_selector('#loginScreen:not(.hidden)', timeout=15000)
    page.fill('#loginEmailInput', C.EMAIL['u_fiscal'])
    page.fill('#loginSenhaInput', C.SENHA['u_fiscal'])
    page.click('#formTelaLogin button[type=submit]')
    page.wait_for_timeout(5000)
    assert not page.is_visible('#loginScreen'), ('CONF-7: login com a senha certa e o servidor inalcançável tem de entrar no modo campo',
                                                 page.inner_text('#loginErrorMsg') if page.is_visible('#loginErrorMsg') else '')
    ok('CONF-7: login com a senha certa e o servidor inalcançável — modo campo (sem precisar do "truque" do modo avião)')
    ctx.unroute(f'{C.R.PONTE_URL}/**', caiu)
    ctx.close()


def sinal_pendurado(b, s):
    """o servidor aceita a conexão e não responde ao abrir o app: o cliente real do Supabase devolve o tempo esgotado com code "23"
    (código do DOMException), não com code vazio — isso não pode ser tratado como sessão inválida (antes: signOut)"""
    ctx = C.contexto(b, 412, 915)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    presos = []
    preso = lambda r: presos.append(r)   # noqa: E731
    ctx.route('**/rpc/dfp_meu_perfil', preso)
    t0 = time.time()
    page.reload()
    page.wait_for_selector('#loginScreen', state='hidden', timeout=25000)
    page.wait_for_function("() => [...document.querySelectorAll('#toastContainer > div')].some((t) => /Modo campo/i.test(t.textContent))", timeout=25000)
    dt = time.time() - t0
    assert presos, 'o perfil tinha de ficar pendurado'
    assert page.evaluate("() => !!localStorage.getItem('dfp_campo_auth_v2')"), 'CONF-7: tempo esgotado não pode apagar a sessão'
    assert not page.is_visible('#loginScreen')
    ok(f'CONF-7: servidor pendurado ao abrir o app — modo campo em {dt:.1f} s, sessão guardada (tempo esgotado não é sessão inválida)')
    C.nova_ficha(page, 'Ficha Do Sinal Pendurado Ltda', C.CNPJ_OK)
    d = C.ficha_local(page, 'Ficha Do Sinal Pendurado Ltda')
    assert d and d['id'] in C.fila(page), C.fila(page)
    ctx.unroute('**/rpc/dfp_meu_perfil', preso)
    C.disparar_sync(page)
    assert C.esperar(lambda: sql("select fiscal_id || '|' || tenant_id from dfp_demandas where razao_social = 'Ficha Do Sinal Pendurado Ltda'") == 'u_fiscal|niteroi-rj', 40)
    assert C.esperar(lambda: d['id'] not in C.fila(page), 15)
    ok('CONF-7: com o servidor de volta, a ficha feita no modo campo sobe sozinha (a sessão guardada retoma o envio)')
    ctx.close()


def tempo_limite_servicos(b, s):
    """serviços de terceiros que aceitam e não respondem: a consulta de CNPJ avisa e libera a tela; o despacho sai sem o mapa"""
    ctx = C.contexto(b, 412, 915)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    presos = []
    preso = lambda r: presos.append(r)   # noqa: E731
    ctx.route('**/brasilapi.com.br/**', preso)
    ctx.route('**/geocode.arcgis.com/**', preso)
    C.nova_ficha(page, 'Consulta Pendurada Ltda', C.CNPJ_OK)
    page.evaluate("() => document.querySelectorAll('#toastContainer > div').forEach((t) => t.remove())")
    t0 = time.time()
    page.click('#btnBuscarCnpj')
    page.wait_for_function("() => [...document.querySelectorAll('#toastContainer > div')].some((t) => /não respondeu/.test(t.textContent))", timeout=20000)
    dt = time.time() - t0
    assert dt < 14, dt
    ok(f'CONF-8: consulta de CNPJ pendurada — em {dt:.1f} s o fiscal é avisado ("não respondeu… preencha à mão") e a tela fica livre')
    page.wait_for_timeout(1500)
    antes = int(sql("select count(*) from storage.objects where name like '%/despachos/%'"))
    t0 = time.time()
    page.evaluate("() => document.getElementById('formFichaVistoria').requestSubmit()")
    assert C.esperar(lambda: int(sql("select count(*) from storage.objects where name like '%/despachos/%'")) > antes, 30), \
        'CONF-8: o despacho ficou preso esperando o serviço de mapas'
    dt = time.time() - t0
    assert any('geocode' in r.request.url for r in presos), 'o serviço de mapas tinha de ficar pendurado'
    ok(f'CONF-8: serviço de mapas pendurado — o despacho sai em {dt:.1f} s, sem o mapa (antes ficava preso)')
    ctx.close()


# ------------------------------------------------------------------------------------------------------------------- CONF-8
def emissao_pendurada(b, s):
    ctx = C.contexto(b, 412, 915)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    C.nova_ficha(page, 'Quiosque Pendurado Ltda', C.CNPJ_OK)
    C.abrir_termo(page, C.CNPJ_OK)
    presos = []
    preso = lambda r: presos.append(r)   # noqa: E731 — o servidor aceita a conexão e nunca responde
    ctx.route('**/rpc/dfp_emitir_documento', preso)
    t0 = C.time.time()
    page.click('#btnEdGerarPdf')
    page.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=14000)
    dt = C.time.time() - t0
    page.wait_for_function("() => /Emitido \\(fila\\)/.test(document.getElementById('edStatusBadge').textContent)", timeout=5000)
    numero = page.input_value('#edNumero')
    assert any(i['status'] == 'pending' for i in C.fila_docs(page)), C.fila_docs(page)
    ok(f'CONF-8: servidor pendurado na emissão — o PDF abre em {dt:.1f} s com "Emitido (fila)" e o ato fica na fila segura')
    page.click('#btnVerPdfFechar')
    page.click('#btnFecharEmitirDoc')
    ctx.unroute('**/rpc/dfp_emitir_documento', preso)
    page.wait_for_timeout(16000)   # a chamada presa estoura o tempo-limite do app (não fica pendurada para sempre)
    C.disparar_sync(page)
    assert C.esperar(lambda: sql(f"select count(*) from dfp_documentos where numero_doc = '{numero}'") == '1', 30)
    assert C.esperar(lambda: not C.fila_docs(page), 15)
    ok(f'CONF-8: com o servidor de volta, o {numero} é registrado com o MESMO número e sai da fila')
    ctx.close()


# ------------------------------------------------------------------------------------------------------------------- ERR-1
def regras_antes_de_numerar(b, s):
    ctx = C.contexto(b, 412, 915)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    # paridade com o banco (mesmos casos no JS e no SQL)
    casos = ['', '11.222.333/0001-81', '11.222.333/0001-80', '529.982.247-25', '529.982.247-24', '12.ABC.345/01DE-35', '12.ABC.345/01DE-36', '111.111.111-11']
    for c in casos:
        js = page.evaluate("(x) => window.DFP_VALIDADORES.validarDocumentoFiscal(x).ok", c)
        db = sql(f"select app.documento_fiscal_valido('{c}')") == 't'
        assert js == db, ('paridade CPF/CNPJ app × banco', c, js, db)
    hoje = sql("select app.hoje('niteroi-rj')::text")
    h = date.fromisoformat(hoje)
    for d in [h, h + timedelta(days=1), h - timedelta(days=1), h.replace(year=h.year - 5), h.replace(year=h.year - 5) - timedelta(days=1)]:
        js = page.evaluate("(x) => window.DFP_VALIDADORES.regrasDoServidorNaEmissao({ tipo: 'TERMO DE ORIENTAÇÃO', dataFato: x }).length === 0", d.isoformat())
        db = sql(f"select not ('{d.isoformat()}'::date > app.hoje('niteroi-rj') or '{d.isoformat()}'::date < app.hoje('niteroi-rj') - interval '5 years')") == 't'
        assert js == db, ('paridade data do fato app × banco', d, js, db)
    for p, esperado in [('1', True), ('365', True), ('366', False), ('10', True)]:
        js = page.evaluate("(x) => window.DFP_VALIDADORES.regrasDoServidorNaEmissao({ tipo: 'INTIMAÇÃO', dataFato: '', prazo: x }).length === 0", p)
        assert js == esperado, ('prazo da intimação', p, js)
    ok('ERR-1: paridade das regras com o banco — dígito de CPF/CNPJ (numérico e alfanumérico), data do fato (futura / 5 anos) e prazo 1–365')
    # 29/02: o Postgres faz 2028-02-29 - 5 anos = 2023-02-28 (não 01/03) — o aparelho tem de aceitar e recusar os mesmos dias
    bis = C.contexto(b, 412, 915)
    pb = bis.new_page()
    pb.clock.install(time=datetime(2028, 2, 29, 12, 0, tzinfo=ZoneInfo('America/Sao_Paulo')))
    pb.goto(C.R.APP_URL + '/index.html')
    pb.wait_for_selector('#loginScreen:not(.hidden)', timeout=15000)
    for d in ('2023-02-28', '2023-02-27', '2023-03-01'):
        js = pb.evaluate("(x) => window.DFP_VALIDADORES.regrasDoServidorNaEmissao({ tipo: 'TERMO DE ORIENTAÇÃO', dataFato: x }).length === 0", d)
        db = sql(f"select not ('{d}'::date < '2028-02-29'::date - interval '5 years')") == 't'
        assert js == db, ('paridade do prazo quinquenal em 29/02 (app × banco)', d, js, db)
    bis.close()
    ok('ERR-1: prazo quinquenal no dia 29/02 igual ao do banco (aceita 28/02 de 5 anos antes, recusa 27/02)')
    C.nova_ficha(page, 'Mercearia Digito Errado Ltda', C.CNPJ_RUIM)
    antes = C.talao(page)
    C.abrir_termo(page, C.CNPJ_RUIM)
    page.click('#btnEdGerarPdf')
    page.wait_for_selector('#edValidationAlert:not(.hidden)', timeout=8000)
    assert 'CPF/CNPJ' in page.inner_text('#edValidationAlert'), page.inner_text('#edValidationAlert')
    page.wait_for_timeout(1500)
    assert not page.is_visible('#modalVerPdf') and C.talao(page) == antes and sql("select count(*) from dfp_documentos where razao_social like 'Mercearia Digito%'") == '0'
    ok('ERR-1: CNPJ com dígito errado é barrado no aparelho, com o motivo no campo — nenhum número consumido, nenhum PDF')
    page.fill('#edCnpj', C.CNPJ_OK)
    futura = (h + timedelta(days=20)).isoformat()
    page.fill('#edDataFato', futura)
    ctx.set_offline(True)
    page.click('#btnEdGerarPdf')
    page.wait_for_timeout(1500)
    assert page.is_visible('#edValidationAlert') and 'futuro' in page.inner_text('#edValidationAlert'), page.inner_text('#edValidationAlert')
    assert not page.is_visible('#modalVerPdf') and C.talao(page) == antes
    ctx.set_offline(False)
    ok('ERR-1: SEM sinal, data do fato futura é barrada no aparelho antes de numerar (antes saía "Emitido (fila)" e era recusada depois)')
    page.click('#btnFecharEmitirDoc')
    ctx.close()


def recusado_nao_abre(b, s):
    """o servidor recusa um ato que passou no aparelho (talão inutilizado pela chefia): o PDF NÃO abre como se valesse"""
    ctx = C.contexto(b, 412, 915)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal2')
    C.nova_ficha(page, 'Comercio Recusado Ltda', C.CNPJ_OK)
    sql("update dfp_numeracao_reservas set inutilizada_em = now() where servidor_id = 'u_fiscal2'")
    C.abrir_termo(page, C.CNPJ_OK)
    page.click('#btnEdGerarPdf')
    page.wait_for_function("() => /Recusado/.test(document.getElementById('edStatusBadge').textContent)", timeout=15000)
    page.wait_for_timeout(800)
    assert not page.is_visible('#modalVerPdf'), 'ERR-1: o PDF do ato RECUSADO pelo servidor abriu na tela como se valesse'
    assert 'Recusado pelo servidor' in page.inner_text('#edValidationAlert') and 'NÃO foi emitido' in page.inner_text('#edValidationAlert')
    assert sql("select count(*) from dfp_documentos where razao_social like 'Comercio Recusado%'") == '0'
    ok('ERR-1: ato recusado pelo servidor nunca abre como PDF válido — "Recusado pelo servidor: não emitido", com o motivo')
    ctx.close()


# ------------------------------------------------------------------------------------------------------------------- ERR-5 / ERR-6
def despacho_duplo_e_secao(b, s):
    ctx = C.contexto(b, 412, 915)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    C.nova_ficha(page, 'Duplo Toque Ltda', C.CNPJ_OK)
    page.wait_for_timeout(1500)
    antes = int(sql("select count(*) from storage.objects where name like '%/despachos/%'"))
    # toque duplo de verdade: o 2º toque chega ~120 ms depois do 1º (dois envios no MESMO milissegundo cairiam no mesmo caminho do
    # arquivo e o 2º seria recusado pelo armazenamento — o teste não provaria nada)
    page.evaluate("() => { const f = document.getElementById('formFichaVistoria'); f.requestSubmit(); setTimeout(() => f.requestSubmit(), 120); }")
    page.wait_for_timeout(8000)
    depois = int(sql("select count(*) from storage.objects where name like '%/despachos/%'"))
    assert depois - antes == 1, ('ERR-5: toque duplo em "Gerar despacho" gravou mais de um despacho', antes, depois)
    page.evaluate("() => document.getElementById('formFichaVistoria').requestSubmit()")
    page.wait_for_timeout(5000)
    assert int(sql("select count(*) from storage.objects where name like '%/despachos/%'")) == depois, 'mesma ficha, mesmo conteúdo: o despacho é reaproveitado'
    ok('ERR-5: toque duplo grava UM despacho; gerar de novo sem mudar nada reaproveita o mesmo PDF')
    C.nova_ficha(page, 'Validacao Escondida Ltda', C.CNPJ_OK)
    page.fill('#fvEmail', 'contato@')
    page.click('#sec-local')   # recolhe a seção 2 (onde está o e-mail)
    page.wait_for_timeout(300)
    assert not page.is_visible('#fvEmail')
    page.evaluate("() => document.querySelectorAll('#toastContainer > div').forEach((t) => t.remove())")
    n0 = int(sql("select count(*) from storage.objects where name like '%/despachos/%'"))
    page.evaluate("() => { const b = document.querySelector('#formFichaVistoria button[type=submit]'); b.scrollIntoView(); b.click(); }")
    page.wait_for_timeout(1500)
    assert page.is_visible('#fvEmail'), 'ERR-6: a seção recolhida tem de abrir'
    assert page.evaluate("() => document.activeElement && document.activeElement.id") == 'fvEmail'
    assert page.evaluate("() => { const r = document.getElementById('fvEmail').getBoundingClientRect(); return r.top >= 0 && r.bottom <= innerHeight; }")
    t = ' | '.join(C.toasts(page))
    assert 'Corrija' in t, t
    assert int(sql("select count(*) from storage.objects where name like '%/despachos/%'")) == n0
    ok('ERR-6: e-mail inválido numa seção recolhida — a seção abre, a tela rola até o campo, o foco vai para ele e a mensagem aparece')
    ctx.close()


# ------------------------------------------------------------------------------------------------------------------- ERR-10
def emoji_no_pdf(b, s):
    ctx = C.contexto(b, 412, 915, jspdf_real=True)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    C.nova_ficha(page, 'Bar do Zé 🍺 Ltda', C.CNPJ_OK)
    C.abrir_termo(page, C.CNPJ_OK, texto='Orientado a retirar as mesas 🙏 do passeio até sexta — “prazo combinado” ✅ (ŝ, ğ, 中文).')
    page.click('#btnEdGerarPdf')
    page.wait_for_selector('#edValidationAlert:not(.hidden)', timeout=8000)
    alerta = page.inner_text('#edValidationAlert')
    assert 'não saem no PDF oficial' in alerta and 'Bar do Zé Ltda' in alerta, alerta
    assert not page.is_visible('#modalVerPdf')
    ok('ERR-10: o fiscal VÊ o ajuste do texto (emoji/letras fora do Latin-1) antes de emitir')
    pdf = emitir_e_baixar(page)
    txt = texto_do_pdf(pdf)
    assert 'Bar do Zé Ltda' in txt or 'BAR DO ZÉ LTDA' in txt, txt[:800]
    assert 'B a r' not in txt and 'Ø' not in txt and '\x00' not in txt, txt[:800]
    assert 'prazo combinado' in txt, txt[:800]
    r = sql("select razao_social || '|' || coalesce(payload->'textos_originais'->>'edRazao', '') from dfp_documentos order by emitido_em desc limit 1")
    assert r == 'Bar do Zé Ltda|Bar do Zé 🍺 Ltda', r
    assert sql("select count(*) from dfp_demandas where razao_social = 'Bar do Zé 🍺 Ltda'") == '1'
    ok('ERR-10: PDF oficial legível ("Bar do Zé Ltda", sem letras espaçadas nem lixo); o texto original fica no registro do ato e na ficha')
    page.click('#btnFecharEmitirDoc')
    ctx.close()


def main():
    C.preparar_banco()
    procs = C.subir()
    s = C.Suite('CORREÇÕES URGENTES — campo e documento (CONF-5/6/7/8, ERR-1/5/6/10)')
    so = [x for x in os.environ.get('DFP_CU_CENARIOS', '').split(',') if x]
    cenarios = [regras_antes_de_numerar, emoji_no_pdf, despacho_duplo_e_secao, emissao_pendurada, sinal_sem_internet, sinal_pendurado,
                tempo_limite_servicos, fotos, sw_503, recusado_nao_abre]
    try:
        with sync_playwright() as p:
            b = C.navegador(p)
            for c in cenarios:
                if so and c.__name__ not in so:
                    continue
                print(f'-- {c.__name__}', flush=True)
                c(b, s)
            b.close()
    finally:
        C.descer(procs)
    s.fim()


if __name__ == '__main__':
    main()
