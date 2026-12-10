#!/usr/bin/env python3
"""DESEMPENHO (linha de base). Método: Chromium 158 sem interface, CDP Emulation.setCPUThrottlingRate=4 e rede "4G lenta" do
Lighthouse (latência 562,5 ms por requisição, 1.474,56 kbit/s de descida, 675 kbit/s de subida); 3 repetições, mediana.
Máquina COMPARTILHADA com outras equipes (4 vCPU): os tempos absolutos têm ruído; as proporções e contagens são estáveis.
Partes:
  carga   — tela de entrada a frio (sem cache, sem SW) e a quente (SW instalado + cache HTTP): FCP, tela útil, DCL, load, bytes, tarefas longas, tempo de script
  login   — do toque em "Entrar" à lista pronta (fiscal e admin) com N demandas no banco; chamadas ao servidor (série × paralelo)
  volume  — admin com N demandas: troca de aba, busca (por tecla), abrir ficha, estatísticas; duração de saveState; tamanho no localStorage
  memoria — 5 min navegando entre abas (heap JS e nós DOM a cada 30 s)
  emissao — gerar o PDF de um termo (sem rede) com CPU 4x: tempo até o PDF na tela e tarefas longas
Uso: python3 perf.py carga | login | volume | memoria | emissao"""
import json
import os
import statistics
import subprocess
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'harness'))
import h  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

REDE = {'offline': False, 'latency': 562.5, 'downloadThroughput': 1474.56 * 1024 / 8, 'uploadThroughput': 675 * 1024 / 8}
SRV_PORTA = 8864
INIT = r"""
window.__perf = { longtasks: [], eventos: [] };
try { new PerformanceObserver((l) => l.getEntries().forEach((e) => window.__perf.longtasks.push([Math.round(e.startTime), Math.round(e.duration)]))).observe({ type: 'longtask', buffered: true }); } catch (e) {}
try { new PerformanceObserver((l) => l.getEntries().forEach((e) => window.__perf.eventos.push([e.name, Math.round(e.startTime), Math.round(e.duration), Math.round(e.processingStart - e.startTime), Math.round(e.processingEnd - e.processingStart)]))).observe({ type: 'event', durationThreshold: 16, buffered: true }); } catch (e) {}
document.addEventListener('DOMContentLoaded', () => {
  const alvo = document.getElementById('loginScreen');
  const marca = () => { if (alvo && !alvo.classList.contains('hidden') && !window.__perf.telaLogin) window.__perf.telaLogin = Math.round(performance.now()); };
  if (alvo) { new MutationObserver(marca).observe(alvo, { attributes: true }); marca(); }
});
"""


def med(xs):
    xs = [x for x in xs if x is not None]
    return round(statistics.median(xs), 1) if xs else None


def cdp_throttle(ctx, page, cpu=4, rede=True):
    c = ctx.new_cdp_session(page)
    c.send('Performance.enable')
    c.send('Network.enable')
    if rede:
        c.send('Network.emulateNetworkConditions', REDE)
    c.send('Emulation.setCPUThrottlingRate', {'rate': cpu})
    return c


def metricas_cdp(c):
    return {m['name']: m['value'] for m in c.send('Performance.getMetrics')['metrics']}


def coletar_carga(page, c, t_nav):
    nav = page.evaluate("""() => { const n = performance.getEntriesByType('navigation')[0]; const p = performance.getEntriesByType('paint');
      const fcp = (p.find(x => x.name === 'first-contentful-paint') || {}).startTime;
      const rs = performance.getEntriesByType('resource');
      const porTipo = {}; let transf = 0, corpo = 0;
      for (const r of rs) { const k = r.initiatorType; porTipo[k] = porTipo[k] || [0, 0]; porTipo[k][0]++; porTipo[k][1] += r.transferSize; transf += r.transferSize; corpo += r.decodedBodySize; }
      return { ttfb: n.responseStart, dcl: n.domContentLoadedEventEnd, load: n.loadEventEnd, fcp, html_transf: n.transferSize, recursos: rs.length,
               transferidos: transf + n.transferSize, decodificados: corpo + n.decodedBodySize, por_tipo: porTipo,
               telaLogin: window.__perf.telaLogin, longtasks: window.__perf.longtasks.length, longtasks_ms: window.__perf.longtasks.reduce((a, x) => a + x[1], 0),
               maior_longtask: Math.max(0, ...window.__perf.longtasks.map(x => x[1])), scripts: rs.filter(r => r.initiatorType === 'script').map(r => [r.name.split('/').pop(), Math.round(r.duration), r.transferSize]) }; }""")
    m = metricas_cdp(c)
    nav.update({'script_s': round(m.get('ScriptDuration', 0), 2), 'tarefa_s': round(m.get('TaskDuration', 0), 2), 'layout_s': round(m.get('LayoutDuration', 0), 2),
                'heap_mb': round(m.get('JSHeapUsedSize', 0) / 1e6, 1), 'nos_dom': m.get('Nodes')})
    return nav


