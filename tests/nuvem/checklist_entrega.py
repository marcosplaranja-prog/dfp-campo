#!/usr/bin/env python3
"""v2.11 — conferência REAL da entrega e ciência no Supabase de DEMONSTRAÇÃO (dados fictícios), com o nível mínimo de ciência:
  A) TERMO DE ORIENTAÇÃO de PF (mínimo S1): entrega pessoal → QR "confirmação no celular do recebedor" → na função pública
     confirmar-recebimento: confirmar sem abrir o documento é recusado ('pdf_nao_acessado'); acessar_pdf com nonce; CPF errado
     recusado ('cpf_nao_confere'); CPF certo com nonce → ciência S1; link de uso único; comprovante de ciência gerado pela função
     validar-documento (ação "comprovante"), o mesmo arquivo (SHA-256) na segunda vez; consultar/confirmar devolvem o fuso
     do município (a página mostra a hora da ciência nele).
  B) INTIMAÇÃO de PJ (mínimo N2): a opção S1 NÃO aparece; entrega pessoal por VIA ASSINADA à mão (checklist + foto fictícia)
     → ciência M2, prazo contado do 1º dia útil seguinte; comprovante pelo validador.
  D) TERMO DE ORIENTAÇÃO de PJ por E-MAIL (ler-documento, enviar_email_doc — o banco confere a entrega ANTES do envio):
     confirmação S1 remota do REPRESENTANTE LEGAL com o QSA conferido pela própria função (QSA fictício da demonstração;
     a prova é gravada no servidor e só o id vai ao banco). Só roda fora de produção (o link de teste só volta com o
     e-mail simulado); em produção a etapa é pulada e isso é dito na saída.
  C) link de e-mail da v2.10 (dfp_comunicacoes_tokens): responde 'substituido' e nunca registra ciência
     (informe um token antigo em DFP_TOKEN_EMAIL_ANTIGO; sem ele, a etapa é pulada e isso é dito na saída).
Uso: DFP_CHROME=/opt/pw-browsers/chromium python3 tests/nuvem/checklist_entrega.py [--municipio niteroi]
Login do fiscal de demonstração: DFP_EMAIL/DFP_SENHA ou o arquivo local de acessos da demonstração (nunca versionado)."""
import argparse, base64, functools, hashlib, http.server, json, os, re, secrets, sys, tempfile, threading, time, urllib.parse, urllib.request
from playwright.sync_api import sync_playwright

RAIZ = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
URL = os.environ.get('DFP_URL', 'https://uzvcibmiuaocljzdldti.supabase.co')
CHAVE = os.environ.get('DFP_CHAVE', 'sb_publishable_9a4BYNyWeh4erRCcwu9tsw_62XNTsFV')   # chave PÚBLICA (publishable) do projeto demo


def funcao(nome, corpo):
    r = urllib.request.Request(f'{URL}/functions/v1/{nome}', method='POST', data=json.dumps(corpo).encode(),
                               headers={'apikey': CHAVE, 'Authorization': 'Bearer ' + CHAVE, 'Content-Type': 'application/json',
                                        'User-Agent': 'Mozilla/5.0 (Linux; Android 14) Chrome/130 Mobile (checklist DFP - recebedor ficticio)'})
    try:
        with urllib.request.urlopen(r, timeout=90) as x:
            return json.loads(x.read())
    except urllib.error.HTTPError as e:
        try:
            return json.loads(e.read())
        except Exception:
            return {'status': f'http_{e.code}'}


def confirmar(corpo):
    return funcao('confirmar-recebimento', corpo)


