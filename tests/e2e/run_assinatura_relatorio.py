#!/usr/bin/env python3
"""Fase 0.6 (v2.14.2) — ASSINAR E GERAR RELATÓRIO: assinatura eletrônica interna do relatório da ficha, trava da ficha assinada e
pedido de alteração, no CELULAR (390x844 e 360x740), com o banco real (migração 20261216000100) atrás da ponte de teste.
  fluxo_completo      criar a senha de assinatura (senha fácil e senha de login errada recusadas) → assinar (resumo, declaração,
                      senha; toque duplo = UMA chamada e UMA assinatura) → PDF com o bloco EXATO do servidor e o SHA-256 do PDF
                      registrado (= o arquivo guardado) → ficha travada no app (só leitura, com o código) e recusada no servidor →
                      pedido de alteração (justificativa ≥ 15) → a chefia autoriza com motivo → editar → assinar de novo (v2) e o
                      histórico com as duas versões
  fila_sem_laco       ficha assinada alterada num aparelho desatualizado: a recusa DFP_FICHA_ASSINADA é definitiva (nenhum reenvio
                      automático, com o motivo e as ações na fila); "Descartar minha alteração" volta à versão assinada
  sem_rede            sem sinal: nada é assinado, o PDF sai marcado "NÃO ASSINADO — rascunho" e a ficha fica em "Precisa de você";
                      com o sinal de volta, "Assinar agora" assina com um toque e a senha
  bloqueio            5 senhas erradas bloqueiam a assinatura; a chefia vê e desbloqueia com motivo; a administração zera a senha
  devolucao           a devolução da chefia ("Não Validar") destrava a ficha assinada e exige nova assinatura; "Validar" só depois
                      dela; a validação feita antes (aparelho desatualizado) é recusa definitiva DFP_AGUARDANDO_ASSINATURA, sem laço
  verificacao         a chefia confere o relatório pelo código (e o PDF recebido: é o registrado?)
  sem_vazamento       a senha de assinatura e a senha de login não ficam no localStorage, no IndexedDB, na telemetria nem no console
  layout              telas novas no celular (360x740 e 390x844): sem sobra lateral, alvos ≥ 44 px, nada coberto (layout_comum)
Capturas (escala 2) em DFP_F06_TELAS (padrão build/capturas-assinatura).
Uso: PGHOST=… PGPORT=… PGUSER=postgres python3 tests/e2e/run_assinatura_relatorio.py   (DFP_E2E_DB / DFP_E2E_PORTA_* / DFP_E2E_APP;
DFP_CU_CENARIOS=fluxo_completo,… roda só alguns cenários)"""
import json
import os
import re
import shutil
import subprocess
import sys
import urllib.request
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import correcoes_comum as C  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

ok, sql = C.ok, C.sql
SEM_IRREG = 'Não foram constatadas irregularidades no ato da diligência.'
PIN = {'u_fiscal': '482915', 'u_fiscal2': '730518', 'u_coord': '615384'}   # fictícias e não triviais
TELAS = os.environ.get('DFP_F06_TELAS') or os.path.join(C.R.RAIZ, 'build', 'capturas-assinatura')
CONSOLE = []   # todas as mensagens de console das páginas (a senha nunca pode aparecer)


def imagem_pdf(arq, nome):
    """imagem da 1ª página do PDF para as capturas (só se o pdftoppm estiver instalado — o conteúdo já foi conferido pelo texto)"""
    if shutil.which('pdftoppm'):
        subprocess.run(['pdftoppm', '-png', '-r', '110', '-f', '1', '-l', '1', arq, os.path.join(TELAS, nome)], check=False)


def contexto(b, w=390, h=844, **kw):
    ctx = C.contexto(b, w, h, **kw)
    arq = os.path.join(C.R.APP, 'vendor', 'lucide-dfp.js')   # ícones de verdade: tamanho real dos botões nas capturas
    ctx.route('**/vendor/lucide-dfp.js', lambda r: r.fulfill(status=200, content_type='application/javascript', path=arq))
    return ctx


def contexto_hd(b, w=390, h=844, **kw):
    """o mesmo, com escala 2 (capturas nítidas do celular)"""
    ctx = b.new_context(service_workers='block', viewport={'width': w, 'height': h}, device_scale_factor=2, is_mobile=True, has_touch=True,
                        locale='pt-BR', timezone_id='America/Sao_Paulo', accept_downloads=True)
    C.R.rotas(ctx, C.R.PONTE_URL)
    if kw.get('jspdf_real'):
        pdf = os.path.join(C.R.APP, 'vendor', 'jspdf.umd.min.js')
        ctx.route('**/*jspdf*', lambda r: r.fulfill(status=200, content_type='application/javascript', path=pdf))
    ico = os.path.join(C.R.APP, 'vendor', 'lucide-dfp.js')
    ctx.route('**/vendor/lucide-dfp.js', lambda r: r.fulfill(status=200, content_type='application/javascript', path=ico))
    return ctx


def pagina(ctx, s):
    page = C.pagina(ctx, s.erros)
    page.on('console', lambda m: CONSOLE.append(m.text))
    return page


def captura(page, nome):
    os.makedirs(TELAS, exist_ok=True)
    page.wait_for_timeout(900)   # fim das transições de tela
    page.screenshot(path=os.path.join(TELAS, nome + '.png'))


def chamadas(fn=None, demanda=None):
    out = []
    for c in C.chamadas():
        if fn and c.get('rpc') != fn:
            continue
        if demanda is not None:
            a = c.get('args') or {}
            p = a.get('p') if isinstance(a.get('p'), dict) else {}
            if demanda not in (p.get('demanda_id'), a.get('p_demanda_id'), (a.get('p_demanda') or {}).get('id') if isinstance(a.get('p_demanda'), dict) else None):
                continue
        out.append(c)
    return out


def rpc(uid, fn, args):
    return C.rpc_como(uid, fn, args)


def limpar_toasts(page):
    page.evaluate("() => document.querySelectorAll('#toastContainer > div').forEach((t) => t.remove())")


def abrir_menu_senha(page):
    page.click('#btnMenuUsuario')
    page.wait_for_selector('#btnMenuSenhaAssinatura:not(.hidden)', timeout=5000)
    page.click('#btnMenuSenhaAssinatura')
    page.wait_for_selector('#dlgSenhaAssinatura[open]', timeout=5000)
    page.wait_for_function("() => !/Consultando/.test(document.getElementById('saSituacao').textContent)", timeout=10000)


def preencher_senha(page, login, nova, conf=None):
    page.fill('#saSenhaLogin', login)
    page.fill('#saNova', nova)
    page.fill('#saConfirma', nova if conf is None else conf)
    page.click('#saSalvar')


def erro_senha(page):
    page.wait_for_selector('#saErro:not(.hidden)', timeout=10000)
    return page.inner_text('#saErro')


def liberar_senha(uid, quem='u_coord'):
    """revisão de segurança 1 (A1): a senha criada nasce AGUARDANDO LIBERAÇÃO; outra pessoa (a chefia) a libera, com motivo"""
    r = rpc(quem, 'dfp_assinatura_liberar_senha', {'p': {'servidor_id': uid, 'motivo': 'Confirmado por telefone com o servidor (teste).'}})
    assert r.get('data') and r['data'].get('status') == 'ok', r


def criar_senha_tela(page, uid):
    abrir_menu_senha(page)
    preencher_senha(page, C.SENHA[uid], PIN[uid])
    page.wait_for_selector('#dlgSenhaAssinatura', state='hidden', timeout=10000)
    liberar_senha(uid)


def liberar_limite(uid):
    """o servidor aceita até 5 tentativas de assinatura por minuto (também as certas): os cenários assinam em sequência com o mesmo
    servidor; as tentativas CERTAS já usadas saem da conta (as erradas, que contam para o bloqueio e o limite diário, ficam)"""
    sql(f"delete from app.assinatura_tentativas where servidor_id = '{uid}' and tipo = 'assinatura' and ok")


