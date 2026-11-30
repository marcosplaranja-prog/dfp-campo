#!/usr/bin/env python3
"""Checkpoint da FASE 4 — "Demandas por Fiscal" e Painel do Gestor, no computador (1366x768) e no celular (390x844):
abre em Pendentes por fiscal, chips (Resolvidas, Todas...), filtros, semáforo de aging, carga ponderada, radar de
reincidência, indicadores no topo, status operacional e rebalanceamento em lote com motivo auditado.
Uso: PGHOST=... PGPORT=... PGUSER=postgres python3 tests/e2e/run_fase4.py (mesmos requisitos de run_e2e.py)."""
import json
import os
import subprocess
import sys
import time
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run_e2e as R  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

EMAIL = 'coord.e2e@fazenda.niteroi.rj.gov.br'
SENHA = 'CoordForte2026'


def demandas():
    linhas = [
        ('d4e_1', 'u_fiscal', 'Bar Painel Ltda', 'Rua do Painel, 10', 'Alta', '1ª Diligência', '', 'Normal', 20),
        ('d4e_2', 'u_fiscal', 'Loja Retorno', 'Av. Retorno, 200', 'Média', 'Retorno', '', 'Normal', 8),
        ('d4e_3', 'u_fiscal', 'Café do MP', 'Rua Crítica, 3', 'Baixa', '1ª Diligência', 'MP', 'Alta', 1),
        ('d4e_4', 'u_fiscal', 'Bar Painel (nova denúncia)', 'RUA DO PAINEL, 10', 'Baixa', '1ª Diligência', '', 'Normal', 0),
    ]
    vals = []
    for i, f, razao, end, cx, tipo, crit, prio, _ in linhas:
        p = {'id': i, 'fiscalId': f, 'status': 'Cadastrada', 'razaoSocial': razao, 'endereco': end, 'bairro': 'Centro', 'canal': 'Processo',
             'complexidade': cx, 'tipoAcao': tipo, 'origemCritica': crit, 'prioridade': prio, 'referencia': f'SEI-{i}'}
        vals.append(f"('{i}', 'niteroi-rj', 'Cadastrada', '{f}', 'Licenciamento', '{razao}', 'Centro', 'SEI-{i}', '{json.dumps(p, ensure_ascii=False)}'::jsonb)")
    R.sql(f"""insert into dfp_servidores (id, tenant_id, nome, matricula, coord, role, email) values
      ('u_fb2', 'niteroi-rj', 'FISCAL LIVRE E2E', '1.555.555-5', 'Licenciamento', 'fiscal', 'fiscal.livre.e2e@fazenda.niteroi.rj.gov.br');
      insert into dfp_demandas (id, tenant_id, status, fiscal_id, coordenacao, razao_social, bairro, referencia_sei, payload) values {', '.join(vals)};
      set session_replication_role = replica;
      {' '.join(f"update dfp_demandas set created_at = now() - interval '{d} days' where id = '{i}';" for i, *_, d in linhas)}
      set session_replication_role = origin;""")


def entrar(ctx, erros):
    page = ctx.new_page()
    page.on('pageerror', lambda e: erros.append(str(e)))
    page.on('dialog', lambda d: d.accept())
    page.goto('http://127.0.0.1:8765/index.html')
    page.fill('#loginEmailInput', EMAIL)
    page.fill('#loginSenhaInput', SENHA)
    page.click('#formTelaLogin button[type=submit]')
    page.wait_for_selector('#painelFiscal:not(.hidden) [data-fiscal-card="u_fiscal"]', timeout=10000)
    return page