def carga(pw):
    """a frio (contexto novo, sem SW, sem cache) × a quente (SW instalado e caches cheios)"""
    out = {'frio': [], 'quente_sw': [], 'quente_http': []}
    b = h.navegador(pw)
    url = f'http://127.0.0.1:{SRV_PORTA}/index.html'
    for i in range(3):
        # a frio
        ctx = b.new_context(service_workers='block', viewport={'width': 412, 'height': 915}, is_mobile=True, has_touch=True)
        ctx.add_init_script(INIT)
        ctx.route(lambda u: not u.startswith('http://127.0.0.1'), lambda r: r.fulfill(status=200, body=''))
        page = ctx.new_page()
        c = cdp_throttle(ctx, page)
        c.send('Network.setCacheDisabled', {'cacheDisabled': True})
        t0 = time.time()
        page.goto(url, wait_until='load', timeout=120000)
        page.wait_for_selector('#loginScreen:not(.hidden)', timeout=120000)
        page.wait_for_timeout(1500)
        out['frio'].append(coletar_carga(page, c, t0))
        # a quente só com cache HTTP (revalidação 304)
        c.send('Network.setCacheDisabled', {'cacheDisabled': False})
        page.goto(url, wait_until='load', timeout=120000)   # 1ª carga com cache ligado (enche o cache HTTP)
        page.wait_for_timeout(1500)
        page.goto('about:blank')
        page.goto(url, wait_until='load', timeout=120000)
        page.wait_for_selector('#loginScreen:not(.hidden)', timeout=120000)
        page.wait_for_timeout(1500)
        out['quente_http'].append(coletar_carga(page, c, 0))
        ctx.close()
        # a quente com service worker (2ª visita do app instalado)
        ctx = b.new_context(service_workers='allow', viewport={'width': 412, 'height': 915}, is_mobile=True, has_touch=True)
        ctx.add_init_script(INIT)
        page = ctx.new_page()
        page.goto(url, wait_until='load')
        page.wait_for_function("() => navigator.serviceWorker && navigator.serviceWorker.controller", timeout=30000) if False else page.wait_for_timeout(4000)
        page.reload()
        page.wait_for_timeout(2500)
        c = cdp_throttle(ctx, page)
        page.goto('about:blank')
        page.goto(url, wait_until='load', timeout=120000)
        page.wait_for_selector('#loginScreen:not(.hidden)', timeout=120000)
        page.wait_for_timeout(1500)
        r = coletar_carga(page, c, 0)
        r['controlado_pelo_sw'] = page.evaluate('!!navigator.serviceWorker.controller')
        out['quente_sw'].append(r)
        ctx.close()
    b.close()
    resumo = {}
    for k, v in out.items():
        resumo[k] = {m: med([x.get(m) for x in v]) for m in ('ttfb', 'fcp', 'telaLogin', 'dcl', 'load', 'transferidos', 'decodificados', 'recursos',
                                                           'longtasks', 'longtasks_ms', 'maior_longtask', 'script_s', 'tarefa_s', 'layout_s', 'heap_mb', 'nos_dom')}
        resumo[k]['amostras_telaLogin'] = [x.get('telaLogin') for x in v]
    resumo['scripts_frio'] = out['frio'][0]['scripts']
    resumo['por_tipo_frio'] = out['frio'][0]['por_tipo']
    resumo['controlado_pelo_sw'] = [x.get('controlado_pelo_sw') for x in out['quente_sw']]
    return resumo