def criar_senha_rpc(uid):
    r = rpc(uid, 'dfp_assinatura_definir_senha', {'p': {'senha_login': C.SENHA[uid], 'nova_senha': PIN[uid], 'confirmacao': PIN[uid]}})
    assert r.get('data') and r['data'].get('status') == 'ok', r
    liberar_senha(uid)


def ficha_concluir(page, razao, irreg=SEM_IRREG):
    C.nova_ficha(page, razao, C.CNPJ_OK, irreg=irreg)
    page.wait_for_timeout(600)
    return C.ficha_local(page, razao)['id']


def tocar_assinar(page):
    limpar_toasts(page)
    page.evaluate("() => { const b = document.getElementById('btnGerarDespacho'); b.scrollIntoView({ block: 'center' }); }")
    page.click('#btnGerarDespacho')


def esperar_dialogo(page):
    page.wait_for_selector('#dlgAssinarRelatorio[open]', timeout=25000)
    page.wait_for_timeout(300)


def assinar_no_dialogo(page, pin, duplo=False):
    """marca a declaração, digita a senha e toca em Assinar (duplo=True: dois envios no mesmo instante — toque duplo)"""
    page.check('#arConfirmo')
    page.fill('#arSenha', pin)
    with page.expect_download(timeout=40000) as dl:
        if duplo:
            page.evaluate("() => { const f = document.getElementById('formAssinarRelatorio'); f.requestSubmit(); f.requestSubmit(); "
                          "setTimeout(() => f.requestSubmit(), 60); }")
        else:
            page.click('#arAssinar')
    page.wait_for_selector('#dlgAssinarRelatorio', state='hidden', timeout=10000)
    return dl.value


def assinatura_bd(did, situacao='valida'):
    r = sql(f"""select coalesce(json_agg(json_build_object('id', id, 'versao', versao, 'codigo', codigo, 'situacao', situacao, 'pdf_path', pdf_path,
              'pdf_sha256', pdf_sha256, 'motivo', substituida_motivo) order by versao), '[]') from dfp_relatorio_assinaturas where demanda_id = '{did}'""")
    lista = json.loads(r)
    return [a for a in lista if situacao is None or a['situacao'] == situacao]


def sha_storage(path):
    r = urllib.request.urlopen(urllib.request.Request(C.R.PONTE_URL + '/__storage', data=json.dumps({'path': path}).encode(), method='POST'))
    return json.loads(r.read()).get('sha256')


def abrir_ficha(page, did):
    C.ir_aba(page, 'minhas-demandas')
    page.wait_for_selector(f'[data-start-ficha="{did}"]', timeout=15000)
    page.click(f'[data-start-ficha="{did}"]')
    page.wait_for_selector('#view-ficha:not(.hidden)')
    page.wait_for_timeout(1500)   # a situação da assinatura chega do servidor


def sincronizar(page):
    page.evaluate("() => window.__DFP_ARMAZ__.sincronizar()")
    page.wait_for_timeout(800)


def texto_pdf_real(dados):
    """texto das strings "( … ) Tj" do PDF do jsPDF (Flate), em cp1252 — o travessão "—" é o byte 0x97 da fonte padrão"""
    partes = []
    for m in re.finditer(rb'stream\r?\n(.*?)\r?\nendstream', dados, re.S):
        bruto = m.group(1)
        try:
            bruto = zlib.decompress(bruto)
        except Exception:  # noqa: BLE001
            continue
        for t in re.finditer(rb'\(((?:\\.|[^\\)])*)\)\s*Tj', bruto):
            s = re.sub(rb'\\([()\\])', rb'\1', t.group(1))
            s = re.sub(rb'\\(\d{3})', lambda x: bytes([int(x.group(1), 8)]), s)
            partes.append(s.decode('cp1252', 'replace'))
    return ' '.join(partes)


