#!/usr/bin/env python3
"""v2.13 — CONTROLE DE DOCUMENTOS FISCAIS (aba "Documentos fiscais", separada das fichas de vistoria).
Celular 390x844 (fiscal) e tela larga (chefia), cliente Supabase simulado + ponte para o Postgres com TODAS as migrações.
Cobre: Pendências com a próxima ação de cada documento em ordem de urgência (prazo vencido → assinar → entregar), filtros por
ação, "Entregar agora" e "Lavrar Auto (hipótese A)" com UM toque; assinatura em LOTE (vários PDFs; cada um vai para o seu
documento pelo número no nome do arquivo ou pelo conteúdo); revistoria "Cumprida" com um toque; aviso ao lavrar quando já há
documentos para a mesma empresa/pessoa/endereço (inclusive de outro fiscal, só com o mínimo) com atalho para o Auto;
detalhe com linha do tempo e multa; processo de cobrança do auto pela chefia (validação e exibição na consulta);
estatísticas da chefia (indicadores, mapa de calor por tipo, resumo por fiscal com filtro); fiscal não vê estatísticas;
alvos de toque ≥ 44 px. Todos os dados são fictícios. Capturas em build/capturas-documentos/.
Uso: PGHOST=/tmp PGPORT=5433 PGUSER=postgres python3 tests/e2e/run_documentos.py"""
import base64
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

FISCAL, SENHA_F = 'fiscal.docs@fazenda.niteroi.rj.gov.br', 'FiscalDocs2026'
COORD, SENHA_C = 'coord.e2e@fazenda.niteroi.rj.gov.br', 'CoordForte2026'
CAPT = os.path.join(R.RAIZ, 'build', 'capturas-documentos')
APP = R.APP_URL + '/index.html'
PONTE = R.PONTE_URL
ORIG_ASS = R.pdf_real('INTIMACAO INT-2026-0971')
ORIG_ASS2 = R.pdf_real('INTIMACAO INT-2026-0975', 'PAGINA 2')


