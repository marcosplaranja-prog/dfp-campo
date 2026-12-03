#!/usr/bin/env python3
"""Fase 0.5 (v2.14.1) — correções urgentes: PERDA e VAZAMENTO de dados no aparelho (reproduções das auditorias como suíte).
  QA-1   ficha nova + sincronização automática cruzando a 1ª gravação + rede caindo: a ficha nunca some; "salvo" só com ficha guardada;
         id órfão na fila não some em silêncio (telemetria)
  CONF-1 vazamento entre usuários/municípios no mesmo aparelho: (1) outro município, (2) mesmo município, (3) documento do talão;
         MIGRAÇÃO do formato antigo cheio (fichas de 3 donos, de 2 municípios, + cópia de cache + id órfão)
  CONF-3 fila visível e operável no celular de 360 px: conflito ("Manter a minha") e documento recusado ("Descartar")
  ERR-2  ficha validada abre só leitura, com o motivo
  Telemetria de erros do cliente (mascarada, com limite, enviada só com a sessão do dono do erro) e painel "Saúde do app" do administrador
  Planilha: setor conferido contra as coordenações que o SERVIDOR aceita (cadastradas e as dos servidores do município)
  QA-2   mata as mutações M1 (conflito tratado como sucesso), M2 (teto de 5.000 → 500), M3 (logout apaga pendentes),
         M7 (erro do servidor tira a ficha da fila) e M8 ("Solicitar ajuste" valida)
Uso: PGHOST=… PGPORT=… PGUSER=postgres python3 tests/e2e/run_correcoes_urgentes.py   (DFP_E2E_DB / DFP_E2E_PORTA_* / DFP_E2E_APP opcionais)"""
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import correcoes_comum as C  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

ok, sql = C.ok, C.sql
HOJE = None


def demanda_sql(id_, fiscal, razao, status='Concluída', validacao='Pendente', tenant='niteroi-rj', coord='Licenciamento', ficha=''):
    """demanda semeada direto no banco (superusuário, sem RLS) — como se viesse de outro aparelho"""
    payload = {'id': id_, 'status': status, 'prioridade': 'Normal', 'fiscalId': fiscal, 'coord': coord, 'obsCoord': '', 'dataCriacao': HOJE, 'data': HOJE,
               'horario': '10:30', 'canal': 'Fisc. de Ofício', 'tipoAcao': '1ª Diligência', 'referencia': '', 'razaoSocial': razao,
               'endereco': 'Rua Fictícia da Semente, 1', 'bairro': 'Centro', 'cnpj': '', 'irregularidades': 'Mesas no passeio', 'relatorio': 'Relato fictício de teste.',
               'fotos': [], 'docsFiscais': [], 'validacaoStatus': validacao, 'numeroFicha': ficha}
    sql(f"""insert into dfp_demandas (id, tenant_id, numero_ficha, status, fiscal_id, coordenacao, razao_social, bairro, cnpj, validacao_status, payload, criado_por)
            values ('{id_}', '{tenant}', '{ficha}', '{status}', '{fiscal}', '{coord}', '{razao}', 'Centro', '', '{validacao}',
                    $j${json.dumps(payload, ensure_ascii=False)}$j$::jsonb, 'u_coord')""")