# ------------------------------------------------------------------------------------------------------------------- fluxo completo
def fluxo_completo(b, s):
    ctx = contexto_hd(b)
    page = pagina(ctx, s)
    C.entrar(page, 'u_fiscal')
    # 1. senha de assinatura pelo menu do usuário
    abrir_menu_senha(page)
    assert 'ainda não tem senha de assinatura' in page.inner_text('#saSituacao'), page.inner_text('#saSituacao')
    for campo in ('#saNova', '#saConfirma'):
        assert page.get_attribute(campo, 'autocomplete') == 'one-time-code' and page.get_attribute(campo, 'inputmode') == 'numeric'
    assert page.get_attribute('#saSenhaLogin', 'autocomplete') == 'current-password'
    assert 'assinatura eletrônica interna do DFP' in page.inner_text('#dlgSenhaAssinatura') and 'SEI' in page.inner_text('#dlgSenhaAssinatura')
    captura(page, '01_criar_senha_assinatura')
    preencher_senha(page, C.SENHA['u_fiscal'], '123456')
    t = erro_senha(page)
    assert 'fácil' in t or 'trivial' in t or 'sequência' in t, t
    assert page.input_value('#saSenhaLogin') == '' and page.input_value('#saNova') == '', 'os campos são limpos depois de cada envio'
    preencher_senha(page, 'SenhaErrada2026', PIN['u_fiscal'])
    t = erro_senha(page)
    assert 'Senha de login incorreta' in t and 'tentativa' in t, t
    preencher_senha(page, C.SENHA['u_fiscal'], PIN['u_fiscal'], '482916')
    t = erro_senha(page)
    assert 'não conferem' in t, t
    preencher_senha(page, C.SENHA['u_fiscal'], PIN['u_fiscal'])
    page.wait_for_selector('#dlgSenhaAssinatura', state='hidden', timeout=10000)
    assert sql("select count(*) from app.assinatura_senhas where servidor_id = 'u_fiscal' and resumo is not null") == '1'
    assert sql("select liberada_em is null from app.assinatura_senhas where servidor_id = 'u_fiscal'") == 't', 'a senha criada nasce aguardando liberação'
    liberar_senha('u_fiscal')
    ok('senha de assinatura: criada pelo menu com a senha de login; senha fácil (123456), senha de login errada e confirmação diferente '
       'recusadas com a mensagem certa; campos limpos a cada envio (one-time-code / current-password)')

    # 2. assinar: resumo, declaração, senha — toque duplo = uma chamada e uma assinatura
    did = ficha_concluir(page, 'Padaria Fictícia Assinada Ltda')
    page.evaluate("() => { window.__pdfTextos = []; }")
    tocar_assinar(page)
    esperar_dialogo(page)
    resumo = page.inner_text('#arResumo')
    assert 'Padaria Fictícia Assinada Ltda' in resumo and 'Constatações' in resumo and 'Fotos' in resumo and 'Documentos' in resumo, resumo
    sit = rpc('u_fiscal', 'dfp_relatorio_situacao', {'p_demanda_id': did})['data']
    assert page.inner_text('#arDeclaracao') == sit['eu']['declaracao'] and 'FISCAL E2E' in sit['eu']['declaracao'], page.inner_text('#arDeclaracao')
    assert page.get_attribute('#arSenha', 'autocomplete') == 'one-time-code'
    page.check('#arConfirmo')
    page.fill('#arSenha', PIN['u_fiscal'])
    captura(page, '02_tela_de_assinatura')
    page.uncheck('#arConfirmo')
    page.click('#arAssinar')
    page.wait_for_selector('#arErro:not(.hidden)')
    assert 'Confirmo' in page.inner_text('#arErro') and not chamadas('dfp_relatorio_assinar', did), 'sem a confirmação, nada é enviado'
    dl = assinar_no_dialogo(page, PIN['u_fiscal'], duplo=True)
    page.wait_for_timeout(1500)
    n = len(chamadas('dfp_relatorio_assinar', did))
    assert n == 1, ('toque duplo em "Assinar": mais de uma chamada de assinatura', n)
    a = assinatura_bd(did)
    assert len(a) == 1 and a[0]['versao'] == 1, a
    ok('assinar: resumo do conteúdo do servidor (estabelecimento, constatações, medidas, documentos, fotos), declaração exata do '
       'servidor e senha; sem marcar a confirmação nada é enviado; toque duplo = UMA chamada e UMA assinatura')

    # 3. PDF: bloco exato e SHA-256 registrado = o do arquivo guardado; pdfPath gravado depois
    bloco = rpc('u_fiscal', 'dfp_relatorio_situacao', {'p_demanda_id': did})['data']['assinatura']['bloco_pdf']
    txt = page.evaluate("() => (window.__pdfTextos || []).join(' | ')")
    assert bloco in txt, ('o bloco da assinatura tem de sair EXATAMENTE como veio do servidor', bloco, txt[:400])
    assert a[0]['codigo'] in txt and 'versão 1' in bloco
    assert dl.suggested_filename.startswith('Relatorio_assinado_') and '_v1_' in dl.suggested_filename, dl.suggested_filename
    assert C.esperar(lambda: assinatura_bd(did)[0]['pdf_sha256'], 15), 'o SHA-256 do PDF tem de ser registrado'
    a = assinatura_bd(did)[0]
    assert a['pdf_path'].startswith(f'niteroi-rj/despachos/{did}/') and sha_storage(a['pdf_path']) == a['pdf_sha256'], a
    assert C.esperar(lambda: sql(f"select coalesce(pdf_path, '') from dfp_demandas where id = '{did}'") == a['pdf_path'], 15)
    assert a['codigo'] in page.inner_text('#fichaFinalResultado')
    ok('PDF: o bloco "Assinado eletronicamente por…" sai exatamente como veio; o SHA-256 registrado é o do arquivo guardado no '
       'armazenamento; o caminho do PDF é gravado na ficha depois do registro')

    # 4. ficha travada: no app (só leitura, com o código) e no servidor
    assert page.is_visible('#fichaSomenteLeituraBanner') and a['codigo'] in page.inner_text('#fichaSomenteLeituraBanner')
    assert page.is_disabled('#fvRazaoSocial') and page.is_disabled('#fvIrregularidades') and page.is_disabled('#btnSalvarRascunho')
    assert page.is_visible('#fichaAssinaturaPainel') and a['codigo'] in page.inner_text('#fichaAssinaturaPainel')
    page.evaluate("() => window.scrollTo(0, 0)")
    page.wait_for_timeout(300)
    captura(page, '03_ficha_travada_com_codigo')
    # reabrir a ficha: continua travada (a situação vem do servidor)
    abrir_ficha(page, did)
    assert page.is_disabled('#fvRazaoSocial') and page.is_visible('#fichaAssinaturaPainel [data-assin-acao="pedir"]')
    row = json.loads(sql(f"select json_build_object('payload', payload, 'versao', versao) from dfp_demandas where id = '{did}'"))
    p = dict(row['payload'], irregularidades='Alterada por fora do app depois de assinada')
    r = rpc('u_fiscal', 'dfp_salvar_demanda', {'p_demanda': p, 'p_versao_esperada': row['versao']})
    assert r.get('error') and r['error'].get('hint') == 'DFP_FICHA_ASSINADA' and r['error']['code'] == '42501', r
    r = rpc('u_coord', 'dfp_salvar_demanda', {'p_demanda': p, 'p_versao_esperada': row['versao']})
    assert r.get('error') and r['error'].get('hint') == 'DFP_FICHA_ASSINADA', r
    ok('ficha assinada travada: só leitura no app (campos e "Salvar" desabilitados, aviso com o código) e recusada no servidor '
       '(fiscal e chefia: 42501 DFP_FICHA_ASSINADA)')

    # 5. baixar de novo: o PDF registrado, nenhuma segunda assinatura nem segundo arquivo
    n_up = len([c for c in C.chamadas() if c.get('upload', '').find(f'/despachos/{did}/') >= 0])
    with page.expect_download(timeout=20000) as dl2:
        tocar_assinar(page)
    assert dl2.value.suggested_filename.startswith('Relatorio_assinado_')
    assert not page.is_visible('#dlgAssinarRelatorio') and len(chamadas('dfp_relatorio_assinar', did)) == 1
    assert len([c for c in C.chamadas() if c.get('upload', '').find(f'/despachos/{did}/') >= 0]) == n_up
    ok('ficha já assinada: "Assinar e gerar relatório" só baixa o PDF registrado (sem nova assinatura nem novo arquivo)')

    # 6. pedir para alterar
    page.click('#fichaAssinaturaPainel [data-assin-acao="pedir"]')
    page.wait_for_selector('#dlgPedirAlteracao[open]')
    page.fill('#paJustificativa', 'Erro no nome')
    page.click('#paEnviar')
    page.wait_for_selector('#paErro:not(.hidden)')
    assert '15' in page.inner_text('#paErro') and sql(f"select count(*) from dfp_relatorio_pedidos where demanda_id = '{did}'") == '0'
    page.fill('#paJustificativa', 'O número da notificação foi digitado errado; preciso corrigir para 123/2026.')
    page.click('#paEnviar')
    page.wait_for_selector('#dlgPedirAlteracao', state='hidden', timeout=10000)
    assert sql(f"select situacao from dfp_relatorio_pedidos where demanda_id = '{did}'") == 'pendente'
    page.wait_for_selector('#fichaAssinaturaPainel [data-pedido-situacao="pendente"]', timeout=10000)
    assert 'aguardando a chefia' in page.inner_text('#fichaAssinaturaPainel')
    assert page.is_visible('#fichaAssinaturaPainel [data-assin-acao="cancelar-pedido"]')
    page.evaluate("() => document.getElementById('fichaAssinaturaPainel').scrollIntoView({ block: 'start' })")
    page.wait_for_timeout(300)
    captura(page, '04_pedido_de_alteracao')
    ok('pedir para alterar: justificativa curta recusada (mínimo 15); pedido enviado e a situação aparece na ficha ("aguardando a chefia")')

    # 7. chefia: vê em "Precisa de você", autoriza com motivo
    ctx2 = contexto_hd(b)
    p2 = pagina(ctx2, s)
    C.entrar(p2, 'u_coord')
    C.ir_aba(p2, 'distribuicao')
    p2.wait_for_selector('#distAssinaturas [data-pedido-decidir]', timeout=20000)
    assert 'Padaria Fictícia Assinada Ltda' in p2.inner_text('#distAssinaturas')
    p2.click('#btnAbrirAssinaturasEquipe')
    p2.wait_for_selector('#dlgAssinaturasEquipe[open] [data-decidir="autorizar"]', timeout=15000)
    assert 'preciso corrigir para 123/2026' in p2.inner_text('#aeqPedidos')
    captura(p2, '05_tela_da_chefia')
    p2.click('[data-decidir="autorizar"]')
    p2.wait_for_selector('#dlgMotivoAssinatura[open]')
    p2.fill('#maMotivo', 'curto')
    p2.click('#maConfirmar')
    p2.wait_for_selector('#maErro:not(.hidden)')
    p2.fill('#maMotivo', 'Correção do número da notificação autorizada.')
    p2.click('#maConfirmar')
    assert C.esperar(lambda: sql(f"select situacao from dfp_relatorio_pedidos where demanda_id = '{did}'") == 'autorizado', 15)
    assert assinatura_bd(did, None)[0]['situacao'] == 'substituida' and assinatura_bd(did, None)[0]['motivo'] == 'alteracao_autorizada'
    ctx2.close()
    ok('chefia: o pedido aparece em "Precisa de você" (Distribuição) e em "Assinaturas da equipe"; motivo curto recusado; autorizado '
       'com motivo, a assinatura vira "substituída" (alteração autorizada)')

    # 8. fiscal: ficha destravada, corrige e assina de novo (v2); histórico com as duas versões
    liberar_limite('u_fiscal')
    sincronizar(page)
    abrir_ficha(page, did)
    assert not page.is_disabled('#fvIrregularidades'), 'autorizado, a ficha destrava'
    assert 'NÃO assinado' in page.inner_text('#fichaAssinaturaPainel') and 'autorizado' in page.inner_text('#fichaAssinaturaPainel')
    page.fill('#fvIrregularidades', SEM_IRREG + ' Notificação corrigida: 123/2026.')
    page.click('#btnSalvarRascunho')
    page.wait_for_timeout(1200)
    tocar_assinar(page)
    esperar_dialogo(page)
    assert 'Notificação corrigida' in page.inner_text('#arResumo'), 'o resumo é o da ficha corrigida (gravada no servidor)'
    # 2.14.4 (2ª revisão de segurança, item 4): antes de assinar de novo, o fiscal vê o que mudou desde a versão 1 assinada
    mud = page.inner_text('#arResumo [data-mudancas-desde-assinada]')
    assert 'versão 1 assinada' in mud and 'Notificação corrigida' in mud and 'Constatações' in mud, mud
    dl = assinar_no_dialogo(page, PIN['u_fiscal'])
    assert '_v2_' in dl.suggested_filename, dl.suggested_filename
    lista = assinatura_bd(did, None)
    assert [x['versao'] for x in lista] == [1, 2] and lista[1]['situacao'] == 'valida' and lista[0]['situacao'] == 'substituida', lista
    abrir_ficha(page, did)
    page.wait_for_selector('#fichaAssinaturaPainel [data-historico-assinaturas]', timeout=10000)
    page.click('#fichaAssinaturaPainel [data-historico-assinaturas] summary')
    assert page.locator('#fichaAssinaturaPainel [data-versao-assinatura]').count() == 2
    assert page.is_disabled('#fvIrregularidades')
    ok('autorizado: a ficha destrava uma vez, o fiscal corrige e vê o que mudou desde a v1 assinada (2.14.4), assina de novo (versão 2); '
       'histórico com v1 substituída e v2 válida, e a ficha volta a travar')
    ctx.close()


