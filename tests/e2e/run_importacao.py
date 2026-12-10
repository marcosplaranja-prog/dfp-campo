#!/usr/bin/env python3
"""v2.14 — IMPORTAÇÃO 1 CLIQUE DE DEMANDAS (SEI LESTE / Colab) na Nova Demanda, pela ponte (Postgres local com TODAS as migrações
até a 0300 e a RLS real). Celular 360x740 e 412x915. Cobre:
  • Ctrl+V no cartão: prévia com a origem detectada, cada campo com a confiança, "Aplicar"/desmarcar; o que o usuário JÁ digitou
    não é sobrescrito sem mostrar (desmarcado, com "Você já digitou"); o denunciante pessoa física fica de fora (lista "Não importado");
    aviso de duplicidade (mesma referência no aparelho e documentos já emitidos para o mesmo CNPJ no servidor); cadastro grava CNPJ e
    a origem da importação, NUNCA o texto bruto;
  • colagem comum num campo continua normal; texto ruim → "Nada para aplicar" (Aplicar desabilitado); arrastar e soltar (Colab com
    coordenadas); conteúdo malicioso aparece como texto (sem XSS);
  • "Colar e preencher" (área de transferência) e o código do favorito (javascript:, só abre o DFP);
  • "Buscar no SEI" só aparece com o conector no agente/direto liberado para consulta; progresso enquanto o agente responde
    (a cada 2,5 s); resultado do servidor com o interessado PJ (CNPJ) como Razão Social e o PF omitido;
  • favorito: #importar= (e o antigo #nova-sei=) com o usuário logado e ANTES do login (processa ao entrar); fragmento apagado da URL;
    fiscal recebe a orientação de que importar é da chefia;
  • compartilhar do celular (Web Share Target): service worker de verdade recebe o POST ./compartilhar, o app lê, apaga o cache e
    mostra a prévia; o manifest declara o share_target;
  • nenhum erro de JavaScript. Todos os dados são fictícios.
Capturas em build/capturas-importacao/. Uso: PGHOST=/tmp PGPORT=5433 PGUSER=postgres python3 tests/e2e/run_importacao.py"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unicodedata
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run_e2e as R  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

COORD, SENHA_C = 'coord.e2e@fazenda.niteroi.rj.gov.br', 'CoordImport2026'
FISCAL, SENHA_F = 'fiscal.e2e@fazenda.niteroi.rj.gov.br', 'FiscalImport2026'
CAPT = os.environ.get('DFP_CAPTURAS') or os.path.join(R.RAIZ, 'build', 'capturas-importacao')
APP = R.APP_URL + '/index.html'
PONTE = R.PONTE_URL
PORTA_SW = int(os.environ.get('DFP_E2E_PORTA_SW_IMPORTACAO', '8862'))
PORTA_TERCEIRO = int(os.environ.get('DFP_E2E_PORTA_TERCEIRO', '8863'))
CELULAR = {'width': 360, 'height': 740}
CELULAR_G = {'width': 412, 'height': 915}
VERSAO = re.search(r"const VERSAO_PADRAO = \{ versao: '([0-9.]+)' \}", open(os.path.join(R.APP, 'index.html'), encoding='utf-8').read()).group(1)

TEXTO_SEI = """SEI - Pesquisa Pública
Processo:\tNIT-050133/000921/2026
Tipo:\tFiscalização de Posturas: Denúncia
Interessados:\tMaria Fictícia da Silva
Bar Fictício Estrela Ltda - CNPJ 11.222.333/0001-81
Endereço: Rua Inventada Sigma, 410 - Ingá
Especificação: Denúncia de Maria Fictícia da Silva, moradora da Rua das Acácias Fictícias, 12 apto 202, tel (21) 99876-5432: mesas na calçada todas as noites"""
TEXTO_COLAB = """Colab Gov
Solicitação #4829173
Categoria: Ordem Pública
Endereço: Rua Exemplo Beta, 45 - Ingá, Niterói - RJ, 24210-000
Latitude: -22.9031
Longitude: -43.1265
Descrição: Meu nome é Pedro Fictício Lima, moro na Rua Exemplo Beta 47 apto 301. Mesas do Bar do Zé Imaginário na calçada <img src=x onerror="window.__xss=1">
Cidadão: Pedro Fictício"""
# revisão 2.14 (P1): duas importações seguidas — A (Colab com CNPJ e coordenadas) e B (outro estabelecimento, sem CNPJ e sem mapa)
TEXTO_A = """Colab Gov
Solicitação #5550001
Categoria: Ordem Pública
Endereço: Rua Exemplo Beta, 45 - Ingá, Niterói - RJ
Latitude: -22.9031
Longitude: -43.1265
Descrição: Bar Fictício Estrela Ltda CNPJ 11.222.333/0001-81 com mesas na calçada"""
TEXTO_B = "Processo NIT-050133/000960/2026\nInteressados: Padaria Fictícia Nova Ltda\nEndereço: Rua Inventada Teta, 99 - Fonseca"


def sem_acento(t):
    """comparação LGPD sem acento e sem caixa (revisão 2.14: 'João' escapava de uma conferência por 'JOAO')"""
    return unicodedata.normalize('NFD', str(t)).encode('ascii', 'ignore').decode().lower()


def sem_dados_do_denunciante(texto, *nomes):
    t = sem_acento(texto)
    return [n for n in nomes if sem_acento(n) in t]


def preparar():
    R.preparar_banco()
    R.sql(f"""update dfp_tenants set demonstracao = true where id = 'niteroi-rj';
      insert into auth.users (email) values ('{FISCAL}');
      insert into dfp_demandas (id, tenant_id, status, fiscal_id, coordenacao, razao_social, bairro, payload) values
        ('dm_imp_existe', 'niteroi-rj', 'Em atendimento', 'u_fiscal', 'Licenciamento', 'Bar Antigo da Referência', 'Ingá',
         '{{"id": "dm_imp_existe", "fiscalId": "u_fiscal", "status": "Em atendimento", "referencia": "NIT-050133/000921/2026", "razaoSocial": "Bar Antigo da Referência",
           "endereco": "Rua Antiga, 1", "bairro": "Ingá", "canal": "Processo", "tipoAcao": "1ª Diligência", "cnpj": "98.765.432/0001-98",
           "lat": -22.895, "lng": -43.12, "geoInfo": "GPS do aparelho do fiscal",
           "notificado": true, "notificadoNum": "NOT-2026-0100"}}');
      set session_replication_role = replica;
      insert into dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome,
                                  razao_social, cnpj, endereco, data_fato, emitido_em, payload, assinatura_meio, entrega_situacao, pdf_path, hash_pdf_sha256)
      values ('d_imp_alvo', 'niteroi-rj', 'NOTIFICAÇÃO', 2026, 901, 'NOT-2026-0901', 'IMPT00901', 'ASSINADO', 'u_fiscal', 'FISCAL E2E',
              'Bar Fictício Estrela Ltda', '11.222.333/0001-81', 'Rua Inventada Sigma, 410 - Ingá', current_date - 30, now() - interval '30 days',
              '{{}}', 'GOVBR', 'CIENTE', 'niteroi-rj/2026/NOT-2026-0901_d_imp_alvo.pdf', repeat('2', 64));
      set session_replication_role = origin;""")


def ligar_sei_pull():
    """conector do SEI no agente com o contrato do WSDL conferido (o que libera a consulta)"""
    R.sql("""insert into dfp_conectores (id, tenant_id, tipo, nome, sistema, modo, ativo, config) values
      ('con_imp_sei', 'niteroi-rj', 'SEI', 'SEI LESTE (teste)', 'SEI', 'PULL', true, '{"instancia_nome": "SEI LESTE", "url_ws": "https://sei-leste.exemplo.test/sei/ws/SeiWS.php",
        "orgao": {"sigla": "NIT"}, "numeracao": {"preset": "SEI_LESTE"}, "unidade_geradora": {"id": "110000001", "sigla": "NIT/SMF/FIPO"},
        "contrato_wsdl_sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "contrato_verificado_em": "2026-12-01T10:00:00-03:00"}')""")