# ------------------------------------------------------------------------------------------------------------------- QA-1
def qa1(b, s):
    NOME = 'Rascunho Corrida Sync'
    ctx = C.contexto(b, 390, 844)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    C.botao_nova(page)
    page.fill('#fvRazaoSocial', NOME)
    # sinal ruim: a gravação da ficha fica 3 s no ar e a conexão cai sem resposta
    page.evaluate("""() => { const f0 = window.fetch.bind(window); window.__f0 = f0; window.fetch = async (u, o) => {
        if (String(u && u.url ? u.url : u).includes('/rpc/dfp_salvar_demanda')) { await new Promise((r) => setTimeout(r, 3000)); throw new TypeError('Failed to fetch'); }
        return f0(u, o); }; }""")
    page.click('#btnSalvarRascunho')
    page.wait_for_timeout(300)
    C.disparar_sync(page)   # a sincronização automática (voltar ao app / 2 min / reconectar) cruza a gravação no ar
    page.wait_for_timeout(1500)
    d = C.ficha_local(page, NOME)
    assert d, 'QA-1: a ficha nova SUMIU do aparelho quando a sincronização cruzou a gravação'
    assert d['id'] in C.fila(page), ('QA-1: registro prévio — a ficha tem de estar na fila ANTES da resposta', C.fila(page))
    page.wait_for_timeout(2500)
    page.fill('#fvIrregularidades', 'Calçada obstruída — texto digitado DEPOIS')
    page.click('#btnSalvarRascunho')
    page.wait_for_timeout(4000)
    d = C.ficha_local(page, NOME)
    assert d and 'DEPOIS' in (d.get('irregularidades') or ''), d
    ok('QA-1: ficha nova continua no aparelho e na fila quando a sincronização cruza a 1ª gravação e a rede cai (registro prévio)')
    page.evaluate('() => { window.fetch = window.__f0; }')
    C.disparar_sync(page)
    r = C.esperar(lambda: sql(f"select coalesce(payload->>'irregularidades', '') from dfp_demandas where razao_social = '{NOME}'"), 40)
    assert r == 'Calçada obstruída — texto digitado DEPOIS', ('QA-1: o que foi digitado depois não chegou ao banco', r, C.fila(page), C.ficha_local(page, NOME),
                                                         C.toasts(page), [c for c in C.chamadas() if c.get('rpc') == 'dfp_salvar_demanda'][-3:])
    assert C.esperar(lambda: not C.fila(page), 15), C.fila(page)
    ok('QA-1: com a rede de volta, a ficha (com o texto digitado depois) chega ao banco e só então sai da fila')

    # collectFichaIntoDemanda sem ficha → erro VISÍVEL (nunca "Rascunho salvo!")
    C.botao_nova(page)
    page.fill('#fvRazaoSocial', 'Ficha Que Some Da Memoria')
    page.evaluate("() => document.querySelectorAll('#toastContainer > div').forEach((t) => t.remove())")
    page.evaluate("() => window.__DFP_ARMAZ__.esquecerNaMemoria(document.getElementById('fichaDemandaId').value)")
    page.click('#btnSalvarRascunho')
    page.wait_for_timeout(500)
    t = ' | '.join(C.toasts(page))
    assert 'Rascunho salvo' not in t and 'não foi possível guardar' in t.lower(), t
    tel = page.evaluate("() => window.__DFP_TELEMETRIA__.fila().map((x) => x.codigo)")
    assert 'FICHA_NAO_ENCONTRADA' in tel or C.esperar(lambda: any(c.get('rpc') == 'dfp_registrar_erro_cliente' and (c.get('args') or {}).get('p', {}).get('codigo') == 'FICHA_NAO_ENCONTRADA' for c in C.chamadas()), 8), tel
    ok('QA-1: gravação sem a ficha no aparelho vira erro visível (nunca "Rascunho salvo!") e é registrada na telemetria')

    # id órfão na fila (sem ficha guardada) não some em silêncio
    page.evaluate("""() => { const k = window.__DFP_ARMAZ__.chave('dfp_campo_fila_v3'); const q = JSON.parse(localStorage.getItem(k) || '[]');
        q.push('d_orfao_teste'); localStorage.setItem(k, JSON.stringify(q)); }""")
    page.evaluate("() => document.querySelectorAll('#toastContainer > div').forEach((t) => t.remove())")
    C.disparar_sync(page)
    assert C.esperar(lambda: 'd_orfao_teste' not in C.fila(page), 15)
    t = ' | '.join(C.toasts(page))
    assert 'não foi encontrado neste aparelho' in t, t
    assert C.esperar(lambda: 'FILA_ORFA' in page.evaluate("() => window.__DFP_TELEMETRIA__.fila().map((x) => x.codigo)")
                     or any((c.get('args') or {}).get('p', {}).get('codigo') == 'FILA_ORFA' for c in C.chamadas() if c.get('rpc') == 'dfp_registrar_erro_cliente'), 8)
    ok('QA-1: id órfão na fila sai com aviso ao usuário e registro na telemetria (não some em silêncio)')

    # M7: ficha que falha ao gravar (erro do servidor) CONTINUA na fila de reenvio
    C.botao_nova(page)
    page.fill('#fvRazaoSocial', 'Erro Do Servidor Ltda')
    page.fill('#fvEndereco', 'Rua do Erro, 5')
    page.route('**/rpc/dfp_salvar_demanda', lambda r: r.fulfill(status=200, content_type='application/json',
                                                                 body=json.dumps({'data': None, 'error': {'code': 'XX000', 'message': 'falha simulada do servidor'}})))
    page.click('#btnSalvarRascunho')
    page.wait_for_timeout(2500)
    d = C.ficha_local(page, 'Erro Do Servidor Ltda')
    assert d and d['id'] in C.fila(page), ('M7: a ficha que o servidor não gravou tem de continuar na fila', C.fila(page))
    page.unroute('**/rpc/dfp_salvar_demanda')
    C.disparar_sync(page)
    assert C.esperar(lambda: sql("select count(*) from dfp_demandas where razao_social = 'Erro Do Servidor Ltda'") == '1', 30)
    assert C.esperar(lambda: d['id'] not in C.fila(page), 15)
    ok('QA-2/M7: erro do servidor ao gravar mantém a ficha na fila; reenviada e gravada quando o servidor volta')
    ctx.close()


# ------------------------------------------------------------------------------------------------------------------- CONF-1
def vazamento_outro_municipio(b, s):
    ctx = C.contexto(b)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    ctx.set_offline(True)
    C.nova_ficha(page, 'Padaria Sigilosa Ficticia Ltda', C.CNPJ_OK)
    assert C.ficha_local(page, 'Padaria Sigilosa Ficticia Ltda')
    C.sair(page, 'manter')
    ctx.set_offline(False)
    C.entrar(page, 'u_t2_coord')
    page.wait_for_timeout(1500)
    page.evaluate("() => { const e = [...document.querySelectorAll('[data-tab=\"distribuicao\"]')].find((x) => x.offsetParent !== null); if (e) e.click(); }")
    page.wait_for_timeout(600)
    assert 'Padaria Sigilosa' not in page.inner_text('body'), 'CONF-1: a ficha do fiscal de Niterói apareceu para o coordenador de OUTRO município'
    page.click('#syncStatusPill')
    page.wait_for_selector('#modalSyncQueue:not(.hidden)')
    assert 'Padaria Sigilosa' not in page.inner_text('#modalSyncQueue')
    page.click('#btnFecharSyncModal')
    C.disparar_sync(page)
    page.wait_for_timeout(3500)
    assert sql("select count(*) from dfp_demandas where razao_social like 'Padaria Sigilosa%'") == '0', \
        sql("select tenant_id || '|' || fiscal_id from dfp_demandas where razao_social like 'Padaria Sigilosa%'")
    ok('CONF-1 (outro município): a ficha pendente do fiscal de Niterói não aparece nem é gravada pelo coordenador de outro município')
    C.sair(page)
    C.entrar(page, 'u_fiscal')
    r = C.esperar(lambda: sql("select tenant_id || '|' || fiscal_id || '|' || coalesce(atualizado_por, '') from dfp_demandas where razao_social like 'Padaria Sigilosa%'"), 30)
    assert r == 'niteroi-rj|u_fiscal|u_fiscal', ('CONF-1/M3: a ficha mantida no aparelho tem de chegar ao banco quando o DONO volta', r)
    ok('CONF-1/M3: "Sair e manter para quando EU voltar" — o dono entra de novo e a ficha é gravada no município e com a autoria dele')
    ctx.close()


