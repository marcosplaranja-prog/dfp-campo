#!/usr/bin/env python3
"""USABILIDADE / ACESSIBILIDADE: percorre os fluxos de fiscal, chefia e admin em 360x740 e 412x915, tira capturas e mede, em cada tela:
axe-core (WCAG 2.0/2.1/2.2 A e AA, violações por gravidade), alvos de toque < 44 px e < 24 px, textos < 14 px e < 12 px,
comprimento da tela (em alturas de viewport), posição das ações principais e toques por fluxo.
Uso: python3 ux.py [360|412]   → ../logs/ux_<largura>.json + ../capturas/ux_<largura>_<tela>.png"""
import json
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'harness'))
import h  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

AXE = os.path.join(h.AUD, 'node', 'node_modules', 'axe-core', 'axe.min.js')
CNPJ_OK = '11.222.333/0001-81'

MEDIR = r"""async (principais) => {
  const vis = (e) => { const r = e.getBoundingClientRect(); if (r.width < 1 || r.height < 1) return false; const s = getComputedStyle(e);
    if (s.visibility === 'hidden' || s.display === 'none' || Number(s.opacity) === 0) return false;
    let p = e; while (p) { const cs = getComputedStyle(p); if (cs.display === 'none') return false; p = p.parentElement; } return true; };
  const inter = [...document.querySelectorAll('button, a[href], input:not([type=hidden]), select, textarea, [role=button], [role=tab], summary')].filter(vis);
  const alvo = (e) => { let el = e; if ((e.type === 'checkbox' || e.type === 'radio')) { const l = e.closest('label') || (e.id && document.querySelector(`label[for="${e.id}"]`)); if (l) el = l; } return el.getBoundingClientRect(); };
  const pequenos44 = [], pequenos24 = [];
  for (const e of inter) { const r = alvo(e); const nome = (e.getAttribute('aria-label') || e.textContent || e.placeholder || e.id || e.tagName).trim().replace(/\s+/g, ' ').slice(0, 40);
    if (r.height < 44 || r.width < 44) pequenos44.push(`${nome} (${Math.round(r.width)}x${Math.round(r.height)})`);
    if (r.height < 24 || r.width < 24) pequenos24.push(`${nome} (${Math.round(r.width)}x${Math.round(r.height)})`); }
  const textos = [...document.querySelectorAll('body *')].filter((e) => [...e.childNodes].some((n) => n.nodeType === 3 && n.textContent.trim().length > 1) && vis(e));
  const tam = {}; let m14 = 0, m12 = 0;
  for (const e of textos) { const fs = parseFloat(getComputedStyle(e).fontSize); tam[fs] = (tam[fs] || 0) + 1; if (fs < 14) m14++; if (fs < 12) m12++; }
  const semNome = inter.filter((e) => e.tagName === 'BUTTON' && !(e.getAttribute('aria-label') || e.getAttribute('title') || e.textContent.trim())).length;
  const pos = {}; for (const sel of principais) { const e = document.querySelector(sel); if (e && vis(e)) { const r = e.getBoundingClientRect();
    pos[sel] = { topo_px: Math.round(r.top + scrollY), na_tela: r.top >= 0 && r.bottom <= innerHeight, altura: Math.round(r.height), zona_polegar: r.top > innerHeight * 0.5 && r.bottom <= innerHeight }; } else pos[sel] = null; }
  let axe = null;
  if (window.axe) { const r = await window.axe.run(document, { runOnly: { type: 'tag', values: ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa', 'wcag22aa'] }, resultTypes: ['violations'] });
    axe = r.violations.map((v) => ({ id: v.id, impacto: v.impact, nos: v.nodes.length, exemplo: (v.nodes[0] && v.nodes[0].target.join(' ')).slice(0, 90) })); }
  const campos = [...document.querySelectorAll('input:not([type=hidden]):not([type=file]), select, textarea')].filter(vis).length;
  return { interativos: inter.length, alvos_menores_44: pequenos44.length, alvos_menores_24: pequenos24.length, ex44: pequenos44.slice(0, 12), ex24: pequenos24.slice(0, 8),
           textos: textos.length, textos_menores_14px: m14, textos_menores_12px: m12, tamanhos: tam, botoes_sem_nome: semNome,
           alturas_de_tela: +(document.documentElement.scrollHeight / innerHeight).toFixed(1), campos_visiveis: campos, principais: pos, axe };
}"""


