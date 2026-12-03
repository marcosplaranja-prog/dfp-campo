#!/usr/bin/env python3
"""Reproduções de CONFIABILIDADE / PROVA DE ERROS (auditoria Fase 0). Cada cenário monta um banco novo, sobe a ponte e o app (cópia)
e imprime o que foi OBSERVADO. Uso: python3 conf.py <cenário> [...]   (sem argumento = todos)
Saída: ../logs/conf_<cenário>.log (o runner redireciona)."""
import json
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'harness'))
import h  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

CNPJ_OK = '11.222.333/0001-81'
CNPJ_RUIM = '11.222.333/0001-80'


def log(*a):
    print(*a, flush=True)


def estado(page):
    return json.loads(page.evaluate("localStorage.getItem('dfp_campo_estado_v2') || 'null'") or 'null')


def fila_docs(page):
    return page.evaluate("() => window.__DFP_FILA__.listAll().then(l => l.map(i => ({status: i.status, owner: i.owner_id, label: i.label, tentativas: i.tentativas, erro: i.last_error})))")


def talao(page, uid='u_fiscal', tipo='TERMO DE ORIENTAÇÃO'):
    t = json.loads(page.evaluate(f"localStorage.getItem('dfp_talao_v2_{uid}') || '{{}}'"))
    return [n['numero'] for n in t.get(tipo, [])]


def toasts(page):
    return page.evaluate("() => [...document.querySelectorAll('#toastContainer > div')].map(t => t.textContent.trim())")


def nova_ficha(page, razao, cnpj='', end='Rua Fictícia das Acácias, 100'):
    page.click('#btnNovaOficio')
    page.wait_for_selector('#view-ficha:not(.hidden)')
    page.fill('#fvRazaoSocial', razao)
    page.fill('#fvEndereco', end)
    if cnpj:
        page.fill('#fvCnpj', cnpj)
    page.fill('#fvIrregularidades', 'Mesas no passeio sem autorização')
    page.click('#btnSalvarRascunho')
    page.wait_for_timeout(900)


def abrir_termo(page, cnpj=None, texto='Orientado a retirar as mesas do passeio público até o fim da semana.'):
    page.click('#btnEmitirDocFicha')
    page.wait_for_selector('#modalEmitirDoc:not(.hidden)')
    page.select_option('#edTipo', 'TERMO DE ORIENTAÇÃO')
    page.dispatch_event('#edTipo', 'change')
    if cnpj is not None:
        page.fill('#edCnpj', cnpj)
    page.fill('#edTextoInformativo', texto)


def preparar(p, largura=412, altura=915, **kw):
    b = h.navegador(p)
    ctx = h.contexto(b, largura, altura, **kw)
    page = ctx.new_page()
    erros = []
    h.espiar(page, erros)
    page.on('dialog', lambda d: d.accept())
    return b, ctx, page, erros


# ---------------------------------------------------------------------------------------------------------------
def c_vazamento(p):
    """Fiscal de Niterói deixa ficha pendente (offline) e sai; coordenador de OUTRO município entra no mesmo aparelho."""
    b, ctx, page, erros = preparar(p)
    h.entrar(page, h.email('u_fiscal'))
    ctx.set_offline(True)
    nova_ficha(page, 'Padaria Sigilosa Ficticia Ltda', CNPJ_OK)
    st = estado(page)
    pend = json.loads(page.evaluate("localStorage.getItem('dfp_campo_offline_queue_v1') || '[]'"))
    log('[1] fiscal niteroi offline criou ficha; fila de fichas =', pend)
    h.sair(page)   # confirma "há registros não sincronizados... sair mesmo assim?"
    st = estado(page)
    log('[2] após logout, localStorage (sem cifra) ainda tem:', [(d['razaoSocial'], d.get('cnpj'), d['fiscalId']) for d in st['demandas']])
    ctx.set_offline(False)
    h.entrar(page, h.email('u_t2_coord'))
    page.wait_for_timeout(2500)
    st = estado(page)
    log('[3] coord de cidade-teste-sp logado; demandas no aparelho:', [(d['razaoSocial'], d['fiscalId']) for d in st['demandas']])
    page.evaluate("() => document.querySelector('[data-tab=\"distribuicao\"], #nav-distribuicao') && document.querySelector('[data-tab=\"distribuicao\"], #nav-distribuicao').click()")
    page.wait_for_timeout(800)
    visivel = page.evaluate("() => document.body.innerText.includes('Padaria Sigilosa')")
    log('[4] a ficha do fiscal de Niterói aparece na tela do coordenador de outro município?', visivel)
    page.screenshot(path=os.path.join(h.AUD, 'capturas', 'conf_vazamento_coord_outro_municipio.png'), full_page=False)
    page.evaluate("window.dispatchEvent(new Event('online'))")
    page.wait_for_timeout(3000)
    r = h.sql("select coalesce(string_agg(tenant_id || '|' || fiscal_id || '|' || razao_social || '|' || coalesce(payload->>'atualizadoPor',''), ';'), '(nenhuma)') from dfp_demandas where razao_social like 'Padaria Sigilosa%'")
    log('[5] no servidor (tenant|fiscal_id|razao):', r)
    r2 = h.sql("select coalesce(string_agg(a.tenant_id || '|' || a.acao || '|' || a.servidor_id, ';'), '-') from dfp_auditoria a where a.entidade_id in (select id from dfp_demandas where razao_social like 'Padaria Sigilosa%')") if h.sql("select to_regclass('public.dfp_auditoria') is not null") == 't' else '-'
    log('[6] auditoria:', r2)
    log('erros JS:', erros)
    b.close()