def vazamento_mesmo_municipio(b, s):
    ctx = C.contexto(b)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    ctx.set_offline(True)
    C.nova_ficha(page, 'Bar Pendente Ficticio Ltda', C.CNPJ_OK)
    C.sair(page, 'manter')
    ctx.set_offline(False)
    C.entrar(page, 'u_fiscal2')
    page.wait_for_timeout(2000)
    assert 'Bar Pendente' not in page.inner_text('body') and not C.ficha_local(page, 'Bar Pendente Ficticio Ltda')
    C.sair(page)
    C.entrar(page, 'u_coord')
    C.disparar_sync(page)
    page.wait_for_timeout(3500)
    assert 'Bar Pendente' not in page.inner_text('body')
    assert sql("select count(*) from dfp_demandas where razao_social like 'Bar Pendente%'") == '0', \
        ('CONF-1: a coordenadora gravou a ficha do fiscal (autoria trocada)', sql("select fiscal_id || '|' || coalesce(atualizado_por,'') from dfp_demandas where razao_social like 'Bar Pendente%'"))
    ok('CONF-1 (mesmo município): outro fiscal e a coordenadora não veem nem gravam a ficha pendente do colega')
    C.sair(page)
    C.entrar(page, 'u_fiscal')
    r = C.esperar(lambda: sql("select fiscal_id || '|' || coalesce(atualizado_por, '') from dfp_demandas where razao_social like 'Bar Pendente%'"), 30)
    assert r == 'u_fiscal|u_fiscal', r
    ok('CONF-1 (mesmo município): a ficha sobe com a autoria do próprio fiscal quando ele entra de novo')
    ctx.close()


def vazamento_documento(b, s):
    ctx = C.contexto(b, 1280, 800)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    C.nova_ficha(page, 'Bar Sigiloso Documento Ltda', C.CNPJ_OK)
    page.wait_for_timeout(1500)
    ctx.set_offline(True)
    C.abrir_termo(page, C.CNPJ_OK)
    page.click('#btnEdGerarPdf')
    page.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=15000)
    numero = page.input_value('#edNumero')
    page.click('#btnVerPdfFechar')
    page.click('#btnFecharEmitirDoc')
    C.sair(page, 'manter')
    ctx.set_offline(False)
    C.entrar(page, 'u_t2_coord')
    page.click('#syncStatusPill')
    page.wait_for_selector('#modalSyncQueue:not(.hidden)')
    page.wait_for_timeout(600)
    txt = page.inner_text('#modalSyncQueue')
    assert 'Bar Sigiloso' not in txt and numero not in txt, ('CONF-1: documento do talão de outro município visível na fila', txt[:300])
    assert not page.query_selector('#syncQueueList [data-drop-id]'), 'nenhum item de outro usuário pode ser descartado por terceiros'
    page.click('#btnFecharSyncModal')
    page.wait_for_timeout(2500)
    assert sql(f"select count(*) from dfp_documentos where numero_doc = '{numero}'") == '0'
    ok(f'CONF-1 (documento): o {numero} do talão de Niterói não aparece na fila nem é enviado pelo coordenador de outro município')
    C.sair(page)
    C.entrar(page, 'u_fiscal')
    assert C.esperar(lambda: sql(f"select tenant_id || '|' || fiscal_id from dfp_documentos where numero_doc = '{numero}'"), 30) == 'niteroi-rj|u_fiscal'
    ok('CONF-1 (documento): quando o fiscal volta, o documento é registrado com o mesmo número, no município dele')
    ctx.close()