class Roteiro:
    def __init__(self, page, largura):
        self.page, self.largura, self.telas, self.toques = page, largura, {}, {}
        self.fluxo = None

    def toque(self, sel, **kw):
        self.toques[self.fluxo] = self.toques.get(self.fluxo, 0) + 1
        self.page.click(sel, **kw)

    def js_toque(self, js):
        self.toques[self.fluxo] = self.toques.get(self.fluxo, 0) + 1
        self.page.evaluate(js)

    def aba(self, tab):
        self.js_toque(f"() => {{ const e = [...document.querySelectorAll('[data-tab=\"{tab}\"]')].find(x => x.offsetParent !== null); if (e) e.click(); }}")
        self.page.wait_for_timeout(900)

    def tela(self, nome, principais=(), cheia=False):
        p = self.page
        p.wait_for_timeout(400)
        if not p.evaluate('!!window.axe'):
            p.add_script_tag(path=AXE)
        t0 = time.time()
        m = p.evaluate(MEDIR, list(principais))
        m['seg_medicao'] = round(time.time() - t0, 1)
        arq = os.path.join(h.AUD, 'capturas', f'ux_{self.largura}_{nome}.png')
        p.screenshot(path=arq, full_page=cheia)
        self.telas[nome] = m
        ax = m['axe'] or []
        resumo = {k: sum(v['nos'] for v in ax if v['impacto'] == k) for k in ('critical', 'serious', 'moderate', 'minor')}
        print(f"  {nome:28s} axe={resumo} alvos<44={m['alvos_menores_44']}/{m['interativos']} <24={m['alvos_menores_24']} "
              f"texto<14={m['textos_menores_14px']}/{m['textos']} <12={m['textos_menores_12px']} telas={m['alturas_de_tela']} campos={m['campos_visiveis']}", flush=True)