def c_mesmo_municipio(p):
    """Mesmo aparelho, mesmo município: fiscal A deixa ficha pendente, fiscal B entra; depois a coordenadora entra."""
    b, ctx, page, erros = preparar(p)
    h.entrar(page, h.email('u_fiscal'))
    ctx.set_offline(True)
    nova_ficha(page, 'Bar Pendente Ficticio Ltda', CNPJ_OK)
    h.sair(page)
    ctx.set_offline(False)
    h.entrar(page, h.email('u_fiscal2'))
    page.wait_for_timeout(2000)
    st = estado(page)
    log('[1] fiscal B no aparelho: demandas guardadas =', [(d['razaoSocial'], d['fiscalId']) for d in st['demandas']])
    log('[1b] servidor tem a ficha de A?', h.sql("select count(*) from dfp_demandas where razao_social like 'Bar Pendente%'"))
    h.sair(page)
    h.entrar(page, h.email('u_coord'))
    page.wait_for_timeout(2500)
    log('[2] coordenadora entrou; servidor (fiscal_id|atualizado_por):',
        h.sql("select coalesce(string_agg(fiscal_id || '|' || coalesce(atualizado_por,'?'), ';'), '(nenhuma)') from dfp_demandas where razao_social like 'Bar Pendente%'"))
    log('erros JS:', erros)
    b.close()


def c_liefi(p):
    """Sinal fraco: navigator.onLine = true, mas o servidor não responde (requisições falham)."""
    b, ctx, page, erros = preparar(p)
    h.entrar(page, h.email('u_fiscal'))
    nova_ficha(page, 'Loja Sinal Fraco Ltda', CNPJ_OK)
    log('[0] perfil offline gravado?', bool(page.evaluate("localStorage.getItem('dfp_campo_perfil_offline_v2')")))
    ctx.route(f'http://127.0.0.1:{h.BR}/**', lambda r: r.abort('connectionfailed'))
    t0 = time.time()
    page.reload()
    page.wait_for_timeout(4000)
    log('[1] reabrir o app com sessão salva e rede falhando: tela de login visível?', page.is_visible('#loginScreen'),
        '| mensagem:', page.inner_text('#loginErrorMsg') if page.is_visible('#loginErrorMsg') else '-', f'({time.time()-t0:.1f}s)')
    log('[1b] sessão local apagada (signOut)?', page.evaluate("Object.keys(localStorage).filter(k => /auth|sb-/.test(k))"))
    page.screenshot(path=os.path.join(h.AUD, 'capturas', 'conf_liefi_login.png'))
    page.fill('#loginEmailInput', h.email('u_fiscal'))
    page.fill('#loginSenhaInput', h.SENHA[h.email('u_fiscal')])
    page.click('#formTelaLogin button[type=submit]')
    page.wait_for_timeout(2500)
    log('[2] login com a senha certa (perfil offline válido) e rede falhando: entrou?', not page.is_visible('#loginScreen'),
        '| mensagem:', page.inner_text('#loginErrorMsg') if page.is_visible('#loginErrorMsg') else '-')
    ctx.set_offline(True)
    page.click('#formTelaLogin button[type=submit]')
    page.wait_for_timeout(2500)
    log('[3] o mesmo login com o aparelho em modo avião: entrou?', not page.is_visible('#loginScreen'))
    log('erros JS:', erros)
    b.close()


def c_pendurado(p):
    """Servidor aceita a conexão e não responde (sinal fraco): emissão online fica presa."""
    b, ctx, page, erros = preparar(p)
    h.entrar(page, h.email('u_fiscal'))
    nova_ficha(page, 'Quiosque Pendurado Ltda', CNPJ_OK)
    abrir_termo(page, CNPJ_OK)
    presos = []
    ctx.route(f'http://127.0.0.1:{h.BR}/rpc/dfp_emitir_documento', lambda r: presos.append(r))   # nunca responde
    antes = len(talao(page))
    page.click('#btnEdGerarPdf')
    t0 = time.time()
    estados = []
    for s in (5, 15, 30, 60):
        page.wait_for_timeout(max(0, (s - (time.time() - t0)) * 1000))
        estados.append((s, page.is_visible('#modalVerPdf'), page.eval_on_selector('#btnEdGerarPdf', 'e => e.disabled'),
                        page.inner_text('#edStatusBadge')[:50]))
    log('[1] (segundos, PDF aberto na tela?, botão Emitir desabilitado?, selo) =', estados)
    log('[2] item na fila segura?', fila_docs(page), '| talão antes/depois:', antes, len(talao(page)))
    page.screenshot(path=os.path.join(h.AUD, 'capturas', 'conf_emissao_pendurada_60s.png'))
    log('erros JS:', erros)
    b.close()