def migracao_formato_antigo(b, s):
    """aparelho com o formato ANTIGO cheio: fichas pendentes de 3 donos (2 municípios), cópia de cache e um id órfão na fila"""
    dem = lambda id_, fiscal, razao, **k: {'id': id_, 'status': 'Em atendimento', 'prioridade': 'Normal', 'fiscalId': fiscal, 'coord': 'Licenciamento',
                                          'obsCoord': '', 'dataCriacao': HOJE, 'data': HOJE, 'horario': '09:00', 'canal': 'Fisc. de Ofício',
                                          'tipoAcao': '1ª Diligência', 'referencia': '', 'razaoSocial': razao, 'endereco': 'Rua do Formato Antigo, 9',
                                          'bairro': 'Centro', 'cnpj': '', 'irregularidades': 'Ficha guardada pela versão 2.14.0', 'relatorio': '',
                                          'fotos': [], 'docsFiscais': [], 'validacaoStatus': 'Pendente', 'numeroFicha': '', **k}
    antigo = {'currentUserId': 'u_fiscal2', 'currentTab': 'minhas-demandas', 'coordenacoes': ['Licenciamento'],
              'users': [{'id': 'u_fiscal2', 'nome': 'FISCAL DOIS E2E', 'role': 'fiscal', 'coord': 'Licenciamento', 'matricula': '1.444.444-4'}],
              'demandas': [dem('d_leg_a', 'u_fiscal', 'Legado Fiscal Um Ltda'), dem('d_leg_b', 'u_t2_fiscal', 'Legado Outro Municipio Ltda'),
                           dem('d_leg_c', 'u_fiscal2', 'Legado Fiscal Dois Ltda'), dem('d_leg_d', 'u_fiscal', 'Legado Cache Antigo Ltda', _versao=3)]}
    ctx = C.contexto(b)
    page = C.pagina(ctx, s.erros)
    page.goto(C.R.APP_URL + '/index.html')
    page.evaluate("""([e, f]) => { localStorage.setItem('dfp_campo_estado_v2', JSON.stringify(e)); localStorage.setItem('dfp_campo_offline_queue_v1', JSON.stringify(f)); }""",
                  [antigo, ['d_leg_a', 'd_leg_b', 'd_leg_c', 'd_leg_orfa']])
    page.reload()
    # 1º a entrar: um TERCEIRO (coordenador de outro município)
    C.entrar(page, 'u_t2_coord', goto=False)
    C.disparar_sync(page)
    page.wait_for_timeout(3000)
    body = page.inner_text('body')
    assert 'Legado' not in body, 'MIGRAÇÃO: ficha do formato antigo apareceu para terceiro'
    page.click('#syncStatusPill')
    page.wait_for_selector('#modalSyncQueue:not(.hidden)')
    assert 'Legado' not in page.inner_text('#modalSyncQueue')
    page.click('#btnFecharSyncModal')
    assert sql("select count(*) from dfp_demandas where id like 'd_leg_%'") == '0', sql("select id || '|' || tenant_id from dfp_demandas where id like 'd_leg_%'")
    leg = page.evaluate("() => [localStorage.getItem('dfp_campo_estado_v2'), localStorage.getItem('dfp_campo_offline_queue_v1')]")
    assert leg == [None, None], 'o formato antigo é repartido na 1ª entrada (nada fica no formato que todos leem)'
    iso = page.evaluate("() => window.__DFP_ARMAZ__.isolados()")
    assert sorted(x['servidor'] for x in iso) == ['u_fiscal', 'u_fiscal2', 'u_t2_fiscal'] and sum(x['fichas'] for x in iso) == 3, iso
    ok('MIGRAÇÃO: na 1ª entrada (de um terceiro), as 3 fichas pendentes do formato antigo ficam ISOLADAS por dono — não aparecem nem são enviadas')
    C.sair(page)
    C.entrar(page, 'u_fiscal')
    assert C.esperar(lambda: sql("select tenant_id || '|' || fiscal_id || '|' || coalesce(atualizado_por, '') from dfp_demandas where id = 'd_leg_a'"), 30) == 'niteroi-rj|u_fiscal|u_fiscal'
    page.wait_for_timeout(1500)
    body = page.inner_text('body')
    assert 'Legado Fiscal Um' in body and 'Legado Outro Municipio' not in body and 'Legado Fiscal Dois' not in body, body[:300]
    assert sql("select count(*) from dfp_demandas where id in ('d_leg_b', 'd_leg_c', 'd_leg_d')") == '0'
    ok('MIGRAÇÃO: o fiscal de Niterói recebe só a ficha dele (gravada no município e com a autoria dele); as dos outros continuam isoladas')
    C.sair(page)
    C.entrar(page, 'u_t2_fiscal')
    assert C.esperar(lambda: sql("select tenant_id || '|' || fiscal_id from dfp_demandas where id = 'd_leg_b'"), 30) == 'cidade-teste-sp|u_t2_fiscal'
    C.sair(page)
    C.entrar(page, 'u_fiscal2')
    assert C.esperar(lambda: sql("select tenant_id || '|' || fiscal_id from dfp_demandas where id = 'd_leg_c'"), 30) == 'niteroi-rj|u_fiscal2'
    assert page.evaluate("() => window.__DFP_ARMAZ__.isolados()") == []
    assert sql("select count(*) from dfp_demandas where id = 'd_leg_d'") == '0', 'cópia de cache (já sincronizada) não é reenviada'
    ok('MIGRAÇÃO: cada dono recebe a sua ficha no próprio município (inclusive o de outro município); nada não enviado foi apagado')
    ctx.close()


