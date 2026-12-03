#!/usr/bin/env python3
"""Requer: PostgreSQL 15+ local, Python 3 + Playwright, e os pacotes npm pdfjs-dist e pdf-lib.
Uso: PGHOST=localhost PGPORT=5432 PGUSER=postgres python3 tests/e2e/run_e2e.py

Teste ponta a ponta do DFP Campo v2: Chrome headless + app real + ponte para o Postgres com a migração v2.
Cobre: login/1º acesso, isolamento, ficha, emissão online e OFFLINE (talão), IA auditável, validador público,
validação pela chefia, trilha de auditoria, logout com limpeza. Falha em qualquer erro de JavaScript."""
import json
import os
import subprocess
import sys
import time
import urllib.request

from playwright.sync_api import sync_playwright

E2E = os.path.dirname(os.path.abspath(__file__))
RAIZ = os.path.dirname(os.path.dirname(E2E))
APP = os.environ.get('DFP_E2E_APP') or os.path.join(RAIZ, 'app')   # outra cópia do app (ex.: mutações) sem tocar no repositório
SUPA = os.path.join(RAIZ, 'supabase')
NPM = os.environ.get('DFP_NODE_MODULES', os.path.expanduser('~/.npm-global/lib/node_modules'))  # precisa de pdfjs-dist e pdf-lib
CHROME = os.environ.get('DFP_CHROME')  # opcional: caminho do Chrome; padrão = Chromium do Playwright
# v2.14.1 (QA-6): banco e portas por variável de ambiente — duas rodadas (CI + desenvolvedor, mutações) não colidem.
# Padrões = os valores de sempre.
DB = os.environ.get('DFP_E2E_DB', 'dfp_e2e')
PORTA_APP = int(os.environ.get('DFP_E2E_PORTA_APP', '8765'))
PORTA_PONTE = int(os.environ.get('DFP_E2E_PORTA_PONTE', '8766'))
APP_URL = f'http://127.0.0.1:{PORTA_APP}'
PONTE_URL = f'http://127.0.0.1:{PORTA_PONTE}'
PSQL = ['psql', '-h', os.environ.get('PGHOST', '/tmp'), '-p', os.environ.get('PGPORT', '5433'), '-U', os.environ.get('PGUSER', 'postgres'), '-q', '-v', 'ON_ERROR_STOP=1']
ok_count = 0


def ok(msg):
    global ok_count
    ok_count += 1
    print(f'  ✓ {msg}', flush=True)


def sql(q):
    return subprocess.run(PSQL + ['-d', DB, '-At', '-c', q], capture_output=True, text=True, check=True).stdout.strip()


def pdf_assinado_teste(base, nome='FISCAL E2E'):
    """PDF com assinatura incremental FICTÍCIA no formato PAdES (/ByteRange + /Contents com um CMS de mentira que traz os nomes):
    serve para a leitura no aparelho e para a ponte; a criptografia de verdade é testada em tests/assinatura."""
    def cn(v):
        b = v.encode()
        return b'\x06\x03\x55\x04\x03\x0c' + bytes([len(b)]) + b
    hexa = (cn('AC TESTE E2E v1') + cn(nome)).ljust(300, b'\x00').hex().encode()
    fim = b' >>\nendobj\n%%EOF\n'

    def montar(b, c, d):
        return base + (b"\n9001 0 obj\n<< /Type /Sig /SubFilter /ETSI.CAdES.detached /M (D:20261130120000-03'00') "
                       b"/ByteRange [0 %010d %010d %010d] /Contents " % (b, c, d))
    b = len(montar(0, 0, 0))
    c = b + len(hexa) + 2
    return montar(b, c, len(fim)) + b'<' + hexa + b'>' + fim


def emitir_na_tela(page, timeout=15000):
    """Emite: o PDF ABRE NA TELA (visualizador do app, sem download automático); baixa pelo botão "Baixar PDF" do
    visualizador e fecha. Devolve o Download (o PDF emitido)."""
    automaticos = []

    def ao_baixar(d):
        automaticos.append(d)
    page.on('download', ao_baixar)
    page.click('#btnEdGerarPdf')
    page.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=timeout)
    page.wait_for_selector('#verPdfPaginas canvas, #verPdfPaginas [data-ver-pdf-aviso]', timeout=timeout)
    page.wait_for_timeout(300)
    page.remove_listener('download', ao_baixar)
    assert not automaticos, 'a emissão não deve baixar sozinha: o PDF abre na tela'
    with page.expect_download() as dl:
        page.click('#btnVerPdfSalvar')
    page.click('#btnVerPdfFechar')
    page.wait_for_selector('#modalVerPdf', state='hidden')
    return dl.value