def c_cnpj_invalido(p):
    """CNPJ com dígito errado na emissão: o aparelho não confere; o servidor recusa."""
    b, ctx, page, erros = preparar(p)
    h.entrar(page, h.email('u_fiscal'))
    nova_ficha(page, 'Mercearia Digito Errado Ltda', CNPJ_RUIM)
    log('[0] na ficha o CNPJ errado só gera aviso (toast):', [t for t in toasts(page) if 'CNPJ' in t])
    # online
    abrir_termo(page, CNPJ_RUIM)
    t_antes = talao(page)
    page.click('#btnEdGerarPdf')
    page.wait_for_timeout(4000)
    log('[1] ONLINE: selo =', page.inner_text('#edStatusBadge'), '| PDF com número oficial aberto na tela?', page.is_visible('#modalVerPdf'))
    log('    toasts =', toasts(page))
    log('    número consumido do talão:', [n for n in t_antes if n not in talao(page)], '| no banco:', h.sql("select count(*) from dfp_documentos where razao_social like 'Mercearia Digito%'"))
    page.screenshot(path=os.path.join(h.AUD, 'capturas', 'conf_cnpj_invalido_online.png'))
    if page.is_visible('#modalVerPdf'):
        page.click('#btnVerPdfFechar')
    page.click('#btnFecharEmitirDoc')
    # offline
    ctx.set_offline(True)
    abrir_termo(page, CNPJ_RUIM)
    page.click('#btnEdGerarPdf')
    page.wait_for_timeout(3000)
    log('[2] OFFLINE: selo =', page.inner_text('#edStatusBadge'), '| PDF aberto (para entregar ao contribuinte)?', page.is_visible('#modalVerPdf'))
    if page.is_visible('#modalVerPdf'):
        page.click('#btnVerPdfFechar')
    page.click('#btnFecharEmitirDoc')
    ctx.set_offline(False)
    page.evaluate("window.dispatchEvent(new Event('online'))")
    page.wait_for_timeout(4000)
    log('[3] ao voltar a rede: fila =', fila_docs(page))
    page.evaluate("() => document.getElementById('syncStatusPill').click()")
    page.wait_for_timeout(500)
    log('[4] ações oferecidas na fila:', page.eval_on_selector_all('#syncQueueList button', 'bs => bs.map(b => b.textContent.trim())'))
    page.screenshot(path=os.path.join(h.AUD, 'capturas', 'conf_cnpj_invalido_fila.png'))
    log('erros JS:', erros)
    b.close()


def c_contrato(p):
    """Talão offline + município com contrato suspenso por um dia: documento vira 'recusado' para sempre."""
    b, ctx, page, erros = preparar(p)
    h.entrar(page, h.email('u_fiscal'))
    nova_ficha(page, 'Lanchonete Contrato Ltda', CNPJ_OK)
    ctx.set_offline(True)
    abrir_termo(page, CNPJ_OK)
    page.click('#btnEdGerarPdf')
    page.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=15000)
    numero = page.input_value('#edNumero')
    page.click('#btnVerPdfFechar')
    page.click('#btnFecharEmitirDoc')
    log('[1] offline: emitido', numero, '| fila =', fila_docs(page))
    h.sql("update tenants set status = 'suspended' where slug = 'niteroi-rj'")
    ctx.set_offline(False)
    page.evaluate("window.dispatchEvent(new Event('online'))")
    page.wait_for_timeout(4000)
    log('[2] contrato suspenso, rede volta: fila =', fila_docs(page))
    h.sql("update tenants set status = 'active' where slug = 'niteroi-rj'")
    page.evaluate("() => window.__DFP_FILA__.processQueue()")
    page.wait_for_timeout(3000)
    page.evaluate("window.dispatchEvent(new Event('online'))")
    page.wait_for_timeout(3000)
    log('[3] contrato reativado + "forçar sincronização": fila =', fila_docs(page),
        '| no banco:', h.sql(f"select count(*) from dfp_documentos where numero_doc = '{numero}'"))
    page.evaluate("() => document.getElementById('syncStatusPill').click()")
    page.wait_for_timeout(500)
    log('[4] ações oferecidas:', page.eval_on_selector_all('#syncQueueList button', 'bs => bs.map(b => b.textContent.trim())'))
    log('[5] consulta do aparelho (DocsLocais) ainda lista o documento?',
        page.evaluate(f"() => document.body.innerText.includes('{numero}')"))
    log('erros JS:', erros)
    b.close()


def c_ficha_grande(p):
    """Texto gigante colado na ficha (> 600 KB): servidor recusa (54000) e a ficha fica presa, com aviso a cada sincronização."""
    b, ctx, page, erros = preparar(p)
    h.entrar(page, h.email('u_fiscal'))
    nova_ficha(page, 'Feira Texto Gigante Ltda', CNPJ_OK)
    t0 = time.time()
    page.evaluate("() => { const t = document.getElementById('fvIrregularidades'); t.value = 'Irregularidade repetida. '.repeat(28000); t.dispatchEvent(new Event('input', {bubbles: true})); }")
    page.wait_for_timeout(3000)
    log('[1] colado texto de', 25 * 28000, 'caracteres; maxlength do campo =', page.eval_on_selector('#fvIrregularidades', 'e => e.maxLength'))
    log('    toasts:', toasts(page))
    for i in range(3):
        page.evaluate("window.dispatchEvent(new Event('online'))")
        page.wait_for_timeout(2500)
        log(f'    ciclo de sincronização {i+1}: toasts =', [t for t in toasts(page) if 'sincroniz' in t.lower() or 'KB' in t])
    log('[2] fila de fichas:', page.evaluate("localStorage.getItem('dfp_campo_offline_queue_v1')"),
        '| no banco:', h.sql("select count(*) from dfp_demandas where razao_social like 'Feira Texto%' and length(payload->>'irregularidades') > 1000"))
    page.evaluate("() => document.getElementById('syncStatusPill').click()")
    page.wait_for_timeout(500)
    log('[3] painel da fila:', page.inner_text('#syncQueueList')[:300].replace('\n', ' | '), '| botões:', page.eval_on_selector_all('#syncQueueList button', 'bs => bs.map(b => b.textContent.trim())'))
    log('erros JS:', erros)
    b.close()


