#!/usr/bin/env python3
"""Fase 0.5 (v2.14.1) — correções urgentes: APP PRESO EM CAMPO e DOCUMENTO ERRADO (reproduções das auditorias como suíte).
  CONF-5 fotos: 4 fotos grandes com o aparelho lento → as 4 gravadas (no aparelho, ao reabrir e no banco); dois anexos seguidos sem
         corrida; foto removida não volta
  CONF-6 service worker: depois de um 503 do servidor, o app (e não a página de erro) abre com e sem sinal
  CONF-7 "sinal sem internet": reabrir com a sessão salva e o login com a senha entram no modo campo (não deslogam); servidor que
         "aceita e não responde" (tempo esgotado, que o cliente real devolve com code "23") também não desloga, e o envio retoma sozinho
  CONF-8 emissão com o servidor pendurado: em 8 s a tela é liberada ("Aguardando o servidor", pode fechar), mas o PDF só abre com a
         decisão do servidor ou, sem resposta nenhuma (tempo-limite da chamada), como emissão sem sinal ("Emitido (fila)"); registrado
         depois com o mesmo número; serviços de terceiros pendurados (consulta de CNPJ, mapa do despacho) e abertura do app com a rede
         pendurada têm tempo-limite
  Revisão de segurança da Fase 0.5:
  M2     servidor lento (> 8 s): o PDF não abre antes da decisão; a fila segura que roda no meio NÃO reenvia o mesmo ato (um envio por
         ato); "número já utilizado" do MESMO ato (gravação simultânea) é sucesso idempotente, não recusa; recusa que chega depois
         dos 8 s nunca abre como válido
  B7     o tempo-limite cobre o CORPO da resposta (resposta pela metade não prende a gravação); gravação abortada que o servidor
         gravou não vira falso "alterada em outro aparelho" (o app relê a versão do servidor)
  ERR-1  CNPJ com dígito errado e data do fato futura barrados NO APARELHO antes de numerar (número intacto, nenhum PDF); paridade
         das regras com o banco; ato recusado pelo servidor nunca abre como PDF válido
  ERR-5  toque duplo em "Gerar despacho" grava um despacho
  ERR-6  campo inválido em seção recolhida: a seção abre, a tela rola até o campo e diz o que corrigir
  ERR-10 emoji e letras fora do Latin-1: o fiscal vê o ajuste, o PDF oficial sai legível e o texto original fica no registro
  Uso em campo (pedido do cliente, 2.14.1):
         seção 6 com os 4 tipos de emissão (Termo, Notificação, Intimação, Auto) abrindo o modal no tipo; papel recolhido em "Lavrei o
         documento em papel"; a pílula leva aos botões; "Gerar Despacho" com irregularidade e sem documento pergunta antes (não com
         documento, papel, sem irregularidade ou só leitura); o cartão inteiro da demanda abre a ficha (não "Criar Retorno"; Enter/Espaço;
         arrasto não abre); layout do celular nas telas principais em 360x740 e 390x844 (tests/e2e/layout_comum.py: sem sobra lateral,
         alvos ≥ 44 px, nenhum botão coberto, rótulo inteiro). DFP_LAYOUT_SO_MEDIR=1 só mede (tabela e capturas, para o "antes").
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
SEM_IRREG = 'Não foram constatadas irregularidades no ato da diligência.'   # a frase pronta "Regular / Sem irregularidades"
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
    # (sem irregularidade: o "Gerar Despacho" não pergunta pela emissão — 2.14.1 — e o envio do formulário gera direto)
    C.nova_ficha(page, 'Consulta Pendurada Ltda', C.CNPJ_OK, irreg=SEM_IRREG)
    page.evaluate("() => document.querySelectorAll('#toastContainer > div').forEach((t) => t.remove())")
    t0 = time.time()
    page.click('#btnBuscarCnpj')
    page.wait_for_function("() => [...document.querySelectorAll('#toastContainer > div')].some((t) => /não respondeu/.test(t.textContent))", timeout=20000)
    dt = time.time() - t0
    assert dt < 14, dt
    ok(f'CONF-8: consulta de CNPJ pendurada — em {dt:.1f} s o fiscal é avisado ("não respondeu… preencha à mão") e a tela fica livre')
    page.wait_for_timeout(1500)
    antes = int(sql("select count(*) from storage.objects where name like '%/despachos/%'"))
    C.criar_senha_assinatura('u_fiscal')
    t0 = time.time()
    page.evaluate("() => document.getElementById('formFichaVistoria').requestSubmit()")
    C.assinar_relatorio(page, 'u_fiscal', 30000)   # v2.14.2: o relatório assinado é o que vai para o armazenamento
    assert C.esperar(lambda: int(sql("select count(*) from storage.objects where name like '%/despachos/%'")) > antes, 30), \
        'CONF-8: o despacho ficou preso esperando o serviço de mapas'
    dt = time.time() - t0
    assert any('geocode' in r.request.url for r in presos), 'o serviço de mapas tinha de ficar pendurado'
    ok(f'CONF-8: serviço de mapas pendurado — o despacho sai em {dt:.1f} s, sem o mapa (antes ficava preso)')
    ctx.close()


# ------------------------------------------------------------------------------------------------------------------- CONF-8
def _vigiar_pdf(page):
    """marca se o visualizador do PDF abriu em algum momento (mesmo que feche depois)"""
    page.evaluate("""() => { window.__abriuPdf = false; const m = document.getElementById('modalVerPdf');
      new MutationObserver(() => { if (!m.classList.contains('hidden')) window.__abriuPdf = true; }).observe(m, { attributes: true, attributeFilter: ['class'] }); }""")


def _gatilho_documentos(nome, corpo):
    sql(f"""create or replace function public.{nome}() returns trigger language plpgsql as $$ begin {corpo} return new; end $$;
           drop trigger if exists {nome} on public.dfp_documentos;
           create trigger {nome} before insert on public.dfp_documentos for each row execute function public.{nome}()""")


def _sem_gatilho(nome):
    sql(f"drop trigger if exists {nome} on public.dfp_documentos; drop function if exists public.{nome}()")


def _envios_do_ato(numero):
    return [c for c in C.chamadas() if c.get('rpc') == 'dfp_emitir_documento' and ((c.get('args') or {}).get('p_doc') or {}).get('numero_reservado') == numero]


def emissao_pendurada(b, s):
    ctx = C.contexto(b, 412, 915, tempo_limite={'padrao': 11000})   # chamada ao servidor: 11 s (produção: 15 s)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    C.nova_ficha(page, 'Quiosque Pendurado Ltda', C.CNPJ_OK)
    C.abrir_termo(page, C.CNPJ_OK)
    _vigiar_pdf(page)
    presos = []
    preso = lambda r: presos.append(r)   # noqa: E731 — o servidor aceita a conexão e nunca responde
    ctx.route('**/rpc/dfp_emitir_documento', preso)
    t0 = C.time.time()
    page.click('#btnEdGerarPdf')
    page.wait_for_timeout(9500)
    assert not page.evaluate("() => window.__abriuPdf"), 'M2: o PDF abriu como emitido antes de o servidor decidir'
    page.wait_for_function("() => /Aguardando o servidor/.test(document.getElementById('edStatusBadge').textContent)", timeout=5000)
    dt = C.time.time() - t0
    numero = page.input_value('#edNumero')
    assert any(i['status'] == 'pending' for i in C.fila_docs(page)), C.fila_docs(page)
    ok(f'CONF-8/M2: servidor pendurado na emissão — em {dt:.1f} s a tela avisa "Aguardando o servidor" (pode fechar), o ato está na fila '
       'segura e o PDF NÃO abre antes da decisão')
    page.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=12000)
    page.wait_for_function("() => /Emitido \\(fila\\)/.test(document.getElementById('edStatusBadge').textContent)", timeout=5000)
    ok('CONF-8: sem resposta nenhuma (tempo-limite da chamada), o ato segue como emissão sem sinal: PDF na tela com "Emitido (fila)"')
    page.click('#btnVerPdfFechar')
    page.click('#btnFecharEmitirDoc')
    # 2º ato: o fiscal FECHA a janela enquanto espera — nada abre sozinho depois; o ato fica na fila e em Documentos
    C.abrir_termo(page, C.CNPJ_OK)
    page.evaluate("() => { window.__abriuPdf = false; }")
    page.click('#btnEdGerarPdf')
    page.wait_for_function("() => /Aguardando o servidor/.test(document.getElementById('edStatusBadge').textContent)", timeout=14000)
    numero2 = page.input_value('#edNumero')
    page.click('#btnFecharEmitirDoc')
    assert C.esperar(lambda: any('sem confirmação do servidor' in t for t in C.toasts(page)), 15), C.toasts(page)
    assert not page.evaluate("() => window.__abriuPdf") and not page.is_visible('#modalEmitirDoc')
    ok('CONF-8/M2: a janela fechada durante a espera não abre o PDF sozinha depois; o aviso diz que o ato ficou na fila segura')
    ctx.unroute('**/rpc/dfp_emitir_documento', preso)
    C.disparar_sync(page)
    assert C.esperar(lambda: sql(f"select count(*) from dfp_documentos where numero_doc in ('{numero}', '{numero2}')") == '2', 30)
    assert C.esperar(lambda: not C.fila_docs(page), 15), C.fila_docs(page)
    ok(f'CONF-8: com o servidor de volta, o {numero} e o {numero2} são registrados com os MESMOS números e saem da fila')
    ctx.close()


def emissao_lenta_um_envio(b, s):
    """revisão de segurança M2: servidor lento (10 s para gravar o ato). Antes: aos 8 s o PDF abria como "Emitido (fila)", a fila segura
    (voltar ao app, reconectar, a cada 2 min) reenviava o MESMO ato ao mesmo tempo, o servidor respondia "número já utilizado" e o app
    marcava o ato VÁLIDO como recusado e o tirava da consulta"""
    _gatilho_documentos('teste_emissao_lenta', "if new.razao_social like 'Emissao Lenta%' then perform pg_sleep(10); end if;")
    try:
        ctx = C.contexto(b, 412, 915)
        page = C.pagina(ctx, s.erros)
        C.entrar(page, 'u_fiscal')
        C.nova_ficha(page, 'Emissao Lenta Ficticia Ltda', C.CNPJ_OK)
        page.wait_for_timeout(1500)
        C.abrir_termo(page, C.CNPJ_OK)
        _vigiar_pdf(page)
        page.click('#btnEdGerarPdf')
        page.wait_for_timeout(9000)
        assert not page.evaluate("() => window.__abriuPdf"), 'M2: o PDF abriu como emitido antes de o servidor decidir (servidor lento)'
        page.wait_for_function("() => /Aguardando o servidor/.test(document.getElementById('edStatusBadge').textContent)", timeout=5000)
        numero = page.input_value('#edNumero')
        # o fiscal vai ao WhatsApp e volta: a fila segura e a sincronização rodam enquanto a emissão ainda espera a resposta
        page.evaluate("() => window.__DFP_FILA__.processQueue()")
        C.disparar_sync(page)
        page.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=25000)
        badge = page.inner_text('#edStatusBadge')
        assert 'falta assinar' in badge and 'fila' not in badge and 'Aguardando' not in badge, badge   # registrado (não "Emitido (fila)")
        page.wait_for_timeout(2500)
        assert sql(f"select count(*) from dfp_documentos where numero_doc = '{numero}'") == '1'
        assert not C.fila_docs(page), ('M2: o ato válido ficou na fila (recusado/conflito)', C.fila_docs(page))
        assert len(_envios_do_ato(numero)) == 1, ('M2: o mesmo ato foi enviado mais de uma vez', len(_envios_do_ato(numero)))
        ok(f'M2: servidor lento — o {numero} só abre com a confirmação (registrado, "falta assinar"); a fila que rodou no meio NÃO reenviou o '
           'mesmo ato (1 envio); nada fica como recusado')
        page.click('#btnVerPdfFechar')
        ctx.close()
    finally:
        _sem_gatilho('teste_emissao_lenta')


def numero_ja_utilizado_mesmo_ato(b, s):
    """revisão de segurança M2: a gravação simultânea do MESMO ato (outra aba, reenvio que cruzou uma resposta lenta) faz o servidor
    responder "o número X já foi utilizado" — o app confere com o servidor (idempotente pelo id) e trata como gravado, não como recusa"""
    ctx = C.contexto(b, 412, 915)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal2')
    C.nova_ficha(page, 'Mesmo Ato Corrida Ltda', C.CNPJ_OK)
    page.wait_for_timeout(1500)
    vez = {'n': 0}

    def corrida(route):
        vez['n'] += 1
        if vez['n'] == 1:
            route.fetch()   # o servidor GRAVA o ato (o envio "simultâneo")…
            num = json.loads(route.request.post_data)['args']['p_doc']['numero_reservado']
            # …e esta resposta é a do outro envio, que perdeu a corrida
            return route.fulfill(status=200, content_type='application/json',
                                 body=json.dumps({'data': None, 'error': {'code': '23505', 'message': f'DFP: o número {num} já foi utilizado'}}))
        return route.continue_()
    page.route('**/rpc/dfp_emitir_documento', corrida)
    # (1) na emissão online
    C.abrir_termo(page, C.CNPJ_OK)
    page.click('#btnEdGerarPdf')
    page.wait_for_function("() => !document.getElementById('modalVerPdf').classList.contains('hidden') || /Recusado/.test(document.getElementById('edStatusBadge').textContent)", timeout=20000)
    assert 'Recusado' not in page.inner_text('#edStatusBadge'), ('M2: o MESMO ato (gravação simultânea) foi marcado como recusado pelo servidor', page.inner_text('#edStatusBadge'),
                                                                 page.inner_text('#edValidationAlert'))
    numero = page.input_value('#edNumero')
    badge = page.inner_text('#edStatusBadge')
    assert 'falta assinar' in badge and 'fila' not in badge and 'Recusado' not in badge, badge   # registrado (não recusado, não "na fila")
    assert sql(f"select count(*) from dfp_documentos where numero_doc = '{numero}'") == '1' and not C.fila_docs(page), C.fila_docs(page)
    ok(f'M2: "o número {numero} já foi utilizado" para o MESMO ato (gravação simultânea) — o app confere com o servidor e o trata como '
       'emitido (não como recusa)')
    page.click('#btnVerPdfFechar')
    page.click('#btnFecharEmitirDoc')
    # (2) no reenvio da fila segura (ato emitido sem sinal)
    vez['n'] = 0
    ctx.set_offline(True)
    C.abrir_termo(page, C.CNPJ_OK)
    page.click('#btnEdGerarPdf')
    page.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=15000)
    numero2 = page.input_value('#edNumero')
    page.click('#btnVerPdfFechar')
    page.click('#btnFecharEmitirDoc')
    ctx.set_offline(False)
    C.disparar_sync(page)
    assert C.esperar(lambda: sql(f"select count(*) from dfp_documentos where numero_doc = '{numero2}'") == '1', 30)
    assert C.esperar(lambda: not C.fila_docs(page), 15), ('M2: a fila marcou como recusado um ato que o servidor registrou', C.fila_docs(page))
    page.unroute('**/rpc/dfp_emitir_documento', corrida)
    ok(f'M2: o mesmo vale para o reenvio da fila segura — o {numero2} sai da fila como registrado (antes: "recusado", fora da consulta)')
    ctx.close()


def recusa_lenta_nao_abre(b, s):
    """revisão de segurança M2: a recusa do servidor chega DEPOIS dos 8 s (regra que só o servidor confere) — antes, o PDF já tinha
    aberto como "Emitido (fila)"; documento recusado nunca abre como válido"""
    _gatilho_documentos('teste_recusa_lenta', "if new.razao_social like 'Recusa Lenta%' then perform pg_sleep(10); "
                                              "raise exception 'DFP: regra conferida só no servidor (teste)' using errcode = '22023'; end if;")
    try:
        ctx = C.contexto(b, 412, 915)
        page = C.pagina(ctx, s.erros)
        C.entrar(page, 'u_fiscal2')
        C.nova_ficha(page, 'Recusa Lenta Ficticia Ltda', C.CNPJ_OK)
        page.wait_for_timeout(1500)
        C.abrir_termo(page, C.CNPJ_OK)
        _vigiar_pdf(page)
        page.click('#btnEdGerarPdf')
        page.wait_for_timeout(9500)
        assert not page.evaluate("() => window.__abriuPdf"), 'M2/ERR-1: o PDF abriu como emitido antes da decisão do servidor (que depois recusou o ato)'
        page.wait_for_function("() => /Recusado/.test(document.getElementById('edStatusBadge').textContent)", timeout=25000)
        page.wait_for_timeout(800)
        assert not page.evaluate("() => window.__abriuPdf"), 'M2/ERR-1: o PDF do ato que o servidor RECUSOU abriu na tela como emitido'
        assert 'NÃO foi emitido' in page.inner_text('#edValidationAlert') and 'só no servidor' in page.inner_text('#edValidationAlert')
        assert sql("select count(*) from dfp_documentos where razao_social like 'Recusa Lenta%'") == '0'
        assert any(i['status'] == 'conflict' for i in C.fila_docs(page)), C.fila_docs(page)
        ok('M2/ERR-1: recusa do servidor depois dos 8 s — o PDF nunca abriu como válido; "Recusado pelo servidor: não emitido", com o motivo')
        ctx.close()
    finally:
        _sem_gatilho('teste_recusa_lenta')


# ------------------------------------------------------------------------------------------------------------------- B7 (revisão)
def resposta_pela_metade(b, s):
    """revisão de segurança B7: o tempo-limite parava na chegada dos cabeçalhos — uma resposta que chega pela metade e trava prendia a
    gravação para sempre (e a ficha nunca saía da fila). E a gravação abortada que o servidor GRAVOU não pode virar falso conflito"""
    ctx = C.contexto(b, 412, 915, tempo_limite={'padrao': 4000})
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal2')
    C.nova_ficha(page, 'Resposta Pela Metade Ltda', C.CNPJ_OK)
    did = C.esperar(lambda: sql("select id from dfp_demandas where razao_social = 'Resposta Pela Metade Ltda'"), 20)
    assert C.esperar(lambda: not C.fila(page), 15)
    v1 = int(sql(f"select versao from dfp_demandas where id = '{did}'"))
    page.evaluate("""() => { const f0 = window.fetch.bind(window); window.__f0 = f0; window.fetch = async (u, o) => {
        if (!String(u && u.url ? u.url : u).includes('/rpc/dfp_salvar_demanda')) return f0(u, o);
        const r = await f0(u, o); const txt = await r.text();   // o servidor GRAVOU; a resposta chega pela metade e trava
        const corpo = new ReadableStream({ start(c) { c.enqueue(new TextEncoder().encode(txt.slice(0, Math.floor(txt.length / 2)))); } });
        return new Response(corpo, { status: 200, headers: { 'Content-Type': 'application/json' } }); }; }""")
    page.fill('#fvIrregularidades', 'Texto gravado no servidor com a resposta pela metade')
    t0 = time.time()
    page.click('#btnSalvarRascunho')
    assert C.esperar(lambda: (C.ficha_local(page, 'Resposta Pela Metade Ltda') or {}).get('_envioIncerto'), 15), \
        'B7: resposta pela metade sem tempo-limite — a gravação ficou presa'
    dt = time.time() - t0
    assert sql(f"select versao || '|' || (payload->>'irregularidades') from dfp_demandas where id = '{did}'") == f'{v1 + 1}|Texto gravado no servidor com a resposta pela metade'
    ok(f'B7: resposta que chega pela metade e trava — o tempo-limite cobre o corpo ({dt:.1f} s) e a gravação fica anotada como "talvez gravada"')
    page.evaluate("() => { window.fetch = window.__f0; document.querySelectorAll('#toastContainer > div').forEach((t) => t.remove()); }")
    C.disparar_sync(page)
    assert C.esperar(lambda: not C.fila(page), 20), C.fila(page)
    d = C.ficha_local(page, 'Resposta Pela Metade Ltda')
    assert not d.get('_conflito') and not d.get('_envioIncerto') and d.get('_versao') == v1 + 1, d
    assert not any('outro aparelho' in t for t in C.toasts(page)), C.toasts(page)
    assert sql(f"select versao from dfp_demandas where id = '{did}'") == str(v1 + 1)
    ok('B7: depois, o app relê a versão do servidor, reconhece a gravação DELE e não acusa "alterada em outro aparelho" (nada regravado)')
    ctx.close()


def gravado_mas_abortado(b, s):
    """revisão de segurança B7: a gravação é abortada (tempo esgotado) DEPOIS de o servidor gravar; o fiscal continua editando — o
    reenvio, com a versão antiga, voltava como falso "alterada em outro aparelho" e a edição ficava presa em conflito"""
    ctx = C.contexto(b, 412, 915)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    C.nova_ficha(page, 'Gravada Mas Abortada Ltda', C.CNPJ_OK)
    did = C.esperar(lambda: sql("select id from dfp_demandas where razao_social = 'Gravada Mas Abortada Ltda'"), 20)
    assert C.esperar(lambda: not C.fila(page), 15)
    v1 = int(sql(f"select versao from dfp_demandas where id = '{did}'"))
    page.evaluate("""() => { const f0 = window.fetch.bind(window); window.__f0 = f0; window.fetch = async (u, o) => {
        if (!String(u && u.url ? u.url : u).includes('/rpc/dfp_salvar_demanda')) return f0(u, o);
        await f0(u, o);   // o servidor GRAVOU…
        throw new DOMException('Tempo esgotado: o servidor não respondeu', 'TimeoutError'); }; }""")   # …e a resposta se perdeu
    page.fill('#fvIrregularidades', 'Primeira edição: gravada no servidor, resposta perdida')
    page.click('#btnSalvarRascunho')
    assert C.esperar(lambda: sql(f"select versao from dfp_demandas where id = '{did}'") == str(v1 + 1), 10)   # o servidor gravou
    page.wait_for_timeout(1500)
    page.evaluate("() => { window.fetch = window.__f0; document.querySelectorAll('#toastContainer > div').forEach((t) => t.remove()); }")
    page.fill('#fvIrregularidades', 'Segunda edição, feita depois da resposta perdida')
    page.click('#btnSalvarRascunho')
    r = C.esperar(lambda: sql(f"select versao || '|' || (payload->>'irregularidades') from dfp_demandas where id = '{did}' and payload->>'irregularidades' like 'Segunda%'"), 15)
    d = C.ficha_local(page, 'Gravada Mas Abortada Ltda')
    assert r == f'{v1 + 2}|Segunda edição, feita depois da resposta perdida', ('B7: falso conflito com a própria gravação abortada', r, d and d.get('_conflito'), C.toasts(page))
    assert C.esperar(lambda: not C.fila(page), 10) and not (C.ficha_local(page, 'Gravada Mas Abortada Ltda') or {}).get('_conflito')
    assert not any('outro aparelho' in t for t in C.toasts(page)), C.toasts(page)
    ok('B7: gravação abortada que o servidor gravou + nova edição — sem falso "alterada em outro aparelho": a edição nova é gravada sobre a versão do próprio aparelho')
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
    C.nova_ficha(page, 'Duplo Toque Ltda', C.CNPJ_OK, irreg=SEM_IRREG)   # sem irregularidade: o despacho não pergunta pela emissão
    page.wait_for_timeout(1500)
    antes = int(sql("select count(*) from storage.objects where name like '%/despachos/%'"))
    C.criar_senha_assinatura('u_fiscal')
    # toque duplo de verdade: o 2º toque chega ~120 ms depois do 1º (dois envios no MESMO milissegundo cairiam no mesmo caminho do
    # arquivo e o 2º seria recusado pelo armazenamento — o teste não provaria nada). v2.14.2: abre UMA tela de assinatura
    page.evaluate("() => { const f = document.getElementById('formFichaVistoria'); f.requestSubmit(); setTimeout(() => f.requestSubmit(), 120); }")
    C.assinar_relatorio(page, 'u_fiscal')
    page.wait_for_timeout(6000)
    depois = int(sql("select count(*) from storage.objects where name like '%/despachos/%'"))
    assert depois - antes == 1, ('ERR-5: toque duplo em "Gerar despacho" gravou mais de um despacho', antes, depois)
    page.evaluate("() => document.getElementById('formFichaVistoria').requestSubmit()")
    page.wait_for_timeout(5000)
    assert not page.is_visible('#dlgAssinarRelatorio'), 'assinada: gerar de novo só baixa o relatório registrado'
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


# ------------------------------------------------------------------------------------------------------------------- uso em campo (2.14.1)
def _hoje(delta=0):
    return (date.fromisoformat(sql("select to_char(now() at time zone 'America/Sao_Paulo', 'YYYY-MM-DD')")) + timedelta(days=delta)).isoformat()


def semear_demanda(id_, fiscal, razao, status='Cadastrada', validacao='Pendente', coord='Licenciamento', ficha='', **extra):
    """demanda semeada direto no banco (superusuário, sem RLS), como se viesse da chefia ou de outro aparelho"""
    hoje = _hoje()
    payload = {'id': id_, 'status': status, 'prioridade': 'Normal', 'fiscalId': fiscal, 'coord': coord, 'obsCoord': '', 'dataCriacao': hoje, 'data': hoje,
               'horario': '10:30', 'canal': 'Fisc. de Ofício', 'tipoAcao': '1ª Diligência', 'referencia': '', 'razaoSocial': razao,
               'endereco': 'Rua Fictícia da Semente, 1', 'bairro': 'Centro', 'cnpj': '', 'irregularidades': 'Mesas no passeio', 'relatorio': '',
               'fotos': [], 'docsFiscais': [], 'validacaoStatus': validacao, 'numeroFicha': ficha}
    payload.update(extra)
    # v2.14.2: o banco só aceita "Validada" com o relatório assinado nas fichas da vigência da assinatura (regra 7 da migração
    # 20261216000100, também no INSERT). A semente "Validada" é uma ficha ANTIGA: entra pendente, passa a ter sido concluída antes
    # da vigência (sem os gatilhos, que mantêm a data de conclusão numa atualização) e só então é validada
    validada_antiga = validacao == 'Validada'
    inicial = 'Pendente' if validada_antiga else validacao
    novo = sql(f"""insert into dfp_demandas (id, tenant_id, numero_ficha, status, fiscal_id, coordenacao, razao_social, bairro, cnpj, validacao_status, payload, criado_por)
            values ('{id_}', 'niteroi-rj', '{ficha}', '{status}', '{fiscal}', '{coord}', $r${razao}$r$, $b${payload['bairro']}$b$, '', '{inicial}',
                    $j${json.dumps({**payload, 'validacaoStatus': inicial}, ensure_ascii=False)}$j$::jsonb, 'u_coord') on conflict (id) do nothing returning id""")
    if validada_antiga and novo:
        sql(f"set session_replication_role = replica; update dfp_demandas set concluida_em = now() - interval '30 days' where id = '{id_}'")
        sql(f"""update dfp_demandas set validacao_status = 'Validada', payload = payload || '{{"validacaoStatus": "Validada"}}'::jsonb where id = '{id_}'""")


def liberar_talao(uid):
    """a suíte entra com o mesmo fiscal em muitos "aparelhos" (contextos) e cada entrada reserva uma faixa do talão por tipo; o banco
    limita a 6 faixas por tipo a cada 24 h. Antes de emitir num aparelho novo, as faixas dos aparelhos ANTERIORES (já fechados) são
    inutilizadas — o mesmo que a chefia faz com aparelho trocado ou perdido (faixa inutilizada não conta no limite)"""
    sql(f"update dfp_numeracao_reservas set inutilizada_em = now() where servidor_id = '{uid}' and inutilizada_em is null")


def _capturas():
    pasta = os.environ.get('DFP_LAYOUT_CAPTURAS') or os.path.join(C.R.RAIZ, 'build', 'capturas-uso-campo')
    os.makedirs(pasta, exist_ok=True)
    return pasta


def icones(ctx):
    """os ícones de verdade (o arnês troca o Lucide por um vazio): botão só com ícone tem o tamanho real e a captura fica fiel"""
    arq = os.path.join(C.R.APP, 'vendor', 'lucide-dfp.js')
    ctx.route('**/vendor/lucide-dfp.js', lambda r: r.fulfill(status=200, content_type='application/javascript', path=arq))


def _despachos():
    return int(sql("select count(*) from storage.objects where name like '%/despachos/%'"))


AJUDA_DO_TIPO = {'TERMO DE ORIENTAÇÃO': ('#edBoxInformativo', 'Preventivo'), 'NOTIFICAÇÃO': ('#edBoxInformativo', 'Só informa'),
                 'INTIMAÇÃO': ('#edBoxIntimacao', 'Ordem de fazer'), 'AUTO DE INFRAÇÃO': ('#edBoxAuto', 'Punitivo')}


def emissao_na_secao6(b, s):
    """"não aparece a opção de gerar Auto / Intimação / Notificação": na seção 6 a emissão é a ação principal (um botão por tipo,
    ≥ 44 px, abrindo o MESMO modal já no tipo); o registro de papel fica abaixo, recolhido; a pílula da barra leva aos botões"""
    ctx = C.contexto(b, 360, 740)
    icones(ctx)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    C.nova_ficha(page, 'Padaria Fictícia da Seção Seis Ltda', C.CNPJ_OK)
    page.evaluate("() => document.getElementById('sec-medidas').scrollIntoView({ block: 'start' })")
    page.wait_for_timeout(300)
    page.evaluate("() => document.querySelectorAll('#toastContainer > div').forEach((t) => t.remove())")
    page.screenshot(path=os.path.join(_capturas(), 'secao6_emitir_360x740.png'))
    tipos = page.evaluate("""() => [...document.querySelectorAll('#fvEmitirBox [data-emitir-tipo]')].map((b) => { const r = b.getBoundingClientRect();
        return [b.dataset.emitirTipo, b.textContent.replace(/\\s+/g, ' ').trim(), Math.round(r.width), Math.round(r.height), !!b.offsetParent]; })""")
    assert [t[0] for t in tipos] == list(AJUDA_DO_TIPO), tipos
    assert [t[1] for t in tipos] == ['Termo de Orientação', 'Notificação', 'Intimação', 'Auto de Infração'], tipos
    assert all(t[2] >= 44 and t[3] >= 44 and t[4] for t in tipos), ('os quatro botões à vista, com alvo ≥ 44 px', tipos)
    assert 'Emitir documento oficial pelo app (sai com número do talão)' in page.inner_text('#fvEmitirBox')
    assert page.get_attribute('#btnEmitirDocFicha', 'data-emitir-tipo') == 'INTIMAÇÃO'   # o id de sempre continua (testes e roteiros)
    # o registro de papel fica ABAIXO, recolhido, com o rótulo que diz para que serve
    assert page.eval_on_selector('#fvDocsPapel', 'e => e.open') is False and not page.is_visible('#fvIntimadoNum') and not page.is_visible('#fvNotificado')
    assert 'Lavrei o documento em papel (só registrar o número)' in page.inner_text('#fvDocsPapel summary')
    assert page.evaluate("() => document.getElementById('fvEmitirBox').getBoundingClientRect().bottom <= document.getElementById('fvDocsPapel').getBoundingClientRect().top")
    ok('seção 6: "Emitir documento oficial pelo app" com os 4 tipos (Termo, Notificação, Intimação, Auto) em botões ≥ 44 px; '
       'o registro de papel fica abaixo, recolhido em "Lavrei o documento em papel (só registrar o número)"')
    for tipo, (caixa, ajuda) in AJUDA_DO_TIPO.items():
        page.click(f'#fvEmitirBox [data-emitir-tipo="{tipo}"]')
        page.wait_for_selector('#modalEmitirDoc:not(.hidden)')
        assert page.input_value('#edTipo') == tipo, (tipo, page.input_value('#edTipo'))
        assert page.is_visible(caixa) and ajuda in page.inner_text('#edTipoAjuda'), (tipo, page.inner_text('#edTipoAjuda'))
        assert page.input_value('#edRazao') == 'Padaria Fictícia da Seção Seis Ltda'
        page.click('#btnFecharEmitirDoc')
    ok('cada botão abre o MESMO modal de emissão já no tipo escolhido (campos do tipo e ajuda trocados, dados da ficha preenchidos)')
    # papel: o quadro abre, marca e numera como antes; o que está registrado aparece fora do quadro recolhido
    page.click('#fvDocsPapel summary')
    page.check('#fvNotificado')
    page.fill('#fvNotificadoNum', 'NP-55/2026')
    page.click('#fvDocsPapel summary')
    assert page.is_visible('#fvMedidasResumo') and 'Notificação nº NP-55/2026' in page.inner_text('#fvMedidasResumo')
    assert page.is_visible('#btnEmitirDocFicha'), 'número de papel sem foto não esconde a emissão (como antes)'
    page.click('#fvDocsPapel summary')
    page.uncheck('#fvNotificado')
    page.fill('#fvNotificadoNum', '')
    ok('papel: marcar e numerar continua igual, dentro do quadro; o que foi registrado fica à vista com o quadro recolhido')
    # pílula da barra: leva aos 4 botões (abre a seção 6 se estiver recolhida), sem abrir o modal direto
    page.click('#sec-medidas')   # recolhe a seção 6
    page.wait_for_timeout(200)
    assert not page.is_visible('#fvEmitirBox')
    page.evaluate("() => window.scrollTo(0, 0)")
    assert page.inner_text('#btnAtalhoEmitir').strip() == 'Emitir Auto / Intimação / Notificação'
    page.click('#btnAtalhoEmitir')
    page.wait_for_timeout(1200)
    assert not page.is_visible('#modalEmitirDoc') and page.is_visible('#fvEmitirBox')
    assert page.evaluate("() => { const r = document.getElementById('fvEmitirBox').getBoundingClientRect(); return r.top >= 0 && r.bottom <= innerHeight; }")
    assert page.evaluate("() => document.activeElement && document.activeElement.dataset.emitirTipo") == 'TERMO DE ORIENTAÇÃO'
    # de qualquer ponto da ficha: lá embaixo, a barra de pílulas continua presa no alto e a pílula, tocável
    page.evaluate("() => document.getElementById('sec-finalizar').scrollIntoView({ block: 'end' })")
    page.wait_for_timeout(300)
    assert page.evaluate("""() => { const b = document.getElementById('btnAtalhoEmitir'); const r = b.getBoundingClientRect();
        const e = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2); return r.top >= 0 && r.height >= 44 && (e === b || b.contains(e)); }""")
    page.click('#btnAtalhoEmitir')
    page.wait_for_timeout(1200)
    assert page.evaluate("() => { const r = document.getElementById('fvEmitirBox').getBoundingClientRect(); return r.top >= 0 && r.bottom <= innerHeight; }")
    ok('pílula "Emitir Auto / Intimação / Notificação": de qualquer ponto da ficha leva aos 4 botões (abre a seção 6 recolhida), sem abrir o modal direto')
    ctx.close()


def pergunta_no_despacho(b, s):
    """"Gerar Despacho" numa ficha com irregularidade e SEM documento pergunta antes (4 tipos + "Não, só gerar o despacho"); não
    bloqueia; não pergunta com documento emitido, com papel registrado, sem irregularidade nem com a ficha só para leitura"""
    semear_demanda('d_ro_pergunta', 'u_fiscal', 'Ficha Fictícia Validada Ltda', status='Concluída', validacao='Validada', ficha='F-RO-9',
                   irregularidades='Mesas e cadeiras no passeio sem autorização')
    liberar_talao('u_fiscal')
    ctx = C.contexto(b, 360, 740)
    icones(ctx)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    C.criar_senha_assinatura('u_fiscal')

    def gerar(perguntou):
        """toca em Gerar Despacho; perguntou=True: a pergunta tem de aparecer (e nada é gerado ainda)"""
        n0 = _despachos()
        page.evaluate("() => { const b = document.getElementById('btnGerarDespacho'); b.scrollIntoView({ block: 'center' }); }")
        page.click('#btnGerarDespacho')
        if perguntou:
            page.wait_for_selector('#dlgEmitirAntesDespacho[open]', timeout=5000)
            page.wait_for_timeout(600)   # o 2º toque de um toque duplo é ignorado nos primeiros instantes
            assert _despachos() == n0, 'a pergunta vem ANTES: nenhum despacho gerado ainda'
            return n0
        C.assinar_relatorio(page, 'u_fiscal')   # v2.14.2: sem pergunta, vai direto para a tela de assinatura
        assert C.esperar(lambda: _despachos() == n0 + 1, 25), 'sem pergunta, o despacho tem de sair direto'
        assert not page.is_visible('#dlgEmitirAntesDespacho')
        return n0

    C.nova_ficha(page, 'Lanchonete Fictícia Sem Documento Ltda', C.CNPJ_OK)   # irregularidade: mesas no passeio
    gerar(True)
    txt = page.inner_text('#dlgEmitirAntesDespacho')
    assert 'Foi constatada irregularidade. Emitir documento agora?' in txt and 'Não, só assinar e gerar o relatório' in txt, txt
    assert all(t in txt for t in ('Termo de Orientação', 'Notificação', 'Intimação', 'Auto de Infração')), txt
    alturas = page.eval_on_selector_all('#dlgEmitirAntesDespacho button', 'els => els.map((e) => Math.min(e.getBoundingClientRect().width, e.getBoundingClientRect().height))')
    assert min(alturas) >= 44, alturas
    page.evaluate("() => document.querySelectorAll('#toastContainer > div').forEach((t) => t.remove())")
    page.screenshot(path=os.path.join(_capturas(), 'pergunta_despacho_360x740.png'))
    page.click('#dlgEmitirAntesDespacho [data-emitir-tipo="AUTO DE INFRAÇÃO"]')
    page.wait_for_selector('#modalEmitirDoc:not(.hidden)')
    assert page.input_value('#edTipo') == 'AUTO DE INFRAÇÃO' and page.is_visible('#edBoxAuto') and not page.is_visible('#dlgEmitirAntesDespacho')
    page.click('#btnFecharEmitirDoc')
    ok('"Gerar Despacho" com irregularidade e sem documento: pergunta "Foi constatada irregularidade. Emitir documento agora?" com os 4 tipos; '
       'o tipo escolhido abre a emissão nele')
    n0 = gerar(True)
    page.click('#btnSoGerarDespacho')
    C.assinar_relatorio(page, 'u_fiscal')
    assert C.esperar(lambda: _despachos() == n0 + 1, 25), 'não bloqueia: "Não, só assinar e gerar o relatório" gera o relatório'
    page.wait_for_timeout(800)
    n1 = _despachos()
    page.click('#btnGerarDespacho')
    page.wait_for_timeout(1500)
    assert not page.is_visible('#dlgEmitirAntesDespacho'), 'já respondido nesta ficha: não pergunta de novo'
    assert _despachos() >= n1
    ok('não bloqueia: "Não, só gerar o despacho" gera o despacho; já respondido, a ficha não pergunta de novo')
    # documento emitido pelo app (o Termo nem marca as caixas da seção 6) → não pergunta
    C.nova_ficha(page, 'Banca Fictícia Com Termo Ltda', C.CNPJ_OK)
    page.click('#fvEmitirBox [data-emitir-tipo="TERMO DE ORIENTAÇÃO"]')
    page.wait_for_selector('#modalEmitirDoc:not(.hidden)')
    page.fill('#edCnpj', C.CNPJ_OK)
    page.fill('#edTextoInformativo', 'Orientado a retirar a banca do passeio até o fim do dia.')
    page.click('#btnEdGerarPdf')
    try:
        page.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=20000)
    except Exception:
        print('DIAG', page.inner_text('#edStatusBadge'), '|', page.inner_text('#edValidationAlert') if page.is_visible('#edValidationAlert') else '-', '|', C.toasts(page), flush=True)
        page.screenshot(path=os.path.join(_capturas(), 'diag_termo.png'), full_page=True)
        raise
    page.click('#btnVerPdfFechar')
    page.click('#btnFecharEmitirDoc')
    gerar(False)
    # documento de papel registrado (número digitado, sem foto) → não pergunta
    C.nova_ficha(page, 'Quitanda Fictícia Com Papel Ltda', C.CNPJ_OK)
    page.click('#fvDocsPapel summary')
    page.check('#fvIntimado')
    page.fill('#fvIntimadoNum', '123/2026')
    gerar(False)
    # sem irregularidade ("Regular / Sem irregularidades") → não pergunta
    C.nova_ficha(page, 'Loja Fictícia Regular Ltda', C.CNPJ_OK, irreg=SEM_IRREG)
    gerar(False)
    ok('não pergunta com documento emitido pelo app (Termo), com documento de papel registrado nem sem irregularidade — o despacho sai direto')
    # ficha só para leitura (validada pela chefia) → não pergunta; o despacho é baixado
    C.ir_aba(page, 'minhas-demandas')
    page.wait_for_selector('[data-start-ficha="d_ro_pergunta"]', timeout=15000)
    page.click('[data-start-ficha="d_ro_pergunta"]')
    page.wait_for_selector('#view-ficha:not(.hidden)')
    assert page.is_visible('#fichaSomenteLeituraBanner') and not page.is_visible('#fvEmitirBox')
    with page.expect_download(timeout=30000) as dl:
        page.evaluate("() => document.getElementById('btnGerarDespacho').scrollIntoView({ block: 'center' })")
        page.click('#btnGerarDespacho')
        C.assinar_relatorio(page, 'u_fiscal')   # v2.14.2: a ficha antiga validada e nunca assinada pode ser assinada
    assert dl.value.suggested_filename.startswith('Relatorio_assinado_') and not page.is_visible('#dlgEmitirAntesDespacho')
    ok('ficha só para leitura (validada): não pergunta — vai direto para a assinatura e o relatório assinado é baixado')
    ctx.close()


def cartao_abre_ficha(b, s):
    """"ao clicar em qualquer parte da ficha da demanda ela deveria abrir": o cartão inteiro abre a ficha (fiscal e chefia), menos os
    botões de dentro (Criar Retorno); teclado (Enter/Espaço) e arrasto (não abre)"""
    semear_demanda('d_cartao_1', 'u_fiscal', 'Sorveteria Fictícia do Cartão Ltda')
    semear_demanda('d_cartao_2', 'u_fiscal', 'Oficina Fictícia do Teclado Ltda', status='Em atendimento')
    semear_demanda('d_cartao_ret', 'u_fiscal', 'Ferragem Fictícia do Retorno Ltda', status='Concluída', intimado=True, intimadoNum='INT-777/2026')
    semear_demanda('d_cartao_3', 'u_fiscal', 'Banca Fictícia do Botão Ltda')
    ctx = C.contexto(b, 360, 740)
    icones(ctx)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    C.ir_aba(page, 'minhas-demandas')
    cartao = '#minhasDemandasLista [data-cartao-ficha="d_cartao_1"]'
    page.wait_for_selector(cartao, timeout=15000)
    a = page.evaluate(f"""() => {{ const c = document.querySelector('{cartao}');
        return [c.getAttribute('role'), c.getAttribute('tabindex'), c.getAttribute('aria-label'), getComputedStyle(c).cursor]; }}""")
    assert a[0] == 'link' and a[1] == '0' and a[2].startswith('Abrir ficha: Sorveteria Fictícia do Cartão Ltda') and a[3] == 'pointer', a
    page.evaluate(f"() => document.querySelector('{cartao}').scrollIntoView({{ block: 'center' }})")
    page.wait_for_timeout(300)
    page.evaluate("() => document.querySelectorAll('#toastContainer > div').forEach((t) => t.remove())")
    page.screenshot(path=os.path.join(_capturas(), 'lista_demandas_360x740.png'))
    # arrasto (mouse/caneta) sobre o cartão: não abre
    r = page.eval_on_selector(cartao, 'e => { const q = e.getBoundingClientRect(); return [q.left + 40, q.top + 50]; }')
    page.mouse.move(r[0], r[1])
    page.mouse.down()
    page.mouse.move(r[0] + 5, r[1] + 70, steps=8)
    page.mouse.up()
    page.wait_for_timeout(600)
    assert page.is_visible('#view-minhas-demandas') and not page.is_visible('#view-ficha'), 'arrasto sobre o cartão não pode abrir a ficha'
    # toque no corpo do cartão (no endereço, longe do botão): abre a ficha. Reconferência N4: o toque SÓ ABRE — a situação continua
    # "Cadastrada" e nada é gravado (um toque acidental ao rolar a lista não inicia a vistoria)
    salvar0 = len([c for c in C.chamadas() if c.get('rpc') == 'dfp_salvar_demanda'])
    page.click(f'{cartao} p')
    page.wait_for_selector('#view-ficha:not(.hidden)', timeout=8000)
    assert page.input_value('#fvRazaoSocial') == 'Sorveteria Fictícia do Cartão Ltda'
    page.wait_for_timeout(2500)
    st = (C.ficha_local(page, 'Sorveteria Fictícia do Cartão Ltda') or {}).get('status')
    assert st == 'Cadastrada', ('N4: tocar no cartão mudou a situação (sem nenhuma ação de trabalho)', st)
    assert sql("select status from dfp_demandas where id = 'd_cartao_1'") == 'Cadastrada'
    assert len([c for c in C.chamadas() if c.get('rpc') == 'dfp_salvar_demanda']) == salvar0, 'N4: abrir a ficha gravou no servidor'
    ok('Minhas Demandas: toque em qualquer parte do cartão abre a ficha; a situação continua "Cadastrada" e nada é gravado (N4); '
       'arrasto sobre o cartão não abre')
    # a primeira ação de trabalho (digitar) passa a "Em atendimento" e grava
    page.fill('#fvIrregularidades', 'Primeira anotação da vistoria')
    assert C.esperar(lambda: sql("select status from dfp_demandas where id = 'd_cartao_1'") == 'Em atendimento', 15)
    assert (C.ficha_local(page, 'Sorveteria Fictícia do Cartão Ltda') or {}).get('status') == 'Em atendimento'
    ok('N4: a primeira ação de trabalho na ficha (digitar) a passa para "Em atendimento" e grava')
    # teclado: o cartão é focável e abre com Enter e com Espaço
    for tecla, (id_, razao) in (('Enter', ('d_cartao_2', 'Oficina Fictícia do Teclado Ltda')), ('Space', ('d_cartao_1', 'Sorveteria Fictícia do Cartão Ltda'))):
        C.ir_aba(page, 'minhas-demandas')
        sel = f'#minhasDemandasLista [data-cartao-ficha="{id_}"]'
        page.wait_for_selector(sel)
        page.focus(sel)
        assert page.evaluate("() => document.activeElement && document.activeElement.dataset.cartaoFicha") == id_
        page.keyboard.press(tecla)
        page.wait_for_selector('#view-ficha:not(.hidden)', timeout=8000)
        assert page.input_value('#fvRazaoSocial') == razao, (tecla, page.input_value('#fvRazaoSocial'))
    ok('teclado: o cartão focado abre a ficha com Enter e com Espaço (aria-label "Abrir ficha: …", cursor de clique)')
    # o botão explícito "Iniciar Vistoria" continua iniciando (Cadastrada → Em atendimento)
    C.ir_aba(page, 'minhas-demandas')
    page.wait_for_selector('#minhasDemandasLista [data-start-ficha="d_cartao_3"]', timeout=20000)
    page.click('#minhasDemandasLista [data-start-ficha="d_cartao_3"]')
    page.wait_for_selector('#view-ficha:not(.hidden)', timeout=8000)
    assert (C.ficha_local(page, 'Banca Fictícia do Botão Ltda') or {}).get('status') == 'Em atendimento'
    assert C.esperar(lambda: sql("select status from dfp_demandas where id = 'd_cartao_3'") == 'Em atendimento', 15)
    ok('N4: o botão "Iniciar Vistoria" continua passando a demanda para "Em atendimento"')
    C.sair(page)
    # chefia (Distribuição): "Criar Retorno" faz só o dele; o corpo do cartão abre a ficha
    C.entrar(page, 'u_coord', goto=False)
    C.ir_aba(page, 'distribuicao')
    if page.is_visible('#pgVerLista'):
        page.click('#pgVerLista')
    cartao = '#distLista [data-cartao-ficha="d_cartao_ret"]'
    page.wait_for_selector(cartao, timeout=15000)
    page.click(f'{cartao} [data-criar-retorno="d_cartao_ret"]')
    page.wait_for_function("() => window.__DFP_ARMAZ__.estado().demandas.some((x) => x.id.startsWith('d_ret_') && x.razaoSocial === 'Ferragem Fictícia do Retorno Ltda')", timeout=10000)
    page.wait_for_timeout(500)
    assert page.is_visible('#view-distribuicao') and not page.is_visible('#view-ficha'), '"Criar Retorno" não pode abrir a ficha'
    page.click(f'{cartao} h4')
    page.wait_for_selector('#view-ficha:not(.hidden)', timeout=8000)
    assert page.input_value('#fvRazaoSocial') == 'Ferragem Fictícia do Retorno Ltda'
    ok('Distribuição (chefia): "Criar Retorno" só cria o retorno (a ficha não abre); toque no corpo do cartão abre a ficha')
    ctx.close()


def layout_celular(b, s):
    """layout do celular nas telas principais de cada papel (360x740 e 390x844): sem sobra horizontal, alvos ≥ 44 px e nenhum botão
    coberto (barra de baixo, cabeçalho, faixas). DFP_LAYOUT_SO_MEDIR=1 só mede (tabela + capturas, sem falhar): usado para o ANTES."""
    import layout_comum as L
    so_medir = os.environ.get('DFP_LAYOUT_SO_MEDIR') == '1'
    pasta = _capturas()
    pref = os.environ.get('DFP_LAYOUT_PREFIXO', 'layout')
    longo = 'Comércio de Alimentos, Bebidas e Conveniência Nome Fantasia Muito Comprido Ltda'
    semear_demanda('d_lay_1', 'u_fiscal', longo, endereco='Avenida Visconde do Rio Branco, 1234, bloco B, loja 05 (fictício)',
                   bairro='Centro', prioridade='Urgente', prazoLimite=_hoje(-2), obsCoord='Levar trena e o talão; contribuinte pediu atendimento à tarde.',
                   referencia='SEI-9999.000123/2026-00')
    semear_demanda('d_lay_2', 'u_fiscal', 'Bar Fictício da Esquina', status='Em atendimento', intimado=True, intimadoNum='INT-0000/2026',
                   prazoLimite=_hoje(1), referencia='Colab 123456')
    semear_demanda('d_lay_3', 'u_fiscal', 'Mercearia Fictícia Concluída', status='Concluída', validacao='Pendente', ficha='F-LAY-3')
    # um documento emitido (lista de Documentos fiscais e Pós-Campo não ficam vazias)
    liberar_talao('u_fiscal')
    ctx = C.contexto(b, 390, 844)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    C.nova_ficha(page, 'Quiosque Fictício do Layout Ltda', C.CNPJ_OK)
    C.abrir_termo(page, C.CNPJ_OK)
    page.click('#btnEdGerarPdf')
    page.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=20000)
    page.click('#btnVerPdfFechar')
    page.click('#btnFecharEmitirDoc')
    ctx.close()

    medidas = []

    def foto(page, nome):
        page.screenshot(path=os.path.join(pasta, f'{pref}_{nome}.png'))

    def tela(page, rotulo, arquivo, escopos=None, sem_rolar=False):   # captura ANTES de medir (a medição rola a página e as faixas)
        foto(page, arquivo)
        medidas.append(L.medir(page, rotulo, escopos, sem_rolar))

    for (w, h) in ((360, 740), (390, 844)):
        tam = f'{w}x{h}'
        ctx = C.contexto(b, w, h)
        icones(ctx)
        page = C.pagina(ctx, s.erros)
        page.goto(C.R.APP_URL + '/index.html')
        page.wait_for_selector('#loginScreen:not(.hidden)', timeout=15000)
        page.wait_for_timeout(600)
        tela(page, 'login', f'login_{tam}', ['#loginScreen'])
        # FISCAL: 1ª tela = Minhas Demandas
        C.entrar(page, 'u_fiscal', goto=False)
        C.ir_aba(page, 'minhas-demandas')
        page.wait_for_selector('#minhasDemandasLista [data-start-ficha="d_lay_1"]', timeout=15000)
        page.wait_for_timeout(500)
        tela(page, 'fiscal: 1ª tela / Minhas Demandas', f'fiscal_minhas_demandas_{tam}')
        page.evaluate("() => window.scrollTo(0, document.body.scrollHeight)")
        page.wait_for_timeout(300)
        foto(page, f'fiscal_minhas_demandas_fim_{tam}')
        # ficha: topo com as pílulas de seção (e as pílulas presas no alto depois de rolar a ficha)
        page.evaluate("() => window.scrollTo(0, 0)")
        page.click('[data-start-ficha="d_lay_1"]')
        page.wait_for_selector('#view-ficha:not(.hidden)')
        page.wait_for_timeout(600)
        page.evaluate("() => window.scrollTo(0, 0)")
        tela(page, 'ficha: topo e pílulas', f'ficha_topo_{tam}', ['header', '#view-ficha > :not(form)', '#mobileBottomNav', '#offlineBanner'])
        page.evaluate("() => document.getElementById('sec-medidas').scrollIntoView({ block: 'center' })")
        page.wait_for_timeout(400)
        # (no celular o cabeçalho rola junto com a página, de propósito: as pílulas ficam presas no alto e a barra de baixo, fixa)
        tela(page, 'ficha: pílulas ao rolar', f'ficha_rolada_{tam}', ['#view-ficha > div.sticky', '#mobileBottomNav'], sem_rolar=True)
        # Documentos fiscais e Pós-Campo
        for aba, rot in (('documentos', 'fiscal: Documentos fiscais'), ('pos-campo', 'fiscal: Pós-Campo')):
            C.ir_aba(page, aba)
            page.wait_for_timeout(1500)
            tela(page, rot, f'{aba}_fiscal_{tam}')
        C.sair(page)
        # COORDENADOR e ADMIN: 1ª tela depois do login (+ Pós-Campo da chefia)
        for uid, papel in (('u_coord', 'coordenador'), ('u_admin', 'admin')):
            C.entrar(page, uid, goto=False)
            page.wait_for_timeout(1200)
            tela(page, f'{papel}: 1ª tela', f'{papel}_inicio_{tam}')
            if uid == 'u_coord':
                C.ir_aba(page, 'pos-campo')
                page.wait_for_timeout(1500)
                tela(page, 'coordenador: Pós-Campo', f'pos-campo_coord_{tam}')
            C.sair(page)
        ctx.close()

    print(L.tabela(medidas), flush=True)
    det = L.detalhes(medidas)
    if det:
        print(det, flush=True)
    with open(os.path.join(pasta, f'{pref}_medidas.json'), 'w', encoding='utf-8') as f:
        json.dump(medidas, f, ensure_ascii=False, indent=1)
    if so_medir:
        return
    ruins = [m for m in medidas if L.problemas(m)]
    assert not ruins, 'layout do celular: ' + det
    ok(f'layout do celular nas telas principais ({len(medidas)} medições em 360x740 e 390x844): nada passa da largura, '
       'todo botão/link com alvo ≥ 44 px e nenhum coberto pela barra de baixo, pelo cabeçalho ou por avisos')


# ------------------------------------------------------------------------------------------------------------------- reconferência (2ª revisão)
def _perder_resposta_da_gravacao(page):
    page.evaluate("""() => { const f0 = window.fetch.bind(window); window.__f0 = f0; window.fetch = async (u, o) => {
        if (!String(u && u.url ? u.url : u).includes('/rpc/dfp_salvar_demanda')) return f0(u, o);
        await f0(u, o);   // o servidor GRAVOU…
        throw new DOMException('Tempo esgotado: o servidor não respondeu', 'TimeoutError'); }; }""")   # …e a resposta se perdeu


def _chefia_troca_coordenacao(did, nova='Publicidade'):
    row = json.loads(sql(f"select json_build_object('p', payload, 'v', versao) from dfp_demandas where id = '{did}'"))
    pl = dict(row['p']); pl['coord'] = nova
    r = C.rpc_como('u_admin', 'dfp_salvar_demanda', {'p_demanda': pl, 'p_versao_esperada': row['v']})
    assert (r.get('data') or {}).get('status') == 'ok', r
    return int(sql(f"select versao from dfp_demandas where id = '{did}'"))


def chefia_muda_coordenacao(b, s):
    """reconferência N2 (MÉDIO): a correção do B7 tratava como "gravação minha" a versão do servidor que só diferia em campos da CHEFIA
    (coordenação, fiscal, situação, validação) e regravava por cima, em silêncio (exp2/e13_assinatura.py). Agora só é "minha" a versão
    EXATAMENTE igual à enviada (a ficha inteira): a gravação do fiscal abortada + a chefia muda a coordenação + nova edição do fiscal =
    conflito visível, e a coordenação da chefia não se perde"""
    ctx = C.contexto(b, 412, 915)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal2')
    C.nova_ficha(page, 'Chefia Muda Coordenacao Ltda', C.CNPJ_OK)
    did = C.esperar(lambda: sql("select id from dfp_demandas where razao_social = 'Chefia Muda Coordenacao Ltda'"), 20)
    assert C.esperar(lambda: not C.fila(page), 15)
    v1 = int(sql(f"select versao from dfp_demandas where id = '{did}'"))
    _perder_resposta_da_gravacao(page)
    page.fill('#fvIrregularidades', 'Primeira edição: gravada no servidor, resposta perdida')
    page.click('#btnSalvarRascunho')
    assert C.esperar(lambda: sql(f"select versao from dfp_demandas where id = '{did}'") == str(v1 + 1), 10)
    assert C.esperar(lambda: (C.ficha_local(page, 'Chefia Muda Coordenacao Ltda') or {}).get('_envioIncerto'), 10)
    page.evaluate("() => { window.fetch = window.__f0; document.querySelectorAll('#toastContainer > div').forEach((t) => t.remove()); }")
    v3 = _chefia_troca_coordenacao(did)   # a chefia (outro aparelho) muda SÓ a coordenação, sobre a versão gravada pelo fiscal
    page.fill('#fvIrregularidades', 'Segunda edição do fiscal, depois da troca feita pela chefia')
    page.click('#btnSalvarRascunho')
    assert C.esperar(lambda: (C.ficha_local(page, 'Chefia Muda Coordenacao Ltda') or {}).get('_conflito'), 15), \
        ('N2: a nova edição do fiscal não virou conflito (versão da chefia tratada como gravação do aparelho)',
         sql(f"select versao || '|' || coordenacao || '|' || coalesce(atualizado_por, '') from dfp_demandas where id = '{did}'"))
    r = sql(f"select versao || '|' || coordenacao || '|' || (payload->>'coord') || '|' || coalesce(atualizado_por, '') || '|' || (payload->>'irregularidades') from dfp_demandas where id = '{did}'")
    assert r == f'{v3}|Publicidade|Publicidade|u_admin|Primeira edição: gravada no servidor, resposta perdida', ('N2: a decisão da chefia foi sobrescrita', r)
    assert C.esperar(lambda: any('outro aparelho' in t for t in C.toasts(page)), 5), C.toasts(page)
    ok('N2: gravação abortada do fiscal + a chefia muda a coordenação + nova edição do fiscal → CONFLITO visível ("alterada em outro '
       'aparelho"); a coordenação da chefia continua no servidor (nada regravado em silêncio)')
    # e o reconhecimento da própria gravação continua valendo quando NADA de outra pessoa mudou (B7): ver gravado_mas_abortado
    txt = _fila_campo(page)
    opcoes = page.eval_on_selector_all('#syncQueueList [data-coord-ficha] option', 'els => els.map((e) => e.value)')
    assert opcoes == ['Publicidade'], ('N3: o seletor do fiscal tem de oferecer só a coordenação atual do servidor', opcoes)
    assert 'definida pela chefia' in txt, txt[:600]
    page.click(f'[data-keep-local="{did}"]')
    r = C.esperar(lambda: sql(f"select versao || '|' || coordenacao || '|' || coalesce(atualizado_por, '') || '|' || (payload->>'irregularidades') from dfp_demandas where id = '{did}' and atualizado_por = 'u_fiscal2' and versao > {v3}"), 15)
    assert r == f'{v3 + 1}|Publicidade|u_fiscal2|Segunda edição do fiscal, depois da troca feita pela chefia', r
    ok('N2/N3: "Manter a minha" grava a edição do fiscal COM a coordenação definida pela chefia (o fiscal não escolhe outra)')
    ctx.close()


def _fila_campo(page):
    page.click('#syncStatusPill')
    page.wait_for_selector('#modalSyncQueue:not(.hidden)')
    page.wait_for_timeout(500)
    return page.inner_text('#modalSyncQueue')


def seletor_coordenacao_fiscal(b, s):
    """reconferência N3: no conflito (ou na recusa de coordenação), o seletor oferecia TODAS as coordenações ao fiscal — ele tirava a
    ficha da visão do próprio coordenador. Agora o fiscal só vê a coordenação atual do servidor; a escolha livre é da chefia"""
    ctx = C.contexto(b, 412, 915)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal2')
    C.nova_ficha(page, 'Seletor Coordenacao Fiscal Ltda', C.CNPJ_OK)
    did = C.esperar(lambda: sql("select id from dfp_demandas where razao_social = 'Seletor Coordenacao Fiscal Ltda'"), 20)
    assert C.esperar(lambda: not C.fila(page), 15)
    ctx.set_offline(True)
    page.fill('#fvIrregularidades', 'Edição sem sinal enquanto a chefia muda a coordenação')
    page.click('#btnSalvarRascunho')
    page.wait_for_timeout(600)
    _chefia_troca_coordenacao(did)
    ctx.set_offline(False)
    C.disparar_sync(page)
    assert C.esperar(lambda: (C.ficha_local(page, 'Seletor Coordenacao Fiscal Ltda') or {}).get('_conflito'), 20)
    _fila_campo(page)
    opcoes = page.eval_on_selector_all('#syncQueueList [data-coord-ficha] option', 'els => els.map((e) => e.value)')
    assert opcoes == ['Publicidade'], ('N3: o seletor de coordenação do conflito oferece outras coordenações ao FISCAL', opcoes)
    # mesmo que a tela seja manipulada para outra coordenação, o app grava com a do servidor
    page.evaluate("""(id) => { const s = [...document.querySelectorAll('[data-coord-ficha]')].find((x) => x.getAttribute('data-coord-ficha') === id);
        const o = document.createElement('option'); o.value = 'Licenciamento'; o.textContent = 'Licenciamento'; s.appendChild(o); s.value = 'Licenciamento'; }""", did)
    page.click(f'[data-keep-local="{did}"]')
    r = C.esperar(lambda: sql(f"select coordenacao || '|' || coalesce(atualizado_por, '') from dfp_demandas where id = '{did}' and atualizado_por = 'u_fiscal2'"), 15)
    assert r == 'Publicidade|u_fiscal2', ('N3: o fiscal mudou a coordenação da ficha pelo conflito', r)
    ok('N3: no conflito, o FISCAL só vê a coordenação atual do servidor e "Manter a minha" grava com ela (nem manipulando a tela)')
    ctx.close()


def inclusao_sem_resposta_e_chefia(b, s):
    """reconferência N2 (o mesmo problema na ficha NOVA): o primeiro envio (a inclusão) gravou no servidor e a resposta se perdeu; o
    envio seguinte ia SEM versão nenhuma e regravava por cima do que a chefia tivesse mudado nesse meio-tempo, sem conflito. Agora vai
    com a versão da inclusão (1): se a chefia mexeu, vira conflito visível e a decisão dela fica"""
    ctx = C.contexto(b, 412, 915)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal2')
    # 1) ninguém mexeu: a edição seguinte grava sobre a inclusão do próprio aparelho (sem falso conflito)
    razao = 'Inclusao Sem Resposta Livre Ltda'
    _perder_resposta_da_gravacao(page)
    C.nova_ficha(page, razao, C.CNPJ_OK)
    did = C.esperar(lambda: sql(f"select id from dfp_demandas where razao_social = '{razao}'"), 20)
    assert C.esperar(lambda: (C.ficha_local(page, razao) or {}).get('_envioIncerto'), 10), C.ficha_local(page, razao)
    page.wait_for_timeout(1500)
    page.evaluate("() => { window.fetch = window.__f0; document.querySelectorAll('#toastContainer > div').forEach((t) => t.remove()); }")
    page.fill('#fvIrregularidades', 'Edição depois da inclusão sem resposta, sem ninguém mexer')
    page.click('#btnSalvarRascunho')
    r = C.esperar(lambda: sql(f"select coalesce(atualizado_por, '') || '|' || (payload->>'irregularidades') from dfp_demandas where id = '{did}' "
                              f"and payload->>'irregularidades' like 'Edição depois%'"), 15)
    assert r == 'u_fiscal2|Edição depois da inclusão sem resposta, sem ninguém mexer', r
    assert C.esperar(lambda: not C.fila(page), 10) and not (C.ficha_local(page, razao) or {}).get('_conflito'), C.ficha_local(page, razao)
    # 2) a chefia mexeu
    razao = 'Inclusao Sem Resposta Ltda'
    _perder_resposta_da_gravacao(page)
    C.nova_ficha(page, razao, C.CNPJ_OK)
    did = C.esperar(lambda: sql(f"select id from dfp_demandas where razao_social = '{razao}'"), 20)
    assert C.esperar(lambda: (C.ficha_local(page, razao) or {}).get('_envioIncerto'), 10), C.ficha_local(page, razao)
    page.wait_for_timeout(1500)   # o salvamento automático da digitação também se perde
    page.evaluate("() => { window.fetch = window.__f0; document.querySelectorAll('#toastContainer > div').forEach((t) => t.remove()); }")
    assert '_versao' not in (C.ficha_local(page, razao) or {}), 'a ficha nova não pode ter versão confirmada (a resposta se perdeu)'
    v = _chefia_troca_coordenacao(did)   # outro aparelho (chefia): muda a coordenação da ficha recém-incluída
    page.fill('#fvIrregularidades', 'Edição do fiscal depois da troca feita pela chefia')
    page.click('#btnSalvarRascunho')
    assert C.esperar(lambda: (C.ficha_local(page, razao) or {}).get('_conflito'), 15), \
        ('N2: a edição seguinte à inclusão sem resposta não virou conflito', (C.ficha_local(page, razao) or {}).get('_erroSync'),
         sql(f"select versao || '|' || coordenacao || '|' || coalesce(atualizado_por, '') from dfp_demandas where id = '{did}'"))
    r = sql(f"select versao || '|' || coordenacao || '|' || coalesce(atualizado_por, '') || '|' || (payload->>'irregularidades') from dfp_demandas where id = '{did}'")
    assert r == f'{v}|Publicidade|u_admin|Mesas no passeio sem autorização', ('N2: a decisão da chefia foi sobrescrita', r)
    ok('N2: ficha NOVA com a inclusão sem resposta — sem ninguém mexer, a edição seguinte grava (sem falso conflito); se a chefia muda a '
       'coordenação, a nova edição do fiscal vira conflito visível e nada é regravado por cima da chefia')
    ctx.close()


def coordenacao_recusada_reenvia(b, s):
    """aviso da equipe do banco (B8 novo): o FISCAL que manda outra coordenação numa ficha existente recebe 42501 ("só a chefia … muda a
    coordenação … Mantenha a coordenação "X""). O app não deixa o fiscal escolher coordenação; se a recusa chegar mesmo assim (cópia
    antiga da ficha no aparelho, enviada sem versão), a edição é reenviada UMA vez com a coordenação do servidor e sai da fila — nunca
    fica presa sem explicação"""
    razao = 'Coordenacao Recusada Ltda'
    ctx = C.contexto(b, 412, 915)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal2')
    C.nova_ficha(page, razao, C.CNPJ_OK)
    did = C.esperar(lambda: sql(f"select id from dfp_demandas where razao_social = '{razao}'"), 20)
    assert C.esperar(lambda: not C.fila(page), 15)
    _chefia_troca_coordenacao(did)
    enviados = []

    def sem_versao(rota):   # cópia antiga no aparelho: o envio vai sem versão esperada (não há conferência de conflito)
        corpo = json.loads(rota.request.post_data or '{}')
        corpo.setdefault('args', {})['p_versao_esperada'] = None
        enviados.append((corpo['args'].get('p_demanda') or {}).get('coord'))
        rota.continue_(post_data=json.dumps(corpo))
    page.route('**/rpc/dfp_salvar_demanda', sem_versao)
    page.evaluate("() => document.querySelectorAll('#toastContainer > div').forEach((t) => t.remove())")
    page.fill('#fvIrregularidades', 'Edição do fiscal com a cópia antiga da ficha')
    page.click('#btnSalvarRascunho')
    r = C.esperar(lambda: sql(f"select coordenacao || '|' || coalesce(atualizado_por, '') || '|' || (payload->>'irregularidades') from dfp_demandas "
                              f"where id = '{did}' and atualizado_por = 'u_fiscal2' and payload->>'irregularidades' like 'Edição do fiscal%'"), 15)
    assert r == 'Publicidade|u_fiscal2|Edição do fiscal com a cópia antiga da ficha', \
        ('a recusa de coordenação (42501) deixou a edição do fiscal parada', r, (C.ficha_local(page, razao) or {}).get('_erroSync'), enviados)
    assert C.esperar(lambda: not C.fila(page), 10), C.fila(page)
    assert not (C.ficha_local(page, razao) or {}).get('_erroSync')
    assert enviados[:1] != ['Publicidade'] and 'Publicidade' in enviados, enviados   # 1º envio recusado; o reenvio, com a do servidor
    assert any('definida pela chefia' in t for t in C.toasts(page)), C.toasts(page)
    page.unroute('**/rpc/dfp_salvar_demanda')
    ok('aviso do banco (B8 novo): a recusa "só a chefia muda a coordenação" chega ao fiscal → o app reenvia UMA vez com a coordenação '
       'do servidor (aviso na tela) e a ficha sai da fila; a coordenação da chefia fica')
    ctx.close()


def referencia_sem_caracteres_de_controle(b, s):
    """aviso da equipe do banco (N1): número da ficha e referência vão para listas, PDF e a mensagem do despacho — o banco recusa
    caractere de controle ou de direção do texto (U+202E inverte o que vem depois). O app grava a referência numa linha só, sem esses
    caracteres (colada de outro sistema, por exemplo), em vez de deixar a ficha recusada na fila"""
    razao = 'Referencia Colada Ltda'
    ctx = C.contexto(b, 412, 915)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal2')
    C.nova_ficha(page, razao, C.CNPJ_OK, salvar=False)
    page.fill('#fvReferencia', 'SEI 9900.000123/2026\u202e-42\u200f')
    page.click('#btnSalvarRascunho')
    r = C.esperar(lambda: sql(f"select coalesce(referencia_sei, '') || '|' || coalesce(payload->>'referencia', '') from dfp_demandas where razao_social = '{razao}'"), 20)
    assert r == 'SEI 9900.000123/2026 -42|SEI 9900.000123/2026 -42', \
        ('a referência com caractere de direção do texto não foi gravada limpa', r, (C.ficha_local(page, razao) or {}).get('_erroSync'))
    assert C.esperar(lambda: not C.fila(page), 10), C.fila(page)
    ok('N1 (aviso do banco): referência colada com caractere de direção do texto (U+202E) é gravada numa linha só, sem ele — a ficha não '
       'fica recusada na fila')
    ctx.close()


def emissao_sem_resposta_marcada(b, s):
    """aval 3.2: emissão com o servidor SEM RESPOSTA nenhuma — o PDF abre como "Emitido (fila)" depois do tempo-limite da chamada (em
    produção ~15 s se só o registro não responde, ~60 s se o envio do PDF trava, pior caso > 90 s). Enquanto o servidor não confirmar,
    a tela avisa para não entregar e o PDF que sai do visualizador leva a faixa "AGUARDANDO CONFIRMAÇÃO DO SERVIDOR — NÃO ENTREGAR";
    o PDF oficial (o da fila segura, registrado depois) não tem a marca"""
    liberar_talao('u_fiscal2')
    ctx = C.contexto(b, 412, 915, jspdf_real=True, tempo_limite={'padrao': 4000})   # produção: 15 s
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal2')
    C.nova_ficha(page, 'Sem Resposta Marcada Ltda', C.CNPJ_OK)
    page.wait_for_timeout(1000)
    C.abrir_termo(page, C.CNPJ_OK)
    presos = []
    preso = lambda r: presos.append(r)   # noqa: E731 — o registro do ato nunca responde
    ctx.route('**/rpc/dfp_emitir_documento', preso)
    page.click('#btnEdGerarPdf')
    page.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=25000)
    page.wait_for_function("() => /Emitido \\(fila\\)/.test(document.getElementById('edStatusBadge').textContent)", timeout=5000)
    numero = page.input_value('#edNumero')
    assert page.is_visible('#verPdfPendente') and 'AGUARDANDO CONFIRMAÇÃO DO SERVIDOR' in page.inner_text('#verPdfPendente'), \
        'aval 3.2: o visualizador tem de avisar que o ato aguarda a confirmação do servidor (não entregar)'
    with page.expect_download() as dl:
        page.click('#btnVerPdfSalvar')
    nome = dl.value.suggested_filename
    with open(dl.value.path(), 'rb') as f:
        txt = texto_do_pdf(f.read())
    assert 'AGUARDANDO-CONFIRMACAO' in nome and 'AGUARDANDO CONFIRMAÇÃO DO SERVIDOR' in txt and 'NÃO ENTREGAR' in txt and numero in txt, (nome, txt[:300])
    page.click('#btnVerPdfFechar')
    assert page.is_visible('#edAvisoPendente') and 'não entregue' in page.inner_text('#edAvisoPendente')
    ok(f'aval 3.2: sem resposta do servidor, {numero} abre como "Emitido (fila)" com o aviso "não entregar" na tela e no visualizador; '
       f'o PDF baixado sai marcado "AGUARDANDO CONFIRMAÇÃO DO SERVIDOR — NÃO ENTREGAR" ({nome})')
    ctx.unroute('**/rpc/dfp_emitir_documento', preso)
    C.disparar_sync(page)
    assert C.esperar(lambda: sql(f"select count(*) from dfp_documentos where numero_doc = '{numero}'") == '1', 30)
    assert C.esperar(lambda: not page.is_visible('#edAvisoPendente'), 15), 'confirmado pelo servidor: o aviso sai'
    caminho = sql(f"select pdf_path from dfp_documentos where numero_doc = '{numero}'")
    import base64
    import urllib.request
    r = json.loads(urllib.request.urlopen(urllib.request.Request(C.R.PONTE_URL + '/storage/download', method='POST',
                   data=json.dumps({'bucket': 'dfp-documentos', 'path': caminho, 'sub': C.auth_uid('u_fiscal2')}).encode())).read())
    oficial = texto_do_pdf(base64.b64decode(r['conteudo']))
    assert numero in oficial and 'AGUARDANDO CONFIRMA' not in oficial and 'NÃO ENTREGAR' not in oficial, oficial[:300]
    ok('aval 3.2: confirmado pelo servidor, o aviso some; o PDF OFICIAL registrado (o da fila segura) não tem a marca')
    page.click('#btnFecharEmitirDoc')
    ctx.close()


def download_por_inatividade(b, s):
    """reconferência N7: o tempo-limite ia até o fim do corpo também nos DOWNLOADS — PDF/foto grande em rede lenta falhava aos 60 s mesmo
    chegando. Agora o download de arquivo tem limite por INATIVIDADE (sem bytes novos por N s); a API (JSON) continua com o limite
    do corpo inteiro (B7: resposta_pela_metade)"""
    caminho = 'niteroi-rj/2026/NOT-2026-0981_d_download_lento.pdf'
    sql("""set session_replication_role = replica;
      insert into dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome,
                                  razao_social, cnpj, endereco, data_fato, emitido_em, prazo_dias, payload, assinatura_meio, entrega_situacao,
                                  ciencia_em, prazo_inicio, prazo_vencimento, demanda_id, pdf_path, hash_pdf_sha256, hash_conteudo_sha256) values
        ('d_download_lento', 'niteroi-rj', 'NOTIFICAÇÃO', 2026, 981, 'NOT-2026-0981', 'DOCS00981', 'EMITIDO', 'u_fiscal2', 'FISCAL DOIS E2E',
         'Download Lento Ficticio Ltda', '', 'Rua do Sinal Fraco, 81', current_date - 1, now() - interval '1 day', null,
         '{}', null, 'AGUARDANDO_ASSINATURA', null, null, null, null, '%s', repeat('a', 64), repeat('b', 64));
      set session_replication_role = origin;""" % caminho)
    import base64
    import urllib.request
    pdf = C.R.pdf_real('NOTIFICACAO NOT-2026-0981', *['PAGINA %d' % i for i in range(2, 30)])
    urllib.request.urlopen(urllib.request.Request(C.R.PONTE_URL + '/__storage_semear', method='POST', data=json.dumps({
        'bucket': 'dfp-documentos', 'path': caminho, 'conteudo': base64.b64encode(pdf).decode()}).encode()))
    # limites curtos só neste contexto: arquivo (corpo inteiro) 2,5 s; inatividade 2 s
    ctx = C.contexto(b, 412, 915, tempo_limite={'arquivo': 2500, 'inatividade': 2000})
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_coord')
    page.evaluate("""() => { const f0 = window.fetch.bind(window); window.__f0 = f0; window.__modoDownload = 'lento'; window.fetch = async (u, o) => {
        if (!String(u && u.url ? u.url : u).includes('/storage/download')) return f0(u, o);
        const txt = await (await f0(u, o)).text(); const modo = window.__modoDownload;
        const corpo = new ReadableStream({ async start(c) {   // rede lenta: o arquivo chega aos pedaços, 0,7 s entre um e outro
          const enc = new TextEncoder(); const passo = Math.ceil(txt.length / 8);
          for (let i = 0; i < txt.length; i += passo) {
            c.enqueue(enc.encode(txt.slice(i, i + passo)));
            if (modo === 'parado') return;   // o resto nunca chega
            await new Promise((ok) => setTimeout(ok, 700));
          }
          c.close(); } });
        return new Response(corpo, { status: 200, headers: { 'Content-Type': 'application/json' } }); }; }""")
    page.locator('[data-tab="documentos"]:visible').first.click()
    page.wait_for_selector('#view-documentos:not(.hidden)', timeout=10000)
    page.click('#docAbas [data-doc-aba="consultar"]')
    page.wait_for_selector('[data-cons-pdf="d_download_lento"]', timeout=15000)
    t0 = time.time()
    page.click('[data-cons-pdf="d_download_lento"]')
    aberto = C.esperar(lambda: page.is_visible('#modalVerPdf'), 15)
    dt = time.time() - t0
    assert aberto, ('N7: o download que continuava chegando (pedaços a cada 0,7 s, total ~5,6 s) falhou pelo tempo TOTAL', C.toasts(page))
    assert dt > 4, dt
    ok(f'N7: PDF que chega devagar mas sem parar ({dt:.1f} s, acima do limite de corpo de 2,5 s) abre: o download tem limite por inatividade')
    page.click('#btnVerPdfFechar')
    page.evaluate("() => { window.__modoDownload = 'parado'; document.querySelectorAll('#toastContainer > div').forEach((t) => t.remove()); }")
    t0 = time.time()
    page.click('[data-cons-pdf="d_download_lento"]')
    falhou = C.esperar(lambda: any('Não foi possível abrir o PDF' in t for t in C.toasts(page)), 12)
    dt = time.time() - t0
    assert falhou and not page.is_visible('#modalVerPdf') and dt < 8, (dt, C.toasts(page))
    ok(f'N7: download parado (nenhum byte novo por 2 s) falha em {dt:.1f} s com aviso — nada fica preso')
    page.evaluate("() => { window.fetch = window.__f0; }")
    ctx.close()


def main():
    C.preparar_banco()
    procs = C.subir()
    s = C.Suite('CORREÇÕES URGENTES — campo e documento (CONF-5/6/7/8, ERR-1/5/6/10, revisão M2/B7)')
    so = [x for x in os.environ.get('DFP_CU_CENARIOS', '').split(',') if x]
    cenarios = [regras_antes_de_numerar, emoji_no_pdf, despacho_duplo_e_secao, emissao_pendurada, emissao_lenta_um_envio,
                numero_ja_utilizado_mesmo_ato, recusa_lenta_nao_abre, resposta_pela_metade, gravado_mas_abortado, sinal_sem_internet,
                sinal_pendurado, tempo_limite_servicos, fotos, sw_503, recusado_nao_abre, emissao_na_secao6, pergunta_no_despacho,
                cartao_abre_ficha, chefia_muda_coordenacao, seletor_coordenacao_fiscal, inclusao_sem_resposta_e_chefia,
                coordenacao_recusada_reenvia, referencia_sem_caracteres_de_controle, emissao_sem_resposta_marcada, download_por_inatividade,
                layout_celular]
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