def login(pw, n):
    """toque em Entrar → lista pronta; chamadas ao servidor; com N demandas (fiscal: metade; admin: todas)"""
    res = {}
    b = h.navegador(pw)
    for quem, uid in (('fiscal', 'u_fiscal'), ('admin', 'u_admin')):
        amostras = []
        for i in range(3):
            ctx = h.contexto(b)
            ctx.add_init_script(INIT)
            page = ctx.new_page()
            page.on('dialog', lambda d: d.accept())
            reqs = []
            page.on('request', lambda r: reqs.append([r.url, time.time(), None, r.post_data or '']) if f':{h.BR}/' in r.url else None)

            def fim(r):
                for x in reqs:
                    if x[0] == r.url and x[2] is None:
                        x[2] = time.time()
                        break
            page.on('requestfinished', fim)
            page.on('requestfailed', fim)
            page.goto(h.URL)
            page.wait_for_selector('#loginScreen:not(.hidden)')
            c = cdp_throttle(ctx, page)
            page.fill('#loginEmailInput', h.email(uid))
            page.fill('#loginSenhaInput', h.SENHA[h.email(uid)])
            reqs.clear()
            t0 = time.time()
            page.click('#formTelaLogin button[type=submit]')
            page.wait_for_selector('#loginScreen', state='hidden', timeout=120000)
            t_entrou = time.time() - t0
            # "pronto" = lista desenhada E sincronização inicial terminada (sem requisição pendente por 3 s)
            ultimo = time.time()
            while time.time() - ultimo < 3 and time.time() - t0 < 180:
                page.wait_for_timeout(250)
                if any(x[2] is None for x in reqs) or (reqs and max(x[2] or 0 for x in reqs) > ultimo):
                    ultimo = max([time.time() if x[2] is None else x[2] for x in reqs] + [ultimo])
            t_sync = max([x[2] or 0 for x in reqs] + [t0]) - t0
            ls = page.evaluate("() => ({ estado: (localStorage.getItem('dfp_campo_estado_v2') || '').length, total: Object.keys(localStorage).reduce((a, k) => a + k.length + (localStorage.getItem(k) || '').length, 0) })")
            # concorrência máxima
            ev = sorted([(x[1], 1) for x in reqs] + [(x[2] or x[1], -1) for x in reqs])
            cur = mx = 0
            for _, d in ev:
                cur += d
                mx = max(mx, cur)
            nomes = []
            for x in reqs:
                k = x[0].split(f':{h.BR}')[1]
                if k == '/table':
                    try:
                        q = json.loads(x[3])['q']
                        k = f"/table {q['table']} {q.get('op')}" + (f" range={q.get('range')}" if q.get('range') else '')
                    except Exception:
                        pass
                nomes.append(k)
            amostras.append({'ate_sair_do_login_s': round(t_entrou, 2), 'ate_sincronizar_s': round(t_sync, 2), 'requisicoes': len(reqs), 'concorrencia_max': mx,
                             'bytes_estado_localStorage': ls['estado'], 'toasts': page.evaluate("() => [...document.querySelectorAll('#toastContainer > div')].map(t => t.textContent.trim())"),
                             'longtasks': len(page.evaluate('window.__perf.longtasks')), 'longtasks_ms': sum(x[1] for x in page.evaluate('window.__perf.longtasks')),
                             'maior_longtask': max([0] + [x[1] for x in page.evaluate('window.__perf.longtasks')]), 'chamadas': nomes})
            ctx.close()
        res[quem] = {'mediana_sair_login_s': med([a['ate_sair_do_login_s'] for a in amostras]), 'mediana_sincronizado_s': med([a['ate_sincronizar_s'] for a in amostras]),
                     'amostras': amostras}
    b.close()
    return res