def c_duas_abas(p):
    """Duas abas do app no mesmo aparelho, sem sinal: o estado de uma apaga a ficha da outra."""
    b, ctx, page, erros = preparar(p)
    h.entrar(page, h.email('u_fiscal'))
    page2 = ctx.new_page()
    page2.on('dialog', lambda d: d.accept())
    page2.goto(h.URL)
    page2.wait_for_timeout(2500)
    ctx.set_offline(True)
    log('[0] aba 2 aberta (modo campo offline)?', not page2.is_visible('#loginScreen'))
    nova_ficha(page, 'Ficha Da Aba Um Ltda', CNPJ_OK)
    log('[1] aba 1 criou a ficha; no armazenamento:', [d['razaoSocial'] for d in estado(page)['demandas']])
    nova_ficha(page2, 'Ficha Da Aba Dois Ltda', CNPJ_OK)
    log('[2] aba 2 criou outra ficha; no armazenamento:', [d['razaoSocial'] for d in estado(page)['demandas']],
        '| fila:', page.evaluate("localStorage.getItem('dfp_campo_offline_queue_v1')"))
    page.close(); page2.close()
    ctx.set_offline(False)
    ctx.route(f'http://127.0.0.1:{h.BR}/**', lambda r: r.abort('internetdisconnected'))   # reabre "sem sinal" (o servidor não responde)
    page3 = ctx.new_page()
    page3.on('dialog', lambda d: d.accept())
    page3.goto(h.URL)
    page3.wait_for_timeout(3000)
    log('[3] app reaberto: fichas guardadas =', [d['razaoSocial'] for d in estado(page3)['demandas']], '| fila:', page3.evaluate("localStorage.getItem('dfp_campo_offline_queue_v1')"))
    ctx.unroute(f'http://127.0.0.1:{h.BR}/**')
    h.entrar(page3, h.email('u_fiscal'))
    page3.evaluate("window.dispatchEvent(new Event('online'))")
    page3.wait_for_timeout(4000)
    log('[4] no servidor:', h.sql("select coalesce(string_agg(razao_social, ';'), '(nenhuma)') from dfp_demandas where razao_social like 'Ficha Da Aba%'"))
    log('erros JS:', erros)
    b.close()


def c_corrida_sync(p):
    """Sincronização automática lenta (lista de demandas demora) enquanto o fiscal salva a ficha."""
    b, ctx, page, erros = preparar(p)
    h.entrar(page, h.email('u_fiscal'))
    nova_ficha(page, 'Corrida Sync Ltda', CNPJ_OK)
    page.wait_for_timeout(1500)

    # a lista de demandas é lida no servidor na hora, mas a resposta chega ao aparelho 3 s depois (rede lenta)
    page.evaluate("""() => { const f = window.fetch; window.fetch = async (u, o) => { const r = await f(u, o);
      if (o && typeof o.body === 'string' && o.body.includes('"dfp_demandas"') && o.body.includes('"op":"select"')) await new Promise(ok => setTimeout(ok, 3000));
      return r; }; }""")
    page.evaluate("window.dispatchEvent(new Event('online'))")   # sincronização 'forçada'
    page.wait_for_timeout(500)
    page.fill('#fvIrregularidades', 'Mesas no passeio e toldo irregular (editado durante a sincronização)')
    page.wait_for_timeout(1800)   # autossalvamento (1,2 s) grava no servidor
    v1 = h.sql("select versao || '|' || (payload->>'irregularidades') from dfp_demandas where razao_social = 'Corrida Sync Ltda'")
    page.wait_for_timeout(4000)   # a lista antiga chega e é mesclada
    st = [d for d in estado(page)['demandas'] if d['razaoSocial'] == 'Corrida Sync Ltda'][0]
    log('[1] servidor após o autossalvamento:', v1)
    log('[2] aparelho após a sincronização: _versao =', st.get('_versao'), '| irregularidades =', st.get('irregularidades'))
    page.fill('#fvIrregularidades', 'Mesas no passeio, toldo irregular e letreiro sem licença (2ª edição)')
    page.wait_for_timeout(2500)
    st = [d for d in estado(page)['demandas'] if d['razaoSocial'] == 'Corrida Sync Ltda'][0]
    log('[3] 2ª edição: conflito marcado?', bool(st.get('_conflito')), '| toasts:', [t for t in toasts(page) if 'outro aparelho' in t])
    log('    servidor:', h.sql("select versao || '|' || (payload->>'irregularidades') from dfp_demandas where razao_social = 'Corrida Sync Ltda'"))
    log('erros JS:', erros)
    b.close()


def c_fotos(p):
    """Fotos grandes anexadas com o aparelho lento: o autossalvamento corre antes de a compressão terminar."""
    from PIL import Image
    import random
    pasta = os.path.join(h.AUD, 'harness', 'fotos')
    os.makedirs(pasta, exist_ok=True)
    arqs = []
    for i in range(4):
        f = os.path.join(pasta, f'foto{i}.jpg')
        if not os.path.exists(f):
            im = Image.new('RGB', (4000, 3000))
            px = im.load()
            random.seed(i)
            for x in range(0, 4000, 8):
                for y in range(0, 3000, 8):
                    c = (random.randrange(256), random.randrange(256), random.randrange(256))
                    for dx in range(8):
                        px[x + dx, y] = c
            im.save(f, quality=90)
        arqs.append(f)
    b, ctx, page, erros = preparar(p)
    h.entrar(page, h.email('u_fiscal'))
    nova_ficha(page, 'Fotos Perdidas Ltda', CNPJ_OK)
    cdp = ctx.new_cdp_session(page)
    cdp.send('Emulation.setCPUThrottlingRate', {'rate': 4})
    t0 = time.time()
    page.set_input_files('#inputFotosDiligencia', arqs)
    page.wait_for_function("() => [...document.querySelectorAll('#toastContainer > div')].some(t => /comprimida/.test(t.textContent))", timeout=120000)
    t_comp = time.time() - t0
    page.wait_for_timeout(3000)
    na_tela = page.eval_on_selector_all('#listaFotosDiligencia img', 'i => i.length')
    st = [d for d in estado(page)['demandas'] if d['razaoSocial'] == 'Fotos Perdidas Ltda'][0]
    log(f'[1] 4 fotos 4000x3000 com CPU 4x: compressão {t_comp:.1f}s; na tela = {na_tela}; gravadas na ficha (localStorage) = {len(st.get("fotos") or [])}')
    log('    no servidor:', h.sql("select jsonb_array_length(coalesce(payload->'fotos','[]')) from dfp_demandas where razao_social = 'Fotos Perdidas Ltda'"))
    cdp.send('Emulation.setCPUThrottlingRate', {'rate': 1})
    page.reload()
    page.wait_for_timeout(3000)
    st = [d for d in estado(page)['demandas'] if d['razaoSocial'] == 'Fotos Perdidas Ltda'][0]
    log('[2] após fechar e reabrir o app: fotos na ficha =', len(st.get('fotos') or []))
    # remover foto não é gravado
    log('erros JS:', erros)
    b.close()


