#!/usr/bin/env python3
"""Checkpoint da FASE 3 em tela de celular (390x844): Notificação, Intimação (com revistoria), Auto de Infração
nas hipóteses A e B, herança de dados da ficha, despacho em 1 toque pelo modelo do município, botão único
"Assinar e Emitir" e o prompt da IA de enquadramento.
Uso: PGHOST=... PGPORT=... PGUSER=postgres python3 tests/e2e/run_fase3.py (mesmos requisitos de run_e2e.py)."""
import json
import os
import subprocess
import sys
import time
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run_e2e as R  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

EMAIL = 'fiscal3.e2e@fazenda.niteroi.rj.gov.br'
SENHA = 'FiscalTres2026'


def main():
    # prompt da IA: natureza jurídica de cada documento e hipóteses do auto
    fonte = open(os.path.join(R.RAIZ, 'supabase/functions/ler-documento/index.ts'), encoding='utf-8').read()
    for trecho in ['NÃO cria obrigação de fazer ou deixar de fazer', '(A) irregularidade já intimada e não sanada no prazo',
                   'NÃO admite intimação prévia', 'hipotese_auto: S.enumStr(["A", "B", ""])',
                   '"TERMO DE ORIENTAÇÃO", "NOTIFICAÇÃO", "INTIMAÇÃO", "AUTO DE INFRAÇÃO", "NENHUM"', '${NATUREZA_DOCUMENTOS}']:
        assert trecho in fonte, trecho
    R.ok('prompt da IA de enquadramento: natureza de cada documento, hipóteses A/B e campos estruturados do auto')

    R.preparar_banco()
    R.sql(f"""insert into dfp_servidores (id, tenant_id, nome, matricula, coord, role, email) values
      ('u_f3', 'niteroi-rj', 'FISCAL TRÊS E2E', '1.444.444-4', 'Licenciamento', 'fiscal', '{EMAIL}');
      insert into auth.users (email) values ('{EMAIL}');
      update tenants set settings = settings || '{{"despacho_template": "DESPACHO — Em {{{{data}}}}, vistoria em {{{{razao}}}} ({{{{endereco}}}}). Constatado: {{{{irregularidades}}}}. Medidas: {{{{medidas}}}}. {{{{complemento}}}}"}}'::jsonb where slug = 'niteroi-rj';""")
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
            ctx = b.new_context(service_workers='block', viewport={'width': 390, 'height': 844}, has_touch=True, is_mobile=True)
            R.rotas(ctx, 'http://127.0.0.1:8766')
            page = ctx.new_page()
            page.on('pageerror', lambda e: erros.append(str(e)))
            page.on('dialog', lambda d: d.accept())
            page.goto('http://127.0.0.1:8765/index.html')
            page.fill('#loginEmailInput', EMAIL)
            page.fill('#loginSenhaInput', SENHA)
            page.click('#formTelaLogin button[type=submit]')
            page.wait_for_selector('#view-minhas-demandas:not(.hidden)', timeout=8000)
            page.wait_for_function("() => { const t = JSON.parse(localStorage.getItem('dfp_talao_v2_u_f3') || '{}'); return ['NOTIFICAÇÃO', 'INTIMAÇÃO', 'AUTO DE INFRAÇÃO'].every(k => (t[k] || []).length >= 2); }", timeout=10000)

            # ficha com os dados que devem ser herdados
            page.click('#btnNovaOficio')
            page.wait_for_selector('#view-ficha:not(.hidden)')
            page.fill('#fvRazaoSocial', 'Café Herança Ltda')
            page.fill('#fvEndereco', 'Rua da Herança, 30')
            page.fill('#fvCnpj', '12.ABC.345/01DE-35')
            page.fill('#fvIrregularidades', 'Mesas e cadeiras ocupando todo o passeio')
            page.fill('#fvRecebedor', 'Maria Souza (gerente)')
            page.click('#btnSalvarRascunho')
            page.wait_for_timeout(800)

            def abrir():
                page.click('#btnEmitirDocFicha')
                page.wait_for_selector('#modalEmitirDoc:not(.hidden)')

            def emitir():
                page.evaluate("() => { window.__pdfTextos = []; }")
                R.emitir_na_tela(page)
                page.wait_for_function("() => /falta assinar/.test(document.getElementById('edStatusBadge').textContent)", timeout=10000)
                return page.input_value('#edNumero'), page.evaluate("() => (window.__pdfTextos || []).join(' | ')")

            abrir()
            assert page.input_value('#edRazao') == 'Café Herança Ltda' and page.input_value('#edEndereco').startswith('Rua da Herança, 30')
            assert page.input_value('#edFato') == 'Mesas e cadeiras ocupando todo o passeio'
            caixa = page.eval_on_selector('#btnEdGerarPdf', 'e => [e.innerText, e.getBoundingClientRect().height]')
            assert caixa[0].strip().startswith('Emitir documento') and caixa[1] >= 44, caixa
            assert page.query_selector('[data-ciencia]') is None and page.query_selector('#edSigCanvas') is None
            assert not page.is_visible('#edInscricao')   # dado secundário recolhido
            R.ok('celular 390x844: ficha → documento sem redigitar (contribuinte, endereço, fato); 1 botão primário "Emitir" (≥ 44 px); a ciência não é marcada na emissão')

            # NOTIFICAÇÃO
            page.select_option('#edTipo', 'NOTIFICAÇÃO')
            assert page.is_visible('#edBoxInformativo') and not page.is_visible('#edPrazo') and 'Não cria obrigação' in page.inner_text('#edTipoAjuda')
            assert page.input_value('#edTextoInformativo') == 'Mesas e cadeiras ocupando todo o passeio'
            page.fill('#edTextoInformativo', 'Cientificamos que o pedido de autorização de mesas está em análise.')
            assert page.is_visible('#emNotifInformativa')   # v2.11: marca "meramente informativa" (S1 admitido)
            box = page.eval_on_selector('#emNotifInformativaLbl', 'e => e.getBoundingClientRect().height')
            assert box >= 44, box
            page.check('#emNotifInformativa')
            # v2.11: simula a regra de ciência do município mudando entre o PDF e o registro → o app gera o PDF de novo, com o MESMO número
            trocas = []
            def regra_antiga(route):
                if trocas:
                    return route.continue_()
                corpo = json.loads(route.request.post_data)
                trocas.append(corpo['args']['p_doc'].get('ciencia_regra_versao'))
                corpo['args']['p_doc']['ciencia_regra_versao'] = '19990101T000000-deadbeef'
                route.continue_(post_data=json.dumps(corpo))
            page.route('**/rpc/dfp_emitir_documento', regra_antiga)
            num, txt = emitir()
            page.unroute('**/rpc/dfp_emitir_documento')
            emis = [c for c in json.loads(urllib.request.urlopen('http://127.0.0.1:8766/__chamadas').read()) if c.get('rpc') == 'dfp_emitir_documento']
            assert trocas and trocas[0] and len(emis) == 2 and 'regra de ciência do município mudou' in (emis[0]['erro'] or {}).get('message', '') and not emis[1]['erro'], emis
            assert emis[0]['args']['p_doc']['numero_reservado'] == emis[1]['args']['p_doc']['numero_reservado'] == num
            r = R.sql(f"select tipo || '|' || coalesce(prazo_vencimento::text, '-') || '|' || (select count(*) from dfp_revistorias v where v.documento_id = d.id) from dfp_documentos d where numero_doc = '{num}'")
            assert num.startswith('NOT-') and r == 'NOTIFICAÇÃO|-|0', (num, r)
            assert 'caráter exclusivamente informativo' in txt and 'FICA NOTIFICADO' in txt and 'não comunica decisão nem abre prazo' in txt, txt[:400]
            assert R.sql(f"select ciencia_regra->>'tipo_regra' || '|' || (ciencia_regra->>'minimo') || '|' || (ciencia_regra_versao is not null)::text from dfp_documentos where numero_doc = '{num}'") == 'NOTIFICAÇÃO INFORMATIVA|S1|true'
            assert page.input_value('#fvNotificadoNum') == num
            R.ok(f'notificação {num}: meramente informativa (marca → regra S1 congelada com versão; sem prazo, sem revistoria); regra do município mudou no meio → PDF refeito com o mesmo número')
            page.click('#btnFecharEmitirDoc')

            # INTIMAÇÃO com revistoria
            abrir()
            page.select_option('#edTipo', 'INTIMAÇÃO')
            page.fill('#edExigencia', 'Retirar as mesas e cadeiras do passeio')
            page.fill('#edBaseLegal', 'Art. 121, II da Lei 2.624/2008')
            page.fill('#edSancaoPrevista', 'Art. 150 da Lei 2.624/2008')
            page.fill('#edPrazo', '10')
            page.dispatch_event('#edPrazo', 'input')
            assert 'Conta da ciência' in page.inner_text('#edPrazoFinal')
            num_int, txt = emitir()
            assert R.sql(f"select coalesce(prazo_vencimento::text, '-') || '|' || (select count(*) from dfp_revistorias v where v.documento_id = d.id) from dfp_documentos d where numero_doc = '{num_int}'") == '-|0'
            # entrega assinada e ciência pessoal (fluxo completo coberto em run_e2e.py e 12_testes_entrega.sql)
            R.sql(f"update dfp_documentos set assinatura_meio = 'GOVBR', entrega_situacao = 'PRONTO_PARA_ENTREGA' where numero_doc = '{num_int}'")
            R.sql(f"select app.registrar_ciencia(d, 'PRESENCIAL', app.hoje(d.tenant_id), now(), 'M2', 'PREPOSTO_GERENTE', '{{}}'::jsonb, d.fiscal_id) from dfp_documentos d where numero_doc = '{num_int}'")
            r = R.sql(f"select d.prazo_vencimento || '|' || v.previsto_para || '|' || v.status from dfp_documentos d join dfp_revistorias v on v.documento_id = d.id where d.numero_doc = '{num_int}'")
            venc, prev, st = r.split('|')
            assert venc == prev and st == 'PENDENTE', r
            assert 'penalidade prevista em Art. 150 da Lei 2.624/2008' in txt and 'embargo, interdição ou apreensão' in txt, txt[:500]
            R.ok(f'intimação {num_int}: sem prazo na emissão; na ciência, prazo do motor do município (vence {venc}) e revistoria; penalidade com dispositivo no PDF')
            page.click('#btnFecharEmitirDoc')

            # AUTO — hipótese A (prazo da intimação vencido)
            R.sql(f"set session_replication_role = replica; update dfp_documentos set prazo_vencimento = current_date - 1 where numero_doc = '{num_int}'")
            abrir()
            page.select_option('#edTipo', 'AUTO DE INFRAÇÃO')
            page.fill('#edRelato', 'Mesas continuam no passeio após o prazo da intimação')
            page.fill('#edInfringencia', 'Art. 121, II da Lei 2.624/2008')
            page.fill('#edSancao', 'Art. 121, II c/c Anexo I da Lei 2.597/2008')
            page.fill('#edMulta', 'Referência M2 — R$ 457,25')
            page.click('[data-hipotese="A"]')
            page.wait_for_selector(f'#edListaIntimacoes [data-int-num="{num_int}"]', timeout=6000)
            assert 'prazo vencido' in page.inner_text('#edListaIntimacoes')
            page.click(f'#edListaIntimacoes [data-int-num="{num_int}"]')
            if page.is_visible('#edChkConfirmoIa'):
                page.check('#edChkConfirmoIa')
            num_a, txt = emitir()
            r = R.sql(f"select d.auto_hipotese || '|' || (select numero_doc from dfp_documentos i where i.id = d.intimacao_vinculada_id) || '|' || "
                      f"(select status from dfp_revistorias v where v.documento_id = d.intimacao_vinculada_id) from dfp_documentos d where d.numero_doc = '{num_a}'")
            assert r == f'A|{num_int}|DESCUMPRIDA', r
            assert f'Hipótese A — descumprimento da Intimação nº {num_int}' in txt, txt[:600]
            # v2.14: sujeito passivo estruturado no payload do auto; sem domicílio declarado = local da infração (ATO, nunca cria cadastro)
            suj = R.sql(f"select concat_ws('|', payload->'sujeito'->'domicilio'->>'origem', payload->'sujeito'->>'nome', "
                        f"payload->'sujeito'->'domicilio'->>'logradouro', payload->'sujeito'->'domicilio'->>'municipio_ibge', "
                        f"payload->'sujeito'->'domicilio'->>'uf') from dfp_documentos where numero_doc = '{num_a}'")
            assert suj == 'ATO|Café Herança Ltda|' + page.input_value('#edEndereco')[:100] + '|3303302|RJ', suj
            R.ok(f'auto {num_a} hipótese A: intimação vinculada em 1 toque, revistoria encerrada como descumprida e fundamento no PDF; sujeito estruturado (domicílio = local do ATO)')
            page.click('#btnFecharEmitirDoc')

            # AUTO — hipótese B
            abrir()
            page.select_option('#edTipo', 'AUTO DE INFRAÇÃO')
            page.fill('#edRelato', 'Saída de emergência obstruída por mercadorias')
            page.fill('#edInfringencia', 'Art. 90 da Lei 2.624/2008')
            page.fill('#edSancao', 'Art. 91 da Lei 2.624/2008')
            page.fill('#edMulta', 'Referência M5')
            page.click('#btnEdGerarPdf')
            assert 'hipótese' in page.inner_text('#edValidationAlert')
            page.click('[data-hipotese="B"]')
            page.fill('#edFundamentoDireto', 'Art. 90 da Lei 2.624/2008 — autuação independente de intimação')
            if page.is_visible('#edChkConfirmoIa'):
                page.check('#edChkConfirmoIa')
            # v2.14: o autuado declarou outro domicílio (outro município) — vai como DECLARADO_AUTUADO, sem IBGE (a chefia confere)
            page.click('#edDomicilioBox > summary')
            page.fill('#edDomLogradouro', 'Rua Declarada Fictícia')
            page.fill('#edDomNumero', '77')
            page.fill('#edDomBairro', 'Centro')
            page.fill('#edDomMunicipio', 'São Gonçalo')
            page.fill('#edDomUf', 'rj')
            page.fill('#edDomCep', '24.440')
            page.click('#btnEdGerarPdf')
            page.wait_for_selector('#edValidationAlert:not(.hidden)')
            assert 'o CEP tem 8 dígitos' in page.inner_text('#edValidationAlert'), page.inner_text('#edValidationAlert')
            # revisão 2.14 (P3): outro estado sem a cidade → pede a cidade (antes ia com o código IBGE deste município)
            page.fill('#edDomMunicipio', '')
            page.fill('#edDomUf', 'sp')
            page.fill('#edDomCep', '24.440-000')
            page.click('#btnEdGerarPdf')
            page.wait_for_function("() => /outro estado \\(SP\\): informe a cidade/.test(document.getElementById('edValidationAlert').innerText)", timeout=5000)
            assert R.sql("select count(*) from dfp_documentos where tipo = 'AUTO DE INFRAÇÃO' and auto_hipotese = 'B'") == '0', 'nada emitido com o domicílio incompleto'
            page.fill('#edDomMunicipio', 'São Gonçalo')
            page.fill('#edDomUf', 'rj')
            page.fill('#edDomCep', '24.440-000')   # com ponto e hífen cabe no campo
            num_b, txt = emitir()
            r = R.sql(f"select auto_hipotese || '|' || fundamento_autuacao_direta from dfp_documentos where numero_doc = '{num_b}'")
            assert r.startswith('B|Art. 90'), r
            assert 'Hipótese B — infração que não admite intimação prévia' in txt
            suj = R.sql(f"select concat_ws('|', payload->'sujeito'->'domicilio'->>'origem', payload->'sujeito'->'domicilio'->>'logradouro', "
                        f"payload->'sujeito'->'domicilio'->>'numero', payload->'sujeito'->'domicilio'->>'municipio_nome', "
                        f"coalesce(payload->'sujeito'->'domicilio'->>'municipio_ibge', '?'), payload->'sujeito'->'domicilio'->>'uf', "
                        f"payload->'sujeito'->'domicilio'->>'cep') from dfp_documentos where numero_doc = '{num_b}'")
            assert suj == 'DECLARADO_AUTUADO|Rua Declarada Fictícia|77|São Gonçalo||RJ|24440000', suj
            R.ok(f'auto {num_b} hipótese B: sem hipótese não emite; com o dispositivo da autuação direta, registra e imprime o fundamento; '
                 'domicílio declarado pelo autuado (outro município) conferido antes de emitir (CEP) e enviado como DECLARADO_AUTUADO, sem IBGE, para a chefia conferir')
            page.click('#btnFecharEmitirDoc')

            # despacho em 1 toque pelo modelo do município + complemento técnico
            page.fill('#fvComplemento', 'Responsável comprometeu-se a regularizar hoje.')
            page.click('#btnGerarTextoDespacho')
            page.wait_for_timeout(600)
            desp = page.input_value('#fvRelatorio')
            assert desp.startswith('DESPACHO — Em ') and 'Café Herança Ltda' in desp and f'Notificação nº {num}' in desp \
                and 'Responsável comprometeu-se' in desp, desp
            R.ok('despacho em 1 toque pelo modelo do município (tenants.settings), com medidas e complemento técnico')
            page.evaluate("document.querySelector('[data-tab=\"minhas-demandas\"]').click()")
            page.wait_for_function("() => /10 pts no mês/.test(document.getElementById('minhaProdutividade').innerText)", timeout=8000)
            page.click('#btnAtividadeExterna')
            page.fill('#aeDescricao', 'Apoio à operação conjunta no evento do centro')
            page.click('#formAtividadeExterna button[type=submit]')
            page.wait_for_timeout(800)
            assert R.sql("select count(*) from dfp_atividades_externas where servidor_id = 'u_f3' and status = 'PENDENTE'") == '1'
            R.ok('produtividade automática na tela do fiscal (10 pts = notificação 1 + intimação 2 + 2 autos × 3 + revistoria 1) e atividade externa como única entrada manual')
            r = R.sql("select count(*) || '|' || count(t.*) || '|' || count(*) filter (where o.payload ? 'portal_token') from dfp_documentos o left join dfp_portal_tokens t on t.documento_id = o.id where o.tipo in ('NOTIFICAÇÃO', 'INTIMAÇÃO', 'AUTO DE INFRAÇÃO')")
            total, com_token, vazou = r.split('|')
            assert total == com_token and vazou == '0', r
            R.ok(f'Fase 5: os {total} documentos emitidos levam o QR do portal ativo no servidor (só o SHA-256 do token é guardado)')
            b.close()
    finally:
        bridge.terminate()
        web.terminate()
    if erros:
        print('ERROS DE JAVASCRIPT:', erros)
        sys.exit(1)
    print(f'\n== RESULTADO FASE 3 (celular 390x844): {R.ok_count} verificações passaram, 0 erros de JavaScript')


if __name__ == '__main__':
    main()