def main():
    R.preparar_banco()
    demandas()
    bridge = subprocess.Popen([sys.executable, '-I', os.path.join(R.E2E, 'bridge.py'), R.DB, '8766'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    bridge.stdout.readline()
    web = subprocess.Popen([sys.executable, '-m', 'http.server', '8765', '--bind', '127.0.0.1', '--directory', R.APP],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(0.8)
    urllib.request.urlopen(urllib.request.Request('http://127.0.0.1:8766/__senha', data=json.dumps({'email': EMAIL, 'password': SENHA}).encode(), method='POST'))
    erros = []
    try:
        with sync_playwright() as p:
            b = p.chromium.launch(**({'executable_path': R.CHROME} if R.CHROME else {}), args=['--no-sandbox'])

            # ---------------------------------------------------------------- computador
            ctx = b.new_context(service_workers='block', viewport={'width': 1366, 'height': 768})
            R.rotas(ctx, 'http://127.0.0.1:8766')
            page = entrar(ctx, erros)
            assert page.is_hidden('#distClassico')
            chip = page.inner_text('[data-chip="pendentes"]')
            assert page.get_attribute('[data-chip="pendentes"]', 'aria-selected') == 'true' and '4' in chip, chip
            card = '[data-fiscal-card="u_fiscal"]'
            assert page.inner_text(f'{card} [data-total]') == '4' and page.inner_text(f'{card} [data-carga]') == '7'
            assert page.inner_text(f'{card} [data-vermelho]') == '2' and 'sobrecarga' in page.inner_text(card)
            assert '1ª vistoria 3 · Revistorias 1' in page.inner_text(card)
            fonte = page.eval_on_selector(f'{card} [data-total]', 'e => parseFloat(getComputedStyle(e).fontSize)')
            assert fonte >= 28, fonte
            R.ok('abre em Pendentes por fiscal: 4 pendentes, 1ª vistoria x revistoria, carga ponderada 7 com alerta de sobrecarga, 2 no vermelho (aging > 15 d e prazo do MP), número grande para leitura em 3 s')
            ind = page.inner_text('#pgIndicadores')
            assert all(t in ind for t in ['LEAD TIME', 'RETRABALHO', 'DESFECHOS', 'ENDEREÇOS CRÔNICOS']) or \
                all(t in ind.upper() for t in ['LEAD TIME', 'RETRABALHO', 'DESFECHOS', 'ENDEREÇOS CRÔNICOS']), ind
            R.ok('indicadores no topo: lead time fatiado (triagem → campo → validação), retrabalho, desfechos e endereços crônicos')

            page.click(f'{card} [data-expandir]')
            lista = page.inner_text(f'[data-lista="u_fiscal"]')
            assert 'Reincidência' in lista and 'endereço' in lista and 'MP' in lista and 'Revistoria' in lista, lista
            R.ok('lista do fiscal com semáforo, revistoria, prazo crítico (MP) e radar de reincidência pelo mesmo endereço')

            page.check('[data-sel="d4e_1"]')
            page.check('[data-sel="d4e_2"]')
            assert page.is_visible('#pgBarraLote') and '2 selecionada' in page.inner_text('#pgBarraTexto')
            page.click('#pgTransferir')
            page.wait_for_selector('#dlgRebalancear[open]')
            assert page.input_value('#rbDestino') == 'u_fb2'   # sugere o fiscal disponível com menor carga
            page.fill('#rbMotivo', 'Fiscal sobrecarregado — redistribuição')
            page.click('#rbConfirmar')
            page.wait_for_function("() => document.querySelector('[data-fiscal-card=\"u_fb2\"] [data-total]')?.textContent === '2'", timeout=10000)
            assert R.sql("select string_agg(fiscal_id, ',' order by id) from dfp_demandas where id in ('d4e_1', 'd4e_2')") == 'u_fb2,u_fb2'
            assert R.sql("select count(*) from dfp_auditoria where acao = 'DEMANDAS_REBALANCEADAS' and detalhes->>'motivo' = 'Fiscal sobrecarregado — redistribuição'") == '1'
            assert page.inner_text(f'{card} [data-total]') == '2'
            R.ok('rebalanceamento em lote: 2 demandas transferidas em 1 toque para o fiscal livre sugerido, com motivo na auditoria')

            page.click('[data-status-fiscal="u_fb2"]')
            page.wait_for_selector('#dlgStatusFiscal[open]')
            page.select_option('#sfStatus', 'INDISPONIVEL')
            page.click('#formStatusFiscal button[type=submit]')
            page.wait_for_function("() => /Indisponível/.test(document.querySelector('[data-status-fiscal=\"u_fb2\"]').textContent)", timeout=8000)
            R.ok('status operacional do fiscal (Indisponível) direto no cartão')

            page.click('[data-chip="resolvidas"]')
            page.wait_for_function("() => document.querySelector('[data-chip=\"resolvidas\"]').getAttribute('aria-selected') === 'true'")
            page.wait_for_timeout(400)
            assert page.inner_text(f'{card} [data-total]') == '0'
            page.click('[data-chip="todas"]')
            page.wait_for_timeout(500)
            page.click('#pgFiltros summary')
            page.select_option('#pgPrioridade', 'Alta')
            page.wait_for_function("() => document.querySelector('[data-fiscal-card=\"u_fiscal\"] [data-total]').textContent === '1'", timeout=8000)
            R.ok('chips (Resolvidas, Todas) e filtro de prioridade recalculados no servidor')

            # triagem na nova demanda (complexidade e prazo crítico) vai para as colunas do painel
            page.click('#pgVerLista')
            assert page.is_visible('#distClassico') and page.is_visible('#distVerPorFiscal')
            page.click('#btnNovaDemandaToggle')
            page.fill('#ndReferencia', 'SEI-NOVA-4')
            page.fill('#ndRazaoSocial', 'Padaria Triagem')
            page.fill('#ndEndereco', 'Rua Nova, 44')
            page.select_option('#ndComplexidade', 'Alta')
            page.select_option('#ndOrigemCritica', 'Defensoria')
            page.click('#formNovaDemanda button[type=submit]')
            page.wait_for_function("() => true")
            for _ in range(30):
                if R.sql("select complexidade || '|' || coalesce(origem_critica, '') from dfp_demandas where razao_social = 'Padaria Triagem'") == 'Alta|Defensoria':
                    break
                time.sleep(0.3)
            else:
                raise AssertionError('triagem não gravada')
            R.ok('nova demanda grava complexidade (peso) e prazo crítico (Defensoria) usados pelo painel')
            ctx.close()

            # ---------------------------------------------------------------- celular
            ctx = b.new_context(service_workers='block', viewport={'width': 390, 'height': 844}, has_touch=True, is_mobile=True)
            R.rotas(ctx, 'http://127.0.0.1:8766')
            page = entrar(ctx, erros)
            larg = page.evaluate('() => document.documentElement.scrollWidth')
            assert larg <= 392, larg
            page.wait_for_function("() => [...document.querySelectorAll('#pgChips [data-chip], [data-fiscal-card] [data-expandir], #pgFiltros summary')].every(e => e.getBoundingClientRect().height > 0)", timeout=8000)
            alturas = page.eval_on_selector_all('#pgChips [data-chip], [data-fiscal-card] [data-expandir], #pgFiltros summary',
                                                'els => els.map(e => e.getBoundingClientRect().height)')
            assert alturas and min(alturas) >= 44, alturas
            page.click('[data-fiscal-card="u_fiscal"] [data-expandir]')
            page.check('[data-sel="d4e_3"]')
            box = page.eval_on_selector('#pgTransferir', 'e => e.getBoundingClientRect().height')
            assert page.is_visible('#pgTransferir') and box >= 44
            R.ok('celular 390x844: sem rolagem lateral, chips/botões ≥ 44 px e barra de transferência em lote visível')
            ctx.close()
            b.close()
    finally:
        bridge.terminate()
        web.terminate()
    if erros:
        print('ERROS DE JAVASCRIPT:', erros)
        sys.exit(1)
    print(f'\n== RESULTADO FASE 4 (computador 1366x768 e celular 390x844): {R.ok_count} verificações passaram, 0 erros de JavaScript')


if __name__ == '__main__':
    main()