# ------------------------------------------------------------------------------------------------------------------- fila sem laço
def fila_sem_laco(b, s):
    ctx = contexto(b)
    page = pagina(ctx, s)
    C.entrar(page, 'u_fiscal')
    liberar_limite('u_fiscal')
    if sql("select count(*) from app.assinatura_senhas where servidor_id = 'u_fiscal' and resumo is not null") != '1':
        criar_senha_rpc('u_fiscal')
    did = ficha_concluir(page, 'Quiosque Fictício da Fila Ltda')
    tocar_assinar(page)
    esperar_dialogo(page)
    assinar_no_dialogo(page, PIN['u_fiscal'])
    # aparelho desatualizado: a cópia local "não sabe" que a ficha foi assinada e é alterada
    page.evaluate("(id) => window.__DFP_ARMAZ__.alterarEEnviar(id, { _relatorio: { assinada: false }, "
                  "irregularidades: 'Alteração feita num aparelho desatualizado' })", did)
    assert C.esperar(lambda: (C.ficha_local(page, 'Quiosque Fictício da Fila Ltda') or {}).get('_erroSyncCodigo') == 'DFP_FICHA_ASSINADA', 15)
    n0 = len(chamadas('dfp_salvar_demanda', did))
    for _ in range(3):
        C.disparar_sync(page)
        page.wait_for_timeout(1500)
        sincronizar(page)
    n1 = len(chamadas('dfp_salvar_demanda', did))
    assert n1 == n0, ('recusa definitiva: a fila não pode reenviar sozinha', n0, n1)
    assert did in C.fila(page), 'a alteração local continua guardada (visível na fila), não some'
    page.click('#offlineBanner')
    page.wait_for_selector(f'#syncQueueList [data-pedir-alteracao="{did}"]', timeout=10000)
    txt = page.inner_text('#syncQueueList')
    assert 'ficha assinada' in txt and 'Recusa definitiva' in txt, txt
    assert page.is_visible(f'[data-usar-versao-servidor="{did}"]')
    page.click(f'[data-usar-versao-servidor="{did}"]')
    assert C.esperar(lambda: did not in C.fila(page), 10)
    d = C.ficha_local(page, 'Quiosque Fictício da Fila Ltda')
    assert d['irregularidades'] == SEM_IRREG and not d.get('_erroSync'), d.get('irregularidades')
    assert len(chamadas('dfp_salvar_demanda', did)) == n1
    ok('fila: DFP_FICHA_ASSINADA é recusa definitiva — nenhum reenvio automático em 3 sincronizações, motivo e ações na fila '
       '("Pedir para alterar", "Descartar minha alteração"); descartar volta à versão assinada e esvazia a fila')
    ctx.close()


# ------------------------------------------------------------------------------------------------------------------- sem rede
def sem_rede(b, s):
    ctx = contexto_hd(b)
    page = pagina(ctx, s)
    C.entrar(page, 'u_fiscal')
    liberar_limite('u_fiscal')
    if sql("select count(*) from app.assinatura_senhas where servidor_id = 'u_fiscal' and resumo is not null") != '1':
        criar_senha_rpc('u_fiscal')
    did = ficha_concluir(page, 'Banca Fictícia Sem Sinal Ltda')
    page.wait_for_timeout(1200)
    ctx.set_offline(True)
    page.evaluate("() => window.dispatchEvent(new Event('offline'))")
    page.evaluate("() => { window.__pdfTextos = []; }")
    n0 = len(chamadas('dfp_relatorio_assinar'))
    with page.expect_download(timeout=30000) as dl:
        tocar_assinar(page)
    assert dl.value.suggested_filename.endswith('_NAO_ASSINADO.pdf'), dl.value.suggested_filename
    assert not page.is_visible('#dlgAssinarRelatorio') and len(chamadas('dfp_relatorio_assinar')) == n0
    txt = page.evaluate("() => (window.__pdfTextos || []).join(' | ')")
    assert 'NÃO ASSINADO — RASCUNHO' in txt, txt[:300]
    assert 'Precisa de você' in page.inner_text('#fichaFinalResultado') and 'NÃO ASSINADO' in page.inner_text('#fichaFinalResultado')
    assert not assinatura_bd(did, None)
    C.ir_aba(page, 'minhas-demandas')
    page.wait_for_selector(f'#mdAssinaturas [data-aguardando-assinatura="{did}"]', timeout=10000)
    assert 'Aguardando assinatura' in page.inner_text('#mdAssinaturas') and 'Precisa de você' in page.inner_text('#mdAssinaturas')
    page.evaluate("() => window.scrollTo(0, 0)")
    captura(page, '06_sem_sinal_aguardando_assinatura')
    ok('sem sinal: nada é assinado (nenhuma chamada), o PDF sai "NÃO ASSINADO — rascunho" e a ficha fica em "Precisa de você" '
       '(aguardando assinatura)')
    # o rascunho de verdade (jsPDF real): faixa e marca-d'água em todas as páginas
    ctxr = contexto_hd(b, jspdf_real=True)
    pr = pagina(ctxr, s)
    C.entrar(pr, 'u_fiscal2')
    ficha_concluir(pr, 'Rascunho Fictício Para Captura Ltda')
    pr.wait_for_timeout(1000)
    ctxr.set_offline(True)
    pr.evaluate("() => window.dispatchEvent(new Event('offline'))")
    with pr.expect_download(timeout=40000) as dlr:
        tocar_assinar(pr)
    arq = os.path.join(TELAS, 'rascunho_nao_assinado.pdf')
    os.makedirs(TELAS, exist_ok=True)
    dlr.value.save_as(arq)
    dados = open(arq, 'rb').read()
    t = texto_pdf_real(dados)
    assert 'NÃO ASSINADO — RASCUNHO' in t and 'RELATÓRIO NÃO ASSINADO — RASCUNHO' in t, t[:500]
    imagem_pdf(arq, '07_pdf_rascunho_nao_assinado')
    ctxr.close()
    ok('rascunho de verdade (gerador real): faixa e marca-d\'água "NÃO ASSINADO — rascunho" com o travessão e os acentos certos')
    # sinal de volta: um toque para assinar
    ctx.set_offline(False)
    page.evaluate("() => window.dispatchEvent(new Event('online'))")
    assert C.esperar(lambda: did not in C.fila(page) and (C.ficha_local(page, 'Banca Fictícia Sem Sinal Ltda') or {}).get('_versao'), 20)
    C.ir_aba(page, 'minhas-demandas')
    page.wait_for_selector(f'#mdAssinaturas [data-assinar-ficha="{did}"]', timeout=10000)
    page.click(f'#mdAssinaturas [data-assinar-ficha="{did}"]')
    esperar_dialogo(page)
    assinar_no_dialogo(page, PIN['u_fiscal'])
    assert len(assinatura_bd(did)) == 1
    C.ir_aba(page, 'minhas-demandas')
    page.wait_for_timeout(1500)
    assert not page.query_selector(f'#mdAssinaturas [data-aguardando-assinatura="{did}"]')
    ok('sinal de volta: "Assinar agora" (um toque) abre a assinatura; assinada, a ficha sai de "Precisa de você"')
    ctx.close()