def volume(pw, n):
    b = h.navegador(pw)
    ctx = h.contexto(b)
    ctx.add_init_script(INIT)
    page = ctx.new_page()
    erros = []
    h.espiar(page, erros)
    page.on('dialog', lambda d: d.accept())
    h.entrar(page, h.email('u_admin'))
    page.wait_for_timeout(8000)
    c = cdp_throttle(ctx, page, rede=False)
    out = {'n': n}

    def interacao(rotulo, acao, espera=1500):
        page.evaluate('window.__perf.eventos = []; window.__perf.longtasks = []')
        t0 = time.time()
        acao()
        page.wait_for_timeout(espera)
        evs = page.evaluate('window.__perf.eventos')
        lts = page.evaluate('window.__perf.longtasks')
        dur = max([e[2] for e in evs if e[0] in ('click', 'pointerup', 'keydown', 'keyup', 'input', 'change', 'pointerdown')] + [0])
        out[rotulo] = {'maior_evento_ms': dur, 'longtasks': len(lts), 'longtasks_ms': sum(x[1] for x in lts), 'maior_longtask': max([0] + [x[1] for x in lts])}
        print(f'  {rotulo:32s} {out[rotulo]}', flush=True)

    aba = lambda t: lambda: page.evaluate(f"() => [...document.querySelectorAll('[data-tab=\"{t}\"]')].find(x => x.offsetParent !== null).click()")  # noqa: E731
    for rep in range(3):
        for t in ('distribuicao', 'repositorio', 'contribuintes', 'estatisticas', 'documentos', 'distribuicao'):
            interacao(f'aba_{t}_{rep}', aba(t), 2500 if t == 'estatisticas' else 1500)
    page.evaluate("() => [...document.querySelectorAll('[data-tab=\"repositorio\"]')].find(x => x.offsetParent !== null).click()")
    page.wait_for_timeout(1500)
    page.click('#repoSearch')
    for rep in range(3):
        interacao(f'busca_tecla_{rep}', lambda: page.keyboard.type('Fic', delay=120), 1500)
        page.fill('#repoSearch', '')
        page.dispatch_event('#repoSearch', 'input')
        page.wait_for_timeout(800)
    # abrir uma ficha pelo repositório
    for rep in range(3):
        interacao(f'abrir_detalhe_{rep}', lambda: page.evaluate("() => { const b = document.querySelector('#repoLista [data-open-repo], #repositorioLista button, [data-repo-id], [data-open-ficha]'); if (b) b.click(); }"), 1500)
        page.keyboard.press('Escape')
        page.evaluate("() => document.getElementById('btnFecharModal') && document.getElementById('btnFecharModal').click()")
    # saveState (JSON.stringify do estado inteiro + localStorage) medido por dentro, sem alterar o app: mesma operação
    out['saveState_simulado_ms'] = page.evaluate("""() => { const raw = localStorage.getItem('dfp_campo_estado_v2') || ''; const t0 = performance.now();
       const o = JSON.parse(raw); const t1 = performance.now(); const s = JSON.stringify(o); const t2 = performance.now();
       try { localStorage.setItem('dfp_campo_estado_v2', s); } catch (e) {} const t3 = performance.now();
       return { tamanho: raw.length, parse_ms: Math.round(t1 - t0), stringify_ms: Math.round(t2 - t1), setItem_ms: Math.round(t3 - t2) }; }""")
    out['demandas_no_aparelho'] = page.evaluate("() => (JSON.parse(localStorage.getItem('dfp_campo_estado_v2') || '{}').demandas || []).length")
    out['nos_dom'] = metricas_cdp(c).get('Nodes')
    out['erros_js'] = erros
    page.screenshot(path=os.path.join(h.AUD, 'capturas', f'perf_volume_{n}.png'))
    b.close()
    return out


def memoria(pw, minutos=5):
    b = h.navegador(pw)
    ctx = h.contexto(b)
    page = ctx.new_page()
    page.on('dialog', lambda d: d.accept())
    h.entrar(page, h.email('u_admin'))
    page.wait_for_timeout(6000)
    c = ctx.new_cdp_session(page)
    c.send('Performance.enable')
    abas = ['distribuicao', 'repositorio', 'estatisticas', 'contribuintes', 'documentos', 'legislacao', 'equipe']
    amostras = []
    t0 = time.time()
    i = 0
    prox = 0
    while time.time() - t0 < minutos * 60:
        t = abas[i % len(abas)]
        page.evaluate(f"() => {{ const e = [...document.querySelectorAll('[data-tab=\"{t}\"]')].find(x => x.offsetParent !== null); if (e) e.click(); }}")
        page.wait_for_timeout(700)
        i += 1
        if time.time() - t0 >= prox:
            c.send('HeapProfiler.enable')
            c.send('HeapProfiler.collectGarbage')
            m = metricas_cdp(c)
            dc = c.send('Memory.getDOMCounters')
            amostras.append({'s': round(time.time() - t0), 'trocas': i, 'heap_mb': round(m['JSHeapUsedSize'] / 1e6, 2), 'nos': dc['nodes'], 'listeners': dc['jsEventListeners'], 'docs': dc['documents']})
            print('  ', amostras[-1], flush=True)
            prox += 30
    b.close()
    return amostras


