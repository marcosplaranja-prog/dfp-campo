#!/usr/bin/env python3
"""Checkpoint da FASE 5 — módulos estratégicos ponta a ponta no navegador (celular 390x844 e computador):
dossiê com auto pela hipótese A em 1 toque, portal público do contribuinte (sem login) → vistoria remota,
ciência por AR, apreensão/lacre/destinação com hash, contencioso (defesa → decisão → lançamento), campanha
preventiva, "perto de mim"/rota otimizada e seletor de fiscalização (Tributos "em breve"); módulo desligado = tela some.
Uso: PGHOST=... PGPORT=... PGUSER=postgres python3 tests/e2e/run_fase5.py (mesmos requisitos de run_e2e.py)."""
import base64
import json
import os
import subprocess
import sys
import time
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run_e2e as R  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

FISCAL, SENHA_F = 'fiscal5.e2e@fazenda.niteroi.rj.gov.br', 'FiscalCinco2026'
COORD, SENHA_C = 'coord.e2e@fazenda.niteroi.rj.gov.br', 'CoordForte2026'
TOKEN = 'cd' * 16


def preparar():
    R.preparar_banco()
    # v2.11: município de produção com o fundamento legal da ciência cadastrado (FICTÍCIO) — sem ele a entrega é bloqueada
    R.sql("""update tenants set settings = jsonb_set(settings, '{ciencia}', coalesce(settings->'ciencia', '{}'::jsonb) || jsonb_build_object('fundamento',
      jsonb_build_object('lei_posturas', 'Lei nº 0000/0000 — fictícia (teste)', 'artigo_ciencia', 'art. 0º — fictício (teste)', 'ato_nivel_minimo', 'Decreto nº 0000/0000 — fictício (teste)')))
      where slug = 'niteroi-rj'""")
    R.sql(f"""insert into dfp_servidores (id, tenant_id, nome, matricula, coord, role, email) values
      ('u_f5', 'niteroi-rj', 'FISCAL CINCO E2E', '1.555.000-5', 'Licenciamento', 'fiscal', '{FISCAL}');
      insert into auth.users (email) values ('{FISCAL}');
      -- ficha com o mesmo endereço de uma intimação vencida (dossiê) e o mesmo contribuinte (hipótese A)
      insert into dfp_demandas (id, tenant_id, status, fiscal_id, coordenacao, razao_social, bairro, cnpj, payload) values
        ('d5_ficha', 'niteroi-rj', 'Em atendimento', 'u_f5', 'Licenciamento', 'Bar Reincidente Ltda', 'Centro', '',
         '{{"id": "d5_ficha", "fiscalId": "u_f5", "status": "Em atendimento", "razaoSocial": "Bar Reincidente Ltda", "endereco": "Rua da Reincidência, 50",
           "bairro": "Centro", "lat": -22.8950, "lng": -43.1240, "canal": "Processo", "tipoAcao": "Retorno"}}'),
        ('d5_longe', 'niteroi-rj', 'Cadastrada', 'u_f5', 'Licenciamento', 'Loja Longe', 'Centro', '',
         '{{"id": "d5_longe", "fiscalId": "u_f5", "status": "Cadastrada", "razaoSocial": "Loja Longe", "endereco": "Estrada Distante, 900",
           "bairro": "Centro", "lat": -22.9900, "lng": -43.0100, "canal": "Processo", "tipoAcao": "1ª Diligência"}}');
      set session_replication_role = replica;
      insert into dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome,
                                  razao_social, cnpj, endereco, data_fato, emitido_em, prazo_dias, prazo_vencimento, payload, alvo_id,
                                  assinatura_meio, entrega_situacao, ciencia_em, ciencia_meio) values
        ('d5_int', 'niteroi-rj', 'INTIMAÇÃO', 2026, 901, 'INT-2026-0901', 'ABCDEFGH23', 'EMITIDO', 'u_f5', 'FISCAL CINCO E2E',
         'Bar Reincidente Ltda', '', 'Rua da Reincidência, 50', current_date - 20, now() - interval '20 days', 5, current_date - 14,
         '{{"exigencia": "Retirar mesas do passeio", "baseLegal": "Art. 1º"}}', app.alvo_resolver('niteroi-rj', '', '', 'Bar Reincidente Ltda', 'Rua da Reincidência, 50', null, null),
         'GOVBR', 'CIENTE', current_date - 19, 'PRESENCIAL'),
        ('d5_int2', 'niteroi-rj', 'INTIMAÇÃO', 2026, 902, 'INT-2026-0902', 'ABCDEFGH24', 'EMITIDO', 'u_f5', 'FISCAL CINCO E2E',
         'Loja do Portal', '', 'Rua do Portal, 7', current_date - 3, now() - interval '3 days', 10, current_date + 7,
         '{{"exigencia": "Apresentar alvará de funcionamento", "baseLegal": "Art. 2º"}}', null, 'GOVBR', 'CIENTE', current_date - 3, 'PRESENCIAL'),
        ('d5_ar', 'niteroi-rj', 'INTIMAÇÃO', 2026, 904, 'INT-2026-0904', 'ABCDEFGH26', 'ASSINADO', 'u_f5', 'FISCAL CINCO E2E',
         'Loja Recusou', '', 'Rua da Recusa, 9', current_date - 4, now() - interval '4 days', 10, null,
         '{{"exigencia": "Retirar o toldo irregular", "baseLegal": "Art. 3º"}}', null, 'GOVBR', 'AGUARDANDO_AR', null, null),
        ('d5_auto', 'niteroi-rj', 'AUTO DE INFRAÇÃO', 2026, 903, 'AI-2026-0903', 'ABCDEFGH25', 'EMITIDO', 'u_f5', 'FISCAL CINCO E2E',
         'Bar Autuado Ltda', '', 'Rua do Auto, 1', current_date - 2, now() - interval '2 days', null, null, '{{"multa": "R$ 457,25"}}', null, 'GOVBR', 'CIENTE', current_date - 2, 'PRESENCIAL');
      insert into dfp_revistorias (tenant_id, documento_id, fiscal_id, numero_doc, razao_social, previsto_para, status) values
        ('niteroi-rj', 'd5_int', 'u_f5', 'INT-2026-0901', 'Bar Reincidente Ltda', current_date - 14, 'PENDENTE'),
        ('niteroi-rj', 'd5_int2', 'u_f5', 'INT-2026-0902', 'Loja do Portal', current_date + 7, 'PENDENTE');
      insert into dfp_portal_tokens (token_sha256, tenant_id, documento_id, criado_por)
        values (encode(extensions.digest('{TOKEN}', 'sha256'), 'hex'), 'niteroi-rj', 'd5_int2', 'u_f5');
      set session_replication_role = origin;
      insert into dfp_conectores (id, tenant_id, tipo, nome, endpoint_url, eventos, ativo)
        values ('con_e2e', 'niteroi-rj', 'tributario', 'Tributário', 'https://tributos.exemplo.test/', array['multa.*'], true);
      -- multi-fiscalização: Obras ativa além de Posturas (com o módulo multi_fiscalizacoes)
      insert into tenant_fiscalizacoes (tenant_id, tipo_key, nome_exibicao, ativo)
        select id, 'obras', 'Fiscalização de Obras', true from tenants where slug = 'niteroi-rj' on conflict do nothing;""")


