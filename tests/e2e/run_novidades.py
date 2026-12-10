#!/usr/bin/env python3
"""v2.13.1 — NOVIDADES DA VERSÃO e DEPARTAMENTO DO FISCAL (celular 390x844 e computador), cliente Supabase simulado + ponte para o
Postgres com TODAS as migrações. Cobre:
  Novidades:
  • instalação nova NÃO vê o painel (a versão fica gravada na 1ª abertura);
  • aparelho que já usava o app (estado/sessão guardados) e não tem versão gravada = atualização vinda da 2.13.0: o painel
    "Novidades da versão 2.13.1" aparece UMA vez depois do login, filtrado pelo papel (fiscal × chefia), com "Ver todas as versões";
  • "Experimentar" leva ao recurso (busca rápida do fiscal; consulta da chefia); recarregar não mostra de novo; o menu do usuário
    reabre ("Novidades da versão");
  • service worker de verdade (cópia do app servida à parte): versão nova → "Nova versão disponível — Atualizar agora" → recarrega,
    o rascunho da ficha fica salvo e o painel aparece em seguida.
  Departamento do fiscal (D9):
  • fiscal de Obras: sem chips de fiscalização nem seletor; vê só as demandas do departamento dele; o menu mostra o departamento;
  • chefia: Nova Demanda sem seletor de fiscalização — cada fiscal aparece com o departamento, o chip filtra a lista e a demanda
    segue o departamento do fiscal designado (gravado pelo banco); a ficha mostra o departamento (somente leitura);
  • administração: a Equipe edita o departamento (só fiscalizações ativas), auditado no banco.
  Revisão independente da 2.13.1:
  • o painel de novidades é modal de verdade (o Tab não sai dele);
  • "Atualizar agora" com a gravação lenta (sinal fraco): o que foi digitado não se perde (vai para a fila e sobe depois);
  • "Transferir" (Demandas por Fiscal) mostra o departamento de cada fiscal, sugere o do mesmo departamento e avisa antes de mudar;
  • Equipe: seletor de departamento com 44 px e o campo antes do "Incluir"; servidor de fiscalização desativada continua editável;
    "Meus documentos" só para o fiscal; Integrações oferece o conector "Sistema tributário (multa definitiva)".
Todos os dados são fictícios. Capturas em build/capturas-novidades/.
Uso: PGHOST=/tmp PGPORT=5433 PGUSER=postgres python3 tests/e2e/run_novidades.py"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run_e2e as R  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

FISCAL, SENHA_F = 'fiscal.obras@fazenda.niteroi.rj.gov.br', 'FiscalObras2026'
FISCAL_P, SENHA_P = 'fiscal.posturas@fazenda.niteroi.rj.gov.br', 'FiscalPost2026'
COORD, SENHA_C = 'coord.e2e@fazenda.niteroi.rj.gov.br', 'CoordForte2026'
ADMIN, SENHA_A = 'admin.e2e@fazenda.niteroi.rj.gov.br', 'AdminForte2026'
CAPT = os.path.join(R.RAIZ, 'build', 'capturas-novidades')
APP = R.APP_URL + '/index.html'
PONTE = R.PONTE_URL
PORTA_SW = int(os.environ.get('DFP_E2E_PORTA_SW_NOVIDADES', '8768'))
VERSAO = re.search(r"const VERSAO_PADRAO = \{ versao: '([0-9.]+)' \}", open(os.path.join(R.APP, 'index.html'), encoding='utf-8').read()).group(1)
NOVIDADES = json.load(open(os.path.join(R.APP, 'novidades.json'), encoding='utf-8'))


def preparar():
    R.preparar_banco()
    R.sql(f"""insert into tenant_fiscalizacoes (tenant_id, tipo_key, nome_exibicao, ativo)
        select id, 'obras', 'Fiscalização de Obras', true from tenants where slug = 'niteroi-rj' on conflict do nothing;
      insert into dfp_servidores (id, tenant_id, nome, matricula, coord, role, email, fiscalizacao_tipo_key) values
        ('u_obras', 'niteroi-rj', 'FISCAL OBRAS E2E', '1.444.000-4', 'Licenciamento', 'fiscal', '{FISCAL}', 'obras'),
        ('u_post', 'niteroi-rj', 'FISCAL POSTURAS E2E', '1.666.000-6', 'Licenciamento', 'fiscal', '{FISCAL_P}', 'posturas');
      insert into auth.users (email) values ('{FISCAL}'), ('{FISCAL_P}');
      update dfp_servidores set fiscalizacao_tipo_key = 'obras' where id = 'u_fiscal';   -- o fiscal livre (carga 0) é de Obras
      insert into dfp_demandas (id, tenant_id, status, fiscal_id, coordenacao, razao_social, bairro, payload) values
        ('dn_obra', 'niteroi-rj', 'Cadastrada', 'u_obras', 'Licenciamento', 'Obra Irregular Teste', 'Centro',
         '{{"id": "dn_obra", "fiscalId": "u_obras", "status": "Cadastrada", "razaoSocial": "Obra Irregular Teste", "endereco": "Rua da Obra, 1", "bairro": "Centro", "canal": "Processo", "tipoAcao": "1ª Diligência"}}'),
        ('dn_post', 'niteroi-rj', 'Cadastrada', 'u_post', 'Licenciamento', 'Mesas no Passeio Teste', 'Centro',
         '{{"id": "dn_post", "fiscalId": "u_post", "status": "Cadastrada", "razaoSocial": "Mesas no Passeio Teste", "endereco": "Rua das Mesas, 2", "bairro": "Centro", "canal": "Processo", "tipoAcao": "1ª Diligência"}}');""")


def ponte(caminho, corpo):
    req = urllib.request.Request(PONTE + caminho, data=json.dumps(corpo).encode(), method='POST', headers={'Content-Type': 'application/json'})
    return json.loads(urllib.request.urlopen(req).read() or b'{}')


def captura(page, nome):
    os.makedirs(CAPT, exist_ok=True)
    page.screenshot(path=os.path.join(CAPT, f'{nome}.png'), full_page=False)


# versão mais recente (até a do app) com destaque restrito aos módulos de INTEGRAÇÃO (2.14.0 hoje) — o teste do filtro por módulo usa
# ela, porque uma versão de correção (ex.: 2.14.1) pode não ter destaque de módulo nenhum (ou só de outro módulo, como a custódia)
INTEGRACAO = {'integracao_ecidade', 'integracao_sei'}


def versao_com_modulos():
    return next(x['versao'] for x in NOVIDADES if any(set(d.get('modulos') or []) & INTEGRACAO for d in x['destaques']))


def destaques(versao, papel, sem_modulos=()):
    """Destaques que o papel vê na versão; sem_modulos = módulos que o município NÃO contratou (2.14: campo opcional "modulos")."""
    v = next(x for x in NOVIDADES if x['versao'] == versao)
    ok = {'fiscal': ['fiscal'], 'chefia': ['chefia'], 'admin': ['admin', 'chefia']}[papel]
    return [d['texto'] for d in v['destaques'] if (not d.get('papeis') or any(p in ok for p in d['papeis']))
            and (not d.get('modulos') or any(m not in sem_modulos for m in d['modulos']))]


def main():
    preparar()
    bridge = subprocess.Popen([sys.executable, '-I', os.path.join(R.E2E, 'bridge.py'), R.DB, str(R.PORTA_PONTE)], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    bridge.stdout.readline()
    web = subprocess.Popen([sys.executable, '-m', 'http.server', str(R.PORTA_APP), '--bind', '127.0.0.1', '--directory', R.APP],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    # cópia do app para o teste do service worker (config apontando para a ponte e cliente Supabase simulado)
    copia = tempfile.mkdtemp(prefix='dfp-sw-')
    shutil.copytree(R.APP, copia, dirs_exist_ok=True)
    with open(os.path.join(copia, 'config.js'), 'w', encoding='utf-8') as f:
        f.write(f"window.DFP_CONFIG={{supabaseUrl:'{PONTE}',supabaseAnonKey:'sb_publishable_teste',ambiente:'producao',tenantPadrao:'niteroi-rj',"
                f"dominioEmail:'fazenda.niteroi.rj.gov.br',validacaoBaseUrl:'https://dfp.niteroi.rj.gov.br/',versao:'{VERSAO}',libs:{{}},sri:{{}}}};")
    shutil.copy(os.path.join(R.E2E, 'fake-supabase.js'), os.path.join(copia, 'vendor', 'supabase.js'))
    sw_copia = os.path.join(copia, 'sw.js')
    original_sw = open(sw_copia, encoding='utf-8').read()
    open(sw_copia, 'w', encoding='utf-8').write(original_sw.replace(f"dfp-campo-v{VERSAO}';", "dfp-campo-v2.13.0';"))
    web_sw = subprocess.Popen([sys.executable, '-m', 'http.server', str(PORTA_SW), '--bind', '127.0.0.1', '--directory', copia],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(0.8)
    for e, s in [(FISCAL, SENHA_F), (FISCAL_P, SENHA_P), (COORD, SENHA_C), (ADMIN, SENHA_A)]:
        ponte('/__senha', {'email': e, 'password': s})
    erros = []
    try:
        with sync_playwright() as p:
            b = p.chromium.launch(**({'executable_path': R.CHROME} if R.CHROME else {}), args=['--no-sandbox'])

            def contexto(celular=True):
                ctx = b.new_context(service_workers='block', **({'viewport': {'width': 390, 'height': 844}, 'has_touch': True, 'is_mobile': True,
                                                                 'device_scale_factor': 2} if celular else {'viewport': {'width': 1366, 'height': 900}}))
                R.rotas(ctx, PONTE)
                return ctx

            dialogos, recusar = [], {'v': False}

            def nova_pagina(ctx):
                page = ctx.new_page()
                page.on('pageerror', lambda e: erros.append(f'pageerror: {e}'))

                def dlg(d):
                    dialogos.append(d.message)
                    d.dismiss() if recusar['v'] else d.accept()
                page.on('dialog', dlg)
                return page

            def entrar(page, email, senha, base=APP):
                page.goto(base)
                page.fill('#loginEmailInput', email)
                page.fill('#loginSenhaInput', senha)
                page.click('#formTelaLogin button[type=submit]')
                page.wait_for_selector('.view-section:not(.hidden)', timeout=10000)

            def aparelho_antigo(page, vista=None, base=R.APP_URL):
                """Simula o aparelho que já usava o app: estado/sessão guardados (2.13.0) e, opcionalmente, a versão já vista."""
                page.goto(f'{base}/data/faq.json')
                page.evaluate("""(v) => { localStorage.clear();
                    localStorage.setItem('dfp_campo_estado_v2', JSON.stringify({ currentUserId: null, currentTab: 'minhas-demandas', coordenacoes: [], users: [], demandas: [] }));
                    if (v) localStorage.setItem('dfp_novidades_vista_v1', v); }""", vista)

            def painel_aberto(page, timeout=6000):
                page.wait_for_selector('#modalNovidades:not(.hidden)', timeout=timeout)
                return page.inner_text('#novCorpo')

            # ================================================================== 1. instalação nova: nada de painel
            ctx = contexto()
            page = nova_pagina(ctx)
            entrar(page, FISCAL, SENHA_F)
            page.wait_for_timeout(1500)
            assert page.is_hidden('#modalNovidades'), 'instalação nova não vê o painel'
            assert page.evaluate("() => localStorage.getItem('dfp_novidades_vista_v1')") == VERSAO
            R.ok(f'instalação nova: o painel de novidades NÃO aparece; a versão {VERSAO} fica gravada no aparelho')

            # ---------------- DEPARTAMENTO (fiscal de Obras): sem chips nem seletor; só as demandas do departamento dele
            page.wait_for_selector('#minhasDemandasLista', timeout=8000)
            page.wait_for_timeout(800)
            assert page.is_hidden('#ctxFiscalBar') and page.locator('#ctxFiscalChips [data-ctx]').count() == 0
            lista = page.inner_text('#minhasDemandasLista')
            assert 'Obra Irregular Teste' in lista and 'Mesas no Passeio' not in lista, lista
            assert page.query_selector('#ndFiscalizacao') is None
            page.click('#btnMenuUsuario')
            assert 'Obras' in page.inner_text('#menuUsuarioMeta'), page.inner_text('#menuUsuarioMeta')
            page.keyboard.press('Escape')
            R.ok('fiscal de Obras: sem chips de fiscalização nem seletor; vê só as demandas do próprio departamento; o menu mostra "Obras"')
            ctx.close()

            # ================================================================== 2. atualização vinda da 2.13.0 (dados sem versão gravada): fiscal
            ctx = contexto()
            page = nova_pagina(ctx)
            aparelho_antigo(page)
            entrar(page, FISCAL_P, SENHA_P)
            corpo = painel_aberto(page)
            assert page.inner_text('#novTitulo') == f'Novidades da versão {VERSAO}', page.inner_text('#novTitulo')
            assert '2.13.0' in page.inner_text('#novSub')
            for t in destaques(VERSAO, 'fiscal'):
                assert t in corpo, t
            for t in set(destaques(VERSAO, 'chefia')) - set(destaques(VERSAO, 'fiscal')):
                assert t not in corpo, ('papel', t)
            assert 'Versão 2.13.0' not in corpo
            alturas = page.eval_on_selector_all('#modalNovidades button', 'els => els.filter(e => e.offsetParent).map(e => Math.round(e.getBoundingClientRect().height))')
            assert min(alturas) >= 44, alturas
            assert page.evaluate("() => localStorage.getItem('dfp_novidades_vista_v1')") == VERSAO
            fora = []
            for _ in range(14):
                page.keyboard.press('Tab')
                # (passar do último botão leva o foco para fora da página — barra do navegador —, nunca para o app atrás do painel)
                if not page.evaluate("() => { const a = document.activeElement; return !a || a === document.body || !!a.closest('#modalNovidades'); }"):
                    fora.append(page.evaluate("() => document.activeElement.tagName + ' ' + (document.activeElement.textContent || '').trim().slice(0, 20)"))
            page.keyboard.press('Shift+Tab')
            # (2.14.2: se o foco estava no PRIMEIRO botão do painel — depende de quantos destaques a versão tem —, o Shift+Tab sai da
            # página; o seguinte tem de voltar ao painel, nunca ao app atrás dele)
            if page.evaluate("() => { const a = document.activeElement; return !a || a === document.body; }"):
                page.keyboard.press('Shift+Tab')
            assert not fora and page.evaluate("() => !!document.activeElement.closest('#modalNovidades')"), fora
            captura(page, '01-novidades-fiscal')
            page.click('#btnNovTodas')
            assert 'Versão 2.13.0' in page.inner_text('#novCorpo') and 'Nova aba Documentos' in page.inner_text('#novCorpo')
            page.click('#btnNovTodas')
            assert 'Versão 2.13.0' not in page.inner_text('#novCorpo')
            R.ok(f'aparelho que já usava o app (sem versão gravada) = vindo da 2.13.0: "Novidades da versão {VERSAO}" aparece depois do login, só com o que é do fiscal; "Ver todas as versões" mostra a 2.13.0; o Tab não sai do painel (modal)')

            # Experimentar → busca rápida do fiscal (Minhas Demandas, campo em foco)
            item = page.locator('#novCorpo [data-nov-item]', has_text='Consulte seus documentos em campo')
            item.locator('[data-nov-acao]').click()
            page.wait_for_selector('#modalNovidades', state='hidden')
            page.wait_for_selector('#view-minhas-demandas:not(.hidden) #mdBuscaDocs:not(.hidden)', timeout=8000)
            page.wait_for_function("() => document.activeElement && document.activeElement.id === 'mdBuscaDocsTexto'", timeout=5000)
            R.ok('"Experimentar" leva direto ao recurso (busca rápida de documentos no início do modo de campo, já com o cursor no campo)')

            page.reload()
            page.wait_for_selector('.view-section:not(.hidden)', timeout=10000)
            page.wait_for_timeout(1500)
            assert page.is_hidden('#modalNovidades'), 'o painel aparece uma vez só'
            page.click('#btnMenuUsuario')
            page.click('#btnMenuNovidades')
            corpo = painel_aberto(page)
            # pelo menu: só a versão atual (o que é do fiscal); as anteriores ficam em "Ver todas as versões"
            atuais = destaques(VERSAO, 'fiscal')
            assert atuais and all(t in corpo for t in atuais) and page.inner_text('#novSub') == 'O que mudou nesta versão', corpo
            assert 'Consulte seus documentos em campo' not in corpo or VERSAO == '2.13.1'
            page.keyboard.press('Escape')
            assert page.is_hidden('#modalNovidades')
            # "Experimentar" do atalho do menu abre o menu do usuário (destaque da 2.13.1, em "Ver todas as versões")
            page.click('#btnMenuUsuario'); page.click('#btnMenuNovidades'); painel_aberto(page)
            page.click('#btnNovTodas')
            page.locator('#novCorpo [data-nov-item]', has_text='Meus documentos').locator('[data-nov-acao]').click()
            page.wait_for_selector('#menuUsuario:not(.hidden) #btnMenuMeusDocs', timeout=5000)
            page.keyboard.press('Escape')
            R.ok('recarregar não mostra de novo; o menu do usuário → "Novidades da versão" reabre (Esc fecha); "Experimentar" do atalho abre o menu')
            ctx.close()

            # ================================================================== 3. chefia vinda da 2.13.0 (versão gravada): filtra por papel
            ctx = contexto(celular=False)
            page = nova_pagina(ctx)
            aparelho_antigo(page, vista='2.13.0')
            entrar(page, COORD, SENHA_C)
            corpo = painel_aberto(page)
            for t in destaques(VERSAO, 'chefia'):
                assert t in corpo, t
            assert 'Consulte seus documentos em campo' not in corpo and 'Decidido — aguarda ciência da decisão' in corpo
            captura(page, '02-novidades-chefia')
            page.locator('#novCorpo [data-nov-item]', has_text='filtros mais claros').locator('[data-nov-acao]').click()
            page.wait_for_selector('#view-documentos:not(.hidden) #docPainelConsultar:not(.hidden)', timeout=8000)
            page.click('#btnMenuUsuario')
            assert page.is_hidden('#btnMenuMeusDocs'), '"Meus documentos" é atalho do fiscal'
            page.keyboard.press('Escape')
            R.ok('chefia (2.13.0 gravada no aparelho): o painel mostra os destaques da chefia (departamento, correção do auto definitivo) e não os do fiscal; "Experimentar" abre a consulta de documentos')

            # ---------------- DEPARTAMENTO (chefia): nova demanda segue o fiscal; chip filtra a lista; ficha mostra o departamento
            page.locator('[data-tab="distribuicao"]:visible').first.click()
            page.wait_for_selector('#ctxFiscalBar:not(.hidden) [data-ctx="obras"]', timeout=8000)
            page.click('#btnNovaDemandaToggle')
            page.wait_for_selector('#novaDemandaCard:not(.hidden)')
            assert page.query_selector('#ndFiscalizacao') is None
            ops = page.eval_on_selector_all('#ndFiscal option', 'els => els.map(e => [e.value, e.textContent])')
            rot = dict(ops)
            assert 'Obras' in rot['u_obras'] and 'Posturas' in rot['u_post'], ops
            page.select_option('#ndFiscal', 'u_obras')
            assert 'Departamento: Obras' in page.inner_text('#ndDepartamentoInfo')
            page.fill('#ndReferencia', 'SEI-DEP-1')
            page.fill('#ndRazaoSocial', 'Reforma Sem Licença Teste')
            page.fill('#ndEndereco', 'Rua da Reforma, 5')
            page.click('#formNovaDemanda button[type=submit]')
            for _ in range(40):
                if R.sql("select fiscalizacao_tipo_key from dfp_demandas where razao_social = 'Reforma Sem Licença Teste'") == 'obras':
                    break
                page.wait_for_timeout(300)
            else:
                raise AssertionError('a demanda não seguiu o departamento do fiscal designado')
            page.click('#ctxFiscalChips [data-ctx="posturas"]')
            page.wait_for_timeout(300)
            ids = page.eval_on_selector_all('#ndFiscal option', 'els => els.map(e => e.value)')
            assert 'u_post' in ids and 'u_obras' not in ids, ids
            captura(page, '03-nova-demanda-departamento')
            R.ok('chefia: Nova Demanda sem seletor de fiscalização — fiscais com o departamento, o chip Posturas filtra a lista e a demanda vai para o departamento do fiscal (Obras, gravado pelo banco)')
            # Demandas por Fiscal (chip Posturas ativo): "Transferir" mostra o departamento, sugere o fiscal livre do MESMO departamento
            # (não o FISCAL E2E de Obras, de carga 0) e avisa antes de levar a demanda de Posturas para Obras
            page.wait_for_selector('[data-fiscal-card="u_post"] [data-expandir]', timeout=10000)
            page.click('[data-fiscal-card="u_post"] [data-expandir]')
            page.check('[data-sel="dn_post"]')
            page.click('#pgTransferir')
            page.wait_for_selector('#dlgRebalancear[open]')
            ops = dict(page.eval_on_selector_all('#rbDestino option', 'els => els.map(e => [e.value, e.textContent])'))
            assert '(Posturas)' in ops['u_post'] and '(Obras)' in ops['u_obras'] and '(Obras)' in ops['u_fiscal'], ops
            assert page.input_value('#rbDestino') == 'u_post', page.input_value('#rbDestino')
            page.select_option('#rbDestino', 'u_fiscal')
            page.fill('#rbMotivo', 'Teste do departamento na transferência')
            recusar['v'] = True
            n_dlg = len(dialogos)
            page.click('#rbConfirmar')
            page.wait_for_timeout(500)
            recusar['v'] = False
            assert any('passa para Obras' in m for m in dialogos[n_dlg:]), dialogos[n_dlg:]
            assert R.sql("select fiscal_id || '/' || fiscalizacao_tipo_key from dfp_demandas where id = 'dn_post'") == 'u_post/posturas'
            page.click('#rbCancelar')
            page.click('#pgLimparSel')
            page.click('#ctxFiscalChips [data-ctx=""]')
            R.ok('"Transferir" (Demandas por Fiscal): cada fiscal com o departamento; sugere o fiscal livre do mesmo departamento da demanda; para outro departamento pede confirmação ("a demanda passa para Obras") e, recusada, nada muda')
            if page.is_visible('#pgVerLista'):
                page.click('#pgVerLista')
            page.wait_for_selector('#distLista [data-open-ficha="dn_obra"]', timeout=8000)
            page.click('#distLista [data-open-ficha="dn_obra"]')
            page.wait_for_selector('#view-ficha:not(.hidden) #fichaDepartamento:not(.hidden)', timeout=8000)
            assert page.inner_text('#fichaDepartamento') == 'Departamento: Obras'
            R.ok('a ficha mostra o departamento da demanda como informação (somente leitura)')
            ctx.close()

            # ---------------- DEPARTAMENTO (administração): a Equipe edita, só fiscalizações ativas, auditado
            ctx = contexto(celular=False)
            page = nova_pagina(ctx)
            entrar(page, ADMIN, SENHA_A)
            page.locator('[data-tab="equipe"]:visible').first.click()
            page.wait_for_selector('#equipeThDepartamento:not(.hidden)', timeout=8000)
            page.wait_for_selector('[data-edit-dep="u_post"]', timeout=8000)
            opcoes = page.eval_on_selector_all('[data-edit-dep="u_post"] option:not([disabled])', 'els => els.map(e => e.value)')
            assert set(opcoes) == {'posturas', 'obras'}, opcoes
            assert page.is_visible('#nfFiscalizacaoBox')
            page.select_option('[data-edit-dep="u_post"]', 'obras')
            for _ in range(40):
                if R.sql("select fiscalizacao_tipo_key from dfp_servidores where id = 'u_post'") == 'obras':
                    break
                page.wait_for_timeout(300)
            else:
                raise AssertionError('departamento não gravado')
            assert R.sql("select count(*) from dfp_auditoria where acao = 'SERVIDOR_DEPARTAMENTO_ALTERADO' and entidade_id = 'u_post'") != '0'
            page.wait_for_selector('#toastContainer :text("Departamento de FISCAL POSTURAS E2E: Obras")', timeout=8000)
            page.wait_for_function("() => document.querySelector('[data-edit-dep=\"u_post\"]') && document.querySelector('[data-edit-dep=\"u_post\"]').value === 'obras'", timeout=8000)
            captura(page, '04-equipe-departamento')
            R.ok('administração: a Equipe edita o departamento do servidor (só fiscalizações ativas); gravado e auditado no banco (SERVIDOR_DEPARTAMENTO_ALTERADO)')
            alt = page.eval_on_selector('[data-edit-dep="u_post"]', 'e => Math.round(e.getBoundingClientRect().height)')
            assert alt >= 44, alt
            ordem = page.evaluate("""() => { const f = document.getElementById('nfFiscalizacaoBox'), b = document.querySelector('#formNovoFiscal button[type=submit]');
                return [!!(f.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING), f.getBoundingClientRect().top <= b.getBoundingClientRect().top]; }""")
            assert ordem == [True, True], ordem
            # a fiscalização do servidor é desativada: editar a coordenação dele continua possível (o departamento não é reenviado)
            R.sql("update tenant_fiscalizacoes f set ativo = false from tenants t where t.id = f.tenant_id and t.slug = 'niteroi-rj' and f.tipo_key = 'obras'")
            antes = R.sql("select coord from dfp_servidores where id = 'u_post'")
            nova = page.eval_on_selector('[data-edit-coord="u_post"]', '(e, a) => [...e.options].map(o => o.value).find(v => v && v !== a)', antes)
            assert nova, 'precisa de outra coordenação'
            page.select_option('[data-edit-coord="u_post"]', nova)
            for _ in range(40):
                if R.sql("select coord from dfp_servidores where id = 'u_post'") == nova:
                    break
                page.wait_for_timeout(300)
            else:
                raise AssertionError('editar a coordenação de servidor com departamento desativado falhou')
            assert R.sql("select fiscalizacao_tipo_key from dfp_servidores where id = 'u_post'") == 'obras'
            R.sql(f"update dfp_servidores set coord = '{antes}' where id = 'u_post'")
            R.sql("update tenant_fiscalizacoes f set ativo = true from tenants t where t.id = f.tenant_id and t.slug = 'niteroi-rj' and f.tipo_key = 'obras'")
            R.ok('Equipe: seletor de departamento com 44 px; o campo "Departamento" vem antes do "Incluir"; servidor de fiscalização desativada continua editável (coordenação)')
            # Integrações: o conector do sistema tributário (botão "Lançar multa no sistema tributário") pode ser cadastrado pela tela
            page.click('[data-admin-ir="integracoes"]')
            if page.is_visible('#formNovoConector'):
                page.select_option('#conTipo', 'TRIBUTARIO')
                page.fill('#conNome', 'Tributário municipal (teste)')
                page.fill('#conUrl', 'https://tributos.exemplo.test/multas')
                page.fill('#conSegredo', 'segredo-de-teste-com-mais-de-24-caracteres')
                page.click('#formNovoConector button[type=submit]')
                for _ in range(40):
                    if R.sql("select tipo || ':' || array_to_string(eventos, ',') from dfp_conectores where nome = 'Tributário municipal (teste)'") == 'TRIBUTARIO:multa.definitiva':
                        break
                    page.wait_for_timeout(300)
                else:
                    raise AssertionError('conector do sistema tributário não gravado')
                R.ok('Integrações: o conector "Sistema tributário (multa definitiva)" é cadastrado pela tela (tipo TRIBUTARIO, evento multa.definitiva)')
            ctx.close()

            # ================================================================== 3b. (2.14) município sem os módulos de integração
            # o destaque marcado com "modulos" só aparece para quem contratou um deles; o resto da versão continua
            SEM = ('integracao_ecidade', 'integracao_sei')
            R.sql("update tenant_feature_overrides o set enabled = false from tenants t where t.id = o.tenant_id and t.slug = 'niteroi-rj' "
                  "and o.feature_key in ('integracao_ecidade', 'integracao_sei')")
            try:
                ctx = contexto(celular=False)
                page = nova_pagina(ctx)
                aparelho_antigo(page, vista='2.13.1')
                entrar(page, ADMIN, SENHA_A)
                corpo = painel_aberto(page)
                vm = versao_com_modulos()   # aparelho vindo da 2.13.1: o painel mostra todas as versões desde então, inclusive esta
                vistos = destaques(vm, 'admin', SEM)
                fora = set(destaques(vm, 'admin')) - set(vistos)
                assert vistos and len(fora) >= 4, (vistos, fora)
                for t in vistos:
                    assert t in corpo, t
                for t in fora:
                    assert t not in corpo, ('módulo não contratado', t)
                assert page.locator('#novCorpo [data-nov-acao]').count() >= 1
                ctx.close()
            finally:
                R.sql("update tenant_feature_overrides o set enabled = true from tenants t where t.id = o.tenant_id and t.slug = 'niteroi-rj' "
                      "and o.feature_key in ('integracao_ecidade', 'integracao_sei')")
            R.ok(f'município sem os módulos de integração: as novidades da {versao_com_modulos()} não falam do e-Cidade nem do SEI ({len(fora)} destaques ocultos); o resto aparece')

            # ================================================================== 4. service worker: "Atualizar agora" e o painel em seguida
            ctx = b.new_context(service_workers='allow', viewport={'width': 390, 'height': 844}, has_touch=True, is_mobile=True)
            ctx.route(lambda u: not u.startswith('http://127.0.0.1'), lambda r: r.fulfill(status=200, body='', content_type='application/javascript'))
            page = nova_pagina(ctx)
            base = f'http://127.0.0.1:{PORTA_SW}'
            entrar(page, FISCAL, SENHA_F, base=f'{base}/index.html')
            page.wait_for_function("() => navigator.serviceWorker && navigator.serviceWorker.controller", timeout=15000)
            assert page.is_hidden('#avisoAtualizacao') and page.is_hidden('#modalNovidades')
            # o aparelho estava na 2.13.0 (versão vista) e há um rascunho de ficha aberto
            page.evaluate("() => localStorage.setItem('dfp_novidades_vista_v1', '2.13.0')")
            page.click('#btnNovaOficio')
            page.wait_for_selector('#view-ficha:not(.hidden)')
            page.fill('#fvRazaoSocial', 'Rascunho Antes da Atualização')
            page.click('#btnSalvarRascunho')
            # 2.14 (intermitência): em vez de uma espera fixa de 12 s, espera a CONFIRMAÇÃO do servidor que o próprio app registra —
            # a ficha ganha a versão do banco (_versao) e sai da fila de sincronização — e só então confere o banco
            CONFIRMADO = """() => {
                const st = (JSON.parse(localStorage.getItem(Object.keys(localStorage).find((k) => k.startsWith('dfp_campo_estado_v3__')) || '') || '{}'));
                const d = (st.demandas || []).find((x) => x.razaoSocial === 'Rascunho Antes da Atualização');
                const fila = (JSON.parse(localStorage.getItem(Object.keys(localStorage).find((k) => k.startsWith('dfp_campo_fila_v3__')) || '') || '[]'));
                return !!d && typeof d._versao === 'number' && !fila.includes(d.id);
            }"""
            try:
                page.wait_for_function(CONFIRMADO, timeout=20000)
            except Exception:  # noqa: BLE001 — a 1ª gravação não voltou: o app reenvia na reconexão (como no aparelho); registra o porquê
                diag = page.evaluate("""() => { const st = (JSON.parse(localStorage.getItem(Object.keys(localStorage).find((k) => k.startsWith('dfp_campo_estado_v3__')) || '') || '{}'));
                    const d = (st.demandas || []).find((x) => x.razaoSocial === 'Rascunho Antes da Atualização') || {};
                    return { achou: !!d.id, versao: d._versao, erroSync: d._erroSync || null, conflito: !!d._conflito, online: navigator.onLine,
                             fila: (JSON.parse(localStorage.getItem(Object.keys(localStorage).find((k) => k.startsWith('dfp_campo_fila_v3__')) || '') || '[]')).length,
                             avisos: (document.getElementById('toastContainer') || {}).innerText || '' }; }""")
                print('  (rascunho sem confirmação do servidor em 20 s; o app reenvia na reconexão)', json.dumps(diag, ensure_ascii=False), flush=True)
                page.evaluate("() => window.dispatchEvent(new Event('online'))")
                page.wait_for_function(CONFIRMADO, timeout=60000)
            assert R.sql("select count(*) from dfp_demandas where razao_social = 'Rascunho Antes da Atualização'") == '1', 'rascunho base não gravado'
            # sinal fraco: a partir de agora a gravação da ficha demora 8 s (mais que a espera do "Atualizar agora")
            page.evaluate("""() => { const f0 = window.fetch.bind(window); window.fetch = async (u, o) => {
                if (String(u && u.url ? u.url : u).includes('/rpc/dfp_salvar_demanda')) await new Promise((r) => setTimeout(r, 8000));
                return f0(u, o); }; }""")
            page.fill('#fvRazaoSocial', 'Rascunho Final Antes de Atualizar')
            page.fill('#fvIrregularidades', 'Calçada obstruída por entulho')
            open(sw_copia, 'w', encoding='utf-8').write(original_sw)   # publica a versão nova
            page.evaluate("() => navigator.serviceWorker.getRegistration().then((r) => r.update())")
            page.wait_for_selector('#avisoAtualizacao:not(.hidden)', timeout=20000)
            aviso = page.inner_text('#avisoAtualizacao')
            assert 'Nova versão disponível' in aviso and 'Atualizar agora' in aviso, aviso
            assert page.eval_on_selector('#btnAtualizarAgora', 'e => e.getBoundingClientRect().height') >= 44
            captura(page, '05-aviso-atualizar-agora')
            with page.expect_navigation(timeout=15000):
                page.click('#btnAtualizarAgora')
            page.wait_for_selector('.view-section:not(.hidden)', timeout=15000)
            corpo = painel_aberto(page, timeout=10000)
            assert 'Consulte seus documentos em campo' in corpo
            rascunho = page.evaluate("() => (JSON.parse(localStorage.getItem(Object.keys(localStorage).find((k) => k.startsWith('dfp_campo_estado_v3__')) || '') || '{}')).demandas.filter((d) => /^Rascunho/.test(d.razaoSocial || '')).map((d) => [d.razaoSocial, d.irregularidades || ''])")
            assert rascunho == [['Rascunho Final Antes de Atualizar', 'Calçada obstruída por entulho']], rascunho
            for _ in range(60):
                if R.sql("select razao_social || '|' || coalesce(payload->>'irregularidades', '') from dfp_demandas where razao_social like 'Rascunho%'") == 'Rascunho Final Antes de Atualizar|Calçada obstruída por entulho':
                    break
                page.wait_for_timeout(300)
            else:
                raise AssertionError('o que foi digitado antes de atualizar não chegou ao banco: ' + R.sql("select razao_social from dfp_demandas where razao_social like 'Rascunho%'"))
            assert page.evaluate("() => (JSON.parse(localStorage.getItem(Object.keys(localStorage).find((k) => k.startsWith('dfp_campo_fila_v3__')) || '') || '[]')).length") == 0
            chaves = page.evaluate("caches.keys()")
            assert any(k == f'dfp-campo-v{VERSAO}-shell' for k in chaves), chaves
            n = page.evaluate(f"(async () => (await (await caches.open('dfp-campo-v{VERSAO}-shell')).keys()).map((r) => r.url.split('/').pop()))()")
            assert 'novidades.json' in n, n
            captura(page, '06-novidades-depois-de-atualizar')
            R.ok('service worker: versão nova → "Nova versão disponível — Atualizar agora" (≥ 44 px); um toque recarrega e o painel de novidades aparece em seguida (novidades.json no cache); com a gravação lenta (8 s), o que foi digitado fica no aparelho, vai para a fila e chega ao banco depois de atualizar')
            ctx.close()
            b.close()
        assert not erros, erros
        print(f'== RESULTADO NOVIDADES E DEPARTAMENTO (celular 390x844 e computador): {R.ok_count} verificações passaram, 0 erros de JavaScript')
    finally:
        bridge.terminate()
        web.terminate()
        web_sw.terminate()
        shutil.rmtree(copia, ignore_errors=True)


if __name__ == '__main__':
    main()