def fiscal(r, ctx):
    p = r.page
    r.fluxo = 'fiscal_entrar'
    p.goto(h.URL)
    p.wait_for_selector('#loginScreen:not(.hidden)')
    r.tela('login', ['#formTelaLogin button[type=submit]'])
    r.toque('#loginEmailInput'); p.fill('#loginEmailInput', h.email('u_fiscal'))
    r.toque('#loginSenhaInput'); p.fill('#loginSenhaInput', h.SENHA[h.email('u_fiscal')])
    r.toque('#formTelaLogin button[type=submit]')
    p.wait_for_selector('#loginScreen', state='hidden', timeout=20000)
    p.wait_for_timeout(1500)
    r.fluxo = 'fiscal_vistoria_ate_lavrar'
    r.tela('fiscal_minhas_demandas', ['[data-start-ficha]', '#btnNovaOficio'])
    p.screenshot(path=os.path.join(h.AUD, 'capturas', f'ux_{r.largura}_fiscal_minhas_demandas_inteira.png'), full_page=True)
    r.toque('[data-start-ficha]')
    p.wait_for_selector('#view-ficha:not(.hidden)')
    p.wait_for_timeout(800)
    r.tela('fiscal_ficha_topo', ['#btnSalvarRascunho', '#btnEmitirDocFicha', '#btnAtalhoEmitir'])
    p.screenshot(path=os.path.join(h.AUD, 'capturas', f'ux_{r.largura}_fiscal_ficha_inteira.png'), full_page=True)
    r.toque('#fvCnpj'); p.fill('#fvCnpj', CNPJ_OK)
    r.toque('#fvIrregularidades'); p.fill('#fvIrregularidades', 'Mesas e cadeiras no passeio sem autorização')
    p.evaluate("document.getElementById('sec-anexos') && document.getElementById('sec-anexos').scrollIntoView()")
    r.tela('fiscal_ficha_fotos', ['#inputFotosCamera'])
    p.evaluate("document.getElementById('sec-medidas') && document.getElementById('sec-medidas').scrollIntoView()")
    r.tela('fiscal_ficha_medidas', ['#btnEmitirDocFicha'])
    r.toque('#btnEmitirDocFicha')
    p.wait_for_selector('#modalEmitirDoc:not(.hidden)')
    r.tela('fiscal_lavrar_modal', ['#edTipo', '#btnEdGerarPdf'])
    p.screenshot(path=os.path.join(h.AUD, 'capturas', f'ux_{r.largura}_fiscal_lavrar_modal_inteiro.png'), full_page=True)
    r.toque('#edTipo'); p.select_option('#edTipo', 'TERMO DE ORIENTAÇÃO'); p.dispatch_event('#edTipo', 'change')
    r.toque('#edTextoInformativo'); p.fill('#edTextoInformativo', 'Orientado a retirar as mesas do passeio público até o fim da semana.')
    r.fluxo = 'fiscal_emitir_e_ciencia'
    r.toque('#btnEdGerarPdf')
    p.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=20000)
    p.wait_for_timeout(1200)
    r.tela('fiscal_pdf_na_tela', ['#btnVerPdfSalvar', '#btnVerPdfFechar'])
    r.toque('#btnVerPdfFechar')
    p.wait_for_timeout(600)
    r.tela('fiscal_passo_assinar_ciencia', ['#edPassoAssinar', '#btnFecharEmitirDoc'])
    p.screenshot(path=os.path.join(h.AUD, 'capturas', f'ux_{r.largura}_fiscal_passo_assinar_inteiro.png'), full_page=True)
    r.toque('#btnFecharEmitirDoc')
    r.fluxo = 'fiscal_concluir'
    p.evaluate("document.getElementById('sec-finalizar') && document.getElementById('sec-finalizar').scrollIntoView()")
    r.tela('fiscal_ficha_finalizar', ['#formFichaVistoria button[type=submit]', '#btnSalvarRascunho'])
    r.fluxo = 'fiscal_meus_documentos'
    r.aba('documentos')
    r.tela('fiscal_documentos', [])
    r.aba('legislacao')
    r.tela('fiscal_legislacao', [])
    if p.evaluate("!!document.querySelector('[data-tab=\"ferias\"]')"):
        r.aba('ferias')
        r.tela('fiscal_ferias', [])
    r.aba('minhas-demandas')
    ctx.set_offline(True)
    p.evaluate("window.dispatchEvent(new Event('offline'))")
    p.wait_for_timeout(600)
    r.tela('fiscal_offline', ['#offlineBanner', '#syncStatusPill'])
    ctx.set_offline(False)
    p.evaluate("window.dispatchEvent(new Event('online'))")
    r.toque('#btnMenuUsuario')
    p.wait_for_timeout(400)
    r.tela('fiscal_menu_usuario', ['#btnAbrirLogin'])
    p.keyboard.press('Escape')
    r.toque('#btnAbrirAjuda')
    p.wait_for_timeout(800)
    r.tela('fiscal_ajuda', [])
    p.keyboard.press('Escape')
    p.evaluate("() => { const b = document.querySelector('#modalAjuda button[id^=btnFechar], [data-fechar-ajuda]'); if (b) b.click(); }")


