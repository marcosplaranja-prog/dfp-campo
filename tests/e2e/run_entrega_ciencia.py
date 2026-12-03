#!/usr/bin/env python3
"""v2.11 — nível mínimo de ciência do recebedor (Código de Posturas: ciência pessoal, edital no Diário Oficial, AR ou meio
eletrônico COM confirmação). Celular 390x844, cliente Supabase simulado (fake-supabase.js) + ponte para o Postgres com TODAS as
migrações; as Edge Functions (confirmar-recebimento, conferir-qsa, validar-documento/comprovante, e-mail) são emuladas em bridge.py.
Cobre: régua do passo 3 sem S1 na Intimação; rádios de qualidade por natureza (PF sem colaborador; PJ com colaborador);
QSA do representante; checklist da via física bloqueando o envio; via assinada (M2) registrando a ciência com prazo e comprovante;
recusa com AR padrão e edital desabilitado; e-mail/WhatsApp exigindo a origem; página ?confirmar= recusando a sessão do servidor;
fluxo S1 completo no Termo de Orientação (QR → celular do recebedor sem sessão → documento → identificação → declaração);
Pós-Campo com tentativa, AR devolvido e edital só pela chefia; preferências sem tácita e com a grade de níveis; validador com
nível × mínimo; alvos de toque ≥ 44 px. Contrato r2: emissão sem CPF/CNPJ exige PF/PJ; sem cartão CNPJ (só QSA ou ato constitutivo);
diligência "localizou o endereço?" Sim/Não; edital autorizado só com despacho assinado ou protocolo SEI; validador com "link acessado —
não é ciência". Capturas em build/capturas-ciencia/.
Uso: PGHOST=/tmp PGPORT=5433 PGUSER=postgres python3 tests/e2e/run_entrega_ciencia.py"""
import json
import os
import re
import subprocess
import sys
import time
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run_e2e as R  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

FISCAL, SENHA_F = 'fiscal.ciencia@fazenda.niteroi.rj.gov.br', 'FiscalCiencia2026'
COORD, SENHA_C = 'coord.e2e@fazenda.niteroi.rj.gov.br', 'CoordForte2026'
ADMIN, SENHA_A = 'admin.e2e@fazenda.niteroi.rj.gov.br', 'AdminForte2026'
CAPT = os.path.join(R.RAIZ, 'build', 'capturas-ciencia')
PNG = b'\x89PNG\r\n\x1a\n' + b'\x00' * 32
APP = R.APP_URL + '/index.html'


def preparar():
    R.preparar_banco()
    # município de DEMONSTRAÇÃO (QSA fictício e decreto dispensado); dados todos fictícios
    R.sql(f"""update dfp_tenants set demonstracao = true where id = 'niteroi-rj';
      insert into dfp_servidores (id, tenant_id, nome, matricula, coord, role, email) values
        ('u_fc', 'niteroi-rj', 'FISCAL CIENCIA E2E', '1.777.000-7', 'Licenciamento', 'fiscal', '{FISCAL}');
      insert into auth.users (email) values ('{FISCAL}');
      set session_replication_role = replica;
      insert into dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome,
                                  razao_social, cnpj, endereco, data_fato, emitido_em, prazo_dias, payload, assinatura_meio, entrega_situacao,
                                  pdf_path, hash_pdf_sha256, hash_conteudo_sha256) values
        ('c_int_pj', 'niteroi-rj', 'INTIMAÇÃO', 2026, 951, 'INT-2026-0951', 'CIENCIA951', 'ASSINADO', 'u_fc', 'FISCAL CIENCIA E2E',
         'Comércio Demonstração Ltda', '11.444.777/0001-61', 'Rua da Demonstração, 1', current_date, now() - interval '1 hour', 10,
         '{{"exigencia": "Retirar as mesas do passeio", "baseLegal": "Art. 1º"}}', 'GOVBR', 'PRONTO_PARA_ENTREGA', 'niteroi-rj/2026/INT-2026-0951_c_int_pj.pdf', repeat('a', 64), repeat('b', 64)),
        ('c_int_pf', 'niteroi-rj', 'INTIMAÇÃO', 2026, 952, 'INT-2026-0952', 'CIENCIA952', 'ASSINADO', 'u_fc', 'FISCAL CIENCIA E2E',
         'João da Silva Teste', '529.982.247-25', 'Rua da Pessoa Física, 2', current_date, now() - interval '1 hour', 10,
         '{{"exigencia": "Retirar o toldo", "baseLegal": "Art. 2º"}}', 'GOVBR', 'PRONTO_PARA_ENTREGA', 'niteroi-rj/2026/INT-2026-0952_c_int_pf.pdf', repeat('c', 64), repeat('d', 64)),
        ('c_termo', 'niteroi-rj', 'TERMO DE ORIENTAÇÃO', 2026, 953, 'TO-2026-0953', 'CIENCIA953', 'ASSINADO', 'u_fc', 'FISCAL CIENCIA E2E',
         'João da Silva Teste', '529.982.247-25', 'Rua da Pessoa Física, 2', current_date, now() - interval '1 hour', null,
         '{{"orientacao": "Manter a calçada livre"}}', 'GOVBR', 'PRONTO_PARA_ENTREGA', 'niteroi-rj/2026/TO-2026-0953_c_termo.pdf', repeat('e', 64), repeat('f', 64)),
        ('c_rec', 'niteroi-rj', 'INTIMAÇÃO', 2026, 954, 'INT-2026-0954', 'CIENCIA954', 'ASSINADO', 'u_fc', 'FISCAL CIENCIA E2E',
         'Comércio Recusa Ltda', '11.444.777/0001-61', 'Rua da Recusa, 4', current_date, now() - interval '1 hour', 10,
         '{{"exigencia": "Retirar o cavalete", "baseLegal": "Art. 3º"}}', 'GOVBR', 'PRONTO_PARA_ENTREGA', 'niteroi-rj/2026/INT-2026-0954_c_rec.pdf', repeat('1', 64), repeat('2', 64)),
        ('c_mail', 'niteroi-rj', 'INTIMAÇÃO', 2026, 955, 'INT-2026-0955', 'CIENCIA955', 'ASSINADO', 'u_fc', 'FISCAL CIENCIA E2E',
         'Comércio Eletrônico Ltda', '11.444.777/0001-61', 'Rua do E-mail, 5', current_date, now() - interval '1 hour', 10,
         '{{"exigencia": "Apresentar o alvará", "baseLegal": "Art. 4º"}}', 'GOVBR', 'PRONTO_PARA_ENTREGA', 'niteroi-rj/2026/INT-2026-0955_c_mail.pdf', repeat('3', 64), repeat('4', 64)),
        ('c_ar', 'niteroi-rj', 'INTIMAÇÃO', 2026, 956, 'INT-2026-0956', 'CIENCIA956', 'ASSINADO', 'u_fc', 'FISCAL CIENCIA E2E',
         'José Ausente Pereira', '123.456.789-09', 'Rua do Ausente, 6', current_date - 2, now() - interval '2 days', 10,
         '{{"exigencia": "Regularizar a placa", "baseLegal": "Art. 5º"}}', 'GOVBR', 'PRONTO_PARA_ENTREGA', 'niteroi-rj/2026/INT-2026-0956_c_ar.pdf', repeat('5', 64), repeat('6', 64)),
        ('c_dil', 'niteroi-rj', 'INTIMAÇÃO', 2026, 957, 'INT-2026-0957', 'CIENCIA957', 'ASSINADO', 'u_fc', 'FISCAL CIENCIA E2E',
         'Ana Mudou Teste', '123.456.789-09', 'Rua da Diligência, 8', current_date - 3, now() - interval '3 days', 10,
         '{{"exigencia": "Retirar a caçamba", "baseLegal": "Art. 6º"}}', 'GOVBR', 'PESQUISA_ENDERECO', 'niteroi-rj/2026/INT-2026-0957_c_dil.pdf', repeat('7', 64), repeat('8', 64)),
        ('c_dil2', 'niteroi-rj', 'INTIMAÇÃO', 2026, 958, 'INT-2026-0958', 'CIENCIA958', 'ASSINADO', 'u_fc', 'FISCAL CIENCIA E2E',
         'Beto Incerto Teste', '529.982.247-25', 'Rua Incerta, 9', current_date - 3, now() - interval '3 days', 10,
         '{{"exigencia": "Retirar o entulho", "baseLegal": "Art. 7º"}}', 'GOVBR', 'PESQUISA_ENDERECO', 'niteroi-rj/2026/INT-2026-0958_c_dil2.pdf', repeat('9', 64), repeat('0', 64));
      -- e-mail da v2.10 entregue e link acessado (não é ciência): para o validador público
      insert into dfp_comunicacoes (tenant_id, documento_id, numero_doc, canal, destinatario, status) values
        ('niteroi-rj', 'c_mail', 'INT-2026-0955', 'EMAIL', 'contato@comercio-eletronico.exemplo.test', 'ENVIADO');
      insert into dfp_comunicacoes_eventos (tenant_id, comunicacao_id, documento_id, tipo, origem, ocorrido_em)
        select 'niteroi-rj', c.id, 'c_mail', x.tipo, x.origem, now() - x.atraso from dfp_comunicacoes c,
          (values ('ENTREGUE', 'PROVEDOR', interval '2 hours'), ('RECEBIMENTO_CONFIRMADO', 'CONTRIBUINTE', interval '1 hour')) x(tipo, origem, atraso)
         where c.documento_id = 'c_mail';
      set session_replication_role = origin;""")


def senhas():
    for e, s in [(FISCAL, SENHA_F), (COORD, SENHA_C), (ADMIN, SENHA_A)]:
        urllib.request.urlopen(urllib.request.Request(R.PONTE_URL + '/__senha', data=json.dumps({'email': e, 'password': s}).encode(), method='POST'))


