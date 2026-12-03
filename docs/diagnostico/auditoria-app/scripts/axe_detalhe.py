#!/usr/bin/env python3
"""axe-core detalhado (412x915): violações ÚNICAS (regra + elemento) somando as telas principais de fiscal, chefia e admin,
com as razões de contraste medidas. Saída: ../logs/axe_detalhe.json"""
import collections
import json
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'harness'))
import h  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

AXE = os.path.join(h.AUD, 'node', 'node_modules', 'axe-core', 'axe.min.js')
RODAR = r"""async () => { const r = await window.axe.run(document, { runOnly: { type: 'tag', values: ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa', 'wcag22aa'] }, resultTypes: ['violations'] });
  return r.violations.flatMap((v) => v.nodes.map((n) => ({ regra: v.id, impacto: v.impact, alvo: n.target.join(' '), html: n.html.slice(0, 120),
     contraste: (n.any[0] && n.any[0].data && n.any[0].data.contrastRatio) || null, fg: n.any[0] && n.any[0].data && n.any[0].data.fgColor, bg: n.any[0] && n.any[0].data && n.any[0].data.bgColor,
     fonte: n.any[0] && n.any[0].data && n.any[0].data.fontSize }))); }"""


def main():
    h.preparar_banco()
    h.semear_demandas(25, fiscais=('u_fiscal',))
    procs = h.subir()
    unicas = {}
    try:
        with sync_playwright() as p:
            b = h.navegador(p)
            ctx = h.contexto(b, 412, 915)
            page = ctx.new_page()
            page.on('dialog', lambda d: d.accept())

            def medir(tela):
                if not page.evaluate('!!window.axe'):
                    page.add_script_tag(path=AXE)
                for n in page.evaluate(RODAR):
                    unicas.setdefault((n['regra'], n['alvo']), {**n, 'tela': tela})

            def aba(t):
                page.evaluate(f"() => {{ const e = [...document.querySelectorAll('[data-tab=\"{t}\"]')].find(x => x.offsetParent !== null); if (e) e.click(); }}")
                page.wait_for_timeout(1200)
            page.goto(h.URL)
            page.wait_for_selector('#loginScreen:not(.hidden)')
            medir('login')
            h.entrar(page, h.email('u_fiscal'))
            for t in ('minhas-demandas', 'documentos', 'legislacao', 'ferias'):
                aba(t)
                medir(t)
            aba('minhas-demandas')
            page.click('[data-start-ficha="vol_3"]')
            page.wait_for_timeout(1000)
            medir('ficha')
            page.click('#btnEmitirDocFicha')
            page.wait_for_timeout(800)
            medir('lavrar')
            page.click('#btnFecharEmitirDoc')
            h.sair(page)
            for quem, abas in (('u_coord', ('distribuicao', 'repositorio', 'estatisticas', 'documentos', 'pos-campo', 'contribuintes', 'ferias')),
                               ('u_admin', ('equipe',))):
                h.entrar(page, h.email(quem))
                for t in abas:
                    aba(t)
                    medir(t)
                if quem == 'u_admin':
                    for g in ('municipio', 'integracoes', 'leis', 'seguranca'):
                        page.evaluate(f"() => document.querySelector('[data-admin-ir=\"{g}\"]').click()")
                        page.wait_for_timeout(1200)
                        medir('admin_' + g)
                h.sair(page)
            b.close()
    finally:
        h.descer(procs)
    lista = list(unicas.values())
    por = collections.Counter((x['regra'], x['impacto']) for x in lista)
    contr = sorted([x for x in lista if x['regra'] == 'color-contrast'], key=lambda x: x['contraste'] or 9)
    saida = {'total_unicas': len(lista), 'por_gravidade': dict(collections.Counter(x['impacto'] for x in lista)),
             'por_regra': {f'{k[0]} ({k[1]})': v for k, v in por.most_common()}, 'piores_contrastes': contr[:15],
             'exemplos': {r: [x for x in lista if x['regra'] == r][:6] for r in set(x['regra'] for x in lista)}}
    json.dump(saida, open(os.path.join(h.AUD, 'logs', 'axe_detalhe.json'), 'w'), ensure_ascii=False, indent=1)
    print(json.dumps({k: saida[k] for k in ('total_unicas', 'por_gravidade', 'por_regra')}, ensure_ascii=False, indent=1))
    for c in contr[:12]:
        print(f"  contraste {c['contraste']}:1 fg={c['fg']} bg={c['bg']} fonte={c['fonte']} [{c['tela']}] {c['html'][:80]}")


if __name__ == '__main__':
    main()
