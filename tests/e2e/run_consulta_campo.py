#!/usr/bin/env python3
"""v2.13.1 — CONSULTA DE DOCUMENTOS PELO FISCAL EM CAMPO (celular 390x844), cliente Supabase simulado + ponte para o Postgres com
TODAS as migrações. Cobre:
  • busca rápida no início do modo de campo (Minhas Demandas): campo único "CNPJ, CPF, razão social ou nº do documento" + chips de
    período (Hoje, 7 dias, 30 dias, Este ano, Escolher datas) — um toque abre Documentos › Consultar já filtrado;
  • Consultar com rótulos explícitos (CNPJ/CPF ou razão social, Nº, Tipo, Situação, Data de emissão de/até com os mesmos chips);
  • o fiscal EMITE e encontra o documento por CNPJ, por parte da razão social SEM ACENTO, por CPF, por número e por data;
  • atalho "Meus documentos" no menu do usuário (só do fiscal); só os documentos do próprio fiscal;
  • revisão 2.13.1: raiz do CNPJ sem pontuação busca por CNPJ; documento recusado pelo servidor não entra no índice do aparelho;
  • SEM SINAL: a consulta usa o índice guardado (cifrado) no aparelho — "mostrando o que está guardado neste aparelho";
  • AMBIENTE DE TESTES: a aba Documentos aparece; o documento simulado fica só no aparelho (metadados + PDF), a consulta funciona
    com os mesmos filtros, sobrevive a recarregar a página e NADA vai ao banco (nenhuma gravação nem consulta de documentos);
  • chefia continua com a consulta do município e as estatísticas.
Todos os dados são fictícios. Capturas em build/capturas-consulta-campo/.
Uso: PGHOST=/tmp PGPORT=5433 PGUSER=postgres python3 tests/e2e/run_consulta_campo.py"""
import json
import re
import os
import subprocess
import sys
import time
import urllib.request
from datetime import date, timedelta
from zoneinfo import ZoneInfo
from datetime import datetime

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run_e2e as R  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

FISCAL, SENHA_F = 'fiscal.campo@fazenda.niteroi.rj.gov.br', 'FiscalCampo2026'
COORD, SENHA_C = 'coord.e2e@fazenda.niteroi.rj.gov.br', 'CoordForte2026'
CAPT = os.path.join(R.RAIZ, 'build', 'capturas-consulta-campo')
APP = R.APP_URL + '/index.html'
PONTE = R.PONTE_URL
HOJE = datetime.now(ZoneInfo('America/Sao_Paulo')).date()
SNAP = ("select string_agg(t || ':' || n, ',' order by t) from (select c.relname::text t, (xpath('/row/n/text()', query_to_xml("
        "format('select count(*) as n from public.%I', c.relname), false, true, '')))[1]::text n from pg_class c join pg_namespace s "
        "on s.oid = c.relnamespace where s.nspname = 'public' and c.relkind = 'r' union all select 'storage.objects', count(*)::text "
        "from storage.objects) z")