def c_remover_foto(p):
    from PIL import Image
    f = os.path.join(h.AUD, 'harness', 'fotos', 'pequena.jpg')
    os.makedirs(os.path.dirname(f), exist_ok=True)
    Image.new('RGB', (800, 600), (200, 30, 30)).save(f)
    b, ctx, page, erros = preparar(p)
    h.entrar(page, h.email('u_fiscal'))
    nova_ficha(page, 'Foto Removida Ltda', CNPJ_OK)
    page.set_input_files('#inputFotosDiligencia', [f])
    page.wait_for_timeout(3000)
    page.click('#btnSalvarRascunho')
    page.wait_for_timeout(1500)
    page.click('[data-rm-foto="0"]')
    page.wait_for_timeout(3000)
    st = [d for d in estado(page)['demandas'] if d['razaoSocial'] == 'Foto Removida Ltda'][0]
    log('[1] foto removida na tela; na ficha gravada continua:', len(st.get('fotos') or []), '| servidor:',
        h.sql("select jsonb_array_length(coalesce(payload->'fotos','[]')) from dfp_demandas where razao_social = 'Foto Removida Ltda'"))
    page.reload()
    page.wait_for_timeout(2500)
    log('erros JS:', erros)
    b.close()


def c_numero_perdido(p):
    """App fechado durante a emissão (aparelho lento): número do talão consumido sem documento."""
    b, ctx, page, erros = preparar(p)
    h.entrar(page, h.email('u_fiscal'))
    nova_ficha(page, 'Numero Perdido Ltda', CNPJ_OK)
    ctx.set_offline(True)
    abrir_termo(page, CNPJ_OK)
    antes = talao(page)
    cdp = ctx.new_cdp_session(page)
    cdp.send('Emulation.setCPUThrottlingRate', {'rate': 20})
    page.click('#btnEdGerarPdf', no_wait_after=True)
    for _ in range(400):
        if len(talao(page)) < len(antes):
            break
        time.sleep(0.005)
    page.close(run_before_unload=False)
    ctx.set_offline(False)
    ctx.route(f'http://127.0.0.1:{h.BR}/**', lambda r: r.abort('internetdisconnected'))   # reabre sem falar com o servidor
    page = ctx.new_page()
    page.goto(h.URL)
    page.wait_for_timeout(3000)
    depois = talao(page)
    log('[1] talão antes:', antes, '| depois:', depois)
    log('[2] fila segura (documentos):', fila_docs(page))
    log('    número consumido sem documento:', [n for n in antes if n not in depois and not any(n in (i['label'] or '') for i in fila_docs(page))])
    b.close()


def c_virada_ano(p):
    """Talão reservado em 31/12; sem sinal em 01/01: nenhuma emissão possível."""
    from datetime import datetime
    from zoneinfo import ZoneInfo
    b = h.navegador(p)
    ctx = h.contexto(b)
    page = ctx.new_page()
    page.on('dialog', lambda d: d.accept())
    page.clock.install(time=datetime(2026, 12, 31, 18, 0, tzinfo=ZoneInfo('America/Sao_Paulo')))
    h.entrar(page, h.email('u_fiscal'))
    nova_ficha(page, 'Virada De Ano Ltda', CNPJ_OK)
    log('[1] 31/12 18h: talão de termos =', talao(page))
    ctx.set_offline(True)
    page.clock.set_system_time(datetime(2027, 1, 1, 8, 0, tzinfo=ZoneInfo('America/Sao_Paulo')))
    abrir_termo(page, CNPJ_OK)
    page.click('#btnEdGerarPdf')
    page.wait_for_timeout(2500)
    log('[2] 01/01 08h sem sinal: toasts =', toasts(page), '| PDF aberto?', page.is_visible('#modalVerPdf'))
    b.close()


def c_xss(p):
    """Dado digitado com HTML/JS em todos os campos de texto da ficha e da nova demanda; navega pelas telas."""
    carga = '"><img src=x onerror="window.__xss=(window.__xss||0)+1"><svg onload="window.__xss=(window.__xss||0)+1">'
    b, ctx, page, erros = preparar(p)
    h.entrar(page, h.email('u_fiscal'))
    page.click('#btnNovaOficio')
    page.wait_for_selector('#view-ficha:not(.hidden)')
    ids = page.eval_on_selector_all('#formFichaVistoria input[type=text]:not([readonly]), #formFichaVistoria textarea', 'els => els.filter(e => e.id && e.offsetParent !== null).map(e => e.id)')
    for i in ids:
        try:
            page.fill('#' + i, carga + ' ' + i)
        except Exception:
            pass
    page.click('#btnSalvarRascunho')
    page.wait_for_timeout(1500)
    log('[1] campos da ficha preenchidos com a carga:', len(ids))
    abas = page.eval_on_selector_all('[data-tab]', 'els => [...new Set(els.map(e => e.getAttribute("data-tab")))]')
    for a in abas:
        try:
            page.evaluate(f"() => {{ const e = [...document.querySelectorAll('[data-tab=\"{a}\"]')].find(x => x.offsetParent !== null); if (e) e.click(); }}")
            page.wait_for_timeout(500)
        except Exception:
            pass
    log('[2] abas visitadas (fiscal):', abas, '| window.__xss =', page.evaluate('window.__xss || 0'))
    h.sair(page)
    h.entrar(page, h.email('u_coord'))
    page.wait_for_timeout(2000)
    for a in page.eval_on_selector_all('[data-tab]', 'els => [...new Set(els.map(e => e.getAttribute("data-tab")))]'):
        page.evaluate(f"() => {{ const e = [...document.querySelectorAll('[data-tab=\"{a}\"]')].find(x => x.offsetParent !== null); if (e) e.click(); }}")
        page.wait_for_timeout(600)
    log('[3] coordenadora percorreu as abas; window.__xss =', page.evaluate('window.__xss || 0'))
    log('erros JS:', erros)
    b.close()