# ------------------------------------------------------------------------------------------------------------------- CONF-3 (+M1)
def fila_no_celular(b, s):
    ctx = C.contexto(b, 360, 740)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    assert page.is_visible('#syncStatusPill'), 'CONF-3: a fila tem de estar visível no celular de 360 px'
    C.nova_ficha(page, 'Conflito Celular Ltda', C.CNPJ_OK)
    did = C.esperar(lambda: sql("select id from dfp_demandas where razao_social = 'Conflito Celular Ltda'"), 20)
    assert C.esperar(lambda: not C.fila(page), 15)
    # outro aparelho (a chefia) altera a mesma ficha
    payload = json.loads(sql(f"select payload::text from dfp_demandas where id = '{did}'"))
    payload['obsCoord'] = 'Alterada pela chefia em outro aparelho'
    r = C.rpc_como('u_coord', 'dfp_salvar_demanda', {'p_demanda': payload, 'p_versao_esperada': None})
    assert (r.get('data') or {}).get('status') == 'ok', r
    v_srv = sql(f"select versao from dfp_demandas where id = '{did}'")
    page.fill('#fvIrregularidades', 'Edição do fiscal feita sem saber da chefia')
    page.click('#btnSalvarRascunho')
    page.wait_for_timeout(2500)
    d = C.ficha_local(page, 'Conflito Celular Ltda')
    assert d and d.get('_conflito') and did in C.fila(page), ('M1: a resposta "conflito" tem de deixar a ficha em conflito, na fila', d and d.get('_conflito'), C.fila(page))
    assert sql(f"select versao from dfp_demandas where id = '{did}'") == v_srv and 'sem saber' not in sql(f"select payload->>'irregularidades' from dfp_demandas where id = '{did}'")
    assert page.is_visible('#offlineBanner') and 'Precisa de você' in page.inner_text('#offlineBanner'), 'aviso persistente (não toast) do conflito'
    ok('CONF-3/M1: conflito com outro aparelho fica marcado na fila (nada sobrescrito em silêncio) e o aviso persistente aparece no celular')
    page.click('#syncStatusPill')
    page.wait_for_selector('#modalSyncQueue:not(.hidden)')
    assert page.is_visible(f'[data-keep-local="{did}"]') and page.is_visible(f'[data-use-server="{did}"]')
    page.click(f'[data-keep-local="{did}"]')
    assert C.esperar(lambda: 'sem saber' in sql(f"select payload->>'irregularidades' from dfp_demandas where id = '{did}'"), 15)
    assert C.esperar(lambda: did not in C.fila(page), 10)
    page.click('#btnFecharSyncModal')
    ok('CONF-3: no celular (360 px) o fiscal abre a fila pelo topo e resolve o conflito com toques visíveis ("Manter a minha")')
    # documento recusado pelo servidor (o talão foi inutilizado enquanto o aparelho estava sem sinal)
    ctx.set_offline(True)
    C.abrir_termo(page, C.CNPJ_OK)
    page.click('#btnEdGerarPdf')
    page.wait_for_selector('#modalVerPdf:not(.hidden)', timeout=15000)
    numero = page.input_value('#edNumero')
    page.click('#btnVerPdfFechar')
    page.click('#btnFecharEmitirDoc')
    sql(f"update dfp_numeracao_reservas set inutilizada_em = now() where servidor_id = 'u_fiscal' and ano = {numero.split('-')[1]} "
        f"and {int(numero.split('-')[2])} between inicio and fim")
    ctx.set_offline(False)
    C.disparar_sync(page)
    assert C.esperar(lambda: any(i['status'] == 'conflict' for i in C.fila_docs(page)), 20), C.fila_docs(page)
    assert C.esperar(lambda: page.is_visible('#offlineBanner') and 'Precisa de você' in page.inner_text('#offlineBanner'), 10)
    page.click('#offlineBanner')   # o aviso persistente também abre a fila
    page.wait_for_selector('#modalSyncQueue:not(.hidden)')
    # localizador (não um "handle"): a lista é atualizada ao abrir (leitura assíncrona da fila cifrada) — o item recusado, com o botão,
    # é esperado e procurado de novo a cada passo
    item = page.locator(f'#syncQueueList [data-fila-doc]:has([data-drop-id])').first
    item.wait_for(state='visible', timeout=15000)
    txt_item = item.inner_text()
    assert numero in txt_item and 'recusado' in txt_item.lower(), txt_item
    bt = page.locator('#syncQueueList [data-drop-id]').first
    caixa = bt.bounding_box()
    assert caixa and caixa['x'] >= -1 and caixa['x'] + caixa['width'] <= 360 + 1, ('botão "Descartar" visível dentro da tela', caixa)
    bt.click()
    assert C.esperar(lambda: not C.fila_docs(page), 15), C.fila_docs(page)
    ok(f'CONF-3: documento recusado ({numero}) aparece com o motivo e é resolvido no celular ("Descartar", registrado na auditoria)')
    ctx.close()


# ------------------------------------------------------------------------------------------------------------------- M2
def teto_carga(b, s):
    sql("""insert into dfp_demandas (id, tenant_id, numero_ficha, status, fiscal_id, coordenacao, razao_social, bairro, cnpj, validacao_status, payload, criado_por)
           select 'vol_' || g, 'niteroi-rj', '', 'Cadastrada', 'u_fiscal2', 'Licenciamento', 'Volume Ficticio ' || g || ' Ltda', 'Centro', '', 'Pendente',
                  jsonb_build_object('id', 'vol_' || g, 'status', 'Cadastrada', 'fiscalId', 'u_fiscal2', 'coord', 'Licenciamento', 'razaoSocial', 'Volume Ficticio ' || g || ' Ltda',
                                     'endereco', 'Rua Volume, ' || g, 'bairro', 'Centro', 'canal', 'SEI', 'tipoAcao', '1ª Diligência', 'prioridade', 'Normal',
                                     'fotos', '[]'::jsonb, 'docsFiscais', '[]'::jsonb, 'validacaoStatus', 'Pendente'), 'u_coord'
           from generate_series(1, 620) g""")
    total = int(sql("select count(*) from dfp_demandas where tenant_id = 'niteroi-rj'"))
    ctx = C.contexto(b, 1280, 800)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_coord')
    n = C.esperar(lambda: (len(C.estado(page).get('demandas', [])) >= total) and len(C.estado(page)['demandas']), 40)
    assert n and n >= total, ('M2: a chefia tem de carregar todas as demandas (teto de 5.000), não só 500', len(C.estado(page).get('demandas', [])), total)
    ok(f'QA-2/M2: a chefia carrega as {total} demandas do município (mais de 500)')
    ctx.close()