def preparar():
    R.preparar_banco()
    R.sql(f"""update dfp_tenants set demonstracao = true where id = 'niteroi-rj';
      insert into dfp_servidores (id, tenant_id, nome, matricula, coord, role, email) values
        ('u_fc', 'niteroi-rj', 'FISCAL CAMPO E2E', '1.777.000-7', 'Licenciamento', 'fiscal', '{FISCAL}');
      insert into auth.users (email) values ('{FISCAL}');
      set session_replication_role = replica;
      insert into dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome,
                                  razao_social, cnpj, endereco, data_fato, emitido_em, prazo_dias, payload, assinatura_meio, entrega_situacao,
                                  pdf_path, hash_pdf_sha256, hash_conteudo_sha256) values
        ('c_rec', 'niteroi-rj', 'INTIMAÇÃO', 2026, 981, 'INT-2026-0981', 'CAMPO0981', 'EMITIDO', 'u_fc', 'FISCAL CAMPO E2E',
         'Mercearia Recente Teste Ltda', '11.444.777/0001-61', 'Rua do Recente, 81', current_date - 3, now() - interval '3 days', 10,
         '{{"exigencia": "Retirar o toldo"}}', null, 'AGUARDANDO_ASSINATURA', 'niteroi-rj/2026/INT-2026-0981_c_rec.pdf', repeat('a', 64), repeat('b', 64)),
        ('c_ant', 'niteroi-rj', 'NOTIFICAÇÃO', 2026, 982, 'NOT-2026-0982', 'CAMPO0982', 'ASSINADO', 'u_fc', 'FISCAL CAMPO E2E',
         'Açougue São Jorge Antigo Teste', '529.982.247-25', 'Travessa do Açougue, 82', current_date - 40, now() - interval '40 days', null,
         '{{}}', 'GOVBR', 'CIENTE', 'niteroi-rj/2026/NOT-2026-0982_c_ant.pdf', repeat('c', 64), repeat('d', 64)),
        ('c_velho', 'niteroi-rj', 'TERMO DE ORIENTAÇÃO', 2025, 983, 'TO-2025-0983', 'CAMPO0983', 'ASSINADO', 'u_fc', 'FISCAL CAMPO E2E',
         'Quitanda do Ano Passado Teste', '', 'Rua Antiga, 83', current_date - 400, now() - interval '400 days', null,
         '{{}}', 'GOVBR', 'CIENTE', 'niteroi-rj/2025/TO-2025-0983_c_velho.pdf', repeat('e', 64), repeat('f', 64)),
        ('c_outro', 'niteroi-rj', 'INTIMAÇÃO', 2026, 984, 'INT-2026-0984', 'CAMPO0984', 'EMITIDO', 'u_fiscal', 'FISCAL E2E',
         'Bar de Outro Fiscal Teste', '11.222.333/0001-81', 'Rua de Outro, 84', current_date - 1, now() - interval '1 day', 10,
         '{{}}', null, 'AGUARDANDO_ASSINATURA', 'niteroi-rj/2026/INT-2026-0984_c_outro.pdf', repeat('1', 64), repeat('2', 64));
      update dfp_documentos set ciencia_em = current_date - 39 where id in ('c_ant', 'c_velho');
      set session_replication_role = origin;""")


def ponte(caminho, corpo):
    req = urllib.request.Request(PONTE + caminho, data=json.dumps(corpo).encode(), method='POST', headers={'Content-Type': 'application/json'})
    return json.loads(urllib.request.urlopen(req).read() or b'{}')


def chamadas():
    return json.loads(urllib.request.urlopen(PONTE + '/__chamadas').read())


def captura(page, nome):
    os.makedirs(CAPT, exist_ok=True)
    page.screenshot(path=os.path.join(CAPT, f'{nome}.png'), full_page=False)


ALVOS = """(sel) => [...document.querySelectorAll(sel)].filter((e) => e.offsetParent && getComputedStyle(e).visibility !== 'hidden')
  .map((e) => [e.id || e.dataset.periodo || e.textContent.trim().slice(0, 40), Math.round(e.getBoundingClientRect().height)]).filter((x) => x[1] < 44)"""