def c_fotos_1x(p):
    """Mesmo cenário das fotos, SEM lentidão de CPU (aparelho rápido), 3 fotos da galeria de uma vez."""
    pasta = os.path.join(h.AUD, 'harness', 'fotos')
    arqs = [os.path.join(pasta, f'foto{i}.jpg') for i in range(3)]
    b, ctx, page, erros = preparar(p)
    h.entrar(page, h.email('u_fiscal'))
    nova_ficha(page, 'Fotos Rapidas Ltda', CNPJ_OK)
    t0 = time.time()
    page.set_input_files('#inputFotosDiligencia', arqs)
    page.wait_for_function("() => [...document.querySelectorAll('#toastContainer > div')].some(t => /comprimida/.test(t.textContent))", timeout=120000)
    t_comp = time.time() - t0
    page.wait_for_timeout(3000)
    st = [d for d in estado(page)['demandas'] if d['razaoSocial'] == 'Fotos Rapidas Ltda'][0]
    log(f'[1] 3 fotos 4000x3000 sem lentidão: compressão {t_comp:.1f}s; na tela = {page.eval_on_selector_all("#listaFotosDiligencia img", "i => i.length")}; gravadas = {len(st.get("fotos") or [])}')
    b.close()


def c_cota(p):
    """Fiscal com histórico grande (2.500 demandas próprias): o estado inteiro vai para o localStorage (~5 MB de cota)."""
    log('semeadas:', h.semear_demandas(2500, fiscais=('u_fiscal',)))
    b, ctx, page, erros = preparar(p)
    h.entrar(page, h.email('u_fiscal'))
    page.wait_for_timeout(15000)
    tam = page.evaluate("() => (localStorage.getItem('dfp_campo_estado_v2') || '').length")
    st = estado(page)
    log('[1] após entrar: demandas no localStorage =', len(st['demandas']) if st else None, '| tamanho (caracteres) =', tam, '| toasts =', toasts(page))
    # aba fica aberta; sem sinal, o fiscal cria uma ficha de ofício
    ctx.route(f'http://127.0.0.1:{h.BR}/**', lambda r: r.abort('internetdisconnected'))
    ctx.set_offline(True)
    nova_ficha(page, 'Ficha Sem Espaco Ltda', CNPJ_OK)
    page.fill('#fvIrregularidades', 'Ficha feita sem sinal, com o armazenamento cheio')
    page.wait_for_timeout(2000)
    log('[2] ficha criada sem sinal; toasts =', toasts(page), '| fila de fichas =', page.evaluate("localStorage.getItem('dfp_campo_offline_queue_v1')"))
    st2 = estado(page)
    log('    a ficha nova está no localStorage?', any(d['razaoSocial'] == 'Ficha Sem Espaco Ltda' for d in st2['demandas']) if st2 else None)
    page.close()
    ctx.set_offline(False)
    page = ctx.new_page()
    page.on('dialog', lambda d: d.accept())
    page.goto(h.URL)
    page.wait_for_timeout(3000)
    log('[3a] app reaberto sem servidor: ficha no armazenamento?', any(d['razaoSocial'] == 'Ficha Sem Espaco Ltda' for d in (estado(page) or {'demandas': []})['demandas']),
        '| fila:', page.evaluate("localStorage.getItem('dfp_campo_offline_queue_v1')"), '| tela de login?', page.is_visible('#loginScreen'))
    ctx.unroute(f'http://127.0.0.1:{h.BR}/**')
    if page.is_visible('#loginScreen'):
        page.fill('#loginEmailInput', h.email('u_fiscal')); page.fill('#loginSenhaInput', h.SENHA[h.email('u_fiscal')])
        page.click('#formTelaLogin button[type=submit]')
    else:
        page.evaluate("window.dispatchEvent(new Event('online'))")
    page.wait_for_timeout(15000)
    log('[3] app reaberto e sincronizado: fila =', page.evaluate("localStorage.getItem('dfp_campo_offline_queue_v1')"),
        '| no servidor:', h.sql("select count(*) from dfp_demandas where razao_social = 'Ficha Sem Espaco Ltda'"))
    log('erros JS:', erros)
    b.close()


def rpc_como(uid, fn, args):
    import urllib.request
    sub = h.sql(f"select auth_user_id from dfp_servidores where id = '{uid}'")
    r = urllib.request.urlopen(urllib.request.Request(f'http://127.0.0.1:{h.BR}/rpc/{fn}', data=json.dumps({'args': args, 'sub': sub}).encode(), method='POST'))
    return json.loads(r.read())


