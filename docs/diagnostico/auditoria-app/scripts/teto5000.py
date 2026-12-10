#!/usr/bin/env python3
"""Teto silencioso de 5.000 demandas: admin com 6.000 no banco — o que a Distribuição e as Estatísticas mostram, e se o
estado coube no localStorage. Saída: ../logs/teto5000.log"""
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'harness'))
import h  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

h.preparar_banco()
print('semeadas:', h.semear_demandas(6000), flush=True)
print('no banco (niteroi-rj):', h.sql("select count(*) from dfp_demandas where tenant_id = 'niteroi-rj'"))
procs = h.subir()
try:
    with sync_playwright() as p:
        b = h.navegador(p)
        ctx = h.contexto(b)
        page = ctx.new_page()
        page.on('dialog', lambda d: d.accept())
        h.entrar(page, h.email('u_admin'))
        t0 = time.time()
        page.wait_for_function("() => /\\d{3,}/.test((document.querySelector('#distKpis p.text-2xl') || {}).textContent || '')", timeout=180000)
        page.wait_for_timeout(15000)
        page.evaluate("() => [...document.querySelectorAll('[data-tab=\"distribuicao\"]')].find(x => x.offsetParent !== null).click()")
        page.wait_for_timeout(2000)
        print('Distribuição — Total de demandas mostrado:', page.inner_text('#distKpis p.text-2xl'))
        page.evaluate("() => [...document.querySelectorAll('[data-tab=\"estatisticas\"]')].find(x => x.offsetParent !== null).click()")
        page.wait_for_timeout(3000)
        print('Estatísticas — início do painel:', page.inner_text('#view-estatisticas')[:400].replace('\n', ' | '))
        print('localStorage (estado):', page.evaluate("() => (localStorage.getItem('dfp_campo_estado_v2') || '').length"), 'caracteres;',
              'demandas gravadas:', page.evaluate("() => (JSON.parse(localStorage.getItem('dfp_campo_estado_v2') || '{}').demandas || []).length"))
        print('avisos:', page.evaluate("() => [...document.querySelectorAll('#toastContainer > div')].map(t => t.textContent.trim())"))
        page.screenshot(path=os.path.join(h.AUD, 'capturas', 'teto5000_distribuicao.png'))
        b.close()
finally:
    h.descer(procs)