def credenciais(municipio):
    if os.environ.get('DFP_EMAIL') and os.environ.get('DFP_SENHA'):
        return os.environ['DFP_EMAIL'], os.environ['DFP_SENHA']
    arq = os.path.join(RAIZ, 'ACESSOS-DEMO.CONFIDENCIAL.txt')   # gerado localmente, fora do git
    senhas = dict(re.findall(r'(\S+@\S+\.dfp-demo\.test)\s+(Dfp-\S+)', open(arq, encoding='utf-8').read()))
    email = next(e for e in senhas if e.startswith('fiscal.') and e.endswith(f'{municipio}.dfp-demo.test'))
    return email, senhas[email]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--municipio', default='niteroi')
    ap.add_argument('--saida', default=os.path.join(RAIZ, 'build', 'capturas-v211'))
    a = ap.parse_args()
    os.makedirs(a.saida, exist_ok=True)
    email, senha = credenciais(a.municipio)
    falhas = []

    def ok(c, t):
        print(f"  {'✓' if c else '✗'} {t}")
        if not c:
            falhas.append(t)

    # foto FICTÍCIA da via assinada (imagem 1x1)
    foto = os.path.join(tempfile.mkdtemp(), 'via-ficticia.png')
    open(foto, 'wb').write(base64.b64decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='))

    class Silencioso(http.server.SimpleHTTPRequestHandler):
        def log_message(self, *x):
            pass
    srv = http.server.ThreadingHTTPServer(('127.0.0.1', 8797), functools.partial(Silencioso, directory=os.path.join(RAIZ, 'build', 'publicar', 'dfp-demo')))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    proxy = os.environ.get('HTTPS_PROXY') or os.environ.get('https_proxy')
    erros = []
    with sync_playwright() as p:
        b = p.chromium.launch(executable_path=os.environ.get('DFP_CHROME') or None, args=['--no-sandbox'],
                              **({'proxy': {'server': proxy, 'bypass': '127.0.0.1,localhost'}} if proxy else {}))
        ctx = b.new_context(service_workers='block', viewport={'width': 390, 'height': 844}, is_mobile=True, has_touch=True, accept_downloads=True,
                            geolocation={'latitude': -22.8949, 'longitude': -43.1239, 'accuracy': 15}, permissions=['geolocation'])   # posição fictícia
        pg = ctx.new_page()
        pg.on('pageerror', lambda e: erros.append(str(e)))
        pg.on('console', lambda m: print('CONSOLE', m.type, m.text[:200]) if m.type in ('error', 'warning') else None)

        def _resposta(r):
            if r.status >= 400 and 'supabase.co' in r.url:
                try:
                    print('RESPOSTA', r.status, r.url.split('.co')[-1][:80], r.text()[:300])
                except Exception:
                    pass
        pg.on('response', _resposta)
        pg.on('dialog', lambda d: d.accept())
        pg.goto('http://127.0.0.1:8797/index.html', wait_until='domcontentloaded')
        pg.fill('#loginEmailInput', email)
        pg.fill('#loginSenhaInput', senha)
        pg.click('#formTelaLogin button[type=submit]')
        pg.wait_for_selector('#view-minhas-demandas:not(.hidden)', timeout=45000)
        pg.wait_for_timeout(6000)   # talão digital reservado no login
        sufixo = time.strftime('%H%M%S')

        def emitir(tipo, razao, documento, extra=None):
            if pg.is_visible('#modalEmitirDoc'):
                pg.click('#btnFecharEmitirDoc')   # fecha o documento da etapa anterior
            if not pg.is_visible('#btnNovaOficio'):
                pg.locator('[data-tab="minhas-demandas"]:visible').first.click()   # volta à lista de demandas
                pg.wait_for_selector('#btnNovaOficio', state='visible', timeout=15000)
            pg.click('#btnNovaOficio')
            pg.wait_for_selector('#view-ficha:not(.hidden)')
            pg.fill('#fvRazaoSocial', razao)
            pg.fill('#fvEndereco', 'Rua Fictícia da Conferência, 211')
            pg.fill('#fvCnpj', documento)
            pg.fill('#fvIrregularidades', 'Mesas e cadeiras ocupando todo o passeio público, sem autorização (fictício)')
            pg.click('#btnSalvarRascunho')
            pg.wait_for_timeout(1500)
            pg.click('#btnEmitirDocFicha')
            pg.wait_for_selector('#modalEmitirDoc:not(.hidden)')
            pg.select_option('#edTipo', tipo)
            (extra or (lambda: None))()
            try:
                # v2.11.2: o PDF emitido ABRE NA TELA (visualizador do app); confere que foi desenhado e fecha
                pg.click('#btnEdGerarPdf')
                pg.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=60000)
                pg.wait_for_selector('#verPdfPaginas canvas[data-pagina="1"]', timeout=60000)
                pg.click('#btnVerPdfFechar')
            except Exception:
                pg.screenshot(path=os.path.join(a.saida, f'erro_emissao_{tipo[:3]}.png'))
                print('ALERTA:', pg.inner_text('#edValidationAlert') if pg.is_visible('#edValidationAlert') else '-')
                raise
            pg.wait_for_function("() => /falta assinar/.test(document.getElementById('edStatusBadge').textContent)", timeout=60000)
            numero = pg.input_value('#edNumero')
            pg.wait_for_selector('#btnEdAssinarDemo:not(.hidden)', timeout=20000)
            pg.click('#btnEdAssinarDemo')
            pg.wait_for_selector('#edPassoEntregar:not(.hidden)', timeout=20000)
            return numero

        def sessao_fiscal():
            return pg.evaluate("() => { const k = Object.keys(localStorage).find((x) => x === 'dfp_campo_auth_v2' || /^sb-.*-auth-token$/.test(x));"
                               " try { return k ? JSON.parse(localStorage.getItem(k)).access_token : ''; } catch (e) { return ''; } }")

        def documento(numero):
            # id e código verificador lidos do banco com a sessão do próprio fiscal (RLS: só documentos do município dele)
            jwt = sessao_fiscal()
            if not jwt:
                return {}
            q = urllib.request.Request(f'{URL}/rest/v1/dfp_documentos?select=id,codigo_verificacao&numero_doc=eq.{urllib.parse.quote(numero)}',
                                       headers={'apikey': CHAVE, 'Authorization': 'Bearer ' + jwt})
            with urllib.request.urlopen(q, timeout=60) as x:
                linhas = json.loads(x.read())
            return linhas[0] if linhas else {}

        def codigo_do_documento(numero):
            return documento(numero).get('codigo_verificacao', '')

        def como_fiscal(nome, corpo):
            r = urllib.request.Request(f'{URL}/functions/v1/{nome}', method='POST', data=json.dumps(corpo).encode(),
                                       headers={'apikey': CHAVE, 'Authorization': 'Bearer ' + sessao_fiscal(), 'Content-Type': 'application/json'})
            try:
                with urllib.request.urlopen(r, timeout=90) as x:
                    return json.loads(x.read())
            except urllib.error.HTTPError as e:
                try:
                    return {'http': e.code, **json.loads(e.read())}
                except Exception:
                    return {'http': e.code}

        # ---------------------------------------------------------------- A) Termo de Orientação (PF) — S1
        print('== A) Termo de Orientação de pessoa física: confirmação S1 no celular do recebedor')
        num_a = emitir('TERMO DE ORIENTAÇÃO', f'Recebedor Fictício da Silva {sufixo}', '529.982.247-25')
        ok(num_a.startswith('TO') or '-' in num_a, f'termo {num_a} emitido e assinado (simulação do município de demonstração)')
        pg.click('[data-entrega="presencial"]')
        pg.fill('#edRecNome', 'Recebedor Fictício da Silva')
        pg.select_option('#edRecDocTipo', 'CPF')
        pg.fill('#edRecCpf', '529.982.247-25')
        pg.check('[name="edRecQualidade"][value="TITULAR"]')
        pg.check('#edRecMaior18')
        pg.check('#edRecDocConferido')
        ok(pg.locator('[name="edRecForma"][value="CONFIRMACAO_CELULAR"]').count() == 1, 'no Termo de Orientação a confirmação no celular (S1) é oferecida')
        pg.check('[name="edRecForma"][value="CONFIRMACAO_CELULAR"]')
        pg.click('#edFormPresencial button[type=submit]')
        pg.wait_for_selector('#edEntregaQr:not(.hidden)', timeout=20000)
        pg.screenshot(path=os.path.join(a.saida, 'A1_qr_s1.png'), full_page=False)
        token = pg.get_attribute('#edEntregaQrImg', 'data-link').split('confirmar=')[1]
        r = confirmar({'acao': 'consultar', 'token': token})
        ok(r.get('status') == 'pendente' and r.get('canal') == 'PRESENCIAL' and r.get('nivel_exigido') == 'S1',
           f"página pública mostra o documento {r.get('numero')}, canal presencial e nível S1 ({r.get('status')})")
        ok(bool(r.get('fuso')), f"consultar devolve o fuso do município para a página mostrar a hora da ciência ({r.get('fuso')})")
        nonce = secrets.token_urlsafe(32)
        ident = {'nome': 'Recebedor Fictício da Silva', 'cpf': '52998224725', 'qualidade': 'TITULAR', 'maior_idade': True,
                 'declaracao_versao': 'S1_V1', 'declaracao_aceita': True}
        r = confirmar({'acao': 'confirmar', 'token': token, 'nonce': nonce, 'sessao_servidor': False, 'identificacao': ident})
        ok(r.get('status') == 'pdf_nao_acessado', f"confirmar sem abrir o documento é recusado ({r.get('status')})")
        r = confirmar({'acao': 'acessar_pdf', 'token': token, 'nonce': nonce})
        pdf = base64.b64decode(r.get('pdf_base64') or '')
        ok(r.get('status') == 'ok' and pdf[:5] == b'%PDF-' and hashlib.sha256(pdf).hexdigest() == r.get('pdf_sha256'),
           'inteiro teor entregue ao navegador do recebedor (PDF íntegro: SHA-256 confere)')
        r = confirmar({'acao': 'confirmar', 'token': token, 'nonce': secrets.token_urlsafe(32), 'identificacao': ident})
        ok(r.get('status') == 'pdf_nao_acessado', 'outro navegador (nonce diferente) não confirma')
        r = confirmar({'acao': 'confirmar', 'token': token, 'nonce': nonce, 'identificacao': {**ident, 'cpf': '11144477735'}})
        ok(r.get('status') == 'cpf_nao_confere' and r.get('tentativas_restantes') == 4, 'CPF diferente do informado ao fiscal é recusado (restam 4 tentativas)')
        r = confirmar({'acao': 'confirmar', 'token': token, 'nonce': nonce, 'sessao_servidor': True, 'identificacao': ident})
        ok(r.get('status') == 'aparelho_do_fiscal', 'confirmação com sessão de servidor no aparelho é recusada')
        r = confirmar({'acao': 'confirmar', 'token': token, 'nonce': nonce, 'sessao_servidor': False, 'identificacao': ident})
        ok(r.get('status') == 'confirmado' and r.get('nivel') == 'S1' and len(r.get('protocolo') or '') == 64,
           'recebedor confirma com o próprio CPF → ciência S1 registrada (protocolo SHA-256)')
        ok(bool(r.get('fuso')) and bool(r.get('confirmado_em')), f"confirmação devolve confirmado_em e o fuso do município ({r.get('fuso')})")
        r = confirmar({'acao': 'confirmar', 'token': token, 'nonce': nonce, 'identificacao': ident})
        ok(r.get('status') == 'ja_confirmado', 'o link é de uso único')
        cc = confirmar({'acao': 'comprovante', 'token': token})
        ok(cc.get('status') == 'ok' and base64.b64decode(cc.get('pdf_base64') or '')[:5] == b'%PDF-', f"comprovante na página de confirmação ({cc.get('numero')})")
        pg.click('#btnEdEntregaAtualizar')
        pg.wait_for_function("() => /ciente/i.test(document.getElementById('edEntregaSituacao').textContent)", timeout=20000)
        pg.screenshot(path=os.path.join(a.saida, 'A2_ciente_s1.png'), full_page=False)
        cod_a = codigo_do_documento(num_a)
        if cod_a:
            v1 = funcao('validar-documento', {'acao': 'comprovante', 'numero': num_a, 'codigo': cod_a})
            v2 = funcao('validar-documento', {'acao': 'comprovante', 'numero': num_a, 'codigo': cod_a})
            ok(v1.get('status') == 'ok' and v1.get('numero') == f'{num_a}/CC' and v1.get('sha256') == v2.get('sha256') == cc.get('sha256')
               and hashlib.sha256(base64.b64decode(v1['pdf_base64'])).hexdigest() == v1['sha256'],
               'validador público devolve o MESMO comprovante (gravação única, SHA-256 confere)')
            ok(bool(v1.get('fuso')), f"comprovante com as datas no fuso do município ({v1.get('fuso')})")
        else:
            ok(False, 'código verificador do documento não encontrado na tela (comprovante pelo validador)')

        # ---------------------------------------------------------------- B) Intimação (PJ) — via assinada (M2)
        print('== B) Intimação de pessoa jurídica: mínimo N2 — via assinada à mão')

        def extra_int():
            pg.fill('#edExigencia', 'Retirar as mesas e cadeiras do passeio público')
            pg.fill('#edBaseLegal', 'Art. 121 da Lei 2.624/2008 (fictício)')
            pg.fill('#edSancaoPrevista', 'Art. 150 da Lei 2.624/2008 (fictício)')
            pg.fill('#edPrazo', '10')
        num_b = emitir('INTIMAÇÃO', f'Bar Conferência v2.11 {sufixo} (fictício)', '11.444.777/0001-61', extra_int)
        pg.click('[data-entrega="presencial"]')
        pg.fill('#edRecNome', 'Gerente Fictício Pereira')
        pg.select_option('#edRecDocTipo', 'CPF')
        pg.fill('#edRecCpf', '111.444.777-35')
        pg.check('[name="edRecQualidade"][value="PREPOSTO_GERENTE"]')
        if pg.locator('#edRecCargo').count():
            pg.fill('#edRecCargo', 'Gerente do turno')
        pg.check('#edRecMaior18')
        pg.check('#edRecDocConferido')
        ok(pg.locator('[name="edRecForma"][value="CONFIRMACAO_CELULAR"]').count() == 0, 'na Intimação a opção S1 (só confirmar no celular) não aparece')
        pg.check('[name="edRecForma"][value="VIA_ASSINADA"]')
        if pg.locator('#edRecGeoJustificativa').is_visible():
            pg.fill('#edRecGeoJustificativa', 'Conferência automatizada sem GPS no navegador de teste (fictício)')
        for chk in pg.locator('#edRecViaChecklist input[type=checkbox]').all():
            chk.check()
        pg.select_option('#edRecTeor', 'VIA_IMPRESSA')
        pg.set_input_files('#edRecVia', foto)
        # data e hora que constam da via assinada (obrigatória; aqui, 1 minuto atrás no relógio do aparelho)
        pg.fill('#edRecDataHora', pg.evaluate("() => new Date(Date.now() - 60000 - new Date().getTimezoneOffset() * 60000).toISOString().slice(0, 16)"))
        pg.click('#edFormPresencial button[type=submit]')
        pg.wait_for_timeout(2500)
        if pg.locator('#toastContainer').count() and pg.inner_text('#toastContainer').strip():
            print('MENSAGEM DO APP:', pg.inner_text('#toastContainer').strip()[:400])
        try:
            pg.wait_for_function("() => /ciente/i.test(document.getElementById('edEntregaSituacao').textContent)", timeout=30000)
        except Exception:
            print('AVISO DA TELA:', pg.inner_text('#toastContainer') if pg.locator('#toastContainer').count() else '-',
                  '|', pg.inner_text('#edSendFeedback') if pg.locator('#edSendFeedback').count() else '-')
            pg.screenshot(path=os.path.join(a.saida, 'erro_via_assinada.png'))
            raise
        sit = pg.inner_text('#edEntregaSituacao')
        ok('M2' in sit or 'via assinada' in sit.lower(), f'via assinada à mão registrada: {sit.strip()}')
        pg.screenshot(path=os.path.join(a.saida, 'B1_ciente_m2.png'), full_page=False)
        cod_b = codigo_do_documento(num_b)
        v = funcao('validar-documento', {'acao': 'comprovante', 'numero': num_b, 'codigo': cod_b}) if cod_b else {}
        ok(v.get('status') == 'ok', f"comprovante da Intimação pelo validador público ({v.get('numero')})")

        # ---------------------------------------------------------------- D) Termo de Orientação (PJ) por e-mail — S1 com QSA
        print('== D) Termo de Orientação de pessoa jurídica por e-mail: representante legal conferido no QSA (fictício)')
        num_d = emitir('TERMO DE ORIENTAÇÃO', f'Comércio Conferência v2.11 {sufixo} (fictício)', '11.444.777/0001-61')
        doc_d = documento(num_d)
        env = como_fiscal('ler-documento', {'action': 'enviar_email_doc', 'documento_id': doc_d.get('id', ''),
                                            'para': email,   # e-mail do próprio servidor: o banco recusa antes do envio
                                            'origem_canal': {'origem': 'INFORMADO_PELO_SUJEITO', 'referencia': 'conferência automatizada (fictícia)'}})
        ok(env.get('http') == 400 and 'DFP' not in str(env.get('error', '')),
           f"e-mail de servidor recusado pelo banco ANTES do envio ({env.get('error', env.get('http'))})")
        env = como_fiscal('ler-documento', {'action': 'enviar_email_doc', 'documento_id': doc_d.get('id', ''),
                                            'para': f'contato-{sufixo}@empresa-ficticia.test',
                                            'origem_canal': {'origem': 'INFORMADO_PELO_SUJEITO', 'referencia': 'conferência automatizada (fictícia)'}})
        dd = env.get('data') or {}
        link = dd.get('link_confirmacao_teste') or ''
        ok(env.get('ok') is True and dd.get('situacao') == 'ENVIADO_ELETRONICO' and dd.get('envio_nao_e_ciencia') is True,
           f"e-mail registrado; o envio não é ciência ({dd.get('nivel_exigido')}, {env.get('error', 'ok')})")
        if link and 'confirmar=' in link:
            tk = link.split('confirmar=')[1]
            nd = secrets.token_urlsafe(32)
            confirmar({'acao': 'acessar_pdf', 'token': tk, 'nonce': nd})
            rep = {'nome': 'Maria Demonstracao Souza', 'cpf': '52998224725', 'qualidade': 'REPRESENTANTE_LEGAL', 'maior_idade': True,
                   'declaracao_versao': 'S1_V1', 'declaracao_aceita': True}
            r = confirmar({'acao': 'confirmar', 'token': tk, 'nonce': nd, 'identificacao': {**rep, 'nome': 'Pessoa Fora do Quadro Ficticia'}})
            ok(r.get('status') == 'representacao_nao_conferida' and r.get('qsa_resultado') == 'NAO_CONFERE',
               f"quem não consta do QSA não confirma pela empresa ({r.get('status')})")
            r = confirmar({'acao': 'confirmar', 'token': tk, 'nonce': nd, 'identificacao': rep})
            ok(r.get('status') == 'confirmado' and r.get('nivel') == 'S1', f"representante conferido no QSA confirma → ciência S1 ({r.get('status')})")
        else:
            print('  - confirmação remota pulada: o link de teste só volta com e-mail simulado fora de produção')
        ctx.close()
        b.close()
    srv.shutdown()

    # ---------------------------------------------------------------- C) link antigo de e-mail (v2.10)
    print('== C) Link de e-mail da v2.10')
    antigo = os.environ.get('DFP_TOKEN_EMAIL_ANTIGO', '')
    if antigo:
        r = confirmar({'acao': 'confirmar', 'token': antigo, 'nonce': secrets.token_urlsafe(32), 'identificacao': {'cpf': '52998224725'}})
        ok(r.get('status') == 'substituido', f"link antigo responde 'substituido' e não registra ciência ({r.get('status')})")
    else:
        print('  - pulado: informe DFP_TOKEN_EMAIL_ANTIGO (token de um e-mail enviado na v2.10) para conferir')
    r = confirmar({'acao': 'consultar', 'token': secrets.token_urlsafe(32)[:43].ljust(43, 'A')})
    ok(r.get('status') == 'invalido', 'token desconhecido é inválido')
    ok(not erros, f'sem erros de JavaScript {erros[:2]}')
    print(f"\n== {'OK' if not falhas else 'FALHOU'}: entrega e ciência v2.11, {len(falhas)} divergência(s); capturas em {a.saida}")
    sys.exit(1 if falhas else 0)


if __name__ == '__main__':
    main()