def chamadas():
    return json.loads(urllib.request.urlopen(R.PONTE_URL + '/__chamadas').read())


def post(caminho, corpo):
    req = urllib.request.Request(R.PONTE_URL + caminho, data=json.dumps(corpo).encode(), method='POST',
                                 headers={'Content-Type': 'application/json'})
    return json.loads(urllib.request.urlopen(req).read())


def rpc_como(email, fn, args):
    """chama uma RPC pela ponte com a sessão do usuário (papel authenticated + sub), como o app faria"""
    uid = R.sql(f"select id from auth.users where lower(email) = lower('{email}')")
    return post('/rpc/' + fn, {'args': args, 'sub': uid})


def sha_storage(caminho):
    return post('/__storage', {'bucket': 'dfp-documentos', 'path': caminho}).get('sha256')


def captura(page, nome):
    os.makedirs(CAPT, exist_ok=True)
    page.screenshot(path=os.path.join(CAPT, f'{nome}.png'), full_page=False)


ALVOS = """(sel) => [...document.querySelectorAll(sel)].filter((e) => e.offsetParent && getComputedStyle(e).visibility !== 'hidden')
  .map((e) => [e.id || e.name || e.textContent.trim().slice(0, 40), Math.round(e.getBoundingClientRect().height)]).filter((x) => x[1] < 44)"""


def pequenos(page, raiz):
    sel = ', '.join(f'{raiz} {x}' for x in ['button', 'select', 'input[type=text]', 'input:not([type])', 'input[type=email]', 'input[type=tel]',
                                             'label:has(input[type=radio])', 'label:has(input[type=checkbox])', 'a.min-h-\\[44px\\]'])
    return page.evaluate(ALVOS, sel)


def entrar(ctx, email, senha, erros, alvo):
    page = ctx.new_page()
    page.on('pageerror', lambda e: erros.append(f'pageerror: {e}'))
    page.on('dialog', lambda d: d.accept())
    page.goto(APP)
    page.fill('#loginEmailInput', email)
    page.fill('#loginSenhaInput', senha)
    page.click('#formTelaLogin button[type=submit]')
    page.wait_for_selector(alvo, timeout=10000)
    return page


def pos_campo(page):
    page.locator('[data-tab="pos-campo"]:visible').first.click()
    page.wait_for_selector('#pcEntregas [data-pendente]', timeout=10000)


def documentos(page, aba):
    page.locator('[data-tab="documentos"]:visible').first.click()
    page.wait_for_selector('#view-documentos:not(.hidden)', timeout=10000)
    page.click(f'#docAbas [data-doc-aba="{aba}"]')


def abrir_entrega(page, doc):
    pos_campo(page)
    page.click(f'#pcEntregas [data-ent-abrir="{doc}"]')
    page.wait_for_selector('#edPassoEntregar:not(.hidden)', timeout=10000)
    page.wait_for_function("() => document.getElementById('edReguaCiencia').textContent.length > 10", timeout=8000)


def fechar_modal(page):
    page.click('#btnFecharEmitirDoc')