# ------------------------------------------------------------------------------------------------------------------- bloqueio
def bloqueio(b, s):
    ctx = contexto(b)
    page = pagina(ctx, s)
    C.entrar(page, 'u_fiscal2')
    criar_senha_tela(page, 'u_fiscal2')
    did = ficha_concluir(page, 'Mercearia Fictícia do Bloqueio Ltda')
    tocar_assinar(page)
    esperar_dialogo(page)
    page.check('#arConfirmo')
    for i in range(5):
        page.fill('#arSenha', '391827' if i % 2 else '918273')
        page.click('#arAssinar')
        page.wait_for_function("() => document.getElementById('arAssinar').getAttribute('aria-busy') !== 'true' && !document.getElementById('arErro').classList.contains('hidden')", timeout=15000)
        t = page.inner_text('#arErro')
        if i < 4:
            assert 'incorreta' in t and f'{4 - i} tentativa' in t, (i, t)
        page.wait_for_timeout(200)
    assert 'BLOQUEADA' in page.inner_text('#arErro'), page.inner_text('#arErro')
    assert page.input_value('#arSenha') == ''
    assert sql("select bloqueada_em is not null from app.assinatura_senhas where servidor_id = 'u_fiscal2'") == 't'
    page.click('#arCancelar')
    ok('5 senhas erradas seguidas: "incorreta, N tentativa(s)" a cada erro e, na 5ª, assinatura BLOQUEADA (campo limpo)')
    # chefia vê e desbloqueia
    ctx2 = contexto(b)
    p2 = pagina(ctx2, s)
    C.entrar(p2, 'u_coord')
    C.ir_aba(p2, 'distribuicao')
    p2.wait_for_selector('#distAssinaturas [data-senha-bloqueada="u_fiscal2"]', timeout=20000)
    p2.click('#btnMenuUsuario')
    p2.click('#btnMenuAssinaturasEquipe')
    p2.wait_for_selector('#dlgAssinaturasEquipe[open] [data-senha-acao="desbloquear"][data-servidor="u_fiscal2"]', timeout=15000)
    assert not p2.query_selector('[data-senha-acao="zerar"]'), 'o coordenador não zera senha (só a administração)'
    p2.click('[data-senha-acao="desbloquear"][data-servidor="u_fiscal2"]')
    p2.fill('#maMotivo', 'Fiscal confirmou pessoalmente que errou a senha.')
    p2.click('#maConfirmar')
    assert C.esperar(lambda: sql("select bloqueada_em is null from app.assinatura_senhas where servidor_id = 'u_fiscal2'") == 't', 15)
    ctx2.close()
    ok('a chefia vê a senha bloqueada em "Precisa de você" e desbloqueia com motivo em "Assinaturas da equipe" (o coordenador não zera)')
    # o fiscal assina (depois do limite por minuto do servidor)
    page.wait_for_timeout(62000)
    tocar_assinar(page)
    esperar_dialogo(page)
    assinar_no_dialogo(page, PIN['u_fiscal2'])
    assert len(assinatura_bd(did)) == 1
    ok('desbloqueada, a senha certa assina')
    # administração zera
    ctx3 = contexto(b)
    p3 = pagina(ctx3, s)
    C.entrar(p3, 'u_admin')
    p3.click('#btnMenuUsuario')
    p3.click('#btnMenuAssinaturasEquipe')
    p3.wait_for_selector('#dlgAssinaturasEquipe[open] [data-senha-acao="zerar"][data-servidor="u_fiscal2"]', timeout=15000)
    p3.click('[data-senha-acao="zerar"][data-servidor="u_fiscal2"]')
    p3.fill('#maMotivo', 'Fiscal relatou que a senha pode ter sido vista.')
    p3.click('#maConfirmar')
    assert C.esperar(lambda: sql("select zerada_em is not null and resumo is null from app.assinatura_senhas where servidor_id = 'u_fiscal2'") == 't', 15)
    ctx3.close()
    abrir_menu_senha(page)
    assert 'zerada pela administração' in page.inner_text('#saSituacao'), page.inner_text('#saSituacao')
    page.click('#saCancelar')
    ok('a administração zera a senha com motivo; o fiscal vê "zerada pela administração: crie outra"')
    ctx.close()