# ------------------------------------------------------------------------------------------------------------------- ERR-2 + M8
def validada_somente_leitura(b, s):
    demanda_sql('d_val_ok', 'u_fiscal', 'Ficha Validada Teste Ltda', ficha='F-VAL-1')
    demanda_sql('d_val_ajuste', 'u_fiscal', 'Ficha Ajuste Teste Ltda', ficha='F-VAL-2')
    ctx = C.contexto(b, 1280, 800)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_coord')
    page.evaluate("() => { const e = [...document.querySelectorAll('[data-tab=\"repositorio\"]')].find((x) => x.offsetParent !== null); if (e) e.click(); }")
    page.wait_for_selector('[data-repo-view="d_val_ok"]', timeout=10000)
    page.click('[data-repo-view="d_val_ok"]')
    page.fill('#modalChefiaParecer', 'Diligência completa.')
    page.click('#btnModalValidar')
    assert C.esperar(lambda: sql("select validacao_status from dfp_demandas where id = 'd_val_ok'") == 'Validada', 15)
    page.wait_for_selector('[data-repo-view="d_val_ajuste"]', timeout=10000)
    page.click('[data-repo-view="d_val_ajuste"]')
    page.fill('#modalChefiaParecer', 'Falta a foto da fachada.')
    page.click('#btnModalNaoValidar')
    assert C.esperar(lambda: sql("select validacao_status from dfp_demandas where id = 'd_val_ajuste'") != 'Pendente', 15)
    r = sql("select validacao_status || '|' || coalesce(payload->>'validacaoParecer', '') from dfp_demandas where id = 'd_val_ajuste'")
    assert r == 'Não Validada|Falta a foto da fachada.', ('M8: "Solicitar ajuste" tem de gravar a ficha como Não Validada', r)
    ok('QA-2/M8: "Solicitar ajuste" grava a ficha como NÃO validada, com o parecer; "Validar" grava validada')
    C.sair(page)
    C.entrar(page, 'u_fiscal')
    page.wait_for_selector('[data-start-ficha="d_val_ok"]', timeout=10000)
    v0 = sql("select versao from dfp_demandas where id = 'd_val_ok'")
    page.click('[data-start-ficha="d_val_ok"]')
    page.wait_for_selector('#view-ficha:not(.hidden)')
    assert page.is_visible('#fichaSomenteLeituraBanner') and 'validada' in page.inner_text('#fichaSomenteLeituraBanner').lower()
    assert page.is_disabled('#fvIrregularidades') and page.is_disabled('#fvRazaoSocial') and page.is_disabled('#btnSalvarRascunho')
    assert not page.is_visible('#btnEmitirDocFicha')
    C.disparar_sync(page)
    page.wait_for_timeout(3000)
    t = ' | '.join(C.toasts(page))
    assert 'já validada' not in t and sql("select versao from dfp_demandas where id = 'd_val_ok'") == v0, t
    assert 'd_val_ok' not in C.fila(page)
    ok('ERR-2: ficha validada abre só leitura, com o motivo; nada é reenviado e não há recusa em looping')
    C.ir_aba(page, 'minhas-demandas')
    page.wait_for_selector('[data-start-ficha="d_val_ajuste"]', timeout=10000)
    page.click('[data-start-ficha="d_val_ajuste"]')
    page.wait_for_selector('#view-ficha:not(.hidden)')
    assert not page.is_visible('#fichaSomenteLeituraBanner') and not page.is_disabled('#fvIrregularidades')
    ok('ERR-2: a ficha devolvida para ajuste continua editável')
    ctx.close()


# ------------------------------------------------------------------------------------------------------------------- telemetria
def telemetria(b, s):
    rpc_existe = sql("select count(*) from pg_proc where proname = 'dfp_registrar_erro_cliente'") != '0'
    ctx = C.contexto(b, 412, 915)
    page = ctx.new_page()   # sem o "pageerror" da suíte: aqui o erro é provocado de propósito
    C._PAGINAS.append(page)
    page.on('dialog', lambda d: d.accept())
    C.entrar(page, 'u_fiscal')
    n0 = len([c for c in C.chamadas() if c.get('rpc') == 'dfp_registrar_erro_cliente'])
    page.evaluate("""() => setTimeout(() => { throw new Error('Falha de teste do CPF 123.456.789-09 de fulano.teste@exemplo.com tel (21) 99999-8888 CNPJ 11.222.333/0001-81'); }, 0)""")
    # nome de pessoa nenhuma máscara reconhece: o trecho de dado entre aspas (como o JSON.parse mostra) sai inteiro
    page.evaluate("""() => setTimeout(() => { JSON.parse('Maria Ficticia da Silva, Rua das Flores'); }, 0)""")
    page.evaluate("() => setTimeout(() => Promise.reject(new Error('promessa rejeitada de teste')), 0)")
    page.wait_for_timeout(500)
    itens = page.evaluate("() => window.__DFP_TELEMETRIA__.fila()")
    page.evaluate("() => window.__DFP_TELEMETRIA__.enviar()")
    page.wait_for_timeout(1500)
    enviados = [c for c in C.chamadas() if c.get('rpc') == 'dfp_registrar_erro_cliente'][n0:]
    todos = [x for x in itens] + [(c.get('args') or {}).get('p', {}) for c in enviados]
    alvo = [x for x in todos if 'Falha de teste' in (x.get('mensagem') or '')]
    assert alvo, ('o erro global tem de ser capturado', itens, enviados)
    m = alvo[0]
    texto = json.dumps(alvo, ensure_ascii=False)
    for proibido in ('123.456.789-09', 'fulano.teste@', '99999-8888', '11.222.333/0001-81'):
        assert proibido not in texto, ('dado pessoal na telemetria', proibido, texto)
    assert '[cpf]' in m['mensagem'] and '[email]' in m['mensagem'] and '[cnpj]' in m['mensagem'], m
    assert set(m) >= {'versao_app', 'tela', 'codigo', 'mensagem', 'pilha', 'user_agent', 'ocorrido_em'} and m['codigo'] == 'js', m
    assert any('promessa rejeitada de teste' in (x.get('mensagem') or '') and x.get('codigo') == 'promessa' for x in todos), todos
    json_err = [x for x in todos if 'JSON' in (x.get('mensagem') or '')]
    assert json_err and not any('Maria' in json.dumps(x, ensure_ascii=False) or 'Flores' in json.dumps(x, ensure_ascii=False) for x in todos), json_err
    ok('telemetria: erro não tratado e promessa rejeitada capturados com versão, tela, código e pilha — CPF, CNPJ, e-mail, telefone e '
       'trecho de dado entre aspas (nome) mascarados')
    if rpc_existe:
        assert any(not c.get('erro') for c in enviados), enviados
        ok('telemetria: enviada à RPC dfp_registrar_erro_cliente (aceita pelo banco)')
    else:
        assert page.evaluate("() => window.__DFP_TELEMETRIA__.fila().length") >= 1 and len(enviados) <= 1
        ok('telemetria: banco ainda sem a RPC — os erros ficam na fila local pequena (sem insistir) e nada quebra')
    # limite: 40 erros diferentes → fila local de no máximo 30 e no máximo 20 envios por hora
    page.evaluate("() => { for (let i = 0; i < 40; i++) window.__DFP_TELEMETRIA__.registrar('teste_' + i, 'erro de teste número ' + i); }")
    page.evaluate("() => window.__DFP_TELEMETRIA__.enviar()")
    page.wait_for_timeout(3000)
    assert page.evaluate("() => window.__DFP_TELEMETRIA__.fila().length") <= 30
    assert len([c for c in C.chamadas() if c.get('rpc') == 'dfp_registrar_erro_cliente'][n0:]) <= 20
    ok('telemetria: fila local limitada (30) e no máximo 20 envios por hora neste aparelho')
    ctx.close()
    # painel do administrador
    ctx = C.contexto(b, 1280, 800)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_admin')
    page.evaluate("document.querySelector('[data-tab=\"equipe\"]').click()")
    page.wait_for_selector('#view-equipe:not(.hidden)')
    page.click('[data-admin-ir="seguranca"]')
    page.wait_for_function("() => !/Abra para carregar|Carregando/.test(document.getElementById('saudeAppLista').textContent)", timeout=10000)
    txt = page.inner_text('#saudeAppLista')
    if rpc_existe:
        assert page.query_selector('#saudeAppTabela') or 'Nenhum erro' in txt, txt
        if page.query_selector('#saudeAppTabela'):
            assert '123.456.789-09' not in txt and 'fulano' not in txt
        ok('painel "Saúde do app" (Administração → Segurança): erros agrupados por código, tela e versão, sem dado pessoal')
    else:
        assert 'ainda não tem' in txt, txt
        ok('painel "Saúde do app": com o banco sem a RPC, avisa que falta a atualização do banco (sem quebrar a tela)')
    ctx.close()