def main():
    preparar()
    bridge = subprocess.Popen([sys.executable, '-I', os.path.join(R.E2E, 'bridge.py'), R.DB, str(R.PORTA_PONTE)], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    bridge.stdout.readline()
    web = subprocess.Popen([sys.executable, '-m', 'http.server', str(R.PORTA_APP), '--bind', '127.0.0.1', '--directory', R.APP],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(0.8)
    for e, s in [(FISCAL, SENHA_F), (COORD, SENHA_C), ('mplaranja@sandbox.dfp-campo.test', 'cloud7')]:
        ponte('/__senha', {'email': e, 'password': s})
    erros = []
    try:
        with sync_playwright() as p:
            b = p.chromium.launch(**({'executable_path': R.CHROME} if R.CHROME else {}), args=['--no-sandbox'])

            def contexto(celular=True):
                ctx = b.new_context(service_workers='block', timezone_id='America/Sao_Paulo', device_scale_factor=2 if celular else 1,
                                    **({'viewport': {'width': 390, 'height': 844}, 'has_touch': True, 'is_mobile': True} if celular
                                       else {'viewport': {'width': 1366, 'height': 900}}))
                R.rotas(ctx, PONTE)
                return ctx

            def entrar(ctx, email, senha):
                page = ctx.new_page()
                page.on('pageerror', lambda e: erros.append(f'pageerror: {e}'))
                page.on('dialog', lambda d: d.accept())
                page.goto(APP)
                page.fill('#loginEmailInput', email)
                page.fill('#loginSenhaInput', senha)
                page.click('#formTelaLogin button[type=submit]')
                page.wait_for_selector('.view-section:not(.hidden)', timeout=10000)
                page.wait_for_timeout(500)
                return page

            def resultado(page):
                page.wait_for_function("() => !/Buscando/.test(document.getElementById('docConsResumo').textContent)", timeout=10000)
                page.wait_for_timeout(150)
                return page.eval_on_selector_all('#docConsResultados [data-cons-doc]', 'els => els.map(e => e.dataset.consDoc)')

            def numeros(page):
                return page.eval_on_selector_all('#docConsResultados [data-cons-doc] strong', 'els => els.map(e => e.textContent.trim())')

            def busca_rapida(page, texto, chip=None):
                page.locator('[data-tab="minhas-demandas"]:visible').first.click()
                page.wait_for_selector('#mdBuscaDocs:not(.hidden)', timeout=8000)
                page.fill('#mdBuscaDocsTexto', texto)
                page.evaluate("() => { document.getElementById('docConsResumo').textContent = 'Buscando…'; }")
                if chip:
                    page.click(f'[data-periodo-chips="md"] [data-periodo="{chip}"]')
                else:
                    page.click('#mdBuscaDocs button[type=submit]')
                page.wait_for_selector('#view-documentos:not(.hidden) #docPainelConsultar:not(.hidden)', timeout=8000)
                return resultado(page)

            def chip_consulta(page, chip):
                page.evaluate("() => { document.getElementById('docConsResumo').textContent = 'Buscando…'; }")
                page.click(f'[data-periodo-chips="cons"] [data-periodo="{chip}"]')
                return resultado(page)

            def limpar_consulta(page):
                page.evaluate("() => { document.getElementById('docConsResumo').textContent = 'Buscando…'; }")
                page.click('#docConsLimpar')
                return resultado(page)

            def emitir(page, razao, cnpj, endereco, recusado=False):
                page.locator('[data-tab="minhas-demandas"]:visible').first.click()
                page.click('#btnNovaOficio')
                page.wait_for_selector('#view-ficha:not(.hidden)')
                page.fill('#fvRazaoSocial', razao)
                page.fill('#fvEndereco', endereco)
                page.fill('#fvCnpj', cnpj)
                page.fill('#fvIrregularidades', 'Mercadorias expostas no passeio')
                page.click('#btnSalvarRascunho')
                page.wait_for_timeout(600)
                page.click('#btnEmitirDocFicha')
                page.wait_for_selector('#modalEmitirDoc:not(.hidden)')
                page.select_option('#edTipo', 'INTIMAÇÃO')
                page.fill('#edCnpj', cnpj)
                page.fill('#edExigencia', 'Retirar as mercadorias do passeio')
                page.fill('#edBaseLegal', 'Art. 121 da Lei 2.624/2008')
                page.fill('#edPrazo', '5')
                page.fill('#edSancaoPrevista', 'Art. 150 da Lei 2.624/2008 (multa)')
                if recusado:
                    # v2.14.1 (APP-ERR-1): o ato recusado pelo servidor NÃO abre na tela como se valesse — só o aviso com o motivo
                    page.click('#btnEdGerarPdf')
                    page.wait_for_function("() => /Recusado pelo servidor/.test(document.getElementById('edStatusBadge').textContent)", timeout=15000)
                    page.wait_for_timeout(600)
                    assert not page.is_visible('#modalVerPdf'), 'o PDF do ato recusado abriu na tela'
                    assert 'NÃO foi emitido' in page.inner_text('#edValidationAlert'), page.inner_text('#edValidationAlert')
                    num = re.search(r'([A-Z]+-\d{4}-\d+)', page.text_content('#edStatusBadge')).group(1)
                    page.click('#btnFecharEmitirDoc')
                    return num
                R.emitir_na_tela(page)
                page.wait_for_timeout(600)
                num = page.input_value('#edNumero')
                page.click('#btnFecharEmitirDoc')
                return num

            # ================================================================== FISCAL (celular): emite e consulta em campo
            ctx = contexto()
            page = entrar(ctx, FISCAL, SENHA_F)
            page.wait_for_selector('#mdBuscaDocs:not(.hidden)', timeout=10000)
            assert 'CNPJ, CPF, razão social ou nº do documento' in page.inner_text('#mdBuscaDocs')
            chips = page.eval_on_selector_all('[data-periodo-chips="md"] [data-periodo]', 'els => els.map(e => e.textContent.trim())')
            assert chips == ['Hoje', '7 dias', '30 dias', 'Este ano', 'Escolher datas'], chips
            curtos = page.evaluate(ALVOS, '#mdBuscaDocs button, #mdBuscaDocs input')
            assert not curtos, curtos
            assert page.evaluate('() => document.documentElement.scrollWidth') <= 392
            captura(page, '00-busca-rapida-inicio')
            R.ok('início do modo de campo: busca rápida "CNPJ, CPF, razão social ou nº do documento" com chips Hoje/7 dias/30 dias/Este ano/Escolher datas (alvos ≥ 44 px)')

            num = emitir(page, 'Padaria Pão de Açúcar Teste Ltda', '11.222.333/0001-81', 'Rua da Padaria, 10')
            assert num.startswith('INT-'), num
            doc_id = R.sql(f"select id from dfp_documentos where numero_doc = '{num}'")
            assert doc_id, num
            R.ok(f'fiscal emite a intimação {num} (Padaria Pão de Açúcar Teste Ltda, CNPJ 11.222.333/0001-81)')

            r = busca_rapida(page, '11.222.333/0001-81')
            assert r == [doc_id], r   # o documento de OUTRO fiscal com o mesmo CNPJ não aparece
            assert page.input_value('#docConsSujeito') == '11.222.333/0001-81' and page.input_value('#docConsNumero') == ''
            for rot in ['CNPJ/CPF ou razão social', 'Nº do documento', 'Tipo', 'Situação', 'Data de emissão']:
                assert rot in page.inner_text('#docConsultaForm'), rot
            captura(page, '01-consulta-por-cnpj')
            r = busca_rapida(page, 'pao de acucar')
            assert r == [doc_id], r
            r = busca_rapida(page, 'sao jorge')
            assert r == ['c_ant'], r
            assert '***.982.247-**' in page.inner_text('#docConsResultados') and '529.982.247-25' not in page.inner_text('#docConsResultados')
            r = busca_rapida(page, '52998224725')
            assert r == ['c_ant'], r
            r = busca_rapida(page, 'NOT-2026-0982')
            assert r == ['c_ant'] and page.input_value('#docConsNumero') == 'NOT-2026-0982' and page.input_value('#docConsSujeito') == '', r
            r = busca_rapida(page, '0981')
            assert r == ['c_rec'], r
            # revisão 2.13.1: a raiz do CNPJ sem pontuação (8 dígitos) é CNPJ, não nº do documento
            r = busca_rapida(page, '11222333')
            assert r == [doc_id] and page.input_value('#docConsSujeito') == '11222333' and page.input_value('#docConsNumero') == '', r
            R.ok('um toque da busca rápida abre Documentos › Consultar já filtrado: por CNPJ (também a raiz sem pontuação), por parte da razão social sem acento ("pao de acucar", "sao jorge"), por CPF (lista mascarada) e por número; nada de outro fiscal')

            # período com um toque (os mesmos chips na consulta)
            todos = limpar_consulta(page)
            assert set(todos) == {doc_id, 'c_rec', 'c_ant', 'c_velho'}, todos
            assert todos[0] == doc_id, todos   # mais recente primeiro
            assert chip_consulta(page, 'hoje') == [doc_id]
            assert page.get_attribute('[data-periodo-chips="cons"] [data-periodo="hoje"]', 'aria-pressed') == 'true'
            assert page.input_value('#docConsDe') == HOJE.isoformat() == page.input_value('#docConsAte')
            assert chip_consulta(page, '7d') == [doc_id, 'c_rec']
            assert chip_consulta(page, '30d') == [doc_id, 'c_rec']
            ano = chip_consulta(page, 'ano')
            esperado = [doc_id, 'c_rec'] + (['c_ant'] if (HOJE - timedelta(days=40)).year == HOJE.year else [])
            assert ano == esperado, (ano, esperado)
            page.click('[data-periodo-chips="cons"] [data-periodo="escolher"]')
            assert page.evaluate("() => document.activeElement.id") == 'docConsDe'
            page.fill('#docConsDe', (HOJE - timedelta(days=41)).isoformat())
            page.fill('#docConsAte', (HOJE - timedelta(days=39)).isoformat())
            page.evaluate("() => { document.getElementById('docConsResumo').textContent = 'Buscando…'; }")
            page.click('#docConsultaForm button[type=submit]')
            assert resultado(page) == ['c_ant']
            assert page.get_attribute('[data-periodo-chips="cons"] [data-periodo="escolher"]', 'aria-pressed') == 'true'
            captura(page, '02-consulta-periodo')
            R.ok('Consultar: data de emissão com chips Hoje / 7 dias / 30 dias / Este ano / Escolher datas (de/até), mais recente primeiro')

            # chip da busca rápida, sem texto: um toque → consulta dos últimos 7 dias
            r = busca_rapida(page, '', chip='7d')
            assert r == [doc_id, 'c_rec'] and page.get_attribute('[data-periodo-chips="cons"] [data-periodo="7d"]', 'aria-pressed') == 'true', r
            # cartão grande: tocar no cartão abre o detalhe
            page.click(f'#docConsResultados [data-cons-doc="{doc_id}"] button[data-cons-det]')
            page.wait_for_function(f"() => /{num}/.test(document.getElementById('docDetTitulo').textContent) && !/Carregando/.test(document.getElementById('docDetCorpo').textContent)", timeout=10000)
            assert 'Padaria Pão de Açúcar' in page.inner_text('#docDetCorpo')
            page.click('#btnDocDetFechar')
            R.ok('chip "7 dias" da busca rápida abre a consulta do período com um toque; tocar no cartão abre o detalhe do documento')

            # atalho "Meus documentos" no menu do usuário
            page.locator('[data-tab="minhas-demandas"]:visible').first.click()
            page.click('#btnMenuUsuario')
            assert page.is_visible('#btnMenuMeusDocs')
            page.evaluate("() => { document.getElementById('docConsResumo').textContent = 'Buscando…'; }")
            page.click('#btnMenuMeusDocs')
            page.wait_for_selector('#view-documentos:not(.hidden) #docPainelConsultar:not(.hidden)', timeout=8000)
            assert set(resultado(page)) == {doc_id, 'c_rec', 'c_ant', 'c_velho'} and not page.is_visible('#menuUsuario')
            R.ok('menu do usuário → "Meus documentos" abre a consulta com todos os documentos do fiscal (e só os dele)')

            # revisão 2.13.1: documento RECUSADO pelo servidor não entra na consulta do aparelho como "na fila"
            page.evaluate("""() => { window.__f0 = window.fetch.bind(window); window.fetch = async (u, o) => {
                const s = String(u && u.url ? u.url : u);
                if (s.includes('/rpc/dfp_emitir_documento')) return new Response(JSON.stringify({ error: { code: '22023', message: 'DFP: documento recusado (teste)' } }),
                  { status: 200, headers: { 'Content-Type': 'application/json' } });
                return window.__f0(u, o); }; }""")
            num_rec = emitir(page, 'Empresa Recusada Teste Ltda', '22.333.444/0001-81', 'Rua Recusada, 5', recusado=True)
            page.evaluate("() => { window.fetch = window.__f0; }")
            assert num_rec.startswith('INT-'), num_rec
            assert R.sql("select count(*) from dfp_documentos where razao_social = 'Empresa Recusada Teste Ltda'") == '0'
            no_indice = page.evaluate("""async (n) => (await DocsLocais.indice()).some((x) => x.numero === n)""", num_rec)
            assert not no_indice, 'documento recusado entrou no índice do aparelho'
            page.wait_for_timeout(2500)   # gravação automática da ficha
            assert R.sql("select coalesce(payload->>'intimadoNum', '') || '/' || coalesce(payload->>'intimado', 'false') from dfp_demandas where razao_social = 'Empresa Recusada Teste Ltda'") in ('/false', ''), \
                R.sql("select payload->>'intimadoNum' from dfp_demandas where razao_social = 'Empresa Recusada Teste Ltda'")
            R.ok(f'documento recusado pelo servidor ({num_rec}) fica só na fila segura com o motivo: não entra na consulta do aparelho como "na fila" nem é anotado na ficha')

            # ------------------------------------------------ SEM SINAL: índice guardado (cifrado) no aparelho
            guardado = page.evaluate("""async () => { const r = await new Promise((ok) => { const q = indexedDB.open('dfp_campo_docs_locais_v1');
                q.onsuccess = () => { const t = q.result.transaction('reg', 'readonly').objectStore('reg').getAll(); t.onsuccess = () => ok(t.result); }; });
                return JSON.stringify(r.map((x) => ({ v: x.v, iv: x.iv && x.iv.length, tipo: Object.prototype.toString.call(x.data) }))); }""")
            assert '"v":2' in guardado and 'Uint8Array' in guardado, guardado
            bruto = page.evaluate("""async () => { const r = await new Promise((ok) => { const q = indexedDB.open('dfp_campo_docs_locais_v1');
                q.onsuccess = () => { const t = q.result.transaction('reg', 'readonly').objectStore('reg').getAll(); t.onsuccess = () => ok(t.result); }; });
                return r.map((x) => new TextDecoder('latin1').decode(x.data)).join(' '); }""")
            assert 'Padaria' not in bruto and 'Mercearia' not in bruto, 'o índice no aparelho é cifrado'
            ctx.set_offline(True)
            page.wait_for_timeout(500)
            page.locator('[data-tab="minhas-demandas"]:visible').first.click()
            page.wait_for_function("() => /sem internet/.test(document.getElementById('mdBuscaDocsNota').textContent)", timeout=5000)
            page.locator('[data-tab="documentos"]:visible').first.click()
            page.wait_for_selector('#docConsAviso:not(.hidden)', timeout=8000)
            assert 'mostrando o que está guardado neste aparelho' in page.inner_text('#docConsAviso'), page.inner_text('#docConsAviso')
            r = busca_rapida(page, '11222333000181')
            assert r == [doc_id] and 'neste aparelho' in page.inner_text('#docConsResumo'), r
            assert 'mostrando o que está guardado neste aparelho' in page.inner_text('#docConsAviso')
            assert busca_rapida(page, '11222333') == [doc_id]
            assert busca_rapida(page, 'recusada') == [], 'o documento recusado não aparece sem sinal'
            r = busca_rapida(page, 'sao jorge')
            assert r == ['c_ant'], r
            r = busca_rapida(page, '529.982.247-25')
            assert r == ['c_ant'], r
            r = busca_rapida(page, 'INT-2026-0981')
            assert r == ['c_rec'], r
            r = busca_rapida(page, '', chip='7d')
            assert r == [doc_id, 'c_rec'], r
            assert page.is_disabled(f'[data-cons-abrir="{doc_id}"]')
            page.click(f'#docConsResultados [data-cons-doc="c_rec"] button[data-cons-det]')
            page.wait_for_selector('#modalDocDetalhe:not(.hidden)', timeout=5000)
            assert 'Guardado neste aparelho' in page.inner_text('#docDetSub') and 'Mercearia Recente' in page.inner_text('#docDetCorpo')
            page.click('#btnDocDetFechar')
            page.click('#docAbas [data-doc-aba="pendencias"]')
            assert 'Sem internet' in page.inner_text('#docPendLista')
            page.click('#docAbas [data-doc-aba="consultar"]')
            captura(page, '03-sem-sinal-indice-local')
            ctx.set_offline(False)
            page.wait_for_timeout(500)
            page.evaluate("() => { document.getElementById('docConsResumo').textContent = 'Buscando…'; }")
            page.click('#docConsultaForm button[type=submit]')
            resultado(page)
            assert page.is_hidden('#docConsAviso') and 'neste aparelho' not in page.inner_text('#docConsResumo')
            R.ok('sem sinal: a consulta usa o índice CIFRADO do aparelho ("mostrando o que está guardado neste aparelho") — acha por CNPJ, nome sem acento, CPF, número e período; com sinal volta ao servidor')
            ctx.close()

            # ================================================================== AMBIENTE DE TESTES (sandbox): documentos só no aparelho
            ctx = contexto()
            antes = R.sql(SNAP)
            n_ch = len(chamadas())
            page = entrar(ctx, 'mplaranja', 'cloud7')
            page.wait_for_selector('#sandboxBar:not(.hidden)', timeout=8000)
            page.wait_for_selector('[data-tab="documentos"]', state='attached', timeout=8000)
            assert page.locator('[data-tab="documentos"]:visible').count() >= 1, 'a aba Documentos aparece no ambiente de testes'
            page.wait_for_selector('#mdBuscaDocs:not(.hidden)', timeout=8000)
            assert 'simulação' in page.inner_text('#mdBuscaDocsNota')
            page.locator('[data-tab="documentos"]:visible').first.click()
            page.wait_for_selector('#view-documentos:not(.hidden) #docPainelConsultar:not(.hidden)', timeout=8000)
            assert 'Ambiente de testes' in page.inner_text('#docEscopo') and page.is_hidden('#docAbas')
            resultado(page)
            assert 'Nenhum documento simulado ainda' in page.inner_text('#docConsResultados')
            num_sb = emitir(page, 'Comércio São João Simulado (fictício)', '11.444.777/0001-61', 'Rua do Ensaio, 7')
            assert num_sb.startswith('TESTE-INT-'), num_sb
            r = busca_rapida(page, '11.444.777/0001-61')
            assert len(r) == 1 and numeros(page) == [num_sb], (r, numeros(page))
            card = page.inner_text('#docConsResultados [data-cons-doc]')
            assert 'Simulação' in card and 'Comércio São João Simulado' in card, card
            assert 'documento(s) simulado(s) guardado(s) só neste aparelho' in page.inner_text('#docConsAviso')
            assert numeros(page) == [num_sb] and busca_rapida(page, 'sao joao simulado') == r
            assert busca_rapida(page, '', chip='hoje') == r
            assert busca_rapida(page, 'padaria') == []
            r2 = busca_rapida(page, num_sb)
            assert r2 == r, r2
            captura(page, '04-sandbox-consulta')
            page.click(f'[data-cons-pdf="{r[0]}"]')
            page.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=10000)
            assert 'Simulação' in page.inner_text('#verPdfSub')
            page.click('#btnVerPdfFechar')
            page.click(f'#docConsResultados [data-cons-doc="{r[0]}"] button[data-cons-det]')
            page.wait_for_selector('#modalDocDetalhe:not(.hidden)', timeout=5000)
            assert 'Simulação — sem valor legal' in page.inner_text('#docDetSub')
            page.click('#btnDocDetFechar')
            R.ok(f'ambiente de testes: aba Documentos visível; o documento simulado {num_sb} (marca "Simulação") é achado por CNPJ, nome sem acento, número e "Hoje"; Ver PDF e detalhe funcionam no aparelho')

            page.reload()
            page.wait_for_selector('#sandboxBar:not(.hidden)', timeout=10000)
            page.wait_for_timeout(500)
            r3 = busca_rapida(page, 'sao joao')
            assert r3 == r, r3
            R.ok('o documento simulado fica guardado no aparelho (metadados + PDF): continua na consulta depois de recarregar o app')

            depois = R.sql(SNAP)
            assert antes == depois, (antes, depois)
            novas = chamadas()[n_ch:]
            proibidas = [c for c in novas if c.get('op') in ('insert', 'update', 'upsert', 'delete') or 'upload' in c
                         or c.get('rpc') in ('dfp_documentos_consulta', 'dfp_documentos_proximas_acoes', 'dfp_documento_detalhe', 'dfp_emitir_documento',
                                             'dfp_reservar_talao', 'dfp_salvar_demanda', 'dfp_registrar_auditoria')]
            assert not proibidas, proibidas
            R.ok('NADA vai ao banco no ambiente de testes: nenhuma gravação, nenhum envio de arquivo e nenhuma consulta de documentos ao servidor')

            page.locator('[data-tab="minhas-demandas"]:visible').first.click()
            page.click('#btnResetarSimulacao')
            page.wait_for_timeout(600)
            assert busca_rapida(page, '') == [] and 'Nenhum documento simulado ainda' in page.inner_text('#docConsResultados')
            R.ok('"Resetar Simulação" apaga também os documentos simulados guardados no aparelho')
            ctx.close()

            # ================================================================== CHEFIA: nada do que já tinha se perde
            ctx = contexto(celular=False)
            page = entrar(ctx, COORD, SENHA_C)
            assert page.is_hidden('#mdBuscaDocs')
            page.click('#btnMenuUsuario')
            assert page.is_visible('#btnMenuNovidades') and page.is_hidden('#btnMenuMeusDocs'), '"Meus documentos" é do fiscal'
            page.keyboard.press('Escape')
            page.locator('[data-tab="documentos"]:visible').first.click()
            page.wait_for_selector('#docPainelConsultar:not(.hidden)', timeout=8000)
            r = resultado(page)
            assert {'c_outro', 'c_rec', 'c_ant'} <= set(r) and page.is_visible('#docSegEst') and page.is_hidden('#docSegPend'), r
            assert page.eval_on_selector('#docConsFiscalLbl', 'e => !e.classList.contains("hidden")')
            assert chip_consulta(page, 'hoje') == [doc_id]
            page.click('#docAbas [data-doc-aba="estatisticas"]')
            page.wait_for_selector('#docEstFiscais [data-est-fiscal]', timeout=10000)
            R.ok('chefia: consulta do município (com filtro por fiscal e os mesmos chips de período) e estatísticas continuam; o atalho "Meus documentos" (do fiscal) não aparece para ela')
            ctx.close()
            b.close()
        assert not erros, erros
        print(f'== RESULTADO CONSULTA EM CAMPO (celular 390x844): {R.ok_count} verificações passaram, 0 erros de JavaScript')
    finally:
        bridge.terminate()
        web.terminate()


if __name__ == '__main__':
    main()