def main():
    preparar()
    bridge = subprocess.Popen([sys.executable, '-I', os.path.join(R.E2E, 'bridge.py'), R.DB, str(R.PORTA_PONTE)], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    bridge.stdout.readline()
    web = subprocess.Popen([sys.executable, '-m', 'http.server', str(R.PORTA_APP), '--bind', '127.0.0.1', '--directory', R.APP],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(0.8)
    senhas()
    erros = []
    try:
        with sync_playwright() as p:
            b = p.chromium.launch(**({'executable_path': R.CHROME} if R.CHROME else {}), args=['--no-sandbox'])
            celular = dict(service_workers='block', viewport={'width': 390, 'height': 844}, device_scale_factor=1, has_touch=True, is_mobile=True,
                           geolocation={'latitude': -22.8949, 'longitude': -43.1239}, permissions=['geolocation'])
            ctx = b.new_context(**celular)
            R.rotas(ctx, R.PONTE_URL)
            page = entrar(ctx, FISCAL, SENHA_F, erros, '#view-minhas-demandas:not(.hidden)')

            # ------------------------------------------------ 0. emissão sem CPF/CNPJ: PF/PJ obrigatório (r2), também na fila do talão
            page.wait_for_function("() => (window.__DFP_ARMAZ__.talao()['NOTIFICAÇÃO'] || []).length >= 1", timeout=10000)
            page.click('#btnNovaOficio')
            page.wait_for_selector('#view-ficha:not(.hidden)')
            page.fill('#fvRazaoSocial', 'Sujeito Sem Documento Teste')
            page.fill('#fvEndereco', 'Rua Sem Documento, 7')
            page.fill('#fvIrregularidades', 'Caçamba ocupando o passeio sem autorização')
            page.click('#btnSalvarRascunho')
            page.wait_for_timeout(800)
            page.click('#btnEmitirDocFicha')
            page.wait_for_selector('#modalEmitirDoc:not(.hidden)')
            page.select_option('#edTipo', 'NOTIFICAÇÃO')
            page.fill('#edTextoInformativo', 'Cientificamos a necessidade de autorização para a caçamba no passeio.')
            assert page.is_visible('#emSujeitoNatureza') and page.inner_text('#edNaturezaChip').strip() == 'Sem CPF/CNPJ — informe PF ou PJ'
            curtos = pequenos(page, '#emSujeitoNatureza')
            assert not curtos, curtos
            page.fill('#edCnpj', '529.982.247-25')
            page.dispatch_event('#edCnpj', 'input')
            assert not page.is_visible('#emSujeitoNatureza') and page.inner_text('#edNaturezaChip').strip() == 'PF (CPF)'
            page.fill('#edCnpj', '')
            page.dispatch_event('#edCnpj', 'input')
            n_emit = len([c for c in chamadas() if c.get('rpc') == 'dfp_emitir_documento'])
            page.click('#btnEdGerarPdf')
            page.wait_for_selector('#edValidationAlert:not(.hidden)')
            assert 'Sem CPF/CNPJ: informe se o sujeito passivo é pessoa física ou jurídica' in page.inner_text('#edValidationAlert')
            assert len([c for c in chamadas() if c.get('rpc') == 'dfp_emitir_documento']) == n_emit
            page.check('[name="emSujeitoNat"][value="PJ"]')
            assert page.inner_text('#edNaturezaChip').strip() == 'PJ — sem CNPJ (informado pelo fiscal)'
            page.evaluate("document.getElementById('edCnpj').scrollIntoView({block: 'start'})")
            captura(page, '00-emissao-sem-documento-pf-pj')
            R.emitir_na_tela(page)
            page.wait_for_function("() => /falta assinar/.test(document.getElementById('edStatusBadge').textContent)", timeout=10000)
            num0 = page.input_value('#edNumero')
            em = [c for c in chamadas() if c.get('rpc') == 'dfp_emitir_documento'][-1]
            assert not em['erro'] and em['args']['p_doc']['sujeito_natureza'] == 'PJ', em
            r0 = R.sql(f"select sujeito_natureza || '|' || (ciencia_regra->>'natureza') || '|' || (ciencia_regra_versao is not null)::text from dfp_documentos where numero_doc = '{num0}'")
            assert r0 == 'PJ|PJ|true', r0
            assert page.is_disabled('[name="emSujeitoNat"][value="PF"]')   # congelada após emitir
            R.ok(f'emissão sem CPF/CNPJ: seletor PF/PJ obrigatório (≥ 44 px; some com CPF/CNPJ); sem escolha não emite (nenhuma chamada); PJ escolhida → {num0} com natureza PJ congelada na regra')
            fechar_modal(page)

            # ------------------------------------------------ 0b. (F2 + F10) produção SEM o decreto do nível mínimo e a regra de ciência
            # muda entre a regra prévia e o registro: o PDF refeito vai para um caminho NOVO e o hash registrado é o do arquivo guardado;
            # o item "Formas de ciência" não oferece S1 nem gov.br (ato_ok = false)
            R.sql("update dfp_tenants set demonstracao = false where id = 'niteroi-rj'")
            mudou = {'n': 0}

            def regra_muda(route):
                resp = route.fetch()
                if mudou['n'] == 0:
                    mudou['n'] = 1
                    # o administrador salva as preferências enquanto o fiscal preenche: nova versão da regra (a anterior fica com vigente_ate)
                    R.sql("""update tenants set settings = jsonb_set(coalesce(settings, '{}'::jsonb), '{ciencia}',
                               coalesce(settings->'ciencia', '{}'::jsonb) || '{"pii_retencao_anos": 9}'::jsonb) where slug = 'niteroi-rj';
                             select app.ciencia_versao_atual('niteroi-rj')""")
                route.fulfill(response=resp)
            page.route('**/rpc/dfp_ciencia_regra_previa', regra_muda)
            page.click('#btnEmitirDocFicha')
            page.wait_for_selector('#modalEmitirDoc:not(.hidden)')
            page.select_option('#edTipo', 'TERMO DE ORIENTAÇÃO')
            page.fill('#edCnpj', '529.982.247-25')
            page.dispatch_event('#edCnpj', 'input')
            page.fill('#edTextoInformativo', 'Orientado a retirar a caçamba do passeio e pedir a autorização.')
            n_emit = len([c for c in chamadas() if c.get('rpc') == 'dfp_emitir_documento'])
            page.evaluate("() => { window.__pdfTextos = []; }")
            dl0 = R.emitir_na_tela(page)
            page.wait_for_function("() => /falta assinar/.test(document.getElementById('edStatusBadge').textContent)", timeout=15000)
            page.unroute('**/rpc/dfp_ciencia_regra_previa')
            num_r = page.input_value('#edNumero')
            ems = [c for c in chamadas() if c.get('rpc') == 'dfp_emitir_documento'][n_emit:]
            assert len(ems) == 2 and 'regra de ciência do município mudou' in str((ems[0]['erro'] or {}).get('message')) and not ems[1]['erro'], ems
            p1, p2 = ems[0]['args']['p_doc']['pdf_path'], ems[1]['args']['p_doc']['pdf_path']
            assert p1 != p2 and p2.endswith('_r1.pdf') and ems[0]['args']['p_doc']['hash_pdf_sha256'] != ems[1]['args']['p_doc']['hash_pdf_sha256'], (p1, p2)
            reg = R.sql(f"select pdf_path || '|' || hash_pdf_sha256 || '|' || (ciencia_regra->>'versao') from dfp_documentos where numero_doc = '{num_r}'").split('|')
            import hashlib
            baixado = hashlib.sha256(open(dl0.path(), 'rb').read()).hexdigest()
            assert reg[0] == p2 and reg[1] == sha_storage(p2) == baixado, (reg, sha_storage(p2), baixado)
            assert sha_storage(p1) and sha_storage(p1) != reg[1]   # o PDF da 1ª tentativa ficou no Storage (gravação única), com outro hash
            assert reg[2] == ems[1]['args']['p_doc']['ciencia_regra_versao'] != ems[0]['args']['p_doc']['ciencia_regra_versao']
            R.ok(f'F2: a regra de ciência mudou no meio da emissão → {num_r} refeito em caminho novo (…_r1.pdf); hash registrado = PDF guardado = PDF baixado; o da 1ª tentativa não é reaproveitado')
            txt = page.evaluate("() => (window.__pdfTextos || []).filter((t) => t.startsWith('A ciência deste ato')).pop() || ''")
            assert 'via assinada à mão ou certificado ICP-Brasil' in txt and 'S1' not in txt and 'gov.br' not in txt and 'celular' not in txt, txt
            assert 'somente com assinatura ICP-Brasil do recebedor' in txt and 'Os prazos começam no primeiro dia útil seguinte à ciência.' in txt, txt
            assert R.sql(f"select (ciencia_regra->>'minimo') from dfp_documentos where numero_doc = '{num_r}'") == 'S1'
            R.ok('F10: Termo de Orientação em produção SEM o decreto do nível mínimo — "Formas de ciência" do PDF sem S1/celular e sem gov.br (só via assinada ou ICP-Brasil; eletrônico só com ICP); início do prazo conforme as preferências')
            fechar_modal(page)
            R.sql("update dfp_tenants set demonstracao = true where id = 'niteroi-rj'")

            # ------------------------------------------------ 1. Intimação de PJ: régua, sem S1, qualidades de PJ, QSA, checklist, M2
            abrir_entrega(page, 'c_int_pj')
            # "Ver PDF" de documento aberto pelo Pós-Campo: vem do servidor e é DESENHADO na tela (PDF.js), com zoom e Esc
            import base64 as _b64
            urllib.request.urlopen(urllib.request.Request(R.PONTE_URL + '/__storage_semear', method='POST', data=json.dumps({
                'bucket': 'dfp-documentos', 'path': 'niteroi-rj/2026/INT-2026-0951_c_int_pj.pdf',
                'conteudo': _b64.b64encode(R.pdf_real('INTIMACAO INT-2026-0951', 'PAGINA 2')).decode()}).encode()))
            avisos_console = []
            page.on('console', lambda m: avisos_console.append(m.text) if 'Visualizador' in m.text or m.type == 'error' else None)
            page.click('#btnEdVerPdf')
            page.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=8000)
            try:
                page.wait_for_function("() => document.getElementById('verPdfPaginas').dataset.paginas === '2'", timeout=20000)
            except Exception:
                print('VISUALIZADOR:', page.inner_html('#verPdfPaginas')[:300], '| CONSOLE:', avisos_console[-5:])
                raise
            assert not [m for m in avisos_console if 'Visualizador' in m], avisos_console
            larg1 = page.eval_on_selector('#verPdfPaginas canvas[data-pagina="1"]', 'c => c.getBoundingClientRect().width')
            pintado = page.eval_on_selector('#verPdfPaginas canvas[data-pagina="1"]', """c => { const d = c.getContext('2d').getImageData(0, 0, c.width, c.height).data;
                let n = 0; for (let i = 0; i < d.length; i += 4) if (d[i] < 200 || d[i + 1] < 200) n++; return n; }""")
            assert pintado > 1000 and 'INT-2026-0951' in page.inner_text('#verPdfTitulo') and larg1 <= 392, (pintado, larg1)
            page.click('#btnVerPdfMais')
            page.wait_for_function(f"() => {{ const c = document.querySelector('#verPdfPaginas canvas[data-pagina=\"1\"]'); return c && c.getBoundingClientRect().width > {larg1} * 1.3; }}", timeout=10000)
            captura(page, '01b-pdf-na-tela')
            page.keyboard.press('Escape')
            page.wait_for_selector('#modalVerPdf', state='hidden')
            assert page.is_visible('#modalEmitirDoc') and page.evaluate("() => document.activeElement && document.activeElement.id") == 'btnEdVerPdf'
            R.ok('PDF ABRE NA TELA: "Ver PDF" busca do servidor o PDF do documento e o desenha (2 páginas), com ampliar e Esc (volta ao botão); sem download automático')
            regua = page.inner_text('#edReguaCiencia')
            assert 'Intimação · PJ — mínimo: via assinada à mão, gov.br ou ICP-Brasil. Recebem: representante (conferido), procurador, gerente, colaborador.' in regua, regua
            opcoes = page.eval_on_selector_all('#edEntregaOpcoes [data-entrega]', 'els => els.filter(e => e.offsetParent).map(e => e.textContent.trim())')
            assert opcoes == ['Pessoalmente', 'Recusou-se', 'Ninguém atendeu', 'E-mail', 'WhatsApp'], opcoes
            page.click('[data-entrega="presencial"]')
            formas = page.eval_on_selector_all('[name="edRecForma"]', 'els => els.map(e => e.value)')
            assert formas == ['GOVBR_ICP', 'VIA_ASSINADA'], formas
            quals = page.eval_on_selector_all('[name="edRecQualidade"]', 'els => els.map(e => e.value)')
            assert quals == ['REPRESENTANTE_LEGAL', 'PROCURADOR', 'PREPOSTO_GERENTE', 'COLABORADOR'], quals
            assert 'Pessoa jurídica' in page.inner_text('#edRecNatureza')
            R.ok('passo 3 da Intimação de PJ: régua "mínimo N2 · quem recebe", 5 opções (com "Ninguém atendeu"), sem a confirmação S1 e com colaborador/gerente')

            page.fill('#edRecNome', 'Maria Demonstracao Souza')
            page.fill('#edRecCpf', '529.982.247-25')
            page.check('[name="edRecQualidade"][value="REPRESENTANTE_LEGAL"]')
            assert page.is_visible('#btnEdConferirQsa') and page.inner_text('#btnEdConferirQsa').strip() == 'Conferir no QSA'
            rep_txt = page.inner_text('#edRecRepPjBox')
            assert page.query_selector('#edRecProvaTipo') is None and page.query_selector('option[value="CARTAO_CNPJ"]') is None \
                and 'ato constitutivo' in rep_txt and 'O cartão CNPJ não prova poderes de representação' in rep_txt, rep_txt
            page.click('#btnEdConferirQsa')
            page.wait_for_function("() => /Confere no QSA/.test(document.getElementById('edRecQsaResultado').textContent)", timeout=8000)
            assert R.sql("select resultado->>'resultado' from dfp_recebedor_provas where documento_id = 'c_int_pj' and tipo = 'QSA_DADOS_ABERTOS'") == 'CONFERE'
            page.check('#edRecMaior18'); page.check('#edRecDocConferido')
            page.check('[name="edRecForma"][value="VIA_ASSINADA"]')
            page.set_input_files('#edRecVia', files=[{'name': 'via.png', 'mimeType': 'image/png', 'buffer': PNG + b'via-pj'}])
            for c in ['numero_codigo', 'data_hora', 'nome_legivel', 'documento', 'qualidade', 'declaracao']:   # falta "assinatura"
                page.check(f'#edRecViaChecklist [data-chk="{c}"]')
            n_antes = len([c for c in chamadas() if c.get('rpc') == 'dfp_entrega_presencial'])
            page.click('#edFormPresencial button[type=submit]')
            page.wait_for_timeout(500)
            assert len([c for c in chamadas() if c.get('rpc') == 'dfp_entrega_presencial']) == n_antes
            assert R.sql("select ciencia_em is null from dfp_documentos where id = 'c_int_pj'") == 't'
            captura(page, '01-entrega-pessoal-via-assinada')
            curtos = pequenos(page, '#edPassoEntregar')
            assert not curtos, curtos
            R.ok('representante da PJ: sem cartão CNPJ (só QSA ou ato constitutivo); conferido no QSA (prova gravada); checklist da via física incompleto bloqueia o envio; alvos ≥ 44 px')

            page.check('#edRecViaChecklist [data-chk="assinatura"]')
            # F14: a data e hora do recibo não vem preenchida com "agora" e é obrigatória
            assert page.input_value('#edRecDataHora') == '', page.input_value('#edRecDataHora')
            page.click('#edFormPresencial button[type=submit]')
            page.wait_for_function("() => /data e hora que constam da via assinada/.test(document.body.innerText)", timeout=5000)
            assert len([c for c in chamadas() if c.get('rpc') == 'dfp_entrega_presencial']) == n_antes
            recibo_local = page.evaluate("() => { const d = new Date(Date.now() - 20 * 60000 - new Date().getTimezoneOffset() * 60000); return d.toISOString().slice(0, 16); }")
            page.fill('#edRecDataHora', recibo_local)
            page.dispatch_event('#edRecDataHora', 'input')
            R.ok('F14: recibo M2 sem data e hora não é enviado (o campo não vem com "agora"); o fiscal informa a data da via')
            page.click('#edFormPresencial button[type=submit]')
            page.wait_for_function("() => /ciente em/.test(document.getElementById('edEntregaSituacao').textContent)", timeout=10000)
            sit = page.inner_text('#edEntregaSituacao')
            assert re.search(r'ciente em \d\d/\d\d \(\w+', sit) and 'via assinada à mão (N2; mínimo N2)' in sit and 'prazo começa' in sit and 'vence' in sit, sit
            r = R.sql("select ciencia_nivel || '|' || (select qualidade from dfp_ciencias c where c.id = d.ciencia_registro_id) || '|' || (prazo_inicio > ciencia_em)::text || '|' || (prazo_vencimento is not null)::text from dfp_documentos d where id = 'c_int_pj'")
            assert r == 'M2|REPRESENTANTE_LEGAL|true|true', r
            p_ = [c for c in chamadas() if c.get('rpc') == 'dfp_entrega_presencial'][-1]['args']['p']
            assert p_.get('dispositivo_id') and p_.get('qsa_prova_id') and p_['checklist']['assinatura'] is True and p_['via_path'].startswith('niteroi-rj/ciencia/c_int_pj_via_'), p_
            assert R.sql(f"select abs(extract(epoch from ('{p_['recibo_em']}'::timestamptz - (now() - interval '20 minutes')))) < 120") == 't', p_['recibo_em']
            page.click('#btnEdComprovante')   # o comprovante ABRE NA TELA; baixar é pelo visualizador
            page.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=10000)
            assert 'Comprovante de ciência INT-2026-0951/CC' in page.inner_text('#verPdfTitulo'), page.inner_text('#verPdfTitulo')
            with page.expect_download() as dl:
                page.click('#btnVerPdfSalvar')
            page.click('#btnVerPdfFechar')
            assert 'CC' in dl.value.suggested_filename, dl.value.suggested_filename
            assert R.sql("select numero || '|' || (sha256 ~ '^[0-9a-f]{64}$')::text from dfp_ciencia_comprovantes where documento_id = 'c_int_pj'") == 'INT-2026-0951/CC|true'
            captura(page, '02-ciente-m2-comprovante')
            R.ok(f'via assinada (M2) registra a ciência: "{sit.strip("— ")[:70]}…"; prazo no 1º dia útil seguinte; comprovante INT-2026-0951/CC baixado (SHA-256)')
            fechar_modal(page)

            # ------------------------------------------------ DOCUMENTOS FISCAIS → Consultar: número, sujeito passivo, tipo; Detalhes, Ver PDF e Entrega
            documentos(page, 'consultar')
            page.wait_for_selector('#docConsResultados [data-cons-doc]', timeout=10000)
            assert 'Os documentos que você lavrou' in page.inner_text('#docEscopo') and page.eval_on_selector('#docConsFiscalLbl', 'e => e.classList.contains("hidden")')
            assert not page.is_visible('#docSegEst'), 'fiscal não vê estatísticas gerenciais'
            n_lista = page.eval_on_selector_all('#docConsResultados [data-cons-doc]', 'els => els.length')
            total = int(re.search(r'(\d+) documento', page.inner_text('#docConsResumo')).group(1))
            assert n_lista <= 20 and page.is_visible('#docConsMais') == (total > n_lista), (n_lista, total)
            assert page.eval_on_selector('#docConsMaisFiltros', 'e => e.open') is False

            def consultar(**campos):
                page.click('#docConsLimpar')
                page.wait_for_function("() => !/Buscando/.test(document.getElementById('docConsResumo').textContent)", timeout=10000)
                if any(k in ('tipo', 'situacao') for k in campos):
                    page.evaluate("() => { document.getElementById('docConsMaisFiltros').open = true; }")
                for k, v in campos.items():
                    if k in ('tipo', 'situacao'):
                        page.select_option(f'#docCons{k.capitalize()}', v)
                    else:
                        page.fill(f'#docCons{k.capitalize()}', v)
                page.evaluate("() => { document.getElementById('docConsResumo').textContent = 'Buscando…'; }")
                page.click('#docConsultaForm button[type=submit]')
                page.wait_for_function("() => !/Buscando/.test(document.getElementById('docConsResumo').textContent)", timeout=10000)
                return page.eval_on_selector_all('#docConsResultados [data-cons-doc]', 'els => els.map(e => [e.dataset.consDoc, e.innerText])')
            r = consultar(numero='int-2026-0951')
            assert [x[0] for x in r] == ['c_int_pj'] and '1 documento' in page.inner_text('#docConsResumo'), r
            r = consultar(sujeito='529.982.247-25')   # nos dados fictícios, várias pessoas usam o mesmo CPF de teste
            assert r and any('João da Silva Teste' in t for _, t in r) and all('***.982.247-**' in t and '529.982.247-25' not in t for _, t in r), r
            r = consultar(sujeito='comercio demonstracao')
            assert r and all('Comércio Demonstração' in t for _, t in r), r
            page.evaluate("document.getElementById('docAbas').scrollIntoView({block: 'start'})")
            captura(page, '02a-consulta-documentos')
            r = consultar(tipo='TERMO DE ORIENTAÇÃO')
            assert r and all(t.startswith('Termo') for _, t in r), r
            r = consultar(numero='int-2026-0951')
            page.click('[data-cons-det="c_int_pj"]')
            page.wait_for_selector('#modalDocDetalhe:not(.hidden)', timeout=8000)
            page.wait_for_function("() => /INT-2026-0951/.test(document.getElementById('docDetTitulo').textContent)", timeout=10000)
            det = page.inner_text('#docDetCorpo')
            assert 'LINHA DO TEMPO' in det.upper() and 'Ciência' in det and 'nível M2' in det and 'Comércio Demonstração' in det, det
            assert 'PROCESSO DE COBRANÇA' not in det.upper(), 'cobrança só aparece no auto de infração'
            captura(page, '02a2-detalhe-documento')
            page.click('#btnDocDetFechar')
            assert page.is_hidden('#modalDocDetalhe')
            page.click('[data-cons-pdf="c_int_pj"]')
            page.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=8000)
            page.wait_for_function("() => document.getElementById('verPdfPaginas').dataset.paginas === '2'", timeout=20000)
            page.click('#btnVerPdfFechar')
            page.click('[data-cons-abrir="c_int_pj"]')
            page.wait_for_selector('#modalEmitirDoc:not(.hidden)', timeout=8000)
            page.wait_for_function("() => /INT-2026-0951/.test(document.getElementById('edStatusBadge').textContent)", timeout=10000)
            captura(page, '02b-consulta-abre-documento')
            fechar_modal(page)
            R.ok('aba Documentos fiscais → Consultar (fiscal: só os próprios, sem estatísticas): por número, sujeito passivo (nome sem acento e CPF mascarado) e tipo; Detalhes com linha do tempo; Ver PDF na tela; Entrega')

            # ------------------------------------------------ 2. Intimação de PF: só titular, representante legal e procurador
            abrir_entrega(page, 'c_int_pf')
            page.click('[data-entrega="presencial"]')
            quals = page.eval_on_selector_all('[name="edRecQualidade"]', 'els => els.map(e => e.value)')
            assert quals == ['TITULAR', 'REPRESENTANTE_LEGAL', 'PROCURADOR'], quals
            assert 'colaborador não recebe' in page.inner_text('#edRecNatureza')
            assert 'Intimação · PF' in page.inner_text('#edReguaCiencia')
            page.select_option('#edRecDocTipo', 'PASSAPORTE')
            assert page.is_visible('#edRecDocNum') and page.is_disabled('[name="edRecForma"][value="GOVBR_ICP"]')
            page.select_option('#edRecDocTipo', 'CPF')
            page.check('[name="edRecQualidade"][value="PROCURADOR"]')
            assert page.is_visible('#edRecProcuracao') and page.is_visible('#edRecOutorganteConf')
            R.ok('Intimação de PF: rádios Titular, Representante legal e Procurador (sem colaborador); estrangeiro só com a via assinada; procurador pede procuração e conferência do outorgante')

            # ------------------------------------------------ 3. e-mail e WhatsApp exigem a origem do contato
            fechar_modal(page)
            abrir_entrega(page, 'c_mail')
            page.click('[data-entrega="email"]')
            assert page.query_selector('#edEntEmailAut') is None and page.query_selector('#edEntWppAut') is None
            assert 'o envio não é ciência; sem confirmação identificada em 5 dias úteis' in page.inner_text('#edFormEmail').lower()
            page.fill('#edEntEmail', 'contato@comercio-eletronico.exemplo.test')
            page.click('#edFormEmail button[type=submit]')
            page.wait_for_timeout(400)
            assert not [c for c in chamadas() if c.get('acao') == 'enviar_email_doc']
            page.select_option('#edEntEmailOrigem', 'INFORMADO_PELO_SUJEITO')
            page.fill('#edEntEmailOrigemRef', 'Informado no atendimento de 30/11, protocolo 123')
            page.click('#edFormEmail button[type=submit]')
            page.wait_for_function("() => /O envio não é ciência/.test(document.getElementById('edSendFeedback').textContent)", timeout=8000)
            assert R.sql("select entrega_situacao || '|' || (ciencia_em is null)::text from dfp_documentos where id = 'c_mail'") == 'ENVIADO_ELETRONICO|true'
            chk = [c for c in chamadas() if c.get('acao') == 'email_destino_checar'][-1]
            assert chk['p_por'] and not chk['erro'], chk   # r2: a checagem do destino recebe o servidor e roda antes do envio
            page.click('[data-entrega="wpp"]')
            assert 'A confirmação pelo WhatsApp exige assinatura gov.br ou ICP-Brasil' in page.inner_text('#edFormWpp') and 'em 5 dias úteis' in page.inner_text('#edFormWpp')
            page.fill('#edEntWpp', '(21) 99999-0000')
            page.click('#edFormWpp button[type=submit]')
            page.wait_for_timeout(400)
            assert not [c for c in chamadas() if c.get('rpc') == 'dfp_entrega_whatsapp']
            page.select_option('#edEntWppOrigem', 'CADASTRO_MOBILIARIO')
            page.fill('#edEntWppOrigemRef', 'Cadastro mobiliário, inscrição 0001')
            with ctx.expect_page() as pop:
                page.click('#edFormWpp button[type=submit]')
            pop.value.close()
            w = [c for c in chamadas() if c.get('rpc') == 'dfp_entrega_whatsapp'][-1]
            assert not w['erro'] and w['args']['p_origem']['origem'] == 'CADASTRO_MOBILIARIO', w
            assert R.sql("select nivel_exigido from dfp_ciencia_tokens where documento_id = 'c_mail' and canal = 'WHATSAPP'") in ('N2', 'Q3')
            captura(page, '03-email-whatsapp-origem')
            R.ok('e-mail e WhatsApp: sem "autorizou" e sem origem não enviam; com origem e referência o envio vira "aguardando confirmação" (não é ciência; WhatsApp exige gov.br/ICP)')
            fechar_modal(page)

            # ------------------------------------------------ 4. recusa: AR por padrão, edital desabilitado (sem lei local)
            abrir_entrega(page, 'c_rec')
            page.click('[data-entrega="recusa"]')
            assert page.is_checked('[name="edRecusaMeio"][value="AR"]') and page.is_disabled('[name="edRecusaMeio"][value="EDITAL"]')
            tipos = page.eval_on_selector_all('#edRecusaTipo option', 'els => els.map(e => e.value)')
            assert tipos == ['RECEBER', 'INFORMAR_CPF', 'ASSINAR'], tipos
            page.select_option('#edRecusaTipo', 'INFORMAR_CPF')
            page.fill('#edRecusaCirc', 'Gerente identificado como Carlos recusou informar o CPF às 10h20')
            page.click('#edFormRecusa button[type=submit]')
            page.wait_for_function("() => /aguardando AR/.test(document.getElementById('edEntregaSituacao').textContent)", timeout=8000)
            assert R.sql("select entrega_situacao || '|' || (ciencia_em is null)::text from dfp_documentos where id = 'c_rec'") == 'AGUARDANDO_AR|true'
            R.ok('recusa (informar o CPF): AR marcado por padrão, edital desabilitado sem lei local; registrada sem ciência → aguardando AR')
            fechar_modal(page)

            # ------------------------------------------------ 5. Termo de Orientação: S1 no celular do recebedor
            abrir_entrega(page, 'c_termo')
            assert 'Termo de Orientação · PF — mínimo: confirmação no celular do recebedor (S1)' in page.inner_text('#edReguaCiencia')
            page.click('[data-entrega="presencial"]')
            assert page.query_selector('[name="edRecForma"][value="CONFIRMACAO_CELULAR"]') is not None
            page.fill('#edRecNome', 'João da Silva Teste')
            page.fill('#edRecCpf', '529.982.247-25')
            page.check('[name="edRecQualidade"][value="TITULAR"]')
            page.check('#edRecMaior18'); page.check('#edRecDocConferido')
            page.check('[name="edRecForma"][value="CONFIRMACAO_CELULAR"]')
            page.click('#edFormPresencial button[type=submit]')
            page.wait_for_selector('#edEntregaQr:not(.hidden)', timeout=8000)
            assert 'o recebedor lê o QR no celular DELE, abre o documento e confirma com o CPF' in page.inner_text('#edEntregaQrTexto')
            assert page.inner_text('#btnEdEntregaAtualizar').strip() == 'Já confirmou? Atualizar'
            token = page.get_attribute('#edEntregaQrImg', 'data-link').split('confirmar=')[1]
            captura(page, '04-qr-s1-termo')

            # 5a. a página de confirmação no aparelho do fiscal (sessão de servidor aberta) não segue
            guarda = ctx.new_page()
            guarda.on('pageerror', lambda e: erros.append(f'pageerror(guarda): {e}'))
            guarda.goto(f'{APP}?confirmar={token}')
            guarda.wait_for_selector('#confRecGuarda', timeout=8000)
            assert 'esta confirmação deve ser feita no celular de quem recebe' in guarda.inner_text('#confRecGuarda').lower()
            assert not [c for c in chamadas() if c.get('edge') == 'confirmar-recebimento']
            guarda.click('#btnConfRecInsistir')
            guarda.wait_for_selector('#btnConfRecVerDoc', timeout=8000)
            with guarda.expect_download():
                guarda.click('#btnConfRecVerDoc')
            guarda.wait_for_selector('#confRecCpf:not([disabled])', timeout=8000)
            guarda.fill('#confRecCpf', '529.982.247-25')
            guarda.check('#confRecMaior'); guarda.check('#confRecDeclaracao')
            guarda.click('#btnConfRecConfirmar')
            guarda.wait_for_selector('#confRecFinal', timeout=8000)
            assert 'não no aparelho do fiscal' in guarda.inner_text('#confRecFinal')
            assert all(c['sessao_servidor'] for c in chamadas() if c.get('edge') == 'confirmar-recebimento')
            assert R.sql("select count(*) from dfp_entregas where documento_id = 'c_termo' and evento = 'CONFIRMACAO_RECUSADA'") == '1'
            assert R.sql("select ciencia_em is null from dfp_documentos where id = 'c_termo'") == 't'
            guarda.close()
            R.ok('?confirmar= no aparelho do fiscal: aviso "deve ser feita no celular de quem recebe" e nada é consultado; se insistir, vai sessao_servidor=true e o banco recusa (aparelho do fiscal)')

            # 5b. no celular do recebedor (outro navegador, sem sessão): documento → identificação → declaração → confirmado
            # F16: o celular do recebedor está em outro fuso (Tóquio): a hora da ciência sai no fuso do MUNICÍPIO
            ctx2 = b.new_context(**{k: v for k, v in celular.items() if k not in ('geolocation', 'permissions')}, timezone_id='Asia/Tokyo')
            R.rotas(ctx2, R.PONTE_URL)
            rec = ctx2.new_page()
            rec.on('pageerror', lambda e: erros.append(f'pageerror(recebedor): {e}'))
            rec.goto(f'{APP}?confirmar={token}')
            rec.wait_for_selector('#btnConfRecVerDoc', timeout=8000)
            txt = rec.inner_text('#confRecConteudo')
            assert 'Seu nome (opcional)' not in txt and 'João da Silva Teste' in txt and 'Privacidade dos seus dados' in txt, txt[:300]
            assert rec.is_disabled('#btnConfRecConfirmar') and rec.is_disabled('#confRecCpf')
            curtos = pequenos(rec, '#confRecConteudo')
            assert not curtos, curtos
            captura(rec, '05-confirmacao-passo1')
            with rec.expect_download():
                rec.click('#btnConfRecVerDoc')
            rec.wait_for_selector('#confRecCpf:not([disabled])', timeout=8000)
            rec.fill('#confRecCpf', '123.456.789-09')
            rec.check('#confRecMaior'); rec.check('#confRecDeclaracao')
            rec.click('#btnConfRecConfirmar')
            rec.wait_for_function("() => /Tentativas restantes: 4/.test(document.getElementById('confRecConteudo').textContent)", timeout=8000)
            rec.fill('#confRecCpf', '529.982.247-25')
            rec.check('#confRecMaior'); rec.check('#confRecDeclaracao')
            assert 'Declaro, sob as penas da lei' in rec.inner_text('#confRecConteudo')
            captura(rec, '06-confirmacao-identificacao')
            rec.click('#btnConfRecConfirmar')
            rec.wait_for_selector('#confRecOk', timeout=8000)
            ok_txt = rec.inner_text('#confRecOk')
            fuso_mun = R.sql("select app.fuso('niteroi-rj')")
            esperado = R.sql(f"select to_char(usado_em at time zone '{fuso_mun}', 'DD/MM/YYYY, HH24:MI') from dfp_ciencia_tokens where documento_id = 'c_termo' and usado_em is not null")
            assert 'Ciência registrada em ' + esperado in ok_txt and f"horário do município — {fuso_mun.replace('_', ' ')}" in ok_txt, (ok_txt, esperado)
            R.ok(f'F16: página de confirmação com a hora da ciência no fuso do município ({fuso_mun}), com rótulo — o celular estava em Asia/Tokyo')
            with rec.expect_download() as dl:
                rec.click('#btnConfRecComprovante')
            assert 'CC' in dl.value.suggested_filename
            captura(rec, '07-confirmacao-ok')
            curtos = pequenos(rec, '#confRecConteudo')
            assert not curtos, curtos
            r = R.sql("select d.entrega_situacao || '|' || d.ciencia_nivel || '|' || c.qualidade || '|' || c.declaracao_versao from dfp_documentos d join dfp_ciencias c on c.id = d.ciencia_registro_id where d.id = 'c_termo'")
            assert r == 'CIENTE|S1|TITULAR|S1_V1', r
            acoes = [c['acao'] for c in chamadas() if c.get('edge') == 'confirmar-recebimento' and not c['sessao_servidor']]
            assert acoes[:2] == ['consultar', 'acessar_pdf'] and 'confirmar' in acoes and acoes[-1] == 'comprovante', acoes
            ctx2.close()
            page.click('#btnEdEntregaAtualizar')
            page.wait_for_function("() => /ciente em .*confirmação no celular do recebedor \\(S1; mínimo S1\\)/.test(document.getElementById('edEntregaSituacao').textContent)", timeout=8000)
            R.ok('S1 no Termo: o recebedor abre o documento no celular DELE (nonce), CPF errado mostra as tentativas, declaração versionada → ciente S1 e comprovante; "Já confirmou? Atualizar" no app do fiscal')
            fechar_modal(page)

            # ------------------------------------------------ 5c. Intimação de PF por gov.br: Termo de Ciência assinado (A2)
            abrir_entrega(page, 'c_int_pf')
            page.click('[data-entrega="presencial"]')
            page.fill('#edRecNome', 'João da Silva Teste')
            page.fill('#edRecCpf', '529.982.247-25')
            page.check('[name="edRecQualidade"][value="TITULAR"]')
            page.check('#edRecMaior18'); page.check('#edRecDocConferido')
            page.check('[name="edRecForma"][value="GOVBR_ICP"]')
            page.click('#edFormPresencial button[type=submit]')
            page.wait_for_selector('#edEntregaQr:not(.hidden)', timeout=8000)
            assert 'gera o Termo de Ciência, assina no gov.br ou com ICP e envia' in page.inner_text('#edEntregaQrTexto')
            token_gov = page.get_attribute('#edEntregaQrImg', 'data-link').split('confirmar=')[1]
            ctx3 = b.new_context(**{k: v for k, v in celular.items() if k not in ('geolocation', 'permissions')})
            R.rotas(ctx3, R.PONTE_URL)
            gov = ctx3.new_page()
            gov.on('pageerror', lambda e: erros.append(f'pageerror(gov): {e}'))
            gov.goto(f'{APP}?confirmar={token_gov}')
            gov.wait_for_selector('#btnConfRecVerDoc', timeout=8000)
            assert gov.query_selector('#btnConfRecConfirmar') is None and gov.inner_text('#btnConfRecTermo').strip() == 'Gerar Termo de Ciência'
            with gov.expect_download():
                gov.click('#btnConfRecVerDoc')
            gov.wait_for_selector('#confRecCpf:not([disabled])', timeout=8000)
            gov.fill('#confRecCpf', '529.982.247-25')
            gov.check('#confRecMaior'); gov.check('#confRecDeclaracao')
            with gov.expect_download() as dl:
                gov.click('#btnConfRecTermo')
            termo = open(dl.value.path(), 'rb').read()
            assert b'TERMO DE CIENCIA INT-2026-0952' in termo, termo[:120]
            gov.wait_for_selector('text=Enviar termo assinado', timeout=8000)
            gov.set_input_files('#confRecArquivo', files=[{'name': 'termo-assinado.pdf', 'mimeType': 'application/pdf', 'buffer': termo + b'% assinado CPF=12345678909'}])
            gov.wait_for_function("() => /Assinatura não aceita/.test(document.getElementById('confRecConteudo').textContent)", timeout=8000)
            assert 'não é o do recebedor' in gov.inner_text('#confRecAviso')
            gov.set_input_files('#confRecArquivo', files=[{'name': 'termo-assinado.pdf', 'mimeType': 'application/pdf', 'buffer': termo + b'% assinado CPF=52998224725'}])
            gov.wait_for_selector('#confRecOk', timeout=8000)
            assert 'Nível: A2' in gov.inner_text('#confRecOk')
            captura(gov, '07b-confirmacao-govbr')
            assert R.sql("select ciencia_nivel || '|' || entrega_situacao from dfp_documentos where id = 'c_int_pf'") == 'A2|CIENTE'
            ctx3.close()
            R.ok('gov.br do recebedor (Intimação de PF): "Gerar Termo de Ciência" → assinatura com CPF de outra pessoa recusada (motivo na tela) → "Enviar termo assinado" com o CPF do recebedor → ciente A2')
            fechar_modal(page)

            # ------------------------------------------------ 6. Pós-Campo: ninguém atendeu, AR devolvido, edital só pela chefia
            abrir_entrega(page, 'c_ar')
            page.click('[data-entrega="ausente"]')
            page.wait_for_function("() => /Localização obtida/.test(document.getElementById('edAusGeo').textContent)", timeout=10000)
            page.fill('#edAusDesc', 'Portão fechado, ninguém atendeu às 9h; vizinho disse que viajou')
            page.click('#edFormAusente button[type=submit]')     # sem a foto: não envia
            page.wait_for_timeout(300)
            assert R.sql("select count(*) from dfp_entregas where documento_id = 'c_ar' and evento = 'TENTATIVA_FRUSTRADA'") == '0'
            page.set_input_files('#edAusFoto', files=[{'name': 'fachada.png', 'mimeType': 'image/png', 'buffer': PNG + b'fachada'}])
            page.click('#edFormAusente button[type=submit]')
            page.wait_for_function("() => document.getElementById('edFormAusente').classList.contains('hidden')", timeout=8000)
            assert R.sql("select (detalhes->'geo_aprox') is not null and (detalhes->'geo') is null from dfp_entregas where documento_id = 'c_ar' and evento = 'TENTATIVA_FRUSTRADA'") == 't'   # posição exata só na tabela cifrada
            assert R.sql("select detalhes->>'foto_path' like 'niteroi-rj/ciencia/c_ar_tentativa_%' from dfp_entregas where documento_id = 'c_ar' and evento = 'TENTATIVA_FRUSTRADA'") == 't'
            fechar_modal(page)
            pos_campo(page)
            page.click('#pcEntregas [data-ent="AR_POSTADO"][data-doc="c_ar"]')
            page.wait_for_function("() => document.getElementById('pcEntEndereco').value.includes('Ausente')", timeout=8000)
            page.fill('#pcEntCodigo', 'AB123456789BR')
            page.select_option('#pcEntEnderecoOrigem', 'ATO')
            page.click('#pcFormEntrega button[type=submit]')
            page.wait_for_selector('#pcEntregas [data-ent="AR_DEVOLVIDO"][data-doc="c_ar"]', timeout=8000)
            page.click('#pcEntregas [data-ent="AR_DEVOLVIDO"][data-doc="c_ar"]')
            motivos = page.eval_on_selector_all('#pcEntMotivo option', 'els => els.map(e => e.value)')
            assert 'NAO_EXISTE_NUMERO' in motivos and 'FALECIDO' in motivos
            page.select_option('#pcEntMotivo', 'AUSENTE')
            page.click('#pcFormEntrega button[type=submit]')    # sem a imagem: não envia
            page.wait_for_timeout(300)
            assert R.sql("select entrega_situacao from dfp_documentos where id = 'c_ar'") == 'AGUARDANDO_AR'
            page.set_input_files('#pcEntArquivo', files=[{'name': 'ar.png', 'mimeType': 'image/png', 'buffer': PNG + b'ar-devolvido'}])
            page.click('#pcFormEntrega button[type=submit]')
            page.wait_for_function("() => document.getElementById('pcFormEntrega').classList.contains('hidden')", timeout=8000)
            page.wait_for_function("() => /Aguardando edital/.test((document.querySelector('[data-pendente=\"c_ar\"]') || {}).textContent || '')", timeout=8000)
            card = page.inner_text('[data-pendente="c_ar"]')
            assert 'A chefia autoriza' in card and page.query_selector('[data-pendente="c_ar"] [data-ent="EDITAL"]') is None \
                and page.query_selector('[data-pendente="c_ar"] [data-ent="EDITAL_AUTORIZAR"]') is None and not page.is_visible('#pcEdital'), card
            assert page.query_selector('[data-ent="EDITAL_INCERTO"]') is None
            captura(page, '08-pos-campo-fiscal')
            R.ok('Pós-Campo (fiscal): "Ninguém atendeu" com foto e localização; AR postado (origem do endereço) e devolvido com imagem → aguardando edital, sem botão de edital para o fiscal')

            # 6b. diligência (r2): "A diligência localizou o endereço?" Sim/Não; Sim exige o endereço (ainda que o mesmo) e volta para entrega
            page.click('#pcEntregas [data-ent="DILIGENCIA"][data-doc="c_dil"]')
            page.wait_for_selector('#pcEntLocalizado:not(.hidden)')
            assert page.eval_on_selector_all('[name="pcEntLocalizado"]', 'els => els.map(e => e.value)') == ['SIM', 'NAO'] and not page.is_visible('#pcEntNovoEndereco')
            page.select_option('#pcEntDilTipo', 'CADASTRO_IMOBILIARIO')
            page.fill('#pcEntFonte', 'Cadastro imobiliário municipal')
            page.fill('#pcEntResultado', 'Consta o mesmo endereço do ato, imóvel ocupado pela titular')
            n_dil = len([c for c in chamadas() if c.get('rpc') == 'dfp_entrega_diligencia'])
            page.click('#pcFormEntrega button[type=submit]')     # sem Sim/Não: não envia
            page.wait_for_timeout(300)
            assert len([c for c in chamadas() if c.get('rpc') == 'dfp_entrega_diligencia']) == n_dil
            page.check('[name="pcEntLocalizado"][value="SIM"]')
            page.wait_for_function("() => document.getElementById('pcEntNovoEndereco').value.includes('Diligência')", timeout=8000)
            curtos = pequenos(page, '#pcFormEntrega')
            assert not curtos, curtos
            captura(page, '08b-diligencia-sim-nao')
            page.click('#pcFormEntrega button[type=submit]')
            page.wait_for_function("() => document.getElementById('pcFormEntrega').classList.contains('hidden')", timeout=8000)
            d_ = [c for c in chamadas() if c.get('rpc') == 'dfp_entrega_diligencia'][-1]
            assert not d_['erro'] and d_['args']['p']['endereco_localizado'] == 'SIM' and d_['args']['p']['novo_endereco'] == 'Rua da Diligência, 8', d_
            assert R.sql("select entrega_situacao from dfp_documentos where id = 'c_dil'") == 'PRONTO_PARA_ENTREGA'
            page.wait_for_selector('#pcEntregas [data-ent="DILIGENCIA"][data-doc="c_dil2"]', timeout=8000)
            page.click('#pcEntregas [data-ent="DILIGENCIA"][data-doc="c_dil2"]')
            page.wait_for_selector('#pcEntLocalizado:not(.hidden)')
            page.select_option('#pcEntDilTipo', 'CNPJ_RECEITA')
            page.fill('#pcEntFonte', 'Cadastro de contribuintes')
            page.fill('#pcEntResultado', 'Nenhum endereço atual localizado para o sujeito')
            page.check('[name="pcEntLocalizado"][value="NAO"]')
            assert not page.is_visible('#pcEntNovoEndereco')
            page.click('#pcFormEntrega button[type=submit]')
            page.wait_for_function("() => document.getElementById('pcFormEntrega').classList.contains('hidden')", timeout=8000)
            d_ = [c for c in chamadas() if c.get('rpc') == 'dfp_entrega_diligencia'][-1]
            assert not d_['erro'] and d_['args']['p']['endereco_localizado'] == 'NAO' and 'novo_endereco' not in d_['args']['p'], d_
            assert R.sql("select entrega_situacao from dfp_documentos where id = 'c_dil2'") == 'PESQUISA_ENDERECO'
            R.ok('diligência: rádios "localizou o endereço?" Sim/Não (sem escolha não envia); Sim leva o endereço (mesmo do ato) e o ato volta para entrega; Não fica em pesquisa de endereço')

            # 6c. AR recebido (r2): "é o titular" só se o nome de quem assinou for o do destinatário (PF); o erro do banco é explicado na tela
            page.click('#pcEntregas [data-ent="AR_POSTADO"][data-doc="c_dil"]')
            page.wait_for_function("() => document.getElementById('pcEntEndereco').value.includes('Diligência')", timeout=8000)
            page.fill('#pcEntCodigo', 'AB987654321BR')
            # v2.14.1 (QA-2, mutação M6): postagem e AR em datas DIFERENTES de hoje — a data gravada tem de ser a escrita no AR
            page.fill('#pcEntData', R.sql("select (current_date - 3)::text"))
            page.select_option('#pcEntEnderecoOrigem', 'DILIGENCIA')
            page.set_input_files('#pcEntComprovantePostagem', files=[{'name': 'postagem.png', 'mimeType': 'image/png', 'buffer': PNG + b'postagem'}])
            page.click('#pcFormEntrega button[type=submit]')
            page.wait_for_selector('#pcEntregas [data-ent="AR_RECEBIDO"][data-doc="c_dil"]', timeout=8000)
            page.click('#pcEntregas [data-ent="AR_RECEBIDO"][data-doc="c_dil"]')
            assert 'só vale em ato de pessoa física e se o nome de quem assinou o AR for o do destinatário' in page.inner_text('#pcEntTitularAjuda')
            data_ar = R.sql("select (current_date - 1)::text")
            page.fill('#pcEntDataAr', data_ar)
            page.fill('#pcEntRecebedor', 'Carlos Vizinho Teste')
            page.select_option('#pcEntEhTitular', 'true')
            page.set_input_files('#pcEntArquivo', files=[{'name': 'ar-frente.png', 'mimeType': 'image/png', 'buffer': PNG + b'ar-frente'}])
            page.click('#pcFormEntrega button[type=submit]')
            page.wait_for_selector('#pcEntAjuda:not(.hidden)', timeout=8000)
            assert 'marque que não é o titular' in page.inner_text('#pcEntAjuda') and page.is_visible('#pcFormEntrega'), page.inner_text('#pcEntAjuda')
            assert R.sql("select ciencia_em is null from dfp_documentos where id = 'c_dil'") == 't'
            page.select_option('#pcEntEhTitular', 'false')
            page.click('#pcFormEntrega button[type=submit]')
            page.wait_for_function("() => document.getElementById('pcFormEntrega').classList.contains('hidden')", timeout=8000)
            r = R.sql("select d.ciencia_meio || '|' || c.qualidade from dfp_documentos d join dfp_ciencias c on c.id = d.ciencia_registro_id where d.id = 'c_dil'")
            assert r == 'AR|TERCEIRO_NO_DOMICILIO', r
            gravadas = R.sql("select string_agg(distinct detalhes->>'data_ar', ',') from dfp_entregas where documento_id = 'c_dil' and detalhes ? 'data_ar'")
            assert gravadas == data_ar, ('a data do AR gravada tem de ser a escrita no AR (não a de hoje)', gravadas, data_ar)
            ar_ = [c for c in chamadas() if c.get('rpc') == 'dfp_entrega_ar' and (c.get('args') or {}).get('p_evento') in ('POSTADO', 'RECEBIDO')]
            assert ar_[-1]['args']['p']['comprovante_path'].startswith('niteroi-rj/ciencia/c_dil_ar_') \
                and [x for x in ar_ if x['args']['p_evento'] == 'POSTADO'][-1]['args']['p']['comprovante_postagem_path'].startswith('niteroi-rj/ciencia/c_dil_postagem_'), ar_[-1]
            R.ok('AR recebido de PF: "é o titular" com outro nome é recusado e explicado na tela; como "outra pessoa no endereço" → ciência por AR (terceiro no domicílio); imagens com o id do ato no nome')
            ctx.close()

            ctxc = b.new_context(**celular)
            R.rotas(ctxc, R.PONTE_URL)
            pc = entrar(ctxc, COORD, SENHA_C, erros, '#view-distribuicao:not(.hidden)')
            pos_campo(pc)
            assert pc.is_visible('#pcRenovarBox') and pc.is_visible('#pcEdital')
            pc.click('#pcEntregas [data-ent="EDITAL_AUTORIZAR"][data-doc="c_ar"]')
            pc.wait_for_function("() => /Pressupostos atendidos/.test(document.getElementById('pcEntPressupostos').textContent)", timeout=8000)
            pc.fill('#pcEntFundamentacao', 'Tentativa pessoal frustrada com foto e AR devolvido por ausência; endereço confirmado no cadastro.')
            assert 'despacho assinado' in pc.inner_text('#pcFormEntrega') and 'protocolo do processo no SEI' in pc.inner_text('#pcFormEntrega')
            n_aut = len([c for c in chamadas() if c.get('rpc') == 'dfp_entrega_edital_autorizar'])
            pc.click('#pcFormEntrega button[type=submit]')       # sem despacho nem SEI: bloqueado no app
            pc.wait_for_timeout(400)
            assert len([c for c in chamadas() if c.get('rpc') == 'dfp_entrega_edital_autorizar']) == n_aut and pc.is_visible('#pcFormEntrega')
            pc.set_input_files('#pcEntDespacho', files=[{'name': 'despacho.pdf', 'mimeType': 'application/pdf', 'buffer': b'%PDF-1.4 despacho assinado (teste)'}])
            pc.fill('#pcEntSei', '0001.000001/2026-01')
            pc.click('#pcFormEntrega button[type=submit]')
            pc.wait_for_function("() => document.getElementById('pcFormEntrega').classList.contains('hidden')", timeout=8000)
            aut = [c for c in chamadas() if c.get('rpc') == 'dfp_entrega_edital_autorizar'][-1]
            assert not aut['erro'] and aut['args']['p']['despacho_path'].startswith('niteroi-rj/ciencia/c_ar_despacho_edital_'), aut
            with pc.expect_download() as dl:
                pc.click('#pcEdital')
            extrato = open(dl.value.path(), encoding='utf-8').read()
            assert 'INT-2026-0956' in extrato and '15 (quinze) dias após a data desta publicação' in extrato and 'Código de Posturas' in extrato, extrato[:400]
            pc.click('#pcEntregas [data-ent="EDITAL"][data-doc="c_ar"]')
            pc.fill('#pcEntEdicao', '1234')
            pc.fill('#pcEntPagina', '12')
            pc.set_input_files('#pcEntArquivo', files=[{'name': 'do.pdf', 'mimeType': 'application/pdf', 'buffer': b'%PDF-1.4 diario oficial'}])
            pc.click('#pcFormEntrega button[type=submit]')
            pc.wait_for_function("() => document.getElementById('pcFormEntrega').classList.contains('hidden')", timeout=8000)
            r = R.sql("select ciencia_meio || '|' || (ciencia_em - current_date)::text || '|' || ciencia_nivel from dfp_documentos where id = 'c_ar'")
            assert r == 'DIARIO_OFICIAL|15|EDITAL', r
            ed_ = [c for c in chamadas() if c.get('rpc') == 'dfp_entrega_edital'][-1]
            assert ed_['args']['p']['arquivo_path'].startswith('niteroi-rj/ciencia/c_ar_diario_oficial_'), ed_
            R.ok('chefia: pressupostos do edital conferidos; sem despacho assinado nem SEI não autoriza (nenhuma chamada); com despacho (id do ato no nome) → extrato com o Código de Posturas e 15 dias → publicação registrada (ciência = publicação + 15)')
            captura(pc, '09-pos-campo-chefia')
            ctxc.close()

            # ------------------------------------------------ 7. validador público: nível × mínimo, iniciais, prazo, comprovante
            ctxp = b.new_context(**{k: v for k, v in celular.items() if k not in ('geolocation', 'permissions')})
            R.rotas(ctxp, R.PONTE_URL)
            pub = ctxp.new_page()
            pub.on('pageerror', lambda e: erros.append(f'pageerror(validador): {e}'))
            pub.goto(f'{APP}?validar=INT-2026-0951&cod=CIENCIA951&m=niteroi-rj')
            pub.wait_for_function("() => /AUTÊNTICO/.test(document.getElementById('valDocResult').innerText)", timeout=8000)
            q = pub.inner_text('#valCienciaQuadro')
            assert re.search(r'Ciência em \d\d/\d\d/\d{4}', q) and 'meio pessoal' in q and 'nível M2 (mínimo N2: atende)' in q and 'recebido por' in q \
                and '(representante legal)' in q and 'Prazo começou em' in q and 'SHA-256 do comprovante' in q, q
            assert 'Maria Demonstracao Souza' not in pub.inner_text('#valDocResult') and '529.982' not in pub.inner_text('#valDocResult')
            with pub.expect_download() as dl:
                pub.click('#btnValComprovante')
            pub.set_input_files('#valInputPdfFile', dl.value.path())
            pub.wait_for_function("() => /comprovante de ciência registrado/.test(document.getElementById('valPdfHashResult').textContent)", timeout=8000)
            captura(pub, '10-validador-ciencia')
            # F3/F9: a chefia abre a renovação (vício formal) e a nova entrega muda a situação (recusa → AR); ciencia_em/nível antigos
            # continuam no registro, mas o validador NÃO mostra verde/"atende"/prazo/comprovante, e o comprovante sai 'sem_ciencia'
            r_ = rpc_como(COORD, 'dfp_ciencia_abrir_renovacao', {'p_documento_id': 'c_int_pj',
                                                                 'p_motivo': 'Vício formal: a via assinada foi fotografada sem o número do ato visível.'})
            assert not r_.get('error'), r_
            pub.goto(f'{APP}?validar=INT-2026-0951&cod=CIENCIA951&m=niteroi-rj')
            pub.wait_for_function("() => /AUTÊNTICO/.test(document.getElementById('valDocResult').innerText)", timeout=8000)
            assert 'ciência em renovação por vício formal' in pub.inner_text('#valCienciaQuadro')
            r_ = rpc_como(FISCAL, 'dfp_entrega_recusa', {'p_documento_id': 'c_int_pj', 'p_subsidiario': 'AR',
                                                         'p_circunstancias': 'Representante recusou receber a nova via às 11h', 'p_tipo': 'RECEBER'})
            assert not r_.get('error'), r_
            assert R.sql("select entrega_situacao || '|' || (ciencia_em is not null)::text || '|' || coalesce(ciencia_nivel, '-') from dfp_documentos where id = 'c_int_pj'") == 'AGUARDANDO_AR|true|M2'
            pub.goto(f'{APP}?validar=INT-2026-0951&cod=CIENCIA951&m=niteroi-rj')
            pub.wait_for_function("() => /AUTÊNTICO/.test(document.getElementById('valDocResult').innerText)", timeout=8000)
            q = pub.inner_text('#valCienciaQuadro')
            html_q = pub.inner_html('#valCienciaQuadro')
            assert 'ciência anterior não vigente' in q and 'aguardando AR' in q and 'atende' not in q and 'Prazo começou' not in q \
                and 'Ciência em' not in q and 'bg-emerald' not in html_q and pub.query_selector('#btnValComprovante') is None, (q, html_q)
            cpv = post('/functions/v1/validar-documento', {'acao': 'comprovante', 'numero': 'INT-2026-0951', 'codigo': 'CIENCIA951', 'municipio': 'niteroi-rj'})
            assert cpv.get('status') == 'sem_ciencia' and 'pdf_base64' not in cpv, cpv
            captura(pub, '10c-validador-renovacao')
            R.ok('F3/F9: ciência em renovação + nova entrega (AGUARDANDO_AR) → validador sem verde, sem "atende", sem prazo e sem botão do comprovante ("ciência anterior não vigente"); comprovante já gerado não sai mais (sem_ciencia)')
            pub.goto(f'{APP}?validar=INT-2026-0954&cod=CIENCIA954&m=niteroi-rj')
            pub.wait_for_function("() => /AUTÊNTICO/.test(document.getElementById('valDocResult').innerText)", timeout=8000)
            assert 'ainda não registrada — os prazos não começaram a correr' in pub.inner_text('#valCienciaQuadro') and 'aguardando AR' in pub.inner_text('#valCienciaQuadro')
            pub.goto(f'{APP}?validar=INT-2026-0955&cod=CIENCIA955&m=niteroi-rj')
            pub.wait_for_function("() => /AUTÊNTICO/.test(document.getElementById('valDocResult').innerText)", timeout=8000)
            com = pub.inner_text('#valComunicacaoEletronica')
            assert 'e-mail entregue em' in com and 'link acessado — não é ciência' in com, com
            assert 'ainda não registrada — os prazos não começaram a correr' in pub.inner_text('#valCienciaQuadro')
            assert 'recebimento confirmado' not in pub.inner_text('#valDocResult')
            captura(pub, '10b-validador-link-acessado')
            ctxp.close()
            R.ok('validador público: "Ciência em … — meio pessoal — nível M2 (mínimo N2: atende) — recebido por iniciais (representante legal)", prazo, SHA-256 e comprovante conferido; sem ciência: "os prazos não começaram a correr" + situação; e-mail entregue e "link acessado — não é ciência" (a ciência só pelos campos ciencia_*)')

            # ------------------------------------------------ 8. preferências do administrador (produção sem fundamento → faixa vermelha)
            R.sql("update dfp_tenants set demonstracao = false where id = 'niteroi-rj'")
            ctxa = b.new_context(**celular)
            R.rotas(ctxa, R.PONTE_URL)
            pa = entrar(ctxa, ADMIN, SENHA_A, erros, '#view-distribuicao:not(.hidden)')
            pa.wait_for_selector('[data-tab="equipe"]', state='attached', timeout=10000)
            pa.evaluate("document.querySelector('[data-tab=\"equipe\"]').click()")
            pa.wait_for_selector('#view-equipe:not(.hidden)')
            pa.wait_for_function("() => /falta cadastrar/.test(document.getElementById('faixaFundamentoCiencia').textContent)", timeout=8000)
            assert pa.is_visible('#faixaFundamentoCiencia')
            pa.click('[data-admin-ir="municipio"]')
            pa.wait_for_selector('#prefNivelGrade select', timeout=8000)
            for velho in ['#prefNivelRecebedor', '#prefTacitaDias', '#prefWppCiencia']:
                assert pa.query_selector(velho) is None, velho
            assert 'Ciência tácita e envio de WhatsApp como ciência: não vigentes — o Código de Posturas exige confirmação' in pa.inner_text('#formPreferencias')
            ops_termo = pa.eval_on_selector_all('[data-nivel-tipo="TERMO DE ORIENTAÇÃO"][data-nivel-nat="PF"] option', 'els => els.map(e => e.value)')
            ops_int = pa.eval_on_selector_all('[data-nivel-tipo="INTIMAÇÃO"][data-nivel-nat="PJ"] option', 'els => els.map(e => e.value)')
            assert ops_termo == ['S1', 'N2', 'Q3'] and ops_int == ['N2', 'Q3'], (ops_termo, ops_int)
            assert len(pa.query_selector_all('#prefNivelGrade select')) == 10
            assert pa.is_visible('#prefCienciaFaixa') and pa.is_checked('#prefInicioDiaUtil')
            pa.fill('#prefLeiPosturas', 'Lei nº 0000/0000 — fictícia (teste)')
            pa.fill('#prefArtigoCiencia', 'art. 0º — fictício (teste)')
            pa.fill('#prefAtoNivel', 'Decreto nº 0000/0000 — fictício (teste)')
            pa.select_option('[data-nivel-tipo="AUTO DE INFRAÇÃO"][data-nivel-nat="PJ"]', 'Q3')
            pa.fill('#prefEditalDias', '20')
            # F7: meios do Código de Posturas — eletrônico marcado por padrão; DTE só com a lei do DTE
            assert pa.is_checked('#prefMeioEletronico') and pa.is_disabled('#prefMeioDte') and not pa.is_checked('#prefMeioDte')
            pa.fill('#prefLeiDte', 'Lei nº 0001/0000 — fictícia (teste DTE)')
            pa.dispatch_event('#prefLeiDte', 'input')
            assert not pa.is_disabled('#prefMeioDte')
            pa.check('#prefMeioDte')
            captura(pa, '11-preferencias-ciencia')
            pa.click('#formPreferencias button[type=submit]')
            pa.wait_for_function("() => document.getElementById('faixaFundamentoCiencia').classList.contains('hidden')", timeout=8000)
            r = R.sql("select (settings->'ciencia'->'nivel_minimo'->'AUTO DE INFRAÇÃO'->>'PJ') || '|' || (settings->'ciencia'->>'edital_dias') || '|' || (settings->'ciencia'->'fundamento'->>'artigo_ciencia') || '|' || (settings->'ciencia' ? 'eletronica_tacita_dias')::text || '|' || (settings->'prazos'->>'inicio_dia_util') from tenants where slug = 'niteroi-rj'")
            assert r == 'Q3|20|art. 0º — fictício (teste)|false|true', r
            meios = R.sql("select settings->'ciencia'->'meios' from tenants where slug = 'niteroi-rj'")
            assert json.loads(meios) == ['PESSOAL', 'AR', 'EDITAL', 'ELETRONICO_CONFIRMADO', 'DOMICILIO_ELETRONICO'], meios
            pa.wait_for_function("() => document.getElementById('prefMeioDte').checked && !document.getElementById('prefMeioDte').disabled", timeout=5000)
            curtos = pequenos(pa, '#prefCienciaBox')
            assert not curtos, curtos
            R.ok('preferências: sem tácita, sem "WhatsApp é ciência" e sem nível único; grade 5 tipos × PF/PJ limitada ao piso; fundamento legal; faixa vermelha some ao cadastrar; F7: caixas de meios (eletrônico marcado; DTE só com a lei do DTE) gravadas em ciencia.meios')
            ctxa.close()
            b.close()
    except Exception:
        print('ERROS:', erros)
        raise
    finally:
        bridge.terminate()
        web.terminate()
    if erros:
        print('ERROS DE JAVASCRIPT:', erros)
        sys.exit(1)
    print(f'\n== RESULTADO ENTREGA E CIÊNCIA v2.11 (celular 390x844): {R.ok_count} verificações passaram, 0 erros de JavaScript; capturas em {CAPT}')


if __name__ == '__main__':
    main()