def emissao(pw):
    b = h.navegador(pw)
    res = []
    for rep in range(3):
        ctx = h.contexto(b)
        ctx.add_init_script(INIT)
        page = ctx.new_page()
        page.on('dialog', lambda d: d.accept())
        h.entrar(page, h.email('u_fiscal'))
        page.click('#btnNovaOficio')
        page.wait_for_selector('#view-ficha:not(.hidden)')
        page.fill('#fvRazaoSocial', f'Desempenho Emissao {rep} Ltda')
        page.fill('#fvEndereco', 'Rua Fictícia, 1')
        page.fill('#fvCnpj', '11.222.333/0001-81')
        page.click('#btnSalvarRascunho')
        page.wait_for_timeout(1000)
        ctx.set_offline(True)
        page.click('#btnEmitirDocFicha')
        page.wait_for_selector('#modalEmitirDoc:not(.hidden)')
        page.select_option('#edTipo', 'TERMO DE ORIENTAÇÃO')
        page.dispatch_event('#edTipo', 'change')
        page.fill('#edTextoInformativo', 'Orientado a retirar as mesas do passeio público até o fim da semana.')
        c = cdp_throttle(ctx, page, rede=False)
        page.evaluate('window.__perf.longtasks = []; window.__perf.eventos = []')
        t0 = time.time()
        page.click('#btnEdGerarPdf')
        page.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=120000)
        t_tela = time.time() - t0
        page.wait_for_selector('#verPdfPaginas canvas, #verPdfPaginas [data-ver-pdf-aviso]', timeout=120000)
        t_desenho = time.time() - t0
        lts = page.evaluate('window.__perf.longtasks')
        res.append({'ate_visualizador_s': round(t_tela, 2), 'ate_pagina_desenhada_s': round(t_desenho, 2), 'longtasks': len(lts), 'maior_longtask_ms': max([0] + [x[1] for x in lts]),
                    'soma_longtasks_ms': sum(x[1] for x in lts)})
        print('  ', res[-1], flush=True)
        ctx.close()
    b.close()
    return {'amostras': res, 'mediana_visualizador_s': med([r['ate_visualizador_s'] for r in res]), 'mediana_desenhada_s': med([r['ate_pagina_desenhada_s'] for r in res]),
            'mediana_maior_longtask_ms': med([r['maior_longtask_ms'] for r in res])}


if __name__ == '__main__':
    parte = sys.argv[1]
    n = int(sys.argv[2]) if len(sys.argv) > 2 else 0
    print(f'== perf {parte} n={n} ({time.strftime("%H:%M:%S")}; carga da máquina: {open("/proc/loadavg").read().strip()})', flush=True)
    srv = None
    procs = []
    try:
        if parte == 'carga':
            h.montar_copia()
            srv = subprocess.Popen([sys.executable, os.path.join(h.HARN, 'srv.py'), str(SRV_PORTA), h.APPC], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            time.sleep(0.8)
        else:
            h.preparar_banco()
            if n:
                print('semeadas:', h.semear_demandas(n), flush=True)
            procs = h.subir()
        with sync_playwright() as pw:
            r = {'carga': lambda: carga(pw), 'login': lambda: login(pw, n), 'volume': lambda: volume(pw, n), 'memoria': lambda: memoria(pw),
                 'emissao': lambda: emissao(pw)}[parte]()
        arq = os.path.join(h.AUD, 'logs', f'perf_{parte}{"_" + str(n) if n else ""}.json')
        json.dump(r, open(arq, 'w'), ensure_ascii=False, indent=1, default=str)
        print(json.dumps(r, ensure_ascii=False, default=str)[:3000])
    finally:
        if srv:
            srv.terminate()
        h.descer(procs)
