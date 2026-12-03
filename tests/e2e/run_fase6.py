#!/usr/bin/env python3
"""Checkpoint da FASE 6 — férias com CI de dupla assinatura no navegador: pedido do fiscal (celular) → confirmação
do coordenador (computador) com PDF + e-mail; pedido do coordenador → diretora; bloqueio por alta demanda e trava de
lotação; sino de notificações; destaque "Férias começam amanhã" em Demandas por Fiscal; simulação dos avisos D-1.
Uso: PGHOST=... PGPORT=... PGUSER=postgres python3 tests/e2e/run_fase6.py (mesmos requisitos de run_e2e.py)."""
import json
import os
import subprocess
import sys
import time
import urllib.request
from datetime import date, datetime, timedelta
from zoneinfo import ZoneInfo

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run_e2e as R  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

FISCAL, SF = 'fiscal.e2e@fazenda.niteroi.rj.gov.br', 'FiscalSeis2026'
FISCAL_B, SFB = 'fiscal.b6.e2e@fazenda.niteroi.rj.gov.br', 'FiscalSeisB2026'
COORD, SC = 'coord.e2e@fazenda.niteroi.rj.gov.br', 'CoordForte2026'
DIR, SD = 'diretora.e2e@fazenda.niteroi.rj.gov.br', 'DiretoraSeis2026'


def mes_que_vem():
    h = datetime.now(ZoneInfo('America/Sao_Paulo')).date()   # o app usa o "hoje" do município (não a data UTC)
    return (h.replace(day=1) + timedelta(days=32)).replace(day=1)