def preparar():
    R.preparar_banco()
    R.sql(f"""update dfp_tenants set demonstracao = true where id = 'niteroi-rj';
      insert into dfp_servidores (id, tenant_id, nome, matricula, coord, role, email) values
        ('u_fd', 'niteroi-rj', 'FISCAL DOCUMENTOS E2E', '1.888.000-8', 'Licenciamento', 'fiscal', '{FISCAL}');
      insert into auth.users (email) values ('{FISCAL}');
      set session_replication_role = replica;
      insert into dfp_demandas (id, tenant_id, fiscal_id, razao_social, bairro, status, payload) values
        ('dm_venc', 'niteroi-rj', 'u_fd', 'Bar Reincidente Teste Ltda', 'Icaraí', 'Concluída', '{{"lat": -22.9050, "lng": -43.1080}}'),
        ('dm_auto', 'niteroi-rj', 'u_fd', 'Bar Reincidente Teste Ltda', 'Icaraí', 'Concluída', '{{"lat": -22.9061, "lng": -43.1092}}'),
        ('dm_outro', 'niteroi-rj', 'u_fiscal', 'Bar Reincidente Teste Ltda', 'Icaraí', 'Concluída', '{{"lat": -22.9049, "lng": -43.1081}}');
      insert into dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome,
                                  razao_social, cnpj, endereco, data_fato, emitido_em, prazo_dias, payload, assinatura_meio, entrega_situacao,
                                  ciencia_em, prazo_inicio, prazo_vencimento, demanda_id, pdf_path, hash_pdf_sha256, hash_conteudo_sha256) values
        ('d_ass', 'niteroi-rj', 'INTIMAÇÃO', 2026, 971, 'INT-2026-0971', 'DOCS00971', 'EMITIDO', 'u_fd', 'FISCAL DOCUMENTOS E2E',
         'Lanchonete Assinatura Teste', '', 'Rua da Assinatura, 71', current_date - 1, now() - interval '1 day', 10,
         '{{"exigencia": "Retirar o cavalete", "baseLegal": "Art. 1º"}}', null, 'AGUARDANDO_ASSINATURA', null, null, null, null,
         'niteroi-rj/2026/INT-2026-0971_d_ass.pdf', repeat('a', 64), repeat('b', 64)),
        ('d_ass2', 'niteroi-rj', 'INTIMAÇÃO', 2026, 975, 'INT-2026-0975', 'DOCS00975', 'EMITIDO', 'u_fd', 'FISCAL DOCUMENTOS E2E',
         'Mercado Conteúdo Teste', '', 'Rua do Conteúdo, 75', current_date - 1, now() - interval '20 hours', 10,
         '{{"exigencia": "Retirar a placa", "baseLegal": "Art. 2º"}}', null, 'AGUARDANDO_ASSINATURA', null, null, null, null,
         'niteroi-rj/2026/INT-2026-0975_d_ass2.pdf', repeat('c', 64), repeat('d', 64)),
        ('d_ent', 'niteroi-rj', 'NOTIFICAÇÃO', 2026, 972, 'NOT-2026-0972', 'DOCS00972', 'ASSINADO', 'u_fd', 'FISCAL DOCUMENTOS E2E',
         'Comércio Entrega Teste Ltda', '11.222.333/0001-81', 'Rua da Entrega, 72', current_date - 2, now() - interval '2 days', null,
         '{{"textoInformativo": "Necessidade de alvará"}}', 'GOVBR', 'PRONTO_PARA_ENTREGA', null, null, null, null,
         'niteroi-rj/2026/NOT-2026-0972_d_ent.pdf', repeat('e', 64), repeat('f', 64)),
        ('d_venc', 'niteroi-rj', 'INTIMAÇÃO', 2026, 973, 'INT-2026-0973', 'DOCS00973', 'ASSINADO', 'u_fd', 'FISCAL DOCUMENTOS E2E',
         'Bar Reincidente Teste Ltda', '11.444.777/0001-61', 'Rua do Reincidente, 10 - Icaraí', current_date - 25, now() - interval '25 days', 10,
         '{{"exigencia": "Retirar as mesas do passeio", "baseLegal": "Art. 191 do Código de Posturas"}}', 'GOVBR', 'CIENTE',
         current_date - 20, current_date - 19, current_date - 3, 'dm_venc', 'niteroi-rj/2026/INT-2026-0973_d_venc.pdf', repeat('1', 64), repeat('2', 64)),
        ('d_auto', 'niteroi-rj', 'AUTO DE INFRAÇÃO', 2026, 974, 'AI-2026-0974', 'DOCS00974', 'ASSINADO', 'u_fd', 'FISCAL DOCUMENTOS E2E',
         'Bar Reincidente Teste Ltda', '11.444.777/0001-61', 'Avenida Autuada, 20 - Icaraí', current_date - 62, now() - interval '62 days', null,
         '{{"multa": "Referência M2 — R$ 1.234,56 (tabela 2026)", "multa_valor": 1234.56, "baseLegal": "Art. 64"}}', 'GOVBR', 'CIENTE',
         current_date - 60, null, null, 'dm_auto', 'niteroi-rj/2026/AI-2026-0974_d_auto.pdf', repeat('3', 64), repeat('4', 64)),
        ('d_outro', 'niteroi-rj', 'NOTIFICAÇÃO', 2026, 976, 'NOT-2026-0976', 'DOCS00976', 'ASSINADO', 'u_fiscal', 'FISCAL E2E',
         'Bar Reincidente Teste Ltda', '11.444.777/0001-61', 'Rua do Reincidente, 10 - Icaraí', current_date - 60, now() - interval '60 days', null,
         '{{}}', 'GOVBR', 'CIENTE', current_date - 58, null, null, 'dm_outro', 'niteroi-rj/2026/NOT-2026-0976_d_outro.pdf', repeat('5', 64), repeat('6', 64));
      insert into dfp_revistorias (tenant_id, documento_id, demanda_id, fiscal_id, numero_doc, razao_social, previsto_para)
        values ('niteroi-rj', 'd_venc', 'dm_venc', 'u_fd', 'INT-2026-0973', 'Bar Reincidente Teste Ltda', current_date - 2);
      -- 2.14 (juridico A5/J1): cobrança só de auto DEFINITIVO — assinatura validada, valor numérico na emissão e prazo de defesa
      -- vencido além da carência de protocolo (10 dias úteis), sem defesa
      update dfp_documentos set assinatura_status = 'VALIDA' where id = 'd_auto';
      set session_replication_role = origin;""")