def agente_sei(parar):
    """agente do município simulado: responde à busca no SEI ~3 s depois do pedido (pull → ack → retorno sei.processo_consultado)"""
    while not parar.is_set():
        try:
            q = R.sql("select id from dfp_sei_consultas where situacao = 'PENDENTE' order by solicitado_em limit 1")
            if q:
                time.sleep(3)
                v = json.loads(R.sql("select coalesce(jsonb_agg(x), '[]') from public.dfp_srv_fila_pull('con_imp_sei', 20) x"))
                if v:
                    R.sql("select public.dfp_srv_fila_ack('con_imp_sei', $j$" + json.dumps([{'evento_uuid': x['evento_uuid'], 'status': 'ENTREGUE'} for x in v]) + "$j$::jsonb)")
                for x in v:
                    if x['evento'] != 'sei.processo_consultar':
                        continue
                    env = {'versao': 2, 'evento_uuid': R.sql('select gen_random_uuid()'), 'em_resposta_a': x['evento_uuid'], 'evento': 'sei.processo_consultado',
                           'ocorrido_em': '2026-12-02T10:00:00-03:00', 'tenant_id': 'niteroi-rj',
                           'dados': {'existe': True, 'protocolo_formatado': x['dados']['protocolo'],
                                     'especificacao': 'Denúncia de João Fictício, CPF 529.982.247-25, sobre bar com mesas no passeio',
                                     'interessados': [{'nome': 'JOAO FICTICIO', 'cpf': '52998224725'}, {'nome': 'BAR DO EXEMPLO LTDA', 'cnpj': '32.165.498/0001-39'}],
                                     'tipo_procedimento': {'id': '100', 'nome': 'Denúncia: posturas'}, 'assuntos': [{'codigo': '01.02', 'descricao': 'Posturas'}],
                                     'observacoes': [{'descricao': 'Reiteração da denúncia', 'unidade': {'sigla': 'NIT/OUV'}}],
                                     'unidades_abertas': [{'sigla': 'NIT/SMF/FIPO', 'descricao': 'Fiscalização de Posturas'}],
                                     'andamento_geracao': {'data_hora': '20/11/2026 09:00:00', 'unidade': {'sigla': 'NIT/OUV'}}}}
                    R.sql("select public.dfp_srv_integracao_retorno('con_imp_sei', $j$" + json.dumps(env) + "$j$::jsonb)")
        except Exception:  # noqa: BLE001 — o teste confere o resultado na tela
            pass
        parar.wait(0.5)