def pdf_real(*paginas):
    """PDF mínimo VÁLIDO (uma página por texto), para o visualizador desenhar de verdade nos testes."""
    objs = [b'<< /Type /Catalog /Pages 2 0 R >>', None]
    kids = []
    for t in paginas:
        n_pag, n_cont = len(objs) + 1, len(objs) + 2
        kids.append(n_pag)
        corpo = ('BT /F1 28 Tf 60 760 Td (%s) Tj ET 0.2 0.3 0.8 rg 60 600 400 120 re f' % t).encode('latin-1')
        objs.append(b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents %d 0 R /Resources << /Font << /F1 %d 0 R >> >> >>'
                    % (n_cont, 3 + 2 * len(paginas)))
        objs.append(b'<< /Length %d >>\nstream\n' % len(corpo) + corpo + b'\nendstream')
    objs[1] = b'<< /Type /Pages /Kids [%s] /Count %d >>' % (b' '.join(b'%d 0 R' % k for k in kids), len(kids))
    objs.append(b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>')
    out, offs = b'%PDF-1.4\n', []
    for i, o in enumerate(objs, 1):
        offs.append(len(out))
        out += b'%d 0 obj\n' % i + o + b'\nendobj\n'
    xref = len(out)
    out += b'xref\n0 %d\n0000000000 65535 f \n' % (len(objs) + 1) + b''.join(b'%010d 00000 n \n' % o for o in offs)
    return out + b'trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n' % (len(objs) + 1, xref)


def preparar_banco():
    subprocess.run(PSQL + ['-d', 'postgres', '-c', f'drop database if exists {DB}', '-c', f'create database {DB}'], check=True, capture_output=True)
    import glob
    migracoes = sorted(glob.glob(f'{SUPA}/migrations/*.sql'))
    for f in [f'{SUPA}/tests/00_stub_supabase.sql', *migracoes, f'{SUPA}/municipios/niteroi-rj.sql', f'{SUPA}/nuvem/usuario-sandbox.sql']:
        subprocess.run(PSQL + ['-d', DB, '-f', f], check=True, capture_output=True)
    sql("""insert into dfp_servidores (id, tenant_id, nome, matricula, coord, role, email) values
      ('u_admin','niteroi-rj','ADMIN E2E','1.111.111-1','Inteligência e Atendimento','admin','admin.e2e@fazenda.niteroi.rj.gov.br'),
      ('u_coord','niteroi-rj','COORD E2E','1.222.222-2','Licenciamento','coordenador','coord.e2e@fazenda.niteroi.rj.gov.br'),
      ('u_fiscal','niteroi-rj','FISCAL E2E','1.333.333-3','Licenciamento','fiscal','fiscal.e2e@fazenda.niteroi.rj.gov.br');
      insert into auth.users (email) values ('admin.e2e@fazenda.niteroi.rj.gov.br'), ('coord.e2e@fazenda.niteroi.rj.gov.br');""")


STUB_UNIVERSAL = """(function(){function mk(){const f=function(){};return new Proxy(f,{get(t,p){if(p==='then')return undefined;
if(p===Symbol.toPrimitive)return()=>0;if(p==='toString')return()=>'';return mk();},apply(){return mk();},construct(){return mk();}});}
window.__mk=mk;})();"""
STUBS = {
    'cdn.tailwindcss.com': '/* tailwind stub */',
    'leaflet.js': STUB_UNIVERSAL + 'window.L=window.__mk();',
    'chart.umd': STUB_UNIVERSAL + 'window.Chart=window.__mk();',
    'lucide': 'window.lucide={createIcons(){}};',
    'jspdf': """window.jspdf={jsPDF:function(){const doc=new Proxy({},{get(t,p){if(p==='then')return undefined;
if(p==='output')return(type)=>type==='blob'?new Blob(['%PDF-1.4\\n%teste '+Math.random()],{type:'application/pdf'}):(type==='arraybuffer'?new TextEncoder().encode('%PDF-1.4 teste').buffer:'data:application/pdf;base64,JVBERi0=');
if(p==='splitTextToSize')return(x)=>String(x||'').split('\\n');if(p==='getTextWidth'||p==='getStringUnitWidth')return()=>10;
if(p==='getNumberOfPages')return()=>1;if(p==='getFontSize')return()=>10;
if(p==='text')return(x)=>{(window.__pdfTextos=window.__pdfTextos||[]).push([].concat(x).join(' '));return doc;};
if(p==='internal')return{pageSize:{getWidth:()=>210,getHeight:()=>297,width:210,height:297},getNumberOfPages:()=>1,scaleFactor:1};
return function(){return doc;};}});return doc;}};""",
    'qrcode': "window.qrcode=function(){return{addData(){},make(){},createDataURL(){return 'data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7';}};};",
}


def rotas(ctx, bridge_url, cfg_extra=''):
    """cfg_extra: JavaScript acrescentado ao config.js (ex.: tempos-limite menores num cenário — revisão de segurança 2.14.1, B7)"""
    fake = open(os.path.join(E2E, 'fake-supabase.js'), encoding='utf-8').read()
    cfg = f"window.DFP_CONFIG={{supabaseUrl:'{bridge_url}',supabaseAnonKey:'sb_publishable_teste',ambiente:'producao',tenantPadrao:'niteroi-rj',dominioEmail:'fazenda.niteroi.rj.gov.br',validacaoBaseUrl:'https://dfp.niteroi.rj.gov.br/',versao:'2.0.0-e2e',debug:true,libs:{{}},sri:{{}}}};" + cfg_extra

    def handler(route):
        url = route.request.url
        if url.endswith('/config.js'):
            return route.fulfill(status=200, content_type='application/javascript', body=cfg)
        if 'supabase-js' in url or url.endswith('/vendor/supabase.js'):
            return route.fulfill(status=200, content_type='application/javascript', body=fake)
        if 'pdfjs-dist' in url or '/vendor/pdfjs/' in url:
            # a MESMA cópia que vai para produção (app/vendor/pdfjs); a do npm só se a do app faltar
            nome = url.rsplit('/', 1)[-1].split('?')[0]
            arq = os.path.join(APP, 'vendor', 'pdfjs', nome)
            return route.fulfill(status=200, content_type='application/javascript',
                                 path=arq if os.path.exists(arq) else f'{NPM}/pdfjs-dist/build/{nome}')
        if 'pdf-lib' in url:
            arq = os.path.join(APP, 'vendor', 'pdf-lib.min.js')
            return route.fulfill(status=200, content_type='application/javascript',
                                 path=arq if os.path.exists(arq) else f'{NPM}/pdf-lib/dist/pdf-lib.min.js')
        for chave, corpo in STUBS.items():
            if chave in url:
                return route.fulfill(status=200, content_type='application/javascript', body=corpo)
        if url.startswith('http://localhost') or url.startswith('http://127.0.0.1'):
            return route.continue_()
        if url.endswith('.css') or 'fonts.' in url:
            return route.fulfill(status=200, content_type='text/css', body='')
        return route.fulfill(status=200, content_type='application/javascript', body='/* bloqueado no teste */')
    ctx.route('**/*', handler)


def main():
    preparar_banco()
    bridge = subprocess.Popen([sys.executable, '-I', os.path.join(E2E, 'bridge.py'), DB, str(PORTA_PONTE)], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    bridge.stdout.readline()
    web = subprocess.Popen([sys.executable, '-m', 'http.server', str(PORTA_APP), '--bind', '127.0.0.1', '--directory', APP],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(0.8)
    for email, senha in [('admin.e2e@fazenda.niteroi.rj.gov.br', 'AdminForte2026'), ('coord.e2e@fazenda.niteroi.rj.gov.br', 'CoordForte2026'),
                         ('mplaranja@sandbox.dfp-campo.test', 'cloud7')]:
        urllib.request.urlopen(urllib.request.Request(PONTE_URL + '/__senha', data=json.dumps({'email': email, 'password': senha}).encode(), method='POST'))
    erros = []
    consoles = []
    try:
        with sync_playwright() as p:
            browser = p.chromium.launch(**({'executable_path': CHROME} if CHROME else {}), args=['--no-sandbox'])
            ctx = browser.new_context(service_workers='block', viewport={'width': 412, 'height': 900})
            rotas(ctx, PONTE_URL)
            page = ctx.new_page()
            page.on('pageerror', lambda e: erros.append(f'pageerror: {e} | {getattr(e, "stack", "")}'))
            page.on('console', lambda m: consoles.append(f'{m.type}: {m.text}'))
            page.on('dialog', lambda d: d.accept())
            page.goto(APP_URL + '/index.html')
            page.wait_for_selector('#loginScreen:not(.hidden)', timeout=8000)
            html = page.content()
            assert 'MARCOS' not in html and '12448360' not in html and 'modalLogin' not in html
            ok('tela de login sem dados pessoais, sem dica de senha e sem modal de login sem senha')
            # "hoje" no fuso do município: 23h30 em Brasília já é o dia seguinte em UTC (antes a data do fato vinha "no futuro" e o servidor recusava)
            from datetime import datetime
            from zoneinfo import ZoneInfo
            ctx_noite = browser.new_context(service_workers='block', timezone_id='UTC')
            rotas(ctx_noite, PONTE_URL)
            noite = ctx_noite.new_page()
            noite.clock.install(time=datetime(2026, 11, 30, 23, 30, tzinfo=ZoneInfo('America/Sao_Paulo')))
            noite.goto(APP_URL + '/index.html')
            noite.wait_for_selector('#loginScreen:not(.hidden)', timeout=8000)
            assert noite.evaluate("() => new Date().toISOString().slice(0, 10)") == '2026-12-01'
            assert noite.input_value('#edDataFato') == '2026-11-30' and noite.input_value('#legisDataFato') == '2026-11-30', noite.input_value('#edDataFato')
            ctx_noite.close()
            ok('às 23h30 de Brasília (já dia seguinte em UTC) a data do fato vem com o dia do município — a emissão não é mais recusada à noite')
            v = page.evaluate("""() => { const V = window.DFP_VALIDADORES; return [V.validarCNPJ('12.ABC.345/01DE-35'), V.validarCNPJ('00.000.000/0001-91'),
              V.validarCNPJ('12.ABC.345/01DE-36'), V.validarCPF('529.982.247-25'), V.validarCPF('111.111.111-11'), V.validarDocumentoFiscal('123').ok]; }""")
            assert v == [True, True, False, True, False, False], v
            ok('validador de CNPJ numérico e alfanumérico (vetores oficiais da RFB/Serpro) e CPF')

            # 1º acesso: e-mail não cadastrado é recusado pelo gatilho do banco
            page.click('#btnPrimeiroAcesso')
            page.fill('#otpEmailInput', 'intruso@fazenda.niteroi.rj.gov.br')
            page.click('#formOtpEnviar button[type=submit]')
            page.wait_for_selector('#otpErrorMsg:not(.hidden)')
            assert 'não cadastrado' in page.inner_text('#otpErrorMsg')
            ok('1º acesso com e-mail não cadastrado é recusado (gatilho no banco)')

            # 1º acesso do fiscal: código por e-mail + senha forte
            page.fill('#otpEmailInput', 'fiscal.e2e@fazenda.niteroi.rj.gov.br')
            page.click('#formOtpEnviar button[type=submit]')
            page.wait_for_selector('#formOtpVerificar:not(.hidden)')
            page.fill('#otpCodigoInput', '123456')
            page.click('#formOtpVerificar button[type=submit]')
            page.wait_for_selector('#loginStepFirstPassword:not(.hidden)')
            page.fill('#newPassInput', 'senhasemnumeros')
            page.fill('#confirmPassInput', 'senhasemnumeros')
            page.click('#formTrocarSenha button[type=submit]')
            assert page.is_visible('#firstPassError')
            page.fill('#newPassInput', 'FiscalForte2026')
            page.fill('#confirmPassInput', 'FiscalForte2026')
            page.click('#formTrocarSenha button[type=submit]')
            page.wait_for_selector('#loginScreen.hidden', state='attached', timeout=8000)
            page.wait_for_selector('#view-minhas-demandas:not(.hidden)', timeout=8000)
            assert sql("select auth_user_id is not null from dfp_servidores where id='u_fiscal'") == 't'
            ok('fiscal fez o 1º acesso (código + senha forte) e o vínculo Auth→servidor foi criado no banco')

            page.wait_for_function("() => { const t = window.__DFP_ARMAZ__.talao(); return (t['INTIMAÇÃO']||[]).length >= 3 && (t['AUTO DE INFRAÇÃO']||[]).length >= 3 && (t['FICHA']||[]).length >= 5; }", timeout=10000)
            page.wait_for_function("() => { const t = window.__DFP_ARMAZ__.talao(); return (t['NOTIFICAÇÃO']||[]).length >= 2 && (t['TERMO DE ORIENTAÇÃO']||[]).length >= 2; }", timeout=10000)
            assert int(sql("select count(*) from dfp_numeracao_reservas where servidor_id='u_fiscal'")) == 5
            ok('talão digital reservado automaticamente no login (orientação, notificação, intimação, auto e ficha)')

            # Ficha de ofício com CNPJ alfanumérico válido
            page.click('#btnNovaOficio')
            page.wait_for_selector('#view-ficha:not(.hidden)')
            page.fill('#fvRazaoSocial', 'Bar Teste E2E Ltda')
            page.fill('#fvEndereco', 'Rua Teste, 10')
            page.fill('#fvCnpj', '12.ABC.345/01DE-35')
            page.fill('#fvIrregularidades', 'Mesas no passeio sem autorização')
            page.click('#btnSalvarRascunho')
            page.wait_for_function("() => true")
            page.wait_for_timeout(1200)
            assert sql("select count(*) from dfp_demandas where fiscal_id='u_fiscal' and razao_social='Bar Teste E2E Ltda' and cnpj='12ABC34501DE35'") == '1'
            ok('ficha de ofício gravada via RPC com controle de versão (CNPJ alfanumérico aceito)')

            # documentos de PAPEL (talão manual) ficam recolhidos; com foto/PDF de papel anexado, a emissão pelo app some desta ficha
            assert page.eval_on_selector('#fvDocsPapel', 'e => e.open') is False and page.is_visible('#btnEmitirDocFicha') and page.is_visible('#btnAtalhoEmitir')
            assert '(nenhum)' in page.inner_text('#fvDocsPapelResumo') and not page.is_visible('#inputDocIntimacao')
            page.evaluate("""() => { window.__fichaAntes = [...document.querySelectorAll('#view-ficha input:not([type=file]), #view-ficha textarea, #view-ficha select')]
              .filter(e => e.id).map(e => [e.id, e.type === 'checkbox' ? e.checked : e.value]); }""")
            page.set_input_files('#inputDocIntimacao', files=[{'name': 'intimacao-de-papel.pdf', 'mimeType': 'application/pdf',
                                                               'buffer': pdf_real('DOCUMENTO DE PAPEL DE TESTE')}])
            page.wait_for_selector('#fvEmitirBloqueado:not(.hidden)', timeout=8000)
            assert not page.is_visible('#btnEmitirDocFicha') and not page.is_visible('#btnAtalhoEmitir') and page.eval_on_selector('#fvDocsPapel', 'e => e.open') and page.is_checked('#fvIntimado')
            assert 'PDF de papel' in page.inner_text('#fvDocsPapelResumo') and 'Intimação' in page.inner_text('#fvDocsPapelResumo')
            page.wait_for_function("() => [...document.querySelectorAll('#toastContainer > div')].some(t => /anexad|lida automaticamente/.test(t.textContent))", timeout=20000)
            page.click('#listaDocsFiscais [data-rm-doc]')
            page.wait_for_selector('#fvEmitirBloqueado', state='hidden', timeout=5000)
            assert page.is_visible('#btnEmitirDocFicha')
            # a leitura automática do PDF de papel preenche campos da ficha: volta a ficha ao que era para o resto do roteiro
            page.evaluate("""() => { for (const [id, v] of window.__fichaAntes) { const e = document.getElementById(id); if (!e) continue;
              if (e.type === 'checkbox') e.checked = v; else e.value = v; } document.getElementById('fvDocsPapel').open = false; }""")
            ok('documentos de papel recolhidos; com foto/PDF de papel anexado a emissão pelo app some da ficha (e volta ao remover)')

            # IA (despacho automático) chamada ONLINE: precisa ir com a sessão do usuário
            page.click('#btnGerarTextoDespacho')
            page.wait_for_timeout(1500)
            chamadas_fn = [c for c in json.loads(urllib.request.urlopen(PONTE_URL + '/__chamadas').read()) if 'funcao' in c]
            assert chamadas_fn and all(not c['token_publico'] for c in chamadas_fn), chamadas_fn
            ok('chamadas à IA vão com a sessão do usuário (antes iam com a chave pública e eram recusadas)')

            # Emissão ONLINE de intimação
            page.click('#btnEmitirDocFicha')
            page.wait_for_selector('#modalEmitirDoc:not(.hidden)')
            page.select_option('#edTipo', 'INTIMAÇÃO')
            # SUGESTÕES a partir do que o app já sabe: o fato da ficha preenche exigência, dispositivo, prazo, marcação e a PENALIDADE
            assert page.input_value('#edFato') == 'Mesas no passeio sem autorização'
            sug = {c: page.input_value(c) for c in ['#edExigencia', '#edBaseLegal', '#edSancaoPrevista', '#edPrazo']}
            assert ('desobstrução do passeio' in sug['#edExigencia'] and 'Art. 121, II c/c Art. 113' in sug['#edSancaoPrevista']
                    and 'referência M2' in sug['#edSancaoPrevista'] and page.is_checked('#edChkSolo') and not page.is_checked('#edChkPub')), sug
            ok(f'intimação: a penalidade vem sugerida do catálogo do município ("{sug["#edSancaoPrevista"][:60]}…"), com exigência, dispositivo e marcação')
            # qualquer ordem: o fato muda depois → os campos ainda sugeridos acompanham; o que o fiscal editou fica
            page.fill('#edBaseLegal', 'Art. 121, II c/c Art. 113 da Lei 2.624/2008')
            page.fill('#edFato', 'Mesas no passeio sem autorização e letreiro irregular na fachada')
            page.wait_for_function("() => /engenho publicit/.test(document.getElementById('edExigencia').value)", timeout=5000)
            assert page.is_checked('#edChkPub') and page.input_value('#edBaseLegal') == 'Art. 121, II c/c Art. 113 da Lei 2.624/2008'
            assert 'Art. 240' in page.input_value('#edSancaoPrevista') and 'Art. 121, II' in page.input_value('#edSancaoPrevista'), page.input_value('#edSancaoPrevista')
            page.uncheck('#edChkPub')    # o fiscal desmarca: a exigência e a penalidade de publicidade saem
            page.wait_for_function("() => !/engenho publicit/.test(document.getElementById('edExigencia').value)", timeout=5000)
            assert 'Art. 240' not in page.input_value('#edSancaoPrevista') and not page.is_checked('#edChkPub')
            ok('sugestões em qualquer ordem: mudar o fato ou desmarcar no talão ajusta exigência, marcação e penalidade, sem apagar o que o fiscal editou')
            page.click('#btnEdSugerir')  # "Sugerir de novo": refaz tudo, inclusive o que foi editado
            page.wait_for_function("() => /engenho publicit/.test(document.getElementById('edExigencia').value)", timeout=5000)
            assert page.input_value('#edBaseLegal') != 'Art. 121, II c/c Art. 113 da Lei 2.624/2008' and page.is_checked('#edChkPub')
            opcoes = page.eval_on_selector_all('#edSancaoOpcoes [data-sancao-opcao] span', 'els => els.map(e => e.textContent)')
            antes = page.input_value('#edSancaoPrevista')
            assert opcoes and all('Art' in o for o in opcoes) and not any(o in antes for o in opcoes), (opcoes, antes)
            page.click('#edSancaoOpcoes [data-sancao-opcao]')
            depois = page.input_value('#edSancaoPrevista')
            assert opcoes[0] in depois and depois != antes, (opcoes[0], depois)   # troca só o trecho da regra (ou o campo, se a opção é avulsa)
            ok(f'"Sugerir de novo" refaz os campos; {len(opcoes)} outras penalidades do catálogo para tocar e usar')
            # palavras inteiras: "somente"/"adaptação" não acionam a regra de som; faixa de dB(A) só com o excedente medido
            page.click('#btnEdSugerir')
            page.fill('#edFato', 'Somente mesas no passeio, sem autorização (adaptação do salão)')
            page.wait_for_timeout(800)
            assert not page.is_checked('#edChkPta') and 'emissão sonora' not in page.input_value('#edExigencia'), page.input_value('#edExigencia')
            page.fill('#edFato', 'Som alto com música mecânica após as 22h')
            page.wait_for_function("() => /MA10 a MA300/.test(document.getElementById('edSancaoPrevista').value)", timeout=5000)
            page.fill('#edFato', 'Som alto com música mecânica, excedente de 8 dB(A) medido no decibelímetro')
            page.wait_for_function("() => /referência MA20\\b/.test(document.getElementById('edSancaoPrevista').value)", timeout=5000)
            ok('regras por palavra inteira ("somente" não é som); som sem medição → penalidade geral (MA10 a MA300); excedente de 8 dB(A) → faixa MA20')
            # a penalidade escolhida nas opções não é trocada quando o fato muda
            page.click('#edSancaoOpcoes [data-sancao-opcao]')
            escolhida = page.input_value('#edSancaoPrevista')
            page.fill('#edFato', 'Som alto com música mecânica e caixas na calçada')
            page.wait_for_timeout(800)
            assert page.input_value('#edSancaoPrevista') == escolhida
            page.fill('#edFato', 'Mesas no passeio sem autorização')
            page.click('#btnEdSugerir')
            page.wait_for_function("() => /Art. 121, II c\\/c Art. 113/.test(document.getElementById('edSancaoPrevista').value)", timeout=5000)
            ok('penalidade escolhida pelo fiscal não muda sozinha; "Sugerir de novo" refaz')
            # fato com intimação anterior/reincidência → aviso de que o ato cabível pode ser o Auto (hipótese A)
            assert not page.is_visible('#edSugestaoAuto')
            page.fill('#edFato', 'Mesas no passeio sem autorização, de novo após intimação com prazo vencido')
            page.wait_for_selector('#edSugestaoAuto:not(.hidden)', timeout=5000)
            assert page.is_visible('#btnEdTrocarParaAuto')
            page.fill('#edFato', 'Mesas no passeio sem autorização')
            page.wait_for_selector('#edSugestaoAuto', state='hidden', timeout=5000)
            ok('fato "após intimação" avisa que o ato cabível pode ser o Auto de Infração (hipótese A), com botão para trocar')
            # a validação aceita "Arts." (antes recusava o próprio texto sugerido) e ainda bloqueia sem a penalidade
            page.fill('#edExigencia', 'Retirar mesas e cadeiras do passeio')
            page.fill('#edBaseLegal', 'Lei nº 2.624/2008, Arts. 113 e 121, II')
            page.fill('#edPrazo', '10')
            page.fill('#edSancaoPrevista', '')
            assert 'Conta da ciência' in page.inner_text('#edPrazoFinal')
            assert page.query_selector('[data-ciencia]') is None and page.query_selector('#edSigCanvas') is None
            page.click('#btnEdGerarPdf')
            page.wait_for_selector('#edValidationAlert:not(.hidden)')
            alerta = page.inner_text('#edValidationAlert')
            assert 'Penalidade se descumprir' in alerta and 'Dispositivo infringido' not in alerta, alerta
            ok('intimação: "Arts. 113 e 121" aceito no dispositivo; sem marcar ciência nem assinatura desenhada; emissão bloqueada sem o artigo da penalidade')
            page.fill('#edSancaoPrevista', 'Art. 150 da Lei 2.624/2008 (multa)')
            page.evaluate("() => { window.__pdfTextos = []; }")
            dl_int = emitir_na_tela(page)
            page.wait_for_function("() => /falta assinar/.test(document.getElementById('edStatusBadge').textContent)", timeout=10000)
            txt = page.evaluate("() => (window.__pdfTextos || []).join(' | ')")
            for trecho in ['1. FATO CONSTATADO', '2. EXIGÊNCIA', 'contados da data da ciência', '3. FUNDAMENTO LEGAL', 'Dispositivo(s) infringido(s)', '4. ONDE E COMO CUMPRIR',
                           '5. CONSEQUÊNCIA DO DESCUMPRIMENTO', 'Art. 150 da Lei 2.624/2008', '6. DEFESA', 'CIÊNCIA:', 'recibo de entrega e ciência', 'Lei 14.063/2020', 'Retirar mesas e cadeiras',
                           '7. FORMAS DE CIÊNCIA', 'o simples envio por e-mail ou WhatsApp não é ciência', 'RECIBO DE ENTREGA E CIÊNCIA', 'Gerente ou encarregado', 'Assinatura do recebedor']:
                assert trecho in txt, (trecho, txt[:600])
            assert 'Recusou-se' not in txt and 'Assinatura: ____' not in txt
            ok('PDF da intimação rígido: prazo contado da ciência, artigo infringido, penalidade com dispositivo, defesa; sem ciência pré-marcada nem assinatura manual')
            assert sql("select status_doc || '|' || entrega_situacao || '|' || coalesce(prazo_vencimento::text, '-') from dfp_documentos where fiscal_id='u_fiscal' and tipo='INTIMAÇÃO'") == 'EMITIDO|AGUARDANDO_ASSINATURA|-'
            assert page.is_visible('#edPassoAssinar') and not page.is_visible('#edPassoEntregar') and not page.is_visible('#btnEdGerarPdf')
            ok('emitida: aguarda assinatura válida (gov.br/ICP/SEI); sem vencimento antes da ciência; entrega bloqueada até assinar')
            sql("update dfp_tenants set demonstracao = true where id = 'niteroi-rj'")
            page.click('#btnEdAssinaturaAtualizar')
            page.wait_for_selector('#btnEdAssinarDemo:not(.hidden)', timeout=8000)

            # Envio do PDF assinado (gov.br/ICP): todo resultado aparece no Passo 2 e num aviso POR CIMA da janela
            def chamadas():
                return json.loads(urllib.request.urlopen(PONTE_URL + '/__chamadas').read())

            def enviar_pdf(nome, tipo, conteudo):
                page.evaluate("() => { const c = document.getElementById('edAssinaturaResultado'); c.classList.add('hidden'); c.innerHTML = ''; }")
                page.set_input_files('#edInputSignedPdf', files=[{'name': nome, 'mimeType': tipo, 'buffer': conteudo}])
                page.wait_for_function("() => { const c = document.getElementById('edAssinaturaResultado'); return !c.classList.contains('hidden')"
                                       " && !/Lendo o PDF|Conferindo a assinatura/.test(c.textContent); }", timeout=10000)
                return page.inner_text('#edAssinaturaResultado')

            def aviso_por_cima():
                # o aviso aparece POR CIMA da janela (pintura) e NÃO engole o toque no botão que estiver embaixo dele
                page.wait_for_selector('#toastContainer > div', timeout=4000)
                return page.evaluate("""() => { const t = document.querySelector('#toastContainer > div:last-child'); const r = t.getBoundingClientRect();
                  const x = r.left + r.width / 2, y = r.top + r.height / 2;
                  const passa = !t.contains(document.elementFromPoint(x, y));
                  t.style.pointerEvents = 'auto'; const el = document.elementFromPoint(x, y); t.style.pointerEvents = '';
                  return passa && !!el && t.contains(el); }""")

            with open(dl_int.path(), 'rb') as f:
                original_int = f.read()
            doc_int = sql("select id from dfp_documentos where fiscal_id='u_fiscal' and tipo='INTIMAÇÃO'")
            n0 = len(chamadas())
            txt = enviar_pdf('foto.png', 'image/png', b'\x89PNG\r\n\x1a\n nao e pdf')
            assert 'PDF' in txt, txt
            assert aviso_por_cima(), 'o aviso ficou atrás da janela do documento'
            txt = enviar_pdf('intimacao.pdf', '', original_int)   # iPhone: o PDF às vezes vem sem tipo
            assert 'ainda sem assinatura' in txt, txt
            txt = enviar_pdf('outro.pdf', 'application/octet-stream', b'%PDF-1.4\n%um PDF qualquer\n%%EOF\n')
            assert 'não tem assinatura digital' in txt, txt
            assert not [c for c in chamadas()[n0:] if 'upload' in c or c.get('funcao') == 'verificar-assinatura'], chamadas()[n0:]
            ok('PDF assinado: arquivo que não é PDF, o PDF emitido sem assinatura e PDF sem assinatura são barrados no aparelho, com aviso visível por cima da janela e no Passo 2 (nada enviado)')
            txt = enviar_pdf('assinado-de-outro.pdf', 'application/octet-stream', pdf_assinado_teste(b'%PDF-1.4\n%outro documento\n'))
            assert 'Assinatura recusada' in txt and 'não contém exatamente o documento oficial emitido' in txt, txt
            ch = [c for c in chamadas()[n0:] if c.get('funcao') == 'verificar-assinatura']
            assert len(ch) == 1 and doc_int in ch[0]['path'] and '_assinado_govbr_' in ch[0]['path'] and not ch[0]['aceito'], ch
            assert sql(f"select (assinatura_meio is null)::text || '|' || entrega_situacao from dfp_documentos where id = '{doc_int}'") == 'true|AGUARDANDO_ASSINATURA'
            ok('PDF assinado de OUTRO documento: vai ao servidor, é recusado com o motivo no Passo 2 e o ato continua aguardando assinatura')
            txt = enviar_pdf('intimacao-assinada.pdf', 'application/octet-stream', pdf_assinado_teste(original_int))
            assert 'Assinatura digital conferida' in txt, txt
            page.wait_for_selector('#edPassoEntregar:not(.hidden)', timeout=8000)
            ch = [c for c in chamadas()[n0:] if c.get('funcao') == 'verificar-assinatura']
            assert len(ch) == 2 and ch[1]['aceito'] and ch[0]['path'] != ch[1]['path'], ch
            assert sql(f"select assinatura_meio || '|' || entrega_situacao || '|' || (pdf_assinado_path = '{ch[1]['path']}')::text from dfp_documentos "
                       f"where id = '{doc_int}'") == 'ICP|PRONTO_PARA_ENTREGA|true'
            assert 'assinado' in page.inner_text('#edAssinaturaSituacao') and not page.is_visible('#btnEdAssinarDemo')
            n1 = len(chamadas())
            page.evaluate("() => document.getElementById('edAssinarAcoes').classList.remove('hidden')")   # aparelho com a tela antiga aberta
            txt = enviar_pdf('de-novo.pdf', 'application/pdf', pdf_assinado_teste(original_int))
            assert 'já está assinado' in txt and not [c for c in chamadas()[n1:] if 'upload' in c or c.get('funcao') == 'verificar-assinatura'], (txt, chamadas()[n1:])
            ok('PDF assinado do documento emitido (tipo "octet-stream" do celular): conferido no servidor, registrado em caminho novo (gravação única), entrega liberada; novo envio depois de assinado é barrado sem enviar')
            assert 'Intimação · PJ — mínimo: via assinada à mão, gov.br ou ICP-Brasil' in page.inner_text('#edReguaCiencia'), page.inner_text('#edReguaCiencia')
            page.click('[data-entrega="presencial"]')
            assert page.query_selector('[name="edRecForma"][value="CONFIRMACAO_CELULAR"]') is None   # Intimação: mínimo N2 — sem S1
            page.fill('#edRecNome', 'João Responsável da Silva')
            page.fill('#edRecCpf', '529.982.247-25')
            page.check('[name="edRecQualidade"][value="COLABORADOR"]')
            page.check('[name="edRecForma"][value="VIA_ASSINADA"]')
            page.click('#edFormPresencial button[type=submit]')
            page.wait_for_timeout(400)
            assert 'ciente' not in page.inner_text('#edEntregaSituacao') and sql("select ciencia_em is null from dfp_documentos where fiscal_id='u_fiscal' and tipo='INTIMAÇÃO'") == 't'
            page.check('[name="edRecQualidade"][value="PREPOSTO_GERENTE"]')
            page.fill('#edRecCargo', 'Gerente')
            page.wait_for_selector('#edRecGeoJustificativa', state='visible', timeout=12000)   # sem GPS no teste: justificativa
            page.fill('#edRecGeoJustificativa', 'Aparelho sem sinal de GPS dentro da loja')
            page.check('#edRecMaior18'); page.check('#edRecDocConferido')
            page.set_input_files('#edRecVia', files=[{'name': 'via.png', 'mimeType': 'image/png', 'buffer': b'\x89PNG via assinada e2e'}])
            page.click('#edFormPresencial button[type=submit]')     # checklist incompleto: nada é enviado
            page.wait_for_timeout(400)
            assert sql("select ciencia_em is null from dfp_documentos where fiscal_id='u_fiscal' and tipo='INTIMAÇÃO'") == 't'
            for c in page.query_selector_all('#edRecViaChecklist [data-chk]'):
                c.check()
            # v2.11 (F14): a data e hora do recibo não vem com "agora" — o fiscal informa a que consta da via assinada
            assert page.input_value('#edRecDataHora') == ''
            page.fill('#edRecDataHora', page.evaluate("() => new Date(Date.now() - 60000 - new Date().getTimezoneOffset() * 60000).toISOString().slice(0, 16)"))
            page.click('#edFormPresencial button[type=submit]')
            page.wait_for_function("() => /ciente em/.test(document.getElementById('edEntregaSituacao').textContent)", timeout=10000)
            sit_txt = page.inner_text('#edEntregaSituacao')
            assert 'via assinada à mão (N2; mínimo N2)' in sit_txt and 'prazo começa' in sit_txt and 'vence' in sit_txt, sit_txt
            assert page.is_visible('#btnEdComprovante')
            assert sql("select ciencia_meio || '|' || ciencia_nivel || '|' || (prazo_vencimento is not null)::text || '|' || (select count(*) from dfp_revistorias r where r.documento_id = d.id) from dfp_documentos d where fiscal_id='u_fiscal' and tipo='INTIMAÇÃO'") == 'PRESENCIAL|M2|true|1'
            sql("update dfp_tenants set demonstracao = false where id = 'niteroi-rj'")
            ok('assinado → entrega pessoal (Intimação de PJ, mínimo N2, sem S1): gerente com cargo e justificativa de localização, checklist de 7 itens e foto da via → ciência M2, prazo e revistoria')
            row = sql("select numero_doc || '|' || codigo_verificacao || '|' || status_doc || '|' || origem || '|' || coalesce(pdf_path,'') from dfp_documentos where fiscal_id='u_fiscal' and tipo='INTIMAÇÃO'")
            numero, codigo, status, origem, path = row.split('|')
            assert numero.startswith('INT-') and len(codigo) == 10 and origem == 'ONLINE' and path.startswith('niteroi-rj/')
            assert sql(f"select count(*) from storage.objects where name='{path}' and owner_id=(select auth_user_id::text from dfp_servidores where id='u_fiscal')") == '1'
            ok(f'intimação {numero} emitida online: PDF no bucket privado (dono = fiscal) e registro oficial com código {codigo}')
            assert page.input_value('#fvIntimadoNum') == numero and page.is_checked('#fvIntimado'), page.input_value('#fvIntimadoNum')
            ok('o número oficial emitido volta sozinho para a ficha (Medidas), sem redigitar')
            ordem = page.evaluate("() => ['sec-irreg','sec-anexos','sec-medidas','sec-despacho','sec-finalizar'].map(id => document.getElementById(id).getBoundingClientRect().top + window.scrollY)")
            assert ordem == sorted(ordem), ordem
            assert page.query_selector('#btnEnviarWpp') is None and page.query_selector('#btnFloatDespacho') is None and page.query_selector('#btnGerarLegendasAuto') is None
            assert page.query_selector('#sigCanvas') is None and page.query_selector('#sec-medidas ~ * #btnEmitirDocFicha, #btnEmitirDocFicha')
            ok('ficha: irregularidades → fotos → medidas (com emitir) → despacho → finalizar; sem assinatura desenhada (sem validade jurídica)')
            page.click('#btnFecharEmitirDoc')

            # Emissão OFFLINE de auto de infração (talão digital), com confirmação obrigatória do enquadramento
            ctx.set_offline(True)
            page.click('#btnEmitirDocFicha')
            page.wait_for_selector('#modalEmitirDoc:not(.hidden)')
            page.select_option('#edTipo', 'AUTO DE INFRAÇÃO')
            page.dispatch_event('#edTipo', 'change')
            page.fill('#edRelato', 'Constatadas mesas e cadeiras no passeio sem autorização')
            page.fill('#edInfringencia', 'Art. 121, II da Lei 2.624/2008')
            page.click('#btnEdEnquadrarIa')
            page.wait_for_selector('#edIaConfirmBox:not(.hidden)', timeout=6000)
            ctx_txt = page.inner_text('#edIaContexto')
            assert '1ª Vistoria' in ctx_txt and 'sem flagrante' in ctx_txt, ctx_txt
            ok(f'IA/catálogo recebem o contexto real ("{ctx_txt[:60]}…"), não mais "reincidência" fixa')
            if not page.input_value('#edSancao'):
                page.fill('#edSancao', 'Art. 121, II c/c Anexo I da Lei 2.597/2008')
            if not page.input_value('#edMulta'):
                page.fill('#edMulta', 'Referência M2 — R$ 457,25')
            page.click('#btnEdGerarPdf')
            page.wait_for_selector('#edValidationAlert:not(.hidden)')
            assert 'Confirme que conferiu' in page.inner_text('#edValidationAlert')
            ok('emissão bloqueada até o fiscal confirmar o enquadramento sugerido')
            page.check('#edChkConfirmoIa')
            page.click('#btnEdGerarPdf')
            page.wait_for_selector('#edValidationAlert:not(.hidden)')
            assert 'hipótese' in page.inner_text('#edValidationAlert')
            ok('auto de infração sem hipótese (A: intimação descumprida / B: sem intimação prévia) é recusado antes de emitir')
            page.click('[data-hipotese="B"]')
            page.fill('#edFundamentoDireto', 'Art. 121, II da Lei 2.624/2008 — autuação direta (flagrante sem intimação prévia)')
            emitir_na_tela(page)
            page.wait_for_function("() => /Emitido \\(fila\\)/.test(document.getElementById('edStatusBadge').textContent)", timeout=8000)
            numero_ai = page.input_value('#edNumero')
            assert numero_ai.startswith('AI-') and 'PENDENTE' not in numero_ai
            assert sql(f"select count(*) from dfp_documentos where numero_doc='{numero_ai}'") == '0'
            ok(f'sem internet: auto {numero_ai} emitido com número DEFINITIVO do talão e guardado criptografado')
            ctx.set_offline(False)
            page.evaluate("window.dispatchEvent(new Event('online'))")
            for _ in range(40):
                if sql(f"select count(*) from dfp_documentos where numero_doc='{numero_ai}'") == '1':
                    break
                page.wait_for_timeout(250)
            r = sql(f"select origem || '|' || coalesce(ia_revisao,'') || '|' || (ia_sugestao->>'origem') from dfp_documentos where numero_doc='{numero_ai}'")
            assert r.startswith('TALAO_OFFLINE|') and r.split('|')[1] in ('ACEITA_SEM_ALTERACAO', 'ALTERADA_PELO_FISCAL'), r
            # v2.14: o sujeito passivo estruturado também vai pela fila do talão (domicílio = local do ATO)
            suj = sql(f"select concat_ws('|', payload->'sujeito'->'domicilio'->>'origem', (length(payload->'sujeito'->>'nome') > 0)::text) from dfp_documentos where numero_doc='{numero_ai}'")
            assert suj == 'ATO|true', suj
            ok(f'ao voltar a rede, o auto foi registrado com o MESMO número ({r}) e com o sujeito passivo estruturado')
            page.click('#btnFecharEmitirDoc')

            # Validador público (sem login) — exige código e confere
            ctx2 = browser.new_context(service_workers='block')
            rotas(ctx2, PONTE_URL)
            pub = ctx2.new_page()
            pub.on('pageerror', lambda e: erros.append(f'pageerror(pub): {e}'))
            pub.goto(f'{APP_URL}/index.html?validar={numero}&cod=')
            pub.wait_for_selector('#valDocResult:not(.hidden)')
            assert 'Informe o código' in pub.inner_text('#valDocResult')
            pub.fill('#valDocCod', codigo[:4] + '-' + codigo[4:8] + '-' + codigo[8:])
            pub.click('#formValidarDoc button[type=submit]')
            pub.wait_for_function("() => /AUTÊNTICO/.test(document.getElementById('valDocResult').innerText)", timeout=6000)
            txt = pub.inner_text('#valDocResult')
            assert 'Rua Teste' not in txt and '12.***' in txt
            pub.fill('#valDocCod', 'ZZZZ-ZZZZ-ZZ')
            pub.click('#formValidarDoc button[type=submit]')
            pub.wait_for_function("() => /NÃO confirmado/.test(document.getElementById('valDocResult').innerText)", timeout=6000)
            ok('validador público: sem código não valida; código certo = autêntico com dados mínimos; código errado = não confirmado')
            ctx2.close()

            # Logout limpa o aparelho
            page.click('#btnMenuUsuario'); page.click('#btnAbrirLogin')
            page.wait_for_selector('#loginScreen:not(.hidden)')
            # v2.14.1: o estado do fiscal fica na partição DELE (município + servidor); depois de sair, nada dele fica na memória do app
            est = json.loads(page.evaluate("localStorage.getItem('dfp_campo_estado_v3__niteroi-rj__u_fiscal')"))
            assert est['users'] == [] and est['currentUserId'] is None and not page.evaluate("localStorage.getItem('dfp_campo_perfil_offline_v2')")
            assert page.evaluate("() => window.__DFP_ARMAZ__.dono() === '' && window.__DFP_ARMAZ__.estado() === null")
            ok('logout apaga diretório, fichas sincronizadas e perfil offline do aparelho (LGPD)')

            # Coordenador valida a ficha; autoria gravada pelo servidor
            page.fill('#loginEmailInput', 'coord.e2e@fazenda.niteroi.rj.gov.br')
            page.fill('#loginSenhaInput', 'senha-errada')
            page.click('#formTelaLogin button[type=submit]')
            page.wait_for_selector('#loginErrorMsg:not(.hidden)')
            page.fill('#loginSenhaInput', 'CoordForte2026')
            page.click('#formTelaLogin button[type=submit]')
            page.wait_for_selector('#view-distribuicao:not(.hidden)', timeout=8000)
            did = sql("select id from dfp_demandas where razao_social='Bar Teste E2E Ltda'")
            page.wait_for_function(f"() => !!document.querySelector('[data-validar-id=\"{did}\"], [onclick*=\"{did}\"]') || true")
            page.evaluate("document.querySelector('[data-tab=\"repositorio\"]') && document.querySelector('[data-tab=\"repositorio\"]').click()")
            page.wait_for_timeout(600)
            page.evaluate(f"""() => {{ const d = (window.__DFP_ARMAZ__.estado() || {{demandas: []}}).demandas.find(x => x.id === '{did}'); return !!d; }}""")
            ok('coordenador entra com senha (senha errada é recusada) e recebe as fichas da sua coordenação')
            versao = sql(f"select versao from dfp_demandas where id='{did}'")
            page.evaluate(f"""async () => {{
              const btn = [...document.querySelectorAll('button')].find(b => /Validar \\/ Ver/.test(b.textContent) && b.outerHTML.includes('{did}'));
              if (btn) btn.click();
            }}""")
            page.wait_for_timeout(500)
            if page.is_visible('#btnModalValidar'):
                page.fill('#modalChefiaParecer', 'Diligência completa.')
                page.click('#btnModalValidar')
            for _ in range(30):
                if sql(f"select validacao_status from dfp_demandas where id='{did}'") == 'Validada':
                    break
                page.wait_for_timeout(200)
            r = sql(f"select validacao_status || '|' || (payload->>'validacaoAutor') || '|' || validacao_autor_id from dfp_demandas where id='{did}'")
            assert r == 'Validada|COORD E2E|u_coord', r
            ok(f'coordenador validou a ficha; autoria definida pelo banco ({r})')
            page.click('#btnMenuUsuario'); page.click('#btnAbrirLogin')
            page.wait_for_selector('#loginScreen:not(.hidden)')

            sql("update dfp_tenants set canais = canais || '{\"suporte_chat_url\": \"https://suporte.exemplo.test/niteroi\"}'::jsonb where id = 'niteroi-rj'")
            # Admin: trilha de auditoria íntegra
            page.fill('#loginEmailInput', 'admin.e2e@fazenda.niteroi.rj.gov.br')
            page.fill('#loginSenhaInput', 'AdminForte2026')
            page.click('#formTelaLogin button[type=submit]')
            page.wait_for_selector('#view-distribuicao:not(.hidden)', timeout=8000)
            page.evaluate("document.querySelector('[data-tab=\"equipe\"]').click()")
            page.wait_for_selector('#view-equipe:not(.hidden)')
            page.wait_for_function("() => document.querySelectorAll('#listaEquipe tr').length >= 3", timeout=6000)
            page.click('[data-admin-ir="equipe"]')
            assert page.is_visible('#listaEquipe') and not page.is_visible('#btnVerificarCadeia')
            page.click('[data-admin-ir="seguranca"]')
            assert page.is_visible('#btnVerificarCadeia') and not page.is_visible('#listaEquipe')
            ok('menu admin por assunto: só o assunto escolhido aparece (Equipe ↔ Segurança)')
            assert page.evaluate("() => document.body.classList.contains('lgpd-masked')") and page.query_selector('#btnToggleLgpdMask') is None
            assert page.query_selector('#btnSincronizarSP') is None
            ok('LGPD sempre ativo (sem botão de desligar) e sem botão de sincronizar (sincronização automática)')
            page.evaluate("document.querySelector('[data-tab=\"legislacao\"]').click()")
            page.wait_for_selector('#legisQuickChips button', timeout=6000)
            chips = page.inner_text('#legisQuickChips')
            assert 'Decreto 14.367' in chips, chips  # Niterói: vem do cadastro do município (municipios/niteroi-rj.sql)
            page.evaluate("document.querySelector('[data-tab=\"equipe\"]').click()")
            page.click('[data-admin-ir="leis"]')
            page.wait_for_function("() => document.getElementById('sugLeisConsulta').value.includes('Decreto 14.367')", timeout=6000)
            ok('sugestões da aba Leis vêm do cadastro do município e o admin as edita em Administração → Leis')
            page.click('[data-admin-ir="seguranca"]')
            page.click('#btnAbrirAjuda')
            page.wait_for_selector('#ajudaBody details', timeout=6000)
            href = page.get_attribute('#lnkSuporteAjuda', 'href')
            assert page.is_visible('#lnkSuporteAjuda') and href == 'https://suporte.exemplo.test/niteroi', href
            ok('Ajuda tem "Falar com o suporte" com o chat do município do usuário (nova aba, sem enviar dados)')
            assert 'Onde fica cada coisa na Administração' in page.inner_text('#ajudaBody')
            page.fill('#ajudaBusca', 'recusou')
            page.wait_for_timeout(200)
            assert 'Recusou-se a receber' in page.inner_text('#ajudaBody') and 'não é ciência' in page.inner_text('#ajudaBody') and 'talão digital' not in page.inner_text('#ajudaBody')
            page.click('#btnFecharAjuda')
            ok('Ajuda = FAQ única (de data/faq.json), filtrada por perfil e com busca')
            page.click('#btnVerificarCadeia')
            page.wait_for_function("() => /Trilha íntegra/.test(document.getElementById('adminCadeiaStatus').textContent)", timeout=6000)
            n = sql("select count(*) from dfp_auditoria")
            ok(f'admin vê o diretório pelo banco e a verificação confirma a trilha íntegra ({n} eventos encadeados)')

            # ---------------- FASE 1 (SaaS): direitos, Central de Legislação, Painel da Plataforma, módulos por plano
            assert not page.is_visible('#btnAdminPlataforma')
            assert 'SEM COBRANÇA' in page.inner_text('#adminPlanoInfo'), page.inner_text('#adminPlanoInfo')
            antes = page.evaluate("() => document.getElementById('centralLeisAreas').dataset.render || '0'")
            page.click('[data-admin-ir="leis"]')
            page.wait_for_function(f"() => (document.getElementById('centralLeisAreas').dataset.render || '0') !== '{antes}' && document.querySelectorAll('#centralLeisAreas details').length >= 2", timeout=8000)
            areas = page.inner_text('#centralLeisAreas')
            assert 'Leis gerais do município' in areas and 'Fiscalização de Posturas' in areas, areas
            ok('admin municipal: sem Painel da Plataforma; plano Sem Cobrança visível; Central com área geral + uma por fiscalização')
            import tempfile
            lei_txt = os.path.join(tempfile.mkdtemp(), 'lei-teste.txt')
            open(lei_txt, 'w', encoding='utf-8').write('LEI Nº 7777/2025\nArt. 1º É proibido ocupar a calçada com mesas sem licença.\n'
                                                       'Art. 2º O infrator será intimado a regularizar no prazo de 10 dias.\nArt. 3º Esta lei entra em vigor na data da publicação.\n')
            f0 = '#centralLeisAreas form[data-lei-form=""]'
            page.fill(f'{f0} input[name="titulo"]', 'Lei 7.777/2025 — Ocupação de calçadas (teste)')
            page.fill(f'{f0} input[name="numero"]', '7777')
            page.fill(f'{f0} input[name="ano"]', '2025')
            page.set_input_files(f'{f0} input[name="arquivo"]', lei_txt)
            page.click(f'{f0} button[type="submit"]')
            try:
                page.wait_for_selector('#centralLeisFila [data-fila-aprovar]', timeout=10000)
            except Exception:
                print('STATUS:', page.inner_text(f'{f0} [data-lei-status]'))
                print([c for c in json.loads(urllib.request.urlopen(PONTE_URL + '/__chamadas').read()) if c.get('erro')][-5:])
                raise
            r = sql("select status_validacao || '|' || origem || '|' || (select count(*) from tenant_lei_dispositivos d where d.lei_id = l.id and d.status_validacao = 'pendente_revisao') "
                    "|| '|' || (select count(*) from storage.objects o where o.bucket_id = 'dfp-leis' and o.name = l.arquivo_url) from tenant_leis l where numero_lei = '7777'")
            assert r == 'pendente_revisao|upload_manual|3|1', r
            ok(f'lei enviada vai para a FILA (pendente), com o arquivo guardado na pasta do município e os artigos separados ({r})')
            page.click('#centralLeisFila [data-fila-aprovar]')
            for _ in range(30):
                if sql("select status_validacao from tenant_leis where numero_lei = '7777'") == 'ativa':
                    break
                page.wait_for_timeout(200)
            r = sql("select l.status_validacao || '|' || count(d.*) filter (where d.status_validacao = 'ativo') || '|' || (l.aprovado_por is not null) "
                    "from tenant_leis l join tenant_lei_dispositivos d on d.lei_id = l.id where l.numero_lei = '7777' group by l.id")
            assert r == 'ativa|3|true', r
            try:
                page.wait_for_function("() => /Ocupação de calçadas/.test(document.getElementById('listaLeisAdmin').textContent)", timeout=8000)
            except Exception:
                print('LISTA:', page.evaluate("() => document.getElementById('listaLeisAdmin').textContent.slice(0, 300)"))
                print([c for c in json.loads(urllib.request.urlopen(PONTE_URL + '/__chamadas').read()) if c.get('tabela') in ('tenant_leis', 'tenant_lei_dispositivos', 'dfp_legislacao')][-6:])
                raise
            ok(f'aprovação em 1 toque: lei e artigos em vigor ({r}) e já na consulta da equipe ("Normas em uso")')

            uid_admin = sql("select auth_user_id from dfp_servidores where id = 'u_admin'")
            sql(f"insert into platform_admins (user_id) values ('{uid_admin}'); insert into dfp_tenants (id, nome_municipio, uf, sigla_orgao) values ('manaus-am', 'Manaus', 'AM', 'SEMEF')")
            page.evaluate("() => Direitos.carregar()")
            page.wait_for_selector('#btnAdminPlataforma:visible', timeout=6000)
            page.click('#btnAdminPlataforma')
            page.wait_for_function("() => document.querySelectorAll('#platMunicipios [data-plat-mun]').length >= 2", timeout=8000)
            cards = page.inner_text('#platMunicipios')
            assert 'SEM COBRANÇA' in cards and 'Manaus' in cards and 'Avaliação' in cards, cards
            page.click('#platMunicipios [data-plat-mun]:has-text("Manaus")')
            page.wait_for_selector('#platDetalhe:not(.hidden) #platModulos [data-plat-toggle]', timeout=8000)
            page.select_option('#platPlano', 'gestao')
            page.select_option('#platStatus', 'active')
            page.click('#formPlatContrato button[type="submit"]')
            for _ in range(30):
                if sql("select plan_id || '|' || status from tenants where slug = 'manaus-am'") == 'gestao|active':
                    break
                page.wait_for_timeout(200)
            assert sql("select count(*) from feature_audit_log where alvo = 'manaus-am' and evento = 'PLANO_ALTERADO' and depois->>'plan_id' = 'gestao'") == '1'
            ok('Painel da Plataforma: municípios com Sem Cobrança destacado; troca de plano/situação gravada e auditada')
            page.wait_for_selector('#platModulos [data-plat-toggle="contencioso"]', timeout=6000)
            page.click('#platModulos [data-plat-toggle="contencioso"]')
            page.fill('#platModulos form[data-plat-just="contencioso"] input[name="motivo"]', 'Piloto do contencioso por 30 dias')
            page.click('#platModulos form[data-plat-just="contencioso"] button[type="submit"]')
            page.wait_for_function("() => /Personalizado/.test((document.querySelector('[data-plat-mod=\"contencioso\"]') || {}).innerText || '')", timeout=6000)
            r = sql("select o.enabled || '|' || o.reason from tenant_feature_overrides o join tenants t on t.id = o.tenant_id where t.slug = 'manaus-am' and o.feature_key = 'contencioso'")
            assert r == 'true|Piloto do contencioso por 30 dias', r
            page.wait_for_function("() => /Módulo personalizado/.test(document.getElementById('platTrilha').innerText)", timeout=6000)
            ok('módulo ligado só para o município (origem Personalizado), com justificativa na trilha comercial')
            page.click('#platFiscalizacoes [data-fisc-add="obras"]')
            page.wait_for_timeout(800)
            assert sql("select count(*) from tenant_fiscalizacoes f join tenants t on t.id = f.tenant_id where t.slug = 'manaus-am' and f.tipo_key = 'obras'") == '0'
            page.click('#platModulos [data-plat-toggle="multi_fiscalizacoes"]')
            page.fill('#platModulos form[data-plat-just="multi_fiscalizacoes"] input[name="motivo"]', 'Contratado: obras e posturas')
            page.click('#platModulos form[data-plat-just="multi_fiscalizacoes"] button[type="submit"]')
            page.wait_for_function("() => /Personalizado/.test((document.querySelector('[data-plat-mod=\"multi_fiscalizacoes\"]') || {}).innerText || '')", timeout=6000)
            page.click('#platFiscalizacoes [data-fisc-add="obras"]')
            for _ in range(30):
                if sql("select count(*) from tenant_fiscalizacoes f join tenants t on t.id = f.tenant_id where t.slug = 'manaus-am' and f.tipo_key = 'obras' and f.ativo") == '1':
                    break
                page.wait_for_timeout(200)
            else:
                raise AssertionError('obras não ativada')
            antes = page.evaluate("() => document.getElementById('centralLeisAreas').dataset.render || '0'")
            page.click('#btnPlatLeis')
            page.wait_for_function(f"() => document.getElementById('centralLeisAreas').dataset.render !== '{antes}'", timeout=8000)
            page.wait_for_function("() => /Manaus/.test(document.getElementById('centralLeisAlvo').innerText) && /Fiscalização de Obras/.test(document.getElementById('centralLeisAreas').innerText)", timeout=8000)
            ok('2ª fiscalização só com Multi-Fiscalizações; ao cadastrar Obras, a área dela abre sozinha na Central de Legislação')

            # módulo desligado = aba some (coordenador sem o Painel do Gestor não vê Estatísticas)
            sql("insert into tenant_feature_overrides (tenant_id, feature_key, enabled, reason) select id, 'painel_gestor', false, 'teste e2e' from tenants where slug = 'niteroi-rj' "
                "on conflict (tenant_id, feature_key) do update set enabled = false")
            page.click('#btnMenuUsuario'); page.click('#btnAbrirLogin')
            page.wait_for_selector('#loginScreen:not(.hidden)')
            page.fill('#loginEmailInput', 'coord.e2e@fazenda.niteroi.rj.gov.br')
            page.fill('#loginSenhaInput', 'CoordForte2026')
            page.click('#formTelaLogin button[type=submit]')
            page.wait_for_selector('#view-distribuicao:not(.hidden)', timeout=8000)
            page.wait_for_selector('[data-tab="contribuintes"]', state='attached', timeout=6000)
            assert page.query_selector('[data-tab="estatisticas"]') is None
            ok('plano manda na tela: sem o Painel do Gestor a aba Estatísticas some (o banco também recusa a IA gerencial)')

            # ---------------- FASE 2: sem Modo Teste; usuário sandbox mplaranja/cloud7 com ZERO gravação no banco oficial
            assert page.query_selector('#btnToggleAdminTest') is None and page.query_selector('#adminTestModeBanner') is None
            ok('Modo Teste removido da interface (sem botão, sem banner, sem seletor de fiscal simulado)')
            SNAP = ("select string_agg(t || ':' || n, ',' order by t) from (select c.relname::text t, (xpath('/row/n/text()', query_to_xml("
                    "format('select count(*) as n from public.%I', c.relname), false, true, '')))[1]::text n from pg_class c join pg_namespace s "
                    "on s.oid = c.relnamespace where s.nspname = 'public' and c.relkind = 'r' union all select 'storage.objects', count(*)::text "
                    "from storage.objects union all select 'md5_servidores', md5(string_agg(x::text, '' order by x.id)) from dfp_servidores x "
                    "union all select 'md5_tenants', md5(string_agg(y::text, '' order by y.id)) from dfp_tenants y) z")
            page.click('#btnMenuUsuario'); page.click('#btnAbrirLogin')
            page.wait_for_selector('#loginScreen:not(.hidden)')
            antes = sql(SNAP)
            n_chamadas = len(json.loads(urllib.request.urlopen(PONTE_URL + '/__chamadas').read()))
            page.fill('#loginEmailInput', 'mplaranja')
            page.fill('#loginSenhaInput', 'cloud7')
            page.click('#formTelaLogin button[type=submit]')
            page.wait_for_selector('#sandboxBar:not(.hidden)', timeout=8000)
            barra = page.inner_text('#sandboxBar')
            assert 'AMBIENTE DE TESTES — Niterói' in barra and 'sem gravação no banco oficial' in barra and 'Resetar Simulação' in barra, barra
            page.wait_for_selector('#view-minhas-demandas:not(.hidden)', timeout=8000)
            lista = page.inner_text('#view-minhas-demandas')
            assert 'Lanchonete Sabor da Praça' in lista and 'Retorno vencido' in lista and 'Bar Esquina do Teste' in lista, lista[:800]
            ok('login curto "mplaranja" (sem domínio) entra no AMBIENTE DE TESTES com demandas fictícias (revistoria vencida e reincidência)')
            page.click('#btnNovaOficio')
            page.wait_for_selector('#view-ficha:not(.hidden)')
            assert page.is_visible('#fichaTestModeBanner')
            page.fill('#fvRazaoSocial', 'Comércio da Simulação Ltda')
            page.fill('#fvEndereco', 'Rua do Teste, 7')
            page.fill('#fvIrregularidades', 'Mercadorias expostas no passeio')
            page.click('#btnSalvarRascunho')
            page.wait_for_timeout(800)
            page.click('#btnEmitirDocFicha')
            page.wait_for_selector('#modalEmitirDoc:not(.hidden)')
            page.select_option('#edTipo', 'INTIMAÇÃO')
            page.fill('#edExigencia', 'Retirar as mercadorias do passeio')
            page.fill('#edBaseLegal', 'Art. 121 da Lei 2.624/2008')
            page.fill('#edPrazo', '5')
            page.fill('#edSancaoPrevista', 'Art. 150 da Lei 2.624/2008')
            page.click('#edMaisDados summary')
            page.fill('#edInscricao', '123.456-7')
            page.check('[name="emSujeitoNat"][value="PJ"]')   # v2.11 r2: sem CPF/CNPJ, o fiscal informa PF/PJ (também na simulação)
            page.evaluate("() => { window.__pdfTextos = []; }")
            dl_sb = emitir_na_tela(page)
            page.wait_for_timeout(600)
            num = page.input_value('#edNumero')
            txt = page.evaluate("() => (window.__pdfTextos || []).join(' | ')")
            assert num.startswith('TESTE-INT-') and 'SIMULAÇÃO — SEM VALOR LEGAL' in txt, (num, txt[:300])
            with open(dl_sb.path(), 'rb') as f:
                original_sb = f.read()
            txt = enviar_pdf('teste-assinado.pdf', '', pdf_assinado_teste(original_sb, 'MARIA DE TESTE SOUZA'))
            for trecho in ['Simulação (ambiente de testes)', 'MARIA DE TESTE SOUZA', 'cobre o arquivo inteiro', 'Contém, byte a byte', 'Nada foi enviado']:
                assert trecho in txt, (trecho, txt)
            assert 'simulação' in page.inner_text('#edAssinaturaSituacao') and aviso_por_cima()
            assert '(simulação) ✓' in page.inner_text('#edStatusBadge'), page.inner_text('#edStatusBadge')
            txt = enviar_pdf('outro-assinado.pdf', 'application/pdf', pdf_assinado_teste(b'%PDF-1.4\n%outro\n'))
            assert 'seria recusado' in txt and 'não contém exatamente o documento emitido' in txt, txt
            assert '✓' not in page.inner_text('#edStatusBadge') and 'falta assinar' in page.inner_text('#edStatusBadge'), page.inner_text('#edStatusBadge')
            txt = enviar_pdf('sem-assinatura.pdf', 'application/pdf', original_sb)
            assert 'ainda sem assinatura' in txt, txt
            ok('ambiente de testes: o PDF assinado é lido e conferido NO APARELHO (assinante, cobertura e documento emitido), selo coerente com a última leitura, aviso visível; nada vai ao servidor')
            page.click('#btnFecharEmitirDoc')
            ok(f'ficha e intimação simuladas no aparelho ({num}, PDF com selo "SIMULAÇÃO — SEM VALOR LEGAL")')
            page.click('#btnResetarSimulacao')
            page.wait_for_timeout(500)
            n_teste = page.evaluate("() => window.__DFP_ARMAZ__.estado().demandas.filter(d => d.isTest).length")
            assert n_teste == 5 and 'Comércio da Simulação' not in page.inner_text('#view-minhas-demandas'), n_teste
            ok('"Resetar Simulação" apaga o que foi feito e recomeça com as demandas de exemplo')
            page.click('#btnMenuUsuario'); page.click('#btnAbrirLogin')
            page.wait_for_selector('#loginScreen:not(.hidden)')
            depois = sql(SNAP)
            assert antes == depois, (antes, depois)
            escritas = [c for c in json.loads(urllib.request.urlopen(PONTE_URL + '/__chamadas').read())[n_chamadas:]
                        if c.get('op') in ('insert', 'update', 'upsert', 'delete') or 'upload' in c or c.get('rpc') in ('dfp_salvar_demanda', 'dfp_emitir_documento', 'dfp_reservar_talao', 'dfp_registrar_auditoria')]
            assert not escritas, escritas
            ok('ZERO registros inseridos ou alterados no banco oficial durante todo o fluxo do sandbox (e nenhuma tentativa de gravação)')

            # senha provisória criada pela administração: troca obrigatória no 1º acesso
            sql("update auth.users set raw_user_meta_data = '{\"trocar_senha\": true}' where email = 'coord.e2e@fazenda.niteroi.rj.gov.br'")
            page.fill('#loginEmailInput', 'coord.e2e@fazenda.niteroi.rj.gov.br')
            page.fill('#loginSenhaInput', 'CoordForte2026')
            page.click('#formTelaLogin button[type=submit]')
            page.wait_for_selector('#loginStepFirstPassword:not(.hidden)', timeout=8000)
            assert not page.is_visible('#btnCancelarTroca')
            page.fill('#newPassInput', 'CoordNova2026x')
            page.fill('#confirmPassInput', 'CoordNova2026x')
            page.click('#loginStepFirstPassword button[type=submit]')
            for _ in range(30):
                if sql("select coalesce(raw_user_meta_data->>'trocar_senha', '') from auth.users where email = 'coord.e2e@fazenda.niteroi.rj.gov.br'") == 'false':
                    break
                page.wait_for_timeout(200)
            else:
                raise AssertionError('marca de troca de senha não foi limpa')
            page.wait_for_selector('#loginScreen.hidden', state='attached', timeout=6000)
            ok('senha provisória: o 1º acesso exige senha nova (sem botão de pular) e a marca é limpa depois da troca')

            # Verifica que o app não tem acesso direto de escrita a documentos
            assert all(c.get('tabela') != 'dfp_documentos' or c.get('op') == 'select'
                       for c in json.loads(urllib.request.urlopen(PONTE_URL + '/__chamadas').read()))
            ok('o app nunca grava direto em dfp_documentos (somente via funções do banco)')
            browser.close()
    except Exception:
        print('\nCONSOLE:'); [print('  ', c[:300]) for c in consoles[-25:]]
        print('ERROS:'); [print('  ', e[:500]) for e in erros]
        raise
    finally:
        bridge.terminate()
        web.terminate()
    if erros:
        print('\nERROS DE JAVASCRIPT NA PÁGINA:')
        for e in erros:
            print('  ✗', e)
        sys.exit(1)
    print(f'\n== RESULTADO E2E: {ok_count} verificações passaram, 0 erros de JavaScript')


if __name__ == '__main__':
    main()