def ponte(caminho, corpo):
    req = urllib.request.Request(PONTE + caminho, data=json.dumps(corpo).encode(), method='POST', headers={'Content-Type': 'application/json'})
    return json.loads(urllib.request.urlopen(req).read() or b'{}')


def semear(caminho, conteudo):
    ponte('/__storage_semear', {'bucket': 'dfp-documentos', 'path': caminho, 'conteudo': base64.b64encode(conteudo).decode()})


def chamadas():
    return json.loads(urllib.request.urlopen(PONTE + '/__chamadas').read())


def captura(page, nome):
    os.makedirs(CAPT, exist_ok=True)
    page.screenshot(path=os.path.join(CAPT, f'{nome}.png'), full_page=False)


ALVOS = """(sel) => [...document.querySelectorAll(sel)].filter((e) => e.offsetParent && getComputedStyle(e).visibility !== 'hidden')
  .map((e) => [e.id || e.dataset.pendFiltro || e.textContent.trim().slice(0, 40), Math.round(e.getBoundingClientRect().height)]).filter((x) => x[1] < 44)"""


def main():
    preparar()
    bridge = subprocess.Popen([sys.executable, '-I', os.path.join(R.E2E, 'bridge.py'), R.DB, str(R.PORTA_PONTE)], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    bridge.stdout.readline()
    web = subprocess.Popen([sys.executable, '-m', 'http.server', str(R.PORTA_APP), '--bind', '127.0.0.1', '--directory', R.APP],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(0.8)
    for e, s in [(FISCAL, SENHA_F), (COORD, SENHA_C)]:
        ponte('/__senha', {'email': e, 'password': s})
    semear('niteroi-rj/2026/INT-2026-0971_d_ass.pdf', ORIG_ASS)
    semear('niteroi-rj/2026/INT-2026-0975_d_ass2.pdf', ORIG_ASS2)
    erros = []
    try:
        with sync_playwright() as p:
            b = p.chromium.launch(**({'executable_path': R.CHROME} if R.CHROME else {}), args=['--no-sandbox'])

            def entrar(email, senha, celular=True):
                ctx = b.new_context(service_workers='block', device_scale_factor=2 if celular else 1,
                                    **({'viewport': {'width': 390, 'height': 844}, 'has_touch': True, 'is_mobile': True} if celular
                                       else {'viewport': {'width': 1366, 'height': 900}}))
                R.rotas(ctx, PONTE)
                page = ctx.new_page()
                page.on('pageerror', lambda e: erros.append(f'pageerror: {e}'))
                page.on('dialog', lambda d: d.accept())
                page.goto(APP)
                page.fill('#loginEmailInput', email)
                page.fill('#loginSenhaInput', senha)
                page.click('#formTelaLogin button[type=submit]')
                page.wait_for_selector('.view-section:not(.hidden)', timeout=10000)
                page.wait_for_timeout(500)
                return ctx, page

            def aba_documentos(page, aba=None):
                page.locator('[data-tab="documentos"]:visible').first.click()
                page.wait_for_selector('#view-documentos:not(.hidden)', timeout=10000)
                if aba:
                    page.click(f'#docAbas [data-doc-aba="{aba}"]')

            def pendencias(page):
                page.wait_for_function("() => !/Carregando/.test(document.getElementById('docPendLista').textContent)", timeout=10000)
                return page.eval_on_selector_all('#docPendLista [data-pend-doc]', 'els => els.map(e => [e.dataset.pendDoc, e.innerText])')

            # ================================================================== FISCAL (celular)
            ctx, page = entrar(FISCAL, SENHA_F)
            assert page.locator('[data-tab="documentos"]:visible').count() >= 1
            # PRÓXIMA AÇÃO no início (Minhas Demandas) e contador na aba: um toque leva às pendências
            page.wait_for_selector('#mdProximaAcao:not(.hidden) [data-proxima-acao]', timeout=10000)
            cartao = page.inner_text('#mdProximaAcao')
            assert '4 documentos esperam você' in cartao and '1 prazo vencido · 2 para assinar · 1 para entregar' in cartao, cartao
            assert 'rose' in page.get_attribute('#mdProximaAcao [data-proxima-acao]', 'class')   # prazo vencido = destaque vermelho
            page.wait_for_function("() => [...document.querySelectorAll('[data-tab=\"documentos\"]')].some(b => b.offsetParent && /\\b4\\b/.test(b.textContent))", timeout=10000)
            assert page.evaluate("document.querySelector('#mdProximaAcao [data-proxima-acao]').getBoundingClientRect().height") >= 56
            f, n = page.evaluate("[document.getElementById('faixaDemonstracao'), document.getElementById('mobileBottomNav')].map(e => { const r = e.getBoundingClientRect(); return [r.top, r.bottom, r.height]; })")
            assert f[1] <= n[0] + 1 and f[2] < 30, (f, n)   # faixa de demonstração numa linha, ACIMA da barra de abas (não cobre os nomes)
            captura(page, '00-proxima-acao-inicio')
            page.click('#mdProximaAcao [data-proxima-acao]')
            page.wait_for_selector('#view-documentos:not(.hidden) #docPainelPendencias:not(.hidden)', timeout=10000)
            R.ok('início do fiscal: cartão "4 documentos esperam você — 1 prazo vencido · 2 para assinar · 1 para entregar" (≥ 56 px, vermelho) e contador 4 na aba; um toque abre as Pendências')
            itens = pendencias(page)
            ids = [i for i, _ in itens]
            assert ids[0] == 'd_venc' and set(ids) == {'d_venc', 'd_ass', 'd_ass2', 'd_ent'}, ids
            assert 'prazo venceu há 3 dia(s)' in itens[0][1] and 'Lavrar Auto (hipótese A)' in itens[0][1], itens[0]
            assert ids.index('d_ass') < ids.index('d_ent') and ids.index('d_ass2') < ids.index('d_ent'), ids   # assinar antes de entregar
            chips = page.eval_on_selector_all('#docPendFiltros [data-pend-filtro]', 'els => els.map(e => e.innerText.trim())')
            assert chips == ['Todas (4)', 'Prazo vencido (1)', 'Assinar (2)', 'Entregar (1)'], chips
            assert page.inner_text('#docPendTotal').strip() == '(4)' and page.is_visible('#docLoteBox')
            assert 'Os documentos que você lavrou' in page.inner_text('#docEscopo') and not page.is_visible('#docSegEst')
            curtos = page.evaluate(ALVOS, '#view-documentos button, #view-documentos label:has(input[type=file])')
            assert not curtos, curtos
            captura(page, '01-pendencias-fiscal')
            R.ok('Pendências do fiscal: próxima ação em ordem de urgência (prazo vencido → assinar → entregar), contadores por ação; alvos ≥ 44 px')

            page.click('[data-pend-filtro="ENTREGAR"]')
            assert [i for i, _ in pendencias(page)] == ['d_ent']
            page.click('[data-pend-filtro=""]')
            assert len(pendencias(page)) == 4
            page.click('[data-pend-acao="d_ent"]')   # UM toque: abre direto no passo de entrega do documento
            page.wait_for_selector('#modalEmitirDoc:not(.hidden)', timeout=8000)
            page.wait_for_selector('#edPassoEntregar:not(.hidden)', timeout=10000)
            page.wait_for_function("() => /NOT-2026-0972/.test(document.getElementById('edStatusBadge').textContent)", timeout=10000)
            page.click('#btnFecharEmitirDoc')
            R.ok('filtro por ação e "Entregar agora" com um toque (abre a entrega do documento)')

            # ------------------------------------------------ assinatura em LOTE: pelo número no nome e pelo conteúdo
            n_ver = len([c for c in chamadas() if c.get('funcao') == 'verificar-assinatura'])
            page.set_input_files('#docLoteInput', [
                {'name': 'INT-2026-0971 assinado.pdf', 'mimeType': 'application/pdf', 'buffer': R.pdf_assinado_teste(ORIG_ASS, 'FISCAL DOCUMENTOS E2E')},
                {'name': 'documento_assinado.pdf', 'mimeType': 'application/pdf', 'buffer': R.pdf_assinado_teste(ORIG_ASS2, 'FISCAL DOCUMENTOS E2E')},
                {'name': 'foto.pdf', 'mimeType': 'application/pdf', 'buffer': ORIG_ASS},
            ])
            page.wait_for_function("() => document.querySelectorAll('#docLoteResultado p').length === 3", timeout=20000)
            res = page.inner_text('#docLoteResultado')
            assert 'INT-2026-0971: assinatura conferida ✓' in res and 'INT-2026-0975: assinatura conferida ✓' in res and 'foto.pdf: sem assinatura digital' in res, res
            assert len([c for c in chamadas() if c.get('funcao') == 'verificar-assinatura']) == n_ver + 2
            r = R.sql("select string_agg(id || ':' || (assinatura_meio is not null and pdf_assinado_path like '%_assinado_govbr_%')::text, ',' order by id) from dfp_documentos where id in ('d_ass', 'd_ass2')")
            assert r == 'd_ass:true,d_ass2:true', r
            page.wait_for_function("() => !document.querySelector('[data-pend-filtro=\"ASSINAR\"]') && document.getElementById('docLoteBox').classList.contains('hidden')", timeout=10000)
            depois = dict(pendencias(page))
            assert set(depois) == {'d_venc', 'd_ass', 'd_ass2', 'd_ent'} and 'Entregar agora' in depois['d_ass'], depois   # assinado → próxima ação: entregar
            captura(page, '02-assinatura-em-lote')
            R.ok('assinatura em lote: 2 PDFs assinados registrados (um pelo número no nome, outro pelo conteúdo), o sem assinatura recusado; a fila se atualiza')

            # ------------------------------------------------ prazo vencido → Auto (hipótese A) com UM toque
            page.click('[data-pend-acao="d_venc"]')
            page.wait_for_selector('#modalEmitirDoc:not(.hidden)', timeout=8000)
            page.wait_for_function("() => document.getElementById('edTipo').value === 'AUTO DE INFRAÇÃO' && document.getElementById('edIntimacaoVinculada').value === 'd_venc'", timeout=10000)
            assert page.input_value('#edRazao') == 'Bar Reincidente Teste Ltda' and page.input_value('#edCnpj') == '11.444.777/0001-61'
            relato = page.input_value('#edRelato')
            assert 'Descumprimento da Intimação nº INT-2026-0973' in relato and 'Retirar as mesas do passeio' in relato, relato
            assert page.input_value('#edInfringencia') == 'Art. 191 do Código de Posturas'
            assert page.is_visible('#edHipA')
            captura(page, '03-auto-hipotese-a-um-toque')
            page.click('#btnFecharEmitirDoc')
            R.ok('prazo vencido → "Lavrar Auto (hipótese A)" com um toque: tipo Auto, intimação vinculada, contribuinte, relato e infringência preenchidos')

            # ------------------------------------------------ aviso ao lavrar: documentos anteriores para o mesmo contribuinte/endereço
            page.locator('[data-tab="minhas-demandas"]:visible').first.click()
            page.click('#btnNovaOficio')
            page.wait_for_selector('#view-ficha:not(.hidden)')
            page.fill('#fvRazaoSocial', 'BAR REINCIDENTE TESTE')
            page.fill('#fvEndereco', 'Rua do Reincidente, 10')
            page.fill('#fvCnpj', '11444777000161')
            page.fill('#fvIrregularidades', 'Mesas e cadeiras no passeio sem autorização')
            page.click('#btnSalvarRascunho')
            page.wait_for_timeout(600)
            page.click('#btnEmitirDocFicha')
            page.wait_for_selector('#modalEmitirDoc:not(.hidden)')
            page.wait_for_selector('#edAvisoAlvo:not(.hidden)', timeout=10000)
            aviso = page.inner_text('#edAvisoAlvo')
            assert 'já lavrado(s) para este contribuinte ou endereço' in aviso and 'INT-2026-0973' in aviso and 'prazo vencido' in aviso, aviso
            assert 'mesmo CNPJ' in aviso and 'mesmo endereço' in aviso and 'NOT-2026-0976' in aviso and 'FISCAL E2E' in aviso, aviso
            assert 'Lavrar Auto (hipótese A) vinculado à INT-2026-0973' in aviso, aviso
            page.evaluate("document.getElementById('edAvisoAlvo').scrollIntoView({block: 'center'})")
            captura(page, '04-aviso-mesmo-alvo')
            page.click('#edAvisoAlvo [data-aviso-auto="d_venc"]')
            page.wait_for_function("() => document.getElementById('edTipo').value === 'AUTO DE INFRAÇÃO' && document.getElementById('edIntimacaoVinculada').value === 'd_venc'", timeout=5000)
            page.click('#btnFecharEmitirDoc')
            R.ok('aviso ao lavrar: documentos anteriores (mesmo CNPJ/endereço, inclusive de outro fiscal) com atalho para o Auto vinculado à intimação vencida')

            # ------------------------------------------------ detalhe (fiscal): linha do tempo e multa; cobrança só leitura
            aba_documentos(page, 'consultar')
            page.wait_for_selector('#docConsResultados [data-cons-doc]', timeout=10000)
            page.fill('#docConsNumero', 'ai-2026-0974')
            page.click('#docConsultaForm button[type=submit]')
            page.wait_for_function("() => document.querySelectorAll('#docConsResultados [data-cons-doc]').length === 1", timeout=10000)
            page.click('[data-cons-det="d_auto"]')
            page.wait_for_function("() => /AI-2026-0974/.test(document.getElementById('docDetTitulo').textContent) && !/Carregando/.test(document.getElementById('docDetCorpo').textContent)", timeout=10000)
            det = page.inner_text('#docDetCorpo')
            assert 'Multa: Referência M2 — R$ 1.234,56' in det and 'Sem processo de cobrança registrado' in det and 'Nenhuma defesa ou recurso' in det, det
            assert page.locator('#docDetCobranca').count() == 0, 'fiscal não registra cobrança'
            page.keyboard.press('Escape')
            assert page.is_hidden('#modalDocDetalhe')
            R.ok('detalhe do auto (fiscal): linha do tempo, multa, defesas/recursos e cobrança só para leitura; Esc fecha')

            # ------------------------------------------------ revistoria "Cumprida" com um toque
            aba_documentos(page, 'pendencias')
            pendencias(page)
            page.click('[data-pend-mais="d_venc"]')
            page.wait_for_function("() => !document.querySelector('#docPendLista [data-pend-doc=\"d_venc\"]')", timeout=10000)
            assert R.sql("select status from dfp_revistorias where documento_id = 'd_venc'") == 'CUMPRIDA'
            resto = pendencias(page)
            assert {i for i, _ in resto} == {'d_ass', 'd_ass2', 'd_ent'} and all('Entregar agora' in t for _, t in resto), resto
            R.ok('revistoria "Cumprida" com um toque (confirmação): a intimação sai da fila')
            ctx.close()

            # ================================================================== CHEFIA (tela larga)
            ctx, page = entrar(COORD, SENHA_C, celular=False)
            aba_documentos(page)
            page.wait_for_selector('#docConsResultados [data-cons-doc]', timeout=10000)
            assert not page.is_visible('#docSegPend') and page.is_visible('#docSegEst') and page.eval_on_selector('#docConsFiscalLbl', 'e => !e.classList.contains("hidden")')
            assert 'Todos os documentos do município' in page.inner_text('#docEscopo')
            page.fill('#docConsNumero', 'AI-2026-0974')
            page.click('#docConsultaForm button[type=submit]')
            page.wait_for_function("() => document.querySelectorAll('#docConsResultados [data-cons-doc]').length === 1", timeout=10000)
            page.click('[data-cons-det="d_auto"]')
            page.wait_for_selector('#docDetCobranca', state='attached', timeout=10000)
            page.click('#docDetCorpo summary')
            assert page.input_value('#docDetCobranca [name=valor]') == '1234,56'
            page.select_option('#docDetCobranca [name=situacao]', 'DIVIDA_ATIVA')
            # 2.14 (juridico A5/B-09): cada situação mostra os campos que pede; o formulário confere ANTES de enviar e diz o que falta
            assert page.is_visible('#docDetCobranca [name=numero_inscricao]') and page.is_visible('#docDetCobranca [name=data_inscricao]')
            assert page.is_hidden('#docDetCobranca [name=extinto_motivo]') and page.is_hidden('#docDetCobranca [name=numpre]')
            n_rpc = len([c for c in chamadas() if c.get('rpc') == 'dfp_cobranca_registrar'])
            page.click('#docDetCobranca button')
            page.wait_for_selector('#processo_cob_erro:text("Informe o número do processo de cobrança")', timeout=5000)
            page.fill('#docDetCobranca [name=processo]', 'PA-2026/0123')
            page.fill('#docDetCobranca [name=numero_cda]', '2026.0077')
            page.click('#docDetCobranca button')
            page.wait_for_selector('#numero_inscricao_cob_erro:text("Dívida ativa exige o número da inscrição")', timeout=5000)
            page.fill('#docDetCobranca [name=numero_inscricao]', 'DA-2026/000451')
            page.click('#docDetCobranca button')
            page.wait_for_selector('#data_inscricao_cob_erro:text("data da inscrição")', timeout=5000)
            assert len([c for c in chamadas() if c.get('rpc') == 'dfp_cobranca_registrar']) == n_rpc, 'validação no aparelho: nada foi enviado com campo faltando'
            assert R.sql("select count(*) from dfp_auto_cobranca where documento_id = 'd_auto' and situacao = 'DIVIDA_ATIVA'") == '0'
            page.fill('#docDetCobranca [name=data_inscricao]', R.sql("select to_char(current_date - 3, 'YYYY-MM-DD')"))
            page.click('#docDetCobranca button')
            page.wait_for_function("() => /inscrito em dívida ativa · processo PA-2026\\/0123 · inscrição DA-2026\\/000451 de \\d{2}\\/\\d{2}\\/\\d{4} · CDA 2026.0077/.test(document.getElementById('docDetCorpo').textContent)", timeout=10000)
            assert R.sql("select situacao || '|' || processo || '|' || numero_cda || '|' || valor || '|' || (divida->>'coddiv') || '|' || (divida->>'dtinsc') from dfp_auto_cobranca where documento_id = 'd_auto'") \
                == 'DIVIDA_ATIVA|PA-2026/0123|2026.0077|1234.56|DA-2026/000451|' + R.sql("select to_char(current_date - 3, 'YYYY-MM-DD')")
            # a situação do auto (servidor) aparece no detalhe: definitivo e a cobrança com a inscrição
            page.wait_for_function("() => /Inscrição DA-2026\\/000451/i.test((document.getElementById('docDetIntegra') || {}).textContent || '')", timeout=10000)
            # 2.14 (retaguarda): o resumo da cobrança no próprio detalhe (dfp_documento_detalhe) já traz a inscrição e a data
            resumo = page.inner_text('#docDetCorpo')
            assert re.search(r'inscrito em dívida ativa · processo PA-2026/0123 · inscrição DA-2026/000451 de \d{2}/\d{2}/\d{4} · CDA 2026\.0077', resumo), resumo
            captura(page, '05-detalhe-cobranca-chefia')
            page.click('#btnDocDetFechar')
            page.wait_for_function("() => /cobrança: inscrito em dívida ativa/.test(document.getElementById('docConsResultados').textContent)", timeout=10000)
            R.ok('chefia: cobrança do auto definitivo em DÍVIDA ATIVA com nº e data da inscrição (B-09): o formulário pede só os campos da situação, confere antes de enviar e diz o que falta; aparece no detalhe e na consulta')

            # ------------------------------------------------ estatísticas + mapa de calor + resumo por fiscal
            page.click('#docAbas [data-doc-aba="estatisticas"]')
            page.wait_for_selector('#docEstFiscais [data-est-fiscal="u_fd"]', timeout=10000)
            kpis = page.inner_text('#docEstKpis')
            assert 'DOCUMENTOS' in kpis.upper() and re.search(r'R\$\s1\.234,56', kpis), kpis
            celulas = page.eval_on_selector_all('#docEstFiscais [data-est-fiscal="u_fd"] td', 'tds => tds.map(t => t.innerText.trim())')
            assert celulas[0].startswith('FISCAL DOCUMENTOS E2E') and celulas[1:4] == ['5', '1', '3'], celulas   # total 5: 1 auto, 3 intimações
            nota = page.inner_text('#docEstMapaNota')
            assert nota.startswith('3 documento(s) com localização · 3 sem localização'), nota
            barras = page.inner_text('#docEstBarras')
            assert 'inscrito em dívida ativa' in barras and 'Icaraí' in barras, barras
            page.click('#docEstMapaTipos [data-mapa-tipo="AUTO DE INFRAÇÃO"]')
            page.wait_for_function("() => /^1 documento\\(s\\) com localização/.test(document.getElementById('docEstMapaNota').textContent)", timeout=5000)
            captura(page, '06-estatisticas-mapa-fiscais')
            page.click('#docEstFiscais [data-est-fiscal="u_fd"]')
            page.wait_for_function("() => document.getElementById('docEstFiscal').value === 'u_fd' && document.querySelectorAll('#docEstFiscais [data-est-fiscal]').length === 1", timeout=10000)
            R.ok('estatísticas da chefia: indicadores (multas em R$), cobrança e bairros, mapa de calor por tipo (3 pontos; filtro Auto = 1), resumo por fiscal com filtro em um clique')
            ctx.close()

            # ================================================================== revisão 2.14 (P2): auto lavrado pelas Pendências (emissão SEM ficha)
            # com a ficha de OUTRO estabelecimento aberta antes — o sujeito passivo do auto não pode levar o bairro dessa ficha
            R.sql("""set session_replication_role = replica;
              insert into dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome,
                                          razao_social, cnpj, endereco, data_fato, emitido_em, prazo_dias, payload, assinatura_meio, entrega_situacao,
                                          ciencia_em, prazo_inicio, prazo_vencimento, pdf_path, hash_pdf_sha256, hash_conteudo_sha256) values
                ('d_venc2', 'niteroi-rj', 'INTIMAÇÃO', 2026, 977, 'INT-2026-0977', 'DOCS00977', 'ASSINADO', 'u_fd', 'FISCAL DOCUMENTOS E2E',
                 'Bar Sem Ficha Teste Ltda', '11.222.333/0001-81', 'Rua Sem Ficha, 30 - Icaraí', current_date - 25, now() - interval '25 days', 10,
                 '{"exigencia": "Retirar o toldo", "baseLegal": "Art. 191 do Código de Posturas"}', 'GOVBR', 'CIENTE',
                 current_date - 20, current_date - 19, current_date - 3, 'niteroi-rj/2026/INT-2026-0977_d_venc2.pdf', repeat('7', 64), repeat('8', 64));
              insert into dfp_revistorias (tenant_id, documento_id, fiscal_id, numero_doc, razao_social, previsto_para)
                values ('niteroi-rj', 'd_venc2', 'u_fd', 'INT-2026-0977', 'Bar Sem Ficha Teste Ltda', current_date - 2);
              set session_replication_role = origin;""")
            ctx, page = entrar(FISCAL, SENHA_F)
            page.locator('[data-tab="minhas-demandas"]:visible').first.click()
            page.click('#btnNovaOficio')
            page.wait_for_selector('#view-ficha:not(.hidden)')
            page.fill('#fvRazaoSocial', 'Padaria Outra Ficha Ltda')
            page.fill('#fvEndereco', 'Rua da Outra Ficha, 5')
            page.select_option('#fvBairro', 'Fonseca')
            page.click('#btnSalvarRascunho')
            page.wait_for_timeout(600)
            aba_documentos(page, 'pendencias')
            pendencias(page)
            page.click('[data-pend-acao="d_venc2"]')
            page.wait_for_selector('#modalEmitirDoc:not(.hidden)', timeout=8000)
            page.wait_for_function("() => document.getElementById('edTipo').value === 'AUTO DE INFRAÇÃO' && document.getElementById('edIntimacaoVinculada').value === 'd_venc2'", timeout=10000)
            page.fill('#edSancao', 'Art. 191 c/c Anexo I da Lei 2.597/2008')
            page.fill('#edMulta', 'Referência M2 — R$ 500,00')
            if page.is_visible('#edChkConfirmoIa'):
                page.check('#edChkConfirmoIa')
            R.emitir_na_tela(page)
            page.wait_for_function("() => /falta assinar/.test(document.getElementById('edStatusBadge').textContent)", timeout=10000)
            num = page.input_value('#edNumero')
            suj = R.sql(f"select concat_ws('|', razao_social, payload->'sujeito'->'domicilio'->>'logradouro', coalesce(payload->'sujeito'->'domicilio'->>'bairro', '?'), "
                        f"payload->'sujeito'->'domicilio'->>'origem', coalesce(demanda_id, '(sem demanda)')) from dfp_documentos where numero_doc = '{num}'")
            assert suj == 'Bar Sem Ficha Teste Ltda|Rua Sem Ficha, 30 - Icaraí||ATO|(sem demanda)', suj
            R.ok(f'auto {num} lavrado pelas Pendências com a ficha de outro estabelecimento aberta: o sujeito passivo leva só o endereço do ato (sem o bairro "Fonseca" da outra ficha)')
            ctx.close()
            b.close()
        assert not erros, erros
        print(f'== RESULTADO: {R.ok_count} verificações passaram (controle de documentos)')
    finally:
        bridge.terminate()
        web.terminate()


if __name__ == '__main__':
    main()