def ponte(caminho, corpo):
    req = urllib.request.Request(PONTE + caminho, data=json.dumps(corpo).encode(), method='POST', headers={'Content-Type': 'application/json'})
    return json.loads(urllib.request.urlopen(req).read() or b'{}')


def captura(page, nome, alvo=None):
    os.makedirs(CAPT, exist_ok=True)
    page.evaluate("() => { const t = document.getElementById('toastContainer'); if (t) t.innerHTML = ''; }")
    if alvo:
        page.eval_on_selector(alvo, "e => e.scrollIntoView({ block: 'start' })")
        page.evaluate("() => window.scrollBy(0, -12)")
    page.wait_for_timeout(250)
    page.screenshot(path=os.path.join(CAPT, f'{nome}.png'), full_page=False)


COLAR = """([sel, texto, html]) => { const dt = new DataTransfer(); dt.setData('text/plain', texto); if (html) dt.setData('text/html', html);
  const ev = new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true });
  document.querySelector(sel).dispatchEvent(ev); return ev.defaultPrevented; }"""
SOLTAR = """([sel, texto]) => { const dt = new DataTransfer(); dt.setData('text/plain', texto); const alvo = document.querySelector(sel);
  for (const tipo of ['dragenter', 'dragover', 'drop']) alvo.dispatchEvent(new DragEvent(tipo, { dataTransfer: dt, bubbles: true, cancelable: true })); }"""
CAMPOS = "() => Object.fromEntries([...document.querySelectorAll('#ndImportCampos [data-imp-campo]')].map((c) => [c.dataset.impCampo, c.checked]))"