def telemetria_dono(b, s):
    """dono do erro (APP-CONF-1): o erro de um usuário nunca é enviado com a sessão de OUTRO (o servidor carimba município e servidor
    pela sessão); o da tela de entrada (sem ninguém conectado) vai com o próximo login"""
    if sql("select count(*) from pg_proc where proname = 'dfp_registrar_erro_cliente'") == '0':
        print('  (banco sem a RPC da telemetria: cenário pulado)')
        return
    ctx = C.contexto(b, 412, 915)
    page = C.pagina(ctx, s.erros)
    page.goto(C.R.APP_URL + '/index.html')
    page.wait_for_selector('#loginScreen:not(.hidden)', timeout=15000)
    page.evaluate("() => window.__DFP_TELEMETRIA__.registrar('tela_entrada', 'erro de teste na tela de entrada')")
    C.entrar(page, 'u_fiscal2', goto=False)
    assert C.esperar(lambda: sql("select tenant_id || '|' || servidor_id from dfp_erros_cliente where mensagem like 'erro de teste na tela de entrada%'") == 'niteroi-rj|u_fiscal2', 20)
    caiu = lambda r: r.abort('connectionfailed')   # noqa: E731
    page.route('**/rpc/dfp_registrar_erro_cliente', caiu)
    page.evaluate("() => window.__DFP_TELEMETRIA__.registrar('so_do_fiscal', 'erro de teste so do fiscal de Niteroi')")
    page.evaluate("() => window.__DFP_TELEMETRIA__.enviar()")
    page.wait_for_timeout(800)
    assert any(x.get('codigo') == 'so_do_fiscal' for x in page.evaluate("() => window.__DFP_TELEMETRIA__.fila()"))
    C.sair(page)
    page.unroute('**/rpc/dfp_registrar_erro_cliente', caiu)
    C.entrar(page, 'u_t2_coord', goto=False)
    page.evaluate("() => window.__DFP_TELEMETRIA__.enviar()")
    page.wait_for_timeout(2500)
    assert sql("select count(*) from dfp_erros_cliente where mensagem like 'erro de teste so do fiscal%'") == '0', \
        ('APP-CONF-1: o erro do fiscal de Niterói foi enviado com a sessão do coordenador de outro município',
         sql("select tenant_id || '|' || servidor_id from dfp_erros_cliente where mensagem like 'erro de teste so do fiscal%'"))
    assert any(x.get('codigo') == 'so_do_fiscal' for x in page.evaluate("() => window.__DFP_TELEMETRIA__.fila()"))
    C.sair(page)
    C.entrar(page, 'u_fiscal2', goto=False)
    page.evaluate("() => window.__DFP_TELEMETRIA__.enviar()")
    assert C.esperar(lambda: sql("select tenant_id || '|' || servidor_id from dfp_erros_cliente where mensagem like 'erro de teste so do fiscal%'") == 'niteroi-rj|u_fiscal2', 20)
    assert '_dono' not in sql("select coalesce(string_agg(mensagem, ' '), '') from dfp_erros_cliente")
    ok('telemetria: o erro de um usuário só vai com a sessão DELE (outro usuário do aparelho não o envia); o da tela de entrada vai com o próximo login')
    ctx.close()