def chefia(r, ctx):
    p = r.page
    r.fluxo = 'chefia_entrar'
    h.entrar(p, h.email('u_coord'))
    p.wait_for_timeout(1500)
    r.fluxo = 'chefia_distribuir'
    r.aba('distribuicao')
    r.tela('chefia_distribuicao', ['#btnNovaDemandaToggle'])
    p.screenshot(path=os.path.join(h.AUD, 'capturas', f'ux_{r.largura}_chefia_distribuicao_inteira.png'), full_page=True)
    r.toque('#btnNovaDemandaToggle')
    p.wait_for_timeout(800)
    r.tela('chefia_nova_demanda', ['#formNovaDemanda button[type=submit]'])
    p.screenshot(path=os.path.join(h.AUD, 'capturas', f'ux_{r.largura}_chefia_nova_demanda_inteira.png'), full_page=True)
    r.toque('#btnFecharNovaDemanda')
    if p.is_visible('#distVerPorFiscal'):
        r.toque('#distVerPorFiscal')
        p.wait_for_timeout(1000)
    r.tela('chefia_painel_fiscal', [])
    r.fluxo = 'chefia_validar'
    r.aba('repositorio')
    r.tela('chefia_repositorio', ['#repoSearch'])
    r.aba('documentos')
    r.tela('chefia_documentos', [])
    if p.evaluate("!!document.querySelector('[data-tab=\"ferias\"]')"):
        r.aba('ferias')
        r.tela('chefia_ferias', [])
    r.aba('estatisticas')
    p.wait_for_timeout(1500)
    r.tela('chefia_estatisticas', [])
    if p.evaluate("!!document.querySelector('[data-tab=\"pos-campo\"]')"):
        r.aba('pos-campo')
        p.wait_for_timeout(1500)
        r.tela('chefia_pos_campo', [])
    r.aba('contribuintes')
    r.tela('chefia_contribuintes', [])
    h.sair(p)


def admin(r, ctx):
    p = r.page
    r.fluxo = 'admin'
    h.entrar(p, h.email('u_admin'))
    p.wait_for_timeout(1500)
    r.aba('equipe')
    for g in ('equipe', 'municipio', 'integracoes', 'leis', 'seguranca'):
        r.js_toque(f"() => document.querySelector('[data-admin-ir=\"{g}\"]').click()")
        p.wait_for_timeout(1200)
        r.tela(f'admin_{g}', [])
    p.screenshot(path=os.path.join(h.AUD, 'capturas', f'ux_{r.largura}_admin_equipe_inteira.png'), full_page=True)


def main():
    larguras = [int(x) for x in sys.argv[1:]] or [360, 412]
    h.preparar_banco()
    print('semeadas:', h.semear_demandas(25, fiscais=('u_fiscal',)))
    procs = h.subir()
    saida = {}
    try:
        with sync_playwright() as pw:
            b = h.navegador(pw)
            for L in larguras:
                alt = 740 if L == 360 else 915
                print(f'== {L}x{alt}')
                ctx = h.contexto(b, L, alt)
                page = ctx.new_page()
                erros = []
                h.espiar(page, erros)
                page.on('dialog', lambda d: d.accept())
                r = Roteiro(page, L)
                for f in (fiscal, chefia, admin):
                    try:
                        if f is not fiscal:
                            pass
                        f(r, ctx)
                    except Exception as e:  # noqa
                        print('  falha no roteiro', f.__name__, repr(e)[:300])
                    if f is fiscal:
                        try:
                            h.sair(page)
                        except Exception:
                            pass
                saida[f'{L}x{alt}'] = {'telas': r.telas, 'toques_por_fluxo': r.toques, 'erros_js': erros}
                ctx.close()
            b.close()
    finally:
        h.descer(procs)
    for k, v in saida.items():
        json.dump(v, open(os.path.join(h.AUD, 'logs', f'ux_{k}.json'), 'w'), ensure_ascii=False, indent=1)
        print(k, 'toques:', v['toques_por_fluxo'], 'erros JS:', v['erros_js'])


if __name__ == '__main__':
    main()