def main():
    preparar()
    bridge = subprocess.Popen([sys.executable, '-I', os.path.join(R.E2E, 'bridge.py'), R.DB, str(R.PORTA_PONTE)], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    bridge.stdout.readline()
    web = subprocess.Popen([sys.executable, '-m', 'http.server', str(R.PORTA_APP), '--bind', '127.0.0.1', '--directory', R.APP],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    # cópia do app para o service worker de verdade (compartilhar do celular): config apontando para a ponte, cliente Supabase simulado
    copia = tempfile.mkdtemp(prefix='dfp-share-')
    shutil.copytree(R.APP, copia, dirs_exist_ok=True)
    with open(os.path.join(copia, 'config.js'), 'w', encoding='utf-8') as f:
        f.write(f"window.DFP_CONFIG={{supabaseUrl:'{PONTE}',supabaseAnonKey:'sb_publishable_teste',ambiente:'producao',tenantPadrao:'niteroi-rj',"
                f"dominioEmail:'fazenda.niteroi.rj.gov.br',validacaoBaseUrl:'https://dfp.niteroi.rj.gov.br/',versao:'{VERSAO}',libs:{{}},sri:{{}}}};")
    shutil.copy(os.path.join(R.E2E, 'fake-supabase.js'), os.path.join(copia, 'vendor', 'supabase.js'))
    web_sw = subprocess.Popen([sys.executable, '-m', 'http.server', str(PORTA_SW), '--bind', '127.0.0.1', '--directory', copia],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    # revisão 2.14: "site de terceiro" (localhost:8863 ≠ 127.0.0.1:8862) que tenta mandar uma denúncia pronta para o DFP por POST
    terceiro = tempfile.mkdtemp(prefix='dfp-terceiro-')
    with open(os.path.join(terceiro, 'index.html'), 'w', encoding='utf-8') as f:
        f.write(f"""<!doctype html><meta charset=utf-8><title>site qualquer</title>
<form id=f method=POST enctype="multipart/form-data" action="http://127.0.0.1:{PORTA_SW}/compartilhar">
<input name=title value="Denúncia"><textarea name=text>Colab Gov\nSolicitação #7770001\nDescrição: Bar Fictício Alvo Ltda CNPJ 11.222.333/0001-81</textarea><input name=url value=""></form>
<script>document.getElementById('f').submit()</script>""")
    web_t = subprocess.Popen([sys.executable, '-m', 'http.server', str(PORTA_TERCEIRO), '--bind', '127.0.0.1', '--directory', terceiro],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(0.8)
    for e, s in [(COORD, SENHA_C), (FISCAL, SENHA_F)]:
        ponte('/__senha', {'email': e, 'password': s})
    parar = threading.Event()
    agente = threading.Thread(target=agente_sei, args=(parar,), daemon=True)
    erros = []
    try:
        with sync_playwright() as p:
            b = p.chromium.launch(**({'executable_path': R.CHROME} if R.CHROME else {}), args=['--no-sandbox'])

            def nova_pagina(ctx):
                page = ctx.new_page()
                page.on('pageerror', lambda e: erros.append(f'pageerror: {e}'))
                page.on('console', lambda m: erros.append(f"console: {m.text} {(m.location or {}).get('url', '')}") if m.type == 'error' else None)
                page.on('dialog', lambda d: d.accept())
                return page

            def contexto(vp=CELULAR, sw=False, base=R.APP_URL):
                ctx = b.new_context(service_workers='allow' if sw else 'block', viewport=vp, has_touch=True, is_mobile=True, device_scale_factor=2)
                if sw:
                    ctx.route(lambda u: not (u.startswith('http://127.0.0.1') or u.startswith(f'http://localhost:{PORTA_TERCEIRO}')), lambda r: r.fulfill(status=200, body='', content_type='application/javascript'))
                else:
                    R.rotas(ctx, PONTE)
                ctx.grant_permissions(['clipboard-read', 'clipboard-write'], origin=base)
                return ctx

            def login(page, email, senha, url=APP):
                page.goto(url)
                page.fill('#loginEmailInput', email)
                page.fill('#loginSenhaInput', senha)
                page.click('#formTelaLogin button[type=submit]')
                page.wait_for_selector('.view-section:not(.hidden)', timeout=15000)
                page.wait_for_timeout(500)

            def nova_demanda(page):
                if page.is_hidden('#novaDemandaCard'):
                    page.locator('[data-tab="distribuicao"]:visible').first.click()
                    page.click('#btnNovaDemandaToggle')
                page.wait_for_selector('#novaDemandaCard:not(.hidden)')

            def previa(page):
                page.wait_for_selector('#ndImportPrevia:not(.hidden)', timeout=15000)
                return page.inner_text('#ndImportPrevia')

            # ============================================================ 1. colar no cartão (Ctrl+V): prévia, confiança, LGPD, duplicidade
            ctx = contexto()
            page = nova_pagina(ctx)
            login(page, COORD, SENHA_C)
            nova_demanda(page)
            page.click('#btnImportarMais')
            page.wait_for_selector('#painelImportSei:not(.hidden)')
            page.wait_for_timeout(800)
            assert page.is_hidden('#ndBuscaSeiBox'), 'sem conector do SEI liberado para consulta, "Buscar no SEI" não aparece'
            assert page.get_attribute('#lnkFavoritoDfp', 'href').startswith('javascript:')
            page.click('#btnFecharPainelSei')
            page.fill('#ndRazaoSocial', 'Bar Digitado Pelo Usuário')
            prevenido = page.evaluate(COLAR, ['#novaDemandaCard h3', TEXTO_SEI, ''])
            assert prevenido, 'colagem de importação é interceptada'
            txt = previa(page)
            assert 'Detectado: SEI' in txt and 'NIT-050133/000921/2026' in txt and 'Bar Fictício Estrela Ltda' in txt, txt
            assert 'Você já digitou: “Bar Digitado Pelo Usuário”' in txt and 'Maria Fictícia' not in txt, txt
            assert 'Não importado para proteger o cidadão (2)' in txt and 'retirados do resumo' in page.text_content('#ndImportDescartados'), txt
            marcados = page.evaluate(CAMPOS)
            assert marcados['referencia'] and marcados['endereco'] and marcados['bairro'] and marcados['cnpj'], marcados
            # revisão 2.14 (P1 LGPD): a Especificação é texto livre — vem DESMARCADA, com aviso, e sem nome/endereço/apto/telefone de quem denunciou
            assert marcados['obsCoord'] is False, marcados
            assert 'pode conter dados de quem denunciou' in page.text_content('#ndImportCampos li[data-imp-revisar]'), txt
            vazou = sem_dados_do_denunciante(page.text_content('#ndImportPrevia'), 'Maria', 'Silva', 'Acacias', 'apto 202', '99876')
            assert not vazou, ('LGPD', vazou)
            assert marcados['canal'] is False and 'Igual ao que já está no formulário' in txt, 'canal já é "Processo": nada a mudar'
            assert marcados['razaoSocial'] is False, 'o que o usuário digitou não é sobrescrito sem ele marcar'
            confs = page.eval_on_selector_all('#ndImportCampos li', 'els => els.map(e => e.textContent.replace(/\\s+/g, " "))')
            assert any('Nº do processo / referência' in c and 'confiança alta' in c for c in confs), confs
            page.wait_for_function("() => /Já existe demanda com a referência NIT-050133\\/000921\\/2026/.test(document.getElementById('ndImportDuplicidade').textContent)"
                                   " && /documento\\(s\\) fiscal\\(is\\) já emitido\\(s\\) para o mesmo alvo/.test(document.getElementById('ndImportDuplicidade').textContent)", timeout=10000)
            curtos = page.evaluate("""() => [...document.querySelectorAll('#ndImportPrevia button, #ndImportPrevia label')].filter((e) => e.offsetParent)
                .map((e) => [e.textContent.trim().slice(0, 30), Math.round(e.getBoundingClientRect().height)]).filter((x) => x[1] < 44)""")
            assert not curtos, curtos
            captura(page, '01-previa-colar-sei-360', '#ndImportPrevia')
            page.uncheck('#ndImportCampos [data-imp-campo="prioridade"]')
            page.check('#ndImportCampos [data-imp-campo="obsCoord"]')   # a chefia revisou e aceita o resumo (já sem dados pessoais)
            page.click('#btnImportAplicar')
            page.wait_for_selector('#ndImportPrevia', state='hidden')
            vals = page.evaluate("() => Object.fromEntries(['ndReferencia', 'ndCanal', 'ndRazaoSocial', 'ndEndereco', 'ndBairro', 'ndPrioridade', 'ndObsCoord'].map((i) => [i, document.getElementById(i).value]))")
            assert vals['ndReferencia'] == 'NIT-050133/000921/2026' and vals['ndCanal'] == 'Processo' and vals['ndRazaoSocial'] == 'Bar Digitado Pelo Usuário', vals
            assert vals['ndEndereco'] == 'Rua Inventada Sigma, 410 - Ingá' and vals['ndBairro'] == 'Ingá' and vals['ndPrioridade'] == 'Normal', vals
            assert 'Fiscalização de Posturas: Denúncia' in vals['ndObsCoord'] and 'Denúncia de [nome]' in vals['ndObsCoord'], vals
            assert not sem_dados_do_denunciante(vals['ndObsCoord'], 'Maria', 'Silva', 'Acacias', 'apto 202', '99876'), vals['ndObsCoord']
            R.ok('Ctrl+V no cartão: prévia com origem e confiança por campo; o digitado não é sobrescrito; denunciante PF fora; duplicidade (aparelho e servidor); alvos ≥ 44 px; aplicar respeita o desmarcado')
            page.select_option('#ndFiscal', 'u_fiscal')
            page.click('#formNovaDemanda button[type=submit]')
            page.wait_for_selector('#novaDemandaCard', state='hidden', timeout=10000)
            for _ in range(60):
                linha = R.sql("select payload::text from dfp_demandas where payload->>'razaoSocial' = 'Bar Digitado Pelo Usuário'")
                if linha:
                    break
                page.wait_for_timeout(300)
            pl = json.loads(linha)
            assert pl['cnpj'] == '11.222.333/0001-81' and pl['origemImportacao']['fonte'] == 'SEI' and pl['origemImportacao']['entrada'] == 'colar', pl
            assert not sem_dados_do_denunciante(linha, 'Maria', 'Acacias', '99876') and 'Pesquisa Pública' not in linha and 'texto' not in pl.get('origemImportacao', {}), linha
            R.ok('cadastro: CNPJ e a origem da importação vão para a demanda; nem o texto bruto nem o nome/endereço/telefone do cidadão são guardados')

            # ---------------- revisão 2.14 (P1): importação A e depois B no MESMO formulário → B não herda CNPJ, local nem origem de A
            nova_demanda(page)
            page.evaluate(COLAR, ['#novaDemandaCard h3', TEXTO_A, ''])
            previa(page)
            page.click('#btnImportAplicar')
            page.wait_for_selector('#ndImportExtras:not(.hidden)')
            ext = page.inner_text('#ndImportExtras')
            assert '11.222.333/0001-81' in ext and 'Local informado' in ext and '5550001' in ext, ext
            page.evaluate(COLAR, ['#novaDemandaCard h3', TEXTO_B, ''])
            previa(page)
            page.click('#btnImportAplicar')
            page.wait_for_selector('#ndImportPrevia', state='hidden')
            ext = page.inner_text('#ndImportExtras')
            assert '11.222.333' not in ext and 'Local informado' not in ext and 'NIT-050133/000960/2026' in ext, ext
            page.select_option('#ndFiscal', 'u_fiscal')
            page.click('#formNovaDemanda button[type=submit]')
            page.wait_for_selector('#novaDemandaCard', state='hidden', timeout=10000)
            for _ in range(60):
                linha = R.sql("select payload::text from dfp_demandas where payload->>'razaoSocial' = 'Padaria Fictícia Nova Ltda'")
                if linha:
                    break
                page.wait_for_timeout(300)
            pl = json.loads(linha)
            assert not pl.get('cnpj') and pl.get('lat') is None and pl.get('lng') is None and 'localInformado' not in pl, pl
            assert pl['origemImportacao']['idExterno'] == 'NIT-050133/000960/2026', pl['origemImportacao']
            # A cadastrada: o CNPJ vai; a coordenada do Colab é só "local informado" (nunca lat/lng = GPS da vistoria)
            nova_demanda(page)
            page.evaluate(COLAR, ['#novaDemandaCard h3', TEXTO_A, ''])
            previa(page)
            page.click('#btnImportAplicar')
            page.wait_for_selector('#ndImportPrevia', state='hidden')
            page.select_option('#ndFiscal', 'u_fiscal')
            page.click('#formNovaDemanda button[type=submit]')
            page.wait_for_selector('#novaDemandaCard', state='hidden', timeout=10000)
            for _ in range(60):
                linha = R.sql("select payload::text from dfp_demandas where payload->'origemImportacao'->>'idExterno' = '5550001'")
                if linha:
                    break
                page.wait_for_timeout(300)
            pa = json.loads(linha)
            assert pa['cnpj'] == '11.222.333/0001-81' and pa.get('lat') is None and pa['localInformado']['lat'] == -22.9031 and pa['localInformado']['fonte'] == 'Colab', pa
            page.eval_on_selector(f'[data-open-ficha="{pa["id"]}"]', 'b => b.click()')
            page.wait_for_selector('#view-ficha:not(.hidden)', timeout=10000)
            assert page.input_value('#fvLat') == '' and page.input_value('#fvLng') == '', 'a coordenada do cidadão não vira o GPS da vistoria'
            assert page.is_visible('#fichaLocalInformado') and '-22.903100' in page.get_attribute('#fichaLocalInformado', 'href')
            page.locator('[data-tab="distribuicao"]:visible').first.click()
            # "Criar Retorno" de OUTRA demanda com uma importação aplicada no formulário: o retorno herda só da demanda de origem
            nova_demanda(page)
            page.evaluate(COLAR, ['#novaDemandaCard h3', TEXTO_A, ''])
            previa(page)
            page.click('#btnImportAplicar')
            page.wait_for_selector('#ndImportExtras:not(.hidden)')
            page.wait_for_selector('[data-criar-retorno="dm_imp_existe"]', state='attached', timeout=10000)
            page.eval_on_selector('[data-criar-retorno="dm_imp_existe"]', 'b => b.click()')
            page.wait_for_function("() => window.__DFP_ARMAZ__.estado().demandas.some((x) => x.id.startsWith('d_ret_'))", timeout=10000)
            ret = page.evaluate("""() => window.__DFP_ARMAZ__.estado().demandas.filter((x) => x.id.startsWith('d_ret_'))
                .map((d) => ({ razao: d.razaoSocial, cnpj: d.cnpj, lat: d.lat, origem: d.origemImportacao || null, local: d.localInformado || null }))""")
            assert ret == [{'razao': 'Bar Antigo da Referência', 'cnpj': '98.765.432/0001-98', 'lat': -22.895, 'origem': None, 'local': None}], ret
            page.click('#btnCancelarNovaDemanda')
            R.ok('duas importações seguidas: B não herda CNPJ/local/origem de A (o que vai fica à vista no formulário); a coordenada do Colab é só "local informado" '
                 '(a ficha não ganha GPS); "Criar Retorno" nunca recebe nada da importação')

            # colagem comum num campo continua normal; texto ruim; arrastar e soltar (Colab) com conteúdo malicioso
            nova_demanda(page)
            assert page.evaluate(COLAR, ['#ndEndereco', 'Rua Exemplo, 10', '']) is False and page.is_hidden('#ndImportPrevia')
            # revisão 2.14 (P2): orientação longa e nº do processo colados num campo são colagem NORMAL (antes abriam a prévia)
            orient = 'Verificar licença de mesas e cadeiras no passeio, faixa amarela e horário de funcionamento do estabelecimento'
            assert page.evaluate(COLAR, ['#ndObsCoord', orient, '']) is False and page.is_hidden('#ndImportPrevia') and page.is_hidden('#ndOfertaImportar')
            assert page.evaluate(COLAR, ['#ndReferencia', 'NIT-050133/000999/2026', '']) is False and page.is_hidden('#ndImportPrevia')
            # a tela inteira do SEI colada num campo: colagem normal + oferta (não bloqueante) de importar
            page.fill('#ndReferencia', 'ABC')
            assert page.evaluate(COLAR, ['#ndReferencia', TEXTO_B, '']) is False and page.is_hidden('#ndImportPrevia')
            page.wait_for_selector('#ndOfertaImportar:not(.hidden)')
            page.click('#btnOfertaImportar')
            txt = previa(page)
            assert 'Padaria Fictícia Nova Ltda' in txt and page.input_value('#ndReferencia') == 'ABC', txt
            page.click('#btnImportDescartar')
            page.wait_for_selector('#ndImportPrevia', state='hidden')
            page.fill('#ndReferencia', '')
            page.evaluate(COLAR, ['#novaDemandaCard h3', 'Bom dia!\nSegue em anexo conforme combinado.\nAbraços', ''])
            txt = previa(page)
            assert 'Nada para aplicar' in txt and 'Não reconheci dados de demanda' in txt and page.is_disabled('#btnImportAplicar'), txt
            page.click('#btnImportDescartar')
            page.wait_for_selector('#ndImportPrevia', state='hidden')
            page.evaluate(SOLTAR, ['#formNovaDemanda', TEXTO_COLAB])
            txt = previa(page)
            assert 'Detectado: Colab' in txt and 'Colab #4829173' in txt and 'Local informado na origem' in txt and '-22.90310' in txt, txt
            assert page.evaluate("() => window.__xss") is None and page.locator('#ndImportPrevia img').count() == 0
            # revisão 2.14 (P1 LGPD, caminho Colab): "meu nome é", "moro na … apto" saem; o relato vem desmarcado, com aviso
            assert not sem_dados_do_denunciante(page.text_content('#ndImportPrevia'), 'Pedro', 'Lima', 'apto 301', 'Beta 47'), page.text_content('#ndImportPrevia')
            assert page.evaluate(CAMPOS)['obsCoord'] is False and 'Bar do Zé Imaginário' in txt
            captura(page, '02-previa-arrastar-colab-360', '#ndImportPrevia')
            page.click('#btnImportDescartar')
            R.ok('colagem curta num campo continua normal; texto ruim → "Nada para aplicar" (Aplicar desabilitado); arrastar e soltar do Colab com coordenadas; conteúdo malicioso só como texto')

            # "Colar e preencher" (área de transferência) e o código do favorito
            page.evaluate("t => navigator.clipboard.writeText(t)", 'Processo NIT-050133/000930/2026\nInteressados: Lanchonete Fictícia Aurora Ltda\nEndereço: Rua Inventada Teta, 77 - Fonseca')
            page.click('#btnColarSei')
            txt = previa(page)
            assert 'NIT-050133/000930/2026' in txt and 'Lanchonete Fictícia Aurora Ltda' in txt and 'Fonseca' in txt, txt
            page.click('#btnImportDescartar')
            page.click('#btnImportarMais')
            page.click('#painelImportSei summary')
            page.click('#btnCopiarBookmarklet')
            page.wait_for_timeout(500)
            fav = page.evaluate("() => navigator.clipboard.readText()")
            assert fav.startswith('javascript:') and '%23importar%3D' in fav and 'fetch(' not in urllib.parse.unquote(fav), fav[:80]
            R.ok('"Colar e preencher" lê a área de transferência; o código do favorito (javascript:) só abre o DFP com #importar=, sem pedir nada ao SEI')
            ctx.close()

            # ============================================================ 2. Buscar no SEI (conector no agente liberado para consulta)
            ligar_sei_pull()
            agente.start()
            ctx = contexto(CELULAR_G)
            page = nova_pagina(ctx)
            login(page, COORD, SENHA_C)
            nova_demanda(page)
            page.click('#btnImportarMais')
            page.wait_for_selector('#ndBuscaSeiBox:not(.hidden)', timeout=10000)
            page.fill('#ndBuscaSeiNumero', 'RSD-020115/001134/2026')
            page.click('#btnBuscarSei')
            page.wait_for_selector('#ndBuscaSeiMsg:not(.hidden):has-text("outro órgão")', timeout=10000)
            page.fill('#ndBuscaSeiNumero', 'NIT-050133/001234/2026')
            page.click('#btnBuscarSei')
            page.wait_for_selector('#ndBuscaSeiProgresso:not(.hidden)', timeout=10000)
            assert page.is_disabled('#btnBuscarSei') and 'Buscando' in page.inner_text('#btnBuscarSei')
            page.wait_for_function("() => /Consultando o SEI/.test(document.getElementById('ndBuscaSeiTexto').textContent)", timeout=10000)
            captura(page, '03-buscar-no-sei-progresso-412', '#ndBuscaSeiBox')
            txt = previa(page)
            assert 'Dados do SEI' in txt and 'NIT-050133/001234/2026' in txt and 'BAR DO EXEMPLO LTDA' in txt and '32.165.498/0001-39' in txt, txt
            # revisão 2.14 (P1 LGPD, caminho Buscar no SEI): comparação SEM acento ("João" ≠ "JOAO" deixava passar o vazamento)
            assert not sem_dados_do_denunciante(page.text_content('#ndImportPrevia'), 'Joao', '529.982.247-25'), page.text_content('#ndImportPrevia')
            assert 'joao' not in sem_acento(txt) and page.evaluate(CAMPOS)['obsCoord'] is False, txt
            assert 'Não importado para proteger o cidadão' in txt and 'interessado(s) pessoa física' in page.text_content('#ndImportDescartados')
            assert R.sql("select count(*) from dfp_sei_consultas where situacao = 'CONCLUIDA'") == '1'
            captura(page, '04-previa-dados-do-sei-412', '#ndImportPrevia')
            page.click('#btnImportAplicar')
            assert page.input_value('#ndRazaoSocial') == 'BAR DO EXEMPLO LTDA' and page.input_value('#ndReferencia') == 'NIT-050133/001234/2026'
            R.ok('"Buscar no SEI": só com o conector liberado; número de outro órgão recusado; progresso enquanto o agente responde; razão social pelo CNPJ do interessado PJ, PF omitido')
            ctx.close()

            # ============================================================ 3. favorito (#importar= e #nova-sei=), antes e depois do login; fiscal
            payload = {'v': 2, 'origem': 'favorito', 'host': 'sei.niteroi.exemplo.test', 'url': 'https://sei.niteroi.exemplo.test/sei/controlador.php?acao=procedimento_trabalhar&infra_hash=segredo123',
                       'titulo': 'SEI - Processo', 'texto_de': 'pagina', 'texto': 'Interessados:\nJoana Fictícia\nPadaria Fictícia Sol Ltda',
                       'campos': {'protocoloArvore': 'NIT-050133/000940/2026', 'tipoProcesso': 'Fiscalização de Posturas: Denúncia', 'especificacao': 'Toldo irregular',
                                  'interessados': ['Joana Fictícia', 'Padaria Fictícia Sol Ltda']}}
            frag = '#importar=' + urllib.parse.quote(json.dumps(payload))
            ctx = contexto()
            page = nova_pagina(ctx)
            page.goto(APP + frag)
            page.wait_for_selector('#loginScreen:not(.hidden)')
            assert '#importar' not in page.url, page.url
            page.fill('#loginEmailInput', COORD)
            page.fill('#loginSenhaInput', SENHA_C)
            page.click('#formTelaLogin button[type=submit]')
            txt = previa(page)
            assert 'NIT-050133/000940/2026' in txt and 'Padaria Fictícia Sol Ltda' in txt and 'Joana' not in txt and 'segredo123' not in txt, txt
            page.click('#btnImportDescartar')
            antigo = '#nova-sei=' + urllib.parse.quote(json.dumps({'referencia': 'NIT-050133/000941/2026', 'razaoSocial': 'Mercado Antigo Ltda'}))
            page.goto(APP + antigo)
            page.wait_for_selector('.view-section:not(.hidden)', timeout=15000)
            txt = previa(page)
            assert 'NIT-050133/000941/2026' in txt and 'Mercado Antigo Ltda' in txt and '#nova-sei' not in page.url, txt
            R.ok('favorito: #importar= chega antes do login e é processado ao entrar (fragmento apagado da URL, token da URL do SEI descartado); #nova-sei= da 2.13 continua aceito')
            ctx.close()
            ctx = contexto()
            page = nova_pagina(ctx)
            login(page, FISCAL, SENHA_F)
            page.goto(APP + frag)
            page.wait_for_selector('#toastContainer :text("A importação de demandas é da chefia")', timeout=15000)
            assert page.is_hidden('#ndImportPrevia')
            R.ok('fiscal que abre o favorito recebe a orientação: importar demanda é da chefia (nada é preenchido)')
            ctx.close()

            # ============================================================ 4. compartilhar do celular (Web Share Target + service worker)
            man = json.load(open(os.path.join(R.APP, 'manifest.webmanifest'), encoding='utf-8'))
            assert man['share_target']['action'] == './compartilhar' and man['share_target']['method'] == 'POST', man.get('share_target')
            base = f'http://127.0.0.1:{PORTA_SW}'
            ctx = contexto(sw=True, base=base)
            page = nova_pagina(ctx)
            login(page, COORD, SENHA_C, url=f'{base}/index.html')
            page.wait_for_function("() => navigator.serviceWorker && navigator.serviceWorker.controller", timeout=20000)
            # "Colar e preencher" sem sinal: o extrator vem no app shell da INSTALAÇÃO (versão na URL) — conferido antes de qualquer
            # importação neste aparelho (depois ele entraria no cache pelo uso e esconderia a falta)
            cache = page.evaluate(f"async () => (await (await caches.open('dfp-campo-v{VERSAO}-shell')).keys()).map((r) => r.url.split('/').pop())")
            assert f'importador.js?v={VERSAO}' in cache, cache
            # revisão 2.14 (P3): link com ?compartilhar (GET) não abre prévia e o texto sai da URL
            page.goto(f'{base}/index.html?compartilhar&title=x&text=' + urllib.parse.quote(TEXTO_A))
            page.wait_for_selector('.view-section:not(.hidden)', timeout=15000)
            page.wait_for_timeout(1500)
            assert page.is_hidden('#ndImportPrevia') and 'compartilhar' not in page.url and 'Solicita' not in page.url, page.url
            # POST em ./compartilhar vindo de OUTRO site: o service worker ignora (nada guardado, nenhuma prévia)
            page.goto(f'http://localhost:{PORTA_TERCEIRO}/index.html')
            page.wait_for_url(f'{base}/**', timeout=15000)
            page.wait_for_selector('.view-section:not(.hidden)', timeout=15000)
            page.wait_for_timeout(1500)
            assert page.is_hidden('#ndImportPrevia'), page.inner_text('#ndImportPrevia')
            assert page.evaluate("async () => !!(await (await caches.open('dfp-compartilhado')).match('./__compartilhado.json'))") is False
            r = page.evaluate("""async () => { const fd = new FormData(); fd.append('title', 'Poluição sonora - Colab');
                fd.append('text', 'Som alto todas as noites no Quiosque Fictício Sol, na Praia Fictícia Ômega, s/n - Charitas. Veja no Colab: https://www.colab.re/p/7001234');
                fd.append('url', ''); const res = await fetch('./compartilhar', { method: 'POST', body: fd }); return [res.redirected, res.url]; }""")
            assert r[0] and r[1].endswith('#importar-compartilhado') or r[1].endswith('/'), r
            page.evaluate("() => { location.hash = '#importar-compartilhado'; }")
            txt = previa(page)
            assert 'Colab #7001234' in txt and 'Quiosque Fictício Sol' in txt and 'Charitas' in txt, txt
            assert page.evaluate("async () => !!(await (await caches.open('dfp-compartilhado')).match('./__compartilhado.json'))") is False, 'o texto compartilhado é apagado ao ler'
            assert '#importar-compartilhado' not in page.url
            captura(page, '05-compartilhar-do-celular-360', '#ndImportPrevia')
            R.ok('compartilhar do celular: o service worker recebe o POST ./compartilhar e o app mostra a prévia (Colab #7001234), apagando o que foi compartilhado; '
                 'manifest com share_target; ?compartilhar por GET e POST de outro site são ignorados; o extrator fica no app shell')
            ctx.close()
            b.close()
        assert not erros, erros
        print(f'== RESULTADO IMPORTAÇÃO 1 CLIQUE (celular 360x740 e 412x915): {R.ok_count} verificações passaram, 0 erros de JavaScript')
    finally:
        parar.set()
        bridge.terminate()
        web.terminate()
        web_sw.terminate()
        web_t.terminate()
        shutil.rmtree(copia, ignore_errors=True)
        shutil.rmtree(terceiro, ignore_errors=True)


if __name__ == '__main__':
    main()