def c_transferencia(p):
    """Conflito chefia × fiscal: a chefia transfere a demanda para outro fiscal enquanto o fiscal está com a ficha aberta."""
    h.semear_demandas(3, fiscais=('u_fiscal',))
    b, ctx, page, erros = preparar(p)
    h.entrar(page, h.email('u_fiscal'))
    page.wait_for_timeout(1500)
    page.click('[data-start-ficha="vol_3"]')   # demanda ainda 'Cadastrada' (não validada)
    page.wait_for_selector('#view-ficha:not(.hidden)')
    alvo = page.evaluate("() => document.getElementById('fvRazaoSocial').value")
    did = h.sql(f"select id from dfp_demandas where razao_social = '{alvo}'")
    r = rpc_como('u_coord', 'dfp_rebalancear_demandas', {'p_ids': [did], 'p_destino': 'u_fiscal2', 'p_motivo': 'redistribuição da auditoria'})
    log('[1] chefia transferiu', did, '→ u_fiscal2:', r.get('data') or r.get('error'))
    page.fill('#fvIrregularidades', 'Fiscal continua preenchendo a ficha que acabou de ser transferida')
    page.wait_for_timeout(2500)
    log('[2] toasts no aparelho do fiscal:', toasts(page))
    log('    fila de fichas:', page.evaluate("localStorage.getItem('dfp_campo_offline_queue_v1')"),
        '| servidor (fiscal|irregularidades):', h.sql(f"select fiscal_id || '|' || coalesce(payload->>'irregularidades','') from dfp_demandas where id = '{did}'"))
    for i in range(2):
        page.evaluate("window.dispatchEvent(new Event('online'))")
        page.wait_for_timeout(2500)
    st = [d for d in estado(page)['demandas'] if d['id'] == did]
    log('[3] depois de 2 sincronizações: ainda no aparelho?', bool(st), '| _erroSync =', st[0].get('_erroSync') if st else None, '| toasts:', toasts(page))
    log('erros JS:', erros)
    b.close()


def c_duplo(p):
    """Duplo toque nos botões que gravam: concluir ficha (despacho), validar (chefia), nova demanda."""
    b, ctx, page, erros = preparar(p)
    h.entrar(page, h.email('u_fiscal'))
    nova_ficha(page, 'Duplo Toque Ltda', CNPJ_OK)
    page.wait_for_timeout(1500)
    antes = h.sql("select count(*) from storage.objects where name like '%/despachos/%'")
    page.evaluate("() => { const f = document.getElementById('formFichaVistoria'); f.requestSubmit(); f.requestSubmit(); }")
    page.wait_for_timeout(8000)
    log('[1] "Concluir" tocado 2x: despachos no armazenamento antes/depois =', antes, h.sql("select count(*) from storage.objects where name like '%/despachos/%'"),
        '| toasts:', [t for t in toasts(page) if 'Despacho' in t])
    h.sair(page)
    h.entrar(page, h.email('u_coord'))
    page.wait_for_timeout(1500)
    page.evaluate("() => [...document.querySelectorAll('[data-tab=\"distribuicao\"]')].find(x => x.offsetParent !== null).click()")
    page.click('#btnNovaDemandaToggle')
    page.wait_for_timeout(600)
    for sel, v in (('#ndReferencia', 'NIT-050133/000777/2026'), ('#ndRazaoSocial', 'Duplo Envio Ficticio Ltda'), ('#ndEndereco', 'Rua Fictícia, 7')):
        page.fill(sel, v)
    page.evaluate("() => { const f = document.getElementById('formNovaDemanda'); f.requestSubmit(); f.requestSubmit(); }")
    page.wait_for_timeout(3000)
    log('[2] "Cadastrar demanda" 2x: no servidor =', h.sql("select count(*) from dfp_demandas where razao_social = 'Duplo Envio Ficticio Ltda'"))
    log('erros JS:', erros)
    b.close()


def c_recarregar(p):
    """Recarregar/fechar o app (ou 'Atualizar agora') com o modal de lavratura preenchido."""
    b, ctx, page, erros = preparar(p)
    h.entrar(page, h.email('u_fiscal'))
    nova_ficha(page, 'Recarregar Ltda', CNPJ_OK)
    page.click('#btnEmitirDocFicha')
    page.wait_for_selector('#modalEmitirDoc:not(.hidden)')
    page.select_option('#edTipo', 'AUTO DE INFRAÇÃO')
    page.dispatch_event('#edTipo', 'change')
    page.fill('#edRelato', 'Relato longo digitado em campo, com 3 minutos de trabalho: mesas, cadeiras, toldo e caixa de som no passeio.')
    page.fill('#edInfringencia', 'Art. 121, II da Lei 2.624/2008')
    page.wait_for_timeout(1500)
    page.evaluate("() => window.__DFP_NOVIDADES__.avisarAtualizacao()")
    page.wait_for_timeout(300)
    log('[1] aviso "Nova versão — Atualizar agora" aparece com o modal aberto?', page.is_visible('#avisoAtualizacao'), '| texto:', page.inner_text('#avisoAtualizacao')[:90].replace('\n', ' '))
    page.click('#btnAtualizarAgora')
    page.wait_for_timeout(4000)
    page.click('[data-start-ficha]') if page.is_visible('[data-start-ficha]') else None
    page.wait_for_timeout(800)
    if page.is_visible('#btnEmitirDocFicha'):
        page.click('#btnEmitirDocFicha')
        page.wait_for_selector('#modalEmitirDoc:not(.hidden)')
        page.select_option('#edTipo', 'AUTO DE INFRAÇÃO')
        page.dispatch_event('#edTipo', 'change')
    log('[2] depois de atualizar: relato =', repr(page.input_value('#edRelato'))[:80], '| infringência =', repr(page.input_value('#edInfringencia')))
    log('erros JS:', erros)
    b.close()


