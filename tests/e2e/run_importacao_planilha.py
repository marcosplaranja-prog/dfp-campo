#!/usr/bin/env python3
"""v2.14.3/2.14.5 — IMPORTAÇÃO DE PLANILHAS PELO GESTOR (tela "Empresas e Contribuintes" › "Importar planilha…"), de ponta a ponta com o banco real
(migrações reais pela ponte). TODOS os dados são FICTÍCIOS (nenhum dado de planilha real entra no repositório).
  1. permissão: o fiscal não vê o botão; o banco recusa a chamada dele; a chefia vê
  2. empresas por CSV (Windows-1252, ";"): prévia, "Conferir" (não grava), erro com a linha da planilha, "Importar", segunda subida não duplica
  3. fichas por CSV: concluídas NA DATA da vistoria, fiscal pela matrícula, fora do regime da assinatura, nº de intimação em papel no corpo
     da ficha, banco de empresas alimentado; fiscal desconhecido recusado; a ficha chega ao aparelho depois da importação
  4. planilha .xlsx com abas repetidas (a biblioteca de planilhas é SIMULADA aqui — SheetJS vem de CDN e não roda sem rede): a maior aba é a
     padrão, a repetida entre abas é descartada, "Conferir" mostra aba e linha do erro
  5. documentos fiscais em papel ligados a fichas já existentes
  6. nada de dado pessoal no console; layout no celular (390x844): botões sem corte, sem rolagem horizontal
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import correcoes_comum as C  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

ok, sql = C.ok, C.sql
CONSOLE = []
TELAS = os.environ.get('DFP_F15_TELAS') or os.path.join(C.R.RAIZ, 'build', 'capturas-importacao')


def pagina(ctx, s):
    page = C.pagina(ctx, s.erros)
    page.on('console', lambda m: CONSOLE.append(m.text))
    return page


def captura(page, nome):
    os.makedirs(TELAS, exist_ok=True)
    page.wait_for_timeout(500)
    page.screenshot(path=os.path.join(TELAS, nome + '.png'))


def abrir_importacao(page):
    page.evaluate("() => document.querySelector('[data-tab=\"contribuintes\"]').click()")
    page.wait_for_selector('#view-contribuintes:not(.hidden)', timeout=8000)
    page.click('#btnImportarPlanilha')
    page.wait_for_selector('#dlgImportacao[open]', timeout=8000)


def escolher_tipo(page, tipo):
    page.check(f'input[name=impTipo][value={tipo}]')
    page.wait_for_timeout(150)


def subir(page, nome, conteudo_bytes):
    page.set_input_files('#impArquivo', {'name': nome, 'mimeType': 'text/csv', 'buffer': conteudo_bytes})
    page.wait_for_function("() => !document.querySelector('#impCorpo fieldset[disabled]')", timeout=10000)
    page.wait_for_timeout(300)


def relatorio(page):
    page.wait_for_selector('#impRelatorio', timeout=40000)
    page.wait_for_function("() => !document.querySelector('#impCorpo fieldset[disabled]')", timeout=40000)
    return page.inner_text('#impRelatorio')


def contagem(txt, rotulo):
    """número do cartão cujo rótulo contém `rotulo` (o cartão mostra o número em cima e o rótulo embaixo)"""
    linhas = [l.strip() for l in txt.split('\n') if l.strip()]
    for i, l in enumerate(linhas):
        if rotulo in l and i > 0 and linhas[i - 1].isdigit():
            return int(linhas[i - 1])
    raise AssertionError(f'cartão "{rotulo}" não achado em: {txt}')


def fechar(page):
    page.click('#impFechar')
    page.wait_for_selector('#dlgImportacao', state='hidden', timeout=5000)


def csv_empresas():
    linhas = ['Relação de empresas (FICTÍCIA);;;;', 'Razão Social;CNPJ/CPF;Inscrição Municipal;Endereço;Bairro',
              'Empresa Alfa Fictícia Ltda;11.222.333/0001-81;123456;Rua Teste Um, 100;Centro',
              'Feirante Beta Fictício;CPF: 529.982.247-25;N/I;Praça Teste, s/n;Icaraí',
              'Empresa Gama CNPJ Ruim;11.222.333/0001-80;N/I;Rua Teste Três, 3;Centro',
              'Quiosque Épsilon;N/I;N/I;Avenida Teste Dois, 200;Boa Viagem']
    return ('\r\n'.join(linhas) + '\r\n').encode('cp1252')       # como o Excel em português salva


def dia(n):
    return sql(f"select to_char(current_date - {n}, 'DD/MM/YYYY')")


def dia_iso(n):
    return sql(f"select to_char(current_date - {n}, 'YYYY-MM-DD')")


def csv_fichas():
    cab = 'Fiscal de Posturas;Matrícula;Origem;Ref. / Proc.;Data;Hora;Tipo Ação;Razão Social / Nome Fantasia;Endereço / Local;CNPJ / CPF;Inscrição Municipal;Situação;Medida Fiscal Adotada'
    linhas = ['Relatório consolidado (FICTÍCIO);;;;;;;;;;;;', cab,
              f'Fiscal E2E;1.333.333-3;Ofício;Ficha 920001;{dia(40)};14:10;1ª Diligência;Padaria Importada Ltda;Rua Histórica, 10;CNPJ: 11.444.777/0001-61;777777;Intimado;Intimação nº 71001',
              f'Fiscal E2E;1.333.333-3;Colab;S/N;{dia(39)};N/I;Retorno;Loja Importada ME;Rua Histórica, 20;CPF: 529.982.247-25;N/I;Regular;Regular (sem pendências)',
              f'Fiscal Desconhecido;9.999.999-9;Ofício;S/N;{dia(38)};10:00;1ª Diligência;Loja do Fiscal Fantasma;Rua Histórica, 30;N/I;N/I;Regular;Regular',
              f'Fiscal E2E;1.333.333-3;Processo;S/N;N/I;N/I;1ª Diligência;Loja Sem Data;Rua Histórica, 40;N/I;N/I;Regular;Regular']
    return ('\r\n'.join(linhas) + '\r\n').encode('cp1252')


def permissao(b, s):
    ctx = C.contexto(b, 412, 915)
    page = pagina(ctx, s)
    C.entrar(page, 'u_fiscal')
    visivel = page.evaluate("() => { const b = document.getElementById('btnImportarPlanilha'); return !!b && !!(b.offsetParent); }")
    assert not visivel, 'o fiscal não deve ver o botão de importar planilha'
    r = C.rpc_como('u_fiscal', 'dfp_importar_lote', {'p_tipo': 'empresas', 'p_linhas': [{'razao': 'X'}], 'p_simular': True, 'p_opcoes': {}})
    assert r.get('error') and 'DFP_SEM_PERMISSAO' in json.dumps(r['error']), r
    ok('permissão: o fiscal não vê o botão e o banco recusa a chamada dele (DFP_SEM_PERMISSAO)')
    C.sair(page)
    C.entrar(page, 'u_coord', goto=False)
    page.evaluate("() => document.querySelector('[data-tab=\"contribuintes\"]').click()")
    page.wait_for_selector('#view-contribuintes:not(.hidden)', timeout=8000)
    assert page.is_visible('#btnImportarPlanilha'), 'a chefia vê o botão'
    ok('a coordenação vê "Importar planilha…" na tela de empresas e contribuintes')
    ctx.close()


def empresas_csv(b, s):
    ctx = C.contexto(b, 412, 915)
    page = pagina(ctx, s)
    C.entrar(page, 'u_coord')
    antes = int(sql("select count(*) from dfp_alvos where tenant_id = 'niteroi-rj'"))
    abrir_importacao(page)
    assert 'CPF' in page.inner_text('#impCorpo') and 'LGPD' in page.inner_text('#impCorpo'), 'aviso de dados pessoais'
    escolher_tipo(page, 'empresas')
    subir(page, 'empresas-ficticias.csv', csv_empresas())
    txt = page.inner_text('#impCorpo')
    assert '4 linha(s) para importar' in txt, txt                      # o título (linha 1) e o cabeçalho (linha 2) ficam de fora
    assert 'Empresa Alfa Fictícia Ltda' in txt and 'Quiosque Épsilon' in txt, 'prévia com acentos do Windows-1252'
    captura(page, '01_empresas_previa')
    assert page.is_enabled('#impConferir') and page.is_disabled('#impImportar'), 'só importa depois de conferir'
    page.click('#impConferir')
    t = relatorio(page)
    assert contagem(t, 'serão criadas') == 3 and contagem(t, 'com erro') == 1, t
    assert 'linha 5' in t and 'dígito verificador' in t, t            # a linha da PLANILHA (título, cabeçalho e 2 linhas acima)
    assert int(sql("select count(*) from dfp_alvos where tenant_id = 'niteroi-rj'")) == antes, 'a conferência não grava nada'
    captura(page, '02_empresas_conferencia')
    assert page.is_enabled('#impImportar') and '3 linha(s) sem erro' in page.inner_text('#impImportar'), page.inner_text('#impImportar')
    page.click('#impImportar')
    t = relatorio(page)
    assert 'Importação concluída' in t and contagem(t, 'criadas') == 3, t
    assert int(sql("select count(*) from dfp_alvos where tenant_id = 'niteroi-rj'")) == antes + 3
    assert sql("select razao from dfp_alvos where documento = '11222333000181'") == 'Empresa Alfa Fictícia Ltda'
    assert sql("select origem || '/' || bairro from dfp_alvos where documento = '52998224725'") == 'importacao/Icaraí'
    assert sql("select count(*) from dfp_auditoria where acao = 'IMPORTACAO_PLANILHA' and detalhes->>'tipo' = 'empresas' and detalhes->>'arquivo' = 'empresas-ficticias.csv'") == '1'
    ok('empresas (CSV Windows-1252 com ";"): prévia, "Conferir" sem gravar (erro aponta a linha da planilha), "Importar" cria 3 e deixa trilha')
    fechar(page)
    abrir_importacao(page)
    escolher_tipo(page, 'empresas')
    subir(page, 'empresas-ficticias.csv', csv_empresas())
    page.click('#impConferir')
    t = relatorio(page)
    assert contagem(t, 'serão criadas') == 0 and contagem(t, 'já existiam') == 3, t
    ok('subir a mesma planilha de novo: nada a criar (3 já existiam) — não duplica')
    fechar(page)
    ctx.close()


def fichas_csv(b, s):
    ctx = C.contexto(b, 412, 915)
    page = pagina(ctx, s)
    C.entrar(page, 'u_coord')
    sql("update app.assinatura_parametros set valor = to_jsonb(now() - interval '10 days') where chave = 'vigencia_desde'")
    abrir_importacao(page)
    escolher_tipo(page, 'fichas')
    subir(page, 'vistorias-ficticias.csv', csv_fichas())
    txt = page.inner_text('#impCorpo')
    assert '4 linha(s) para importar' in txt and 'Padaria Importada Ltda' in txt, txt
    assert 'não duplica' in txt and 'numeração oficial' in txt, 'a tela explica como as fichas entram'
    captura(page, '03_fichas_previa')
    page.click('#impConferir')
    t = relatorio(page)
    assert contagem(t, 'serão criadas') == 3 and contagem(t, 'com erro') == 1, t
    assert 'fiscal não encontrado' in t and '9.999.999-9' in t.replace('9999999', '9.999.999-9') or '9999999' in t, t
    assert 'sem data da vistoria' not in t, 'linha sem data não é mais recusada (2.14.5): entra como "data não informada"'
    page.click('#impRelatorio details summary')
    assert 'data não informada' in page.inner_text('#impRelatorio'), 'o aviso diz que a linha entra como "data não informada"'
    assert sql("select count(*) from dfp_demandas where payload->'importacao'->>'arquivo' = 'vistorias-ficticias.csv'") == '0', 'a conferência não grava'
    captura(page, '04_fichas_conferencia')
    # a linha sem data entra se o gestor informar a data para linhas sem data (e a mudança de opção invalida a conferência)
    page.fill('#impDataPadrao', dia_iso(30))
    page.dispatch_event('#impDataPadrao', 'change')
    page.wait_for_timeout(200)
    assert page.is_disabled('#impImportar'), 'mudou a opção: confere de novo'
    page.click('#impConferir')
    t = relatorio(page)
    assert contagem(t, 'serão criadas') == 3 and contagem(t, 'com erro') == 1, t
    # o gestor desiste da data padrão: a linha sem data entra como "data não informada"
    page.fill('#impDataPadrao', '')
    page.dispatch_event('#impDataPadrao', 'change')
    page.wait_for_timeout(200)
    page.click('#impConferir')
    t = relatorio(page)
    assert contagem(t, 'serão criadas') == 3 and contagem(t, 'com erro') == 1, t
    page.click('#impImportar')
    t = relatorio(page)
    assert 'Importação concluída' in t and contagem(t, 'criadas') == 3, t
    d = sql("select status || '|' || fiscal_id || '|' || coordenacao || '|' || validacao_status || '|' || numero_ficha from dfp_demandas where payload->'importacao'->>'linha' = '1'")
    assert d == 'Concluída|u_fiscal|Licenciamento|Pendente|920001', d
    em = sql("select to_char(concluida_em at time zone app.fuso('niteroi-rj'), 'YYYY-MM-DD HH24:MI') from dfp_demandas where numero_ficha = '920001'")
    assert em == dia_iso(40) + ' 14:10', em
    assert sql("select app.relatorio_exige_assinatura(id, concluida_em) from dfp_demandas where numero_ficha = '920001'") == 'f', 'fora do regime da assinatura'
    assert sql("select payload->>'intimadoNum' from dfp_demandas where numero_ficha = '920001'") == '71001'
    assert sql("select count(*) from dfp_demandas where payload->'importacao'->>'arquivo' = 'vistorias-ficticias.csv' and numero_ficha like 'IMP-%'") == '2'
    assert sql("select count(*) from dfp_alvos where documento in ('11444777000161', '52998224725')") == '2', 'as fichas alimentam o banco de empresas'
    sd = sql("select concat_ws('|', payload->>'data', payload->>'dataNaoInformada', coalesce(concluida_em::text, 'nulo')) from dfp_demandas where razao_social = 'Loja Sem Data'")
    assert sd == '|true|nulo', sd
    ok('fichas (CSV): concluídas NA DATA da vistoria (14:10), fiscal pela matrícula, fora do regime da assinatura, intimação em papel no corpo da ficha, '
       'sem nº oficial gasto (IMP-…), banco de empresas alimentado; fiscal desconhecido recusado; linha sem data entra como "data não informada" (sem conclusão carimbada)')
    # a ficha chega ao aparelho depois da importação (sincronização) e o fiscal a enxerga
    page.wait_for_timeout(800)
    dem = [x for x in C.estado(page)['demandas'] if x.get('numeroFicha') == '920001']
    assert dem and dem[0]['razaoSocial'] == 'Padaria Importada Ltda' and dem[0]['status'] == 'Concluída', dem
    ok('depois de importar, a ficha aparece no aparelho da chefia (sincronização automática)')
    sem = [x for x in C.estado(page)['demandas'] if x.get('razaoSocial') == 'Loja Sem Data']
    assert sem and sem[0].get('dataNaoInformada') is True and not sem[0].get('data'), sem
    fechar(page)
    page.wait_for_timeout(300)
    page.locator('#view-contribuintes tr', has_text='Loja Sem Data').locator('[data-contrib-idx]').first.click()
    page.wait_for_selector('#modalTitulo:has-text("Loja Sem Data")', timeout=5000)
    page.wait_for_timeout(200)
    assert 'Data: data não informada' in page.inner_text('body'), 'a vistoria sem data aparece como "data não informada" em Empresas › Ver Completo'
    ok('a ficha sem data chega ao aparelho e aparece como "data não informada" (não como a data de hoje)')
    ctx.close()


def xlsx_abas(b, s):
    """a biblioteca de planilhas é simulada: duas abas com as MESMAS vistorias (a geral e a de um fiscal) + uma aba sem cabeçalho"""
    ctx = C.contexto(b, 412, 915)
    cab = ['Fiscal de Posturas', 'Matrícula', 'Data', 'Hora', 'Razão Social / Nome Fantasia', 'Endereço / Local', 'CNPJ / CPF', 'Medida Fiscal Adotada']
    geral = [['TÍTULO FICTÍCIO'], cab,
             ['Fiscal E2E', '1.333.333-3', 45000.0 + 1000, 0.5, 'Oficina Planilha Um', 'Rua X, 1', 'N/I', 'Sem atividade'],
             ['Fiscal E2E', '1.333.333-3', '03/09/2026', '9h30', 'Oficina Planilha Dois', 'Rua X, 2', '11.444.777/0001-60', 'Intimação nº 72002'],
             ['Fiscal E2E', '1.333.333-3', '04/09/2026', '10:00', 'Oficina Planilha Três', 'Rua X, 3', 'N/I', 'Regular']]
    fiscal = [['TÍTULO FICTÍCIO'], cab, geral[3], geral[4]]
    resumo = [['Resumo'], ['=SOMA()']]
    leitor = ('window.XLSX = { read() { return { SheetNames: ["Todas", "Fiscal E2E", "Resumo"], Sheets: { Todas: { "!ref": "A1:H5", m: ' + json.dumps(geral)
              + ' }, "Fiscal E2E": { "!ref": "A1:H4", m: ' + json.dumps(fiscal) + ' }, Resumo: { "!ref": "A1:A2", m: ' + json.dumps(resumo) + ' } } }; },'
              ' utils: { decode_range(r) { return { s: { r: 0, c: 0 } }; }, sheet_to_json(ws) { return ws.m; }, book_new() { return {}; }, aoa_to_sheet(a) { return {}; }, book_append_sheet() {} },'
              ' writeFile() {} };')
    ctx.route('**/xlsx.full.min.js', lambda r: r.fulfill(status=200, content_type='application/javascript', body=leitor))
    page = pagina(ctx, s)
    C.entrar(page, 'u_coord')
    abrir_importacao(page)
    escolher_tipo(page, 'fichas')
    page.set_input_files('#impArquivo', {'name': 'relatorio.xlsx', 'mimeType': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', 'buffer': b'PK-simulado'})
    page.wait_for_function("() => document.querySelector('#impCorpo [data-imp-aba]')", timeout=10000)
    page.wait_for_timeout(300)
    marcadas = page.evaluate("() => Array.from(document.querySelectorAll('[data-imp-aba]')).map((c) => [c.checked, c.disabled])")
    assert marcadas == [[True, False], [False, False], [False, True]], marcadas      # a maior aba é a padrão; a sem cabeçalho fica desabilitada
    assert '3 linha(s) para importar' in page.inner_text('#impCorpo')
    page.check('[data-imp-aba="1"]')                                                     # marca também a do fiscal: as 2 vistorias repetidas são descartadas
    page.wait_for_timeout(300)
    assert '3 linha(s) para importar (2 repetida(s) entre abas descartada(s))' in page.inner_text('#impCorpo'), page.inner_text('#impCorpo')
    page.fill('#impDataPadrao', dia_iso(30))
    page.dispatch_event('#impDataPadrao', 'change')
    page.click('#impConferir')
    t = relatorio(page)
    assert contagem(t, 'serão criadas') == 3 and contagem(t, 'com erro') == 0, t
    page.evaluate("() => document.querySelectorAll('#impRelatorio details').forEach((d) => { d.open = true; })")
    t = page.inner_text('#impRelatorio')
    assert 'documento ignorado' in t and ('aba “Todas”, linha 4' in t), t               # CNPJ ruim: aviso com a aba e a linha da planilha
    assert sql("select count(*) from dfp_demandas where payload->'importacao'->>'arquivo' = 'relatorio.xlsx'") == '0'
    ok('.xlsx com abas repetidas (biblioteca simulada): a maior aba é a padrão, a sem cabeçalho fica desabilitada, a repetida entre abas é descartada, '
       'o aviso aponta a aba e a linha da planilha; data serial e "9h30" lidas')
    fechar(page)
    ctx.close()


def documentos(b, s):
    ctx = C.contexto(b, 412, 915)
    page = pagina(ctx, s)
    C.entrar(page, 'u_coord')
    abrir_importacao(page)
    escolher_tipo(page, 'documentos')
    csv = ('Nº da ficha;CNPJ;Data;Intimação;Notificação;Auto de Infração\r\n'
           '920001;;;;NOT-9001;AI-9001\r\n920099;;;70099;;\r\n').encode('cp1252')
    subir(page, 'documentos-ficticios.csv', csv)
    assert '3 linha(s) para importar' in page.inner_text('#impCorpo'), page.inner_text('#impCorpo')
    page.click('#impConferir')
    t = relatorio(page)
    assert contagem(t, 'serão completadas') == 2 and contagem(t, 'com erro') == 1 and 'ficha 920099 não encontrada' in t, t
    page.click('#impImportar')
    t = relatorio(page)
    assert contagem(t, 'completadas') == 2, t
    assert sql("select concat_ws('|', payload->>'notificadoNum', payload->>'autuadoNum', payload->>'autuado') from dfp_demandas where numero_ficha = '920001'") == 'NOT-9001|AI-9001|true'
    ok('documentos fiscais em papel: notificação e auto ligados à ficha pelo nº da ficha; ficha inexistente recusada com a linha')
    fechar(page)
    ctx.close()


def layout_e_sigilo(b, s):
    ctx = C.contexto(b, 390, 844)
    page = pagina(ctx, s)
    C.entrar(page, 'u_coord')
    abrir_importacao(page)
    escolher_tipo(page, 'fichas')
    subir(page, 'vistorias-ficticias.csv', csv_fichas())
    page.click('#impConferir')
    relatorio(page)
    ver = page.evaluate("""() => { const d = document.getElementById('dlgImportacao'); const r = d.getBoundingClientRect();
      const bs = ['impFechar', 'impConferir', 'impImportar'].map((id) => { const b = document.getElementById(id).getBoundingClientRect(); return [id, b.left >= 0, b.right <= innerWidth, b.height >= 32]; });
      return { cabe: r.left >= 0 && r.right <= innerWidth + 1, rolaLado: document.getElementById('impCorpo').scrollWidth > document.getElementById('impCorpo').clientWidth + 2, bs }; }""")
    assert ver['cabe'] and not ver['rolaLado'] and all(x[1] and x[2] and x[3] for x in ver['bs']), ver
    captura(page, '05_celular_conferencia')
    ok('celular 390x844: o diálogo cabe na tela, sem rolagem lateral, botões inteiros e com altura de toque')
    fechar(page)
    texto = '\n'.join(CONSOLE)
    for ruim in ('529.982.247-25', '52998224725', '11.444.777/0001-61', 'Padaria Importada'):
        assert ruim not in texto, f'dado da planilha apareceu no console: {ruim}'
    ok('nenhum dado da planilha (CPF, CNPJ, nomes) aparece no console')
    ctx.close()


def main():
    C.preparar_banco()
    procs = C.subir()
    s = C.Suite('IMPORTAÇÃO DE PLANILHAS v2.14.3')
    so = [x for x in os.environ.get('DFP_CU_CENARIOS', '').split(',') if x]
    try:
        with sync_playwright() as p:
            b = C.navegador(p)
            for c in [permissao, empresas_csv, fichas_csv, xlsx_abas, documentos, layout_e_sigilo]:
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
