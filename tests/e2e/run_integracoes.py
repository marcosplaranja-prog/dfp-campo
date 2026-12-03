#!/usr/bin/env python3
"""v2.14 — INTEGRAÇÃO e-CIDADE + SEI LESTE: telas do app pela ponte (PostgREST/Auth simulados sobre o Postgres local com TODAS as
migrações até a 0300 e a RLS real). Celular 360x740 e 412x915. Cobre:
  • Administração › Integrações (admin): conector do e-Cidade (criar no agente, segredo mostrado UMA vez, ativar, Testar, resultado do
    teste, homologação com ata — validação no campo), parâmetros da cobrança (lei dos encargos tira o bloqueio), de-para das infrações
    (validação e desativação com motivo), conector do SEI (modo manual com o preset SEI_LESTE e a sigla do órgão);
  • painel: pendências com título e orientação (MARCAR_RESOLVIDA com justificativa, SEI_DOCUMENTO_DUPLICADO, REENVIAR em pendência sem
    evento que continua ABERTA com o motivo), envios com problema (reenviar; descartar com motivo e confirmação), retornos não
    aplicados (reaplicar); texto do servidor sempre escapado (sem XSS);
  • chefia (Pós-Campo): painel das integrações sem as ações de administrador; contencioso v3 (defesa → decisão parcial com valor →
    ciência da decisão → prazo de recurso) e "Lançar no tributário" (e-Cidade em simulação);
  • detalhe do documento: situação do auto; cobrança recusada para auto não definitivo com a situação processual; ações da chefia
    (confirmar valor e autuado/domicílio com validação); SEI manual pelo fiscal (pacote, informar processo com validação do número);
    envio automático: "é da chefia" e "operação incerta" com orientação clara (42501);
  • SEI: Testar e descobrir → unidades do órgão e feriados → importação para o calendário; sigla SEI do servidor na Equipe;
  • módulo contratado: sem integracao_sei some a parte do SEI; sem os dois módulos as telas não aparecem;
  • nenhum erro de JavaScript; alvos de toque ≥ 44 px nas telas novas. Todos os dados são fictícios.
Capturas em build/capturas-integracoes/. Uso: PGHOST=/tmp PGPORT=5433 PGUSER=postgres python3 tests/e2e/run_integracoes.py"""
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

ADMIN, SENHA_A = 'admin.e2e@fazenda.niteroi.rj.gov.br', 'AdminInteg2026'
COORD, SENHA_C = 'coord.e2e@fazenda.niteroi.rj.gov.br', 'CoordInteg2026'
FISCAL, SENHA_F = 'fiscal.e2e@fazenda.niteroi.rj.gov.br', 'FiscalInteg2026'
CAPT = os.environ.get('DFP_CAPTURAS') or os.path.join(R.RAIZ, 'build', 'capturas-integracoes')
APP = R.APP_URL + '/index.html'
PONTE = R.PONTE_URL
CELULAR = {'width': 360, 'height': 740}
CELULAR_G = {'width': 412, 'height': 915}


def preparar():
    R.preparar_banco()
    R.sql(f"""update dfp_tenants set demonstracao = true where id = 'niteroi-rj';
      insert into auth.users (email) values ('{FISCAL}');
      set session_replication_role = replica;
      insert into dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome,
                                  razao_social, cnpj, endereco, data_fato, emitido_em, prazo_dias, payload, assinatura_meio, assinatura_status, entrega_situacao,
                                  ciencia_em, pdf_path, hash_pdf_sha256, hash_conteudo_sha256, sujeito_natureza) values
        ('d_i_def', 'niteroi-rj', 'AUTO DE INFRAÇÃO', 2026, 801, 'AI-2026-0801', 'INTG00801', 'ASSINADO', 'u_fiscal', 'FISCAL E2E',
         'Bar Definitivo Integração Ltda', '11.222.333/0001-81', 'Rua da Integração, 10 - Icaraí', current_date - 62, now() - interval '62 days', null,
         '{{"multa": "R$ 1.500,00", "multa_valor": 1500.00, "baseLegal": "Art. 64"}}', 'GOVBR', 'VALIDA', 'CIENTE', current_date - 60,
         'niteroi-rj/2026/AI-2026-0801_d_i_def.pdf', repeat('7', 64), repeat('8', 64), 'PJ'),
        ('d_i_prazo', 'niteroi-rj', 'AUTO DE INFRAÇÃO', 2026, 802, 'AI-2026-0802', 'INTG00802', 'ASSINADO', 'u_fiscal', 'FISCAL E2E',
         'Restaurante Prazo Integração Ltda', '11.444.777/0001-61', 'Rua do Prazo, 20 - Centro', current_date - 5, now() - interval '5 days', null,
         '{{"multa": "R$ 900,00", "multa_valor": 900.00, "baseLegal": "Art. 64"}}', 'GOVBR', 'VALIDA', 'CIENTE', current_date - 3,
         'niteroi-rj/2026/AI-2026-0802_d_i_prazo.pdf', repeat('9', 64), repeat('a', 64), 'PJ'),
        ('d_i_int', 'niteroi-rj', 'INTIMAÇÃO', 2026, 803, 'INT-2026-0803', 'INTG00803', 'ASSINADO', 'u_fiscal', 'FISCAL E2E',
         'Loja SEI Manual Ltda', '98.765.432/0001-98', 'Rua do SEI, 30 - Ingá', current_date - 2, now() - interval '2 days', 10,
         '{{"exigencia": "Retirar o toldo irregular", "baseLegal": "Art. 2º"}}', 'GOVBR', 'VALIDA', 'PRONTO_PARA_ENTREGA', null,
         'niteroi-rj/2026/INT-2026-0803_d_i_int.pdf', repeat('b', 64), repeat('c', 64), 'PJ'),
        ('d_i_int2', 'niteroi-rj', 'INTIMAÇÃO', 2026, 804, 'INT-2026-0804', 'INTG00804', 'ASSINADO', 'u_fiscal', 'FISCAL E2E',
         'Quiosque SEI Automático Ltda', '45.678.912/0001-55', 'Praia do SEI, s/n - Charitas', current_date - 2, now() - interval '2 days', 10,
         '{{"exigencia": "Retirar as mesas da areia", "baseLegal": "Art. 3º"}}', 'GOVBR', 'VALIDA', 'PRONTO_PARA_ENTREGA', null,
         'niteroi-rj/2026/INT-2026-0804_d_i_int2.pdf', repeat('d', 64), repeat('e', 64), 'PJ');
      update dfp_documentos set pdf_assinado_path = tenant_id || '/2026/' || numero_doc || '_' || id || '_assinado_govbr.pdf',
             hash_pdf_assinado_sha256 = repeat('f', 64) where id in ('d_i_int', 'd_i_int2');
      set session_replication_role = origin;""")


def ponte(caminho, corpo):
    req = urllib.request.Request(PONTE + caminho, data=json.dumps(corpo).encode(), method='POST', headers={'Content-Type': 'application/json'})
    return json.loads(urllib.request.urlopen(req).read() or b'{}')


def chamadas():
    return json.loads(urllib.request.urlopen(PONTE + '/__chamadas').read())


def captura(page, nome, alvo=None):
    """captura limpa: sem os avisos (toasts) acumulados pelo teste rápido e com a parte nova na tela"""
    os.makedirs(CAPT, exist_ok=True)
    page.evaluate("() => { const t = document.getElementById('toastContainer'); if (t) t.innerHTML = ''; }")
    if alvo:
        page.eval_on_selector(alvo, "e => e.scrollIntoView({ block: 'start' })")
        page.evaluate("() => window.scrollBy(0, -12)")
    page.wait_for_timeout(250)
    page.screenshot(path=os.path.join(CAPT, f'{nome}.png'), full_page=False)