def c_validacao(p):
    """Validações que só o servidor faz (o aparelho deixa passar) e validação nativa escondida."""
    from datetime import date, timedelta
    b, ctx, page, erros = preparar(p)
    cons = []
    page.on('console', lambda m: cons.append(m.text))
    h.entrar(page, h.email('u_fiscal'))
    nova_ficha(page, 'Validacao Escondida Ltda', CNPJ_OK)
    page.fill('#fvEmail', 'contato@')
    page.evaluate("() => document.getElementById('sec-local').click()")   # recolhe a seção 2 (onde está o e-mail)
    page.wait_for_timeout(300)
    antes = h.sql("select count(*) from storage.objects where name like '%/despachos/%'")
    page.evaluate("() => { const b = document.querySelector('#formFichaVistoria button[type=submit]'); b.scrollIntoView(); b.click(); }")
    page.wait_for_timeout(4000)
    log('[1] e-mail inválido numa seção recolhida + "Concluir": despacho gerado?', antes != h.sql("select count(*) from storage.objects where name like '%/despachos/%'"),
        '| toasts:', toasts(page), '| console:', [c for c in cons if 'invalid form control' in c.lower() or 'focusable' in c.lower()][:2])
    # data do fato no futuro, sem sinal
    ctx.set_offline(True)
    abrir_termo(page, CNPJ_OK)
    futura = (date.today() + timedelta(days=20)).isoformat()
    page.fill('#edDataFato', futura)
    page.click('#btnEdGerarPdf')
    page.wait_for_timeout(3000)
    log('[2] OFFLINE, data do fato', futura, '(futura): selo =', page.inner_text('#edStatusBadge'), '| PDF aberto?', page.is_visible('#modalVerPdf'))
    if page.is_visible('#modalVerPdf'):
        page.click('#btnVerPdfFechar')
    page.click('#btnFecharEmitirDoc')
    ctx.set_offline(False)
    page.evaluate("window.dispatchEvent(new Event('online'))")
    page.wait_for_timeout(4000)
    log('[3] ao voltar a rede: fila =', fila_docs(page))
    log('erros JS:', erros)
    b.close()


def c_vazamento_doc(p):
    """Documento do talão offline de um fiscal de Niterói; outro usuário (outro município) entra no mesmo aparelho (tela larga)."""
    b, ctx, page, erros = preparar(p, 1280, 800)
    h.entrar(page, h.email('u_fiscal'))
    nova_ficha(page, 'Bar Sigiloso Documento Ltda', CNPJ_OK)
    ctx.set_offline(True)
    abrir_termo(page, CNPJ_OK)
    page.click('#btnEdGerarPdf')
    page.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=15000)
    page.click('#btnVerPdfFechar')
    page.click('#btnFecharEmitirDoc')
    h.sair(page)
    ctx.set_offline(False)
    h.entrar(page, h.email('u_t2_coord'))
    page.wait_for_timeout(2500)
    page.evaluate("() => document.getElementById('syncStatusPill').click()")
    page.wait_for_timeout(600)
    txt = page.inner_text('#syncQueueList')
    log('[1] coordenador de cidade-teste-sp abre a fila do aparelho:', txt[:220].replace('\n', ' | '))
    log('    vê o documento de Niterói (número e razão social)?', 'Bar Sigiloso' in txt)
    log('[2] fotos/evidências de outros usuários continuam no IndexedDB? chaves =', page.evaluate("() => new Promise(r => { setTimeout(() => r('tempo'), 3000); const q = indexedDB.open('dfp_campo_evidencias_v1'); q.onsuccess = () => { try { const t = q.result.transaction('blobs').objectStore('blobs').count(); t.onsuccess = () => r(t.result); } catch (e) { r('sem base: ' + e.name); } }; q.onerror = () => r(-1); })"))
    page.screenshot(path=os.path.join(h.AUD, 'capturas', 'conf_vazamento_fila_outro_municipio.png'))
    log('erros JS:', erros)
    b.close()


def c_emoji(p):
    """Emoji e caracteres fora do Latin-1 (colados do WhatsApp) no nome e no texto do ato: como saem no PDF oficial."""
    b, ctx, page, erros = preparar(p)
    h.entrar(page, h.email('u_fiscal'))
    nova_ficha(page, 'Bar do Zé 🍺 Ltda', CNPJ_OK)
    abrir_termo(page, CNPJ_OK, texto='Orientado a retirar as mesas 🙏 do passeio até sexta — “prazo combinado” ✅ (ŝ, ğ, 中文).')
    page.evaluate("() => { window.__pdfTxt = null; }")
    page.click('#btnEdGerarPdf')
    page.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=20000)
    page.wait_for_selector('#verPdfPaginas canvas', timeout=20000)
    page.wait_for_timeout(1200)
    page.screenshot(path=os.path.join(h.AUD, 'capturas', 'conf_emoji_pdf.png'))
    log('[1] selo:', page.inner_text('#edStatusBadge'), '| no banco:', h.sql("select razao_social from dfp_documentos order by emitido_em desc limit 1"))
    # a corrupção é visível na captura (letras espaçadas e lixo no lugar do emoji)
    log('erros JS:', erros)
    b.close()


CENARIOS = {k[2:]: v for k, v in globals().items() if k.startswith('c_')}

if __name__ == '__main__':
    nomes = sys.argv[1:] or list(CENARIOS)
    for n in nomes:
        log(f'\n===== {n} =====  ({time.strftime("%H:%M:%S")})')
        h.preparar_banco()
        procs = h.subir()
        try:
            with sync_playwright() as p:
                CENARIOS[n](p)
        except Exception as e:  # noqa
            import traceback
            log('FALHA DO ROTEIRO:', repr(e)[:400])
            traceback.print_exc()
        finally:
            h.descer(procs)