def main():
    R.preparar_banco()
    R.sql(f"""insert into dfp_servidores (id, tenant_id, nome, matricula, coord, role, email) values
      ('u_dir6', 'niteroi-rj', 'DIRETORA E2E', '1.666.666-6', 'Direção Geral', 'diretor', '{DIR}'),
      ('u_f6b', 'niteroi-rj', 'FISCAL B E2E', '1.666.666-7', 'Licenciamento', 'fiscal', '{FISCAL_B}');
      insert into auth.users (email) values ('{FISCAL}'), ('{DIR}'), ('{FISCAL_B}');""")
    bridge = subprocess.Popen([sys.executable, '-I', os.path.join(R.E2E, 'bridge.py'), R.DB, str(R.PORTA_PONTE)], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    bridge.stdout.readline()
    web = subprocess.Popen([sys.executable, '-m', 'http.server', str(R.PORTA_APP), '--bind', '127.0.0.1', '--directory', R.APP],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(0.8)
    for e, s in [(FISCAL, SF), (COORD, SC), (DIR, SD), (FISCAL_B, SFB)]:
        urllib.request.urlopen(urllib.request.Request(R.PONTE_URL + '/__senha', data=json.dumps({'email': e, 'password': s}).encode(), method='POST'))
    erros = []
    m1 = mes_que_vem()

    def entrar(b, email, senha, celular=True):
        ctx = b.new_context(service_workers='block', **({'viewport': {'width': 390, 'height': 844}, 'has_touch': True, 'is_mobile': True} if celular
                                                        else {'viewport': {'width': 1366, 'height': 768}}))
        R.rotas(ctx, R.PONTE_URL)
        page = ctx.new_page()
        page.on('pageerror', lambda e: erros.append(str(e)))
        page.on('dialog', lambda d: d.accept())
        page.goto(R.APP_URL + '/index.html')
        page.fill('#loginEmailInput', email)
        page.fill('#loginSenhaInput', senha)
        page.click('#formTelaLogin button[type=submit]')
        page.wait_for_selector('.view-section:not(.hidden)', timeout=10000)
        page.wait_for_timeout(600)
        return ctx, page

    def abrir_ferias(page):
        page.locator('[data-tab="ferias"]:visible').first.click()
        page.wait_for_selector('#fdCalendario [data-dia]', timeout=8000)

    def mes_seguinte(page):
        page.click('#fdMesSeguinte')
        page.wait_for_selector(f'#fdCalendario [data-dia="{m1.isoformat()}"]', timeout=8000)

    def escolher(page, d1, d2):
        page.click(f'[data-dia="{m1.replace(day=d1).isoformat()}"]')
        page.click(f'[data-dia="{m1.replace(day=d2).isoformat()}"]')

    try:
        with sync_playwright() as p:
            b = p.chromium.launch(**({'executable_path': R.CHROME} if R.CHROME else {}), args=['--no-sandbox'])

            # 1. fiscal pede férias no celular
            ctx, page = entrar(b, FISCAL, SF)
            abrir_ferias(page)
            mes_seguinte(page)
            alturas = page.eval_on_selector_all('#fdCalendario [data-dia]', 'els => els.map(e => e.getBoundingClientRect().height)')
            assert min(alturas) >= 44 and page.evaluate('() => document.documentElement.scrollWidth') <= 392
            escolher(page, 5, 14)
            assert '(10 dias)' in page.inner_text('#fdResumo')
            page.click('#fdSolicitar')
            page.wait_for_function("() => /Aguardando confirmação/.test(document.getElementById('fdMeus').innerText)", timeout=8000)
            ci = R.sql("select ci_numero || '|' || aprovador_papel || '|' || length(ci_hash_solicitante) from dfp_ferias where servidor_id = 'u_fiscal'")
            assert ci.endswith('|coordenador|64'), ci
            R.ok(f'fiscal pede férias no calendário (celular, dias ≥ 44 px) → {ci.split("|")[0]} assinada por ele e enviada à chefia imediata')
            ctx.close()

            # 2. coordenador confirma no computador (sino + 2ª assinatura + PDF + e-mail)
            ctx, page = entrar(b, COORD, SC, celular=False)
            page.wait_for_selector('#btnNotificacoes:not(.hidden) #notifBadge:not(.hidden)', timeout=8000)
            page.click('#btnNotificacoes')
            assert 'aguarda sua confirmação' in page.inner_text('#painelNotificacoes')
            page.click('#btnNotificacoes')
            abrir_ferias(page)
            page.wait_for_selector('#fdParaAprovar [data-aprovar] [data-decidir="1"]')
            page.click('#fdParaAprovar [data-decidir="1"]')
            page.wait_for_function("() => !document.querySelector('#fdParaAprovar [data-aprovar]')", timeout=8000)
            r = R.sql("select status || '|' || length(ci_hash_aprovador) || '|' || (ci_pdf_path is not null) || '|' || length(ci_codigo) from dfp_ferias where servidor_id = 'u_fiscal'")
            assert r == 'APROVADA|64|true|10', r
            assert R.sql("select email_status from dfp_notificacoes where tipo = 'CI_APROVADA' and servidor_id = 'u_fiscal'") == 'SIMULADO'
            R.ok('coordenador vê o aviso no sino, confirma (2ª assinatura + código verificador); a CI vira PDF e o e-mail ao servidor fica registrado')

            # 3. bloqueio por alta demanda e limite de lotação
            mes_seguinte(page)
            page.fill('#fdBlInicio', m1.replace(day=20).isoformat())
            page.fill('#fdBlFim', m1.replace(day=27).isoformat())
            page.fill('#fdBlMotivo', 'Operação Verão')
            page.click('#fdFormBloqueio button[type=submit]')
            page.wait_for_function("() => /Operação Verão/.test(document.getElementById('fdBloqueios').innerText)", timeout=8000)
            page.select_option('#fdLimCoord', 'Licenciamento')
            page.fill('#fdLimMax', '1')
            page.click('#fdFormLimite button[type=submit]')
            page.wait_for_timeout(600)
            assert R.sql("select settings->'ferias_limites'->'Licenciamento'->>'max' from tenants where slug = 'niteroi-rj'") == '1'
            R.ok('chefia bloqueia um período (motivo visível ao servidor) e limita a 1 servidor de férias por vez')

            # 4. coordenador pede as próprias férias pela tela → diretora
            escolher(page, 1, 3)
            assert page.is_disabled('#fdSolicitar') and '5 a 30 dias' in page.inner_text('#fdResumo')
            m2 = (m1 + timedelta(days=32)).replace(day=1)
            page.click('#fdMesSeguinte')
            page.wait_for_selector(f'#fdCalendario [data-dia="{m2.isoformat()}"]', timeout=8000)
            page.click(f'[data-dia="{m2.replace(day=10).isoformat()}"]')
            page.click(f'[data-dia="{m2.replace(day=19).isoformat()}"]')
            page.click('#fdSolicitar')
            page.wait_for_function("() => /Aguardando confirmação/.test(document.getElementById('fdMeus').innerText)", timeout=8000)
            assert 'a direção' in page.inner_text('#fdMeus')
            assert R.sql("select aprovador_papel from dfp_ferias where servidor_id = 'u_coord'") == 'diretor'
            page.reload(); page.wait_for_timeout(800)
            abrir_ferias(page)
            assert not page.query_selector('#fdParaAprovar [data-aprovar]'), 'coordenador não confirma as próprias férias'
            ctx.close()
            ctx, page = entrar(b, DIR, SD, celular=False)
            abrir_ferias(page)
            page.wait_for_selector('#fdParaAprovar [data-aprovar] [data-decidir="1"]', timeout=8000)
            assert 'COORD E2E' in page.inner_text('#fdParaAprovar')
            page.click('#fdParaAprovar [data-decidir="1"]')
            page.wait_for_function("() => !document.querySelector('#fdParaAprovar [data-aprovar]')", timeout=8000)
            assert R.sql("select status || '|' || aprovador_id from dfp_ferias where servidor_id = 'u_coord'") == 'APROVADA|u_dir6'
            R.ok('pedido do coordenador vai obrigatoriamente para a diretora, que confirma (o coordenador não vê o próprio pedido para aprovar)')
            ctx.close()

            # 5. servidor: notificação, PDF e travas (bloqueio e lotação)
            ctx, page = entrar(b, FISCAL, SF)
            page.wait_for_selector('#btnNotificacoes:not(.hidden) #notifBadge:not(.hidden)', timeout=8000)
            abrir_ferias(page)
            mes_seguinte(page)
            with page.expect_download() as dl:
                page.click('#fdMeus [data-baixar]')
            assert dl.value.suggested_filename.startswith('CI-')
            escolher(page, 21, 26)
            page.click('#fdSolicitar')
            page.wait_for_timeout(800)
            assert R.sql("select count(*) from dfp_ferias where servidor_id = 'u_fiscal'") == '1', 'pedido em período bloqueado não pode entrar'
            R.ok('servidor recebe o aviso no sino, baixa a CI em PDF e não consegue pedir dentro do período bloqueado')
            ctx.close()
            ctx, page = entrar(b, FISCAL_B, SFB)
            abrir_ferias(page)
            mes_seguinte(page)
            escolher(page, 7, 16)
            page.click('#fdSolicitar')
            page.wait_for_timeout(800)
            assert R.sql("select count(*) from dfp_ferias where servidor_id = 'u_f6b'") == '0', 'lotação'
            R.ok('trava de lotação: com o limite de 1, o 2º fiscal da equipe não consegue pedir o mesmo período')
            # v2.14.1 (QA-2, mutação M5): o mesmo fiscal pede outro período livre e a chefia INDEFERE — o pedido fica indeferido
            # (antes nenhum teste tocava em "Indeferir": trocado por "aprovar", passava)
            m2b = (m1 + timedelta(days=32)).replace(day=1)
            page.click('#fdMesSeguinte')
            page.wait_for_selector(f'#fdCalendario [data-dia="{m2b.isoformat()}"]', timeout=8000)
            page.click(f'[data-dia="{m2b.replace(day=21).isoformat()}"]')
            page.click(f'[data-dia="{m2b.replace(day=26).isoformat()}"]')
            page.click('#fdSolicitar')
            page.wait_for_function("() => /Aguardando confirmação/.test(document.getElementById('fdMeus').innerText)", timeout=8000)
            assert R.sql("select status from dfp_ferias where servidor_id = 'u_f6b'") == 'PENDENTE_CONFIRMACAO'
            ctx.close()
            ctx, page = entrar(b, COORD, SC, celular=False)
            abrir_ferias(page)
            page.wait_for_selector('#fdParaAprovar [data-aprovar] [data-decidir="0"]', timeout=8000)
            page.wait_for_load_state('networkidle')   # a lista é redesenhada quando as notificações chegam: toca na versão final
            card = page.locator('#fdParaAprovar [data-aprovar]').first
            card.locator('[data-justificativa]').fill('Período coincide com a operação de fiscalização do verão.')
            card.locator('[data-decidir="0"]').click()
            for _ in range(60):
                if R.sql("select status from dfp_ferias where servidor_id = 'u_f6b'") != 'PENDENTE_CONFIRMACAO':
                    break
                page.wait_for_timeout(250)
            page.wait_for_function("() => !document.querySelector('#fdParaAprovar [data-aprovar]')", timeout=15000)
            r = R.sql("select status || '|' || coalesce(justificativa, '') from dfp_ferias where servidor_id = 'u_f6b'")
            assert r == 'INDEFERIDA|Período coincide com a operação de fiscalização do verão.', r
            assert R.sql("select count(*) from dfp_notificacoes where tipo = 'CI_INDEFERIDA' and servidor_id = 'u_f6b'") == '1'
            R.ok('"Indeferir" indefere o pedido (status INDEFERIDA com a justificativa; o servidor é avisado) — nunca aprova')
            ctx.close()

            # 6. destaque D-1 no painel e simulação dos avisos
            R.sql("""set session_replication_role = replica;
                     update dfp_ferias set inicio = (now() at time zone 'America/Sao_Paulo')::date + 1, fim = (now() at time zone 'America/Sao_Paulo')::date + 10 where servidor_id = 'u_fiscal';
                     set session_replication_role = origin;""")
            ctx, page = entrar(b, COORD, SC, celular=False)
            page.wait_for_selector('#painelFiscal:not(.hidden) [data-status-fiscal="u_fiscal"]', timeout=10000)
            page.wait_for_function("() => document.querySelector('[data-status-fiscal=\"u_fiscal\"]').dataset.d1 === 'inicio'", timeout=8000)
            assert page.inner_text('[data-status-fiscal="u_fiscal"]') == 'Férias começam amanhã'
            R.ok('Demandas por Fiscal: cartão do fiscal com destaque intensificado "Férias começam amanhã" (D-1)')
            abrir_ferias(page)
            page.fill('#fdSimData', R.sql("select ((now() at time zone 'America/Sao_Paulo')::date)::text"))
            page.click('#fdFormSimular button[type=submit]')
            page.wait_for_function("() => /Início amanhã/.test(document.getElementById('fdSimulacao').innerText)", timeout=8000)
            sim = page.inner_text('#fdSimulacao')
            assert 'FISCAL E2E' in sim and 'COORD E2E' in sim, sim
            assert R.sql("select count(*) from dfp_notificacoes where tipo like 'FERIAS_%'") == '0', 'a simulação não grava'
            R.ok('simulação (dry-run) dos avisos D-1: servidor e gestor seriam avisados, sem gravar nada')
            ctx.close()
            b.close()
    finally:
        bridge.terminate()
        web.terminate()
    if erros:
        print('ERROS DE JAVASCRIPT:', erros)
        sys.exit(1)
    print(f'\n== RESULTADO FASE 6 (celular 390x844 e computador): {R.ok_count} verificações passaram, 0 erros de JavaScript')


if __name__ == '__main__':
    main()