# ------------------------------------------------------------------------------------------------------------------- devolução
def devolucao(b, s):
    ctx = contexto(b)
    page = pagina(ctx, s)
    C.entrar(page, 'u_fiscal')
    liberar_limite('u_fiscal')
    if sql("select count(*) from app.assinatura_senhas where servidor_id = 'u_fiscal' and resumo is not null") != '1':
        criar_senha_rpc('u_fiscal')
    did = ficha_concluir(page, 'Restaurante Fictício Devolvido Ltda')
    legado = ficha_concluir(page, 'Bar Fictício Anterior à Assinatura Ltda')
    for x in (did, legado):   # concluídas e enviadas; o fiscal ainda não assina
        abrir_ficha(page, x)
        tocar_assinar(page)
        esperar_dialogo(page)
        page.click('#arCancelar')
        page.wait_for_timeout(500)
    assert sql(f"select count(*) from dfp_demandas where id in ('{did}', '{legado}') and status = 'Concluída'") == '2'
    C.ficha_anterior_a_assinatura(legado)
    # chefia: concluída na vigência e NÃO assinada → sem "Validar" (assinar → validar); a anterior à assinatura → como antes
    ctx2 = contexto(b, 1280, 800)
    p2 = pagina(ctx2, s)
    C.entrar(p2, 'u_coord')
    p2.evaluate("(id) => window.__DFP_ARMAZ__.abrirFicha(id)", did)
    p2.wait_for_selector('#fichaChefiaBox:not(.hidden)')
    p2.wait_for_function("() => /não assinou/.test(document.getElementById('chefiaAssinaturaNota').textContent)", timeout=10000)
    assert not p2.is_visible('#btnChefiaValidar') and p2.is_visible('#btnChefiaNaoValidar')
    p2.evaluate("(id) => window.__DFP_ARMAZ__.abrirDetalhe(id)", did)
    p2.wait_for_selector('[data-nota-assinatura="bloqueia"]', timeout=10000)
    assert not p2.is_visible('#btnModalValidar')
    p2.click('#btnFecharModal')
    p2.evaluate("(id) => window.__DFP_ARMAZ__.abrirDetalhe(id)", legado)
    p2.wait_for_selector('[data-nota-assinatura="antiga"]', timeout=10000)
    assert p2.is_visible('#btnModalValidar')
    p2.click('#btnFecharModal')
    ok('assinar → validar: ficha concluída na vigência e ainda não assinada — a chefia não vê "Validar" (ficha e detalhe, com o aviso '
       '"relatório não assinado"); ficha anterior à assinatura — "Validar" como antes')
    abrir_ficha(page, did)
    tocar_assinar(page)
    esperar_dialogo(page)
    assinar_no_dialogo(page, PIN['u_fiscal'])
    page.wait_for_timeout(1500)
    sincronizar(p2)   # a cópia da chefia recebe a ficha assinada (com o caminho do PDF)
    # chefia devolve pela ficha
    p2.evaluate("(id) => window.__DFP_ARMAZ__.abrirFicha(id)", did)
    p2.wait_for_selector('#fichaChefiaBox:not(.hidden)')
    p2.wait_for_selector('#chefiaAssinaturaNota:not(.hidden)', timeout=10000)
    assert 'Relatório assinado' in p2.inner_text('#chefiaAssinaturaNota') and p2.is_visible('#btnChefiaValidar')
    assert p2.is_disabled('#fvRazaoSocial') and not p2.is_disabled('#chefiaParecer'), 'travada para a chefia, mas a validação continua livre'
    # revisão de segurança 1 (B1): devolver ficha ASSINADA exige o parecer (≥ 15 caracteres) — com parecer curto, nada é gravado
    p2.fill('#chefiaParecer', 'curto')
    p2.click('#btnChefiaNaoValidar')
    p2.wait_for_timeout(700)
    assert sql(f"select validacao_status from dfp_demandas where id = '{did}'") != 'Não Validada', 'parecer curto não devolve ficha assinada'
    assert 'mínimo de 15' in p2.inner_text('#toastContainer'), p2.inner_text('#toastContainer')
    p2.fill('#chefiaParecer', 'Falta a foto da fachada do estabelecimento.')
    p2.click('#btnChefiaNaoValidar')
    assert C.esperar(lambda: sql(f"select validacao_status from dfp_demandas where id = '{did}'") == 'Não Validada', 15)
    assert C.esperar(lambda: assinatura_bd(did, None)[0]['motivo'] == 'devolucao_chefia', 10)
    ok('chefia: ficha assinada fica travada também para ela, mas a validação continua; "Não Validar" destrava (assinatura substituída '
       'por devolução)')
    # antes da nova assinatura: "Validar" não aparece (pela ficha nem pelo detalhe)
    p2.evaluate("(id) => window.__DFP_ARMAZ__.abrirFicha(id)", did)
    p2.wait_for_function("() => /não assinado/.test(document.getElementById('chefiaAssinaturaNota').textContent)", timeout=10000)
    assert not p2.is_visible('#btnChefiaValidar') and p2.is_visible('#btnChefiaNaoValidar')
    p2.evaluate("(id) => window.__DFP_ARMAZ__.abrirDetalhe(id)", did)
    p2.wait_for_selector('[data-nota-assinatura="bloqueia"]', timeout=10000)
    assert not p2.is_visible('#btnModalValidar')
    p2.click('#btnFecharModal')
    # aparelho desatualizado da chefia valida mesmo assim: recusa definitiva, sem laço
    p2.evaluate("(id) => window.__DFP_ARMAZ__.alterarEEnviar(id, { validacaoStatus: 'Validada', validacaoParecer: 'ok' })", did)
    assert C.esperar(lambda: next((x for x in C.estado(p2)['demandas'] if x['id'] == did), {}).get('_erroSyncCodigo') == 'DFP_AGUARDANDO_ASSINATURA', 15)
    n0 = len(chamadas('dfp_salvar_demanda', did))
    for _ in range(2):
        C.disparar_sync(p2)
        p2.wait_for_timeout(1500)
    novas = chamadas('dfp_salvar_demanda', did)[n0:]
    assert not novas, ('a validação recusada não pode ser reenviada sozinha', [(c['args']['p_demanda'].get('validacaoStatus'), c.get('erro')) for c in novas])
    p2.click('#offlineBanner')
    p2.wait_for_selector(f'#syncQueueList [data-usar-versao-servidor="{did}"]', timeout=10000)
    assert 'aguarda a nova assinatura' in p2.inner_text('#syncQueueList')
    p2.click(f'[data-usar-versao-servidor="{did}"]')
    assert C.esperar(lambda: did not in C.fila(p2), 10)
    p2.click('#btnFecharSyncModal') if p2.is_visible('#btnFecharSyncModal') else p2.evaluate("() => document.getElementById('modalSyncQueue').classList.add('hidden')")
    ok('antes da nova assinatura a chefia não vê "Validar" (ficha e detalhe); a validação de um aparelho desatualizado é recusa '
       'definitiva DFP_AGUARDANDO_ASSINATURA — sem reenvio automático, com "Desfazer a validação" na fila')
    # fiscal corrige, conclui e assina de novo
    liberar_limite('u_fiscal')
    sincronizar(page)
    abrir_ficha(page, did)
    assert not page.is_disabled('#fvIrregularidades')
    assert 'devolvida pela chefia' in page.inner_text('#fichaAssinaturaPainel').lower()
    page.fill('#fvIrregularidades', SEM_IRREG + ' Foto da fachada anexada ao processo.')
    tocar_assinar(page)
    esperar_dialogo(page)
    assinar_no_dialogo(page, PIN['u_fiscal'])
    assert [x['versao'] for x in assinatura_bd(did)] == [2]
    # agora a chefia valida (com a cópia atualizada pela sincronização)
    sincronizar(p2)
    p2.evaluate("(id) => window.__DFP_ARMAZ__.abrirFicha(id)", did)
    p2.wait_for_function("() => /Relatório assinado/.test(document.getElementById('chefiaAssinaturaNota').textContent)", timeout=10000)
    assert p2.is_visible('#btnChefiaValidar')
    p2.click('#btnChefiaValidar')
    assert C.esperar(lambda: sql(f"select validacao_status from dfp_demandas where id = '{did}'") == 'Validada', 15)
    ctx2.close()
    ctx.close()
    ok('devolvida: o fiscal corrige e assina de novo (versão 2); só então a chefia valida (assinar → validar)')


# ------------------------------------------------------------------------------------------------------------------- verificação
def verificacao(b, s):
    a = json.loads(sql("select json_build_object('codigo', codigo, 'pdf_path', pdf_path) from dfp_relatorio_assinaturas where situacao = 'valida' and pdf_path is not null order by assinado_em limit 1"))
    ctx = contexto(b)
    page = pagina(ctx, s)
    C.entrar(page, 'u_coord')
    page.click('#btnMenuUsuario')
    page.click('#btnMenuAssinaturasEquipe')
    page.wait_for_selector('#dlgAssinaturasEquipe[open]')
    page.fill('#aeqCodigo', a['codigo'].lower())
    page.click('#formVerificarCodigo button[type=submit]')
    page.wait_for_selector('#aeqVerificacao [data-verificacao="sim"]', timeout=10000)
    t = page.inner_text('#aeqVerificacao')
    assert 'válida' in t and 'confere' in t, t
    page.fill('#aeqCodigo', 'ABCD-EFGH-JKLM')
    page.click('#formVerificarCodigo button[type=submit]')
    page.wait_for_selector('#aeqVerificacao [data-verificacao="nao"]', timeout=10000)
    ctx.close()
    ok('verificação interna: a chefia confere o relatório pelo código (minúsculas aceitas); código inexistente → "não encontrado"')