# alvos de toque das telas novas (botões, selects, inputs de texto) com menos de 44 px de altura
ALVOS = """(sel) => [...document.querySelectorAll(sel)].filter((e) => e.offsetParent && getComputedStyle(e).visibility !== 'hidden'
  && !(e.tagName === 'INPUT' && ['checkbox', 'radio', 'hidden'].includes(e.type)))
  .map((e) => [e.tagName + ':' + (e.dataset.int || e.name || e.id || e.textContent.trim().slice(0, 30)), Math.round(e.getBoundingClientRect().height)]).filter((x) => x[1] < 44)"""


def main():
    preparar()
    bridge = subprocess.Popen([sys.executable, '-I', os.path.join(R.E2E, 'bridge.py'), R.DB, str(R.PORTA_PONTE)], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    bridge.stdout.readline()
    web = subprocess.Popen([sys.executable, '-m', 'http.server', str(R.PORTA_APP), '--bind', '127.0.0.1', '--directory', R.APP],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(0.8)
    for e, s in [(ADMIN, SENHA_A), (COORD, SENHA_C), (FISCAL, SENHA_F)]:
        ponte('/__senha', {'email': e, 'password': s})
    erros = []
    try:
        with sync_playwright() as p:
            b = p.chromium.launch(**({'executable_path': R.CHROME} if R.CHROME else {}), args=['--no-sandbox'])

            def entrar(email, senha, vp=CELULAR):
                ctx = b.new_context(service_workers='block', viewport=vp, has_touch=True, is_mobile=True, device_scale_factor=2)
                R.rotas(ctx, PONTE)
                page = ctx.new_page()
                page.on('pageerror', lambda e: erros.append(f'pageerror: {e}'))
                page.on('console', lambda m: erros.append(f"console: {m.text} {(m.location or {}).get('url', '')}") if m.type == 'error' else None)
                page.on('dialog', lambda d: d.accept())
                page.goto(APP)
                page.fill('#loginEmailInput', email)
                page.fill('#loginSenhaInput', senha)
                page.click('#formTelaLogin button[type=submit]')
                page.wait_for_selector('.view-section:not(.hidden)', timeout=15000)
                page.wait_for_timeout(500)
                return ctx, page

            def admin_integracoes(page, aba=None):
                page.locator('[data-tab="equipe"]:visible').first.click()
                page.wait_for_selector('#view-equipe:not(.hidden)')
                page.click('[data-admin-ir="integracoes"]')
                page.wait_for_selector('#intAdminAbas', timeout=15000)
                if aba:
                    page.click(f'#intAdminAbas [data-aba="{aba}"]')
                    page.wait_for_function("() => !/Carregando/.test(document.getElementById('intAdminCorpo').textContent)", timeout=15000)

            def confirmar(page):
                page.wait_for_selector('#intConfirmar #intConfirmarSim', timeout=5000)
                page.click('#intConfirmarSim')
                page.wait_for_selector('#intConfirmar', state='detached', timeout=5000)

            def abrir_documento(page, numero, doc_id):
                if page.is_visible('#modalDocDetalhe'):
                    page.click('#btnDocDetFechar')
                    page.wait_for_selector('#modalDocDetalhe', state='hidden')
                page.locator('[data-tab="documentos"]:visible').first.click()
                page.wait_for_selector('#view-documentos:not(.hidden)', timeout=10000)
                if page.is_visible('#docAbas [data-doc-aba="consultar"]'):
                    page.click('#docAbas [data-doc-aba="consultar"]')
                page.fill('#docConsNumero', numero)
                page.click('#docConsultaForm button[type=submit]')
                page.wait_for_selector(f'[data-cons-det="{doc_id}"]', timeout=10000)
                page.click(f'[data-cons-det="{doc_id}"]')
                page.wait_for_function(f"() => /{numero}/.test(document.getElementById('docDetTitulo').textContent) && !/Carregando/.test(document.getElementById('docDetCorpo').textContent)", timeout=10000)

            # ============================================================ 1. CHEFIA: cobrança recusada para auto não definitivo
            ctx, page = entrar(COORD, SENHA_C)
            abrir_documento(page, 'AI-2026-0802', 'd_i_prazo')
            page.wait_for_selector('#docDetIntegra [data-auto-processual]', timeout=15000)
            assert 'No prazo de defesa' in page.inner_text('#docDetIntegra [data-auto-processual]')
            page.click('#docDetCorpo summary')
            # dívida ativa sem inscrição: o formulário diz o que falta embaixo de cada campo, antes de enviar (celular 360)
            page.select_option('#docDetCobranca [name=situacao]', 'DIVIDA_ATIVA')
            page.fill('#docDetCobranca [name=processo]', 'PA-2026/0802')
            page.click('#docDetCobranca button')
            page.wait_for_selector('#numero_inscricao_cob_erro', timeout=5000)
            captura(page, '00-cobranca-divida-ativa-360', '#docDetCobranca')
            page.select_option('#docDetCobranca [name=situacao]', 'LANCADO')
            page.fill('#docDetCobranca [name=processo]', 'LANC-2026/0802')
            page.click('#docDetCobranca button')
            page.wait_for_selector('#docDetCobranca [data-cob-msg] [role=alert]', timeout=10000)
            msg = page.inner_text('#docDetCobranca [data-cob-msg]')
            assert 'Só auto definitivo tem cobrança' in msg and 'ainda no prazo de defesa' in msg and 'DFP:' not in msg, msg
            assert R.sql("select count(*) from dfp_auto_cobranca where documento_id = 'd_i_prazo' and situacao <> 'AGUARDANDO'") == '0'
            # revisão 2.14 (P3): a rede cai no meio do envio (o aparelho acha que está online) — o cliente devolve "TypeError: Failed to fetch"
            # e o app mostra a mensagem em linguagem do usuário
            n_err = len(erros)
            page.route('**/rpc/dfp_cobranca_registrar', lambda r: r.abort())
            page.click('#docDetCobranca button')
            page.wait_for_function("() => /Sem conexão com o servidor/.test(document.querySelector('#docDetCobranca [data-cob-msg]').textContent)", timeout=10000)
            assert 'TypeError' not in page.inner_text('#docDetCobranca [data-cob-msg]') and 'Failed to fetch' not in page.inner_text('#toastContainer')
            page.unroute('**/rpc/dfp_cobranca_registrar')
            # o próprio navegador registra a requisição derrubada de propósito no console: não é erro do app
            erros[n_err:] = [e for e in erros[n_err:] if 'ERR_FAILED' not in e and 'Failed to load resource' not in e]
            R.ok('cobrança de auto não definitivo: recusa em linguagem do usuário com a situação processual ("ainda no prazo de defesa"); nada gravado; '
                 'queda de rede no envio vira "Sem conexão com o servidor…" (nunca "TypeError: Failed to fetch")')
            ctx.close()

            # ============================================================ 2. ADMIN: conector do e-Cidade
            ctx, page = entrar(ADMIN, SENHA_A)
            admin_integracoes(page, 'conectores')
            abas = page.eval_on_selector_all('#intAdminAbas [data-aba]', 'els => els.map(e => e.dataset.aba)')
            assert abas == ['painel', 'conectores', 'depara', 'guia', 'parametros', 'sei'], abas
            assert 'Nenhum conector do e-Cidade ou do SEI ainda' in page.inner_text('#intAdminCorpo')
            captura(page, '01-conectores-vazio-360', '#intAdminBox')
            page.click('[data-int="con-novo"][data-sistema="ECIDADE"]')
            page.wait_for_selector('form[data-int-form="conector"]')
            assert page.input_value('form[data-int-form="conector"] [name=modo]') == 'PULL'
            assert page.is_checked('form[data-int-form="conector"] [name="cfg.dry_run"]')
            page.fill('form[data-int-form="conector"] [name="cfg.instit"]', 'um')
            page.click('form[data-int-form="conector"] button:has-text("Salvar conector")')
            page.wait_for_selector('form[data-int-form="conector"] [role=alert]:has-text("só números")')
            page.fill('form[data-int-form="conector"] [name="cfg.instit"]', '1')
            page.fill('form[data-int-form="conector"] [name="cfg.procdiver_padrao"]', '101')
            page.fill('form[data-int-form="conector"] [name=nome]', 'e-Cidade de Niterói (teste)')
            curtos = page.evaluate(ALVOS, 'form[data-int-form="conector"] button, form[data-int-form="conector"] select, form[data-int-form="conector"] input')
            assert not curtos, curtos
            page.click('form[data-int-form="conector"] button:has-text("Salvar conector")')
            page.wait_for_selector('[data-con] [data-con-msg]:has-text("Gerar o segredo")', timeout=10000)
            con_ec = R.sql("select id from dfp_conectores where sistema = 'ECIDADE'")
            assert R.sql(f"select modo || '|' || ativo || '|' || (config->>'dry_run') || '|' || (config->>'instit') || '|' || (config->'cgm'->>'criar_se_ausente') from dfp_conectores where id = '{con_ec}'") == 'PULL|false|true|1|false'
            card = f'[data-con="{con_ec}"]'
            assert 'gere o segredo do conector' in page.inner_text(card)
            R.ok('admin cria o conector do e-Cidade no agente (PULL): validação no campo, simulação ligada por padrão, CGM nunca criado sozinho; o cartão diz o próximo passo')

            page.click(f'{card} [data-int="con-segredo"]')
            page.wait_for_selector('#intSegredo #intSegredoValor')
            segredo = page.inner_text('#intSegredoValor').strip()
            assert re.fullmatch(r'[0-9a-f]{64}', segredo), segredo
            assert R.sql(f"select hmac_secret from dfp_conectores_segredos where conector_id = '{con_ec}'") == segredo
            ARMAZ = "() => JSON.stringify({ ls: { ...localStorage }, ss: { ...sessionStorage } })"
            assert segredo not in page.evaluate(ARMAZ), 'o segredo nunca vai para localStorage/sessionStorage (nem enquanto aparece)'
            captura(page, '02-segredo-mostrado-uma-vez-360')
            # revisão 2.14 (P3): copiar mostra só o aviso certo (antes vinha junto "Script PowerShell copiado!")
            page.evaluate("() => { const t = document.getElementById('toastContainer'); if (t) t.innerHTML = ''; }")
            page.click('#intSegredoCopiar')
            page.wait_for_selector('#toastContainer :text("Segredo copiado")', timeout=5000)
            page.wait_for_timeout(400)
            assert 'PowerShell' not in page.inner_text('#toastContainer'), page.inner_text('#toastContainer')
            page.click('#intSegredoOk')
            page.wait_for_selector('#intSegredo', state='detached')
            page.wait_for_selector(f'{card} :text("Segredo gerado")', timeout=10000)
            assert segredo not in page.content() and segredo not in page.evaluate(ARMAZ)
            R.ok('segredo do conector mostrado UMA vez (64 hex, o mesmo gravado no servidor); depois some da tela e nunca vai para o aparelho')

            page.click(f'{card} [data-int="con-ativar"]')
            page.wait_for_selector(f'{card} :text("Ativo — simulação")', timeout=10000)
            page.click(f'{card} [data-int="con-testar"]')
            page.wait_for_selector(f'{card} [data-con-msg]:has-text("Teste pedido ao agente")', timeout=10000)
            assert R.sql(f"select count(*) from dfp_eventos_saida where conector_id = '{con_ec}' and evento_tipo = 'ecidade.diagnostico_solicitado'") == '1'
            R.sql(f"""select public.dfp_srv_integracao_diagnostico('{con_ec}', '{{"ok": true, "versao_pacote": "1.0.0", "falhas": []}}'::jsonb)""")
            page.click('#intAdminAbas [data-aba="conectores"]')
            page.wait_for_selector(f'{card} :text("sem falhas")', timeout=10000)
            page.click(f'{card} [data-int="con-homologar"]')
            page.click(f'{card} form[data-int-form="homologar"] button:has-text("Registrar homologação")')
            page.wait_for_selector(f'{card} form[data-int-form="homologar"] [role=alert]:has-text("referência da ata")')
            page.fill(f'{card} form[data-int-form="homologar"] [name=referencia]', 'Ata nº 12/2026 (fictícia)')
            page.fill(f'{card} form[data-int-form="homologar"] [name=data]', R.sql("select to_char(current_date - 1, 'YYYY-MM-DD')"))
            page.fill(f'{card} form[data-int-form="homologar"] [name=participantes]', 'Fazenda, Procuradoria, TI')
            page.click(f'{card} form[data-int-form="homologar"] button:has-text("Registrar homologação")')
            page.wait_for_selector(f'{card} :text("Homologado")', timeout=10000)
            txt = page.inner_text(card)
            assert 'informe a lei dos encargos' in txt and 'em simulação (dry_run)' in txt, txt
            R.ok('ativar (simulação), Testar (pedido na fila do agente), resultado do teste e homologação com ata (campo obrigatório avisado); o cartão lista o que falta para operar')

            # parâmetros: a lei dos encargos tira o bloqueio
            page.click('#intAdminAbas [data-aba="parametros"]')
            page.wait_for_selector('form[data-int-form="parametros"]', timeout=10000)
            assert 'lei dos encargos' in page.inner_text('#intAdminCorpo')
            page.fill('[name="f.lei_encargos"]', 'Lei Municipal nº 9.999/2025 (fictícia)')
            page.fill('[name="z.recurso_dias"]', '500')
            page.click('form[data-int-form="parametros"] button:has-text("Salvar parâmetros")')
            page.wait_for_selector('form[data-int-form="parametros"] [role=alert]:has-text("entre 1 e 90")')
            page.fill('[name="z.recurso_dias"]', '15')
            page.click('form[data-int-form="parametros"] button:has-text("Salvar parâmetros")')
            page.wait_for_function("() => !/Carregando/.test(document.getElementById('intAdminCorpo').textContent) && !/lei dos encargos do crédito/.test(document.getElementById('intAdminCorpo').textContent)", timeout=10000)
            assert R.sql("select (settings->'cobranca'->'fundamento'->>'lei_encargos') || '|' || (settings->'cobranca'->'prazos'->>'recurso_dias') from tenants where slug = 'niteroi-rj'") == 'Lei Municipal nº 9.999/2025 (fictícia)|15'
            page.click('#intAdminAbas [data-aba="conectores"]')
            page.wait_for_selector(f'{card} :text("Homologado")', timeout=10000)
            assert 'informe a lei dos encargos' not in page.inner_text(card)
            R.ok('parâmetros da cobrança: validação no campo (prazo de recurso 1–90) e a lei dos encargos tira o bloqueio do lançamento real')

            # de-para do e-Cidade
            page.click('#intAdminAbas [data-aba="depara"]')
            page.wait_for_selector('form[data-int-form="depara"]', timeout=10000)
            page.click('form[data-int-form="depara"] button:has-text("Salvar linha")')
            page.wait_for_selector('form[data-int-form="depara"] [role=alert]:has-text("procdiver")')
            page.fill('form[data-int-form="depara"] [name=procdiver]', '101')
            page.fill('form[data-int-form="depara"] [name=receita_esperada]', '7001')
            page.fill('form[data-int-form="depara"] [name=descricao]', 'Multas de posturas (padrão)')
            page.click('form[data-int-form="depara"] button:has-text("Salvar linha")')
            page.wait_for_selector('[data-mapa] :text("* Todas as infrações")', timeout=10000)
            assert R.sql("select chave_infracao || '|' || procdiver || '|' || receita_esperada || '|' || ativo from dfp_ecidade_mapa_infracao") == '*|101|7001|true'
            page.click('[data-mapa] [data-int="mapa-remover"]')
            page.fill('#intPedirTexto textarea', 'curto')
            page.click('#intPedirTexto button:has-text("Confirmar")')
            page.wait_for_selector('#intPedirTexto [role=alert]')
            page.fill('#intPedirTexto textarea', 'Procedência trocada pela Fazenda (teste)')
            page.click('#intPedirTexto button:has-text("Confirmar")')
            page.wait_for_selector('[data-mapa] :text("Desativada")', timeout=10000)
            assert R.sql("select ativo::text from dfp_ecidade_mapa_infracao") == 'false'
            # a Fazenda informa a procedência nova: linha ativa de novo (o lançamento depende dela)
            page.fill('form[data-int-form="depara"] [name=procdiver]', '102')
            page.fill('form[data-int-form="depara"] [name=receita_esperada]', '7002')
            page.click('form[data-int-form="depara"] button:has-text("Salvar linha")')
            page.wait_for_selector('form[data-int-form="depara"] [role=alert]:has-text("data em que a nova procedência passa a valer")', timeout=10000)
            page.fill('form[data-int-form="depara"] [name=vigencia_inicio]', R.sql("select to_char(current_date - 90, 'YYYY-MM-DD')"))
            page.click('form[data-int-form="depara"] button:has-text("Salvar linha")')
            page.wait_for_function("() => [...document.querySelectorAll('[data-mapa]')].some(c => /procdiver 102/.test(c.textContent) && !/Desativada/.test(c.textContent))", timeout=10000)
            assert R.sql("select string_agg(procdiver || ':' || ativo::text, ',' order by id) from dfp_ecidade_mapa_infracao") == '101:false,102:true'
            R.ok('de-para do e-Cidade: procedência obrigatória avisada no campo, linha "*" gravada e desativada com motivo (mínimo 10 caracteres)')

            # conector do SEI (manual, SEI LESTE + NIT)
            page.click('#intAdminAbas [data-aba="conectores"]')
            page.wait_for_selector('[data-int="con-novo"][data-sistema="SEI"]')
            page.click('[data-int="con-novo"][data-sistema="SEI"]')
            f = 'form[data-int-form="conector"][data-sistema="SEI"]'
            page.wait_for_selector(f)
            assert page.input_value(f'{f} [name=modo]') == 'MANUAL' and page.input_value(f'{f} [name="cfg.numeracao.preset"]') == 'SEI_LESTE'
            page.fill(f'{f} [name="cfg.orgao.sigla"]', 'n-i-t')
            page.check(f'{f} [name=ativo]')
            page.click(f'{f} button:has-text("Salvar conector")')
            page.wait_for_selector(f'{f} [role=alert]:has-text("Sigla do órgão")')
            page.fill(f'{f} [name="cfg.orgao.sigla"]', 'nit')
            page.click(f'{f} button:has-text("Salvar conector")')
            page.wait_for_function("() => [...document.querySelectorAll('[data-con]')].some(c => /SEI \\(processo eletrônico\\)/.test(c.textContent) && /Ativo/.test(c.textContent))", timeout=10000)
            con_sei = R.sql("select id from dfp_conectores where sistema = 'SEI'")
            assert R.sql(f"select modo || '|' || ativo || '|' || (config->'numeracao'->>'preset') || '|' || (config->'orgao'->>'sigla') from dfp_conectores where id = '{con_sei}'") == 'MANUAL|true|SEI_LESTE|NIT'
            captura(page, '03-conectores-360', f'[data-con="{con_ec}"]')
            R.ok('conector do SEI no modo manual (padrão para começar): preset SEI_LESTE e sigla do órgão NIT (validada e em maiúsculas), ativo')

            # ============================================================ 3. PAINEL: pendências, problemas e retornos
            R.sql(f"""select app.integracao_pendencia_abrir('niteroi-rj', 'MAPA_AUSENTE', 'Infração do auto AI-2026-0802 sem receita mapeada', '{con_ec}', 'd_i_prazo', null, 'MAPA_AUSENTE', '{{}}'::jsonb);
              select app.integracao_pendencia_abrir('niteroi-rj', 'SEI_DOCUMENTO_DUPLICADO', 'Duas cópias do documento 0012345 no processo', '{con_sei}', 'd_i_int', null, 'SEI_DOCUMENTO_DUPLICADO', '{{}}'::jsonb);
              select app.integracao_pendencia_abrir('niteroi-rj', 'CONFIG_INVALIDA', 'Teste <img src=x onerror="window.__xss=1"> no texto', '{con_ec}', null, null, 'DIAGNOSTICO', '{{}}'::jsonb);""")
            e1 = R.sql(f"select app.integracao_enfileirar_conector('{con_ec}', 'ecidade.situacao_solicitada', 'd_i_def', 'niteroi-rj:d_i_def:teste-dl-1', '{{\"numpre\": 1}}'::jsonb)")
            e2 = R.sql(f"select app.integracao_enfileirar_conector('{con_ec}', 'ecidade.situacao_solicitada', 'd_i_prazo', 'niteroi-rj:d_i_prazo:teste-dl-2', '{{\"numpre\": 2}}'::jsonb)")
            R.sql(f"update dfp_eventos_saida set status = 'DEAD_LETTER', entregas = 8, ultimo_erro = 'agente sem resposta <img src=x onerror=\"window.__xss=3\"> (teste)' where id in ({e1}, {e2})")
            R.sql(f"""insert into dfp_eventos_entrada (tenant_id, conector_id, evento_uuid, evento_tipo, entidade_id, payload, payload_sha256, processado_em, resultado, erro)
              values ('niteroi-rj', '{con_ec}', gen_random_uuid(), 'ecidade.situacao_atualizada', 'd_i_def', '{{"dados": {{}}}}'::jsonb, repeat('1', 64), now(), 'REJEITADO', 'retorno sem o débito <img src=x onerror="window.__xss=2"> (teste)')""")
            page.click('#intAdminAbas [data-aba="painel"]')
            page.wait_for_selector('[data-int-painel]', timeout=10000)
            assert page.evaluate("() => window.__xss") is None and page.locator('[data-int-painel] img').count() == 0
            assert '<img src=x' in page.inner_text('[data-int-painel]')
            curtos = page.evaluate(ALVOS, '[data-int-painel] button, [data-int-painel] select')
            assert not curtos, ('alvos < 44 px no painel', curtos)   # revisão 2.14: os botões "Documento …" tinham 32 px
            pend = page.inner_text('[data-int-painel]')
            assert 'Infração sem receita/procedência mapeada' in pend and 'O que fazer:' in pend and 'Cópia do documento no processo do SEI' in pend, pend
            captura(page, '04-painel-pendencias-360', '[data-int-painel]')
            # REENVIAR em pendência sem evento: ainda não dá (auto não definitivo) → continua ABERTA, com o motivo
            pid = R.sql("select id from dfp_integracao_pendencias where tipo = 'MAPA_AUSENTE'")
            page.click(f'[data-pend="{pid}"] [data-int="pend-acao"][data-acao="REENVIAR"]')
            page.wait_for_selector(f'[data-pend="{pid}"] [data-pend-msg]:has-text("Ainda não deu para concluir")', timeout=10000)
            assert R.sql(f"select status from dfp_integracao_pendencias where id = {pid}") == 'ABERTA'
            # SEI_DOCUMENTO_DUPLICADO: só "Marcar como resolvida", com justificativa ≥ 15
            pdup = R.sql("select id from dfp_integracao_pendencias where tipo = 'SEI_DOCUMENTO_DUPLICADO'")
            acoes = page.eval_on_selector_all(f'[data-pend="{pdup}"] [data-int="pend-acao"]', 'els => els.map(e => e.dataset.acao)')
            assert acoes == ['MARCAR_RESOLVIDA'], acoes
            page.click(f'[data-pend="{pdup}"] [data-acao="MARCAR_RESOLVIDA"]')
            page.fill(f'[data-pend="{pdup}"] textarea[name=justificativa]', 'cancelei')
            page.click(f'[data-pend="{pdup}"] form button:has-text("Marcar como resolvida")')
            page.wait_for_selector(f'[data-pend="{pdup}"] [role=alert]:has-text("pelo menos 15")')
            page.fill(f'[data-pend="{pdup}"] textarea[name=justificativa]', 'Cópia 0012346 cancelada no SEI pela chefia (teste)')
            page.click(f'[data-pend="{pdup}"] form button:has-text("Marcar como resolvida")')
            page.wait_for_selector(f'[data-pend="{pdup}"]', state='detached', timeout=10000)
            assert R.sql(f"select status || '|' || (resolucao->>'justificativa') from dfp_integracao_pendencias where id = {pdup}") == 'RESOLVIDA|Cópia 0012346 cancelada no SEI pela chefia (teste)'
            R.ok('painel: pendências com título, orientação e ações do catálogo; REENVIAR sem evento continua ABERTA com o motivo; SEI_DOCUMENTO_DUPLICADO resolvida com justificativa; texto do servidor escapado (sem XSS)')
            # envios com problema: reenviar e descartar (motivo + confirmação)
            page.click('[data-int="aba-painel"][data-aba="problemas"]')
            page.wait_for_selector(f'[data-evento="{e1}"]')
            assert page.evaluate("() => window.__xss") is None and page.locator('[data-int-painel] img').count() == 0 and '<img src=x' in page.text_content(f'[data-evento="{e1}"]')
            page.click(f'[data-evento="{e1}"] [data-int="ev-reprocessar"]')
            page.wait_for_selector(f'[data-evento="{e1}"]', state='detached', timeout=10000)
            assert R.sql(f"select status from dfp_eventos_saida where id = {e1}") == 'PENDENTE'
            page.click(f'[data-evento="{e2}"] [data-int="ev-descartar"]')
            page.fill(f'[data-evento="{e2}"] textarea[name=motivo]', 'Leitura dispensada pela Fazenda (teste)')
            page.click(f'[data-evento="{e2}"] form button:has-text("Descartar o envio")')
            confirmar(page)
            page.wait_for_selector(f'[data-evento="{e2}"]', state='detached', timeout=10000)
            assert R.sql(f"select status from dfp_eventos_saida where id = {e2}") == 'DESCARTADO'
            page.click('[data-int="aba-painel"][data-aba="retornos"]')
            page.wait_for_selector('[data-retorno] [data-int="ret-reaplicar"]')
            # o motivo do retorno (texto do agente/servidor) aparece como TEXTO — nunca como HTML
            assert page.evaluate("() => window.__xss") is None and page.locator('[data-retorno] img').count() == 0 and '<img src=x' in page.inner_text('[data-retorno]')
            page.click('[data-retorno] [data-int="ret-reaplicar"]')
            page.wait_for_function("() => { const m = document.querySelector('[data-retorno] [data-ret-msg]'); return m && m.textContent.trim().length > 0 || !document.querySelector('[data-retorno]'); }", timeout=10000)
            assert R.sql("select reaplicacoes from dfp_eventos_entrada") == '1'
            R.ok('envios com problema: reenviar (volta à fila) e descartar com motivo e confirmação; retorno não aplicado: reaplicar (conta a reaplicação); textos do agente escapados')
            ctx.close()

            # ============================================================ 4. CHEFIA: Pós-Campo (painel + contencioso v3 + lançamento)
            ctx, page = entrar(COORD, SENHA_C, CELULAR_G)
            page.locator('[data-tab="pos-campo"]:visible').first.click()
            page.wait_for_selector('#pcIntegracoesBox:not(.hidden) [data-int-painel]', timeout=15000)
            page.click('#pcIntegracoes [data-int="aba-painel"][data-aba="problemas"]')
            page.wait_for_function("() => /Envios com problema \\(0\\)|Nenhum envio com problema|O administrador reenvia/.test(document.getElementById('pcIntegracoes').textContent)", timeout=10000)
            assert page.locator('#pcIntegracoes [data-int="ev-reprocessar"]').count() == 0
            page.click('#pcIntegracoes [data-int="aba-painel"][data-aba="pendencias"]')
            captura(page, '05-posCampo-integracoes-412', '#pcIntegracoesBox')
            R.ok('chefia: Pós-Campo › Integrações com as pendências (resolve) e sem as ações de administrador nos envios')
            # revisão 2.14 (P2): "Confirmar autuado e domicílio" pela pendência abre com o que o auto já tem e SEM origem escolhida;
            # a sincronização automática (a do intervalo de 2 min, da volta ao app e da reconexão) não apaga o que está sendo digitado
            R.sql(f"""select app.auto_sujeito_garantir(d) from dfp_documentos d where d.id = 'd_i_def';
              select app.integracao_pendencia_abrir('niteroi-rj', 'DOMICILIO_NAO_CONFIRMADO', 'Domicílio do autuado do AI-2026-0801 não confirmado', '{con_ec}', 'd_i_def', null, null, '{{}}'::jsonb);""")
            page.click('#pcIntegracoes [data-int="atualizar-painel"]')
            psuj = R.sql("select id from dfp_integracao_pendencias where tipo = 'DOMICILIO_NAO_CONFIRMADO' and documento_id = 'd_i_def'")
            page.wait_for_selector(f'#pcIntegracoes [data-pend="{psuj}"] [data-acao="CONFIRMAR_SUJEITO"]', timeout=10000)
            page.click(f'#pcIntegracoes [data-pend="{psuj}"] [data-acao="CONFIRMAR_SUJEITO"]')
            fp = f'#pcIntegracoes [data-pend="{psuj}"] form[data-int-form="pend"]'
            page.wait_for_selector(f'{fp} [name=logradouro]', timeout=10000)
            ini = page.evaluate(f"""() => {{ const f = document.querySelector('{fp}'); return [f.elements.nome.value, f.elements.logradouro.value, f.elements.municipio_ibge.value, f.elements.origem.value]; }}""")
            assert ini[0] == R.sql("select nome from dfp_auto_sujeito where documento_id = 'd_i_def'") and ini[1].startswith(R.sql("select domicilio->>'logradouro' from dfp_auto_sujeito where documento_id = 'd_i_def'")[:10]) and ini[3] == '', ini
            page.fill(f'{fp} [name=logradouro]', 'Rua Digitada Pela Chefia')
            page.fill(f'{fp} [name=numero]', '123')
            page.click('#view-pos-campo h2')   # sai do campo (a chefia rola a tela / consulta outro app)
            page.evaluate("() => window.dispatchEvent(new Event('online'))")   # sincronização automática
            page.wait_for_timeout(3500)
            assert page.evaluate(f"() => (document.querySelector('{fp}') || {{elements: {{logradouro: {{value: null}}}}}}).elements.logradouro.value") == 'Rua Digitada Pela Chefia', 'a sincronização apagou o formulário'
            page.fill(f'{fp} [name=municipio_ibge]', '3303302')
            page.fill(f'{fp} [name=uf]', 'RJ')
            page.dispatch_event(f'{fp} [name=uf]', 'change')
            assert page.input_value(f'{fp} [name=origem]') == 'CHEFIA', 'editou o domicílio: sugere "Conferido pela chefia"'
            page.select_option(f'{fp} [name=origem]', '')
            page.click(f'{fp} button:has-text("Confirmar autuado e domicílio")')
            page.wait_for_selector(f'{fp} [role=alert]:has-text("de onde veio o domicílio")')
            page.select_option(f'{fp} [name=origem]', 'CHEFIA')
            page.click(f'{fp} button:has-text("Confirmar autuado e domicílio")')
            page.wait_for_selector(f'#pcIntegracoes [data-pend="{psuj}"]', state='detached', timeout=10000)
            assert R.sql("select (domicilio->>'logradouro') || '|' || (domicilio->>'origem') from dfp_auto_sujeito where documento_id = 'd_i_def'") == 'Rua Digitada Pela Chefia|CHEFIA'
            R.ok('Pós-Campo: "Confirmar autuado e domicílio" abre com o autuado/domicílio do auto e sem origem pronta (escolha obrigatória; sugere '
                 '"Conferido pela chefia" ao editar); a sincronização automática não apaga o que está sendo digitado')
            auto = '#pcContencioso [data-auto="d_i_prazo"]'
            page.wait_for_selector(auto, timeout=15000)
            assert 'Em prazo de defesa' in page.inner_text(f'{auto} [data-situacao]')
            page.fill(f'{auto} [data-protocolo]', 'DEF-2026/0802')
            page.click(f'{auto} [data-protocolar]')
            page.wait_for_function(f"() => /suspensa/i.test((document.querySelector('{auto} [data-situacao]') || {{}}).textContent || '')", timeout=10000)
            assert page.input_value(f'{auto} [data-resultado]') == '', 'a decisão não vem com resultado escolhido'
            page.fill(f'{auto} [data-texto]', 'Fundamentação sem escolher o resultado')
            page.click(f'{auto} [data-decidir-proc]')
            page.wait_for_selector(f'{auto} [role=alert]:has-text("Escolha o resultado")')
            page.select_option(f'{auto} [data-resultado]', 'PARCIAL')
            page.fill(f'{auto} [data-texto]', 'Parcialmente procedente: reduzida a multa (teste)')
            page.click(f'{auto} [data-decidir-proc]')
            page.wait_for_selector(f'{auto} [role=alert]:has-text("valor resultante")')
            page.fill(f'{auto} [data-valor]', '600,00')
            page.click(f'{auto} [data-decidir-proc]')
            page.wait_for_selector('#intConfirmar')
            conf = page.inner_text('#intConfirmar')
            assert 'AI-2026-0802' in conf and 'parcialmente procedente' in conf.lower() and 'R$' in conf and '600,00' in conf, conf
            assert page.evaluate("() => document.activeElement && document.activeElement.id") == 'intConfirmarNao', 'ação irreversível: o foco fica em Cancelar'
            confirmar(page)
            page.wait_for_function(f"() => /aguarda ciência da decisão/.test((document.querySelector('{auto} [data-situacao]') || {{}}).textContent || '')", timeout=10000)
            assert R.sql("select status || '|' || valor_resultante from dfp_contencioso where documento_id = 'd_i_prazo'") == 'PARCIAL|600.00'
            page.click(f'{auto} form[data-int-form="ciencia"] button')
            page.wait_for_selector(f'{auto} form[data-int-form="ciencia"] [role=alert]:has-text("data em que o autuado tomou ciência")')
            page.fill(f'{auto} form[data-int-form="ciencia"] [name=data]', R.sql("select to_char(current_date, 'YYYY-MM-DD')"))
            page.click(f'{auto} form[data-int-form="ciencia"] button')
            confirmar(page)
            page.wait_for_function(f"() => /Em prazo de recurso|No prazo de recurso/.test((document.querySelector('{auto}') || {{}}).textContent || '')", timeout=10000)
            assert R.sql("select (ciencia_decisao_em is not null)::text || '|' || (prazo_recurso_vencimento > current_date)::text from dfp_contencioso where documento_id = 'd_i_prazo'") == 'true|true'
            captura(page, '06-contencioso-v3-412', '#pcContencioso [data-auto="d_i_prazo"]')
            R.ok('contencioso v3: defesa no prazo suspende → decisão parcial exige o valor resultante (avisado no campo) → ciência da decisão abre o prazo de recurso')
            auto_def = '#pcContencioso [data-auto="d_i_def"]'
            page.click(f'{auto_def} [data-lancar]')
            page.wait_for_selector('#intConfirmar')
            conf = page.inner_text('#intConfirmar')
            assert 'AI-2026-0801' in conf and 'Lançar AI-2026-0801' in conf, conf
            assert page.evaluate("() => document.activeElement && document.activeElement.id") == 'intConfirmarNao', 'Lançar: o foco fica em Cancelar'
            confirmar(page)
            page.wait_for_function(f"() => /e-Cidade em simulação/.test(document.getElementById('toastContainer').textContent) || ((document.querySelector('{auto_def} [data-cont-msg]') || {{}}).textContent || '').trim()", timeout=10000)
            assert 'e-Cidade em simulação' in page.inner_text('#toastContainer'), page.inner_text(auto_def)
            assert R.sql("select count(*) from dfp_eventos_saida where entidade_id = 'd_i_def' and evento_tipo = 'auto.simular'") == '1'
            assert R.sql("select count(*) from dfp_auto_constituicao where documento_id = 'd_i_def'") == '1'
            R.ok('"Lançar no tributário" com o e-Cidade em simulação: constitui o auto definitivo (uma vez) e só simula o lançamento, com a mensagem certa')
            # detalhe do auto: ações da chefia (valor e autuado/domicílio)
            abrir_documento(page, 'AI-2026-0801', 'd_i_def')
            page.wait_for_selector('#docDetIntegra [data-auto-processual]', timeout=15000)
            assert 'Definitivo' in page.inner_text('#docDetIntegra [data-auto-processual]')
            page.click('#docDetIntegra [data-auto-acoes] summary')
            page.click('#docDetIntegra [data-int="auto-form"][data-f="sujeito"]')
            fs = '#docDetIntegra form[data-int-form="auto-sujeito"]'
            page.fill(f'{fs} [name=logradouro]', 'Rua Domicílio Fiscal')
            page.fill(f'{fs} [name=municipio_ibge]', '33033')
            page.click(f'{fs} button')
            page.wait_for_selector(f'{fs} [role=alert]:has-text("7 dígitos")')
            page.fill(f'{fs} [name=municipio_ibge]', '3303302')
            page.fill(f'{fs} [name=uf]', 'RJ')
            page.fill(f'{fs} [name=numero]', '100')
            page.select_option(f'{fs} [name=origem]', 'CADASTRO_MOBILIARIO')
            page.click(f'{fs} button')
            page.wait_for_selector('#toastContainer :text("Autuado e domicílio confirmados")', timeout=10000)
            assert R.sql("select origem || '|' || (domicilio->>'origem') || '|' || (domicilio->>'municipio_ibge') from dfp_auto_sujeito where documento_id = 'd_i_def'") == 'CHEFIA|CADASTRO_MOBILIARIO|3303302'
            R.ok('detalhe do auto (chefia): situação processual "Definitivo"; confirmar autuado e domicílio com validação no campo (IBGE com 7 dígitos)')
            ctx.close()

            # ============================================================ 5. FISCAL: SEI manual no detalhe; envio automático (42501)
            R.sql("select app.sei_sincronizar('d_i_int')")
            ctx, page = entrar(FISCAL, SENHA_F)
            baixou = []
            page.on('request', lambda r: baixou.append(r.url) if 'integracoes.js' in r.url else None)
            abrir_documento(page, 'INT-2026-0803', 'd_i_int')
            # revisão 2.14 (desempenho): para o fiscal o módulo das integrações (144 KB) só desce quando ele pede
            page.wait_for_selector('#docDetIntegra [data-int-abrir]', timeout=10000)
            page.wait_for_timeout(800)
            assert not baixou, ('fiscal: integracoes.js baixado sem pedir', baixou)
            page.click('#docDetIntegra [data-int-abrir]')
            page.wait_for_selector('#docDetIntegra [data-sei-box]', timeout=15000)
            assert baixou and all('integracoes.js?v=' in u for u in baixou), baixou
            page.click('#docDetIntegra [data-int="sei-pacote"]')
            page.wait_for_selector('#docDetIntegra [data-sei-pacote] ol li', timeout=10000)
            passos = page.inner_text('#docDetIntegra [data-sei-pacote]')
            assert 'Informe aqui o número do processo' in passos, passos
            captura(page, '07-sei-pacote-manual-360', '#docDetIntegra [data-sei-box]')
            page.click('#docDetIntegra [data-sei-pacote] [data-int="sei-informar-abrir"]')
            fsei = '#docDetIntegra form[data-int-form="sei-informar"]'
            page.fill(f'{fsei} [name=protocolo]', 'RSD-020115/001134/2026')
            page.click(f'{fsei} button')
            page.wait_for_selector(f'{fsei} [role=alert]:has-text("outro órgão")', timeout=10000)
            page.fill(f'{fsei} [name=protocolo]', 'NIT-050133/000777/2026')
            page.fill(f'{fsei} [name=documento_formatado]', '0012345')
            page.click(f'{fsei} button')
            page.wait_for_selector('#docDetIntegra [data-sei-box] :text("NIT-050133/000777/2026")', timeout=10000)
            assert R.sql("select s.situacao || '|' || s.documento_formatado from dfp_sei_documentos s where s.documento_id = 'd_i_int' and s.papel = 'ATO'") == 'INCLUIDO|0012345'
            R.ok('fiscal no modo manual: pacote com o passo a passo; número de outro órgão recusado no campo; informa o processo e o nº do documento que protocolou')
            # envio automático (agente): confirmar inclusão é da chefia; operação incerta → orientação
            R.sql(f"update dfp_conectores set modo = 'PULL' where id = '{con_sei}'")
            abrir_documento(page, 'INT-2026-0804', 'd_i_int2')
            page.click('#docDetIntegra [data-int-abrir]')
            page.wait_for_selector('#docDetIntegra [data-sei-box]', timeout=15000)
            page.click('#docDetIntegra [data-int="sei-informar-abrir"]')
            assert page.locator(f'{fsei} [name=documento_formatado]').count() == 0, 'no envio automático o fiscal só indica o processo'
            n42501 = len([c for c in chamadas() if c.get('rpc') == 'dfp_sei_informar_processo' and (c.get('erro') or {}).get('code') == '42501'])
            page.evaluate(f"""() => {{ const f = document.querySelector('{fsei}'); const i = document.createElement('input'); i.name = 'documento_formatado'; i.value = '0099999'; f.appendChild(i); }}""")
            page.fill(f'{fsei} [name=protocolo]', 'NIT-050133/000778/2026')
            page.click(f'{fsei} button')
            page.wait_for_selector('#docDetIntegra [data-sei-form] :text("confirmar a inclusão do documento é da chefia")', timeout=10000)
            assert len([c for c in chamadas() if c.get('rpc') == 'dfp_sei_informar_processo' and (c.get('erro') or {}).get('code') == '42501']) == n42501 + 1
            ev_inc = R.sql(f"""select app.integracao_enfileirar_conector('{con_sei}', 'sei.processo_verificar', 'd_i_int2', 'niteroi-rj:d_i_int2:teste-incerto', '{{}}'::jsonb)""")
            R.sql(f"update dfp_eventos_saida set status = 'INCERTO' where id = {int(ev_inc)}")
            abrir_documento(page, 'INT-2026-0804', 'd_i_int2')
            page.click('#docDetIntegra [data-int-abrir]')
            page.wait_for_selector('#docDetIntegra [data-sei-box]', timeout=15000)
            page.click('#docDetIntegra [data-int="sei-informar-abrir"]')
            page.fill(f'{fsei} [name=protocolo]', 'NIT-050133/000778/2026')
            page.click(f'{fsei} button')
            page.wait_for_selector('#docDetIntegra [data-sei-form] :text("operação deste documento no SEI sem confirmação")', timeout=10000)
            assert 'DFP:' not in page.inner_text('#docDetIntegra [data-sei-form]')
            captura(page, '08-sei-operacao-incerta-360', '#docDetIntegra [data-sei-box]')
            R.ok('fiscal no envio automático: só indica o processo; "é da chefia" e "operação incerta" (42501) viram orientação clara, sem erro cru')
            ctx.close()

            # ============================================================ 6. ADMIN: Testar e descobrir (SEI), feriados, sigla SEI
            R.sql(f"""update dfp_conectores set config = config || '{{"url_ws": "https://sei-leste.exemplo.test/sei/ws/SeiWS.php"}}'::jsonb where id = '{con_sei}';
                      update dfp_eventos_saida set status = 'DESCARTADO' where conector_id = '{con_sei}' and status = 'INCERTO'""")
            ctx, page = entrar(ADMIN, SENHA_A, CELULAR_G)
            admin_integracoes(page, 'conectores')
            card_sei = f'[data-con="{con_sei}"]'
            page.click(f'{card_sei} [data-int="con-testar"]')
            page.wait_for_selector(f'{card_sei} [data-con-msg]:has-text("Teste pedido")', timeout=10000)
            v = json.loads(R.sql(f"select coalesce(jsonb_agg(x), '[]') from public.dfp_srv_fila_pull('{con_sei}', 20) x"))
            uuid = next(x['evento_uuid'] for x in v if x['evento'] == 'sei.descoberta_solicitada')
            feriado = R.sql("select to_char(current_date + 40, 'DD/MM/YYYY')")
            env = {'versao': 2, 'evento_uuid': R.sql('select gen_random_uuid()'), 'em_resposta_a': uuid, 'evento': 'sei.descoberta', 'ocorrido_em': '2026-12-02T10:00:00-03:00',
                   'tenant_id': 'niteroi-rj', 'dados': {'contrato_ok': True, 'wsdl_sha256': 'e' * 64, 'versao_sei': '5.0.6',
                   'unidades': [{'id': '110000001', 'sigla': 'NIT/SMF/FIPO', 'descricao': 'Fiscalização de Posturas'},
                                {'id': '220000001', 'sigla': 'RSD/SEMFAZ', 'descricao': 'Fazenda de outro município'}],
                   'hipoteses_legais': [{'id': '4', 'nome': 'Informação Pessoal'}],
                   'feriados': [{'data': feriado, 'descricao': 'Feriado municipal fictício'}]}}
            R.sql(f"select public.dfp_srv_integracao_retorno('{con_sei}', $j${json.dumps(env)}$j$::jsonb)")
            page.click('#intAdminAbas [data-aba="sei"]')
            page.wait_for_selector('form[data-int-form="feriados"]', timeout=10000)
            txt = page.inner_text('#intAdminCorpo')
            assert 'Contrato do WSDL conferido' in txt and 'liberada' in txt and '1 unidade(s) de outros órgãos' in txt, txt
            page.click('#intAdminCorpo summary:has-text("Unidades do órgão")')
            assert 'NIT/SMF/FIPO' in page.inner_text('#intAdminCorpo') and 'RSD/SEMFAZ' not in page.inner_text('#intAdminCorpo')
            page.click('form[data-int-form="feriados"] button')
            page.wait_for_selector('form[data-int-form="feriados"] [role=status]:has-text("1 feriado(s) incluído(s)")', timeout=10000)
            iso = R.sql("select to_char(current_date + 40, 'YYYY-MM-DD')")
            assert R.sql(f"select ((settings->'prazos'->'feriados') ? '{iso}')::text from tenants where slug = 'niteroi-rj'") == 'true'
            captura(page, '09-sei-descoberta-feriados-412', '#intAdminCorpo')
            R.ok('SEI: Testar e descobrir → contrato conferido, só as unidades do órgão NIT, feriados importados para o calendário de prazos')
            # Equipe: sigla SEI
            page.click('[data-admin-ir="equipe"]')
            page.wait_for_selector('#equipeThSei:not(.hidden)', timeout=10000)
            page.fill('[data-edit-sei="u_fiscal"]', 'fiscal e2e')
            page.click('[data-salvar-sei="u_fiscal"]')
            page.wait_for_selector('#toastContainer :text("letras, números")', timeout=5000)
            page.fill('[data-edit-sei="u_fiscal"]', 'fiscal.e2e')
            page.click('[data-salvar-sei="u_fiscal"]')
            page.wait_for_selector('#toastContainer :text("Sigla do SEI de FISCAL E2E: fiscal.e2e")', timeout=10000)
            assert R.sql("select sei_sigla from dfp_servidores where id = 'u_fiscal'") == 'fiscal.e2e'
            assert page.eval_on_selector('[data-edit-sei="u_fiscal"]', 'e => e.getBoundingClientRect().height') >= 44
            R.ok('Equipe: coluna "Sigla SEI" (≥ 44 px), formato conferido antes de enviar, gravada pelo servidor')
            ctx.close()

            # ============================================================ 7. módulo contratado
            R.sql("update tenant_feature_overrides o set enabled = false from tenants t where t.id = o.tenant_id and t.slug = 'niteroi-rj' and o.feature_key = 'integracao_sei'")
            ctx, page = entrar(ADMIN, SENHA_A)
            admin_integracoes(page)
            abas = page.eval_on_selector_all('#intAdminAbas [data-aba]', 'els => els.map(e => e.dataset.aba)')
            assert 'sei' not in abas and 'depara' in abas, abas
            page.click('[data-admin-ir="equipe"]')
            assert page.is_hidden('#equipeThSei') and page.locator('[data-edit-sei]').count() == 0
            ctx.close()
            R.sql("update tenant_feature_overrides o set enabled = false from tenants t where t.id = o.tenant_id and t.slug = 'niteroi-rj' and o.feature_key = 'integracao_ecidade'")
            ctx, page = entrar(ADMIN, SENHA_A)
            page.locator('[data-tab="equipe"]:visible').first.click()
            page.click('[data-admin-ir="integracoes"]')
            page.wait_for_timeout(1500)
            assert page.is_hidden('#intAdminBox') and page.locator('#intAdminAbas').count() == 0
            ctx.close()
            ctx, page = entrar(COORD, SENHA_C)
            page.locator('[data-tab="pos-campo"]:visible').first.click()
            page.wait_for_selector('#pcContencioso [data-auto]', timeout=15000)
            assert page.is_hidden('#pcIntegracoesBox')
            ctx.close()
            R.ok('módulo contratado: sem "Integração SEI" some a parte do SEI (aba e sigla na Equipe); sem os dois módulos as telas de integração não aparecem')

            # ============================================================ 8. revisão 2.14 (P2): mais de 300 autos no município
            # o cartão do contencioso no detalhe é montado pelo id do auto (não depende dos 300 mais recentes do painel e não baixa o painel)
            R.sql("""set session_replication_role = replica;
              insert into dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome,
                  razao_social, cnpj, endereco, data_fato, emitido_em, prazo_dias, payload, assinatura_meio, assinatura_status, entrega_situacao,
                  ciencia_em, pdf_path, hash_pdf_sha256, hash_conteudo_sha256, sujeito_natureza)
                select 'd_massa_' || g, 'niteroi-rj', 'AUTO DE INFRAÇÃO', 2026, 2000 + g, 'AI-2026-' || (2000 + g), 'MASSA' || lpad(g::text, 4, '0'), 'ASSINADO',
                       'u_fiscal', 'FISCAL E2E', 'Massa ' || g || ' Ltda', '11.222.333/0001-81', 'Rua da Massa, ' || g, current_date - 1,
                       now() - (g || ' minutes')::interval, null, '{"multa": "R$ 100,00", "multa_valor": 100}', 'GOVBR', 'VALIDA', 'CIENTE', current_date - 1,
                       'niteroi-rj/2026/massa' || g || '.pdf', repeat('7', 64), repeat('8', 64), 'PJ'
                  from generate_series(1, 305) g;
              set session_replication_role = origin;""")
            assert int(R.sql("select count(*) from dfp_documentos where tipo = 'AUTO DE INFRAÇÃO'")) > 300
            ctx, page = entrar(COORD, SENHA_C)
            rpcs = []
            page.on('request', lambda r: rpcs.append(r.url.rsplit('/', 1)[-1]) if '/rpc/' in r.url else None)
            abrir_documento(page, 'AI-2026-0802', 'd_i_prazo')
            page.wait_for_selector('#docDetIntegra [data-sec="contencioso"] [data-auto="d_i_prazo"]', timeout=15000)
            cart = page.inner_text('#docDetIntegra [data-sec="contencioso"]')
            assert '1ª instância' in cart and 'DEF-2026/0802' in cart, cart
            assert 'dfp_contencioso_painel' not in rpcs, rpcs
            ctx.close()
            R.ok('mais de 300 autos: o detalhe de um auto antigo mostra o cartão do contencioso (montado pelo id; o painel de 300 nem é baixado)')
            b.close()
        assert not erros, erros
        print(f'== RESULTADO INTEGRAÇÕES (celular 360x740 e 412x915): {R.ok_count} verificações passaram, 0 erros de JavaScript')
    finally:
        bridge.terminate()
        web.terminate()


if __name__ == '__main__':
    main()