# ------------------------------------------------------------------------------------------------------------------- planilha
def importacao_planilha_setor(b, s):
    """o servidor (2.14.1) recusa coordenação que não é do município: a importação por planilha confere ANTES, com o nome cadastrado
    (sem diferença de maiúsculas/acentos/espaços), e a linha com setor não cadastrado aparece na prévia e não entra (nunca presa na fila)"""
    linhas = [{'razaosocial': 'Planilha Setor Ok Ltda', 'endereco': 'Rua da Planilha, 1', 'setor': '  LICENCIAMENTO  ', 'processo': 'PL-0001/2026'},
              {'razaosocial': 'Planilha Setor Acento Ltda', 'endereco': 'Rua da Planilha, 2', 'setor': 'inteligencia e  atendimento', 'processo': 'PL-0002/2026'},
              {'razaosocial': 'Planilha Setor Inexistente Ltda', 'endereco': 'Rua da Planilha, 3', 'setor': 'Setor Que Nao Existe', 'processo': 'PL-0003/2026'}]
    # a biblioteca da planilha vem de CDN (sem rede no teste): um leitor mínimo devolve as linhas — o que se testa é a conferência do app
    leitor = ('window.XLSX = { read() { return { SheetNames: ["p"], Sheets: { p: {} } }; }, utils: { sheet_to_json() { return '
              + json.dumps(linhas, ensure_ascii=False) + '; } } };')
    ctx = C.contexto(b, 1280, 800)
    ctx.route('**/xlsx.full.min.js', lambda r: r.fulfill(status=200, content_type='application/javascript', body=leitor))
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_coord')
    C.ir_aba(page, 'distribuicao')
    page.set_input_files('#inputImportXlsx', files=[{'name': 'demandas.csv', 'mimeType': 'text/csv', 'buffer': b'razaosocial;setor\n'}])
    page.wait_for_selector('#modalPreviaPlanilha:not(.hidden)', timeout=10000)
    txt = page.inner_text('#modalPreviaPlanilha')
    assert 'Linha 4' in txt and 'Setor Que Nao Existe' in txt and 'Equipe › Coordenações' in txt and '2 linha(s) válidas' in txt, txt
    page.click('#btnPreviaImportarValidas')
    r = C.esperar(lambda: sql("select string_agg(razao_social || '=' || coordenacao, ';' order by razao_social) from dfp_demandas where razao_social like 'Planilha Setor%'")
                  if sql("select count(*) from dfp_demandas where razao_social like 'Planilha Setor%'") == '2' else '', 25)
    assert r == 'Planilha Setor Acento Ltda=Inteligência e Atendimento;Planilha Setor Ok Ltda=Licenciamento', r
    assert C.esperar(lambda: not C.fila(page), 15), C.fila(page)
    assert not any(d.get('_erroSync') for d in C.estado(page).get('demandas', [])) and 'Planilha Setor Inexistente' not in page.inner_text('body')
    ok('planilha: setor conferido antes de enviar (maiúsculas/acentos/espaços → nome cadastrado); linha com setor não cadastrado aparece na prévia, com o que fazer, e não entra (nada preso na fila)')
    ctx.close()
    # município SEM coordenação cadastrada: o app mostra a lista padrão (que o servidor recusa) — a conferência usa só o que o servidor
    # aceita (as cadastradas e as dos servidores do município)
    guardadas = sql("select coalesce(string_agg(nome || '|' || ordem, ';'), '') from dfp_coordenacoes where tenant_id = 'cidade-teste-sp'")
    sql("delete from dfp_coordenacoes where tenant_id = 'cidade-teste-sp'")
    try:
        linhas2 = [{'razaosocial': 'Planilha Padrao Ok Ltda', 'endereco': 'Rua da Planilha, 4', 'setor': 'geral', 'processo': 'PL-0004/2026'},
                   {'razaosocial': 'Planilha Padrao Recusada Ltda', 'endereco': 'Rua da Planilha, 5', 'setor': 'Cartório Fiscal', 'processo': 'PL-0005/2026'}]
        leitor2 = ('window.XLSX = { read() { return { SheetNames: ["p"], Sheets: { p: {} } }; }, utils: { sheet_to_json() { return '
                   + json.dumps(linhas2, ensure_ascii=False) + '; } } };')
        ctx = C.contexto(b, 1280, 800)
        ctx.route('**/xlsx.full.min.js', lambda r: r.fulfill(status=200, content_type='application/javascript', body=leitor2))
        page = C.pagina(ctx, s.erros)
        C.entrar(page, 'u_t2_coord')
        C.ir_aba(page, 'distribuicao')
        page.set_input_files('#inputImportXlsx', files=[{'name': 'demandas.csv', 'mimeType': 'text/csv', 'buffer': b'razaosocial;setor\n'}])
        page.wait_for_selector('#modalPreviaPlanilha:not(.hidden)', timeout=10000)
        txt = page.inner_text('#modalPreviaPlanilha')
        assert 'Cartório Fiscal' in txt and '1 linha(s) válidas' in txt, txt
        page.click('#btnPreviaImportarValidas')
        assert C.esperar(lambda: sql("select coordenacao || '|' || tenant_id from dfp_demandas where razao_social = 'Planilha Padrao Ok Ltda'") == 'Geral|cidade-teste-sp', 25)
        assert C.esperar(lambda: not C.fila(page), 15), C.fila(page)
        assert sql("select count(*) from dfp_demandas where razao_social = 'Planilha Padrao Recusada Ltda'") == '0'
        assert not any(d.get('_erroSync') for d in C.estado(page).get('demandas', []))
        ok('planilha: município sem coordenação cadastrada — o setor da lista padrão do app (que o servidor recusa) aparece na prévia e não entra')
        ctx.close()
    finally:
        for par in [x for x in guardadas.split(';') if x]:
            nome, ordem = par.rsplit('|', 1)
            sql(f"insert into dfp_coordenacoes (tenant_id, nome, ordem) values ('cidade-teste-sp', $n${nome}$n$, {ordem}) on conflict do nothing")


def main():
    global HOJE
    C.preparar_banco()
    HOJE = sql("select to_char(now() at time zone 'America/Sao_Paulo', 'YYYY-MM-DD')")
    procs = C.subir()
    s = C.Suite('CORREÇÕES URGENTES — perda e vazamento no aparelho (QA-1, CONF-1, CONF-3, ERR-2, telemetria, M1/M2/M3/M7/M8)')
    so = [x for x in os.environ.get('DFP_CU_CENARIOS', '').split(',') if x]
    cenarios = [qa1, vazamento_outro_municipio, vazamento_mesmo_municipio, vazamento_documento, migracao_formato_antigo,
                fila_no_celular, validada_somente_leitura, importacao_planilha_setor, telemetria, telemetria_dono, teto_carga]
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