# ------------------------------------------------------------------------------------------------------------------- PDF assinado
def pdf_assinado_real(b, s):
    """o PDF assinado de verdade (gerador real): o bloco com o travessão e os acentos certos e o código em todas as páginas"""
    ctx = contexto_hd(b, jspdf_real=True)
    page = pagina(ctx, s)
    C.entrar(page, 'u_fiscal')
    liberar_limite('u_fiscal')
    if sql("select count(*) from app.assinatura_senhas where servidor_id = 'u_fiscal' and resumo is not null") != '1':
        criar_senha_rpc('u_fiscal')
    did = ficha_concluir(page, 'Livraria Fictícia do PDF Ltda')
    tocar_assinar(page)
    esperar_dialogo(page)
    dl = assinar_no_dialogo(page, PIN['u_fiscal'])
    arq = os.path.join(TELAS, 'relatorio_assinado.pdf')
    os.makedirs(TELAS, exist_ok=True)
    dl.save_as(arq)
    dados = open(arq, 'rb').read()
    bloco = rpc('u_fiscal', 'dfp_relatorio_situacao', {'p_demanda_id': did})['data']['assinatura']['bloco_pdf']
    t = re.sub(r'\s+', ' ', texto_pdf_real(dados))
    assert 'ASSINATURA ELETRÔNICA INTERNA DO DFP' in t, t[:600]
    palavras = bloco.split()
    assert all(w in t for w in palavras), ([w for w in palavras if w not in t], t[:800])
    assert '— código verificador' in t and 'a oficial é a do SEI' in t
    import hashlib
    reg = assinatura_bd(did)[0]
    assert hashlib.sha256(dados).hexdigest() == reg['pdf_sha256'], 'o arquivo baixado é o registrado'
    imagem_pdf(arq, '08_pdf_assinado_pagina_com_bloco')
    ctx.close()
    ok('PDF assinado (gerador real): bloco com o travessão e os acentos certos, código no rodapé e o SHA-256 do arquivo baixado = o registrado')


# ------------------------------------------------------------------------------------------------------------------- liberação e troca (revisão de segurança 1, A1)
def liberacao_troca(b, s):
    """a senha CRIADA nasce aguardando a liberação da chefia (criar = senha de login; a assinatura é recusada e o app explica);
    a chefia a libera com motivo; TROCAR exige a senha de assinatura ATUAL (e não a de login)"""
    sql("delete from app.assinatura_senhas where servidor_id = 'u_fiscal2'")
    ctx = contexto(b)
    page = pagina(ctx, s)
    C.entrar(page, 'u_fiscal2')
    # criar: pede a senha de LOGIN; depois, "aguarda a liberação" (com a lista de quem libera)
    abrir_menu_senha(page)
    assert page.is_visible('#saLinhaLogin') and not page.is_visible('#saLinhaAtual'), 'sem senha: criar pede a senha de login'
    preencher_senha(page, C.SENHA['u_fiscal2'], PIN['u_fiscal2'])
    page.wait_for_selector('#dlgSenhaAssinatura', state='hidden', timeout=10000)
    assert sql("select liberada_em is null from app.assinatura_senhas where servidor_id = 'u_fiscal2'") == 't'
    abrir_menu_senha(page)
    t = page.inner_text('#saSituacao')
    assert 'AGUARDA A LIBERAÇÃO' in t, t
    page.click('#saCancelar')
    ok('criar a senha pede a senha de login e ela nasce aguardando a liberação da chefia (a tela de senha mostra "AGUARDA A LIBERAÇÃO")')
    # assinar antes da liberação: o app explica e entrega só o rascunho NÃO assinado
    did = ficha_concluir(page, 'Floricultura Fictícia da Liberação Ltda')
    n0 = len(chamadas('dfp_relatorio_assinar', did))
    page.evaluate("() => { window.__pdfTextos = []; }")
    tocar_assinar(page)
    page.wait_for_selector('#fichaFinalResultado', state='visible', timeout=40000)
    txt = page.inner_text('#fichaFinalResultado')
    assert 'aguarda a liberação' in txt and 'NÃO assinado' in txt, txt
    assert len(chamadas('dfp_relatorio_assinar', did)) == n0 and not assinatura_bd(did), 'nada é assinado antes da liberação'
    ok('assinar antes da liberação: o app explica ("aguarda a liberação da chefia") e entrega só o rascunho NÃO assinado; nenhuma assinatura')
    # a chefia vê em "Precisa de você" e libera, com motivo
    ctx2 = contexto(b)
    p2 = pagina(ctx2, s)
    C.entrar(p2, 'u_coord')
    C.ir_aba(p2, 'distribuicao')
    p2.wait_for_selector('#distAssinaturas [data-senha-aguardando-liberacao="u_fiscal2"]', timeout=20000)
    # 2.14.4 (2ª revisão de segurança, item 2): hora da criação e aparelho, para a confirmação por telefone
    cri = p2.inner_text('#distAssinaturas [data-senha-criacao="u_fiscal2"]')
    assert cri.startswith('Criada em') and ' no ' in cri and 'aparelho' in cri, cri
    p2.click('#btnMenuUsuario')
    p2.click('#btnMenuAssinaturasEquipe')
    p2.wait_for_selector('#dlgAssinaturasEquipe[open] [data-senha-acao="liberar"][data-servidor="u_fiscal2"]', timeout=15000)
    assert p2.inner_text('#aeqSenhas [data-senha-criacao="u_fiscal2"]').startswith('Criada em'), 'Assinaturas da equipe mostra a criação'
    p2.click('[data-senha-acao="liberar"][data-servidor="u_fiscal2"]')
    p2.fill('#maMotivo', 'curto')
    p2.click('#maConfirmar')
    assert sql("select liberada_em is null from app.assinatura_senhas where servidor_id = 'u_fiscal2'") == 't', 'motivo curto não libera'
    p2.fill('#maMotivo', 'Liguei para o fiscal e ele confirmou que criou a senha.')
    p2.click('#maConfirmar')
    assert C.esperar(lambda: sql("select liberada_em is not null from app.assinatura_senhas where servidor_id = 'u_fiscal2'") == 't', 15)
    ctx2.close()
    ok('a chefia vê a senha aguardando liberação em "Precisa de você" e a libera com motivo (≥ 10 caracteres) em "Assinaturas da equipe"')
    # trocar: pede a senha de assinatura ATUAL; atual errada é recusada; atual certa troca (e a de login não aparece)
    page.wait_for_timeout(62000)   # limite por minuto do servidor
    abrir_menu_senha(page)
    assert page.is_visible('#saLinhaAtual') and not page.is_visible('#saLinhaLogin'), 'com senha criada, trocar pede a senha de assinatura atual'
    nova = '927351'
    page.fill('#saSenhaAtual', '111110')
    page.fill('#saNova', nova)
    page.fill('#saConfirma', nova)
    page.click('#saSalvar')
    t = erro_senha(page)
    assert 'atual incorreta' in t and 'tentativa' in t, t
    assert page.input_value('#saSenhaAtual') == '' and page.input_value('#saNova') == '', 'campos limpos depois de cada envio'
    page.fill('#saSenhaAtual', PIN['u_fiscal2'])
    page.fill('#saNova', nova)
    page.fill('#saConfirma', nova)
    page.click('#saSalvar')
    page.wait_for_selector('#dlgSenhaAssinatura', state='hidden', timeout=10000)
    ultima = chamadas('dfp_assinatura_definir_senha')[-1]['args']['p']
    assert 'senha_atual' in ultima and 'senha_login' not in ultima, list(ultima)
    PIN['u_fiscal2'] = nova
    ok('trocar a senha: pede a senha de assinatura ATUAL (nunca a de login); atual errada é recusada com a contagem; a certa troca')
    # liberada, a senha assina
    tocar_assinar(page)
    esperar_dialogo(page)
    assinar_no_dialogo(page, PIN['u_fiscal2'])
    assert len(assinatura_bd(did)) == 1
    ok('liberada, a senha (já trocada) assina o relatório')
    ctx.close()