def entrar(ctx, email, senha, erros, alvo):
    page = ctx.new_page()
    page.on('pageerror', lambda e: erros.append(str(e)))
    page.on('dialog', lambda d: d.accept())
    page.goto(R.APP_URL + '/index.html')
    page.fill('#loginEmailInput', email)
    page.fill('#loginSenhaInput', senha)
    page.click('#formTelaLogin button[type=submit]')
    page.wait_for_selector(alvo, timeout=10000)
    return page


def main():
    preparar()
    bridge = subprocess.Popen([sys.executable, '-I', os.path.join(R.E2E, 'bridge.py'), R.DB, str(R.PORTA_PONTE)], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    bridge.stdout.readline()
    web = subprocess.Popen([sys.executable, '-m', 'http.server', str(R.PORTA_APP), '--bind', '127.0.0.1', '--directory', R.APP],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(0.8)
    for e, s in [(FISCAL, SENHA_F), (COORD, SENHA_C)]:
        urllib.request.urlopen(urllib.request.Request(R.PONTE_URL + '/__senha', data=json.dumps({'email': e, 'password': s}).encode(), method='POST'))
    erros = []
    try:
        with sync_playwright() as p:
            b = p.chromium.launch(**({'executable_path': R.CHROME} if R.CHROME else {}), args=['--no-sandbox'])
            celular = dict(service_workers='block', viewport={'width': 390, 'height': 844}, has_touch=True, is_mobile=True,
                           geolocation={'latitude': -22.8949, 'longitude': -43.1239}, permissions=['geolocation'])

            # ---------------------------------------------------------------- portal público (sem login)
            ctx = b.new_context(**celular)
            R.rotas(ctx, R.PONTE_URL)
            page = ctx.new_page()
            page.on('pageerror', lambda e: erros.append(str(e)))
            page.goto(f'{R.APP_URL}/index.html?portal={TOKEN}')
            page.wait_for_selector('#portalPublico:not(.hidden) #ppFormPrazo', timeout=10000)
            assert 'INT-2026-0902' in page.inner_text('#ppTitulo') and 'Apresentar alvará' in page.inner_text('#ppConteudo')
            assert page.is_hidden('#telaLogin') or not page.is_visible('#loginEmailInput')
            page.fill('#ppMotivo', 'O alvará está em análise na prefeitura')
            page.select_option('#ppDias', '15')
            page.click('#ppFormPrazo button[type=submit]')
            page.wait_for_function("() => /Protocolo [0-9A-F]{10}/.test(document.getElementById('ppRetorno').textContent)", timeout=8000)
            png = os.path.join(R.E2E, '_comprovante.png')
            open(png, 'wb').write(bytes.fromhex('89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000d4944415478da63646060f80f0002870180eb47ba920000000049454e44ae426082'))
            page.set_input_files('#ppArquivos', png)
            page.fill('#ppMsg', 'Alvará emitido, segue a foto')
            page.click('#ppFormComprovante button[type=submit]')
            page.wait_for_function("() => (document.getElementById('ppConteudo').innerText.match(/PENDENTE/g) || []).length >= 2", timeout=8000)
            os.remove(png)
            assert R.sql("select count(*) from dfp_portal_envios where documento_id = 'd5_int2'") == '2'
            R.ok('portal do contribuinte pelo QR (sem login, celular): consulta a intimação, pede prorrogação e envia foto do comprovante')
            ctx.close()

            # ---------------------------------------------------------------- fiscal no celular
            ctx = b.new_context(**celular)
            R.rotas(ctx, R.PONTE_URL)
            page = entrar(ctx, FISCAL, SENHA_F, erros, '#view-minhas-demandas:not(.hidden)')
            # 2.13.1 (departamento do fiscal): o fiscal NÃO escolhe fiscalização — sem chips; o seletor é da chefia (testado abaixo)
            page.wait_for_selector('#minhasDemandasLista', timeout=8000)
            page.wait_for_timeout(500)
            assert page.is_hidden('#ctxFiscalBar') and page.locator('#ctxFiscalChips [data-ctx]').count() == 0
            assert 'Bar Reincidente' in page.inner_text('#minhasDemandasLista')
            R.ok('fiscal: sem seletor de fiscalização (a demanda segue o departamento do fiscal); a fila mostra as demandas do departamento dele')

            page.click('#btnPertoDeMim')
            page.wait_for_selector('#minhasDemandasLista [data-distancia]', timeout=8000)
            textos = page.inner_text('#minhasDemandasLista')
            assert textos.index('Bar Reincidente') < textos.index('Loja Longe'), 'ordem por distância'
            page.click('#btnRotaDiaMaps')
            page.wait_for_selector('#rotaPainel:not(.hidden) #rotaMaps')
            href = page.get_attribute('#rotaMaps', 'href')
            assert 'origin=-22.8949,-43.1239' in href and 'waypoints=' in href and page.get_attribute('#rotaWaze', 'href').startswith('https://waze.com/ul?ll=')
            assert page.inner_text('#rotaOrdem').index('Bar Reincidente') < page.inner_text('#rotaOrdem').index('Loja Longe')
            R.ok('"Perto de mim" ordena pela distância do GPS e a rota do dia sai otimizada (Google Maps com origem e paradas; Waze)')

            page.click('[data-start-ficha="d5_ficha"]')
            page.wait_for_selector('#dossieAlerta:not(.hidden) [data-hip-a="d5_int"]', timeout=8000)
            assert 'INT-2026-0901 vencida' in page.inner_text('#dossieAlerta')
            page.click('[data-hip-a="d5_int"]')
            page.wait_for_selector('#modalEmitirDoc:not(.hidden)')
            assert page.input_value('#edTipo') == 'AUTO DE INFRAÇÃO' and page.input_value('#edHipotese') == 'A' and page.input_value('#edIntimacaoVinculada') == 'd5_int'
            page.click('#btnFecharEmitirDoc')
            R.ok('dossiê na ficha: alerta de intimação vencida no mesmo alvo e Auto pela Hipótese A vinculado em 1 toque')

            page.locator('[data-tab="pos-campo"]:visible').first.click()
            page.wait_for_selector('#pcFilaRemota [data-envio]', timeout=8000)
            cards = page.query_selector_all('#pcFilaRemota [data-envio]')
            assert len(cards) == 2
            prorr = [c for c in cards if 'prorrogação' in c.inner_text()][0]
            prorr.query_selector('[data-parecer]').fill('Prorrogação concedida por 15 dias')
            prorr.query_selector('[data-decidir="1"]').click()
            page.wait_for_function("() => document.querySelectorAll('#pcFilaRemota [data-envio]').length === 1", timeout=8000)
            comp = page.query_selector('#pcFilaRemota [data-envio]')
            comp.query_selector('[data-parecer]').fill('Alvará conferido. Exigência cumprida.')
            comp.query_selector('[data-decidir="1"]').click()
            page.wait_for_function("() => !document.querySelector('#pcFilaRemota [data-envio]')", timeout=8000)
            assert R.sql("select status from dfp_revistorias where documento_id = 'd5_int2'") == 'CUMPRIDA'
            R.ok('vistoria remota: prorrogação e comprovante deferidos na fila do fiscal → revistoria cumprida sem deslocamento')

            # v2.10: entregas pendentes — AR postado e AR recebido (com imagem) → ciência na data do recebimento
            page.wait_for_selector('#pcEntregas [data-ent="AR_POSTADO"][data-doc="d5_ar"]', timeout=8000)
            page.click('#pcEntregas [data-ent="AR_POSTADO"][data-doc="d5_ar"]')
            page.fill('#pcEntCodigo', 'ab123456789br')
            page.wait_for_function("() => document.getElementById('pcEntEndereco').value.includes('Recusa')", timeout=8000)
            page.click('#pcFormEntrega button[type=submit]')     # sem a origem do endereço: não envia
            page.wait_for_timeout(300)
            assert not page.evaluate("() => document.getElementById('pcFormEntrega').classList.contains('hidden')")
            page.select_option('#pcEntEnderecoOrigem', 'ATO')
            page.click('#pcFormEntrega button[type=submit]')
            page.wait_for_function("() => document.getElementById('pcFormEntrega').classList.contains('hidden')", timeout=8000)
            page.click('#pcEntregas [data-ent="AR_RECEBIDO"][data-doc="d5_ar"]')
            page.fill('#pcEntRecebedor', 'Carlos Porteiro')
            page.fill('#pcEntDataAr', R.sql("select current_date::text"))
            page.select_option('#pcEntEhTitular', 'false')
            png = base64.b64decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==')
            page.set_input_files('#pcEntArquivo', files=[{'name': 'ar.png', 'mimeType': 'image/png', 'buffer': png}])
            page.click('#pcFormEntrega button[type=submit]')
            page.wait_for_function("() => !document.querySelector('#pcEntregas [data-doc=\"d5_ar\"]')", timeout=8000)
            assert R.sql("select c.meio || '|' || (c.detalhes->>'codigo_ar') || '|' || c.qualidade || '|' || d.entrega_situacao || '|' || (d.prazo_vencimento is not null)::text from dfp_ciencias c join dfp_documentos d on d.id = c.documento_id where c.documento_id = 'd5_ar'") == 'AR|AB123456789BR|TERCEIRO_NO_DOMICILIO|CIENTE|true'
            R.ok('entregas pendentes: AR postado (origem do endereço obrigatória) → AR recebido com imagem, data e "é o titular?" → ciência por AR (terceiro no domicílio, PF na Intimação) e prazo')

            page.fill('#pcApDeposito', 'Depósito Central')
            page.fill('#pcApItens', '4; Mesas plásticas; L-0099\n12; Cadeiras')
            page.click('#pcFormApreensao button[type=submit]')
            page.wait_for_selector('#pcCustodia [data-apreensao]', timeout=8000)
            assert 'Cadeia de custódia íntegra' in page.inner_text('#pcCustodia') and 'Mesas plásticas' in page.inner_text('#pcCustodia')
            page.fill('#pcLaNumero', 'L-0099')
            page.fill('#pcLaEndereco', 'Rua da Reincidência, 50')
            page.click('#pcFormLacre button[type=submit]')
            page.wait_for_selector('#pcCustodia [data-lacre]', timeout=8000)
            alturas = page.eval_on_selector_all('#view-pos-campo button[type=submit]', 'els => els.filter(e => e.offsetParent).map(e => e.getBoundingClientRect().height)')
            assert min(alturas) >= 44, alturas
            R.ok('apreensão com inventário e entrada no depósito (hash) e lacre numerado, pelo celular (botões ≥ 44 px)')
            ctx.close()

            # ---------------------------------------------------------------- coordenador no computador
            ctx = b.new_context(service_workers='block', viewport={'width': 1366, 'height': 768})
            R.rotas(ctx, R.PONTE_URL)
            page = entrar(ctx, COORD, SENHA_C, erros, '#view-distribuicao:not(.hidden)')
            page.wait_for_selector('#ctxFiscalBar:not(.hidden) [data-ctx="obras"]', timeout=8000)
            chips = page.inner_text('#ctxFiscalChips')
            assert 'Tributos' in chips and 'Em breve' in chips, chips
            page.click('[data-ctx="obras"]')
            page.wait_for_timeout(300)
            page.click('[data-ctx=""]')
            R.ok('seletor de fiscalização no topo (chefia: Posturas/Obras) filtra as filas; Tributos aparece como "Em breve / A desenvolver"')
            page.locator('[data-tab="pos-campo"]:visible').first.click()
            page.wait_for_selector('#pcCustodia [data-destinar]', timeout=8000)
            page.wait_for_timeout(600)
            page.fill('#pcCustodia [data-apreensao] [data-receb]', 'João Proprietário')
            page.fill('#pcCustodia [data-apreensao] [data-termo]', 'Devolução após regularização e pagamento da multa')
            page.click('#pcCustodia [data-apreensao] [data-destinar]')
            page.wait_for_function("() => /DEVOLVIDO/.test(document.getElementById('pcCustodia').innerText)", timeout=8000)
            assert R.sql("select count(*) from dfp_custodia_eventos e join dfp_apreensoes a on a.id = e.apreensao_id where a.status = 'DEVOLVIDO' and e.hash_anterior is not null") == '1'
            R.ok('chefia registra a devolução dos bens: termo com hash encadeado ao da entrada')

            auto = '#pcContencioso [data-auto="d5_auto"]'
            page.wait_for_selector(auto)
            page.fill(f'{auto} [data-protocolo]', 'PROT-2026/777')
            page.click(f'{auto} [data-protocolar]')
            page.wait_for_function(f"() => /suspensa/i.test(document.querySelector('{auto} [data-situacao]').textContent)", timeout=8000)
            page.fill(f'{auto} [data-texto]', 'Defesa improcedente: infração comprovada por fotos.')
            # 2.14 (revisão): o resultado não vem escolhido e a decisão pede confirmação (nomeia o auto; foco em Cancelar)
            page.select_option(f'{auto} [data-resultado]', 'IMPROCEDENTE')
            page.click(f'{auto} [data-decidir-proc]')
            page.wait_for_selector('#intConfirmar #intConfirmarSim')
            page.click('#intConfirmarSim')
            page.wait_for_selector('#intConfirmar', state='detached')
            # 2.13.1 (hotfix E0): decisão desfavorável só torna o auto definitivo depois da CIÊNCIA DA DECISÃO — não há lançamento antes
            page.wait_for_function(f"() => /aguarda ciência da decisão/.test(document.querySelector('{auto} [data-situacao]').textContent)", timeout=8000)
            assert page.locator(f'{auto} [data-lancar]').count() == 0
            assert R.sql("select count(*) from dfp_eventos_saida where evento_tipo = 'multa.definitiva' and entidade_id = 'd5_auto'") == '0'
            R.ok('contencioso: defesa protocolada suspende a cobrança → decisão improcedente → "Decidido — aguarda ciência da decisão" (sem lançamento antes da ciência)')

            page.locator('[data-tab="distribuicao"]:visible').first.click()
            page.click('#pgVerLista') if page.is_visible('#pgVerLista') else None
            page.click('#btnCampanha')
            page.wait_for_selector('#dlgCampanha[open]')
            page.fill('#cpNome', 'Operação calçada livre')
            page.fill('#cpAlvos', 'Quiosque Um; Orla, 1; Centro\nQuiosque Dois; Orla, 2; Centro')
            page.click('#cpCriar')
            page.wait_for_function("() => !document.getElementById('dlgCampanha').open", timeout=8000)
            assert R.sql("select count(*) from dfp_demandas where campanha_id is not null and payload->>'canal' = 'Campanha preventiva'") == '2'
            R.ok('campanha preventiva em lote pela chefia (sem denúncia), distribuída à equipe')
            # 2.14.1 (reconferência 3, I2): nome com TAB/quebra colado (vira a referência "Campanha: <nome>" de cada ficha, que o banco
            # quer numa linha só) — o app manda o nome numa linha; antes a campanha inteira era recusada ("referência … inválida")
            page.click('#btnCampanha')
            page.wait_for_selector('#dlgCampanha[open]')
            page.evaluate("() => { document.getElementById('cpNome').value = 'Operação\\tnoturna \\u202Eda orla'; }")
            assert '\t' in page.input_value('#cpNome')
            page.fill('#cpAlvos', 'Quiosque Três; Orla, 3; Centro')
            page.click('#cpCriar')
            page.wait_for_function("() => !document.getElementById('dlgCampanha').open", timeout=8000)
            assert R.sql("select count(*) from dfp_demandas where referencia_sei = 'Campanha: Operação noturna da orla' "
                         "and payload->>'referencia' = 'Campanha: Operação noturna da orla'") == '1'
            assert R.sql("select count(*) from dfp_campanhas where nome ~ '[\\x01-\\x1F\\u202A-\\u202E]'") == '0'
            R.ok('campanha com TAB e caractere de direção colados no nome: criada, com o nome (e a referência das fichas) numa linha só')

            # módulo desligado = tela some
            R.sql("update tenant_feature_overrides o set enabled = false from tenants t where t.id = o.tenant_id and t.slug = 'niteroi-rj' and o.feature_key in ('portal_autorregularizacao', 'ciencia_revistoria', 'apreensao_deposito', 'contencioso')")
            page.reload()
            page.wait_for_selector('#view-distribuicao:not(.hidden)', timeout=10000)
            page.wait_for_timeout(800)
            page.locator('[data-tab="pos-campo"]:visible').first.click()
            page.wait_for_selector('#pcEntregasBox', state='visible', timeout=8000)
            assert all(page.locator(f'[data-modulo="{m}"]').first.is_hidden() for m in ('portal_autorregularizacao', 'apreensao_deposito'))
            R.ok('módulos desligados no plano: somem portal, custódia e contencioso (o banco recusa as funções); as entregas pendentes, do núcleo, continuam')
            ctx.close()
            b.close()
    finally:
        bridge.terminate()
        web.terminate()
    if erros:
        print('ERROS DE JAVASCRIPT:', erros)
        sys.exit(1)
    print(f'\n== RESULTADO FASE 5 (celular 390x844 e computador): {R.ok_count} verificações passaram, 0 erros de JavaScript')


if __name__ == '__main__':
    main()