# ------------------------------------------------------------------------------------------------------------------- sem vazamento
def sem_vazamento(b, s):
    nova_pin = '927351'   # fictícia e não trivial: a troca exige a senha de assinatura ATUAL (revisão de segurança 1, A1)
    segredos = [PIN['u_fiscal'], PIN['u_fiscal2'], PIN['u_coord'], nova_pin, C.SENHA['u_fiscal'], C.SENHA['u_fiscal2'], C.SENHA['u_coord']]
    ctx = contexto(b)
    page = pagina(ctx, s)
    C.entrar(page, 'u_fiscal')
    liberar_limite('u_fiscal')
    # troca a senha de assinatura (senha de assinatura ATUAL + nova) e assina uma ficha neste aparelho
    if sql("select count(*) from app.assinatura_senhas where servidor_id = 'u_fiscal' and resumo is not null") != '1':
        criar_senha_rpc('u_fiscal')
    abrir_menu_senha(page)
    assert page.is_visible('#saLinhaAtual') and not page.is_visible('#saLinhaLogin'), 'com senha criada, a troca pede a senha de assinatura atual'
    page.fill('#saSenhaAtual', PIN['u_fiscal'])
    page.fill('#saNova', nova_pin)
    page.fill('#saConfirma', nova_pin)
    page.click('#saSalvar')
    page.wait_for_selector('#dlgSenhaAssinatura', state='hidden', timeout=10000)
    PIN['u_fiscal'] = nova_pin   # a senha trocada é a que vale para os cenários seguintes (layout)
    ficha_concluir(page, 'Ótica Fictícia Sem Vazamento Ltda')
    tocar_assinar(page)
    esperar_dialogo(page)
    assinar_no_dialogo(page, nova_pin)
    page.wait_for_timeout(1500)
    dump = page.evaluate("""async () => {
      const out = [];
      for (let i = 0; i < localStorage.length; i++) { const k = localStorage.key(i); out.push(k + '=' + localStorage.getItem(k)); }
      for (let i = 0; i < sessionStorage.length; i++) { const k = sessionStorage.key(i); out.push(k + '=' + sessionStorage.getItem(k)); }
      const dbs = indexedDB.databases ? await indexedDB.databases() : [];
      for (const info of dbs) {
        const db = await new Promise((ok, no) => { const r = indexedDB.open(info.name); r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error); });
        for (const st of db.objectStoreNames) {
          const todos = await new Promise((ok) => { const r = db.transaction(st).objectStore(st).getAll(); r.onsuccess = () => ok(r.result); r.onerror = () => ok([]); });
          out.push(info.name + '/' + st + '=' + JSON.stringify(todos, (k, v) => (v instanceof Blob ? '[blob]' : v)));
        }
        db.close();
      }
      out.push('inputs=' + [...document.querySelectorAll('input')].map((i) => i.value).join('|'));
      return out.join('\\n');
    }""")
    vazou = [x for x in segredos if x in dump]
    if vazou: print([ln[:300] for ln in dump.split('\n') if any(x in ln for x in vazou)])
    assert not vazou, ('senha guardada no aparelho (localStorage/sessionStorage/IndexedDB/campos)', vazou)
    tele = json.dumps([c for c in C.chamadas() if c.get('rpc') and 'telemetria' in c['rpc'] or (c.get('rpc') or '').startswith('dfp_erro')], ensure_ascii=False)
    vazou = [x for x in segredos if x in tele]
    assert not vazou, ('senha na telemetria', vazou)
    outras = json.dumps([c for c in C.chamadas() if c.get('rpc') not in ('dfp_assinatura_definir_senha', 'dfp_relatorio_assinar')], ensure_ascii=False)
    vazou = [x for x in segredos if x in outras]
    assert not vazou, ('senha enviada fora das duas chamadas que a exigem', vazou)
    vazou = [x for x in segredos if any(x in m for m in CONSOLE)]
    assert not vazou, ('senha no console', vazou)
    ctx.close()
    ok('a senha de assinatura e a senha de login não ficam no localStorage, sessionStorage, IndexedDB nem nos campos; não vão para a '
       'telemetria, para o console nem para nenhuma chamada além das duas que as exigem')


# ------------------------------------------------------------------------------------------------------------------- layout
def layout(b, s):
    import layout_comum as L
    medidas = []
    for (w, h) in ((360, 740), (390, 844)):
        tam = f'{w}x{h}'
        ctx = contexto(b, w, h)
        page = pagina(ctx, s)
        C.entrar(page, 'u_fiscal')
        liberar_limite('u_fiscal')
        if sql("select count(*) from app.assinatura_senhas where servidor_id = 'u_fiscal' and resumo is not null") != '1':
            criar_senha_rpc('u_fiscal')
        # uma ficha aguardando assinatura (Precisa de você) e uma assinada com pedido pendente
        did = ficha_concluir(page, f'Layout Fictício Aguardando {tam} Ltda')
        tocar_assinar(page)   # concluída e enviada; o fiscal desiste na tela de assinatura → "aguardando assinatura"
        esperar_dialogo(page)
        page.click('#arCancelar')
        page.wait_for_timeout(800)
        C.ir_aba(page, 'minhas-demandas')
        page.wait_for_selector(f'#mdAssinaturas [data-aguardando-assinatura="{did}"]', timeout=15000)
        page.evaluate("() => window.scrollTo(0, 0)")
        medidas.append(L.medir(page, f'fiscal: Precisa de você {tam}', ['#mdAssinaturas']))
        page.click(f'#mdAssinaturas [data-assinar-ficha="{did}"]')
        esperar_dialogo(page)
        medidas.append(L.medir(page, f'tela de assinatura {tam}', ['#dlgAssinarRelatorio']))
        assinar_no_dialogo(page, PIN['u_fiscal'])
        page.evaluate("() => window.scrollTo(0, 0)")
        page.wait_for_selector('#fichaAssinaturaPainel [data-assin-acao="pedir"]', timeout=10000)
        medidas.append(L.medir(page, f'ficha travada {tam}', ['#fichaAssinaturaPainel', '#fichaSomenteLeituraBanner', '#sec-finalizar']))
        page.click('#fichaAssinaturaPainel [data-assin-acao="pedir"]')
        page.wait_for_selector('#dlgPedirAlteracao[open]')
        medidas.append(L.medir(page, f'pedido de alteração {tam}', ['#dlgPedirAlteracao']))
        page.fill('#paJustificativa', 'Preciso corrigir o endereço digitado com o número errado.')
        page.click('#paEnviar')
        page.wait_for_selector('#dlgPedirAlteracao', state='hidden', timeout=10000)
        abrir_menu_senha(page)
        medidas.append(L.medir(page, f'senha de assinatura {tam}', ['#dlgSenhaAssinatura']))
        page.click('#saCancelar')
        C.sair(page)
        C.entrar(page, 'u_coord', goto=False)
        C.ir_aba(page, 'distribuicao')
        page.wait_for_selector('#distAssinaturas [data-pedido-decidir]', timeout=20000)
        page.evaluate("() => window.scrollTo(0, 0)")
        medidas.append(L.medir(page, f'chefia: Precisa de você {tam}', ['#distAssinaturas']))
        page.click('#btnAbrirAssinaturasEquipe')
        page.wait_for_selector('#dlgAssinaturasEquipe[open] [data-decidir]', timeout=15000)
        medidas.append(L.medir(page, f'chefia: assinaturas da equipe {tam}', ['#dlgAssinaturasEquipe']))
        page.click('#aeqFechar')
        C.sair(page)
        ctx.close()
    print(L.tabela(medidas), flush=True)
    det = L.detalhes(medidas)
    ruins = [m for m in medidas if L.problemas(m)]
    assert not ruins, 'layout do celular (assinatura): ' + det
    ok(f'layout do celular nas telas da assinatura ({len(medidas)} medições em 360x740 e 390x844): sem sobra lateral, alvos ≥ 44 px, '
       'nada coberto')


def main():
    C.preparar_banco()
    procs = C.subir()
    s = C.Suite('ASSINATURA DO RELATÓRIO v2.14.2 (celular 390x844 e 360x740)')
    so = [x for x in os.environ.get('DFP_CU_CENARIOS', '').split(',') if x]
    cenarios = [fluxo_completo, fila_sem_laco, sem_rede, devolucao, verificacao, pdf_assinado_real, bloqueio, liberacao_troca, sem_vazamento, layout]
    try:
        with sync_playwright() as p:
            b = C.navegador(p)
            for c in cenarios:
                if so and c.__name__ not in so:
                    continue
                print(f'-- {c.__name__}', flush=True)
                c(b, s)
            b.close()
    finally:
        C.descer(procs)
    s.fim()


if __name__ == '__main__':
    main()
